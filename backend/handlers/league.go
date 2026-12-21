package handlers

// league.go — Weekly League status and milestone claim HTTP handlers.

import (
	"encoding/json"
	"log"

	"github.com/valyala/fasthttp"
)

// GET /backend/league/status
func (s *Server) handleLeagueStatus(ctx *fasthttp.RequestCtx) {
	playerID := s.tokenPlayerID(ctx)
	if playerID == "" {
		playerID = string(ctx.QueryArgs().Peek("player_id"))
	}
	writeJSON(ctx, 200, map[string]any{
		"ok":     true,
		"league": s.Store.GetWeeklyLeagueStatus(playerID),
	})
}

// POST /backend/league/claim?tier_id=bronze (or JSON body {"tier_id":"bronze"})
func (s *Server) handleLeagueClaim(ctx *fasthttp.RequestCtx) {
	playerID := s.tokenPlayerID(ctx)
	if playerID == "" {
		writeErr(ctx, 401, "auth_required")
		return
	}

	tierID := string(ctx.QueryArgs().Peek("tier_id"))
	if tierID == "" && len(ctx.PostBody()) > 0 {
		var body struct {
			TierID string `json:"tier_id"`
		}
		_ = json.Unmarshal(ctx.PostBody(), &body)
		tierID = body.TierID
	}
	if tierID == "" {
		writeErr(ctx, 400, "tier_id_required")
		return
	}

	tier, status, err := s.Store.ClaimWeeklyLeagueTier(playerID, tierID)
	if err != nil {
		switch err.Error() {
		case "unknown_tier":
			writeErr(ctx, 400, "unknown_tier")
		case "tier_locked":
			writeErr(ctx, 403, "tier_locked")
		case "already_claimed":
			writeErr(ctx, 409, "already_claimed")
		default:
			log.Printf("[LEAGUE] claim error player=%s tier=%s err=%v", playerID[:min8(playerID)], tierID, err)
			writeErr(ctx, 500, "league_claim_failed")
		}
		return
	}

	writeJSON(ctx, 200, map[string]any{
		"ok":            true,
		"tier_id":       tier.ID,
		"tier_name":     tier.Name,
		"reward_chests": tier.Chests,
		"reward_nim":    tier.NIM,
		"league":        status,
		"profile":       s.BuildClientProfile(playerID),
	})
}
