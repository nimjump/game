package game

import (
	"crypto/md5"
	"encoding/json"
	"fmt"
	"log"
	"strings"
	"sync"
	"time"

	badger "github.com/dgraph-io/badger/v4"
	"nimjump-backend/models"
)

var claimingQuests sync.Map

func TryClaimQuestLock(playerID, questID string) (release func(), ok bool) {
	key := playerID + "|" + questID
	if _, already := claimingQuests.LoadOrStore(key, struct{}{}); already {
		return func() {}, false
	}
	return func() { claimingQuests.Delete(key) }, true
}

func today() string {
	return time.Now().In(utc3).Format("2006-01-02")
}

type bossBountyDef struct {
	Name   string
	Biome  string
	Sprite string
}

var dailyBossRotation = []bossBountyDef{
	{Name: "Storm Overlord", Biome: "Sky", Sprite: "res://assets/bosses/boss0_1.png"},
	{Name: "Magma Titan", Biome: "Volcano", Sprite: "res://assets/bosses/boss1_1.png"},
	{Name: "Void Dreadnought", Biome: "Space", Sprite: "res://assets/bosses/boss2_1.png"},
	{Name: "Frost Leviathan", Biome: "Ice", Sprite: "res://assets/bosses/boss3_1.png"},
	{Name: "Venom Hydra", Biome: "Swamp", Sprite: "res://assets/bosses/boss4_1.png"},
	{Name: "Citadel Automaton", Biome: "Cyber", Sprite: "res://assets/bosses/boss5_1.png"},
}

func generateBossBounty(playerID, day string, rewardNIM float64) models.Quest {
	now := time.Now().In(utc3)
	idx := (int(now.YearDay()) + int(now.Weekday())) % len(dailyBossRotation)
	if idx < 0 {
		idx = 0
	}
	b := dailyBossRotation[idx]
	ph := md5.Sum([]byte(playerID))
	phex := fmt.Sprintf("%x", ph[:3])
	id := fmt.Sprintf("bounty_%s_%s", day, phex)
	if rewardNIM < 0 {
		rewardNIM = 0
	}
	return models.Quest{
		ID:           id,
		Type:         models.QuestBossBounty,
		Title:        "Boss Bounty: Defeat " + b.Name,
		Description:  fmt.Sprintf("Reach 800m+ in %s Biome & defeat %s in a single run", b.Biome, b.Name),
		Target:       1,
		RewardNIM:    rewardNIM,
		RewardChests: 2,
		IsBossBounty: true,
		BossBiome:    b.Biome,
		BossSprite:   b.Sprite,
		Day:          day,
	}
}

// DailyQuests returns today's featured Boss Bounty plus 5 daily quests for a player.
func (s *Store) DailyQuests(playerID string) []models.Quest {
	day := today()
	cfg := s.GetAppConfig()
	quests := make([]models.Quest, 6)
	quests[0] = generateBossBounty(playerID, day, s.BossBountyRewardNIM())
	used := map[int]bool{}
	for i := 0; i < 5; i++ {
		quests[i+1] = generateQuest(playerID, day, i, cfg.QuestRewardOverrides, cfg.QuestTargetOverrides, used)
	}
	return quests
}

func questPoolKey(idx int) string {
	return fmt.Sprintf("idx:%d", idx)
}

type QuestPoolEntry struct {
	Idx              int     `json:"idx"`
	QuestType        string  `json:"quest_type"`
	Target           int     `json:"target"`
	DefaultTarget    int     `json:"default_target"`
	Description      string  `json:"description"`
	DefaultRewardNIM float64 `json:"default_reward_nim"`
	RewardNIM        float64 `json:"reward_nim"`
	Overridden       bool    `json:"overridden"`
	TargetOverridden bool    `json:"target_overridden"`
}

func (s *Store) QuestPoolWithOverrides() []QuestPoolEntry {
	cfg := s.GetAppConfig()
	rewardOverrides := cfg.QuestRewardOverrides
	targetOverrides := cfg.QuestTargetOverrides
	out := make([]QuestPoolEntry, 0, len(questPool))
	for i, t := range questPool {
		key := questPoolKey(i)

		reward := t.reward
		rewardOverridden := false
		if v, ok := rewardOverrides[key]; ok {
			reward = v
			rewardOverridden = true
		}

		target := t.target
		targetOverridden := false
		if v, ok := targetOverrides[key]; ok {
			target = v
			targetOverridden = true
		}

		out = append(out, QuestPoolEntry{
			Idx:              i,
			QuestType:        string(t.qtype),
			Target:           target,
			DefaultTarget:    t.target,
			Description:      questDescription(t, target),
			DefaultRewardNIM: t.reward,
			RewardNIM:        reward,
			Overridden:       rewardOverridden,
			TargetOverridden: targetOverridden,
		})
	}
	return out
}

func (s *Store) SetQuestRewardOverride(poolIdx int, rewardNIM *float64) error {
	if poolIdx < 0 || poolIdx >= len(questPool) {
		return fmt.Errorf("no quest template at idx=%d", poolIdx)
	}
	cfg := s.GetAppConfig()
	if cfg.QuestRewardOverrides == nil {
		cfg.QuestRewardOverrides = map[string]float64{}
	}
	key := questPoolKey(poolIdx)
	if rewardNIM == nil {
		delete(cfg.QuestRewardOverrides, key)
	} else {
		cfg.QuestRewardOverrides[key] = *rewardNIM
	}
	return s.SaveAppConfig(cfg)
}

func (s *Store) SetQuestTargetOverride(poolIdx int, target *int) error {
	if poolIdx < 0 || poolIdx >= len(questPool) {
		return fmt.Errorf("no quest template at idx=%d", poolIdx)
	}
	if target != nil && *target <= 0 {
		return fmt.Errorf("target must be > 0")
	}
	cfg := s.GetAppConfig()
	if cfg.QuestTargetOverrides == nil {
		cfg.QuestTargetOverrides = map[string]int{}
	}
	key := questPoolKey(poolIdx)
	if target == nil {
		delete(cfg.QuestTargetOverrides, key)
	} else {
		cfg.QuestTargetOverrides[key] = *target
	}
	return s.SaveAppConfig(cfg)
}

type questTemplate struct {
	qtype   models.QuestType
	target  int
	descFmt string
	reward  float64
}

var questPool = []questTemplate{
	{models.QuestScore, 1500, "Score %d points in a single match", 5.0},
	{models.QuestScore, 2500, "Score %d points in a single match", 5.0},
	{models.QuestScore, 4000, "Score %d points in a single match", 5.0},
	{models.QuestTotalScore, 5000, "Earn %d total points today", 5.0},
	{models.QuestTotalScore, 10000, "Earn %d total points today", 5.0},

	{models.QuestGames, 3, "Play %d matches today (300+ points each)", 5.0},
	{models.QuestGames5, 5, "Play %d matches today (300+ points each)", 5.0},
	{models.QuestGames10, 10, "Play %d matches today (300+ points each) — keep the streak alive!", 5.0},

	{models.QuestKills, 10, "Kill %d enemies in a single match", 5.0},
	{models.QuestKills, 20, "Kill %d enemies in a single match", 5.0},
	{models.QuestKills, 30, "Kill %d enemies in a single match", 5.0},
	{models.QuestKillsTotal, 40, "Kill %d enemies across all matches today", 5.0},
	{models.QuestKillsTotal, 80, "Kill %d enemies across all matches today", 5.0},
	{models.QuestMosquito, 5, "Stomp %d mosquitoes", 5.0},
	{models.QuestMosquito, 10, "Stomp %d mosquitoes", 5.0},
	{models.QuestFlying, 8, "Kill %d flying enemies", 5.0},
	{models.QuestFlying, 15, "Kill %d flying enemies", 5.0},
	{models.QuestNoDmgKill, 3, "Kill %d enemies without taking any damage", 5.0},
	{models.QuestNoDmgKill, 6, "Kill %d enemies without taking any damage", 5.0},
	{models.QuestMultiKill, 3, "Kill %d different enemy types in one match", 5.0},

	{models.QuestAltitude, 2000, "Reach score %d in a single match", 5.0},
	{models.QuestAltitude, 3500, "Reach score %d in a single match", 5.0},
	{models.QuestNoHit, 1000, "Reach %d points without taking any damage", 5.0},
	{models.QuestSpeedrun, 1, "Reach 1000 points in under 90 seconds", 5.0},

	{models.QuestCoinTotal, 10, "Collect %d coins today", 5.0},
	{models.QuestCoinTotal, 25, "Collect %d coins today", 5.0},
	{models.QuestCoinMatch, 5, "Collect %d coins in one match", 5.0},
	{models.QuestCoinMatch, 8, "Collect %d coins in one match", 5.0},
	{models.QuestGoldenCarot, 2, "Collect %d golden carrots in one match", 5.0},
	{models.QuestGoldenCarot, 4, "Collect %d golden carrots in one match", 5.0},
	{models.QuestItemHunter, 5, "Pick up %d different item types today", 5.0},
	{models.QuestPowerup, 2, "Use %d powerups in one match", 5.0},
	{models.QuestPowerup, 4, "Use %d powerups in one match", 5.0},
	{models.QuestNoCoins, 1, "Reach 500+ points without collecting any coins", 5.0},

	{models.QuestStreak, 3, "Pass 500 points in %d separate matches today", 5.0},
	{models.QuestPacifist, 500, "Reach %d points without killing a single enemy", 5.0},
	{models.QuestNoDmgMatch, 1, "Complete a match with min 500 points and no damage taken", 5.0},
	{models.QuestHighJumpOnly, 500, "Reach height %d using only jumps (no powerups)", 5.0},
}

func questDescription(t questTemplate, effectiveTarget int) string {
	if strings.Contains(t.descFmt, "%d") {
		return fmt.Sprintf(t.descFmt, effectiveTarget)
	}
	return t.descFmt
}

func generateQuest(playerID, day string, idx int, rewardOverrides map[string]float64, targetOverrides map[string]int, used map[int]bool) models.Quest {
	h := md5.Sum([]byte(fmt.Sprintf("%s:%s:%d", playerID, day, idx)))
	seed := int(h[0])<<8 | int(h[1])

	offset := (idx * (len(questPool) / 5)) % len(questPool)
	poolIdx := (seed + offset) % len(questPool)

	for used[poolIdx] {
		poolIdx = (poolIdx + 1) % len(questPool)
	}
	used[poolIdx] = true

	t := questPool[poolIdx]
	key := questPoolKey(poolIdx)

	reward := t.reward
	if v, ok := rewardOverrides[key]; ok {
		reward = v
	}
	target := t.target
	if v, ok := targetOverrides[key]; ok {
		target = v
	}

	ph := md5.Sum([]byte(playerID))
	phex := fmt.Sprintf("%x", ph[:3])
	id := fmt.Sprintf("q_%s_%s_%d", day, phex, idx)
	return models.Quest{
		ID:           id,
		Type:         t.qtype,
		Description:  questDescription(t, target),
		Target:       target,
		RewardNIM:    reward,
		RewardChests: 1,
		Day:          day,
	}
}

func playerQuestsKey(playerID, day string) []byte {
	return []byte(fmt.Sprintf("pq:%s:%s", playerID, day))
}

// GetOrCreatePlayerQuests returns the player's boss bounty + 5 daily quests for today.
func (s *Store) GetOrCreatePlayerQuests(playerID string) ([]models.Quest, error) {
	day := today()
	key := playerQuestsKey(playerID, day)

	var existing []models.Quest
	err := s.db.View(func(txn *badger.Txn) error {
		item, err := txn.Get(key)
		if err != nil {
			return err
		}
		return item.Value(func(v []byte) error {
			return json.Unmarshal(v, &existing)
		})
	})
	if err == nil && len(existing) >= 6 && existing[0].IsBossBounty {
		// Always sync the featured Boss Bounty reward with live admin config so
		// mid-day admin updates immediately reflect for players who haven't claimed yet.
		existing[0].RewardNIM = s.BossBountyRewardNIM()
		return existing, nil
	}
	if err != nil && err != badger.ErrKeyNotFound {
		return nil, fmt.Errorf("quest DB read error: %w", err)
	}

	quests := s.DailyQuests(playerID)

	data, _ := json.Marshal(quests)
	_ = s.db.Update(func(txn *badger.Txn) error {
		return txn.SetEntry(
			badger.NewEntry(key, data).WithTTL(48 * time.Hour),
		)
	})
	log.Printf("[QUESTS] generated new set (with boss bounty) for player=%s day=%s", playerID[:min8s(playerID)], day)
	return quests, nil
}

func questProgressKey(playerID, questID string) []byte {
	return []byte(fmt.Sprintf("qp:%s:%s", playerID, questID))
}

func (s *Store) GetProgress(playerID, questID string) (*models.PlayerQuestProgress, error) {
	var p models.PlayerQuestProgress
	err := s.db.View(func(txn *badger.Txn) error {
		item, err := txn.Get(questProgressKey(playerID, questID))
		if err != nil {
			return err
		}
		return item.Value(func(v []byte) error { return json.Unmarshal(v, &p) })
	})
	if err == badger.ErrKeyNotFound {
		return nil, nil
	}
	return &p, err
}

func (s *Store) SaveProgress(p *models.PlayerQuestProgress) error {
	data, _ := json.Marshal(p)
	ttl := 48 * time.Hour
	return s.db.Update(func(txn *badger.Txn) error {
		return txn.SetEntry(
			badger.NewEntry(questProgressKey(p.PlayerID, p.QuestID), data).WithTTL(ttl),
		)
	})
}

func (s *Store) UpdateQuestProgressFromReplay(playerID string, result *GodotReplayResult, quests []models.Quest) {
	if playerID == "" || result == nil || !result.QuestHasResult {
		return
	}
	day := today()
	bossReward := s.BossBountyRewardNIM()
	dirty := make([]*models.PlayerQuestProgress, 0, len(quests))

	// Batch read existing progress records in a single view transaction.
	existingByID := make(map[string]*models.PlayerQuestProgress, len(quests))
	_ = s.db.View(func(txn *badger.Txn) error {
		for _, q := range quests {
			item, err := txn.Get(questProgressKey(playerID, q.ID))
			if err != nil {
				continue
			}
			var p models.PlayerQuestProgress
			if verr := item.Value(func(v []byte) error { return json.Unmarshal(v, &p) }); verr == nil {
				existingByID[q.ID] = &p
			}
		}
		return nil
	})

	for _, q := range quests {
		prog := existingByID[q.ID]
		if prog == nil {
			rc := q.RewardChests
			if rc <= 0 {
				if q.IsBossBounty || strings.HasPrefix(q.ID, "bounty_") {
					rc = 2
				} else {
					rc = 1
				}
			}
			prog = &models.PlayerQuestProgress{
				PlayerID:     playerID,
				QuestID:      q.ID,
				Day:          day,
				Target:       q.Target,
				RewardNIM:    q.RewardNIM,
				RewardChests: rc,
			}
		}
		if prog.ClaimedAt > 0 {
			continue
		}
		if q.IsBossBounty || q.Type == models.QuestBossBounty {
			prog.RewardNIM = bossReward
		}

		var newProgress int
		switch q.Type {
		case models.QuestBossBounty:
			if result.QuestBossesDefeated > 0 {
				newProgress = 1
			} else {
				newProgress = prog.Progress
			}
		case models.QuestScore:
			newProgress = max(prog.Progress, result.ServerScore)
		case models.QuestTotalScore:
			newProgress = prog.Progress + result.ServerScore

		case models.QuestGames, models.QuestGames5, models.QuestGames10:
			newProgress = prog.Progress
			if result.ServerScore >= 300 {
				newProgress = prog.Progress + 1
			}

		case models.QuestKills:
			newProgress = max(prog.Progress, result.QuestKills)
		case models.QuestKillsTotal:
			newProgress = prog.Progress + result.QuestKills
		case models.QuestMosquito:
			newProgress = prog.Progress + result.QuestMosquitoKills
		case models.QuestFlying:
			newProgress = max(prog.Progress, result.QuestFlyingKills)
		case models.QuestNoDmgKill:
			if !result.QuestTookDamage {
				newProgress = max(prog.Progress, result.QuestKills)
			} else {
				newProgress = max(prog.Progress, result.QuestKillsNoDmg)
			}
		case models.QuestMultiKill:
			newProgress = max(prog.Progress, result.QuestEnemyTypes)

		case models.QuestAltitude:
			newProgress = max(prog.Progress, result.ServerScore)
		case models.QuestNoHit:
			if !result.QuestTookDamage {
				newProgress = max(prog.Progress, result.ServerScore)
			} else {
				newProgress = prog.Progress
			}
		case models.QuestSpeedrun:
			if result.ServerScore >= 1000 && result.Ticks/60 <= 90 {
				newProgress = 1
			} else {
				newProgress = prog.Progress
			}

		case models.QuestCoinTotal:
			newProgress = prog.Progress + result.QuestCoins
		case models.QuestCoinMatch:
			newProgress = max(prog.Progress, result.QuestCoins)
		case models.QuestGoldenCarot:
			newProgress = max(prog.Progress, result.QuestGoldenCarrots)
		case models.QuestItemHunter:
			newProgress = max(prog.Progress, result.QuestItemTypes)
		case models.QuestPowerup:
			newProgress = max(prog.Progress, result.QuestPowerups)
		case models.QuestNoCoins:
			if result.QuestNoCoins && result.ServerScore >= 500 {
				newProgress = 1
			} else {
				newProgress = prog.Progress
			}

		case models.QuestStreak:
			if result.ServerScore >= 500 {
				newProgress = prog.Progress + 1
			} else {
				newProgress = prog.Progress
			}
		case models.QuestPacifist:
			if result.QuestKills == 0 && result.ServerScore >= 500 {
				newProgress = 1
			} else {
				newProgress = prog.Progress
			}
		case models.QuestNoDmgMatch:
			if !result.QuestTookDamage && result.ServerScore >= 500 {
				newProgress = 1
			} else {
				newProgress = prog.Progress
			}
		case models.QuestHighJumpOnly:
			if !result.QuestUsedPowerup {
				newProgress = max(prog.Progress, result.QuestHighestY)
			} else {
				newProgress = prog.Progress
			}
		case models.QuestMirrorRun:
			if result.QuestUsedMirror && result.ServerScore >= 500 {
				newProgress = 1
			} else {
				newProgress = prog.Progress
			}

		default:
			continue
		}

		if newProgress <= prog.Progress {
			continue
		}
		prog.Progress = newProgress
		if prog.Progress >= prog.Target && !prog.Completed {
			prog.Completed = true
			log.Printf("[QUEST_PROGRESS] player=%s quest=%s(%s) COMPLETED (%d/%d)",
				playerID[:min8s(playerID)], q.ID, q.Type, prog.Progress, prog.Target)
		}
		dirty = append(dirty, prog)
	}

	if len(dirty) == 0 {
		return
	}
	const ttl = 48 * time.Hour
	if err := s.db.Update(func(txn *badger.Txn) error {
		for _, prog := range dirty {
			data, err := json.Marshal(prog)
			if err != nil {
				return err
			}
			if err := txn.SetEntry(badger.NewEntry(questProgressKey(prog.PlayerID, prog.QuestID), data).WithTTL(ttl)); err != nil {
				return err
			}
		}
		return nil
	}); err != nil {
		log.Printf("[QUEST_PROGRESS] batch save error player=%s: %v", playerID[:min8s(playerID)], err)
	}
}

// AllProgress returns all of a player's quest progress entries (including boss bounties) for day.
func (s *Store) AllProgress(playerID, day string) []models.PlayerQuestProgress {
	out := []models.PlayerQuestProgress{}
	prefix := []byte(fmt.Sprintf("qp:%s:", playerID))
	_ = s.db.View(func(txn *badger.Txn) error {
		it := txn.NewIterator(badger.DefaultIteratorOptions)
		defer it.Close()
		for it.Seek(prefix); it.ValidForPrefix(prefix); it.Next() {
			_ = it.Item().Value(func(v []byte) error {
				var p models.PlayerQuestProgress
				if err := json.Unmarshal(v, &p); err == nil && p.Day == day {
					out = append(out, p)
				}
				return nil
			})
		}
		return nil
	})
	return out
}
