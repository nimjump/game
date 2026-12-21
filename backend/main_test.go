package main

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"net/http"
	"testing"
	"time"

	"github.com/valyala/fasthttp"

	"nimjump-backend/handlers"
)

func TestBackendSecurityHeadersAndCors(t *testing.T) {
	t.Setenv("GAME_URL", "http://localhost:3000")
	t.Setenv("BACKEND_URL", "http://localhost:8080")
	handlers.InitURLs()

	mw := corsMiddleware(func(ctx *fasthttp.RequestCtx) {
		ctx.SetStatusCode(http.StatusOK)
		ctx.SetBodyString(`{"ok":true}`)
	})

	// 1. /backend/* API response must carry strict anti-framing + CSP headers & Vary: Origin
	now := time.Now().Unix()
	mac := hmac.New(sha256.New, []byte("nJ9x!kQ7vR2vT8pL0zC5wA1sD4fG6hJ3kM9nB7vX2cQ5wE8rT1yU4iO7pA0sD3fG"))
	mac.Write([]byte("/backend/developer-mode:" + fmt.Sprintf("%d", now)))
	sig := hex.EncodeToString(mac.Sum(nil))

	var apiCtx fasthttp.RequestCtx
	apiCtx.Request.Header.SetMethod(http.MethodGet)
	apiCtx.Request.SetRequestURI(fmt.Sprintf("/backend/developer-mode?app_ts=%d&app_sig=%s", now, sig))
	apiCtx.Request.Header.Set("Origin", "http://localhost:3000")
	mw(&apiCtx)

	if apiCtx.Response.StatusCode() != http.StatusOK {
		t.Fatalf("expected 200 on signed /backend/developer-mode, got %d body=%s", apiCtx.Response.StatusCode(), apiCtx.Response.Body())
	}
	if string(apiCtx.Response.Header.Peek("X-Frame-Options")) != "DENY" {
		t.Fatalf("expected X-Frame-Options: DENY on /backend/*, got %q", apiCtx.Response.Header.Peek("X-Frame-Options"))
	}
	if string(apiCtx.Response.Header.Peek("Content-Security-Policy")) != "default-src 'none'; frame-ancestors 'none'" {
		t.Fatalf("unexpected CSP header on /backend/*: %q", apiCtx.Response.Header.Peek("Content-Security-Policy"))
	}
	if string(apiCtx.Response.Header.Peek("Vary")) != "Origin" {
		t.Fatalf("expected Vary: Origin on /backend/*, got %q", apiCtx.Response.Header.Peek("Vary"))
	}
	if methods := string(apiCtx.Response.Header.Peek("Access-Control-Allow-Methods")); methods != "GET, POST, PATCH, DELETE, OPTIONS" {
		t.Fatalf("unexpected Allow-Methods: %q", methods)
	}

	// 2. Game routes "/" and "/nimjump/" must NEVER receive X-Frame-Options: DENY or restrictive CSP
	for _, gamePath := range []string{"/", "/nimjump/index.html"} {
		var gameCtx fasthttp.RequestCtx
		gameCtx.Request.Header.SetMethod(http.MethodGet)
		gameCtx.Request.SetRequestURI(gamePath)
		mw(&gameCtx)

		if len(gameCtx.Response.Header.Peek("X-Frame-Options")) != 0 {
			t.Fatalf("expected NO X-Frame-Options on %s so iframe previews remain functional, got %q",
				gamePath, gameCtx.Response.Header.Peek("X-Frame-Options"))
		}
		if len(gameCtx.Response.Header.Peek("Content-Security-Policy")) != 0 {
			t.Fatalf("expected NO API CSP on %s, got %q",
				gamePath, gameCtx.Response.Header.Peek("Content-Security-Policy"))
		}
	}
}
