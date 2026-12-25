package game

import (
	"bytes"
	"encoding/json"
	"fmt"
	"slices"
	"strconv"
	"sync"
	"sync/atomic"
	"time"

	badger "github.com/dgraph-io/badger/v4"
	"nimjump-backend/models"
)

const sessionTTL = 90 * 24 * time.Hour // 90 days

const keyDevMode = "cfg:developer_mode"

type authCacheEntry struct {
	sess     models.AuthSession
	cachedAt time.Time
}

type lbCacheEntry struct {
	ranked   []SessionSummary
	cachedAt time.Time
}

type Store struct {
	db *badger.DB

	seedClaimMu sync.Mutex

	devModeMu     sync.RWMutex
	devModeLoaded bool
	devModeVal    bool

	appCfgMu     sync.RWMutex
	appCfgLoaded bool
	appCfgVal    AppConfig

	lbCfgMu     sync.RWMutex
	lbCfgLoaded bool
	lbCfgVal    models.LeaderboardConfig

	nimiqCfgMu     sync.RWMutex
	nimiqCfgLoaded bool
	nimiqCfgVal    models.NimiqConfig
	nimiqCfgSource string

	lbCacheMu sync.RWMutex
	lbCache   map[string]lbCacheEntry
	lbVersion atomic.Uint64

	authCacheMu sync.RWMutex
	authCache   map[string]authCacheEntry

	adminSessMu   sync.Mutex
	adminSessSeen map[string]int64

	playerIPMu   sync.Mutex
	playerIPSeen map[string]int64
}

// globalStore — set once by NewStore(). There is only ever one Store in
// this app; this lets a handful of free functions that don't carry a
// *Store reference (ArchiveFailedReplay, called from deep inside the
// worker pool) still reach the DB. Everything else should keep taking a
// *Store parameter/receiver as normal — this is a narrow exception, not
// a pattern to copy.
var globalStore *Store

func NewStore(db *badger.DB) *Store {
	s := &Store{
		db:            db,
		lbCache:       make(map[string]lbCacheEntry),
		authCache:     make(map[string]authCacheEntry),
		adminSessSeen: make(map[string]int64),
		playerIPSeen:  make(map[string]int64),
	}
	globalStore = s
	return s
}

// InvalidateAllCaches clears all in-memory read-through caches on Store
// (e.g. after DB restore or admin category wipe). Never acquires multiple locks
// simultaneously.
func (s *Store) InvalidateAllCaches() {
	s.devModeMu.Lock()
	s.devModeLoaded = false
	s.devModeMu.Unlock()

	s.appCfgMu.Lock()
	s.appCfgLoaded = false
	s.appCfgMu.Unlock()

	s.lbCfgMu.Lock()
	s.lbCfgLoaded = false
	s.lbCfgMu.Unlock()

	s.nimiqCfgMu.Lock()
	s.nimiqCfgLoaded = false
	s.nimiqCfgMu.Unlock()

	s.lbCacheMu.Lock()
	s.lbCache = make(map[string]lbCacheEntry)
	s.lbCacheMu.Unlock()
	s.lbVersion.Add(1)

	s.authCacheMu.Lock()
	s.authCache = make(map[string]authCacheEntry)
	s.authCacheMu.Unlock()

	s.adminSessMu.Lock()
	s.adminSessSeen = make(map[string]int64)
	s.adminSessMu.Unlock()

	s.playerIPMu.Lock()
	s.playerIPSeen = make(map[string]int64)
	s.playerIPMu.Unlock()
}

// clearPrefix — deletes every key under the given prefix, batching the
// deletes so a very large category can't blow past Badger's per-transaction
// size limit.
func (s *Store) clearPrefix(prefix string) (int, error) {
	var keys [][]byte
	err := s.db.View(func(txn *badger.Txn) error {
		opts := badger.DefaultIteratorOptions
		opts.PrefetchValues = false
		opts.Prefix = []byte(prefix)
		it := txn.NewIterator(opts)
		defer it.Close()
		for it.Rewind(); it.Valid(); it.Next() {
			k := make([]byte, len(it.Item().Key()))
			copy(k, it.Item().Key())
			keys = append(keys, k)
		}
		return nil
	})
	if err != nil {
		return 0, err
	}
	deleted := 0
	const batchSize = 1000
	for i := 0; i < len(keys); i += batchSize {
		end := i + batchSize
		if end > len(keys) {
			end = len(keys)
		}
		batch := keys[i:end]
		err = s.db.Update(func(txn *badger.Txn) error {
			for _, k := range batch {
				if derr := txn.Delete(k); derr == nil {
					deleted++
				}
			}
			return nil
		})
		if err != nil {
			return deleted, err
		}
	}
	return deleted, nil
}

// GetDeveloperMode — returns whether developer mode is currently enabled
func (s *Store) GetDeveloperMode() bool {
	s.devModeMu.RLock()
	if s.devModeLoaded {
		val := s.devModeVal
		s.devModeMu.RUnlock()
		return val
	}
	s.devModeMu.RUnlock()

	var on bool
	_ = s.db.View(func(txn *badger.Txn) error {
		item, err := txn.Get([]byte(keyDevMode))
		if err != nil {
			return err
		}
		return item.Value(func(v []byte) error {
			on = len(v) > 0 && v[0] == 1
			return nil
		})
	})

	s.devModeMu.Lock()
	s.devModeVal = on
	s.devModeLoaded = true
	s.devModeMu.Unlock()
	return on
}

// SetDeveloperMode — enables or disables developer mode
func (s *Store) SetDeveloperMode(enabled bool) error {
	val := byte(0)
	if enabled {
		val = 1
	}
	if err := s.db.Update(func(txn *badger.Txn) error {
		return txn.Set([]byte(keyDevMode), []byte{val})
	}); err != nil {
		return err
	}
	s.devModeMu.Lock()
	s.devModeVal = enabled
	s.devModeLoaded = true
	s.devModeMu.Unlock()
	return nil
}

func key(id string) []byte      { return []byte("s:" + id) }
func seedKey(seed int64) []byte { return []byte(fmt.Sprintf("seed:%d", seed)) }

const keyPlayerRegistryPfx = "preg:"

type PlayerRegistryEntry struct {
	PlayerID  string `json:"player_id"`
	FirstSeen int64  `json:"first_seen"`
	LastSeen  int64  `json:"last_seen"`
}

func playerRegKey(playerID string) []byte { return []byte(keyPlayerRegistryPfx + playerID) }

// TouchPlayerRegistry records/updates a player permanently (NO TTL) so total
// player counts and player history never shrink when 90-day s:* or auth:* keys expire.
func (s *Store) TouchPlayerRegistry(playerID string, ts int64) error {
	if playerID == "" {
		return nil
	}
	if ts <= 0 {
		ts = time.Now().Unix()
	}
	return s.db.Update(func(txn *badger.Txn) error {
		return touchPlayerRegistryTxn(txn, playerID, ts)
	})
}

func touchPlayerRegistryTxn(txn *badger.Txn, playerID string, ts int64) error {
	if playerID == "" {
		return nil
	}
	if ts <= 0 {
		ts = time.Now().Unix()
	}
	var entry PlayerRegistryEntry
	item, err := txn.Get(playerRegKey(playerID))
	if err == nil {
		_ = item.Value(func(v []byte) error {
			return json.Unmarshal(v, &entry)
		})
	}
	if entry.PlayerID == "" {
		entry.PlayerID = playerID
	}
	if entry.FirstSeen == 0 || ts < entry.FirstSeen {
		entry.FirstSeen = ts
	}
	if ts > entry.LastSeen {
		entry.LastSeen = ts
	}
	b, _ := json.Marshal(entry)
	return txn.Set(playerRegKey(playerID), b)
}

func (s *Store) ListPlayerRegistry() map[string]PlayerRegistryEntry {
	out := map[string]PlayerRegistryEntry{}
	_ = s.db.View(func(txn *badger.Txn) error {
		opts := badger.DefaultIteratorOptions
		opts.Prefix = []byte(keyPlayerRegistryPfx)
		it := txn.NewIterator(opts)
		defer it.Close()
		for it.Rewind(); it.Valid(); it.Next() {
			_ = it.Item().Value(func(v []byte) error {
				var entry PlayerRegistryEntry
				if json.Unmarshal(v, &entry) == nil && entry.PlayerID != "" {
					out[entry.PlayerID] = entry
				}
				return nil
			})
		}
		return nil
	})
	return out
}

// BackfillPlayerRegistry seeds preg:* from any still-live s:*, nick:*, streak:*, auth:*, and inv:* records once at startup.
func (s *Store) BackfillPlayerRegistry() {
	existing := s.ListPlayerRegistry()
	toSeed := map[string]int64{}

	// 1. Live sessions (lightweight summary decode avoids allocating replay logs or sorting)
	for _, sess := range s.listSummariesUnsorted(false) {
		if sess.PlayerID == "" {
			continue
		}
		ts := sess.SubmittedAt
		if ts == 0 {
			ts = sess.CreatedAt
		}
		if cur, ok := toSeed[sess.PlayerID]; !ok || (ts > 0 && ts < cur) {
			toSeed[sess.PlayerID] = ts
		}
	}

	// 2. Nicknames
	if nicks, err := s.ListAllNicknames(); err == nil {
		for _, pn := range nicks {
			if pn.PlayerID == "" {
				continue
			}
			ts := pn.SetAt
			if cur, ok := toSeed[pn.PlayerID]; !ok || (ts > 0 && ts < cur) {
				toSeed[pn.PlayerID] = ts
			}
		}
	}

	// 3. Active auth tokens
	if active, err := s.ListActiveSessions(); err == nil {
		now := time.Now().Unix()
		for pid := range active {
			if _, ok := toSeed[pid]; !ok {
				toSeed[pid] = now
			}
		}
	}

	// 4. Permanent inventories
	_ = s.db.View(func(txn *badger.Txn) error {
		opts := badger.DefaultIteratorOptions
		opts.PrefetchValues = false
		opts.Prefix = []byte(inventoryKeyPrefix)
		it := txn.NewIterator(opts)
		defer it.Close()
		now := time.Now().Unix()
		for it.Rewind(); it.Valid(); it.Next() {
			k := string(it.Item().Key())
			pid := k[len(inventoryKeyPrefix):]
			if pid != "" {
				if _, ok := toSeed[pid]; !ok {
					toSeed[pid] = now
				}
			}
		}
		return nil
	})

	for pid, ts := range toSeed {
		if e, ok := existing[pid]; ok && e.FirstSeen > 0 && e.LastSeen > 0 {
			continue
		}
		_ = s.TouchPlayerRegistry(pid, ts)
	}
}

func (s *Store) Save(sess *models.Session) error {
	data, _ := json.Marshal(sess)
	err := s.db.Update(func(txn *badger.Txn) error {
		if err := txn.SetEntry(badger.NewEntry(key(sess.SessionID), data).WithTTL(sessionTTL)); err != nil {
			return err
		}
		if sess.PlayerID != "" {
			ts := sess.SubmittedAt
			if ts == 0 {
				ts = sess.CreatedAt
			}
			_ = touchPlayerRegistryTxn(txn, sess.PlayerID, ts)
		}
		// Seed → SessionID reverse index (same TTL)
		if sess.Seed != 0 {
			return txn.SetEntry(badger.NewEntry(seedKey(sess.Seed), []byte(sess.SessionID)).WithTTL(sessionTTL))
		}
		return nil
	})
	if err == nil {
		s.invalidateLeaderboardCache()
	}
	return err
}

// SeedExists — has this seed been used before?
func (s *Store) SeedExists(seed int64) bool {
	exists := false
	_ = s.db.View(func(txn *badger.Txn) error {
		_, err := txn.Get(seedKey(seed))
		exists = (err == nil)
		return nil
	})
	return exists
}

// ClaimSeed atomically claims a game seed before verification so concurrent
// requests with the same seed cannot race past SeedExists and double-credit rewards.
func (s *Store) ClaimSeed(seed int64, sessionID string) (bool, error) {
	if seed == 0 {
		return false, fmt.Errorf("invalid_seed")
	}
	s.seedClaimMu.Lock()
	defer s.seedClaimMu.Unlock()

	claimed := false
	err := s.db.Update(func(txn *badger.Txn) error {
		_, gerr := txn.Get(seedKey(seed))
		if gerr == nil {
			return nil // already claimed
		}
		if gerr != badger.ErrKeyNotFound {
			return gerr
		}
		if serr := txn.SetEntry(badger.NewEntry(seedKey(seed), []byte(sessionID)).WithTTL(sessionTTL)); serr != nil {
			return serr
		}
		claimed = true
		return nil
	})
	return claimed, err
}

// ReleaseSeed releases a previously claimed seed if pre-save validation rejects the run.
func (s *Store) ReleaseSeed(seed int64) error {
	if seed == 0 {
		return nil
	}
	s.seedClaimMu.Lock()
	defer s.seedClaimMu.Unlock()

	return s.db.Update(func(txn *badger.Txn) error {
		err := txn.Delete(seedKey(seed))
		if err == badger.ErrKeyNotFound {
			return nil
		}
		return err
	})
}

// NOTE: ClaimQuestProgressForSession (a "first call per session_id wins"
// idempotency guard) used to live here, protecting the old client-triggered
// POST /backend/quests/progress endpoint from being replayed to farm
// additive quest types (total score, games played, streak). That endpoint is
// gone — quest progress is now applied exactly once per submitted session,
// as a direct server-side side effect of replay verification inside the
// /backend/submit handler (Store.UpdateQuestProgressFromReplay), which is
// never reachable more than once per session on its own. No separate
// idempotency guard is needed anymore.

func (s *Store) Get(id string) (*models.Session, error) {
	var sess models.Session
	err := s.db.View(func(txn *badger.Txn) error {
		item, err := txn.Get(key(id))
		if err != nil {
			return err
		}
		return item.Value(func(v []byte) error { return json.Unmarshal(v, &sess) })
	})
	if err != nil {
		return nil, err
	}
	return &sess, nil
}

// nonEmptyJSONString inspects raw JSON bytes for a string field (such as the
// large base64 replay log) without allocating or copying its string contents.
type nonEmptyJSONString bool

func (n *nonEmptyJSONString) UnmarshalJSON(data []byte) error {
	trimmed := bytes.TrimSpace(data)
	*n = nonEmptyJSONString(len(trimmed) > 2 && !bytes.Equal(trimmed, []byte("null")))
	return nil
}

// flexInt64 decodes both string-encoded int64 seeds ("12345") and legacy
// numeric seeds (12345) cleanly.
type flexInt64 int64

func (f *flexInt64) UnmarshalJSON(data []byte) error {
	trimmed := bytes.TrimSpace(data)
	if len(trimmed) == 0 || bytes.Equal(trimmed, []byte("null")) {
		*f = 0
		return nil
	}
	if len(trimmed) >= 2 && trimmed[0] == '"' && trimmed[len(trimmed)-1] == '"' {
		trimmed = trimmed[1 : len(trimmed)-1]
	}
	if len(trimmed) == 0 {
		*f = 0
		return nil
	}
	v, err := strconv.ParseInt(string(trimmed), 10, 64)
	if err != nil {
		return err
	}
	*f = flexInt64(v)
	return nil
}

// SessionSummary holds all lightweight session metadata needed by list,
// leaderboard, stats, profile, and analytics views without decoding huge
// base64 replay logs or secret keys.
type SessionSummary struct {
	SessionID      string              `json:"session_id"`
	Seed           flexInt64           `json:"seed"`
	State          models.SessionState `json:"state"`
	PlayerID       string              `json:"player_id"`
	Nickname       string              `json:"nickname"`
	ClientScore    int                 `json:"client_score"`
	ServerScore    int                 `json:"server_score"`
	Ticks          int                 `json:"ticks"`
	Char           int                 `json:"char"`
	GyroActive     bool                `json:"gyro_active"`
	HasLog         nonEmptyJSONString  `json:"log"`
	Flagged        bool                `json:"flagged"`
	Reason         string              `json:"reason"`
	CreatedAt      int64               `json:"created_at"`
	SubmittedAt    int64               `json:"submitted_at"`
	TotalKills     int                 `json:"total_kills"`
	TotalPlatforms int                 `json:"total_platforms"`
	CoinsCollected int                 `json:"coins_collected"`
	ReplayError    string              `json:"replay_error"`
}

// listSummariesUnsorted scans lightweight session summaries without sorting,
// used by callers that filter/aggregate/sort themselves.
func (s *Store) listSummariesUnsorted(onlyFlagged bool) []SessionSummary {
	out := []SessionSummary{}
	_ = s.db.View(func(txn *badger.Txn) error {
		pfx := []byte("s:")
		opts := badger.DefaultIteratorOptions
		opts.Prefix = pfx
		opts.PrefetchValues = false
		it := txn.NewIterator(opts)
		defer it.Close()
		var sum SessionSummary
		for it.Seek(pfx); it.ValidForPrefix(pfx); it.Next() {
			_ = it.Item().Value(func(v []byte) error {
				sum = SessionSummary{}
				if err := json.Unmarshal(v, &sum); err != nil {
					return nil
				}
				if onlyFlagged && !sum.Flagged {
					return nil
				}
				out = append(out, sum)
				return nil
			})
		}
		return nil
	})
	return out
}

// LeaderboardVersion returns a monotonically increasing version bumped on
// every score, nickname, config, or reset change that can affect cached
// leaderboard / prize / status JSON responses.
func (s *Store) LeaderboardVersion() uint64 {
	return s.lbVersion.Load()
}

// BumpLeaderboardVersion invalidates downstream pre-marshaled HTTP response caches.
func (s *Store) BumpLeaderboardVersion() {
	s.lbVersion.Add(1)
}

// ListPlayerSummaries scans lightweight session summaries for a single player,
// pre-filtering raw bytes before json.Unmarshal so unrelated sessions incur
// zero JSON decoding or sorting overhead.
func (s *Store) ListPlayerSummaries(playerID string) []SessionSummary {
	out := []SessionSummary{}
	if playerID == "" {
		return out
	}
	needle := []byte(playerID)
	_ = s.db.View(func(txn *badger.Txn) error {
		pfx := []byte("s:")
		opts := badger.DefaultIteratorOptions
		opts.Prefix = pfx
		opts.PrefetchValues = false
		it := txn.NewIterator(opts)
		defer it.Close()
		var sum SessionSummary
		for it.Seek(pfx); it.ValidForPrefix(pfx); it.Next() {
			_ = it.Item().Value(func(v []byte) error {
				if !bytes.Contains(v, needle) {
					return nil
				}
				sum = SessionSummary{}
				if err := json.Unmarshal(v, &sum); err != nil {
					return nil
				}
				if sum.PlayerID != playerID {
					return nil
				}
				out = append(out, sum)
				return nil
			})
		}
		return nil
	})
	return out
}

// ListSummaries — returns lightweight session summaries sorted by ServerScore
// descending without decoding large base64 replay logs.
func (s *Store) ListSummaries(onlyFlagged bool, limit int) []SessionSummary {
	out := s.listSummariesUnsorted(onlyFlagged)
	slices.SortFunc(out, func(a, b SessionSummary) int {
		if a.ServerScore > b.ServerScore {
			return -1
		}
		if a.ServerScore < b.ServerScore {
			return 1
		}
		return 0
	})
	if limit > 0 && len(out) > limit {
		out = out[:limit]
	}
	return out
}

// List — sorted by score descending, max limit entries.
func (s *Store) List(onlyFlagged bool, limit int) []models.Session {
	out := []models.Session{}
	_ = s.db.View(func(txn *badger.Txn) error {
		pfx := []byte("s:")
		opts := badger.DefaultIteratorOptions
		opts.Prefix = pfx
		opts.PrefetchValues = false
		it := txn.NewIterator(opts)
		defer it.Close()
		for it.Seek(pfx); it.ValidForPrefix(pfx); it.Next() {
			_ = it.Item().Value(func(v []byte) error {
				var sess models.Session
				if err := json.Unmarshal(v, &sess); err != nil {
					return nil
				}
				if onlyFlagged && !sess.Flagged {
					return nil
				}
				out = append(out, sess)
				return nil
			})
		}
		return nil
	})
	slices.SortFunc(out, func(a, b models.Session) int {
		if a.ServerScore > b.ServerScore {
			return -1
		}
		if a.ServerScore < b.ServerScore {
			return 1
		}
		return 0
	})
	if limit > 0 && len(out) > limit {
		out = out[:limit]
	}
	return out
}

// ── Pending session cleanup — REMOVED ─────────────────────────────────────────
//
// This used to hold StartCleanupLoop / logOrphanedSessions / cleanupStalePending,
// which deleted "pending" sessions older than 1 week (StatePending, meant to mark
// a game started-but-not-yet-submitted). Removed because that state was never
// actually reachable: the only place a Session is ever created is the /submit
// handler (see handlers/server.go), and it always saves State as StateCompleted
// or StateFlagged immediately — there was never a separate "start game" call
// that wrote StatePending first. So these functions always found zero orphaned/
// stale-pending sessions; pure dead code kept alive by nothing.

// Delete — removes a session from DB (for cleanup)
func (s *Store) Delete(sessionID string) error {
	err := s.db.Update(func(txn *badger.Txn) error {
		return txn.Delete(key(sessionID))
	})
	if err == nil {
		s.invalidateLeaderboardCache()
	}
	return err
}

// ClearAllReplayLogs — wipes the replay log (and replay error) off every
// session, but keeps the session itself — score, state, quest totals,
// rewards already paid out, everything else stays intact. Used by the
// admin "Remove All Replays" button when pushing a new client/replay
// binary, so old replay logs (recorded against the old build) don't
// linger around no longer matching anything.
func (s *Store) ClearAllReplayLogs() (int, error) {
	var ids []string
	err := s.db.View(func(txn *badger.Txn) error {
		pfx := []byte("s:")
		opts := badger.DefaultIteratorOptions
		opts.Prefix = pfx
		opts.PrefetchValues = false
		it := txn.NewIterator(opts)
		defer it.Close()
		for it.Seek(pfx); it.ValidForPrefix(pfx); it.Next() {
			_ = it.Item().Value(func(v []byte) error {
				var sum SessionSummary
				if err := json.Unmarshal(v, &sum); err != nil {
					return nil
				}
				if sum.HasLog {
					ids = append(ids, sum.SessionID)
				}
				return nil
			})
		}
		return nil
	})
	if err != nil {
		return 0, err
	}

	cleared := 0
	for _, id := range ids {
		sess, gerr := s.Get(id)
		if gerr != nil || sess == nil {
			continue
		}
		sess.Log = ""
		sess.ReplayError = ""
		if serr := s.Save(sess); serr == nil {
			cleared++
		}
	}
	return cleared, nil
}
