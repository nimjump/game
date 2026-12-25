package handlers

import (
	"encoding/base64"
	"encoding/json"
	"fmt"
	"log"
	"math"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/fasthttp/router"
	"github.com/valyala/fasthttp"

	"nimjump-backend/game"
	"nimjump-backend/models"
)

var startEpoch = time.Now().Unix()

// ── Per-player replay-verification concurrency cap ──────────────────────────
//
// BUG FIX (security audit — DoS): the replay-verifier worker pool defaults to
// just 2 concurrent Godot processes, each of which can legitimately take up
// to ReplayTimeoutSec (600s, × up to 3 retry attempts). Before this fix,
// nothing stopped a single authenticated account from bursting many
// submissions (the generic rate limiter alone allows a burst of 45 requests)
// and saturating the entire pool by itself, starving every other player's
// submissions behind an unbounded blocking channel send. Capping how many of
// ONE player's submissions can be simulating at once (independent of the
// tick-count/size limits already in place) closes the "one account queues
// everyone else out" version of this — this is a fairness/availability
// guard, not a payout-integrity one (those are separately enforced).
//
// Raised from 2 to 15 by request — still a real cap (a single account still
// can't queue unbounded submissions), just generous enough that no legitimate
// player realistically hits it; the shared worker pool's own limited job
// channel (see game.GetWorkerPool, default 2 concurrent Godot processes) is
// still the actual bottleneck/backpressure for total system throughput —
// this constant only ever protects OTHER players from ONE account hogging
// that shared pool, not the reverse.
const maxReplayInFlightPerPlayer = 15

var (
	replayInFlightMu       sync.Mutex
	replayInFlightByPlayer = map[string]int{}
)

// tryClaimReplaySlot reserves one of this player's limited concurrent replay-
// verification slots. Returns false (claims nothing) if they're already at
// the cap.
func tryClaimReplaySlot(playerID string) bool {
	replayInFlightMu.Lock()
	defer replayInFlightMu.Unlock()
	if replayInFlightByPlayer[playerID] >= maxReplayInFlightPerPlayer {
		return false
	}
	replayInFlightByPlayer[playerID]++
	return true
}

// releaseReplaySlot must be called exactly once for every successful
// tryClaimReplaySlot, regardless of how the verification goroutine exits
// (success, failure, or an early return) — always via `defer` right after
// claiming.
func releaseReplaySlot(playerID string) {
	replayInFlightMu.Lock()
	defer replayInFlightMu.Unlock()
	if replayInFlightByPlayer[playerID] > 0 {
		replayInFlightByPlayer[playerID]--
		if replayInFlightByPlayer[playerID] == 0 {
			delete(replayInFlightByPlayer, playerID)
		}
	}
}

type Server struct {
	Store *game.Store
	rl    *RateLimiter

	devModeCacheMu  sync.RWMutex
	devModeCacheRaw []byte
	devModeCacheAt  time.Time
	devModeCacheVer uint64

	prizesCacheMu  sync.RWMutex
	prizesCacheRaw []byte
	prizesCacheVer uint64

	lbRespCacheMu sync.RWMutex
	lbRespCache   map[lbRespKey]lbRespCacheEntry
}

func (s *Server) Register(r *router.Router) {
	s.rl = NewRateLimiter()

	// isAuthed: is Authorization header present? (we don't validate the token here,
	// that's done inside the handler. We only determine the tier — authed tier is generous.)
	isAuthed := func(ctx *fasthttp.RequestCtx) bool {
		return len(ctx.Request.Header.Peek("Authorization")) > 7 // "Bearer " + en az 1 char
	}
	rl := func(h fasthttp.RequestHandler) fasthttp.RequestHandler {
		return s.rl.Middleware(h, isAuthed)
	}

	// Admin login — no auth required to reach these (this IS the auth).
	// SECURITY: uses the dedicated LoginMiddleware, NOT the generic rl()
	// wrapper — rl()'s guest/authed tier is decided purely by whether an
	// Authorization header is present (never validated at that layer), so a
	// brute-forcer could send a throwaway Bearer header to buy the 15/s
	// "authed" tier instead of 5/s guest. LoginMiddleware ignores that split
	// entirely and enforces a much stricter dedicated per-IP bucket
	// (~1 attempt/5s) that can't be bypassed the same way. The credential
	// check itself is already constant-time (see handleAdminLogin).
	r.POST("/backend/admin/login", s.rl.LoginMiddleware(s.handleAdminLogin))
	r.POST("/backend/admin/logout", s.handleAdminLogout)
	r.GET("/backend/admin/me", s.handleAdminMe)

	// Admin endpoints — exposed to the public internet, so every one of
	// these is protected by a session cookie (see admin_session.go; set
	// via POST /backend/admin/login, checked against ADMIN_USERNAME /
	// ADMIN_PASSWORD). They bypass rate limiting (only admins use these).
	r.GET("/backend/developer-mode", rl(s.handleDeveloperModeGet)) // public, read-only — no auth needed
	r.POST("/backend/admin/developer-mode", s.requireAdminSession(s.handleDeveloperModeSet))
	r.POST("/backend/admin/prizes", s.requireAdminSession(s.handleAdminSetPrizes))
	// GET mirror of the public /backend/leaderboard/prizes below, same
	// app_sig problem as the replay route: the public path requires the
	// game client's HMAC signature (see appsig.go), which the admin panel
	// can't produce. Admin's PrizesCard used to call the public path
	// directly, got app_signature_invalid, and — because its component body
	// is `if (!cfg) return null`, cfg never got set — the entire "how much
	// to pay out daily/weekly" editor silently rendered as nothing, with no
	// visible error. This exempts it via the admin session gate instead.
	r.GET("/backend/admin/prizes", s.requireAdminSession(s.handleLeaderboardPrizes))
	r.POST("/backend/admin/snapshot", s.requireAdminSession(s.handleAdminSnapshot))
	r.POST("/backend/admin/nimiq-config", s.requireAdminSession(s.handleAdminNimiqConfig))
	r.GET("/backend/admin/nimiq-config", s.requireAdminSession(s.handleAdminNimiqConfigGet))
	r.GET("/backend/admin/nimiq-balance", s.requireAdminSession(s.handleAdminNimiqBalance))
	r.GET("/backend/admin/rewards", s.requireAdminSession(s.handleAdminRewards))
	r.POST("/backend/admin/rewards/retry", s.requireAdminSession(s.handleAdminRetryRewards))
	r.POST("/backend/admin/test-telegram", s.requireAdminSession(s.handleAdminTestTelegram))
	r.GET("/backend/admin/devices", s.requireAdminSession(s.handleAdminDevices))
	r.GET("/backend/admin/devices/{device_id}", s.requireAdminSession(s.handleAdminDevice))
	r.POST("/backend/admin/test-replay", s.requireAdminSession(s.handleAdminTestReplay))
	r.GET("/backend/admin/overview", s.requireAdminSession(s.handleAdminOverview))
	r.GET("/backend/admin/sessions", s.requireAdminSession(s.handleAdminSessions))
	r.GET("/backend/admin/worker-status", s.requireAdminSession(s.handleAdminWorkerStatus))
	r.POST("/backend/admin/replay-retry/{session_id}", s.requireAdminSession(s.handleAdminReplayRetry))
	r.GET("/backend/admin/client-logs", s.requireAdminSession(s.handleAdminClientLogs))
	r.DELETE("/backend/admin/client-logs", s.requireAdminSession(s.handleAdminDeleteClientLogs))
	r.GET("/backend/admin/replay-failed", s.requireAdminSession(s.handleAdminReplayFailed))
	r.GET("/backend/admin/player", s.requireAdminSession(s.handleAdminPlayer))
	r.GET("/backend/admin/players", s.requireAdminSession(s.handleAdminPlayersList))
	r.GET("/backend/admin/streaks", s.requireAdminSession(s.handleAdminStreaks))
	r.POST("/backend/admin/session/{session_id}", s.requireAdminSession(s.handleAdminSessionPatch))
	r.GET("/backend/admin/analytics", s.requireAdminSession(s.handleAdminAnalytics))

	// App config — leaderboard on/off, update lock, replay binary upload
	r.GET("/backend/admin/config", s.requireAdminSession(s.handleAdminGetConfig))
	r.POST("/backend/admin/config", s.requireAdminSession(s.handleAdminSetConfig))
	r.POST("/backend/admin/update-active", s.requireAdminSession(s.handleAdminSetUpdateActive))
	r.GET("/backend/admin/device-breakdown", s.requireAdminSession(s.handleAdminDeviceBreakdown))
	r.GET("/backend/admin/country-breakdown", s.requireAdminSession(s.handleAdminCountryBreakdown))
	r.GET("/backend/admin/quest-pool", s.requireAdminSession(s.handleAdminQuestPool))
	r.POST("/backend/admin/quest-reward", s.requireAdminSession(s.handleAdminSetQuestReward))
	r.POST("/backend/admin/quest-target", s.requireAdminSession(s.handleAdminSetQuestTarget))
	r.POST("/backend/admin/replays/clear-all", s.requireAdminSession(s.handleAdminClearAllReplays))
	r.GET("/backend/admin/leaderboard", s.requireAdminSession(s.handleAdminLeaderboard))
	r.POST("/backend/admin/leaderboard/reset", s.requireAdminSession(s.handleAdminLeaderboardReset))
	r.GET("/backend/admin/replay-binary", s.requireAdminSession(s.handleAdminReplayBinaryStatus))
	r.POST("/backend/admin/replay-binary", s.requireAdminSession(s.handleAdminReplayBinaryUpload))
	r.POST("/backend/admin/replay-binary/delete", s.requireAdminSession(s.handleAdminReplayBinaryDelete))

	// Database tab — key-prefix category overview/clear + failed-replay archive
	r.GET("/backend/admin/database", s.requireAdminSession(s.handleAdminDatabaseOverview))
	r.POST("/backend/admin/database/clear", s.requireAdminSession(s.handleAdminDatabaseClear))
	r.GET("/backend/admin/backup", s.requireAdminSession(s.handleAdminBackupStatus))
	r.GET("/backend/admin/backup/list", s.requireAdminSession(s.handleAdminBackupList))
	r.POST("/backend/admin/backup/run", s.requireAdminSession(s.handleAdminBackupRun))
	r.POST("/backend/admin/backup/restore", s.requireAdminSession(s.handleAdminBackupRestore))
	r.GET("/backend/admin/failed-replay-archive", s.requireAdminSession(s.handleAdminFailedReplayArchiveList))
	r.GET("/backend/admin/failed-replay-archive/{id}/download", s.requireAdminSession(s.handleAdminFailedReplayArchiveDownload))

	// Golden replays — pinned reference replays used to catch determinism
	// regressions (a code/binary change silently altering simulation
	// results) before they show up as real player flags.
	r.GET("/backend/admin/golden-replays", s.requireAdminSession(s.handleAdminGoldenList))
	r.POST("/backend/admin/golden-replays", s.requireAdminSession(s.handleAdminGoldenSave))
	r.POST("/backend/admin/golden-replays/delete", s.requireAdminSession(s.handleAdminGoldenDelete))
	r.POST("/backend/admin/golden-replays/self-test", s.requireAdminSession(s.handleAdminGoldenSelfTest))

	// Static determinism lint — scans game/scripts/*.gd for known
	// determinism-breaking patterns (bare RNG, wall-clock time, hard free(),
	// array mutation during iteration). See backend/game/determinism_lint.go.
	r.GET("/backend/admin/determinism-lint", s.requireAdminSession(s.handleAdminDeterminismLint))

	// Admin replay viewer — same handler as the public /backend/replay/{id}
	// below, registered a second time under /backend/admin/ so it gets the
	// session-cookie gate instead of the app_ts/app_sig HMAC check.
	// corsMiddleware in main.go only enforces app_sig on paths OUTSIDE
	// "/backend/admin" — the public route requires a signature only the
	// compiled game client can produce (see appsig.go), so the admin panel
	// calling the public path directly always got app_signature_invalid
	// ("sig failed") once that signing requirement was added. The admin
	// panel now calls this path instead (see admin/src/lib/api.ts).
	r.GET("/backend/admin/replay/{session_id}", s.requireAdminSession(s.handleReplay))

	// Admin panel UI — reverse-proxied to the Next.js admin app (runs
	// separately, see admin/.env for ADMIN_PORT). Same session-cookie gate,
	// but redirects to /admin/login on failure instead of returning JSON.
	// Path prefix comes from ADMIN_BASE_PATH — must match admin/next.config.js.
	base := adminBasePath()
	r.ANY(base, s.requireAdminSessionPage(s.handleAdminProxy))
	r.ANY(base+"/{filepath:*}", s.requireAdminSessionPage(s.handleAdminProxy))

	strictRL := func(h fasthttp.RequestHandler) fasthttp.RequestHandler {
		return s.rl.StrictMiddleware(h)
	}

	// Public endpoints — rate-limited with strict caps on mutating/reward routes
	r.POST("/backend/auth/session", strictRL(s.handleAuthSession))
	r.GET("/backend/auth/challenge", strictRL(s.handleAuthChallenge))
	r.POST("/backend/auth/verify", strictRL(s.handleAuthVerify))
	r.GET("/backend/auth/me", rl(s.handleAuthMe))
	r.POST("/backend/submit", strictRL(s.handleSubmit))
	r.POST("/backend/seeds/issue", rl(s.handleIssueSeedBatch))
	r.GET("/backend/leaderboard", rl(s.handleLeaderboard))
	r.GET("/backend/leaderboard/prizes", rl(s.handleLeaderboardPrizes))
	r.POST("/backend/leaderboard/pay-winners", s.requireAdminSession(s.handleLeaderboardPayWinners))
	r.POST("/backend/wallet/register", rl(s.handleWalletRegister))
	r.GET("/backend/replay/{session_id}", rl(s.handleReplay))
	r.GET("/backend/nickname", rl(s.handleNicknameGet))
	r.POST("/backend/nickname", rl(s.handleNicknameSet))
	r.GET("/backend/stats", rl(s.handleStats))
	r.GET("/backend/profile", rl(s.handleProfile))
	r.GET("/backend/quests", rl(s.handleQuests))
	r.POST("/backend/quests/claim", rl(s.handleQuestClaim))
	r.GET("/backend/streak/status", rl(s.handleStreakStatus))
	r.POST("/backend/streak/claim", rl(s.handleStreakClaim))
	r.GET("/backend/rewards/history", rl(s.handleRewardHistory))
	r.POST("/backend/client-log", rl(s.handleClientLog))

	// Progression inventory & treasure chests
	r.GET("/backend/inventory", rl(s.handleInventory))
	r.POST("/backend/chests/open", strictRL(s.handleChestsOpen))
	r.POST("/backend/character/select", rl(s.handleCharacterSelect))
	r.POST("/backend/cosmetics/equip", rl(s.handleCosmeticsEquip))
}

// StartBackgroundServices — starts retry loop, balance monitor, and the
// Cloudflare IP list refresher. Called from main.go
//
// BUG FIX: game.StartLeaderboardPayoutLoop() (auto-pays daily/weekly winners
// every 15 min) was fully implemented but never actually called from here —
// so leaderboard winners were only ever paid if an admin manually hit
// /bj/leaderboard/pay-winners, silently, forever. Now started alongside the
// other background services.
//
// (There used to also be a StartCleanupLoop() call queued up for stale
// "pending" sessions — removed along with the rest of the dead StatePending
// code; see game/store.go's comment for why that state was never reachable.)
func (s *Server) StartBackgroundServices() {
	s.Store.StartRewardQueue()
	s.Store.StartRetryLoop()
	s.Store.StartBalanceMonitor()
	s.Store.StartCosmeticsReconciler()
	s.Store.StartLeaderboardPayoutLoop()
	StartCloudflareIPRefresher()
	log.Printf("[STARTUP] background services started (retry loop + balance monitor + leaderboard payout loop + cloudflare ip refresher)")
}

func (s *Server) invalidateDevModeCache() {
	s.devModeCacheMu.Lock()
	s.devModeCacheRaw = nil
	s.devModeCacheAt = time.Time{}
	s.devModeCacheMu.Unlock()
}

// GET /backend/developer-mode — public, read-only status endpoint. Also
// carries the update-lock flag (client polls this to know whether starting
// a new game should be blocked) and the leaderboard on/off flags.
func (s *Server) handleDeveloperModeGet(ctx *fasthttp.RequestCtx) {
	now := time.Now()
	ver := s.Store.LeaderboardVersion()
	s.devModeCacheMu.RLock()
	if len(s.devModeCacheRaw) > 0 && s.devModeCacheVer == ver && now.Sub(s.devModeCacheAt) < 15*time.Second {
		raw := s.devModeCacheRaw
		s.devModeCacheMu.RUnlock()
		ctx.SetContentType("application/json")
		ctx.SetStatusCode(200)
		ctx.Response.SetBodyRaw(raw)
		return
	}
	s.devModeCacheMu.RUnlock()

	on := s.Store.GetDeveloperMode()
	cfg := s.Store.GetAppConfig()
	raw, err := json.Marshal(struct {
		DeveloperMode            bool    `json:"developer_mode"`
		Message                  string  `json:"message"`
		UpdateActive             bool    `json:"update_active"`
		UpdateMessage            string  `json:"update_message"`
		DailyLeaderboardEnabled  bool    `json:"daily_leaderboard_enabled"`
		WeeklyLeaderboardEnabled bool    `json:"weekly_leaderboard_enabled"`
		BossBountyRewardNIM      float64 `json:"boss_bounty_reward_nim"`
		BossKillRewardNIM        float64 `json:"boss_kill_reward_nim"`
	}{
		DeveloperMode:            on,
		Message:                  "We're currently updating the game. Come back soon!",
		UpdateActive:             cfg.UpdateActive,
		UpdateMessage:            "Game updating. Please check back shortly — thanks for your patience!",
		DailyLeaderboardEnabled:  cfg.DailyLeaderboardEnabled,
		WeeklyLeaderboardEnabled: cfg.WeeklyLeaderboardEnabled,
		BossBountyRewardNIM:      s.Store.BossBountyRewardNIM(),
		BossKillRewardNIM:        s.Store.BossKillRewardNIM(),
	})
	if err != nil {
		writeErr(ctx, 500, "marshal_error")
		return
	}
	s.devModeCacheMu.Lock()
	s.devModeCacheRaw = raw
	s.devModeCacheAt = now
	s.devModeCacheVer = ver
	s.devModeCacheMu.Unlock()

	ctx.SetContentType("application/json")
	ctx.SetStatusCode(200)
	ctx.Response.SetBodyRaw(raw)
}

// POST /bj/admin/developer-mode — toggle dev mode from admin panel
// Body: {"enabled": true}
func (s *Server) handleDeveloperModeSet(ctx *fasthttp.RequestCtx) {
	var req struct {
		Enabled bool `json:"enabled"`
	}
	if err := json.Unmarshal(ctx.PostBody(), &req); err != nil {
		writeErr(ctx, 400, "bad_json")
		return
	}
	if err := s.Store.SetDeveloperMode(req.Enabled); err != nil {
		writeErr(ctx, 500, "save_error")
		return
	}
	s.invalidateDevModeCache()
	log.Printf("[ADMIN] developer_mode=%v", req.Enabled)
	writeJSON(ctx, 200, map[string]any{"ok": true, "developer_mode": req.Enabled})
}



func writeJSON(ctx *fasthttp.RequestCtx, status int, v any) {
	ctx.SetContentType("application/json")
	ctx.SetStatusCode(status)
	_ = json.NewEncoder(ctx).Encode(v)
}

type errResponse struct {
	Error string `json:"error"`
}

func writeErr(ctx *fasthttp.RequestCtx, status int, msg string) {
	log.Printf("[ERR] %d %s %s -> %s", status, ctx.Method(), ctx.Path(), msg)
	writeJSON(ctx, status, errResponse{Error: msg})
}

// maxReplaySubmitTicks — hard cap on the RLE-decoded tick count a submitted
// replay is allowed to claim before it's rejected outright (see the BUG FIX
// comment at its use site in handleSubmit). 60 minutes at 60 ticks/sec —
// generous enough that no real play session could plausibly hit it.
const maxReplaySubmitTicks = 60 * 60 * 60

func rleUnpack(raw []byte) (ticks []byte, deltas []float64) {
	ticks = make([]byte, 0, len(raw)*20) // RLE expands ~20x
	i := 0
	for i < len(raw) {
		b := raw[i]
		// 0xFF marker: needs exactly 2 more bytes (lo, hi). Guard: i+2 <= len(raw)-1
		if b == 0xFF {
			if i+2 < len(raw) {
				lo := float64(raw[i+1])
				hi := float64(raw[i+2])
				ms := lo + hi*256.0
				if ms > 0 {
					deltas = append(deltas, ms)
				}
				i += 3
			} else {
				// Truncated marker at end of log — skip remaining bytes safely
				break
			}
			continue
		}
		if b == 0x03 || b == 0x07 {
			i++
			continue
		}
		val := b & 0x03
		count := (b >> 2) & 0x3F
		if count == 0 {
			count = 1
		}
		for k := byte(0); k < count; k++ {
			ticks = append(ticks, val)
		}
		i++
	}
	return
}

// rleTickCount counts the total ticks encoded in a raw RLE log without allocating
// the full unpacked slice. Used to validate client-reported tick count before simulation.
func rleTickCount(raw []byte) int {
	total := 0
	i := 0
	for i < len(raw) {
		b := raw[i]
		if b == 0xFF {
			if i+2 < len(raw) {
				i += 3
			} else {
				break
			}
			continue
		}
		if b == 0x03 || b == 0x07 {
			i++
			continue
		}
		count := int((b >> 2) & 0x3F)
		if count == 0 {
			count = 1
		}
		total += count
		i++
	}
	return total
}

// rleReviveCount counts the number of 0x07 revive markers encoded in raw RLE log.
func rleReviveCount(raw []byte) int {
	revives := 0
	i := 0
	for i < len(raw) {
		b := raw[i]
		if b == 0xFF {
			if i+2 < len(raw) {
				i += 3
			} else {
				break
			}
			continue
		}
		if b == 0x07 {
			revives++
		}
		i++
	}
	return revives
}

// analyzeDeltaMarkers — analyzes 0xFF delta markers in the RLE log.
// Normal: every 60 ticks = ~1000ms. time_scale=0.1 → ~10000ms → flagged.
// Logic: normal timing passed → not called. Failed → inspect → if ok accept, if not reject.
func analyzeDeltaMarkers(raw []byte) (isPending bool, flagged bool, reason string) {
	const EXPECTED_MS = 1000.0 // 60 tick @ 60fps
	const MIN_RATIO = 0.25     // 250ms (tolerates browser catch-up bursts after frame drops)
	const MAX_RATIO = 6.0      // 6000ms (time_scale=0.1 → ~10000ms)

	_, deltas := rleUnpack(raw)

	if len(deltas) < 6 {
		return false, false, ""
	}
	isPending = true

	var slowCount, fastCount int
	for _, ms := range deltas {
		ratio := ms / EXPECTED_MS
		if ratio > MAX_RATIO {
			slowCount++
		}
		if ratio < MIN_RATIO {
			fastCount++
		}
	}
	if float64(slowCount)/float64(len(deltas)) > 0.50 {
		return true, true, fmt.Sprintf("timescale_slow:slow=%d/%d", slowCount, len(deltas))
	}
	if float64(fastCount)/float64(len(deltas)) > 0.50 {
		return true, true, fmt.Sprintf("timescale_fast:fast=%d/%d", fastCount, len(deltas))
	}
	return true, false, ""
}

func acCheck(score, ticks int) (flagged bool, reason string) {
	// Fast AC disabled — server-side replay simulation is sufficient
	return false, ""
}

// submitReq — flat JSON sent by client (no encryption; seed included for server-side claim)
type submitReq struct {
	Session       string  `json:"session"` // 32-char hex local UUID
	Seed          string  `json:"seed"`    // game_seed as string (int64 precision)
	// SeedSig / SeedExpiry — proof this seed was actually issued by
	// POST /backend/seeds/issue to this exact player, not picked/generated
	// by the client itself. See game/seed_batch.go for why this exists.
	// REQUIRED for every submission — an old client that doesn't send these
	// gets rejected (bad_seed_signature), not silently allowed through on
	// SeedExists dedup alone.
	SeedSig       string  `json:"seed_sig,omitempty"`
	SeedExpiry    string  `json:"seed_expiry,omitempty"`
	Score         int     `json:"score"`
	Ticks         int     `json:"ticks"`
	Char          int     `json:"char"`
	GyroActive    bool    `json:"gyro_active"` // gyro-only movement ramp active this match — see Player.gd's set_gyro_control_active doc comment
	PlayerID      string  `json:"player_id"`
	Nickname      string  `json:"nickname"`
	Nonce         float64 `json:"nonce"`
	ReplayLog     string  `json:"replay_log"`
	PlayerSeed    string  `json:"player_seed"`
	ClientVersion  int             `json:"client_version"`
	BossesDefeated int             `json:"bosses_defeated,omitempty"`
	ChestsFound    int             `json:"chests_found,omitempty"`
	NIMCollected   int             `json:"nim_collected,omitempty"`
	Ckpt           json.RawMessage `json:"ckpt,omitempty"`
}

func (s *Server) handleSubmit(ctx *fasthttp.RequestCtx) {
	ip := realClientIP(ctx)

	authedPlayer := s.tokenPlayerID(ctx)
	if authedPlayer == "" {
		log.Printf("[SUBMIT] rejected — no valid auth token ip=%s", ip)
		writeErr(ctx, 401, "auth_required")
		return
	}
	// Guest runs are never saved to DB, never queued for replay verification,
	// and never ranked on leaderboards.
	if strings.HasPrefix(authedPlayer, "guest_") {
		log.Printf("[SUBMIT] skipped — guest play not saved player=%s ip=%s", authedPlayer[:min8(authedPlayer)], ip)
		writeJSON(ctx, 200, map[string]any{"ok": true, "guest": true, "saved": false})
		return
	}

	const maxSubmitBodyBytes = 2 * 1024 * 1024
	if len(ctx.PostBody()) > maxSubmitBodyBytes {
		log.Printf("[SUBMIT] rejected — body too large (%d bytes) ip=%s", len(ctx.PostBody()), ip)
		writeErr(ctx, 413, "payload_too_large")
		return
	}

	var req submitReq
	if err := json.Unmarshal(ctx.PostBody(), &req); err != nil {
		log.Printf("[SUBMIT] bad_json ip=%s err=%v", ip, err)
		writeErr(ctx, 400, "bad_json")
		return
	}
	if req.Session == "" || req.Seed == "" {
		writeErr(ctx, 400, "missing_fields")
		return
	}

	if !s.Store.IsCharacterUnlocked(authedPlayer, req.Char) {
		writeErr(ctx, 403, "character_locked")
		return
	}

	sid8 := req.Session
	if len(sid8) > 16 {
		sid8 = sid8[:16]
	}

	gameSeed, seedErr := strconv.ParseInt(req.Seed, 10, 64)
	if seedErr != nil || gameSeed == 0 {
		log.Printf("[SUBMIT] bad_seed session=%s raw=%s", sid8, req.Seed)
		writeErr(ctx, 400, "bad_seed")
		return
	}

	if verr := game.VerifyIssuedSeed(gameSeed, authedPlayer, req.SeedExpiry, req.SeedSig); verr != nil {
		log.Printf("[SUBMIT] rejected — bad seed provenance session=%s seed=%d player=%s err=%v",
			sid8, gameSeed, authedPlayer[:min8(authedPlayer)], verr)
		writeErr(ctx, 400, "bad_seed_signature")
		return
	}

	claimed, claimErr := s.Store.ClaimSeed(gameSeed, req.Session)
	if claimErr != nil {
		writeErr(ctx, 500, "seed_check_failed")
		return
	}
	if !claimed {
		log.Printf("[SUBMIT] seed_already_used session=%s seed=%d ip=%s", sid8, gameSeed, ip)
		writeErr(ctx, 409, "seed_already_used")
		return
	}
	seedCommitted := false
	defer func() {
		if !seedCommitted {
			_ = s.Store.ReleaseSeed(gameSeed)
		}
	}()
	// ─────────────────────────────────────────────────────────────────────────

	// Nickname: DB'den al (güvenilir kaynak). Client göndermemişse fallback.
	nick := sanitizeNickname(req.Nickname, 16)
	if pn, err := s.Store.GetNickname(authedPlayer); err == nil && pn != nil && pn.Nickname != "" {
		nick = pn.Nickname
	}

	// Basic anticheat
	flagged, reason := acCheck(req.Score, req.Ticks)

	// Seed-hoarding signal (see game/seed_batch.go's NoteSeedSubmitted doc
	// comment): informational only, never blocks this submission.
	if !flagged {
		if s.Store.NoteSeedSubmitted(authedPlayer) {
			flagged = true
			reason = "seed_hoarding: issued/submitted ratio suspicious"
			log.Printf("[SUBMIT] flagged — seed hoarding session=%s player=%s", sid8, authedPlayer[:min8(authedPlayer)])
		}
	} else {
		_ = s.Store.NoteSeedSubmitted(authedPlayer)
	}

	// Replay log
	replayLog := ""
	if req.ReplayLog != "" && len(req.ReplayLog) <= 700000 {
		replayLog = req.ReplayLog
	}
	rawLogBytes, _ := base64.StdEncoding.DecodeString(req.ReplayLog)
	log.Printf("[SUBMIT] ip=%s session=%s seed=%d score=%d ticks=%d player=%s replay_raw=%d",
		ip, sid8, gameSeed, req.Score, req.Ticks, req.PlayerID, len(rawLogBytes))

	if replayLog == "" {
		log.Printf("[SUBMIT] rejected — no replay_log session=%s", sid8)
		writeErr(ctx, 400, "replay_required")
		return
	}

	// Delta marker analysis + RLE tick count validation
	rawLog, decErr := base64.StdEncoding.DecodeString(replayLog)
	if decErr != nil {
		writeErr(ctx, 400, "bad_replay_log")
		return
	}
	decodedTicks := rleTickCount(rawLog)
	if decodedTicks <= 0 {
		writeErr(ctx, 400, "bad_replay_log")
		return
	}
	log.Printf("[SUBMIT] session=%s rle_ticks=%d client_ticks=%d", sid8, decodedTicks, req.Ticks)
	if decodedTicks > maxReplaySubmitTicks {
		log.Printf("[SUBMIT] rejected — decoded tick count %d exceeds max %d session=%s",
			decodedTicks, maxReplaySubmitTicks, sid8)
		writeErr(ctx, 400, "replay_too_long")
		return
	}
	req.Ticks = decodedTicks

	reviveCount := rleReviveCount(rawLog)
	if reviveCount > 0 {
		log.Printf("[SUBMIT] rejected — revive markers disabled (%d) session=%s player=%s",
			reviveCount, sid8, authedPlayer[:min8(authedPlayer)])
		writeErr(ctx, 403, "unauthorized_revive_replay")
		return
	}

	isPending, deltaFlagged, deltaReason := analyzeDeltaMarkers(rawLog)
	_ = isPending
	if deltaFlagged && !flagged {
		log.Printf("[AC_DELTA] session=%s reason=%s", sid8, deltaReason)
		flagged = true
		reason = deltaReason
	}

	// Parse player seed.
	// Client sends game_seed ^ 0xDEADBEEF as player_seed (GameManager._init_game_from_seed).
	// If missing (old client), derive it here so the headless binary gets the correct RNG seed.
	var parsedPlayerSeed int64
	if req.PlayerSeed != "" {
		parsedPlayerSeed, _ = strconv.ParseInt(req.PlayerSeed, 10, 64)
	}
	if parsedPlayerSeed == 0 {
		// 0xDEADBEEF = 3735928559 — must match GameManager._init_game_from_seed
		parsedPlayerSeed = gameSeed ^ 3735928559
	}

	// Never trust client-submitted coin, chest, boss, or score figures before replay verification.
	initialCoins := 0
	initialState := models.StateCompleted
	if flagged {
		initialState = models.StateFlagged
	}
	sess := &models.Session{
		SessionID:      req.Session,
		Seed:           gameSeed,
		ClientScore:    req.Score,
		ServerScore:    0,
		Ticks:          req.Ticks,
		Char:           req.Char,
		GyroActive:     req.GyroActive,
		PlayerID:       authedPlayer,
		Nickname:       nick,
		Flagged:        flagged,
		Reason:         reason,
		SubmittedAt:    time.Now().Unix(),
		State:          initialState,
		Log:            replayLog,
		PlayerSeed:     parsedPlayerSeed,
		CoinsCollected: initialCoins,
	}
	replayStatus := game.ReplayBinaryStatus()
	hasReplayBinary, _ := replayStatus["healthy"].(bool)

	slotClaimed := false
	if hasReplayBinary && !flagged {
		if !tryClaimReplaySlot(authedPlayer) {
			log.Printf("[SUBMIT] rejected — too many in-flight replay verifications player=%s", authedPlayer[:min8(authedPlayer)])
			writeErr(ctx, 429, "too_many_pending_replays")
			return
		}
		slotClaimed = true
	}

	if saveErr := s.Store.Save(sess); saveErr != nil {
		if slotClaimed {
			releaseReplaySlot(authedPlayer)
		}
		log.Printf("[SUBMIT] DB save error session=%s err=%v", sid8, saveErr)
		writeErr(ctx, 500, "save_error")
		return
	}
	seedCommitted = true
	log.Printf("[SUBMIT] session=%s score=%d flagged=%v player=%s saved",
		sid8, req.Score, flagged, authedPlayer[:min8(authedPlayer)])
	// ─────────────────────────────────────────────────────────────────────────

	if hasReplayBinary {
		// Headless Godot replay verifier is installed — run full async simulation
		if !flagged {
			clientIP := realClientIP(ctx)
			go func(sessionID, playerID string, clientScore int, log64 string, seed int64, charIdx int, gyroActive bool, playerSeed int64, ticks int, clientCkpt json.RawMessage, clientIP string) {
				defer releaseReplaySlot(playerID)
				log.Printf("[REPLAY_SIM] queued session=%s seed=%d b64=%d ticks=%d", sessionID[:min8(sessionID)], seed, len(log64), ticks)
				result := game.SimulateReplayWithRetry(sessionID, log64, seed, charIdx, gyroActive, playerSeed, ticks)

				stored, gerr := s.Store.Get(sessionID)
				if gerr != nil {
					return
				}

				if result == nil {
					log.Printf("[REPLAY_SIM] FAILED all retries session=%s — marking replay_failed", sessionID[:min8(sessionID)])
					stored.State = models.StateReplayFailed
					stored.ReplayError = "all retries exhausted"
					_ = s.Store.Save(stored)
					return
				}

				simFlagged, simReason := game.ParseFlagReason(clientScore, result.ServerScore, s.Store.ScoreMismatchTolerance())
				stored.ServerScore = result.ServerScore
				stored.TotalKills = result.QuestKills
				stored.TotalPlatforms = result.QuestPlatforms
				stored.CoinsCollected = result.QuestCoins
				stored.ReplayError = ""
				if simFlagged {
					stored.CoinsCollected = 0
					stored.Flagged = true
					stored.Reason = simReason
					stored.State = models.StateFlagged
					div := game.LogCheckpointDivergence(sessionID, clientCkpt, result)
					extra := map[string]any{
						"client_score": clientScore,
						"server_score": result.ServerScore,
						"ticks":        ticks,
						"trigger":      "handleSubmit_async",
					}
					if div != nil {
						extra["ckpt_divergence"] = div
					}
					game.ArchiveFailedReplay(
						game.ArchiveFailedReplayDefaultDir(),
						sessionID,
						strconv.FormatInt(seed, 10),
						charIdx,
						strconv.FormatInt(playerSeed, 10),
						log64,
						"score_mismatch",
						simReason,
						extra,
					)
				} else {
					stored.State = models.StateCompleted
				}
				_ = s.Store.Save(stored)

				if !simFlagged && playerID != "" {
					// Strictly trust only server replay verified counters; never credit client-reported counters.
					clampedBosses, clampedChests := ClampReplayVerifiedRewards(result.ServerScore, ticks, result.QuestBossesDefeated, result.QuestChestsFound)
					result.QuestBossesDefeated = clampedBosses
					result.QuestChestsFound = clampedChests
					if result.QuestHasResult {
						if quests, qerr := s.Store.GetOrCreatePlayerQuests(playerID); qerr == nil {
							s.Store.UpdateQuestProgressFromReplay(playerID, result, quests)
						}
					}
					if clampedChests > 0 {
						_, _ = s.Store.AddChests(playerID, clampedChests)
					}
					if result.QuestCoins > 0 {
						_, _ = s.Store.AddNIMBalance(playerID, result.QuestCoins)
						if s.Store.CanEarnNIM(playerID) {
							coinRate := s.Store.CoinNIMRate()
							requestedNIM := float64(result.QuestCoins) * coinRate
							if requestedNIM > 0 {
								if okIP, ierr := s.Store.CheckAndRecordIPRewardEligibility(clientIP, playerID); ierr == nil && okIP {
									_, _ = s.Store.QueueRewardCapped(playerID, requestedNIM, result.QuestCoins)
								}
							}
						}
					}
					if clampedBosses > 0 {
						bossKillRate := s.Store.BossKillRewardNIM()
						bossTotalNIM := float64(clampedBosses) * bossKillRate
						if bossTotalNIM > 0 {
							if s.Store.CanEarnNIM(playerID) {
								if okIP, ierr := s.Store.CheckAndRecordIPRewardEligibility(clientIP, playerID); ierr == nil && okIP {
									_, actualNIM, _ := s.Store.QueueRewardCappedWithReason(playerID, bossTotalNIM, fmt.Sprintf("boss_kill:count=%d", clampedBosses))
									if balAdd := int(math.Round(actualNIM)); balAdd > 0 {
										_, _ = s.Store.AddNIMBalance(playerID, balAdd)
									}
								}
							} else if balAdd := int(math.Round(bossTotalNIM)); balAdd > 0 {
								_, _ = s.Store.AddNIMBalance(playerID, balAdd)
							}
						}
					}
				}
			}(req.Session, authedPlayer, req.Score, replayLog, gameSeed, req.Char, req.GyroActive, parsedPlayerSeed, req.Ticks, req.Ckpt, clientIP)
		}

		writeJSON(ctx, 200, map[string]any{
			"ok":            true,
			"server_score":  0,
			"client_score":  req.Score,
			"flagged":       flagged,
			"reason":        reason,
			"chests_earned": 0,
			"profile":       s.BuildClientProfile(authedPlayer),
		})
		return
	}

	// Fail-closed: if the headless Godot replay verifier is unavailable, never trust
	// client-claimed score, coins, bosses, or chests. Mark replay_failed and grant 0 rewards
	// so admins can inspect/retry once the verifier binary is online.
	sess.ServerScore = 0
	sess.CoinsCollected = 0
	if flagged {
		sess.Flagged = true
		sess.Reason = reason
		sess.State = models.StateFlagged
	} else {
		sess.State = models.StateReplayFailed
		sess.ReplayError = "replay_verifier_unavailable"
	}
	_ = s.Store.Save(sess)
	log.Printf("[SUBMIT] fail-closed replay_verifier_unavailable session=%s player=%s client_score=%d",
		sid8, authedPlayer[:min8(authedPlayer)], req.Score)

	prof := s.BuildClientProfile(authedPlayer)
	chestsTotal, _ := prof["chests"].(int)
	writeJSON(ctx, 200, map[string]any{
		"ok":            true,
		"server_score":  0,
		"client_score":  req.Score,
		"flagged":       flagged,
		"reason":        reason,
		"replay_error":  sess.ReplayError,
		"chests_earned": 0,
		"chests_total":  chestsTotal,
		"profile":       prof,
	})
}



func (s *Server) handleLeaderboardPrizes(ctx *fasthttp.RequestCtx) {
	ver := s.Store.LeaderboardVersion()
	s.prizesCacheMu.RLock()
	if len(s.prizesCacheRaw) > 0 && s.prizesCacheVer == ver {
		raw := s.prizesCacheRaw
		s.prizesCacheMu.RUnlock()
		ctx.SetContentType("application/json")
		ctx.SetStatusCode(200)
		ctx.Response.SetBodyRaw(raw)
		return
	}
	s.prizesCacheMu.RUnlock()

	cfg, err := s.Store.GetLeaderboardConfig()
	if err != nil {
		writeErr(ctx, 500, "config_error")
		return
	}
	raw, merr := json.Marshal(cfg)
	if merr != nil {
		writeErr(ctx, 500, "marshal_error")
		return
	}
	s.prizesCacheMu.Lock()
	s.prizesCacheRaw = raw
	s.prizesCacheVer = ver
	s.prizesCacheMu.Unlock()

	ctx.SetContentType("application/json")
	ctx.SetStatusCode(200)
	ctx.Response.SetBodyRaw(raw)
}

// ClampReplayVerifiedRewards bounds server-replay-verified boss defeats and chest pickups
// against server-verified replay score and tick duration.
func ClampReplayVerifiedRewards(serverScore, ticks, replayBosses, replayChests int) (bosses, chests int) {
	if serverScore >= 800 && replayBosses > 0 && ticks >= 300 {
		bosses = replayBosses
		if maxB := ticks / 300; bosses > maxB {
			bosses = maxB
		}
		if bosses > 10 {
			bosses = 10
		}
	}
	if serverScore >= 400 && replayChests > 0 {
		chests = replayChests
		if maxC := serverScore / 400; chests > maxC {
			chests = maxC
		}
		if chests > 3 {
			chests = 3
		}
	}
	return bosses, chests
}

func isValidFiniteRange(v, minV, maxV float64) bool {
	return !math.IsNaN(v) && !math.IsInf(v, 0) && v >= minV && v <= maxV
}

func (s *Server) handleAdminSetPrizes(ctx *fasthttp.RequestCtx) {
	var cfg models.LeaderboardConfig
	if err := json.Unmarshal(ctx.PostBody(), &cfg); err != nil {
		writeErr(ctx, 400, "bad_json")
		return
	}
	for _, v := range []float64{
		cfg.Daily.First, cfg.Daily.Second, cfg.Daily.Third,
		cfg.Weekly.First, cfg.Weekly.Second, cfg.Weekly.Third,
	} {
		if !isValidFiniteRange(v, 0, 1_000_000) {
			writeErr(ctx, 400, "invalid_prize")
			return
		}
	}
	if err := s.Store.SaveLeaderboardConfig(cfg); err != nil {
		writeErr(ctx, 500, "save_error")
		return
	}
	log.Printf("[ADMIN] prizes updated daily=%v/%v/%v weekly=%v/%v/%v",
		cfg.Daily.First, cfg.Daily.Second, cfg.Daily.Third,
		cfg.Weekly.First, cfg.Weekly.Second, cfg.Weekly.Third)
	writeJSON(ctx, 200, map[string]any{"ok": true})
}

func (s *Server) handleAdminSnapshot(ctx *fasthttp.RequestCtx) {
	// POST body: {"period_type":"daily","period":"2026-06-17"}
	// If period is empty, snapshot today/this week
	var req struct {
		PeriodType string `json:"period_type"` // "daily" | "weekly"
		Period     string `json:"period"`      // opsiyonel
	}
	if err := json.Unmarshal(ctx.PostBody(), &req); err != nil {
		writeErr(ctx, 400, "bad_json")
		return
	}
	if req.PeriodType == "" {
		req.PeriodType = "daily"
	}
	if req.Period == "" {
		daily, weekly := game.CurrentPeriods()
		if req.PeriodType == "daily" {
			req.Period = daily
		} else {
			req.Period = weekly
		}
	}
	pw, err := s.Store.SnapshotWinners(req.PeriodType, req.Period)
	if err != nil {
		writeErr(ctx, 500, "snapshot_error")
		return
	}
	log.Printf("[ADMIN] snapshot period=%s/%s winners=%d", req.PeriodType, req.Period, len(pw.Winners))
	writeJSON(ctx, 200, pw)
}

// tokenPlayerID extracts and validates the Bearer token from the Authorization header
// (or fallback HttpOnly session cookie on same-origin requests), returning the
// playerID it belongs to, or "" if missing/invalid.
func (s *Server) tokenPlayerID(ctx *fasthttp.RequestCtx) string {
	token, fromCookie := s.bearerOrCookieToken(ctx)
	if token == "" {
		return ""
	}
	if fromCookie {
		if origin := string(ctx.Request.Header.Peek("Origin")); origin != "" && !IsAllowedRequestOrigin(ctx, origin) {
			return ""
		}
	}
	sess, err := s.Store.GetSession(token)
	if err != nil || sess == nil {
		return ""
	}
	if time.Now().Unix() > sess.ExpiresAt {
		return ""
	}
	return sess.PlayerID
}

func queryPage(ctx *fasthttp.RequestCtx, defaultLimit int) (int, int) {
	limit := defaultLimit
	if v := string(ctx.QueryArgs().Peek("limit")); v != "" {
		if n, err := strconv.Atoi(v); err == nil && n > 0 {
			if n > 500 {
				n = 500
			}
			limit = n
		}
	}
	offset := 0
	if v := string(ctx.QueryArgs().Peek("offset")); v != "" {
		if n, err := strconv.Atoi(v); err == nil && n >= 0 {
			offset = n
		}
	}
	return limit, offset
}