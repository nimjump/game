package handlers

// admin_player.go — Admin player search & session management
//
// GET    /backend/admin/player?q=<wallet|nickname>  — search player, return full profile
// PATCH  /backend/admin/session/{session_id}        — change session state

import (
	"cmp"
	"encoding/json"
	"log"
	"slices"
	"strings"
	"time"

	"github.com/valyala/fasthttp"

	"nimjump-backend/game"
	"nimjump-backend/models"
)

// ── GET /backend/admin/player?q=... ──────────────────────────────────────────
//
// q can be:
//   - Full or partial wallet address (NQ... or lowercase hex)
//   - Nickname (exact match first, then prefix scan)
//
// Returns full player profile: sessions, daily cap, quests, leaderboard rank,
// recent reward history.
func (s *Server) handleAdminPlayer(ctx *fasthttp.RequestCtx) {
	q := strings.TrimSpace(string(ctx.QueryArgs().Peek("q")))
	if len(q) < 2 {
		writeErr(ctx, 400, "q must be at least 2 characters")
		return
	}

	// ── Resolve playerID ─────────────────────────────────────────────────────
	playerID := ""

	// 1. Exact nickname match
	if pid, err := s.Store.GetPlayerByNickname(strings.ToLower(q)); err == nil && pid != "" {
		playerID = pid
	}

	var allSessions []game.SessionSummary
	allLoaded := false
	getAllSessions := func() []game.SessionSummary {
		if !allLoaded {
			allSessions = s.Store.ListSummaries(false, 0)
			allLoaded = true
		}
		return allSessions
	}

	// 2. Wallet address / player_id prefix scan
	if playerID == "" {
		all := getAllSessions()
		qlo := strings.ToLower(q)
		for _, sess := range all {
			if strings.ToLower(sess.PlayerID) == qlo ||
				strings.HasPrefix(strings.ToLower(sess.PlayerID), qlo) {
				playerID = sess.PlayerID
				break
			}
		}
	}

	// 3. Nickname prefix scan (e.g. "rab" matches "rabbit")
	if playerID == "" {
		qlo := strings.ToLower(q)
		all := getAllSessions()
		seen := map[string]bool{}
		for _, sess := range all {
			if seen[sess.PlayerID] { continue }
			seen[sess.PlayerID] = true
			if pn, err := s.Store.GetNickname(sess.PlayerID); err == nil && pn != nil {
				if strings.HasPrefix(strings.ToLower(pn.Nickname), qlo) {
					playerID = sess.PlayerID
					break
				}
			}
		}
	}

	if playerID == "" {
		writeErr(ctx, 404, "player_not_found")
		return
	}

	// ── Nickname ──────────────────────────────────────────────────────────────
	nickname := ""
	cooldownEnd := int64(0)
	if pn, err := s.Store.GetNickname(playerID); err == nil && pn != nil {
		nickname = pn.Nickname
		cooldownEnd = pn.CooldownEnd
	}

	// ── Sessions ──────────────────────────────────────────────────────────────
	allSessions = getAllSessions()
	type sessionOut struct {
		SessionID   string `json:"session_id"`
		State       string `json:"state"`
		ClientScore int    `json:"client_score"`
		ServerScore int    `json:"server_score"`
		Ticks       int    `json:"ticks"`
		Char        int    `json:"char"`
		Flagged     bool   `json:"flagged"`
		Reason      string `json:"reason,omitempty"`
		ReplayError string `json:"replay_error,omitempty"`
		SubmittedAt int64  `json:"submitted_at"`
		HasLog      bool   `json:"has_log"`
	}
	var sessions []sessionOut
	var bestScore, totalGames, totalTicks, totalKills, totalPlatforms int
	for _, sess := range allSessions {
		if sess.PlayerID != playerID { continue }
		totalGames++
		totalTicks += sess.Ticks
		totalKills += sess.TotalKills
		totalPlatforms += sess.TotalPlatforms
		if sess.ServerScore > bestScore { bestScore = sess.ServerScore }
		sessions = append(sessions, sessionOut{
			SessionID:   sess.SessionID,
			State:       string(sess.State),
			ClientScore: sess.ClientScore,
			ServerScore: sess.ServerScore,
			Ticks:       sess.Ticks,
			Char:        sess.Char,
			Flagged:     sess.Flagged,
			Reason:      sess.Reason,
			ReplayError: sess.ReplayError,
			SubmittedAt: sess.SubmittedAt,
			HasLog:      bool(sess.HasLog),
		})
	}
	// Sort newest first
	slices.SortFunc(sessions, func(a, b sessionOut) int {
		return cmp.Compare(b.SubmittedAt, a.SubmittedAt)
	})
	recent := sessions
	if len(recent) > 20 { recent = recent[:20] }

	// ── Daily cap ─────────────────────────────────────────────────────────────
	capStats := s.Store.GetDailyCapStats(playerID)

	// ── Quests ───────────────────────────────────────────────────────────────
	day := time.Now().In(game.UTC3).Format("2006-01-02")
	quests, _ := s.Store.GetOrCreatePlayerQuests(playerID)
	progresses := s.Store.AllProgress(playerID, day)
	progMap := map[string]models.PlayerQuestProgress{}
	for _, p := range progresses { progMap[p.QuestID] = p }

	type questOut struct {
		ID          string  `json:"id"`
		Type        string  `json:"type"`
		Description string  `json:"description"`
		Target      int     `json:"target"`
		Progress    int     `json:"progress"`
		Completed   bool    `json:"completed"`
		Claimed     bool    `json:"claimed"`
		RewardNIM   float64 `json:"reward_nim"`
	}
	var questsOut []questOut
	totalQuestNIM := 0.0
	claimedQuestNIM := 0.0
	for _, q := range quests {
		p := progMap[q.ID]
		claimed := p.ClaimedAt > 0
		if claimed { claimedQuestNIM += q.RewardNIM }
		if p.Completed || claimed { totalQuestNIM += q.RewardNIM }
		pct := 0
		if q.Target > 0 { pct = p.Progress * 100 / q.Target }
		if pct > 100 { pct = 100 }
		questsOut = append(questsOut, questOut{
			ID:          q.ID,
			Type:        string(q.Type),
			Description: q.Description,
			Target:      q.Target,
			Progress:    p.Progress,
			Completed:   p.Completed || claimed,
			Claimed:     claimed,
			RewardNIM:   q.RewardNIM,
		})
		_ = pct
	}

	// ── Leaderboard rank ─────────────────────────────────────────────────────
	// (all-time removed from the admin panel — daily/weekly only)
	dailyRank, weeklyRank := 0, 0
	dailyPeriod, weeklyPeriod := game.CurrentPeriods()
	if entries, err := s.Store.GetLeaderboardPaged("daily", dailyPeriod, 0, 0, playerID); err == nil {
		for _, e := range entries { if e.PlayerID == playerID { dailyRank = e.Rank; break } }
	}
	if entries, err := s.Store.GetLeaderboardPaged("weekly", weeklyPeriod, 0, 0, playerID); err == nil {
		for _, e := range entries { if e.PlayerID == playerID { weeklyRank = e.Rank; break } }
	}

	// ── Reward history ────────────────────────────────────────────────────────
	// ListRewardsByPlayer(playerID, 0) — limit=0 means "no cap" (see its own
	// doc comment / the `if limit > 0` guard) — needed here so the lifetime
	// total below isn't silently truncated to whatever the UI happens to
	// display. Records never expire (no TTL on reward: keys), so this is a
	// true lifetime figure, not just "recent."
	allRewards, _ := s.Store.ListRewardsByPlayer(playerID, 0)
	totalNIMReceived := 0.0
	for _, r := range allRewards {
		if r.Status == models.RewardSent {
			totalNIMReceived += r.AmountNIM
		}
	}
	rewards := allRewards
	if len(rewards) > 30 { rewards = rewards[:30] }
	if rewards == nil { rewards = []models.PendingReward{} }

	// ── Device (last known, captured at wallet-auth verify) ────────────────────
	device, _ := s.Store.GetPlayerDevice(playerID)

	// ── Daily login streak ──────────────────────────────────────────────────
	streak := s.Store.GetStreak(playerID)

	// ── Cosmetics & Inventory (character customization + chests) ────────────
	cosmetics := s.Store.GetCosmetics(playerID)
	inv := s.Store.ReadInventorySnapshot(playerID)

	// ── Connection IP history (country-resolved, most recent first) ────────────
	// Geo lookup is lazy/cached (see game.GetIPGeo) — only ever hits the
	// external API once per distinct IP across the whole server, not once
	// per admin page view.
	type ipOut struct {
		IP          string `json:"ip"`
		CountryCode string `json:"country_code"`
		CountryName string `json:"country_name"`
		FirstSeen   int64  `json:"first_seen"`
		LastSeen    int64  `json:"last_seen"`
		Count       int    `json:"count"`
	}
	ipRecords := s.Store.ListPlayerIPs(playerID)
	ips := make([]ipOut, 0, len(ipRecords))
	for _, rec := range ipRecords {
		geo := s.Store.GetIPGeo(rec.IP)
		ips = append(ips, ipOut{
			IP: rec.IP, CountryCode: geo.CountryCode, CountryName: geo.CountryName,
			FirstSeen: rec.FirstSeen, LastSeen: rec.LastSeen, Count: rec.Count,
		})
	}

	writeJSON(ctx, 200, map[string]any{
		"player_id":    playerID,
		"nickname":     nickname,
		"cooldown_end": cooldownEnd,
		"device":       device,
		"streak":       streak,
		"cosmetics":    cosmetics,
		"chests":       inv.Chests,
		"nim_balance":  inv.NIMBalance,
		"ips":          ips,
		"stats": map[string]any{
			"best_score":      bestScore,
			"total_games":     totalGames,
			"total_ticks":     totalTicks,
			"total_kills":     totalKills,
			"total_platforms": totalPlatforms,
		},
		"daily_cap":            capStats,
		"quests":               questsOut,
		"quest_nim_today":      totalQuestNIM,
		"total_nim_received":   totalNIMReceived,
		"quest_nim_claimed": claimedQuestNIM,
		"leaderboard": map[string]any{
			"daily_rank":   dailyRank,
			"weekly_rank":  weeklyRank,
			"daily_period": dailyPeriod,
			"weekly_period": weeklyPeriod,
		},
		"recent_sessions": recent,
		"rewards":         rewards,
	})
}

// ── PATCH /backend/admin/session/{session_id} ─────────────────────────────────
//
// Body: { "action": "approve" | "unflag" | "reject" | "retry" , "reason": "..." }
//
//   approve  — force state=completed, flagged=false, server_score=client_score (or replay result)
//   unflag   — clear flag, set state=completed, keep existing server_score
//   reject   — set state=flagged, flagged=true, reason=body.reason
//   retry    — re-run replay simulation (same as handleAdminReplayRetry but via PATCH)
func (s *Server) handleAdminSessionPatch(ctx *fasthttp.RequestCtx) {
	sessionID := ctx.UserValue("session_id").(string)
	sess, err := s.Store.Get(sessionID)
	if err != nil {
		writeErr(ctx, 404, "session_not_found")
		return
	}

	var req struct {
		Action string `json:"action"` // "approve" | "unflag" | "reject" | "retry"
		Reason string `json:"reason"` // for reject; optional for others
	}
	if e := json.Unmarshal(ctx.PostBody(), &req); e != nil {
		writeErr(ctx, 400, "bad_json")
		return
	}

	switch req.Action {

	case "unflag":
		// Clear flag, leave server_score as-is
		sess.Flagged = false
		sess.Reason  = ""
		sess.State   = models.StateCompleted
		if err := s.Store.Save(sess); err != nil {
			writeErr(ctx, 500, "save_error"); return
		}
		log.Printf("[ADMIN_SESSION] unflag session=%s", sessionID[:min8(sessionID)])
		writeJSON(ctx, 200, map[string]any{
			"ok": true, "action": "unflag",
			"session_id": sessionID, "state": string(sess.State),
		})

	case "approve":
		// Trust client score: set server_score = client_score, mark clean
		// If replay log exists, run sim first
		if sess.Log != "" {
			result, simErr := game.SimulateReplayFast(sess.Log, sess.Seed, sess.Char, sess.GyroActive, 90, sess.PlayerSeed)
			if simErr == nil && result != nil {
				sess.ServerScore    = result.ServerScore
				sess.TotalKills     = result.QuestKills
				sess.TotalPlatforms = result.QuestPlatforms
				sess.ReplayError    = ""
			} else {
				// Sim failed: trust client score with admin override
				sess.ServerScore = sess.ClientScore
				log.Printf("[ADMIN_SESSION] approve sim failed, using client_score=%d session=%s", sess.ClientScore, sessionID[:min8(sessionID)])
			}
		} else {
			sess.ServerScore = sess.ClientScore
		}
		sess.Flagged = false
		sess.Reason  = "admin_approved"
		sess.State   = models.StateCompleted
		if err := s.Store.Save(sess); err != nil {
			writeErr(ctx, 500, "save_error"); return
		}
		log.Printf("[ADMIN_SESSION] approve session=%s server_score=%d", sessionID[:min8(sessionID)], sess.ServerScore)
		writeJSON(ctx, 200, map[string]any{
			"ok": true, "action": "approve",
			"session_id": sessionID, "server_score": sess.ServerScore,
			"state": string(sess.State),
		})

	case "reject":
		reason := req.Reason
		if reason == "" { reason = "admin_rejected" }
		sess.Flagged = true
		sess.Reason  = reason
		sess.State   = models.StateFlagged
		if err := s.Store.Save(sess); err != nil {
			writeErr(ctx, 500, "save_error"); return
		}
		log.Printf("[ADMIN_SESSION] reject session=%s reason=%s", sessionID[:min8(sessionID)], reason)
		writeJSON(ctx, 200, map[string]any{
			"ok": true, "action": "reject",
			"session_id": sessionID, "reason": reason,
			"state": string(sess.State),
		})

	case "retry":
		if sess.Log == "" {
			writeErr(ctx, 400, "no_replay_log"); return
		}
		result, simErr := game.SimulateReplayFast(sess.Log, sess.Seed, sess.Char, sess.GyroActive, 90, sess.PlayerSeed)
		if simErr != nil {
			sess.ReplayError = simErr.Error()
			sess.State       = models.StateReplayFailed
			_ = s.Store.Save(sess)
			log.Printf("[ADMIN_SESSION] retry sim_error session=%s err=%v", sessionID[:min8(sessionID)], simErr)
			writeErr(ctx, 500, "sim_error")
			return
		}
		simFlagged, simReason := game.ParseFlagReason(sess.ClientScore, result.ServerScore, s.Store.ScoreMismatchTolerance())
		sess.ServerScore    = result.ServerScore
		sess.TotalKills     = result.QuestKills
		sess.TotalPlatforms = result.QuestPlatforms
		sess.ReplayError    = ""
		if simFlagged {
			sess.Flagged = true
			sess.Reason  = simReason
			sess.State   = models.StateFlagged
		} else {
			sess.Flagged = false
			sess.Reason  = ""
			sess.State   = models.StateCompleted
		}
		_ = s.Store.Save(sess)
		log.Printf("[ADMIN_SESSION] retry session=%s server_score=%d flagged=%v", sessionID[:min8(sessionID)], result.ServerScore, simFlagged)
		writeJSON(ctx, 200, map[string]any{
			"ok": true, "action": "retry",
			"session_id":   sessionID,
			"server_score": result.ServerScore,
			"flagged":      simFlagged,
			"reason":       simReason,
			"state":        string(sess.State),
		})

	default:
		writeErr(ctx, 400, "unknown action: use approve|unflag|reject|retry")
	}
}
