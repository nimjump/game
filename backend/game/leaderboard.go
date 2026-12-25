package game

import (
	"encoding/json"
	"fmt"
	"log"
	"math"
	"slices"
	"sync"
	"time"

	badger "github.com/dgraph-io/badger/v4"
	"nimjump-backend/models"
)

const (
	keyLBConfig   = "lb:config"
	keyLBWinners  = "lb:winners:" // prefix + period key (e.g. "2026-06-17" or "2026-W25")
	keyLBResetPfx = "lb:reset:"   // prefix + periodType ("daily" / "weekly")
)

// payoutPeriodLocks — per-period mutex so PayWinnersForPeriod's
// check-then-act (IsPeriodPaid / queue rewards / MarkPeriodPaid) can't race
// with itself for the same period. Same pattern as vsRoomLock in vsroom.go.
var payoutPeriodLocks sync.Map // period string → *sync.Mutex

func payoutPeriodLock(period string) *sync.Mutex {
	v, _ := payoutPeriodLocks.LoadOrStore(period, &sync.Mutex{})
	return v.(*sync.Mutex)
}

// UTC3 — fixed UTC+3 timezone used for all period calculations
var UTC3 = time.FixedZone("UTC+3", 3*60*60)

// utc3 — internal alias
var utc3 = UTC3

// ── Config ────────────────────────────────────────────────────────────────────

func (s *Store) GetLeaderboardConfig() (models.LeaderboardConfig, error) {
	s.lbCfgMu.RLock()
	if s.lbCfgLoaded {
		cfg := s.lbCfgVal
		s.lbCfgMu.RUnlock()
		return cfg, nil
	}
	s.lbCfgMu.RUnlock()

	cfg := models.DefaultLeaderboardConfig()
	err := s.db.View(func(txn *badger.Txn) error {
		item, err := txn.Get([]byte(keyLBConfig))
		if err != nil {
			return err
		}
		return item.Value(func(v []byte) error {
			return json.Unmarshal(v, &cfg)
		})
	})
	if err == badger.ErrKeyNotFound {
		s.lbCfgMu.Lock()
		s.lbCfgVal = cfg
		s.lbCfgLoaded = true
		s.lbCfgMu.Unlock()
		return cfg, nil // return defaults
	}
	if err == nil {
		s.lbCfgMu.Lock()
		s.lbCfgVal = cfg
		s.lbCfgLoaded = true
		s.lbCfgMu.Unlock()
	}
	return cfg, err
}

func (s *Store) SaveLeaderboardConfig(cfg models.LeaderboardConfig) error {
	data, err := json.Marshal(cfg)
	if err != nil {
		return err
	}
	if err := s.db.Update(func(txn *badger.Txn) error {
		return txn.Set([]byte(keyLBConfig), data)
	}); err != nil {
		return err
	}
	s.lbCfgMu.Lock()
	s.lbCfgVal = cfg
	s.lbCfgLoaded = true
	s.lbCfgMu.Unlock()
	s.lbVersion.Add(1)
	return nil
}

// ── Admin reset ───────────────────────────────────────────────────────────────
//
// "Reset the daily/weekly leaderboard" doesn't delete any session data —
// scores, replays, alltime standings, and payout history are all left
// alone. Instead it just records the moment the admin clicked reset,
// scoped to whatever day/week is currently open. periodBoundsForType then
// pulls the query window's start forward to that moment, so anything
// submitted before the click drops off the daily/weekly board while
// staying fully intact everywhere else. When the period rolls over
// naturally (next day / next ISO week), the marker's period no longer
// matches the new current period and it's simply ignored — no cron job or
// cleanup needed to "undo" it.

type lbResetMarker struct {
	Period string `json:"period"` // the day/week key this reset applies to
	Ts     int64  `json:"ts"`     // reset moment (Unix seconds)
}

func lbResetKey(periodType string) []byte {
	return []byte(keyLBResetPfx + periodType)
}

// SetLeaderboardReset marks "now" as the cutoff for the CURRENT day (or
// week)'s leaderboard. periodType must be "daily" or "weekly".
//
// It ALSO marks the current period as already-paid (see MarkPeriodPaid /
// keyLBPaidPfx). This is required, not optional: the reset marker only
// affects what the admin/API READS (periodBoundsForType hides pre-reset
// scores), but the background payout loop (StartLeaderboardPayoutLoop /
// PayWinnersForPeriod) computes winners from the RAW, unfiltered scores —
// it never looked at the reset marker at all. Without this, an admin
// reset wiped the leaderboard *view* while the wiped-out scores could
// still be paid out from under it once the period closed. Marking the
// period paid up front makes PayWinnersForPeriod's `IsPeriodPaid` guard
// short-circuit to a no-op (0 winners, no rewards queued) for the period
// being reset, so a reset truly means "these plays don't count" — for
// display AND for payout — with no way to reopen it once the button is
// pressed.
func (s *Store) SetLeaderboardReset(periodType string) (string, error) {
	daily, weekly := CurrentPeriods()
	period := daily
	if periodType == "weekly" {
		period = weekly
	}
	marker := lbResetMarker{Period: period, Ts: time.Now().Unix()}
	data, err := json.Marshal(marker)
	if err != nil {
		return period, err
	}
	err = s.db.Update(func(txn *badger.Txn) error {
		if setErr := txn.Set(lbResetKey(periodType), data); setErr != nil {
			return setErr
		}
		if setErr := txn.Set(lbPaidKey(period), []byte("1")); setErr != nil {
			return setErr
		}
		// Drop any winners snapshot already taken for this period (e.g. from
		// an earlier manual "pay winners" click before the reset) so nothing
		// stale is left for PayWinnersForPeriod to reuse via GetWinners.
		delErr := txn.Delete(winnerKey(period))
		if delErr != nil && delErr != badger.ErrKeyNotFound {
			return delErr
		}
		return nil
	})
	if err == nil {
		s.invalidateLeaderboardCache()
	}
	return period, err
}

// getLeaderboardReset — the active reset marker for periodType, if any.
func (s *Store) getLeaderboardReset(periodType string) *lbResetMarker {
	var m lbResetMarker
	err := s.db.View(func(txn *badger.Txn) error {
		item, err := txn.Get(lbResetKey(periodType))
		if err != nil {
			return err
		}
		return item.Value(func(v []byte) error {
			return json.Unmarshal(v, &m)
		})
	})
	if err != nil {
		return nil
	}
	return &m
}

// ── Period helpers ────────────────────────────────────────────────────────────

// dailyPeriodKey — "2026-06-17"
func dailyPeriodKey(t time.Time) string {
	return t.Format("2006-01-02")
}

// weeklyPeriodKey — "2026-W25"
func weeklyPeriodKey(t time.Time) string {
	year, week := t.ISOWeek()
	return fmt.Sprintf("%d-W%02d", year, week)
}

// periodBoundsForType — returns start/end Unix timestamps for a period,
// resolving an empty `period` to the CURRENT day/week instead of skipping
// filtering entirely.
//
// BUG FIX: previously, callers (GetLeaderboardPaged / RankMapForPeriod) did:
//
//	if periodType != "alltime" && period != "" { startTs, endTs = periodBounds(period) }
//
// so an empty `period` string left startTs at 0, and the downstream filter
// (`if startTs > 0 && ...`) never ran at all — a "daily" request silently
// became "alltime". This is why the daily leaderboard was showing scores
// from the whole week (and beyond): any call site that forgot to pre-fill
// `period` (e.g. the admin players-list rank lookup) fell through to
// unfiltered data. Now the empty case is resolved to a real window up
// front, so every caller gets correctly bounded results regardless of
// whether it remembered to pass `period`.
//
// It also applies an admin-triggered reset marker (see SetLeaderboardReset
// below): if the resolved period matches the period the marker was set
// for, the window's start is pulled forward to the reset moment, so
// scores submitted before the reset stop counting. Once the period rolls
// over naturally, the marker's period no longer matches and it's ignored.
func (s *Store) periodBoundsForType(periodType, period string) (int64, int64) {
	if periodType == "alltime" {
		return 0, 0
	}
	// Some callers (observed: the game client) pass period=daily/weekly/alltime
	// instead of a real period key like "2026-07-07" or "2026-W27" — that's a
	// period_type value, not a period. Treat it the same as period=="" so we
	// resolve it to the actual current day/week below. Without this, periodBounds
	// failed to parse the bogus value and fell back to start=0 (all-time — every
	// score ever, ignoring the period entirely), AND the reset marker match below
	// (m.Period == period) could never succeed since the marker stores a real
	// period key, so an admin reset silently had no effect for these callers.
	switch period {
	case "", "daily", "weekly", "alltime":
		daily, weekly := CurrentPeriods()
		if periodType == "weekly" {
			period = weekly
		} else {
			period = daily
		}
	}
	start, end := periodBounds(period)
	if m := s.getLeaderboardReset(periodType); m != nil && m.Period == period && m.Ts > start {
		start = m.Ts
	}
	return start, end
}

// periodBounds — returns start and end Unix timestamps for a period
func periodBounds(period string) (int64, int64) {
	loc := utc3
	now := time.Now().In(loc)

	if len(period) == 10 { // "2026-06-17"
		t, err := time.ParseInLocation("2006-01-02", period, loc)
		if err != nil {
			return 0, now.Unix()
		}
		start := t.Unix()
		end := t.Add(24 * time.Hour).Unix()
		return start, end
	}

	// "2026-W25"
	var year, week int
	if _, err := fmt.Sscanf(period, "%d-W%d", &year, &week); err != nil {
		return 0, now.Unix()
	}
	// ISO week 1'in pazartesisini bul
	jan4 := time.Date(year, 1, 4, 0, 0, 0, 0, loc)
	weekday := int(jan4.Weekday())
	if weekday == 0 {
		weekday = 7
	}
	monday := jan4.AddDate(0, 0, -(weekday-1)+7*(week-1))
	start := monday.Unix()
	end := monday.AddDate(0, 0, 7).Unix()
	return start, end
}

// ── Leaderboard query ─────────────────────────────────────────────────────────

type LBEntry struct {
	Rank        int    `json:"rank"`
	PlayerID    string `json:"player_id"`
	Nickname    string `json:"nickname"`
	ServerScore int    `json:"server_score"`
	Char        int    `json:"char"`
	SubmittedAt int64  `json:"submitted_at"`
	SessionID   string `json:"session_id"`
	HasReplay   bool   `json:"has_replay"`
	IsSelf      bool   `json:"is_self,omitempty"`
}

// GetLeaderboard — returns filtered leaderboard by period type and period key.
// periodType: "daily" | "weekly" | "alltime"
// period: "2026-06-17" (daily), "2026-W25" (weekly), "" (alltime)
func (s *Store) GetLeaderboard(periodType, period string, limit int) ([]LBEntry, error) {
	return s.GetLeaderboardPaged(periodType, period, limit, 0, "")
}

// RankMapForPeriod computes every ranked player's position for a given
// period in a single pass over all sessions. Used by the admin players list,
// which needs a rank for potentially many players at once — calling
// GetLeaderboardPaged once per player would re-scan+re-sort every session
// for each row; this does the scan/sort once and returns a playerID→rank
// lookup map instead. Applies the exact same filtering rules as
// GetLeaderboardPaged (flagged/unverified/pending sessions excluded, one
// best score per player) so ranks always agree with the real leaderboard.
// len(map) is also the total number of ranked players for that period.
const lbCacheTTL = 15 * time.Second

func (s *Store) invalidateLeaderboardCache() {
	s.lbCacheMu.Lock()
	s.lbCache = make(map[string]lbCacheEntry)
	s.lbCacheMu.Unlock()
	s.lbVersion.Add(1)
}

func resolveLeaderboardPeriod(periodType, period string) string {
	if periodType == "alltime" {
		return "alltime"
	}
	switch period {
	case "", "daily", "weekly", "alltime":
		daily, weekly := CurrentPeriods()
		if periodType == "weekly" {
			return weekly
		}
		return daily
	}
	return period
}

func (s *Store) getRankedLeaderboardSummaries(periodType, period string) []SessionSummary {
	resolved := resolveLeaderboardPeriod(periodType, period)
	cacheKey := periodType + "|" + resolved
	now := time.Now()

	s.lbCacheMu.RLock()
	if entry, ok := s.lbCache[cacheKey]; ok && now.Sub(entry.cachedAt) < lbCacheTTL {
		ranked := entry.ranked
		s.lbCacheMu.RUnlock()
		return ranked
	}
	s.lbCacheMu.RUnlock()

	all := s.listSummariesUnsorted(false)
	startTs, endTs := s.periodBoundsForType(periodType, period)

	// Keep only an index per player. Session summaries contain several strings.
	best := make(map[string]int, len(all))
	for i := range all {
		sess := &all[i]
		// ServerScore <= 0 (never verified / real anti-cheat catch) excludes an entry;
		// Flagged score-mismatch with ServerScore > 0 stays eligible for verified rankings.
		if sess.ServerScore <= 0 {
			continue
		}
		if startTs > 0 && (sess.SubmittedAt < startTs || sess.SubmittedAt >= endTs) {
			continue
		}
		pid := sess.PlayerID
		if pid == "" {
			pid = sess.SessionID
		}
		if prev, ok := best[pid]; !ok || sess.ServerScore > all[prev].ServerScore {
			best[pid] = i
		}
	}

	entries := make([]SessionSummary, 0, len(best))
	for _, i := range best {
		entries = append(entries, all[i])
	}
	slices.SortFunc(entries, func(a, b SessionSummary) int {
		if a.ServerScore > b.ServerScore {
			return -1
		}
		if a.ServerScore < b.ServerScore {
			return 1
		}
		return 0
	})

	s.lbCacheMu.Lock()
	if s.lbCache == nil || len(s.lbCache) >= 8 {
		s.lbCache = make(map[string]lbCacheEntry)
	}
	s.lbCache[cacheKey] = lbCacheEntry{
		ranked:   entries,
		cachedAt: time.Now(),
	}
	s.lbCacheMu.Unlock()
	return entries
}

func (s *Store) batchNicknames(page []SessionSummary, self string) map[string]string {
	n := len(page)
	if self != "" {
		n++
	}
	out := make(map[string]string, n)
	if n == 0 {
		return out
	}
	_ = s.db.View(func(txn *badger.Txn) error {
		// This read-only transaction consumes each lookup before the next key.
		key := make([]byte, len(keyNicknamePfx), len(keyNicknamePfx)+64)
		copy(key, keyNicknamePfx)
		for i := 0; i < n; i++ {
			pid := self
			if i < len(page) {
				pid = page[i].PlayerID
				if pid == "" {
					pid = page[i].SessionID
				}
			}
			if pid == "" {
				continue
			}
			if _, seen := out[pid]; seen {
				continue
			}
			key = append(key[:len(keyNicknamePfx)], pid...)
			item, err := txn.Get(key)
			if err != nil {
				out[pid] = ""
				continue
			}
			_ = item.Value(func(v []byte) error {
				var pn models.PlayerNickname
				if json.Unmarshal(v, &pn) == nil {
					out[pid] = pn.Nickname
				}
				return nil
			})
		}
		return nil
	})
	return out
}

// PlayerRankForPeriod returns a single player's 1-based rank for a period
// (or 0 if unranked) without allocating a full map[string]int.
func (s *Store) PlayerRankForPeriod(periodType, period, playerID string) int {
	if playerID == "" {
		return 0
	}
	entries := s.getRankedLeaderboardSummaries(periodType, period)
	for i := range entries {
		e := &entries[i]
		pid := e.PlayerID
		if pid == "" {
			pid = e.SessionID
		}
		if pid == playerID {
			return i + 1
		}
	}
	return 0
}

func (s *Store) RankMapForPeriod(periodType, period string) map[string]int {
	entries := s.getRankedLeaderboardSummaries(periodType, period)
	ranks := make(map[string]int, len(entries))
	for i := range entries {
		e := &entries[i]
		pid := e.PlayerID
		if pid == "" {
			pid = e.SessionID
		}
		ranks[pid] = i + 1
	}
	return ranks
}

func (s *Store) GetLeaderboardPaged(periodType, period string, limit, offset int, selfPlayerID string) ([]LBEntry, error) {
	entries := s.getRankedLeaderboardSummaries(periodType, period)
	total := len(entries)

	selfIdx := -1
	if selfPlayerID != "" {
		for i := range entries {
			e := &entries[i]
			pid := e.PlayerID
			if pid == "" {
				pid = e.SessionID
			}
			if pid == selfPlayerID {
				selfIdx = i
				break
			}
		}
	}

	var paged []SessionSummary
	if offset > 0 && offset < len(entries) {
		paged = entries[offset:]
	} else if offset >= len(entries) {
		paged = nil
	} else {
		paged = entries
	}
	if limit > 0 && len(paged) > limit {
		paged = paged[:limit]
	}

	var self string
	if selfIdx >= 0 {
		self = selfPlayerID
	}
	nickMap := s.batchNicknames(paged, self)

	resolveNick := func(pid, fallbackNick string) string {
		if n := nickMap[pid]; n != "" {
			return n
		}
		if fallbackNick != "" {
			return fallbackNick
		}
		if len(pid) > 8 {
			return pid[:8]
		}
		return pid
	}

	out := make([]LBEntry, len(paged))
	for i := range paged {
		e := &paged[i]
		pid := e.PlayerID
		if pid == "" {
			pid = e.SessionID
		}
		out[i] = LBEntry{
			Rank:        offset + i + 1,
			PlayerID:    e.PlayerID,
			Nickname:    resolveNick(pid, e.Nickname),
			ServerScore: e.ServerScore,
			Char:        e.Char,
			SubmittedAt: e.SubmittedAt,
			SessionID:   e.SessionID,
			HasReplay:   bool(e.HasLog),
		}
	}

	if selfIdx >= 0 {
		se := &entries[selfIdx]
		selfEntry := LBEntry{
			Rank:     selfIdx + 1,
			PlayerID: se.PlayerID,
			Nickname: resolveNick(func() string {
				if se.PlayerID != "" {
					return se.PlayerID
				}
				return se.SessionID
			}(), se.Nickname),
			ServerScore: se.ServerScore,
			Char:        se.Char,
			SubmittedAt: se.SubmittedAt,
			SessionID:   se.SessionID,
			HasReplay:   bool(se.HasLog),
			IsSelf:      true,
		}
		inPage := false
		for i := range out {
			if out[i].PlayerID == selfEntry.PlayerID {
				inPage = true
				break
			}
		}
		if !inPage {
			out = append(out, selfEntry)
		}
	}

	_ = total
	return out, nil
}

// ── Winner snapshots ──────────────────────────────────────────────────────────

func winnerKey(periodKey string) []byte {
	return []byte(keyLBWinners + periodKey)
}

// SnapshotWinners — computes winners for the given period and saves to BadgerDB.
// Called at end of each period (or on-demand from admin).
func (s *Store) SnapshotWinners(periodType, period string) (*models.PeriodWinners, error) {
	cfg, err := s.GetLeaderboardConfig()
	if err != nil {
		return nil, err
	}

	entries, err := s.GetLeaderboard(periodType, period, 3)
	if err != nil {
		return nil, err
	}

	prizes := cfg.Daily
	if periodType == "weekly" {
		prizes = cfg.Weekly
	}
	prizeList := []float64{prizes.First, prizes.Second, prizes.Third}

	winners := make([]models.WinnerEntry, len(entries))
	for i := range entries {
		e := &entries[i]
		prize := 0.0
		if i < len(prizeList) {
			prize = prizeList[i]
		}
		winners[i] = models.WinnerEntry{
			Rank:        e.Rank,
			PlayerID:    e.PlayerID,
			Nickname:    e.Nickname,
			ServerScore: e.ServerScore,
			Char:        e.Char,
			PrizeNIM:    prize,
			SessionID:   e.SessionID,
		}
	}

	pw := &models.PeriodWinners{
		Period:     period,
		PeriodType: periodType,
		Winners:    winners,
		ClosedAt:   time.Now().Unix(),
	}

	data, err := json.Marshal(pw)
	if err != nil {
		return nil, err
	}

	err = s.db.Update(func(txn *badger.Txn) error {
		return txn.Set(winnerKey(period), data)
	})
	return pw, err
}

// GetWinners — returns saved winners for a recorded period
func (s *Store) GetWinners(period string) (*models.PeriodWinners, error) {
	var pw models.PeriodWinners
	err := s.db.View(func(txn *badger.Txn) error {
		item, err := txn.Get(winnerKey(period))
		if err != nil {
			return err
		}
		return item.Value(func(v []byte) error {
			return json.Unmarshal(v, &pw)
		})
	})
	if err == badger.ErrKeyNotFound {
		return nil, nil
	}
	return &pw, err
}

// ListWinners — returns all recorded period winners (newest first)
func (s *Store) ListWinners() ([]models.PeriodWinners, error) {
	prefix := []byte(keyLBWinners)
	var out []models.PeriodWinners

	err := s.db.View(func(txn *badger.Txn) error {
		opts := badger.DefaultIteratorOptions
		opts.Prefix = prefix
		it := txn.NewIterator(opts)
		defer it.Close()
		for it.Rewind(); it.Valid(); it.Next() {
			err := it.Item().Value(func(v []byte) error {
				var pw models.PeriodWinners
				if e := json.Unmarshal(v, &pw); e == nil {
					out = append(out, pw)
				}
				return nil
			})
			if err != nil {
				return err
			}
		}
		return nil
	})

	// Sort by ClosedAt desc
	slices.SortFunc(out, func(a, b models.PeriodWinners) int {
		if a.ClosedAt > b.ClosedAt {
			return -1
		}
		if a.ClosedAt < b.ClosedAt {
			return 1
		}
		return 0
	})
	return out, err
}

// PreviousClosedPeriod — the most recently ENDED period key for the given
// type: yesterday for "daily", last ISO week for anything else (weekly).
// Used as the default in handleLeaderboardPayWinners so an omitted `period`
// pays out the period that just closed, not the one still in progress.
func PreviousClosedPeriod(periodType string) string {
	now := time.Now().In(utc3)
	if periodType == "weekly" {
		return weeklyPeriodKey(now.AddDate(0, 0, -7))
	}
	return dailyPeriodKey(now.AddDate(0, 0, -1))
}

// ── Automatic payout ────────────────────────────────────────────────────────
//
// Previously the ONLY way winners got paid was someone manually hitting
// POST /bj/leaderboard/pay-winners from the admin panel — there was no
// scheduler anywhere calling it. If nobody remembered to click it for a
// given day/week, that period's winners simply never got paid, silently,
// forever (no error, no missing-payout alert — the money just never left
// the queue because nothing ever asked for it). This adds a background
// loop that pays out each day/week automatically right after it closes.

const keyLBPaidPfx = "lb:paid:" // marks a period as "already paid out"

func lbPaidKey(period string) []byte { return []byte(keyLBPaidPfx + period) }

// IsPeriodPaid — has this period already been paid out?
func (s *Store) IsPeriodPaid(period string) bool {
	paid := false
	_ = s.db.View(func(txn *badger.Txn) error {
		_, err := txn.Get(lbPaidKey(period))
		paid = err == nil
		return nil
	})
	return paid
}

// MarkPeriodPaid — records that a period's payout has been processed, so
// the automatic loop (which checks every few minutes) and a manual admin
// retry never double-pay the same period.
func (s *Store) MarkPeriodPaid(period string) error {
	return s.db.Update(func(txn *badger.Txn) error {
		return txn.Set(lbPaidKey(period), []byte("1"))
	})
}

// PayWinnersForPeriod — computes (or reuses) the winners snapshot for the
// given period and queues NIM rewards for anyone with a non-zero prize.
// Idempotent per period via the lb:paid: marker: calling it twice for the
// same period (once from the automatic loop, once from an admin manual
// re-trigger) queues rewards only once. Returns how many winners were
// queued (0 without error if the period was already paid, or had no
// eligible winners).
func (s *Store) PayWinnersForPeriod(periodType, period string) (int, error) {
	// BUG FIX (security audit): IsPeriodPaid (read) and MarkPeriodPaid (write,
	// only called at the very end of this function) used to have no lock
	// between them — a classic check-then-act race. Firing multiple requests
	// for the same not-yet-paid period concurrently (e.g. the now-admin-only
	// manual endpoint hit twice, or racing the automatic background loop)
	// let every one of them pass the IsPeriodPaid check before any of them
	// got around to writing the paid marker, so each independently queued
	// the full winner list — an N-fold multiplication of that period's real
	// NIM payout. A per-period mutex (same pattern as vsRoomLock) makes the
	// whole check-queue-mark sequence atomic, so only the first caller for a
	// given period ever actually queues rewards; every later call for the
	// same period sees IsPeriodPaid()==true and returns immediately.
	lock := payoutPeriodLock(period)
	lock.Lock()
	defer lock.Unlock()

	if s.IsPeriodPaid(period) {
		return 0, nil
	}

	pw, err := s.GetWinners(period)
	if err != nil || pw == nil {
		pw, err = s.SnapshotWinners(periodType, period)
		if err != nil {
			return 0, err
		}
	}

	queued := 0
	for _, w := range pw.Winners {
		if w.PrizeNIM <= 0 {
			continue
		}
		if s.CanEarnNIM(w.PlayerID) {
			reason := fmt.Sprintf("leaderboard:%s:%s:rank%d", periodType, period, w.Rank)
			if r, rerr := s.QueueReward(w.PlayerID, w.PrizeNIM, reason); rerr == nil && r != nil {
				queued++
			} else if rerr != nil {
				log.Printf("[LEADERBOARD_PAYOUT] QueueReward failed player=%s period=%s rank=%d: %v",
					w.PlayerID, period, w.Rank, rerr)
			}
		} else if coins := int(math.Round(w.PrizeNIM)); coins > 0 {
			if _, cerr := s.AddNIMBalance(w.PlayerID, coins); cerr == nil {
				queued++
			}
		}
	}

	// Mark paid even if queued==0 (e.g. nobody scored that period) so we
	// don't keep re-snapshotting the same empty period forever.
	if merr := s.MarkPeriodPaid(period); merr != nil {
		log.Printf("[LEADERBOARD_PAYOUT] failed to mark period=%s as paid: %v", period, merr)
	}
	return queued, nil
}

// StartLeaderboardPayoutLoop — runs in the background, checks every 15
// minutes whether yesterday's daily period and last week's weekly period
// have been paid, and pays them automatically if not. Call this once at
// startup next to StartCleanupLoop.
//
// 15 min (not exactly midnight) is deliberate: it's simpler and more
// robust than trying to fire exactly at the UTC+3 day/week boundary, and
// since payout is idempotent (lb:paid: marker) there's no harm in checking
// often — worst case, winners get paid a few minutes late.
func (s *Store) StartLeaderboardPayoutLoop() {
	go func() {
		s.checkAndPayClosedPeriods()
		ticker := time.NewTicker(15 * time.Minute)
		defer ticker.Stop()
		for range ticker.C {
			s.checkAndPayClosedPeriods()
		}
	}()
}

func (s *Store) checkAndPayClosedPeriods() {
	dp := PreviousClosedPeriod("daily")
	if n, err := s.PayWinnersForPeriod("daily", dp); err != nil {
		log.Printf("[LEADERBOARD_PAYOUT] daily period=%s error: %v", dp, err)
	} else if n > 0 {
		log.Printf("[LEADERBOARD_PAYOUT] daily period=%s paid %d winners", dp, n)
	}

	wp := PreviousClosedPeriod("weekly")
	if n, err := s.PayWinnersForPeriod("weekly", wp); err != nil {
		log.Printf("[LEADERBOARD_PAYOUT] weekly period=%s error: %v", wp, err)
	} else if n > 0 {
		log.Printf("[LEADERBOARD_PAYOUT] weekly period=%s paid %d winners", wp, n)
	}
}

// CurrentPeriods — returns current daily and weekly period keys (UTC+3)
func CurrentPeriods() (daily, weekly string) {
	now := time.Now().In(utc3)
	return dailyPeriodKey(now), weeklyPeriodKey(now)
}
