package game

import (
	"testing"

	badger "github.com/dgraph-io/badger/v4"
	"nimjump-backend/models"
)

func openTestStore(t *testing.T) *Store {
	t.Helper()
	dir := t.TempDir()
	opts := badger.DefaultOptions(dir).WithLogger(nil)
	db, err := badger.Open(opts)
	if err != nil {
		t.Fatalf("badger open: %v", err)
	}
	t.Cleanup(func() { _ = db.Close() })
	return NewStore(db)
}

func TestChestsShardsAndCharacterLock(t *testing.T) {
	st := openTestStore(t)
	pid := st.NewGuestPlayerID()

	inv, err := st.GetOrInitInventory(pid)
	if err != nil {
		t.Fatalf("GetOrInitInventory: %v", err)
	}
	if inv.Chests != 1 || len(inv.UnlockedChars) != 1 || inv.UnlockedChars[0] != 0 {
		t.Fatalf("unexpected initial inventory: %+v", inv)
	}
	if _, err := st.SelectCharacter(pid, 1); err == nil {
		t.Fatalf("expected locked character error")
	}

	_, _ = st.AddChests(pid, 3)
	reward, after, err := st.OpenChest(pid)
	if err != nil {
		t.Fatalf("OpenChest: %v", err)
	}
	if reward.ShardsGained <= 0 || after.Chests != 3 {
		t.Fatalf("unexpected chest open result reward=%+v chests=%d", reward, after.Chests)
	}
}

func TestStreak7DayCalendar(t *testing.T) {
	st := openTestStore(t)
	pid := st.NewGuestPlayerID()

	res, err := st.ClaimStreakReward(pid, "127.0.0.1")
	if err != nil {
		t.Fatalf("ClaimStreakReward: %v", err)
	}
	if res.Day != 1 || res.Chests != 1 || res.AmountNIM != 1 {
		t.Fatalf("unexpected day 1 streak claim: %+v", res)
	}

	res2, err := st.ClaimStreakReward(pid, "127.0.0.1")
	if err != nil || !res2.AlreadyClaimed {
		t.Fatalf("expected AlreadyClaimed=true, got %+v err=%v", res2, err)
	}

	inv, _ := st.GetOrInitInventory(pid)
	if inv.Chests != 2 || inv.NIMBalance != 1 {
		t.Fatalf("expected 2 chests and 1 NIM balance, got chests=%d nim=%d", inv.Chests, inv.NIMBalance)
	}
}

func TestDailyBossBountyAndQuests(t *testing.T) {
	st := openTestStore(t)
	pid := st.NewGuestPlayerID()

	quests, err := st.GetOrCreatePlayerQuests(pid)
	if err != nil {
		t.Fatalf("GetOrCreatePlayerQuests: %v", err)
	}
	if len(quests) != 6 || !quests[0].IsBossBounty || quests[0].Type != models.QuestBossBounty {
		t.Fatalf("expected slot 0 to be Boss Bounty + 5 quests, got %+v", quests)
	}

	st.UpdateQuestProgressFromReplay(pid, &GodotReplayResult{
		ServerScore:         1200,
		Ticks:               1800,
		QuestBossesDefeated: 1,
		QuestHasResult:      true,
	}, quests)

	allProg := st.AllProgress(pid, today())
	foundBounty := false
	for _, p := range allProg {
		if p.QuestID == quests[0].ID {
			foundBounty = true
			if !p.Completed || p.Progress != 1 {
				t.Fatalf("expected boss bounty completed, got %+v", p)
			}
		}
	}
	if !foundBounty {
		t.Fatalf("expected boss bounty in AllProgress(%s)", today())
	}
}

func TestAdminBossRewardsConfig(t *testing.T) {
	st := openTestStore(t)
	pid := st.NewGuestPlayerID()

	if got := st.BossBountyRewardNIM(); got != DefaultBossBountyRewardNIM {
		t.Fatalf("default BossBountyRewardNIM = %v, want %v", got, DefaultBossBountyRewardNIM)
	}
	if got := st.BossKillRewardNIM(); got != DefaultBossKillRewardNIM {
		t.Fatalf("default BossKillRewardNIM = %v, want %v", got, DefaultBossKillRewardNIM)
	}

	// Generate quests under default config first (cached in BadgerDB)
	quests, err := st.GetOrCreatePlayerQuests(pid)
	if err != nil {
		t.Fatalf("GetOrCreatePlayerQuests: %v", err)
	}
	if quests[0].RewardNIM != DefaultBossBountyRewardNIM {
		t.Fatalf("initial bounty reward = %v, want %v", quests[0].RewardNIM, DefaultBossBountyRewardNIM)
	}

	// Admin updates Boss Bounty to 12.5 NIM and Boss Kill to 3.0 NIM
	bountyVal := 12.5
	killVal := 3.0
	cfg := st.GetAppConfig()
	cfg.BossBountyRewardNIM = &bountyVal
	cfg.BossKillRewardNIM = &killVal
	if err := st.SaveAppConfig(cfg); err != nil {
		t.Fatalf("SaveAppConfig: %v", err)
	}

	// Mid-day cached daily quests must immediately reflect updated Boss Bounty reward
	questsAfter, err := st.GetOrCreatePlayerQuests(pid)
	if err != nil {
		t.Fatalf("GetOrCreatePlayerQuests after update: %v", err)
	}
	if questsAfter[0].RewardNIM != 12.5 {
		t.Fatalf("updated bounty reward = %v, want 12.5", questsAfter[0].RewardNIM)
	}
	if got := st.BossKillRewardNIM(); got != 3.0 {
		t.Fatalf("updated BossKillRewardNIM = %v, want 3.0", got)
	}

	// Explicit 0 must be respected (not fall back to default)
	zero := 0.0
	cfg = st.GetAppConfig()
	cfg.BossBountyRewardNIM = &zero
	cfg.BossKillRewardNIM = &zero
	if err := st.SaveAppConfig(cfg); err != nil {
		t.Fatalf("SaveAppConfig zero: %v", err)
	}
	if got := st.BossBountyRewardNIM(); got != 0.0 {
		t.Fatalf("zero BossBountyRewardNIM = %v, want 0", got)
	}
	if got := st.BossKillRewardNIM(); got != 0.0 {
		t.Fatalf("zero BossKillRewardNIM = %v, want 0", got)
	}
}

func TestStreakPayoutSchedule(t *testing.T) {
	st := openTestStore(t)
	for day, want := range map[int]int{1: 1, 2: 2, 7: 7, 8: 8, 9: 9, 10: 10, 11: 10, 21: 10} {
		if st.StreakCalendarReward(day).NIM != want || st.ComputeStreakReward(day) != float64(want) {
			t.Fatalf("day %d expected %d", day, want)
		}
	}
}
