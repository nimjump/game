package handlers

// ratelimit.go — Token bucket rate limiter
//
// Two tiers:
//   guest  (no auth token):  5 req/s   — attack surface is narrow anyway
//   authed (token present):  15 req/s  — normal player will never notice
//
// Per-IP bucket. Cleanup goroutine runs every 5 minutes
// and removes IPs not seen recently — no memory leak.

import (
	"log"
	"sync"
	"sync/atomic"
	"time"

	"github.com/valyala/fasthttp"
)

const (
	guestRate       = 5.0  // tokens/s — guest
	authedRate      = 15.0 // tokens/s — signed user
	strictRate      = 6.0  // tokens/s — sensitive mutating endpoints (submit, verify, ad reward, store)
	burstMult       = 3.0  // instant burst: rate * burstMult (tolerance for short spikes)
	cleanupTTL      = 5 * time.Minute
	rlShardCount    = 64
	maxShardBuckets = 1024

	loginRate      = 0.2 // 1 attempt per 5s sustained
	loginBurstMult = 5.0 // small burst tolerance for a real admin mistyping their password

	rlTierGuest uint8 = iota
	rlTierAuthed
	rlTierStrict
	rlTierLogin
)

type rlKey struct {
	ip   string
	tier uint8
}

type bucket struct {
	tokens    float64
	maxTokens float64
	rate      float64
	lastSeen  time.Time
	mu        sync.Mutex
}

func (b *bucket) take() bool {
	b.mu.Lock()
	defer b.mu.Unlock()

	now := time.Now()
	elapsed := now.Sub(b.lastSeen).Seconds()
	if elapsed < 0 {
		elapsed = 0
	}
	b.lastSeen = now

	b.tokens += elapsed * b.rate
	if b.tokens > b.maxTokens {
		b.tokens = b.maxTokens
	}

	if b.tokens < 1.0 {
		return false
	}
	b.tokens--
	return true
}

type rlShard struct {
	mu      sync.RWMutex
	buckets map[rlKey]*bucket
}

// RateLimiter — 64-shard per-IP token bucket manager built for 10k+ concurrent requests
type RateLimiter struct {
	shards        [rlShardCount]rlShard
	activeBuckets atomic.Int64
}

func NewRateLimiter() *RateLimiter {
	rl := &RateLimiter{}
	for i := range rl.shards {
		rl.shards[i].buckets = make(map[rlKey]*bucket)
	}
	go rl.cleanup()
	return rl
}

// shardFor uses an inlined zero-alloc FNV-1a hash over (ip, tier).
func (rl *RateLimiter) shardFor(key rlKey) *rlShard {
	var h uint32 = 2166136261
	for i := 0; i < len(key.ip); i++ {
		h ^= uint32(key.ip[i])
		h *= 16777619
	}
	h ^= uint32(key.tier)
	h *= 16777619
	return &rl.shards[h&(rlShardCount-1)]
}

func (rl *RateLimiter) getBucket(key rlKey, rate float64, burst float64) *bucket {
	sh := rl.shardFor(key)
	sh.mu.RLock()
	b, ok := sh.buckets[key]
	sh.mu.RUnlock()
	if ok {
		return b
	}

	sh.mu.Lock()
	defer sh.mu.Unlock()
	if b, ok = sh.buckets[key]; ok {
		return b
	}
	if len(sh.buckets) >= maxShardBuckets {
		cutoff := time.Now().Add(-cleanupTTL / 2)
		for k, existing := range sh.buckets {
			existing.mu.Lock()
			stale := existing.lastSeen.Before(cutoff)
			existing.mu.Unlock()
			if stale {
				delete(sh.buckets, k)
				rl.activeBuckets.Add(-1)
			}
		}
	}
	b = &bucket{
		tokens:    rate * burst,
		maxTokens: rate * burst,
		rate:      rate,
		lastSeen:  time.Now(),
	}
	sh.buckets[key] = b
	rl.activeBuckets.Add(1)
	return b
}

// Allow — does this IP have tokens? isAuthed=true uses higher limit.
func (rl *RateLimiter) Allow(ip string, isAuthed bool) bool {
	if isAuthed {
		return rl.getBucket(rlKey{ip: ip, tier: rlTierAuthed}, authedRate, burstMult).take()
	}
	return rl.getBucket(rlKey{ip: ip, tier: rlTierGuest}, guestRate, burstMult).take()
}

// AllowStrict — dedicated per-IP limit for sensitive/expensive routes (submit, ad reward, chest purchase).
func (rl *RateLimiter) AllowStrict(ip string) bool {
	return rl.getBucket(rlKey{ip: ip, tier: rlTierStrict}, strictRate, burstMult).take()
}

// AllowLogin — dedicated per-IP bucket for admin login.
func (rl *RateLimiter) AllowLogin(ip string) bool {
	return rl.getBucket(rlKey{ip: ip, tier: rlTierLogin}, loginRate, loginBurstMult).take()
}

func (rl *RateLimiter) cleanup() {
	ticker := time.NewTicker(cleanupTTL)
	defer ticker.Stop()
	for range ticker.C {
		if rl.activeBuckets.Load() <= 0 {
			continue
		}
		cutoff := time.Now().Add(-cleanupTTL)
		for i := range rl.shards {
			sh := &rl.shards[i]
			sh.mu.RLock()
			empty := len(sh.buckets) == 0
			sh.mu.RUnlock()
			if empty {
				continue
			}
			sh.mu.Lock()
			for k, b := range sh.buckets {
				b.mu.Lock()
				old := b.lastSeen.Before(cutoff)
				b.mu.Unlock()
				if old {
					delete(sh.buckets, k)
					rl.activeBuckets.Add(-1)
				}
			}
			sh.mu.Unlock()
		}
	}
}

func (rl *RateLimiter) Middleware(next fasthttp.RequestHandler, isAuthedFn func(*fasthttp.RequestCtx) bool) fasthttp.RequestHandler {
	return func(ctx *fasthttp.RequestCtx) {
		if ctx.IsOptions() {
			next(ctx)
			return
		}

		ip := realClientIP(ctx)
		authed := isAuthedFn(ctx)

		if !rl.Allow(ip, authed) {
			tier := "guest"
			if authed {
				tier = "authed"
			}
			log.Printf("[RATELIMIT] blocked ip=%s tier=%s path=%s", ip, tier, ctx.Path())
			ctx.SetStatusCode(429)
			ctx.SetBodyString(`{"error":"rate_limited"}`)
			ctx.Response.Header.Set("Content-Type", "application/json")
			ctx.Response.Header.Set("Retry-After", "1")
			return
		}
		next(ctx)
	}
}

// StrictMiddleware enforces a tight per-IP limit that cannot be upgraded by sending a fake Bearer header.
func (rl *RateLimiter) StrictMiddleware(next fasthttp.RequestHandler) fasthttp.RequestHandler {
	return func(ctx *fasthttp.RequestCtx) {
		if ctx.IsOptions() {
			next(ctx)
			return
		}
		ip := realClientIP(ctx)
		if !rl.AllowStrict(ip) {
			log.Printf("[RATELIMIT] blocked strict ip=%s path=%s", ip, ctx.Path())
			ctx.SetStatusCode(429)
			ctx.SetBodyString(`{"error":"rate_limited"}`)
			ctx.Response.Header.Set("Content-Type", "application/json")
			ctx.Response.Header.Set("Retry-After", "2")
			return
		}
		next(ctx)
	}
}

func (rl *RateLimiter) LoginMiddleware(next fasthttp.RequestHandler) fasthttp.RequestHandler {
	return func(ctx *fasthttp.RequestCtx) {
		if ctx.IsOptions() {
			next(ctx)
			return
		}
		ip := realClientIP(ctx)
		if !rl.AllowLogin(ip) {
			log.Printf("[RATELIMIT] blocked admin login attempt ip=%s", ip)
			ctx.SetStatusCode(429)
			ctx.SetBodyString(`{"error":"rate_limited"}`)
			ctx.Response.Header.Set("Content-Type", "application/json")
			ctx.Response.Header.Set("Retry-After", "5")
			return
		}
		next(ctx)
	}
}
