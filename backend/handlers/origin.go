package handlers

// origin.go — single source of truth for "does this request/connection come
// from somewhere we actually expect" (the game's own domain, our own backend
// domain, or a local dev box). Used by main.go's CORS middleware (rejects
// disallowed browser Origins on every /backend/* HTTP request).
//
// Important honesty check: this is a real, meaningful hardening layer
// against "some other website's JS quietly calls our API" or "a random
// script pretends to be a browser tab hitting our WebSocket" — browsers
// always send a genuine Origin header on cross-origin fetches and on every
// WebSocket handshake, and they can't be scripted into lying about it from
// inside a real browser context. It is NOT a substitute for real
// authentication (tokens, room-turn checks, etc — all still enforced
// separately) because a non-browser client (curl, a bot, a custom script)
// can set an arbitrary Origin header itself with zero effort. "Impossible
// for outside connections" isn't achievable for a public web game whose
// entire client is downloadable JS/WASM — there's no secret that survives
// being shipped to every visitor's browser. What this DOES reliably block:
// other real websites/apps embedding or scripting against our API from
// inside an actual browser, and it raises the bar for casual/automated
// scanning that doesn't bother spoofing headers.

import (
	"log"
	"net/url"
	"os"
	"strings"

	"github.com/valyala/fasthttp"
)

// Both URLs come from backend/.env — GAME_URL and BACKEND_URL, with safe
// localhost defaults so local/container deployments boot out of the box.

var (
	resolvedGameURL    string
	resolvedBackendURL string

	// allowedOrigins — exact matches, built by InitURLs from the two env
	// vars.
	allowedOrigins = map[string]bool{}
)

// InitURLs — resolves GAME_URL / BACKEND_URL and builds the CORS allowlist.
func InitURLs() {
	resolvedGameURL = urlEnvOrDefault("GAME_URL", "http://127.0.0.1:3000")
	resolvedBackendURL = urlEnvOrDefault("BACKEND_URL", "http://127.0.0.1:8080")

	allowedOrigins = map[string]bool{
		gameURL():    true, // the game's public URL
		backendURL(): true, // the backend's own URL — same-origin case
	}
	log.Printf("[CONFIG] GAME_URL=%s BACKEND_URL=%s (CORS allowlist built from these)",
		resolvedGameURL, resolvedBackendURL)
}

// gameURL — the game's public URL, and the SINGLE source of truth for it
// across the whole backend.
func gameURL() string { return resolvedGameURL }

// backendURL — this backend's own public URL.
func backendURL() string { return resolvedBackendURL }

func urlEnvOrDefault(key, fallback string) string {
	v := strings.TrimRight(strings.TrimSpace(os.Getenv(key)), "/")
	if v == "" {
		return fallback
	}
	if !strings.HasPrefix(v, "http://") && !strings.HasPrefix(v, "https://") {
		log.Fatalf("[CONFIG] %s must start with http:// or https:// (got %q)", key, v)
	}
	return v
}

var extraAllowedOrigins = loadExtraAllowedOrigins()

var allowTrycloudflareOrigins = os.Getenv("ALLOW_TRYCLOUDFLARE_ORIGINS") == "true"
var allowRunAppOrigins = os.Getenv("ALLOW_RUN_APP_ORIGINS") == "true"

func loadExtraAllowedOrigins() map[string]bool {
	m := map[string]bool{}
	raw := os.Getenv("EXTRA_ALLOWED_ORIGINS")
	if raw == "" {
		return m
	}
	var added []string
	for _, o := range strings.Split(raw, ",") {
		o = strings.TrimSpace(o)
		if o == "" {
			continue
		}
		m[o] = true
		added = append(added, o)
	}
	if len(added) > 0 {
		log.Printf("[CORS] EXTRA_ALLOWED_ORIGINS: allowing %v in addition to the fixed production origins", added)
	}
	return m
}

// IsAllowedOrigin — true if `origin` is one we recognize, empty (no Origin
// header at all — native clients, some WebViews, and non-browser callers),
// local-dev (localhost/127.0.0.1, any port), Cloud Run preview (*.run.app),
// or explicitly allowlisted via EXTRA_ALLOWED_ORIGINS.
func IsAllowedOrigin(origin string) bool {
	if origin == "" {
		return true
	}
	if allowedOrigins[origin] {
		return true
	}
	if extraAllowedOrigins[origin] {
		return true
	}
	if allowTrycloudflareOrigins && strings.HasPrefix(origin, "https://") && strings.HasSuffix(origin, ".trycloudflare.com") {
		return true
	}
	if allowRunAppOrigins && strings.HasPrefix(origin, "https://") && strings.HasSuffix(origin, ".run.app") {
		return true
	}
	if strings.HasPrefix(origin, "http://localhost:") || origin == "http://localhost" ||
		strings.HasPrefix(origin, "http://127.0.0.1:") || origin == "http://127.0.0.1" {
		return true
	}
	return false
}

// IsAllowedRequestOrigin validates Origin against static allowlists as well as
// the active request's own Host / X-Forwarded-Host header (same-origin behind trusted reverse proxy).
func IsAllowedRequestOrigin(ctx *fasthttp.RequestCtx, origin string) bool {
	if origin == "" {
		return true
	}
	if IsAllowedOrigin(origin) {
		return true
	}
	u, err := url.Parse(origin)
	if err != nil || u.Host == "" {
		return false
	}
	scheme := strings.ToLower(u.Scheme)
	if scheme != "http" && scheme != "https" {
		return false
	}
	if ctx == nil {
		return false
	}
	var reqHost string
	if isTrustedProxy(ctx) {
		reqHost = strings.TrimSpace(string(ctx.Request.Header.Peek("X-Forwarded-Host")))
	}
	if reqHost == "" {
		reqHost = strings.TrimSpace(string(ctx.Host()))
	}
	if idx := strings.Index(reqHost, ","); idx >= 0 {
		reqHost = strings.TrimSpace(reqHost[:idx])
	}
	return reqHost != "" && strings.EqualFold(u.Host, reqHost)
}

