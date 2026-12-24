package handlers

import (
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/dgraph-io/badger/v4"
	"github.com/fasthttp/router"
	"github.com/valyala/fasthttp"

	"nimjump-backend/game"
)

func setupBenchServer(b *testing.B) (*Server, *router.Router, *game.Store) {
	b.Helper()
	b.Setenv("GAME_URL", "http://localhost:3000")
	b.Setenv("BACKEND_URL", "http://localhost:8080")
	b.Setenv("ADMIN_USERNAME", "admin")
	b.Setenv("ADMIN_PASSWORD", "StrongTestPassword123!")
	InitURLs()

	db, err := badger.Open(badger.DefaultOptions(b.TempDir()).WithLogger(nil))
	if err != nil {
		b.Fatalf("badger open: %v", err)
	}
	b.Cleanup(func() { _ = db.Close() })

	store := game.NewStore(db)
	srv := &Server{Store: store}
	r := router.New()
	srv.Register(r)
	return srv, r, store
}

func TestOriginAllowlistAndProxySpoofing(t *testing.T) {
	_, _, _, _ = setupTestServer(t)

	if IsAllowedOrigin("https://evil.run.app") {
		t.Fatalf("expected *.run.app origin to be rejected by default")
	}

	var badSchemeCtx fasthttp.RequestCtx
	badSchemeCtx.Init(&badSchemeCtx.Request, &net.TCPAddr{IP: net.ParseIP("127.0.0.1"), Port: 1234}, nil)
	if IsAllowedRequestOrigin(&badSchemeCtx, "javascript://localhost:3000") {
		t.Fatalf("expected non-http(s) origin scheme to be rejected")
	}

	// Untrusted TCP peer trying to spoof X-Forwarded-Host must be ignored
	var spoofCtx fasthttp.RequestCtx
	spoofCtx.Init(&spoofCtx.Request, &net.TCPAddr{IP: net.ParseIP("203.0.113.9"), Port: 4444}, nil)
	spoofCtx.Request.SetHost("game.example.com")
	spoofCtx.Request.Header.Set("X-Forwarded-Host", "attacker.example.com")
	if IsAllowedRequestOrigin(&spoofCtx, "https://attacker.example.com") {
		t.Fatalf("expected spoofed X-Forwarded-Host from untrusted peer to be rejected")
	}

	// Trusted loopback proxy forwarding real Host via X-Forwarded-Host must succeed
	var proxyCtx fasthttp.RequestCtx
	proxyCtx.Init(&proxyCtx.Request, &net.TCPAddr{IP: net.ParseIP("127.0.0.1"), Port: 4444}, nil)
	proxyCtx.Request.SetHost("127.0.0.1:8080")
	proxyCtx.Request.Header.Set("X-Forwarded-Host", "play.example.com")
	if !IsAllowedRequestOrigin(&proxyCtx, "https://play.example.com") {
		t.Fatalf("expected trusted loopback X-Forwarded-Host to match Origin")
	}
}

func TestAdminLogoutCSRF(t *testing.T) {
	_, r, st, _ := setupTestServer(t)
	handler := r.Handler

	tok, err := st.CreateAdminSession()
	if err != nil {
		t.Fatalf("CreateAdminSession: %v", err)
	}

	// Missing Origin -> 403
	var noOrig fasthttp.RequestCtx
	noOrig.Request.Header.SetMethod(http.MethodPost)
	noOrig.Request.SetRequestURI("/backend/admin/logout")
	noOrig.Request.Header.SetCookie(adminCookieName, tok)
	handler(&noOrig)
	if noOrig.Response.StatusCode() != http.StatusForbidden {
		t.Fatalf("expected 403 when Origin missing on logout, got %d", noOrig.Response.StatusCode())
	}

	// Disallowed Origin -> 403
	var badOrig fasthttp.RequestCtx
	badOrig.Request.Header.SetMethod(http.MethodPost)
	badOrig.Request.SetRequestURI("/backend/admin/logout")
	badOrig.Request.Header.Set("Origin", "https://evil.example")
	badOrig.Request.Header.SetCookie(adminCookieName, tok)
	handler(&badOrig)
	if badOrig.Response.StatusCode() != http.StatusForbidden {
		t.Fatalf("expected 403 for untrusted Origin on logout, got %d", badOrig.Response.StatusCode())
	}
	if !st.ValidAdminSession(tok) {
		t.Fatalf("admin session must remain active after blocked CSRF logout")
	}

	// Allowed Origin -> 200 and session invalidated
	var okOrig fasthttp.RequestCtx
	okOrig.Request.Header.SetMethod(http.MethodPost)
	okOrig.Request.SetRequestURI("/backend/admin/logout")
	okOrig.Request.Header.Set("Origin", "http://localhost:3000")
	okOrig.Request.Header.SetCookie(adminCookieName, tok)
	handler(&okOrig)
	if okOrig.Response.StatusCode() != http.StatusOK {
		t.Fatalf("expected 200 for allowlisted Origin on logout, got %d", okOrig.Response.StatusCode())
	}
	if st.ValidAdminSession(tok) {
		t.Fatalf("expected admin session to be invalidated after valid logout")
	}
}

func TestSubmitConcurrentSeedDoubleSpend(t *testing.T) {
	_, r, st, _ := setupTestServer(t)
	handler := r.Handler

	pid := "NQ07 0000 0000 0000 0000 0000 0000 0000 0002"
	sess, err := st.CreateSession(pid, "", "")
	if err != nil {
		t.Fatalf("CreateSession: %v", err)
	}
	batch, err := st.IssueSeedBatch(pid)
	if err != nil || len(batch) == 0 {
		t.Fatalf("IssueSeedBatch: %v", err)
	}
	issued := batch[0]
	// Minimal valid RLE replay log: 100 ticks of neutral input (count=25 << 2 = 0x64)
	rleB64 := base64.StdEncoding.EncodeToString([]byte{0x64, 0x64, 0x64, 0x64})

	const callers = 8
	var okCount atomic.Int32
	var conflictCount atomic.Int32
	var wg sync.WaitGroup
	start := make(chan struct{})

	for i := 0; i < callers; i++ {
		wg.Add(1)
		go func(idx int) {
			defer wg.Done()
			<-start
			payload, _ := json.Marshal(submitReq{
				Session:     fmt.Sprintf("concurrent-sid-%02d-abcdef", idx),
				Seed:        issued.Seed,
				SeedSig:     issued.Sig,
				SeedExpiry:  issued.Expiry,
				Score:       150,
				Ticks:       100,
				Char:        0,
				PlayerID:    pid,
				Nickname:    "Racer",
				ReplayLog:   rleB64,
				NIMCollected: 2,
			})
			var ctx fasthttp.RequestCtx
			ctx.Request.Header.SetMethod(http.MethodPost)
			ctx.Request.SetRequestURI("/backend/submit")
			ctx.Request.Header.Set("Authorization", "Bearer "+sess.Token)
			ctx.Request.SetBody(payload)
			handler(&ctx)

			switch ctx.Response.StatusCode() {
			case http.StatusOK:
				okCount.Add(1)
			case http.StatusConflict:
				conflictCount.Add(1)
			default:
				t.Errorf("unexpected status %d body=%s", ctx.Response.StatusCode(), ctx.Response.Body())
			}
		}(i)
	}
	close(start)
	wg.Wait()

	if okCount.Load() != 1 || conflictCount.Load() != callers-1 {
		t.Fatalf("expected 1 OK and %d 409 conflicts, got ok=%d conflict=%d", callers-1, okCount.Load(), conflictCount.Load())
	}
}

func TestClampReplayVerifiedRewards(t *testing.T) {
	if b, c := ClampReplayVerifiedRewards(500, 1200, 3, 2); b != 0 {
		t.Fatalf("expected 0 bosses when serverScore < 800, got b=%d (c=%d)", b, c)
	}
	if b, c := ClampReplayVerifiedRewards(300, 1200, 0, 2); c != 0 {
		t.Fatalf("expected 0 chests when serverScore < 400, got c=%d (b=%d)", c, b)
	}
	if b, c := ClampReplayVerifiedRewards(5000, 600, 99, 99); b != 2 || c != 3 {
		t.Fatalf("expected clamped b=2 (ticks/300) and c=3, got b=%d c=%d", b, c)
	}
	if b, c := ClampReplayVerifiedRewards(20000, 10000, 50, 2); b != 10 || c != 2 {
		t.Fatalf("expected b=10 and c=2, got b=%d c=%d", b, c)
	}
}

func TestAdminConfigFloatValidation(t *testing.T) {
	_, r, st, _ := setupTestServer(t)
	tok, err := st.CreateAdminSession()
	if err != nil {
		t.Fatalf("CreateAdminSession: %v", err)
	}

	cases := []struct {
		uri  string
		body string
	}{
		{"/backend/admin/config", `{"coin_nim_rate":-1}`},
		{"/backend/admin/config", `{"daily_earn_cap_nim":999999999}`},
		{"/backend/admin/config", `{"score_mismatch_tolerance_percent":150}`},
		{"/backend/admin/config", `{"max_reward_accounts_per_ip":0}`},
		{"/backend/admin/prizes", `{"daily":{"first":-5,"second":0,"third":0},"weekly":{"first":0,"second":0,"third":0}}`},
		{"/backend/admin/quest-reward", `{"idx":0,"reward_nim":5000000}`},
		{"/backend/admin/quest-target", `{"idx":0,"target":0}`},
		{"/backend/admin/nimiq-config", `{"rpc_url":"http://127.0.0.1:8648","low_balance_threshold":10}`},
		{"/backend/admin/backup/restore", `{"key":"../secret.badgerbak","confirm":"../secret.badgerbak"}`},
	}

	for _, tc := range cases {
		var ctx fasthttp.RequestCtx
		ctx.Request.Header.SetMethod(http.MethodPost)
		ctx.Request.SetRequestURI(tc.uri)
		ctx.Request.Header.Set("Origin", "http://localhost:3000")
		ctx.Request.Header.SetCookie(adminCookieName, tok)
		ctx.Request.SetBodyString(tc.body)
		r.Handler(&ctx)
		if ctx.Response.StatusCode() != http.StatusBadRequest {
			t.Fatalf("POST %s body=%s got %d, want 400 (resp=%s)", tc.uri, tc.body, ctx.Response.StatusCode(), ctx.Response.Body())
		}
	}
}

func TestDownloadFailedReplayHeaderInjection(t *testing.T) {
	_, r, st, _ := setupTestServer(t)
	tok, err := st.CreateAdminSession()
	if err != nil {
		t.Fatalf("CreateAdminSession: %v", err)
	}

	var badCtx fasthttp.RequestCtx
	badCtx.Request.Header.SetMethod(http.MethodGet)
	badCtx.Request.SetRequestURI("/backend/admin/failed-replay-archive/bad%22%3Bevil%3D1/download")
	badCtx.Request.Header.SetCookie(adminCookieName, tok)
	r.Handler(&badCtx)
	if badCtx.Response.StatusCode() != http.StatusBadRequest {
		t.Fatalf("expected 400 for unsafe archive id, got %d body=%s", badCtx.Response.StatusCode(), badCtx.Response.Body())
	}

	// Valid ID returns 404 when not archived, not 400
	var okCtx fasthttp.RequestCtx
	okCtx.Request.Header.SetMethod(http.MethodGet)
	okCtx.Request.SetRequestURI("/backend/admin/failed-replay-archive/valid_archive_01/download")
	okCtx.Request.Header.SetCookie(adminCookieName, tok)
	r.Handler(&okCtx)
	if okCtx.Response.StatusCode() != http.StatusNotFound {
		t.Fatalf("expected 404 for absent valid archive id, got %d", okCtx.Response.StatusCode())
	}
}

func TestAdminProxyStripsHopByHopHeaders(t *testing.T) {
	var reqH fasthttp.RequestHeader
	reqH.Set("Connection", "Keep-Alive, X-Custom-Hop")
	reqH.Set("X-Custom-Hop", "drop-me")
	reqH.Set("Proxy-Authorization", "secret")
	reqH.Set("Upgrade", "websocket")
	reqH.Set("X-Safe", "keep-me")
	stripHopByHopReqHeaders(&reqH)

	for _, dropped := range []string{"Connection", "X-Custom-Hop", "Proxy-Authorization", "Upgrade"} {
		if len(reqH.Peek(dropped)) != 0 {
			t.Fatalf("expected hop-by-hop request header %s stripped", dropped)
		}
	}
	if string(reqH.Peek("X-Safe")) != "keep-me" {
		t.Fatalf("expected X-Safe preserved")
	}

	var respH fasthttp.ResponseHeader
	respH.Set("Connection", "X-Hop-Resp")
	respH.Set("X-Hop-Resp", "drop-me")
	respH.Set("TE", "trailers")
	respH.Set("Transfer-Encoding", "chunked")
	respH.Set("Content-Type", "application/json")
	stripHopByHopRespHeaders(&respH)

	for _, dropped := range []string{"Connection", "X-Hop-Resp", "TE", "Transfer-Encoding"} {
		if len(respH.Peek(dropped)) != 0 {
			t.Fatalf("expected hop-by-hop response header %s stripped", dropped)
		}
	}
	if string(respH.Peek("Content-Type")) != "application/json" {
		t.Fatalf("expected Content-Type preserved")
	}
}

func BenchmarkVerifyAppSignature(b *testing.B) {
	now := time.Now().Unix()
	tsStr := fmt.Sprintf("%d", now)
	q := makeSignedQuery("/backend/leaderboard", now)
	sig := q[len(q)-64:]

	b.ReportAllocs()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		if res := VerifyAppSignature("/backend/leaderboard", tsStr, sig); res != AppSigOK {
			b.Fatalf("unexpected sig result %v", res)
		}
	}
}

func BenchmarkHandleSubmitSeedCheck(b *testing.B) {
	srv, _, st := setupBenchServer(b)
	prevOut := log.Writer()
	log.SetOutput(io.Discard)
	b.Cleanup(func() { log.SetOutput(prevOut) })
	_ = os.Stderr

	pid := "NQ07 0000 0000 0000 0000 0000 0000 0000 0002"
	sess, err := st.CreateSession(pid, "", "")
	if err != nil {
		b.Fatalf("CreateSession: %v", err)
	}
	rleB64 := base64.StdEncoding.EncodeToString([]byte{0x64, 0x64})

	// Pre-mint enough seeds for b.N iterations
	seeds := make([]game.IssuedSeed, 0, b.N)
	for len(seeds) < b.N {
		batch, err := st.IssueSeedBatch(pid)
		if err != nil {
			b.Fatalf("IssueSeedBatch: %v", err)
		}
		seeds = append(seeds, batch...)
	}

	b.ReportAllocs()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		issued := seeds[i]
		payload, _ := json.Marshal(submitReq{
			Session:    fmt.Sprintf("bench-sid-%08d", i),
			Seed:       issued.Seed,
			SeedSig:    issued.Sig,
			SeedExpiry: issued.Expiry,
			Score:      120,
			Ticks:      60,
			Char:       0,
			PlayerID:   pid,
			ReplayLog:  rleB64,
		})
		var ctx fasthttp.RequestCtx
		ctx.Request.Header.SetMethod(http.MethodPost)
		ctx.Request.SetRequestURI("/backend/submit")
		ctx.Request.Header.Set("Authorization", "Bearer "+sess.Token)
		ctx.Request.SetBody(payload)
		srv.handleSubmit(&ctx)
		if ctx.Response.StatusCode() != http.StatusOK {
			b.Fatalf("submit failed status=%d body=%s", ctx.Response.StatusCode(), ctx.Response.Body())
		}
	}
}
