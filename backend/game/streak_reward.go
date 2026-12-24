package game

// streak_reward.go — Claimable 7-day chest + NIM reward calendar for daily login streaks.
// Mirrors the daily-quest claim pattern: never auto-paid on login/restore; the player
// actively taps Claim on the daily login screen.

import (
	"encoding/json"
	"fmt"
	"log"
	"os"
	"strconv"
	"strings"
	"sync"
	"time"

	badger "github.com/dgraph-io/badger/v4"
)

var claimingStreaks sync.Map

func TryClaimStreakLock(playerID string) (release func(), ok bool) {
	if _, already := claimingStreaks.LoadOrStore(playerID, struct{}{}); already {
		return func() {}, false
	}
	return func() { claimingStreaks.Delete(playerID) }, true
}

func floatEnvOr(key string, def float64) float64 {
	v := os.Getenv(key)
	if v == "" {
		return def
	}
	f, err := strconv.ParseFloat(v, 64)
	if err != nil || f < 0 {
		return def
	}
	return f
}

const (
	defaultStreakRewardBaseNIM        = 0.2
	defaultStreakRewardExtraPerDayNIM = 0.5
	defaultStreakRewardMaxNIM         = 10.0

	keyStreakClaimPfx = "streakclaim:" // prefix + playerID + ":" + day
	ReasonStreak      = "streak"
)

type StreakCalendarDay struct {
	Day    int    `json:"day"`
	Chests int    `json:"chests"`
	NIM    int    `json:"nim"`
	Label  string `json:"label"`
	Mega   bool   `json:"mega"`
}

var StreakCalendar = []StreakCalendarDay{
	{Day: 1, Chests: 1, NIM: 10, Label: "Day 1", Mega: false},
	{Day: 2, Chests: 1, NIM: 15, Label: "Day 2", Mega: false},
	{Day: 3, Chests: 1, NIM: 25, Label: "Day 3", Mega: false},
	{Day: 4, Chests: 2, NIM: 30, Label: "Day 4", Mega: false},
	{Day: 5, Chests: 2, NIM: 45, Label: "Day 5", Mega: false},
	{Day: 6, Chests: 2, NIM: 60, Label: "Day 6", Mega: false},
	{Day: 7, Chests: 4, NIM: 150, Label: "MEGA 7", Mega: true},
}

func StreakCycleDay(day int) int {
	if day <= 0 {
		return 1
	}
	return ((day - 1) % 7) + 1
}

func StreakCalendarReward(day int) StreakCalendarDay {
	idx := StreakCycleDay(day) - 1
	return StreakCalendar[idx]
}

type streakClaimRecord struct {
	PlayerID  string  `json:"player_id"`
	Day       string  `json:"day"`
	CycleDay  int     `json:"cycle_day"`
	Chests    int     `json:"chests"`
	AmountNIM float64 `json:"amount_nim"`
	ClaimedAt int64   `json:"claimed_at"`
}

func streakClaimKey(playerID, day string) []byte {
	return []byte(fmt.Sprintf("%s%s:%s", keyStreakClaimPfx, playerID, day))
}

func (s *Store) StreakRewardBaseNIM() float64 {
	if v := s.GetAppConfig().StreakRewardBaseNIM; v != nil {
		return *v
	}
	return floatEnvOr("STREAK_REWARD_BASE_NIM", defaultStreakRewardBaseNIM)
}

func (s *Store) StreakRewardExtraPerDayNIM() float64 {
	if v := s.GetAppConfig().StreakRewardExtraPerDayNIM; v != nil {
		return *v
	}
	return floatEnvOr("STREAK_REWARD_EXTRA_PER_DAY_NIM", defaultStreakRewardExtraPerDayNIM)
}

func (s *Store) StreakRewardMaxNIM() float64 {
	if v := s.GetAppConfig().StreakRewardMaxNIM; v != nil {
		return *v
	}
	return floatEnvOr("STREAK_REWARD_MAX_NIM", defaultStreakRewardMaxNIM)
}

func (s *Store) ComputeStreakReward(day int) float64 {
	if day <= 0 {
		return 0
	}
	base := s.StreakRewardBaseNIM()
	extra := s.StreakRewardExtraPerDayNIM()
	maxV := s.StreakRewardMaxNIM()
	reward := base + extra*float64(day-1)
	if reward < 0 {
		reward = 0
	}
	if maxV > 0 && reward > maxV {
		reward = maxV
	}
	return reward
}

type StreakStatusInfo struct {
	StreakDay       int
	CycleDay        int
	ClaimableChests int
	ClaimableNIM    float64
	NextDayChests   int
	NextDayNIM      float64
	AlreadyClaimed  bool
	ResetAt         int64
}

func NextMidnightUTC3Unix() int64 {
	now := time.Now().In(utc3)
	return time.Date(now.Year(), now.Month(), now.Day()+1, 0, 0, 0, 0, utc3).Unix()
}

// GetStreakClaimStatusDetailed returns full 7-day calendar & reset status for StreakPanel.gd.
func (s *Store) GetStreakClaimStatusDetailed(playerID string) (StreakStatusInfo, error) {
	resetAt := NextMidnightUTC3Unix()
	claimed, cerr := s.getStreakClaimRecord(playerID, todayUTC3())
	if cerr != nil {
		return StreakStatusInfo{}, cerr
	}
	if claimed != nil {
		curDay := s.GetStreak(playerID).Count
		if curDay <= 0 {
			curDay = 1
		}
		nextReward := s.StreakCalendarReward(curDay + 1)
		return StreakStatusInfo{
			StreakDay:       curDay,
			CycleDay:        StreakCycleDay(curDay),
			ClaimableChests: 0,
			ClaimableNIM:    0,
			NextDayChests:   nextReward.Chests,
			NextDayNIM:      float64(nextReward.NIM),
			AlreadyClaimed:  true,
			ResetAt:         resetAt,
		}, nil
	}

	day := s.PeekStreakDay(playerID)
	if day <= 0 {
		day = 1
	}
	curReward := s.StreakCalendarReward(day)
	nextReward := s.StreakCalendarReward(day + 1)
	return StreakStatusInfo{
		StreakDay:       day,
		CycleDay:        StreakCycleDay(day),
		ClaimableChests: curReward.Chests,
		ClaimableNIM:    float64(curReward.NIM),
		NextDayChests:   nextReward.Chests,
		NextDayNIM:      float64(nextReward.NIM),
		AlreadyClaimed:  false,
		ResetAt:         resetAt,
	}, nil
}

// GetStreakClaimStatus preserves compatibility for callers expecting the simpler signature.
func (s *Store) GetStreakClaimStatus(playerID string) (day int, claimableNIM float64, alreadyClaimed bool, err error) {
	st, err := s.GetStreakClaimStatusDetailed(playerID)
	if err != nil {
		return 0, 0, false, err
	}
	return st.StreakDay, st.ClaimableNIM, st.AlreadyClaimed, nil
}

func (s *Store) getStreakClaimRecord(playerID, day string) (*streakClaimRecord, error) {
	var rec streakClaimRecord
	err := s.db.View(func(txn *badger.Txn) error {
		item, err := txn.Get(streakClaimKey(playerID, day))
		if err != nil {
			return err
		}
		return item.Value(func(v []byte) error { return json.Unmarshal(v, &rec) })
	})
	if err == badger.ErrKeyNotFound {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	return &rec, nil
}

type StreakClaimResult struct {
	RewardID       string
	PayoutStatus   string
	QueuedNIM      float64
	Day            int
	CycleDay       int
	Chests         int
	AmountNIM      float64
	AlreadyClaimed bool
	BlockedIPLimit bool
	NoActiveStreak bool
}

// ClaimStreakReward advances the daily streak, awards chests + NIM balance (and queues
// an on-chain NIM payout only for Nimiq wallet addresses starting with "NQ"), and enforces
// one claim per UTC+3 day + IP limit.
func (s *Store) ClaimStreakReward(playerID, ip string) (StreakClaimResult, error) {
	st, err := s.GetStreakClaimStatusDetailed(playerID)
	if err != nil {
		return StreakClaimResult{}, err
	}
	if st.AlreadyClaimed {
		return StreakClaimResult{Day: st.StreakDay, CycleDay: st.CycleDay, AlreadyClaimed: true}, nil
	}
	if st.StreakDay <= 0 {
		return StreakClaimResult{Day: st.StreakDay, NoActiveStreak: true}, nil
	}

	if strings.HasPrefix(playerID, "NQ") {
		okIP, ierr := s.CheckAndRecordIPRewardEligibility(ip, playerID)
		if ierr != nil {
			return StreakClaimResult{}, ierr
		}
		if !okIP {
			log.Printf("[STREAK_CLAIM] BLOCKED (ip limit) player=%s ip=%s day=%d",
				playerID[:min8s(playerID)], ip, st.StreakDay)
			return StreakClaimResult{Day: st.StreakDay, CycleDay: st.CycleDay, BlockedIPLimit: true}, nil
		}
	}

	advanced, aerr := s.RecordDailyActivity(playerID)
	if aerr != nil {
		return StreakClaimResult{}, aerr
	}
	day := advanced.Count
	if day <= 0 {
		day = 1
	}
	cal := s.StreakCalendarReward(day)
	chests := cal.Chests
	amountNIM := float64(cal.NIM)

	today := todayUTC3()
	rec := streakClaimRecord{
		PlayerID:  playerID,
		Day:       today,
		CycleDay:  StreakCycleDay(day),
		Chests:    chests,
		AmountNIM: amountNIM,
		ClaimedAt: time.Now().Unix(),
	}
	data, merr := json.Marshal(rec)
	if merr != nil {
		return StreakClaimResult{}, merr
	}
	if err := s.db.Update(func(txn *badger.Txn) error {
		return txn.SetEntry(badger.NewEntry(streakClaimKey(playerID, today), data).WithTTL(48 * time.Hour))
	}); err != nil {
		return StreakClaimResult{}, err
	}

	if chests > 0 {
		if _, err := s.AddChests(playerID, chests); err != nil {
			_ = s.db.Update(func(txn *badger.Txn) error { return txn.Delete(streakClaimKey(playerID, today)) })
			return StreakClaimResult{}, err
		}
	}
	if cal.NIM > 0 {
		if _, err := s.AddNIMBalance(playerID, cal.NIM); err != nil {
			_ = s.db.Update(func(txn *badger.Txn) error { return txn.Delete(streakClaimKey(playerID, today)) })
			return StreakClaimResult{}, err
		}
	}

	payoutStatus := "game_only"
	var rewardID string
	var queuedNIM float64
	// Report queue state separately from the in-game balance.
	if s.CanEarnNIM(playerID) {
		onChainNIM := s.ComputeStreakReward(day)
		if onChainNIM > 0 {
			reason := fmt.Sprintf("%s:day=%d", ReasonStreak, day)
			reward, queueErr := s.QueueReward(playerID, onChainNIM, reason)
			switch {
			case queueErr != nil:
				payoutStatus = "queue_failed"
				log.Printf("[STREAK_CLAIM] reward queue failed: %v", queueErr)
			case reward == nil:
				payoutStatus = "not_queued"
			default:
				payoutStatus = "queued"
				rewardID = reward.ID
				queuedNIM = reward.AmountNIM
			}
		}
	}

	log.Printf("[STREAK_CLAIM] player=%s ip=%s day=%d cycle=%d chests=%d nim=%d",
		playerID[:min8s(playerID)], ip, day, rec.CycleDay, chests, cal.NIM)
	return StreakClaimResult{
		RewardID: rewardID, PayoutStatus: payoutStatus, QueuedNIM: queuedNIM,
		Day:       day,
		CycleDay:  rec.CycleDay,
		Chests:    chests,
		AmountNIM: amountNIM,
	}, nil
}
