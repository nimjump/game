package game

import (
	"archive/zip"
	"encoding/base64"
	"fmt"
	"net/netip"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	badger "github.com/dgraph-io/badger/v4"

	"nimjump-backend/models"
)

func openSecTestStore(tb testing.TB) *Store {
	tb.Helper()
	dir := tb.TempDir()
	opts := badger.DefaultOptions(dir).WithLogger(nil)
	db, err := badger.Open(opts)
	if err != nil {
		tb.Fatalf("badger open: %v", err)
	}
	tb.Cleanup(func() { _ = db.Close() })
	return NewStore(db)
}

func TestClaimSeedAtomicAndRelease(t *testing.T) {
	st := openSecTestStore(t)
	const seed int64 = 9876543210123

	const workers = 16
	var claimed atomic.Int32
	var wg sync.WaitGroup
	start := make(chan struct{})
	for i := 0; i < workers; i++ {
		wg.Add(1)
		go func(idx int) {
			defer wg.Done()
			<-start
			ok, err := st.ClaimSeed(seed, fmt.Sprintf("sess-%d", idx))
			if err != nil {
				t.Errorf("ClaimSeed error: %v", err)
				return
			}
			if ok {
				claimed.Add(1)
			}
		}(i)
	}
	close(start)
	wg.Wait()

	if got := claimed.Load(); got != 1 {
		t.Fatalf("expected exactly 1 atomic ClaimSeed winner, got %d", got)
	}

	if err := st.ReleaseSeed(seed); err != nil {
		t.Fatalf("ReleaseSeed failed: %v", err)
	}
	ok, err := st.ClaimSeed(seed, "sess-after-release")
	if err != nil || !ok {
		t.Fatalf("expected ClaimSeed to succeed after ReleaseSeed, got ok=%v err=%v", ok, err)
	}
}

func writeTestZip(t *testing.T, zipPath string, entries []struct {
	name string
	body string
	mode os.FileMode
}) {
	t.Helper()
	f, err := os.Create(zipPath)
	if err != nil {
		t.Fatalf("create zip: %v", err)
	}
	defer f.Close()
	zw := zip.NewWriter(f)
	for _, e := range entries {
		hdr := &zip.FileHeader{
			Name:   e.name,
			Method: zip.Deflate,
		}
		if e.mode != 0 {
			hdr.SetMode(e.mode)
		}
		w, err := zw.CreateHeader(hdr)
		if err != nil {
			t.Fatalf("zip create header %s: %v", e.name, err)
		}
		if _, err := w.Write([]byte(e.body)); err != nil {
			t.Fatalf("zip write %s: %v", e.name, err)
		}
	}
	if err := zw.Close(); err != nil {
		t.Fatalf("zip close: %v", err)
	}
}

func TestExtractLinuxBinarySecurity(t *testing.T) {
	t.Run("reject_zip_slip", func(t *testing.T) {
		dir := t.TempDir()
		writeTestZip(t, filepath.Join(dir, "replay.zip"), []struct {
			name string
			body string
			mode os.FileMode
		}{
			{name: "../evil.sh", body: "bad", mode: 0o644},
		})
		if _, err := ExtractLinuxBinary(dir); err == nil {
			t.Fatalf("expected zip-slip entry to be rejected")
		}
	})

	t.Run("reject_symlink", func(t *testing.T) {
		dir := t.TempDir()
		writeTestZip(t, filepath.Join(dir, "replay.zip"), []struct {
			name string
			body string
			mode os.FileMode
		}{
			{name: "replay", body: "/etc/passwd", mode: os.ModeSymlink | 0o777},
		})
		if _, err := ExtractLinuxBinary(dir); err == nil {
			t.Fatalf("expected symlink zip entry to be rejected")
		}
	})

	t.Run("reject_disallowed_extension", func(t *testing.T) {
		dir := t.TempDir()
		writeTestZip(t, filepath.Join(dir, "replay.zip"), []struct {
			name string
			body string
			mode os.FileMode
		}{
			{name: "replay", body: "ELF", mode: 0o755},
			{name: "payload.sh", body: "rm -rf /", mode: 0o755},
		})
		if _, err := ExtractLinuxBinary(dir); err == nil {
			t.Fatalf("expected disallowed extension .sh to be rejected")
		}
	})

	t.Run("reject_nested_path", func(t *testing.T) {
		dir := t.TempDir()
		writeTestZip(t, filepath.Join(dir, "replay.zip"), []struct {
			name string
			body string
			mode os.FileMode
		}{
			{name: "sub/replay", body: "ELF", mode: 0o755},
		})
		if _, err := ExtractLinuxBinary(dir); err == nil {
			t.Fatalf("expected nested path to be rejected")
		}
	})

	t.Run("happy_path", func(t *testing.T) {
		dir := t.TempDir()
		writeTestZip(t, filepath.Join(dir, "replay.zip"), []struct {
			name string
			body string
			mode os.FileMode
		}{
			{name: "replay", body: "binary-bytes", mode: 0o755},
			{name: "replay.pck", body: "pck-bytes", mode: 0o644},
		})
		binPath, err := ExtractLinuxBinary(dir)
		if err != nil {
			t.Fatalf("expected valid replay zip to extract, got err=%v", err)
		}
		if filepath.Clean(binPath) != filepath.Clean(filepath.Join(dir, "replay")) {
			t.Fatalf("unexpected binPath: %s", binPath)
		}
		infoBin, err := os.Stat(binPath)
		if err != nil || infoBin.Mode().Perm()&0o111 == 0 {
			t.Fatalf("expected extracted replay binary to have exec bits, perm=%v err=%v", infoBin.Mode().Perm(), err)
		}
		infoPck, err := os.Stat(filepath.Join(dir, "replay.pck"))
		if err != nil || infoPck.Mode().Perm()&0o111 != 0 {
			t.Fatalf("expected replay.pck not to have exec bits, perm=%v err=%v", infoPck.Mode().Perm(), err)
		}
	})
}

func TestValidateRPCURLAndBackupKey(t *testing.T) {
	blockedIPs := []string{
		"127.0.0.1",
		"10.0.0.5",
		"172.16.1.10",
		"192.168.1.1",
		"169.254.169.254",
		"100.64.0.1",
		"::1",
		"fe80::1",
		"fc00::1",
		"fd00:ec2::254",
	}
	for _, s := range blockedIPs {
		addr := netip.MustParseAddr(s)
		if !isBlockedRPCIP(addr) {
			t.Fatalf("expected isBlockedRPCIP(%s) == true", s)
		}
	}
	if isBlockedRPCIP(netip.MustParseAddr("8.8.8.8")) {
		t.Fatalf("did not expect public IP 8.8.8.8 to be blocked")
	}

	t.Setenv("ALLOW_LOCAL_RPC", "")
	badURLs := []string{
		"",
		"ftp://rpc.nimiq.example",
		"http://127.0.0.1:8648",
		"https://169.254.169.254/latest/meta-data",
		"https://localhost:8648",
		"https://user:pass@public.example.com:8648",
	}
	for _, u := range badURLs {
		if err := ValidateRPCURL(u); err == nil {
			t.Fatalf("expected ValidateRPCURL(%q) to fail", u)
		}
	}
	if err := ValidateRPCURL("https://8.8.8.8:8648"); err != nil {
		t.Fatalf("expected public HTTPS URL to pass ValidateRPCURL, got err=%v", err)
	}

	t.Setenv("ALLOW_LOCAL_RPC", "true")
	if err := ValidateRPCURL("http://127.0.0.1:8648"); err != nil {
		t.Fatalf("expected local RPC allowed when ALLOW_LOCAL_RPC=true, got err=%v", err)
	}

	badKeys := []string{
		"",
		"../etc/passwd",
		"backups/../secret.badgerbak",
		"other/snap.badgerbak",
		"backups/a/b.badgerbak",
		"backups/snap.json",
		"backups/snap.badgerbak?x=1",
		"backups/snap.badgerbak#frag",
		"backups/.hidden.badgerbak",
	}
	for _, k := range badKeys {
		if err := ValidateBackupKey(k); err == nil {
			t.Fatalf("expected ValidateBackupKey(%q) to fail", k)
		}
	}
	if err := ValidateBackupKey("backups/nimjump_2026-01-01_000000.badgerbak"); err != nil {
		t.Fatalf("expected valid backup key to pass, got err=%v", err)
	}
}

func TestStoreConfigAndLeaderboardCache(t *testing.T) {
	st := openSecTestStore(t)

	cfg := st.GetAppConfig()
	if cfg.BossKillRewardNIM != nil {
		t.Fatalf("expected nil default pointer")
	}
	v := 4.5
	cfg.BossKillRewardNIM = &v
	if err := st.SaveAppConfig(cfg); err != nil {
		t.Fatalf("SaveAppConfig: %v", err)
	}

	// Mutating returned slice/pointer must NOT mutate cached store value
	got := st.GetAppConfig()
	if got.BossKillRewardNIM == nil || *got.BossKillRewardNIM != 4.5 {
		t.Fatalf("expected BossKillRewardNIM=4.5, got %v", got.BossKillRewardNIM)
	}
	*got.BossKillRewardNIM = 999.0
	got2 := st.GetAppConfig()
	if got2.BossKillRewardNIM == nil || *got2.BossKillRewardNIM != 4.5 {
		t.Fatalf("cache was mutated via caller pointer! got %v", got2.BossKillRewardNIM)
	}

	daily, _ := CurrentPeriods()
	p1 := st.NewGuestPlayerID()
	p2 := st.NewGuestPlayerID()
	now := time.Now().Unix()
	_ = st.Save(&models.Session{
		SessionID:   "sess-lb-1",
		Seed:        101,
		PlayerID:    p1,
		ServerScore: 1500,
		ClientScore: 1500,
		Ticks:       900,
		State:       models.StateCompleted,
		SubmittedAt: now,
	})
	entries, err := st.GetLeaderboardPaged("daily", daily, 10, 0, "")
	if err != nil || len(entries) != 1 || entries[0].PlayerID != p1 {
		t.Fatalf("expected 1 leaderboard entry for p1, got %+v err=%v", entries, err)
	}

	// Saving a higher-scoring session must invalidate leaderboard cache immediately
	_ = st.Save(&models.Session{
		SessionID:   "sess-lb-2",
		Seed:        102,
		PlayerID:    p2,
		ServerScore: 2500,
		ClientScore: 2500,
		Ticks:       1100,
		State:       models.StateCompleted,
		SubmittedAt: now + 1,
	})
	entries, err = st.GetLeaderboardPaged("daily", daily, 10, 0, "")
	if err != nil || len(entries) != 2 || entries[0].PlayerID != p2 {
		t.Fatalf("expected leaderboard cache invalidated with p2 ranked #1, got %+v err=%v", entries, err)
	}
	if _, err := st.SetNickname(p1, "RankTest"); err != nil {
		t.Fatal(err)
	}
	page, err := st.GetLeaderboardPaged("daily", daily, 1, 0, p1)
	if err != nil || len(page) != 2 || !page[1].IsSelf || page[1].PlayerID != p1 || page[1].Rank != 2 || page[1].Nickname != "ranktest" {
		t.Fatalf("off-page self: %+v %v", page, err)
	}
	page, err = st.GetLeaderboardPaged("daily", daily, 1, 1, p1)
	if err != nil || len(page) != 1 || page[0].PlayerID != p1 || page[0].Rank != 2 {
		t.Fatalf("duplicate self: %+v %v", page, err)
	}

}

func TestQuestProgressBatchUpdate(t *testing.T) {
	st := openSecTestStore(t)
	pid := st.NewGuestPlayerID()
	quests, err := st.GetOrCreatePlayerQuests(pid)
	if err != nil {
		t.Fatalf("GetOrCreatePlayerQuests: %v", err)
	}
	res := &GodotReplayResult{
		ServerScore:         1600,
		Ticks:               1200,
		QuestKills:          15,
		QuestFlyingKills:    4,
		QuestMosquitoKills:  2,
		QuestPlatforms:      40,
		QuestCoins:          12,
		QuestBossesDefeated: 1,
		QuestHasResult:      true,
	}
	st.UpdateQuestProgressFromReplay(pid, res, quests)
	st.UpdateQuestProgressFromReplay(pid, res, quests)

	day := today()
	progs := st.AllProgress(pid, day)
	if len(progs) == 0 {
		t.Fatalf("expected quest progress rows persisted after batched update")
	}
	foundBoss := false
	for _, p := range progs {
		if p.QuestID == quests[0].ID {
			foundBoss = true
			if !p.Completed || p.Progress < 1 {
				t.Fatalf("expected Boss Bounty completed in batch update, got %+v", p)
			}
		}
	}
	if !foundBoss {
		t.Fatalf("missing boss bounty progress record")
	}
}

func seedBenchmarkSessions(b *testing.B, count int) *Store {
	b.Helper()
	st := openSecTestStore(b)
	bigLog := base64.StdEncoding.EncodeToString([]byte(strings.Repeat("ABCD", 2048))) // ~11 KB replay log
	now := time.Now().Unix()
	for i := 0; i < count; i++ {
		pid := fmt.Sprintf("NQ%02d BENCH PLAYER %04d", i%10, i)
		_ = st.Save(&models.Session{
			SessionID:   fmt.Sprintf("bench-sess-%05d", i),
			Seed:        int64(10000 + i),
			PlayerID:    pid,
			Nickname:    fmt.Sprintf("Runner%d", i%25),
			ClientScore: 500 + i*10,
			ServerScore: 500 + i*10,
			Ticks:       1000 + i,
			Char:        i % 5,
			State:       models.StateCompleted,
			Log:         bigLog,
			CreatedAt:   now - int64(i),
			SubmittedAt: now - int64(i),
		})
	}
	return st
}

func BenchmarkListVsListSummaries(b *testing.B) {
	st := seedBenchmarkSessions(b, 200)
	b.Run("List_FullSessionDecode", func(b *testing.B) {
		b.ReportAllocs()
		for i := 0; i < b.N; i++ {
			res := st.List(false, 0)
			if len(res) != 200 {
				b.Fatalf("len=%d", len(res))
			}
		}
	})
	b.Run("ListSummaries_NoLogDecode", func(b *testing.B) {
		b.ReportAllocs()
		for i := 0; i < b.N; i++ {
			res := st.ListSummaries(false, 0)
			if len(res) != 200 {
				b.Fatalf("len=%d", len(res))
			}
		}
	})
}

func BenchmarkGetLeaderboardPagedCached(b *testing.B) {
	st := seedBenchmarkSessions(b, 150)
	daily, _ := CurrentPeriods()
	_, _ = st.GetLeaderboardPaged("daily", daily, 20, 0, "")
	b.ReportAllocs()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		entries, err := st.GetLeaderboardPaged("daily", daily, 20, 0, "")
		if err != nil || len(entries) == 0 {
			b.Fatalf("unexpected leaderboard error=%v len=%d", err, len(entries))
		}
	}
}

func BenchmarkGetAppConfig(b *testing.B) {
	st := openSecTestStore(b)
	_ = st.GetAppConfig()
	b.ReportAllocs()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		cfg := st.GetAppConfig()
		_ = cfg.DailyLeaderboardEnabled
	}
}
