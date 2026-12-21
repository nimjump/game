package game

// league.go — Weekly League progression & milestone chest/NIM rewards.
// Uses BadgerDB keys:
//   leaguebest:<weekKey>:<playerID> -> int string (best verified weekly score)
//   leagueclaim:<weekKey>:<playerID>:<tierID> -> claimed timestamp

import (
	"fmt"
	"log"
	"strconv"
	"sync"
	"time"

	badger "github.com/dgraph-io/badger/v4"
)

type LeagueTierDef struct {
	ID       string `json:"id"`
	Name     string `json:"name"`
	MinScore int    `json:"min_score"`
	Chests   int    `json:"chests"`
	NIM      int    `json:"nim"`
}

type LeagueTierStatus struct {
	LeagueTierDef
	Unlocked  bool `json:"unlocked"`
	Claimed   bool `json:"claimed"`
	Claimable bool `json:"claimable"`
}

type WeeklyLeagueStatus struct {
	WeekKey         string             `json:"week_key"`
	WeeklyBestScore int                `json:"weekly_best_score"`
	CurrentTier     string             `json:"current_tier"`
	NextTier        string             `json:"next_tier"`
	NextTierScore   int                `json:"next_tier_score"`
	Tiers           []LeagueTierStatus `json:"tiers"`
}

var LeagueTiers = []LeagueTierDef{
	{ID: "bronze", Name: "Bronze Hopper", MinScore: 500, Chests: 1, NIM: 20},
	{ID: "silver", Name: "Silver Jumper", MinScore: 1500, Chests: 2, NIM: 40},
	{ID: "gold", Name: "Gold Acrobat", MinScore: 3000, Chests: 3, NIM: 75},
	{ID: "diamond", Name: "Diamond Legend", MinScore: 6000, Chests: 5, NIM: 150},
	{ID: "champion", Name: "Sky Champion", MinScore: 10000, Chests: 8, NIM: 300},
}

var leagueLocks sync.Map // weekKey|playerID -> *sync.Mutex

func leagueLock(weekKey, playerID string) *sync.Mutex {
	v, _ := leagueLocks.LoadOrStore(weekKey+"|"+playerID, &sync.Mutex{})
	return v.(*sync.Mutex)
}

func leagueBestKey(weekKey, playerID string) []byte {
	return []byte("leaguebest:" + weekKey + ":" + playerID)
}

func leagueClaimKey(weekKey, playerID, tierID string) []byte {
	return []byte("leagueclaim:" + weekKey + ":" + playerID + ":" + tierID)
}

func leagueTierByID(tierID string) *LeagueTierDef {
	for i := range LeagueTiers {
		if LeagueTiers[i].ID == tierID {
			return &LeagueTiers[i]
		}
	}
	return nil
}

// CurrentWeekKey returns the active ISO week key in UTC+3 (matching leaderboard.go).
func CurrentWeekKey() string {
	_, weekly := CurrentPeriods()
	return weekly
}

func (s *Store) getWeeklyBestScore(weekKey, playerID string) int {
	if playerID == "" {
		return 0
	}
	var best int
	_ = s.db.View(func(txn *badger.Txn) error {
		item, err := txn.Get(leagueBestKey(weekKey, playerID))
		if err != nil {
			return err
		}
		return item.Value(func(v []byte) error {
			best, _ = strconv.Atoi(string(v))
			return nil
		})
	})
	// Fallback: also consider weekly leaderboard best score if higher
	entries, err := s.GetLeaderboardPaged("weekly", weekKey, 1, 0, playerID)
	if err == nil {
	for _, e := range entries {
		if e.PlayerID == playerID && e.ServerScore > best {
			best = e.ServerScore
		}
	}
	}
	return best
}

// UpdateWeeklyBestScore updates playerID's best verified score for the active week.
func (s *Store) UpdateWeeklyBestScore(playerID string, score int) {
	if playerID == "" || score <= 0 {
		return
	}
	weekKey := CurrentWeekKey()
	lock := leagueLock(weekKey, playerID)
	lock.Lock()
	defer lock.Unlock()

	cur := s.getWeeklyBestScore(weekKey, playerID)
	if score <= cur {
		return
	}
	_ = s.db.Update(func(txn *badger.Txn) error {
		return txn.SetEntry(badger.NewEntry(leagueBestKey(weekKey, playerID), []byte(strconv.Itoa(score))).WithTTL(21 * 24 * time.Hour))
	})
}

func (s *Store) isLeagueTierClaimed(weekKey, playerID, tierID string) bool {
	if playerID == "" {
		return false
	}
	found := false
	_ = s.db.View(func(txn *badger.Txn) error {
		_, err := txn.Get(leagueClaimKey(weekKey, playerID, tierID))
		if err == nil {
			found = true
		}
		return err
	})
	return found
}

// GetWeeklyLeagueStatus computes the weekly league progress for LeaderboardPanel.gd.
func (s *Store) GetWeeklyLeagueStatus(playerID string) WeeklyLeagueStatus {
	weekKey := CurrentWeekKey()
	best := s.getWeeklyBestScore(weekKey, playerID)

	curTier := "Unranked"
	nextTier := LeagueTiers[len(LeagueTiers)-1].Name
	nextScore := LeagueTiers[len(LeagueTiers)-1].MinScore
	foundNext := false

	tiers := make([]LeagueTierStatus, 0, len(LeagueTiers))
	for _, t := range LeagueTiers {
		unlocked := best >= t.MinScore
		claimed := s.isLeagueTierClaimed(weekKey, playerID, t.ID)
		if unlocked {
			curTier = t.Name
		} else if !foundNext {
			nextTier = t.Name
			nextScore = t.MinScore
			foundNext = true
		}
		tiers = append(tiers, LeagueTierStatus{
			LeagueTierDef: t,
			Unlocked:      unlocked,
			Claimed:       claimed,
			Claimable:     unlocked && !claimed && playerID != "",
		})
	}
	if !foundNext && best >= LeagueTiers[len(LeagueTiers)-1].MinScore {
		nextTier = LeagueTiers[len(LeagueTiers)-1].Name
		nextScore = LeagueTiers[len(LeagueTiers)-1].MinScore
	}

	return WeeklyLeagueStatus{
		WeekKey:         weekKey,
		WeeklyBestScore: best,
		CurrentTier:     curTier,
		NextTier:        nextTier,
		NextTierScore:   nextScore,
		Tiers:           tiers,
	}
}

// ClaimWeeklyLeagueTier validates unlock + unclaimed state and grants chests + NIM.
func (s *Store) ClaimWeeklyLeagueTier(playerID, tierID string) (*LeagueTierDef, WeeklyLeagueStatus, error) {
	if playerID == "" {
		return nil, WeeklyLeagueStatus{}, fmt.Errorf("auth_required")
	}
	tier := leagueTierByID(tierID)
	if tier == nil {
		return nil, WeeklyLeagueStatus{}, fmt.Errorf("unknown_tier")
	}

	weekKey := CurrentWeekKey()
	lock := leagueLock(weekKey, playerID)
	lock.Lock()
	defer lock.Unlock()

	best := s.getWeeklyBestScore(weekKey, playerID)
	if best < tier.MinScore {
		return nil, s.GetWeeklyLeagueStatus(playerID), fmt.Errorf("tier_locked")
	}
	if s.isLeagueTierClaimed(weekKey, playerID, tierID) {
		return nil, s.GetWeeklyLeagueStatus(playerID), fmt.Errorf("already_claimed")
	}

	nowStr := strconv.FormatInt(time.Now().Unix(), 10)
	if err := s.db.Update(func(txn *badger.Txn) error {
		return txn.SetEntry(badger.NewEntry(leagueClaimKey(weekKey, playerID, tierID), []byte(nowStr)).WithTTL(21 * 24 * time.Hour))
	}); err != nil {
		return nil, WeeklyLeagueStatus{}, err
	}

	if tier.Chests > 0 {
		if _, err := s.AddChests(playerID, tier.Chests); err != nil {
			return nil, WeeklyLeagueStatus{}, err
		}
	}
	if tier.NIM > 0 {
		if _, err := s.AddNIMBalance(playerID, tier.NIM); err != nil {
			return nil, WeeklyLeagueStatus{}, err
		}
		if s.IsNimiqPayPlayer(playerID) {
			_, _ = s.QueueReward(playerID, float64(tier.NIM), fmt.Sprintf("league:%s:%s", weekKey, tierID))
		}
	}

	log.Printf("[LEAGUE_CLAIM] player=%s week=%s tier=%s chests=%d nim=%d",
		playerID[:min8s(playerID)], weekKey, tierID, tier.Chests, tier.NIM)
	return tier, s.GetWeeklyLeagueStatus(playerID), nil
}
