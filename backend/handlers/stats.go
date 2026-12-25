package handlers

// stats.go — Player stats, leaderboard ve winners HTTP handler'ları
//
// Endpoint'ler:
//   GET  /bj/stats                   → oyuncu özeti (skor, cap, quest, rank)
//   GET  /bj/stats/leaderboard       → sayfalı leaderboard
//   GET  /bj/stats/winners           → geçmiş dönem kazananları
//   GET  /bj/stats/periods           → aktif günlük/haftalık period key'leri

import (
	"cmp"
	"encoding/json"
	"log"
	"slices"
	"strconv"
	"time"

	"github.com/valyala/fasthttp"

	"nimjump-backend/game"
	"nimjump-backend/models"
)

type lbRespKey struct {
	periodType string
	period     string
	limit      int
	offset     int
}

type lbRespCacheEntry struct {
	version  uint64
	raw      []byte
	cachedAt time.Time
}

const lbRespCacheTTL = 15 * time.Second

// GET /bj/stats?player_id=xxx[&period_type=daily|weekly|alltime][&period=2026-06-28]
//
// player_id zorunlu değildir; auth token mevcutsa oradan alınır.
func (s *Server) handleStats(ctx *fasthttp.RequestCtx) {
	playerID := string(ctx.QueryArgs().Peek("player_id"))
	if playerID == "" {
		playerID = s.tokenPlayerID(ctx)
	}
	if playerID == "" {
		writeErr(ctx, 400, "player_id required")
		return
	}

	periodType := string(ctx.QueryArgs().Peek("period_type"))
	if periodType == "" {
		periodType = "daily"
	}
	period := string(ctx.QueryArgs().Peek("period"))
	if period == "" {
		daily, weekly := game.CurrentPeriods()
		switch periodType {
		case "weekly":
			period = weekly
		case "alltime":
			period = ""
		default:
			period = daily
		}
	}

	// ── Session istatistikleri ────────────────────────────────────────────────
	sessions := s.Store.ListPlayerSummaries(playerID)
	var bestScore, totalGames, totalTicks, totalKills, totalPlatforms int
	var lastPlayedAt int64
	var bestSessionID string

	type recentGame struct {
		SessionID   string `json:"session_id"`
		ServerScore int    `json:"server_score"`
		ClientScore int    `json:"client_score"`
		Ticks       int    `json:"ticks"`
		Char        int    `json:"char"`
		Flagged     bool   `json:"flagged"`
		Reason      string `json:"reason,omitempty"`
		SubmittedAt int64  `json:"submitted_at"`
	}
	var recentGames []recentGame

	for _, sess := range sessions {
		if sess.PlayerID != playerID {
			continue
		}
		totalGames++
		totalTicks += sess.Ticks
		totalKills += sess.TotalKills
		totalPlatforms += sess.TotalPlatforms
		displayScore := sess.ServerScore
		if displayScore <= 0 {
			displayScore = sess.ClientScore
		}
		if !sess.Flagged && displayScore > bestScore {
			bestScore = displayScore
			bestSessionID = sess.SessionID
		}
		if sess.SubmittedAt > lastPlayedAt {
			lastPlayedAt = sess.SubmittedAt
		}
		recentGames = append(recentGames, recentGame{
			SessionID:   sess.SessionID,
			ServerScore: sess.ServerScore,
			ClientScore: sess.ClientScore,
			Ticks:       sess.Ticks,
			Char:        sess.Char,
			Flagged:     sess.Flagged,
			Reason:      sess.Reason,
			SubmittedAt: sess.SubmittedAt,
		})
	}
	// En yeni oyun en üstte — submitted_at desc
	slices.SortFunc(recentGames, func(a, b recentGame) int {
		return cmp.Compare(b.SubmittedAt, a.SubmittedAt)
	})
	// FIX: 10 → 5. "Recent games" artık sadece en yeni 5 oyunu döndürüyor.
	if len(recentGames) > 5 {
		recentGames = recentGames[:5]
	}

	// ── Nickname ──────────────────────────────────────────────────────────────
	nick := ""
	if pn, err := s.Store.GetNickname(playerID); err == nil && pn != nil {
		nick = pn.Nickname
	}

	// ── Leaderboard sıralaması ────────────────────────────────────────────────
	// Use PlayerRankForPeriod (reads cached ranked summaries with ZERO map or
	// BadgerDB nickname allocations).
	rank := s.Store.PlayerRankForPeriod(periodType, period, playerID)

	// ── Daily earn cap ────────────────────────────────────────────────────────
	capStats := s.Store.GetDailyCapStats(playerID)

	// ── Quest özeti (bugün) ───────────────────────────────────────────────────
	// Read-only DailyQuests so unauthenticated/guest stats lookups never write
	// pq:guest_* records into BadgerDB.
	day := time.Now().In(game.UTC3).Format("2006-01-02")
	quests := s.Store.DailyQuests(playerID)
	progresses := s.Store.AllProgress(playerID, day)

	completedCount, claimedCount := 0, 0
	for _, p := range progresses {
		if p.Completed {
			completedCount++
		}
		if p.ClaimedAt != 0 {
			claimedCount++
		}
	}
	var pendingRewardNIM float64
	for _, p := range progresses {
		if p.Completed && p.ClaimedAt == 0 {
			pendingRewardNIM += p.RewardNIM
		}
	}

	// ── Toplam kazanım (gönderilmiş ödüller) ─────────────────────────────────
	var totalEarnedNIM float64
	if rewards, err := s.Store.ListRewardsByPlayer(playerID, 100); err == nil {
		for _, r := range rewards {
			if r.Status == models.RewardSent {
				totalEarnedNIM += r.AmountNIM
			}
		}
	}

	log.Printf("[STATS] player=%s score=%d games=%d rank=%d cap=%.2f/%.2f",
		playerID[:min8(playerID)], bestScore, totalGames, rank,
		capStats.EarnedToday, capStats.Cap)

	// Single source of truth (handlers/origin.go) — never a per-file hardcoded
	// default that could go stale and leak into every link via set_game_url.
	gURL := gameURL()

	// ── Daily login streak ──────────────────────────────────────────────────
	streak := s.Store.GetStreak(playerID)


	writeJSON(ctx, 200, map[string]any{
		"streak": streak.Count,
		"player_id":       playerID,
		"nickname":        nick,
		"best_score":      bestScore,
		"best_session_id": bestSessionID,
		"game_url":        gURL,
		"total_games":     totalGames,
		"total_ticks":     totalTicks,
		"total_kills":     totalKills,
		"total_platforms": totalPlatforms,
		"last_played":     lastPlayedAt,
		"rank":            rank,
		"period":          period,
		"period_type":     periodType,
		"daily_cap":       capStats,
		"recent_games":    recentGames,
		"quests": map[string]any{
			"total":              len(quests),
			"completed":          completedCount,
			"claimed":            claimedCount,
			"pending_reward_nim": pendingRewardNIM,
			"day":                day,
		},
		"total_earned_nim": totalEarnedNIM,
		"server_time":      time.Now().Unix(),
	})
}

// GET /bj/stats/leaderboard
//
//	?period_type=daily|weekly|alltime
//	&period=2026-06-28          (yoksa aktif dönem)
//	&limit=10                   (max 100)
//	&offset=0
//	&player_id=NQ...            (self entry için; token'dan da alınır)
func (s *Server) handleLeaderboard(ctx *fasthttp.RequestCtx) {
	periodType := string(ctx.QueryArgs().Peek("period_type"))
	period := string(ctx.QueryArgs().Peek("period"))

	// Compat: the game client sends the TYPE (daily/weekly/alltime) as
	// `period`, and never sends `period_type` at all. Without this,
	// period_type always fell through to the "daily" default below
	// regardless of what the client asked for — so requesting
	// period=weekly silently returned the daily leaderboard. If
	// period_type is absent/empty but period looks like a type value,
	// treat it as the type and clear period so the block below resolves
	// it to the real current day/week key.
	if periodType == "" {
		switch period {
		case "daily", "weekly", "alltime":
			periodType = period
			period = ""
		}
	}
	if periodType == "" {
		periodType = "daily"
	}

	if period == "" && periodType != "alltime" {
		daily, weekly := game.CurrentPeriods()
		if periodType == "weekly" {
			period = weekly
		} else {
			period = daily
		}
	}

	limit := 10
	if raw := ctx.QueryArgs().Peek("limit"); len(raw) > 0 {
		if v, err := strconv.Atoi(string(raw)); err == nil && v > 0 && v <= 100 {
			limit = v
		}
	}
	offset := 0
	if raw := ctx.QueryArgs().Peek("offset"); len(raw) > 0 {
		if v, err := strconv.Atoi(string(raw)); err == nil && v >= 0 {
			offset = v
		}
	}

	selfPlayerID := string(ctx.QueryArgs().Peek("player_id"))
	if selfPlayerID == "" {
		selfPlayerID = s.tokenPlayerID(ctx)
	}

	// Pre-marshaled JSON byte cache: if no self entry needs to be appended
	// outside the requested page (guest, unranked player, or player already
	// inside [offset+1 .. offset+limit]), the response is byte-identical to
	// the public page and can be served directly without BadgerDB lookups or
	// JSON marshaling. Invalidated immediately via Store.LeaderboardVersion()
	// on score submit, delete, reset, nickname change, or config change.
	usePublicCache := selfPlayerID == ""
	if !usePublicCache {
		rank := s.Store.PlayerRankForPeriod(periodType, period, selfPlayerID)
		if rank == 0 || (rank > offset && rank <= offset+limit) {
			usePublicCache = true
		}
	}

	lbVer := s.Store.LeaderboardVersion()
	cacheKey := lbRespKey{
		periodType: periodType,
		period:     period,
		limit:      limit,
		offset:     offset,
	}
	if usePublicCache {
		now := time.Now()
		s.lbRespCacheMu.RLock()
		if cached, ok := s.lbRespCache[cacheKey]; ok && cached.version == lbVer && now.Sub(cached.cachedAt) < lbRespCacheTTL {
			raw := cached.raw
			s.lbRespCacheMu.RUnlock()
			ctx.SetContentType("application/json")
			ctx.SetStatusCode(200)
			ctx.Response.SetBodyRaw(raw)
			return
		}
		s.lbRespCacheMu.RUnlock()
	}

	querySelf := selfPlayerID
	if usePublicCache {
		querySelf = ""
	}
	entries, err := s.Store.GetLeaderboardPaged(periodType, period, limit, offset, querySelf)
	if err != nil {
		writeErr(ctx, 500, "leaderboard_error")
		return
	}
	if entries == nil {
		entries = []game.LBEntry{}
	}

	// enabled — daily/weekly can be turned off from the admin panel; alltime
	// is always on. Client uses this to decide whether to show the tab.
	appCfg := s.Store.GetAppConfig()
	enabled := true
	switch periodType {
	case "daily":
		enabled = appCfg.DailyLeaderboardEnabled
	case "weekly":
		enabled = appCfg.WeeklyLeaderboardEnabled
	}

	raw, merr := json.Marshal(struct {
		Entries    []game.LBEntry `json:"entries"`
		Period     string         `json:"period"`
		PeriodType string         `json:"period_type"`
		Limit      int            `json:"limit"`
		Offset     int            `json:"offset"`
		Count      int            `json:"count"`
		Enabled    bool           `json:"enabled"`
	}{
		Entries:    entries,
		Period:     period,
		PeriodType: periodType,
		Limit:      limit,
		Offset:     offset,
		Count:      len(entries),
		Enabled:    enabled,
	})
	if merr != nil {
		writeErr(ctx, 500, "marshal_error")
		return
	}

	if usePublicCache {
		s.lbRespCacheMu.Lock()
		if s.lbRespCache == nil || len(s.lbRespCache) >= 32 {
			s.lbRespCache = make(map[lbRespKey]lbRespCacheEntry)
		}
		s.lbRespCache[cacheKey] = lbRespCacheEntry{
			version:  lbVer,
			raw:      raw,
			cachedAt: time.Now(),
		}
		s.lbRespCacheMu.Unlock()
	}

	ctx.SetContentType("application/json")
	ctx.SetStatusCode(200)
	ctx.Response.SetBodyRaw(raw)
}

// GET /bj/stats/periods
// Frontend'in "aktif dönem nedir" sorusunu tek yerden cevaplaması için.
func (s *Server) handleStatsPeriods(ctx *fasthttp.RequestCtx) {
	daily, weekly := game.CurrentPeriods()
	now := time.Now().In(game.UTC3)

	// Bir sonraki gün sonu (UTC+3 gece yarısı)
	nextDay := time.Date(now.Year(), now.Month(), now.Day()+1, 0, 0, 0, 0, game.UTC3)

	// Haftanın bir sonraki pazartesisi
	daysUntilMonday := (8 - int(now.Weekday())) % 7
	if daysUntilMonday == 0 {
		daysUntilMonday = 7
	}
	nextWeek := time.Date(now.Year(), now.Month(), now.Day()+daysUntilMonday, 0, 0, 0, 0, game.UTC3)

	writeJSON(ctx, 200, map[string]any{
		"daily":            daily,
		"weekly":           weekly,
		"daily_resets_at":  nextDay.Unix(),
		"weekly_resets_at": nextWeek.Unix(),
		"server_time":      now.Unix(),
		"timezone":         "UTC+3",
	})
}