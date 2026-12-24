package handlers

import (
	"cmp"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"log"
	"math"
	"os"
	"runtime"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/valyala/fasthttp"

	"nimjump-backend/game"
	"nimjump-backend/models"
)

func (s *Server) handleReplay(ctx *fasthttp.RequestCtx) {
	sessionID := ctx.UserValue("session_id").(string)
	sess, err := s.Store.Get(sessionID)
	if err != nil {
		writeErr(ctx, 404, "session_not_found")
		return
	}
	if sess.Log == "" {
		writeErr(ctx, 404, "no_replay_log")
		return
	}

	inv, _ := s.Store.GetOrInitInventory(sess.PlayerID)
	writeJSON(ctx, 200, map[string]any{
		"session_id":   sess.SessionID,
		"seed":         strconv.FormatInt(sess.Seed, 10),
		"char":         sess.Char,
		"gyro_active":  sess.GyroActive,
		"server_score": sess.ServerScore,
		"client_score": sess.ClientScore,
		"ticks":        sess.Ticks,
		"flagged":      sess.Flagged,
		"reason":       sess.Reason,
		"replay_log":   sess.Log,
		"nickname":     sess.Nickname,
		"player_id":    sess.PlayerID,
		"player_seed":  strconv.FormatInt(sess.PlayerSeed, 10),
		"cosmetics":    inv.Equipped,
	})
}

func (s *Server) handleAdminDevices(ctx *fasthttp.RequestCtx) {
	sessions := s.Store.ListSummaries(false, 200)
	type playerEntry struct {
		PlayerID    string `json:"player_id"`
		Nickname    string `json:"nickname"`
		ClientScore int    `json:"best_score"`
		SubmittedAt int64  `json:"last_seen"`
	}
	seen := map[string]*playerEntry{}
	for _, sess := range sessions {
		if sess.PlayerID == "" {
			continue
		}
		if e, ok := seen[sess.PlayerID]; !ok {
			seen[sess.PlayerID] = &playerEntry{
				PlayerID:    sess.PlayerID,
				Nickname:    sess.Nickname,
				ClientScore: sess.ClientScore,
				SubmittedAt: sess.SubmittedAt,
			}
		} else {
			if sess.ClientScore > e.ClientScore {
				e.ClientScore = sess.ClientScore
			}
			if sess.SubmittedAt > e.SubmittedAt {
				e.SubmittedAt = sess.SubmittedAt
			}
			if e.Nickname == "" && sess.Nickname != "" {
				e.Nickname = sess.Nickname
			}
		}
	}
	var out []playerEntry
	for _, e := range seen {
		out = append(out, *e)
	}
	writeJSON(ctx, 200, map[string]any{"players": out, "count": len(out)})
}

func (s *Server) handleAdminDevice(ctx *fasthttp.RequestCtx) {
	playerID := ctx.UserValue("device_id").(string)
	all := s.Store.ListSummaries(false, 0)
	var out []map[string]any
	for _, sess := range all {
		if sess.PlayerID != playerID {
			continue
		}
		out = append(out, map[string]any{
			"session_id":   sess.SessionID,
			"player_id":    sess.PlayerID,
			"server_score": sess.ServerScore,
			"client_score": sess.ClientScore,
			"flagged":      sess.Flagged,
			"flag_reason":  sess.Reason,
			"submitted_at": sess.SubmittedAt,
		})
	}
	writeJSON(ctx, 200, map[string]any{"player_id": playerID, "sessions": out})
}

func (s *Server) handleAdminOverview(ctx *fasthttp.RequestCtx) {
	all := s.Store.ListSummaries(false, 0)

	var completedCount, flaggedCount, replayFailedCount int

	type summary struct {
		SessionID   string `json:"session_id"`
		PlayerID    string `json:"player_id"`
		Nickname    string `json:"nickname"`
		State       string `json:"state"`
		ClientScore int    `json:"client_score"`
		ServerScore int    `json:"server_score"`
		Ticks       int    `json:"ticks"`
		Char        int    `json:"char"`
		Flagged     bool   `json:"flagged"`
		Reason      string `json:"reason,omitempty"`
		CreatedAt   int64  `json:"created_at"`
		SubmittedAt int64  `json:"submitted_at"`
		ElapsedSec  int64  `json:"elapsed_sec,omitempty"`
	}

	// activeSessions / "pending" / "active" counts — this used to track
	// mid-match sessions via the StatePending state (GameStartedAt set,
	// not yet submitted). Removed: no session was ever actually saved with
	// StatePending (see game/store.go's comment for why), so this always
	// showed 0 active sessions regardless of how many people were really
	// playing. activeSessions stays permanently empty and is kept in the
	// response below only so an admin frontend reading these JSON keys
	// doesn't break.
	activeSessions := make([]summary, 0)
	submitted := make([]summary, 0)

	for _, sess := range all {
		state := string(sess.State)

		switch sess.State {
		case models.StateCompleted:
			completedCount++
		case models.StateFlagged:
			flaggedCount++
		case models.StateReplayFailed:
			replayFailedCount++
		}

		if sess.SubmittedAt > 0 {
			submitted = append(submitted, summary{
				SessionID:   sess.SessionID,
				PlayerID:    sess.PlayerID,
				Nickname:    sess.Nickname,
				State:       state,
				ClientScore: sess.ClientScore,
				ServerScore: sess.ServerScore,
				Ticks:       sess.Ticks,
				Char:        sess.Char,
				Flagged:     sess.Flagged,
				Reason:      sess.Reason,
				CreatedAt:   sess.CreatedAt,
				SubmittedAt: sess.SubmittedAt,
			})
		}
	}

	slices.SortFunc(submitted, func(a, b summary) int {
		return cmp.Compare(b.SubmittedAt, a.SubmittedAt)
	})
	recent := submitted
	if len(recent) > 20 {
		recent = recent[:20]
	}

	rs := game.ReplayBinaryStatus()
	ws := game.WorkerPoolStatus()

	var mem runtime.MemStats
	runtime.ReadMemStats(&mem)

	dbPath := os.Getenv("DB_PATH")
	if dbPath == "" {
		dbPath = "."
	}
	sysRes := game.GetSystemResources(dbPath)

	// Site-wide lifetime NIM paid out (all "sent" rewards, all reasons —
	// coins, quests, leaderboard). See handleAdminPlayer for the same
	// per-player figure.
	sentRewards, _ := s.Store.ListRewards(string(models.RewardSent))
	totalNIMPaid := 0.0
	pendingRewards, _ := s.Store.ListRewards(string(models.RewardPending))
	totalNIMPending := 0.0
	for _, r := range sentRewards {
		totalNIMPaid += r.AmountNIM
	}
	for _, r := range pendingRewards {
		totalNIMPending += r.AmountNIM
	}

	writeJSON(ctx, 200, map[string]any{
		"counts": map[string]any{
			"total":          len(all),
			"pending":        0, // see handleAdminOverview's activeSessions comment — dead concept, kept for API shape
			"active":         0, // see handleAdminOverview's activeSessions comment — dead concept, kept for API shape
			"completed":      completedCount,
			"flagged":        flaggedCount,
			"replay_failed":  replayFailedCount,
		},
		"rewards": map[string]any{
			"total_nim_sent":    totalNIMPaid,
			"total_nim_pending": totalNIMPending,
			"sent_count":        len(sentRewards),
			"pending_count":     len(pendingRewards),
		},
		"replay": map[string]any{
			"binary_ok":   rs["healthy"],
			"binary_path": rs["binary"],
			"queue_len":   game.ReplayQueueLen(),
			"max_workers": cap(game.ReplaySemCap()),
		},
		"worker_pool": ws,
		"resources": map[string]any{
			"ram_total_bytes":  sysRes.RAMTotalBytes,
			"ram_used_bytes":   sysRes.RAMUsedBytes,
			"disk_total_bytes": sysRes.DiskTotalBytes,
			"disk_used_bytes":  sysRes.DiskUsedBytes,
		},
		"system": map[string]any{
			"goroutines": runtime.NumGoroutine(),
			"heap_mb":    mem.HeapAlloc / 1024 / 1024,
			"uptime_sec": time.Now().Unix() - startEpoch,
			"cpu_count":  runtime.NumCPU(),
		},
		"active_sessions": activeSessions,
		"recent_sessions": recent,
		"server_time":     time.Now().Unix(),
	})
}

func (s *Server) handleAdminSessions(ctx *fasthttp.RequestCtx) {
	stateFilter := string(ctx.QueryArgs().Peek("state"))
	playerFilter := string(ctx.QueryArgs().Peek("player"))
	limit := 200
	if raw := ctx.QueryArgs().Peek("limit"); len(raw) > 0 {
		if v, err := strconv.Atoi(string(raw)); err == nil && v > 0 && v <= 2000 {
			limit = v
		}
	}

	all := s.Store.ListSummaries(false, 0)

	type sessionOut struct {
		SessionID   string `json:"session_id"`
		PlayerID    string `json:"player_id"`
		Nickname    string `json:"nickname"`
		State       string `json:"state"`
		ClientScore int    `json:"client_score"`
		ServerScore int    `json:"server_score"`
		Ticks       int    `json:"ticks"`
		Char        int    `json:"char"`
		GyroActive  bool   `json:"gyro_active"`
		Flagged     bool   `json:"flagged"`
		Reason      string `json:"reason,omitempty"`
		HasLog      bool   `json:"has_log"`
		CreatedAt   int64  `json:"created_at"`
		SubmittedAt int64  `json:"submitted_at"`
		ElapsedSec  int64  `json:"elapsed_sec,omitempty"`
	}

	var out []sessionOut
	for _, sess := range all {
		state := string(sess.State)
		// ElapsedSec / "active" state — used to reflect a mid-match session
		// via StatePending+GameStartedAt. Removed along with that dead state
		// (see game/store.go's comment); ElapsedSec is now always 0 but kept
		// in the struct/JSON for API-shape stability.
		elapsed := int64(0)

		// state (string) and sess.Flagged (bool) are meant to always agree,
		// but a few code paths over time have updated one without the other
		// (e.g. a clean replay-retry that reset State back to "completed"
		// without also clearing Flagged) — the admin UI's red/OK styling
		// keys off Flagged, not State, so filtering purely by the state
		// string let stale-Flagged sessions surface in the wrong tab (shows
		// "✓ OK" but appears under Flagged, or vice versa). Flagged is
		// treated as authoritative here: "flagged" tab = Flagged==true OR
		// state=="flagged"; "completed" tab explicitly excludes anything
		// still marked Flagged even if its state string says otherwise.
		if stateFilter == "flagged" {
			if !sess.Flagged && state != "flagged" {
				continue
			}
		} else if stateFilter == "completed" {
			if state != "completed" || sess.Flagged {
				continue
			}
		} else if stateFilter != "" && state != stateFilter {
			continue
		}
		if playerFilter != "" && !strings.Contains(
			strings.ToLower(sess.PlayerID+sess.Nickname),
			strings.ToLower(playerFilter),
		) {
			continue
		}

		out = append(out, sessionOut{
			SessionID:   sess.SessionID,
			PlayerID:    sess.PlayerID,
			Nickname:    sess.Nickname,
			State:       state,
			ClientScore: sess.ClientScore,
			ServerScore: sess.ServerScore,
			Ticks:       sess.Ticks,
			Char:        sess.Char,
			GyroActive:  sess.GyroActive,
			Flagged:     sess.Flagged,
			Reason:      sess.Reason,
			HasLog:      bool(sess.HasLog),
			CreatedAt:   sess.CreatedAt,
			SubmittedAt: sess.SubmittedAt,
			ElapsedSec:  elapsed,
		})
		if len(out) >= limit {
			break
		}
	}
	writeJSON(ctx, 200, map[string]any{"sessions": out, "count": len(out)})
}

func (s *Server) handleAdminTestReplay(ctx *fasthttp.RequestCtx) {
	var req struct {
		SessionID string `json:"session_id"`
	}
	if err := json.Unmarshal(ctx.PostBody(), &req); err != nil {
		writeErr(ctx, 400, "bad_json")
		return
	}
	sess, err := s.Store.Get(req.SessionID)
	if err != nil || sess.Log == "" {
		writeErr(ctx, 404, "session_not_found_or_no_log")
		return
	}
	raw, decErr := base64.StdEncoding.DecodeString(sess.Log)
	if decErr != nil {
		writeErr(ctx, 400, "bad_replay_log")
		return
	}
	log.Printf("[ADMIN_REPLAY] session=%s raw_bytes=%d", sess.SessionID[:min8(sess.SessionID)], len(raw))
	result, simErr := game.SimulateReplay(sess.Log, sess.Seed, sess.Char, sess.GyroActive, 120, sess.PlayerSeed)
	if simErr != nil {
		log.Printf("[ADMIN_REPLAY] sim_error session=%s err=%v", sess.SessionID[:min8(sess.SessionID)], simErr)
		writeErr(ctx, 500, "sim_error")
		return
	}
	writeJSON(ctx, 200, map[string]any{
		"session_id":   sess.SessionID,
		"client_score": sess.ClientScore,
		"server_score": result.ServerScore,
		"ticks":        result.Ticks,
		"kills":        result.QuestKills,
		"platforms":    result.QuestPlatforms,
	})
}

// GET /backend/admin/worker-status — persistent worker pool durumu
func (s *Server) handleAdminWorkerStatus(ctx *fasthttp.RequestCtx) {
	ws := game.WorkerPoolStatus()

	// replay_failed session'larını da listele
	all := s.Store.ListSummaries(false, 0)
	type failedSummary struct {
		SessionID   string `json:"session_id"`
		PlayerID    string `json:"player_id"`
		Nickname    string `json:"nickname"`
		ClientScore int    `json:"client_score"`
		ReplayError string `json:"replay_error"`
		SubmittedAt int64  `json:"submitted_at"`
	}
	failed := make([]failedSummary, 0)
	for _, sess := range all {
		if sess.State == models.StateReplayFailed {
			failed = append(failed, failedSummary{
				SessionID:   sess.SessionID,
				PlayerID:    sess.PlayerID,
				Nickname:    sess.Nickname,
				ClientScore: sess.ClientScore,
				ReplayError: sess.ReplayError,
				SubmittedAt: sess.SubmittedAt,
			})
		}
	}
	// En yeni önce
	slices.SortFunc(failed, func(a, b failedSummary) int {
		return cmp.Compare(b.SubmittedAt, a.SubmittedAt)
	})

	writeJSON(ctx, 200, map[string]any{
		"worker_pool":     ws,
		"failed_sessions": failed,
		"failed_count":    len(failed),
	})
}

// POST /backend/admin/replay-retry/{session_id} — başarısız replay'i manuel tekrar simüle et
func (s *Server) handleAdminReplayRetry(ctx *fasthttp.RequestCtx) {
	sessionID := ctx.UserValue("session_id").(string)
	sess, err := s.Store.Get(sessionID)
	if err != nil {
		writeErr(ctx, 404, "session_not_found")
		return
	}
	if sess.Log == "" {
		writeErr(ctx, 400, "no_replay_log")
		return
	}

	log.Printf("[REPLAY_RETRY] admin manual retry session=%s", sessionID[:min8(sessionID)])

	result, simErr := game.SimulateReplayFast(sess.Log, sess.Seed, sess.Char, sess.GyroActive, game.ReplayTimeoutSec(sess.Ticks), sess.PlayerSeed)
	if simErr != nil {
		log.Printf("[REPLAY_RETRY] failed session=%s err=%v", sessionID[:min8(sessionID)], simErr)
		sess.ReplayError = simErr.Error()
		_ = s.Store.Save(sess)
		writeErr(ctx, 500, "sim_error")
		return
	}

	wasUnverified := sess.ServerScore == 0
	simFlagged, simReason := game.ParseFlagReason(sess.ClientScore, result.ServerScore, s.Store.ScoreMismatchTolerance())
	sess.ServerScore    = result.ServerScore
	sess.TotalKills     = result.QuestKills
	sess.TotalPlatforms = result.QuestPlatforms
	sess.CoinsCollected = result.QuestCoins
	sess.ReplayError    = ""
	if simFlagged {
		sess.CoinsCollected = 0
		sess.Flagged = true
		sess.Reason  = simReason
		sess.State   = models.StateFlagged
		game.ArchiveFailedReplay(
			game.ArchiveFailedReplayDefaultDir(),
			sessionID,
			strconv.FormatInt(sess.Seed, 10),
			sess.Char,
			strconv.FormatInt(sess.PlayerSeed, 10),
			sess.Log,
			"score_mismatch",
			simReason,
			map[string]any{
				"client_score": sess.ClientScore,
				"server_score": result.ServerScore,
				"ticks":        sess.Ticks,
				"trigger":      "admin_manual_retry",
			},
		)
	} else {
		// Must also clear Flagged here, not just State — leaving Flagged=true
		// stuck while State flips to "completed" is exactly the kind of
		// desync that made sessions show up in the wrong admin tab (State
		// and Flagged disagreeing with each other; see the "flagged" query
		// filter fix in handleAdminSessions below).
		sess.Flagged = false
		sess.Reason  = ""
		sess.State   = models.StateCompleted
	}
	_ = s.Store.Save(sess)

	// Credit verified quest progress, chests, coins, and boss rewards if this
	// session had never been verified before (idempotent: won't double-pay if
	// retried again later).
	if wasUnverified && !simFlagged && sess.PlayerID != "" {
		clampedBosses, clampedChests := ClampReplayVerifiedRewards(result.ServerScore, sess.Ticks, result.QuestBossesDefeated, result.QuestChestsFound)
		result.QuestBossesDefeated = clampedBosses
		result.QuestChestsFound = clampedChests
		if result.QuestHasResult {
			if quests, qerr := s.Store.GetOrCreatePlayerQuests(sess.PlayerID); qerr == nil {
				s.Store.UpdateQuestProgressFromReplay(sess.PlayerID, result, quests)
			}
		}
		if clampedChests > 0 {
			_, _ = s.Store.AddChests(sess.PlayerID, clampedChests)
		}
		if result.QuestCoins > 0 {
			_, _ = s.Store.AddNIMBalance(sess.PlayerID, result.QuestCoins)
			if s.Store.CanEarnNIM(sess.PlayerID) {
				coinRate := s.Store.CoinNIMRate()
				requestedNIM := float64(result.QuestCoins) * coinRate
				if requestedNIM > 0 {
					_, _ = s.Store.QueueRewardCapped(sess.PlayerID, requestedNIM, result.QuestCoins)
				}
			}
		}
		if clampedBosses > 0 {
			bossKillRate := s.Store.BossKillRewardNIM()
			bossTotalNIM := float64(clampedBosses) * bossKillRate
			if bossTotalNIM > 0 {
				if balAdd := int(math.Round(bossTotalNIM)); balAdd > 0 {
					_, _ = s.Store.AddNIMBalance(sess.PlayerID, balAdd)
				}
				if s.Store.CanEarnNIM(sess.PlayerID) {
					_, _ = s.Store.QueueReward(sess.PlayerID, bossTotalNIM, fmt.Sprintf("boss_kill:count=%d", clampedBosses))
				}
			}
		}
	}

	log.Printf("[REPLAY_RETRY] done session=%s server_score=%d flagged=%v", sessionID[:min8(sessionID)], result.ServerScore, simFlagged)
	writeJSON(ctx, 200, map[string]any{
		"ok":           true,
		"session_id":   sessionID,
		"server_score": result.ServerScore,
		"client_score": sess.ClientScore,
		"flagged":      simFlagged,
		"reason":       simReason,
	})
}