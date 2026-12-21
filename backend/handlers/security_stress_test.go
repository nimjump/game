package handlers

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"net"
	"net/http"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/dgraph-io/badger/v4"
	"github.com/fasthttp/router"
	"github.com/valyala/fasthttp"

	"nimjump-backend/game"
	"nimjump-backend/models"
)

func setupTestServer(t *testing.T) (*Server, *router.Router, *game.Store, *badger.DB) {
	t.Helper()
	t.Setenv("GAME_URL", "http://localhost:3000")
	t.Setenv("BACKEND_URL", "http://localhost:8080")
	t.Setenv("ADMIN_USERNAME", "admin")
	t.Setenv("ADMIN_PASSWORD", "StrongTestPassword123!")
	InitURLs()

	db, err := badger.Open(badger.DefaultOptions(t.TempDir()).WithLogger(nil))
	if err != nil {
		t.Fatalf("badger open: %v", err)
	}
	t.Cleanup(func() { _ = db.Close() })

	store := game.NewStore(db)
	srv := &Server{Store: store}
	r := router.New()
	srv.Register(r)
	return srv, r, store, db
}

func makeSignedQuery(path string, ts int64) string {
	mac := hmac.New(sha256.New, []byte(appSigningKey))
	mac.Write([]byte(path))
	mac.Write([]byte(":"))
	mac.Write([]byte(fmt.Sprintf("%d", ts)))
	return fmt.Sprintf("%s?app_ts=%d&app_sig=%s", path, ts, hex.EncodeToString(mac.Sum(nil)))
}

func TestHMACAndAuthRejection(t *testing.T) {
	_, r, _, _ := setupTestServer(t)

	// App signature verifier edge cases
	now := time.Now().Unix()
	validSig := makeSignedQuery("/backend/leaderboard", now)
	if len(validSig) == 0 || VerifyAppSignature("/backend/leaderboard", fmt.Sprintf("%d", now), validSig[len(validSig)-64:]) != AppSigOK {
		t.Fatalf("expected valid HMAC signature to succeed")
	}
	if VerifyAppSignature("/backend/leaderboard", fmt.Sprintf("%d", now), "0000") != AppSigInvalid {
		t.Fatalf("expected wrong HMAC signature to fail with AppSigInvalid")
	}
	if VerifyAppSignature("/backend/leaderboard", "", "") != AppSigInvalid {
		t.Fatalf("expected empty HMAC signature to fail")
	}

	// Protected routes without Bearer token -> 401
	protectedPost := []string{
		"/backend/chests/open",
		"/backend/character/select",
		"/backend/cosmetics/equip",
	}
	for _, p := range protectedPost {
		var ctx fasthttp.RequestCtx
		ctx.Request.SetRequestURI(p)
		ctx.Request.Header.SetMethod(http.MethodPost)
		ctx.Request.SetBodyString(`{}`)
		r.Handler(&ctx)
		if ctx.Response.StatusCode() != 401 {
			t.Fatalf("POST %s without auth returned %d, want 401", p, ctx.Response.StatusCode())
		}
	}

	// Removed Shop/IAP and Ad routes must return 404
	removedRoutes := []struct {
		method string
		path   string
	}{
		{http.MethodGet, "/backend/ad/limits"},
		{http.MethodPost, "/backend/ad/prepare"},
		{http.MethodPost, "/backend/ad/reward"},
		{http.MethodGet, "/backend/iap/catalog"},
		{http.MethodPost, "/backend/iap/prepare"},
		{http.MethodPost, "/backend/iap/verify"},
		{http.MethodPost, "/backend/iap/webhook/stripe"},
	}
	for _, rr := range removedRoutes {
		var ctx fasthttp.RequestCtx
		ctx.Request.SetRequestURI(rr.path)
		ctx.Request.Header.SetMethod(rr.method)
		r.Handler(&ctx)
		if ctx.Response.StatusCode() != 404 {
			t.Fatalf("%s %s returned %d, want 404 (removed)", rr.method, rr.path, ctx.Response.StatusCode())
		}
	}

	protectedGet := []string{
		"/backend/inventory",
		"/backend/quests",
		"/backend/streak/status",
	}
	for _, p := range protectedGet {
		var ctx fasthttp.RequestCtx
		ctx.Request.SetRequestURI(p)
		ctx.Request.Header.SetMethod(http.MethodGet)
		r.Handler(&ctx)
		if ctx.Response.StatusCode() != 401 {
			t.Fatalf("GET %s without auth returned %d, want 401", p, ctx.Response.StatusCode())
		}
	}

	// Admin routes without cookie -> 401
	adminGets := []string{
		"/backend/admin/overview",
		"/backend/admin/analytics",
		"/backend/admin/players",
	}
	for _, p := range adminGets {
		var ctx fasthttp.RequestCtx
		ctx.Request.SetRequestURI(p)
		ctx.Request.Header.SetMethod(http.MethodGet)
		r.Handler(&ctx)
		if ctx.Response.StatusCode() != 401 {
			t.Fatalf("GET %s without admin cookie returned %d, want 401", p, ctx.Response.StatusCode())
		}
	}
}

func TestXFFRightmostIPAndRateLimits(t *testing.T) {
	// Loopback proxy peer: rightmost valid IP in X-Forwarded-For wins (cannot be spoofed from left)
	var ctx fasthttp.RequestCtx
	ctx.SetRemoteAddr(&net.TCPAddr{IP: net.ParseIP("127.0.0.1"), Port: 12345})
	ctx.Request.Header.Set("X-Forwarded-For", "1.1.1.1, not-an-ip, 198.51.100.42")
	got := realClientIP(&ctx)
	if got != "198.51.100.42" {
		t.Fatalf("realClientIP with spoofed leftmost XFF = %q, want 198.51.100.42", got)
	}

	// Direct non-proxy peer: XFF & CF-Connecting-IP ignored completely
	var ctxDirect fasthttp.RequestCtx
	ctxDirect.SetRemoteAddr(&net.TCPAddr{IP: net.ParseIP("203.0.113.99"), Port: 54321})
	ctxDirect.Request.Header.Set("CF-Connecting-IP", "8.8.8.8")
	ctxDirect.Request.Header.Set("X-Forwarded-For", "8.8.8.8")
	if ip := realClientIP(&ctxDirect); ip != "203.0.113.99" {
		t.Fatalf("direct peer spoofable header trusted: got %q, want 203.0.113.99", ip)
	}

	// Rate limiter enforces burst cap on both strict & admin-login buckets
	rl := NewRateLimiter()
	allowed := 0
	for i := 0; i < 40; i++ {
		if rl.AllowStrict("198.51.100.55") {
			allowed++
		}
	}
	if allowed == 0 || allowed >= 40 {
		t.Fatalf("strict limiter failed to throttle burst cleanly: allowed=%d/40", allowed)
	}

	loginOK := 0
	for i := 0; i < 10; i++ {
		if rl.AllowLogin("198.51.100.55") {
			loginOK++
		}
	}
	if loginOK > 3 {
		t.Fatalf("admin login limiter allowed too many rapid attempts: %d", loginOK)
	}
}

func issueTestSeed(t *testing.T, r *router.Router, token string) (seedStr, expiryStr, sigStr, sessionID string) {
	t.Helper()
	var ctx fasthttp.RequestCtx
	ctx.SetRemoteAddr(&net.TCPAddr{IP: net.ParseIP("127.0.0.1"), Port: 12001})
	ctx.Request.SetRequestURI("/backend/seeds/issue")
	ctx.Request.Header.SetMethod(http.MethodPost)
	ctx.Request.Header.Set("Authorization", "Bearer "+token)
	ctx.Request.SetBodyString(`{}`)
	r.Handler(&ctx)
	if ctx.Response.StatusCode() != 200 {
		t.Fatalf("seeds/issue failed: %d %s", ctx.Response.StatusCode(), ctx.Response.Body())
	}
	var out struct {
		Seeds []game.IssuedSeed `json:"seeds"`
	}
	if err := json.Unmarshal(ctx.Response.Body(), &out); err != nil || len(out.Seeds) == 0 {
		t.Fatalf("bad seeds/issue response: %s", ctx.Response.Body())
	}
	sd := out.Seeds[0]
	var n int64
	fmt.Sscanf(sd.Seed, "%d", &n)
	return sd.Seed, sd.Expiry, sd.Sig, fmt.Sprintf("%016x%016x", n, time.Now().Unix())
}

func TestDualModeStoreVsNimiqPayAndChests(t *testing.T) {
	srv, r, store, _ := setupTestServer(t)

	// 1. Store player created via /backend/auth/session
	var sessCtx fasthttp.RequestCtx
	sessCtx.SetRemoteAddr(&net.TCPAddr{IP: net.ParseIP("127.0.0.1"), Port: 10001})
	sessCtx.Request.SetRequestURI("/backend/auth/session")
	sessCtx.Request.Header.SetMethod(http.MethodPost)
	sessCtx.Request.SetBodyString(`{"nickname":"StoreHopper"}`)
	r.Handler(&sessCtx)
	if sessCtx.Response.StatusCode() != 200 {
		t.Fatalf("auth/session failed: %d %s", sessCtx.Response.StatusCode(), sessCtx.Response.Body())
	}
	var authResp struct {
		OK       bool           `json:"ok"`
		Token    string         `json:"token"`
		PlayerID string         `json:"player_id"`
		Profile  map[string]any `json:"profile"`
	}
	if err := json.Unmarshal(sessCtx.Response.Body(), &authResp); err != nil || !authResp.OK || authResp.Token == "" {
		t.Fatalf("bad auth/session JSON: %s", sessCtx.Response.Body())
	}
	if authResp.Profile["mode"] != "store" {
		t.Fatalf("expected Store mode, got %+v", authResp.Profile)
	}
	if store.IsNimiqPayPlayer(authResp.PlayerID) {
		t.Fatalf("guest store player must NOT be treated as Nimiq Pay player")
	}

	// 2. Coin-to-chest purchase endpoint is removed (must return 404)
	{
		var ctx fasthttp.RequestCtx
		ctx.SetRemoteAddr(&net.TCPAddr{IP: net.ParseIP("127.0.0.1"), Port: 10002})
		ctx.Request.SetRequestURI("/backend/store/buy-chest")
		ctx.Request.Header.SetMethod(http.MethodPost)
		ctx.Request.Header.Set("Authorization", "Bearer "+authResp.Token)
		ctx.Request.SetBodyString(`{}`)
		r.Handler(&ctx)
		if ctx.Response.StatusCode() != 404 {
			t.Fatalf("removed buy-chest route returned %d, want 404", ctx.Response.StatusCode())
		}
	}

	// 4. Nimiq Pay player profile mode stays nimiq_pay
	nqAddr := "NQ42TESTNIMIQPAYPLAYER0000000000001"
	if err := store.RegisterPlayerWallet(nqAddr, nqAddr, models.AuthSourceNimiqPay); err != nil {
		t.Fatalf("RegisterPlayerWallet: %v", err)
	}
	_ = srv.Store.TouchPlayerRegistry(nqAddr, time.Now().Unix())
	if !store.IsNimiqPayPlayer(nqAddr) {
		t.Fatalf("expected IsNimiqPayPlayer=true for Nimiq Pay authenticated account")
	}
	nqProf := srv.BuildClientProfile(nqAddr)
	if nqProf["mode"] != "nimiq_pay" {
		t.Fatalf("expected nimiq_pay profile, got %+v", nqProf)
	}
}

func TestReviveReplayStrictlyDisabled(t *testing.T) {
	_, r, store, _ := setupTestServer(t)

	// Create Store user
	var authCtx fasthttp.RequestCtx
	authCtx.SetRemoteAddr(&net.TCPAddr{IP: net.ParseIP("127.0.0.1"), Port: 12000})
	authCtx.Request.SetRequestURI("/backend/auth/session")
	authCtx.Request.Header.SetMethod(http.MethodPost)
	authCtx.Request.SetBodyString(`{"nickname":"ReplayGuard"}`)
	r.Handler(&authCtx)
	var authResp struct {
		Token    string `json:"token"`
		PlayerID string `json:"player_id"`
	}
	_ = json.Unmarshal(authCtx.Response.Body(), &authResp)

	// Helper to POST /backend/submit
	postSubmit := func(sid, seed, exp, sig string, rawLog []byte, ticks int, port int) (int, map[string]any) {
		payload := map[string]any{
			"session":       sid,
			"seed":          seed,
			"seed_expiry":   exp,
			"seed_sig":      sig,
			"score":         300,
			"ticks":         ticks,
			"char":          0,
			"player_id":     authResp.PlayerID,
			"nickname":      "ReplayGuard",
			"replay_log":    encodeBase64(rawLog),
			"player_seed":   seed,
			"nim_collected": 12,
		}
		raw, _ := json.Marshal(payload)
		var ctx fasthttp.RequestCtx
		ctx.SetRemoteAddr(&net.TCPAddr{IP: net.ParseIP("127.0.0.1"), Port: port})
		ctx.Request.SetRequestURI("/backend/submit")
		ctx.Request.Header.SetMethod(http.MethodPost)
		ctx.Request.Header.Set("Authorization", "Bearer "+authResp.Token)
		ctx.Request.SetBody(raw)
		r.Handler(&ctx)
		var out map[string]any
		_ = json.Unmarshal(ctx.Response.Body(), &out)
		return ctx.Response.StatusCode(), out
	}

	// 1. Any 0x07 revive marker in replay log is strictly rejected -> 403 unauthorized_revive_replay
	sd1, exp1, sig1, sid1 := issueTestSeed(t, r, authResp.Token)
	rawOneRevive := []byte{0x01 | (40 << 2), 0x07, 0x01 | (40 << 2)}
	if code, out := postSubmit(sid1, sd1, exp1, sig1, rawOneRevive, 80, 12010); code != 403 || out["error"] != "unauthorized_revive_replay" {
		t.Fatalf("injected 0x07 revive marker got %d %+v, want 403 unauthorized_revive_replay", code, out)
	}

	// 2. Clean replay without revive marker -> 200 OK, fail-closed until headless replay verifier runs
	rawClean := []byte{0x01 | (40 << 2), 0x01 | (40 << 2)}
	if code, out := postSubmit(sid1, sd1, exp1, sig1, rawClean, 80, 12014); code != 200 || out["ok"] != true {
		t.Fatalf("clean replay submit got %d %+v, want 200", code, out)
	}

	saved, gerr := store.Get(sid1)
	if gerr != nil || saved == nil || saved.CoinsCollected != 0 || saved.State != models.StateReplayFailed {
		t.Fatalf("expected fail-closed session CoinsCollected=0 state=replay_failed when verifier absent, got %+v err=%v", saved, gerr)
	}
}

func encodeBase64(b []byte) string {
	const tbl = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
	var out []byte
	for i := 0; i < len(b); i += 3 {
		var n uint32
		rem := len(b) - i
		n |= uint32(b[i]) << 16
		if rem > 1 {
			n |= uint32(b[i+1]) << 8
		}
		if rem > 2 {
			n |= uint32(b[i+2])
		}
		out = append(out, tbl[(n>>18)&0x3F], tbl[(n>>12)&0x3F])
		if rem > 1 {
			out = append(out, tbl[(n>>6)&0x3F])
		} else {
			out = append(out, '=')
		}
		if rem > 2 {
			out = append(out, tbl[n&0x3F])
		} else {
			out = append(out, '=')
		}
	}
	return string(out)
}

func Test90DaySessionTTLPersistentPlayerCount(t *testing.T) {
	_, _, store, db := setupTestServer(t)

	// Save a game session (90-day TTL) for an early player, verify preg:* was written,
	// then delete all s:* records (simulating 90-day Badger TTL expiry) and verify
	// lifetime player registry still counts the player.
	sOld := &models.Session{
		SessionID:   "expired_run_1",
		PlayerID:    "NQ99EARLYPLAYER000000000000000001",
		ServerScore: 420,
		CreatedAt:   time.Now().Add(-95 * 24 * time.Hour).Unix(),
		SubmittedAt: time.Now().Add(-95 * 24 * time.Hour).Unix(),
		State:       models.StateCompleted,
	}
	if err := store.Save(sOld); err != nil {
		t.Fatalf("save session: %v", err)
	}

	// Simulate 90-day expiry of s:* keys while keeping preg:* permanent records
	err := db.Update(func(txn *badger.Txn) error {
		return txn.Delete([]byte("s:expired_run_1"))
	})
	if err != nil {
		t.Fatalf("delete session key: %v", err)
	}

	reg := store.ListPlayerRegistry()
	if _, ok := reg[sOld.PlayerID]; !ok {
		t.Fatalf("player disappeared from permanent registry after 90-day session expiry!")
	}
}

func TestStress10kConcurrentRequests(t *testing.T) {
	_, r, _, _ := setupTestServer(t)

	const totalRequests = 10000
	var wg sync.WaitGroup
	var err5xx atomic.Int64
	var ok200 atomic.Int64
	var other atomic.Int64

	start := time.Now()
	wg.Add(totalRequests)
	for i := 0; i < totalRequests; i++ {
		i := i
		go func() {
			defer wg.Done()
			var ctx fasthttp.RequestCtx
			// Distribute across distinct IPs so we exercise all 64 rate-limiter shards concurrently
			ip := fmt.Sprintf("10.%d.%d.%d", (i>>16)&0xff, (i>>8)&0xff, (i%250)+1)
			ctx.SetRemoteAddr(&net.TCPAddr{IP: net.ParseIP("127.0.0.1"), Port: 20000 + (i % 10000)})
			ctx.Request.Header.Set("CF-Connecting-IP", ip)
			if i%5 == 0 {
				ctx.Request.SetRequestURI("/backend/auth/session")
				ctx.Request.Header.SetMethod(http.MethodPost)
				ctx.Request.SetBodyString(`{"nickname":"LoadUser"}`)
			} else {
				ctx.Request.SetRequestURI("/backend/leaderboard?period=daily")
				ctx.Request.Header.SetMethod(http.MethodGet)
			}
			r.Handler(&ctx)
			code := ctx.Response.StatusCode()
			switch {
			case code >= 500:
				err5xx.Add(1)
			case code == 200:
				ok200.Add(1)
			default:
				other.Add(1)
			}
		}()
	}
	wg.Wait()
	elapsed := time.Since(start)

	if err5xx.Load() > 0 {
		t.Fatalf("10k stress test had %d 5xx errors (ok=%d other=%d elapsed=%s)", err5xx.Load(), ok200.Load(), other.Load(), elapsed)
	}
	if ok200.Load() != totalRequests {
		t.Fatalf("expected all %d concurrent requests to succeed with 200, got ok=%d other=%d elapsed=%s", totalRequests, ok200.Load(), other.Load(), elapsed)
	}
	t.Logf("10,000 concurrent requests completed in %s (0 errors, 10,000 HTTP 200)", elapsed)
}
