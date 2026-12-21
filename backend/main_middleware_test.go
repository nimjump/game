package main

import (
	"bytes"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"net/http"
	"testing"
	"time"

	"github.com/dgraph-io/badger/v4"
	"github.com/fasthttp/router"
	"github.com/valyala/fasthttp"

	"nimjump-backend/game"
	"nimjump-backend/handlers"
)

func signPathForTest(path string, ts int64) string {
	const key = "nJ9x!kQ7vR2vT8pL0zC5wA1sD4fG6hJ3kM9nB7vX2cQ5wE8rT1yU4iO7pA0sD3fG"
	mac := hmac.New(sha256.New, []byte(key))
	mac.Write([]byte(path))
	mac.Write([]byte(":"))
	mac.Write([]byte(fmt.Sprintf("%d", ts)))
	return hex.EncodeToString(mac.Sum(nil))
}

func TestMainMiddlewareSecurityGates(t *testing.T) {
	t.Setenv("GAME_URL", "http://localhost:3000")
	t.Setenv("BACKEND_URL", "http://localhost:8080")
	handlers.InitURLs()

	db, err := badger.Open(badger.DefaultOptions(t.TempDir()).WithLogger(nil))
	if err != nil {
		t.Fatalf("badger open: %v", err)
	}
	defer db.Close()

	store := game.NewStore(db)
	srv := &handlers.Server{Store: store}
	r := router.New()
	srv.Register(r)

	h := corsMiddleware(r.Handler)

	// 1. Disallowed origin must return 403
	{
		var ctx fasthttp.RequestCtx
		ctx.Request.SetRequestURI("/backend/leaderboard")
		ctx.Request.Header.SetMethod(http.MethodGet)
		ctx.Request.Header.Set("Origin", "https://evil-phish.example")
		h(&ctx)
		if ctx.Response.StatusCode() != fasthttp.StatusForbidden {
			t.Fatalf("expected 403 for untrusted Origin, got %d", ctx.Response.StatusCode())
		}
	}

	// 2. Missing app signature must return 403
	{
		var ctx fasthttp.RequestCtx
		ctx.Request.SetRequestURI("/backend/leaderboard")
		ctx.Request.Header.SetMethod(http.MethodGet)
		h(&ctx)
		if ctx.Response.StatusCode() != fasthttp.StatusForbidden {
			t.Fatalf("expected 403 for unsigned /backend request, got %d", ctx.Response.StatusCode())
		}
	}

	// 3. Stale HMAC timestamp returns clock_skew 403
	{
		oldTs := time.Now().Add(-15 * time.Minute).Unix()
		sig := signPathForTest("/backend/leaderboard", oldTs)
		var ctx fasthttp.RequestCtx
		ctx.Request.SetRequestURI(fmt.Sprintf("/backend/leaderboard?app_ts=%d&app_sig=%s", oldTs, sig))
		ctx.Request.Header.SetMethod(http.MethodGet)
		h(&ctx)
		if ctx.Response.StatusCode() != fasthttp.StatusForbidden || !bytes.Contains(ctx.Response.Body(), []byte("clock_skew")) {
			t.Fatalf("expected 403 clock_skew, got %d body=%s", ctx.Response.StatusCode(), ctx.Response.Body())
		}
	}

	// 4. Oversized body (>64KB on normal /backend route) returns 413 payload_too_large
	{
		ts := time.Now().Unix()
		sig := signPathForTest("/backend/auth/session", ts)
		var ctx fasthttp.RequestCtx
		ctx.Request.SetRequestURI(fmt.Sprintf("/backend/auth/session?app_ts=%d&app_sig=%s", ts, sig))
		ctx.Request.Header.SetMethod(http.MethodPost)
		ctx.Request.SetBody(bytes.Repeat([]byte("A"), 70*1024))
		h(&ctx)
		if ctx.Response.StatusCode() != fasthttp.StatusRequestEntityTooLarge {
			t.Fatalf("expected 413 for >64KB body, got %d", ctx.Response.StatusCode())
		}
	}

	// 5. Security headers set on valid signed response
	{
		ts := time.Now().Unix()
		sig := signPathForTest("/backend/leaderboard", ts)
		var ctx fasthttp.RequestCtx
		ctx.Request.SetRequestURI(fmt.Sprintf("/backend/leaderboard?app_ts=%d&app_sig=%s", ts, sig))
		ctx.Request.Header.SetMethod(http.MethodGet)
		ctx.Request.Header.Set("Origin", "http://localhost:3000")
		h(&ctx)
		if ctx.Response.StatusCode() != http.StatusOK {
			t.Fatalf("expected 200 signed leaderboard, got %d (%s)", ctx.Response.StatusCode(), ctx.Response.Body())
		}
		if string(ctx.Response.Header.Peek("X-Content-Type-Options")) != "nosniff" {
			t.Fatalf("missing X-Content-Type-Options=nosniff")
		}
		if string(ctx.Response.Header.Peek("Referrer-Policy")) != "same-origin" {
			t.Fatalf("missing Referrer-Policy=same-origin")
		}
	}
}
