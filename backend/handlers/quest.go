package handlers

import (
	"encoding/json"
	"log"
	"math"
	"strings"
	"time"

	"github.com/valyala/fasthttp"

	"nimjump-backend/game"
	"nimjump-backend/models"
)

// GET /backend/quests
func (s *Server) handleQuests(ctx *fasthttp.RequestCtx) {
	playerID := s.tokenPlayerID(ctx)
	if playerID == "" {
		writeErr(ctx, 401, "auth_required")
		return
	}

	var quests []models.Quest
	if strings.HasPrefix(playerID, "guest_") {
		quests = s.Store.DailyQuests(playerID)
	} else {
		var err error
		quests, err = s.Store.GetOrCreatePlayerQuests(playerID)
		if err != nil {
			writeErr(ctx, 500, "failed to load quests")
			return
		}
	}
	now := time.Now().In(game.UTC3)
	day := now.Format("2006-01-02")
	resetAt := time.Date(now.Year(), now.Month(), now.Day()+1, 0, 0, 0, 0, game.UTC3).Unix()
	progresses := s.Store.AllProgress(playerID, day)

	progMap := map[string]models.PlayerQuestProgress{}
	for _, p := range progresses {
		progMap[p.QuestID] = p
	}

	type QuestWithProgress struct {
		models.Quest
		Progress  int   `json:"progress"`
		Completed bool  `json:"completed"`
		ClaimedAt int64 `json:"claimed_at,omitempty"`
	}

	result := make([]QuestWithProgress, 0, len(quests))
	for _, q := range quests {
		p, ok := progMap[q.ID]
		qp := QuestWithProgress{Quest: q}
		if ok {
			qp.Progress = p.Progress
			qp.Completed = p.Completed
			qp.ClaimedAt = p.ClaimedAt
		}
		result = append(result, qp)
	}

	log.Printf("[QUESTS] player=%s day=%s quests=%d", playerID[:min8(playerID)], day, len(result))
	writeJSON(ctx, 200, map[string]any{"quests": result, "day": day, "reset_at": resetAt})
}

func resolveQuestChests(prog *models.PlayerQuestProgress) int {
	if prog.RewardChests > 0 {
		return prog.RewardChests
	}
	if strings.HasPrefix(prog.QuestID, "bounty_") {
		return 2
	}
	return 1
}

// POST /backend/quests/claim
func (s *Server) handleQuestClaim(ctx *fasthttp.RequestCtx) {
	playerID := s.tokenPlayerID(ctx)
	if playerID == "" {
		writeErr(ctx, 401, "auth_required")
		return
	}
	questID := string(ctx.QueryArgs().Peek("quest_id"))
	if questID == "" {
		var body struct {
			QuestID string `json:"quest_id"`
		}
		_ = json.Unmarshal(ctx.PostBody(), &body)
		questID = body.QuestID
	}
	if questID == "" {
		writeErr(ctx, 400, "quest_id is required")
		return
	}

	release, ok := game.TryClaimQuestLock(playerID, questID)
	if !ok {
		writeErr(ctx, 409, "claim_in_progress")
		return
	}
	defer release()

	prog, err := s.Store.GetProgress(playerID, questID)
	if err != nil || prog == nil {
		writeErr(ctx, 404, "quest_progress_not_found")
		return
	}
	if !prog.Completed {
		writeErr(ctx, 409, "quest_not_completed")
		return
	}
	if prog.ClaimedAt != 0 {
		writeErr(ctx, 409, "already_claimed")
		return
	}

	ip := realClientIP(ctx)
	isNimiqPay := s.Store.CanEarnNIM(playerID)
	if isNimiqPay {
		if okIP, ierr := s.Store.CheckAndRecordIPRewardEligibility(ip, playerID); ierr != nil {
			log.Printf("[QUEST_CLAIM] ip guard error player=%s quest=%s err=%v", playerID[:min8(playerID)], questID, ierr)
		} else if !okIP {
			log.Printf("[QUEST_CLAIM] BLOCKED (ip limit) player=%s ip=%s quest=%s", playerID[:min8(playerID)], ip, questID)
			writeJSON(ctx, 429, map[string]any{"ok": false, "error": "ip_account_limit", "quest_id": questID})
			return
		}
	}

	if strings.HasPrefix(prog.QuestID, "bounty_") {
		prog.RewardNIM = s.Store.BossBountyRewardNIM()
	}

	prog.ClaimedAt = time.Now().Unix()
	if err := s.Store.SaveProgress(prog); err != nil {
		writeErr(ctx, 500, "save_error")
		return
	}

	rewardChests := resolveQuestChests(prog)
	rewardNIMInt := int(math.Round(prog.RewardNIM))
	_, _ = s.Store.AddChests(playerID, rewardChests)
	if rewardNIMInt > 0 {
		_, _ = s.Store.AddNIMBalance(playerID, rewardNIMInt)
	}

	rewardID := ""
	rewardErr := ""
	if prog.RewardNIM > 0 && isNimiqPay {
		reward, rerr := s.Store.QueueReward(playerID, prog.RewardNIM, "quest_claim:"+questID)
		if rerr != nil {
			rewardErr = rerr.Error()
			log.Printf("[QUEST_CLAIM] QueueReward failed player=%s quest=%s err=%v", playerID[:min8(playerID)], questID, rerr)
		} else if reward != nil {
			rewardID = reward.ID
		}
	}

	log.Printf("[QUEST_CLAIM] player=%s quest=%s chests=%d reward=%.2f NIM claimed_at=%d",
		playerID[:min8(playerID)], questID, rewardChests, prog.RewardNIM, prog.ClaimedAt)

	resp := map[string]any{
		"ok":            true,
		"quest_id":      questID,
		"reward_chests": rewardChests,
		"reward_nim":    prog.RewardNIM,
		"claimed_at":    prog.ClaimedAt,
		"reward_id":     rewardID,
		"profile":       s.BuildClientProfile(playerID),
	}
	if rewardErr != "" {
		resp["reward_error"] = rewardErr
	}
	writeJSON(ctx, 200, resp)
}



func min8(s string) int {
	if len(s) < 8 {
		return len(s)
	}
	return 8
}
