package handlers

// streak.go — claimable 7-day chest + NIM daily login streak reward endpoints.
//
// GET  /backend/streak/status — read-only 7-day calendar + today's claim status + reset_at
// POST /backend/streak/claim  — claims today's chests + NIM and returns updated profile

import (
	"log"

	"github.com/valyala/fasthttp"

	"nimjump-backend/game"
)

// GET /backend/streak/status
func (s *Server) handleStreakStatus(ctx *fasthttp.RequestCtx) {
	playerID := s.tokenPlayerID(ctx)
	if playerID == "" {
		writeErr(ctx, 401, "auth_required")
		return
	}
	st, err := s.Store.GetStreakClaimStatusDetailed(playerID)
	if err != nil {
		log.Printf("[STREAK_STATUS] player=%s err=%v", playerID[:min8(playerID)], err)
		writeErr(ctx, 500, "streak_status_error")
		return
	}

	calendar := s.Store.GetStreakCalendar()
	for i := range calendar {
		calendar[i].NIM = int(s.Store.ComputeStreakReward(st.StreakDay-st.CycleDay+i+1))
	}
	writeJSON(ctx, 200, map[string]any{
		"ok":                       true,
		"streak_day":               st.StreakDay,
		"cycle_day":                st.CycleDay,
		"claimable_chests":         st.ClaimableChests,
		"claimable_nim":            st.ClaimableNIM,
		"next_day_chests":          st.NextDayChests,
		"next_day_nim":             st.NextDayNIM,
		"already_claimed":          st.AlreadyClaimed,
		"reset_at":                 st.ResetAt,
		"calendar":                 calendar,
		"reward_base_nim":          s.Store.StreakRewardBaseNIM(),
		"reward_extra_per_day_nim": s.Store.StreakRewardExtraPerDayNIM(),
		"reward_max_nim":           s.Store.StreakRewardMaxNIM(),
	})
}

// POST /backend/streak/claim
func (s *Server) handleStreakClaim(ctx *fasthttp.RequestCtx) {
	playerID := s.tokenPlayerID(ctx)
	if playerID == "" {
		writeErr(ctx, 401, "auth_required")
		return
	}

	release, ok := game.TryClaimStreakLock(playerID)
	if !ok {
		writeErr(ctx, 409, "claim_in_progress")
		return
	}
	defer release()

	ip := realClientIP(ctx)
	result, err := s.Store.ClaimStreakReward(playerID, ip)
	if err != nil {
		log.Printf("[STREAK_CLAIM] player=%s err=%v", playerID[:min8(playerID)], err)
		writeErr(ctx, 500, "streak_claim_error")
		return
	}

	if result.AlreadyClaimed {
		writeJSON(ctx, 409, map[string]any{
			"ok":         false,
			"error":      "already_claimed",
			"streak_day": result.Day,
			"cycle_day":  result.CycleDay,
		})
		return
	}
	if result.NoActiveStreak {
		writeJSON(ctx, 409, map[string]any{
			"ok":         false,
			"error":      "no_active_streak",
			"streak_day": result.Day,
		})
		return
	}
	if result.BlockedIPLimit {
		writeJSON(ctx, 429, map[string]any{
			"ok":         false,
			"error":      "ip_account_limit",
			"streak_day": result.Day,
		})
		return
	}

	log.Printf("[STREAK_CLAIM] ok player=%s day=%d chests=%d nim=%.5f",
		playerID[:min8(playerID)], result.Day, result.Chests, result.AmountNIM)
	writeJSON(ctx, 200, map[string]any{
		"ok":            true,
		"streak_day":    result.Day,
		"cycle_day":     result.CycleDay,
		"reward_chests": result.Chests,
		"reward_nim":    result.AmountNIM,
		"payout_status": result.PayoutStatus, "reward_id": result.RewardID, "queued_nim": result.QueuedNIM,
		"profile": s.BuildClientProfile(playerID),
	})
}
