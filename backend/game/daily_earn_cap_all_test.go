package game

import (
	"fmt"
	"math"
	"sync"
	"testing"

	badger "github.com/dgraph-io/badger/v4"
)

func openCapTestStore(t *testing.T) *Store {
	t.Helper()
	opts := badger.DefaultOptions(t.TempDir()).WithLogger(nil)
	db, err := badger.Open(opts)
	if err != nil {
		t.Fatalf("badger open: %v", err)
	}
	t.Cleanup(func() { _ = db.Close() })
	return NewStore(db)
}

func TestGlobalDailyCapCoversBossCoinsQuestStreakLeaderboard(t *testing.T) {
	s := openCapTestStore(t)
	playerID := "player_cap_test_1"
	capNIM := s.DailyCapNIM(playerID) // default 100.0

	// 1. In-game coins: 30 NIM
	gotCoins, err := s.QueueRewardCapped(playerID, 30.0, 30)
	if err != nil || math.Abs(gotCoins-30.0) > 1e-6 {
		t.Fatalf("coins expected 30, got %.4f err=%v", gotCoins, err)
	}

	// 2. Boss kills (10 bosses x 5 NIM = 50 NIM) -> total 80 NIM
	rBoss1, gotBoss1, err := s.QueueRewardCappedWithReason(playerID, 50.0, "boss_kill:count=10")
	if err != nil || rBoss1 == nil || math.Abs(gotBoss1-50.0) > 1e-6 {
		t.Fatalf("boss1 expected 50, got %.4f err=%v", gotBoss1, err)
	}

	// 3. Another boss kill wave (10 bosses = 50 NIM) -> must clamp to remaining 20 NIM!
	rBoss2, gotBoss2, err := s.QueueRewardCappedWithReason(playerID, 50.0, "boss_kill:count=10")
	if err != nil || rBoss2 == nil || math.Abs(gotBoss2-20.0) > 1e-6 {
		t.Fatalf("boss2 expected clamped 20, got %.4f err=%v", gotBoss2, err)
	}

	// 4. Cap is now 100/100 FULL: further boss kills, quests, streaks, leaderboards MUST queue 0 NIM
	if r, got, err := s.QueueRewardCappedWithReason(playerID, 50.0, "boss_kill:count=10"); err != nil || r != nil || got != 0 {
		t.Fatalf("boss3 after full cap must be 0/nil, got %.4f reward=%v err=%v", got, r, err)
	}
	if r, err := s.QueueReward(playerID, 35.0, "quest_claim:bounty_1"); err != nil || r != nil {
		t.Fatalf("quest_claim after full cap must be nil, got %v err=%v", r, err)
	}
	if r, err := s.QueueReward(playerID, 15.0, "streak:day=7"); err != nil || r != nil {
		t.Fatalf("streak after full cap must be nil, got %v err=%v", r, err)
	}
	if r, err := s.QueueReward(playerID, 100.0, "leaderboard:daily:2026-12-24:rank1"); err != nil || r != nil {
		t.Fatalf("leaderboard after full cap must be nil, got %v err=%v", r, err)
	}

	stats := s.GetDailyCapStats(playerID)
	if math.Abs(stats.EarnedToday-capNIM) > 1e-6 || !stats.IsFull || stats.Remaining != 0 {
		t.Fatalf("unexpected daily cap stats: %+v", stats)
	}

	// 5. VS refund via QueueRewardRaw MUST still succeed even when daily cap is full
	raw, err := s.QueueRewardRaw(playerID, 25.0, "vs_refund:room1")
	if err != nil || raw == nil || math.Abs(raw.AmountNIM-25.0) > 1e-6 {
		t.Fatalf("QueueRewardRaw (refund) should not be blocked by daily cap: got %v err=%v", raw, err)
	}
}

func TestGlobalDailyCapConcurrentBossFarmingNeverExceedsCap(t *testing.T) {
	s := openCapTestStore(t)
	playerID := "player_concurrent_boss"
	capNIM := s.DailyCapNIM(playerID)

	var wg sync.WaitGroup
	var mu sync.Mutex
	var totalPaid float64

	for i := 0; i < 30; i++ {
		wg.Add(1)
		go func(idx int) {
			defer wg.Done()
			_, actual, err := s.QueueRewardCappedWithReason(playerID, 15.0, fmt.Sprintf("boss_kill:count=3:run=%d", idx))
			if err != nil {
				return
			}
			mu.Lock()
			totalPaid += actual
			mu.Unlock()
		}(i)
	}
	wg.Wait()

	if totalPaid > capNIM+1e-6 {
		t.Fatalf("daily cap exceeded under concurrency: paid=%.4f > cap=%.4f", totalPaid, capNIM)
	}
	stats := s.GetDailyCapStats(playerID)
	if stats.EarnedToday > capNIM+1e-6 {
		t.Fatalf("DB daily earned exceeded cap: %.4f > %.4f", stats.EarnedToday, capNIM)
	}
}
