package handlers

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"testing"
	"time"
)

func signForTest(path string, ts int64) (string, string) {
	tsStr := strconv.FormatInt(ts, 10)
	mac := hmac.New(sha256.New, []byte(appSigningKey))
	mac.Write([]byte(path))
	mac.Write([]byte(":"))
	mac.Write([]byte(tsStr))
	return tsStr, hex.EncodeToString(mac.Sum(nil))
}

func TestVerifyAppSignatureCases(t *testing.T) {
	now := time.Now().Unix()
	tsStr, sig := signForTest("/backend/leaderboard", now)
	if got := VerifyAppSignature("/backend/leaderboard", tsStr, sig); got != AppSigOK {
		t.Fatalf("expected AppSigOK, got %v", got)
	}
	oldTs, oldSig := signForTest("/backend/leaderboard", now-600)
	if got := VerifyAppSignature("/backend/leaderboard", oldTs, oldSig); got != AppSigClockSkew {
		t.Fatalf("expected AppSigClockSkew, got %v", got)
	}
	if got := VerifyAppSignature("/backend/leaderboard", tsStr, "deadbeef"); got != AppSigInvalid {
		t.Fatalf("expected AppSigInvalid for short sig, got %v", got)
	}
	if got := VerifyAppSignature("/backend/other", tsStr, sig); got != AppSigInvalid {
		t.Fatalf("expected AppSigInvalid for mismatched path, got %v", got)
	}
}

func BenchmarkVerifyAppSignatureHotPath(b *testing.B) {
	tsStr, sig := signForTest("/backend/leaderboard", time.Now().Unix())
	b.ReportAllocs()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		if VerifyAppSignature("/backend/leaderboard", tsStr, sig) != AppSigOK {
			b.Fatal("unexpected invalid sig")
		}
	}
}

func BenchmarkRateLimiterAllowHotPath(b *testing.B) {
	rl := &RateLimiter{}
	for i := range rl.shards {
		rl.shards[i].buckets = make(map[rlKey]*bucket)
	}
	rl.Allow("203.0.113.42", true)
	b.ReportAllocs()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		rl.Allow("203.0.113.42", true)
	}
}
