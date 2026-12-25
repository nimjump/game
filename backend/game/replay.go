package game

import (
	"archive/zip"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"math"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"time"
)

// GodotReplayResult — result returned from headless Godot
type GodotReplayResult struct {
	ServerScore int    `json:"server_score"`
	Ticks       int    `json:"ticks"`
	Error       string `json:"error,omitempty"`

	// Quest counters — parsed from [QUEST_RESULT] stdout line
	QuestKills         int  `json:"kills"`
	QuestFlyingKills   int  `json:"flying_kills"`
	QuestMosquitoKills int  `json:"mosquito_kills"`
	QuestPlatforms     int  `json:"platforms"`
	QuestCoins         int  `json:"coins"`
	QuestGoldenCarrots int  `json:"golden_carrots"`
	QuestPowerups      int  `json:"powerups"`
	QuestTookDamage    bool `json:"took_damage"`
	QuestItemTypes     int  `json:"item_types"`   // distinct item type count
	QuestLivesLeft     int  `json:"lives_left"`
	QuestUsedMirror    bool `json:"used_mirror"`
	QuestUsedPowerup   bool `json:"used_powerup"`
	QuestNoCoins       bool `json:"no_coins"`     // zero coins collected
	QuestEnemyTypes    int  `json:"enemy_types"`  // distinct enemy types killed
	QuestComboMax      int  `json:"combo_max"`    // highest kill combo
	QuestNoHitMax      int  `json:"nohit_max"`    // best no-damage platform streak
	QuestKillsNoDmg     int  `json:"kills_no_dmg"` // kills while no damage taken
	QuestHighestY       int  `json:"highest_y"`    // max altitude (game units)
	QuestBossesDefeated int  `json:"bosses_defeated"`
	QuestChestsFound    int  `json:"chests_found"`
	QuestHasResult      bool `json:"quest_has_result"` // true if [QUEST_RESULT] line was parsed

	// Checkpoints — diagnostic-only checkpoint log the headless server wrote
	// into the --out JSON (see GameManager.gd _ckpt_log / Main.gd
	// _write_replay_result). Same shape as the client's own "ckpt" submit
	// field: [{"t":tick,"s":score,"x":..,"y":..,"vy":..,"rng":".."}, ...].
	// Never used for scoring — only for LogCheckpointDivergence below.
	Checkpoints json.RawMessage `json:"ckpt,omitempty"`
}

// replayBinaryPath — cikartilmis binary yolunu onbellekte tutar
var (
	_cachedBinMu       sync.Mutex
	_cachedBin         string
	_cachedBinResolved bool
)

// ── Paralel replay worker pool ────────────────────────────────────────────────
// How many parallel Godot processes can run — auto-tuned to CPU cores.
// Too few: queue grows. Too many: RAM/CPU blows up.
// Formula: max(2, CPU/2) — 2 on 4-core, 4 on 8-core, etc.
var replaySem chan struct{}

func init() {
	// Override with REPLAY_WORKERS env (for production tuning)
	// Default: min(20, max(4, CPU*2)) — headless Godot is light, more I/O bound than CPU bound
	workers := runtime.NumCPU() * 2
	if workers < 4  { workers = 4  }
	if workers > 20 { workers = 20 }
	if env := os.Getenv("REPLAY_WORKERS"); env != "" {
		if n, err := strconv.Atoi(env); err == nil && n > 0 && n <= 50 {
			workers = n
		}
	}
	replaySem = make(chan struct{}, workers)
	log.Printf("[REPLAY_POOL] paralel worker: %d (CPU=%d)", workers, runtime.NumCPU())
}

// ReplayQueueLen — number of replays currently being processed (filled slots)
func ReplayQueueLen() int {
	return len(replaySem)
}

// ReplaySemCap — max parallel workers
func ReplaySemCap() chan struct{} {
	return replaySem
}

// ServerGamesDir — exported wrapper, used by the admin replay-binary
// upload endpoint to know where to save the uploaded replay.zip/replay.exe.
func ServerGamesDir() string { return servergamesDir() }

var (
	stdbufPathOnce sync.Once
	stdbufPath     string
)

// lineBufferedCommand builds the exec.Cmd used to launch a Godot headless
// subprocess, wrapped with `stdbuf -oL -eL` when available.
//
// Why this exists: run the replay binary by hand in an SSH terminal and
// "[WORKER#N] READY" appears instantly — because stdout is a real TTY,
// and libc's stdio defaults to LINE buffering (flush on every '\n') for a
// terminal. The moment stdout is anything else — a plain pipe, which is
// exactly what exec.Command sets up so Go can read the child's output —
// libc silently switches to FULLY buffered mode instead (flush only when
// the buffer fills, many KB later, or the process exits normally). Godot's
// print() calls still happen, but the bytes sit in the child's own
// userspace buffer and never actually reach Go's end of the pipe. Combined
// with the fact that a hung/never-ready worker gets SIGKILLed (which
// discards that unflushed buffer instead of flushing it), this looks
// exactly like "the process never printed anything and hung" even though
// it may have run and printed READY just fine internally. `stdbuf -oL -eL`
// forces line buffering on the child regardless of what its stdout/stderr
// are connected to, which fixes this at the source.
func lineBufferedCommand(bin string, args ...string) *exec.Cmd {
	stdbufPathOnce.Do(func() {
		if p, err := exec.LookPath("stdbuf"); err == nil {
			stdbufPath = p
		} else {
			log.Printf("[REPLAY] stdbuf not found on PATH — Godot subprocess stdout may be fully buffered and appear delayed or missing entirely")
		}
	})
	if stdbufPath == "" {
		return exec.Command(bin, args...)
	}
	fullArgs := append([]string{"-oL", "-eL", bin}, args...)
	return exec.Command(stdbufPath, fullArgs...)
}

// ResetBinaryCache — clears the cached binary path so godotBinary() re-
// resolves it on next call. Call after uploading a new replay.zip /
// replay.exe via the admin panel, then RestartAllWorkers() so the
// persistent worker pool actually picks it up.
func ResetBinaryCache() {
	_cachedBinMu.Lock()
	_cachedBin = ""
	_cachedBinResolved = false
	_cachedBinMu.Unlock()
}

// servergamesDir — replay binary + replay.zip klasoru.
//
// main.go's anchorWorkingDir() forces the process's cwd to be the actual
// backend/ folder before anything else runs — so a plain filepath.Abs()
// here is enough to make a relative SERVERGAMES_DIR (".env" ships
// "./replay-verifier") resolve correctly no matter how the process was
// actually launched (go run, systemd, a moved project folder, ...). No more
// guessing across executable-dir / working-dir candidates.
func servergamesDir() string {
	env := os.Getenv("SERVERGAMES_DIR")
	if env == "" {
		env = "./servergames"
	}
	if abs, err := filepath.Abs(env); err == nil {
		return abs
	}
	return env
}

// ensureReadableBySGDirUser — makes sure sgDir itself (a directory) and the
// replay binary/pck inside it are traversable/readable/executable. If sgDir
// (or the files in it) were created by an earlier run of this backend under
// a restrictive umask, permissions can end up too tight — which surfaces as
// a confusing Godot error ("Couldn't load project data... Is the .pck file
// missing?") instead of a clear permission-denied message, because Godot
// silently falls back through its project-loading methods rather than
// reporting the real reason opening the .pck failed. Safe to call
// unconditionally/often — os.Chmod is a cheap syscall and this is not a hot path.
func ensureReadableBySGDirUser(sgDir, binPath, pckPath string) {
	if err := os.Chmod(sgDir, 0755); err != nil {
		log.Printf("[REPLAY] chmod 0755 failed for dir %s: %v", sgDir, err)
	}
	if err := os.Chmod(binPath, 0755); err != nil {
		log.Printf("[REPLAY] chmod 0755 failed for %s: %v", binPath, err)
	}
	if err := os.Chmod(pckPath, 0644); err != nil {
		log.Printf("[REPLAY] chmod 0644 failed for %s: %v", pckPath, err)
	}
}

const (
	maxZipEntries    = 16
	maxZipFileBytes  = int64(512 << 20)
	maxZipTotalBytes = int64(512 << 20)
)

var safeZipBaseNameRe = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$`)

func isAllowedReplayZipFile(name string) bool {
	return name == "replay" || name == "replay.pck" || strings.HasSuffix(name, ".pck") || strings.HasSuffix(name, ".so")
}

// ExtractLinuxBinary validates and safely extracts replay binary assets from replay.zip.
func ExtractLinuxBinary(sgDir string) (string, error) {
	return extractLinuxBinary(sgDir)
}

// extractLinuxBinary — validates and safely extracts replay files from replay.zip into sgDir.
// The zip contains the Linux binary ("replay") and its data file ("replay.pck").
func extractLinuxBinary(sgDir string) (string, error) {
	absSgDir, err := filepath.Abs(sgDir)
	if err != nil {
		return "", fmt.Errorf("resolve dir failed: %w", err)
	}
	zipPath := filepath.Join(absSgDir, "replay.zip")
	binPath := filepath.Join(absSgDir, "replay")

	// Already extracted — check both binary and pck exist
	pckPath := filepath.Join(absSgDir, "replay.pck")
	binOK := func() bool { _, e := os.Stat(binPath); return e == nil }()
	pckOK := func() bool { _, e := os.Stat(pckPath); return e == nil }()
	if binOK && pckOK {
		ensureReadableBySGDirUser(absSgDir, binPath, pckPath)
		log.Printf("[REPLAY] already extracted: %s", binPath)
		return binPath, nil
	}

	if _, err := os.Stat(zipPath); err != nil {
		return "", fmt.Errorf("replay.zip not found: %s", zipPath)
	}

	log.Printf("[REPLAY] extracting replay.zip -> %s", absSgDir)

	r, err := zip.OpenReader(zipPath)
	if err != nil {
		return "", fmt.Errorf("zip open failed: %w", err)
	}
	defer r.Close()

	if len(r.File) > maxZipEntries {
		return "", fmt.Errorf("zip contains too many entries (%d > %d)", len(r.File), maxZipEntries)
	}

	var foundBin bool
	var totalWritten int64
	for _, f := range r.File {
		if f.Mode()&os.ModeSymlink != 0 {
			return "", fmt.Errorf("zip symlink entry rejected: %s", f.Name)
		}
		if strings.Contains(f.Name, "..") || strings.ContainsAny(f.Name, "\\\x00") || strings.HasPrefix(f.Name, "/") {
			return "", fmt.Errorf("unsafe zip entry path rejected: %s", f.Name)
		}
		if f.FileInfo().IsDir() {
			continue
		}
		if strings.Contains(f.Name, "/") {
			return "", fmt.Errorf("nested zip path rejected: %s", f.Name)
		}
		name := filepath.Base(f.Name)
		if name == "." || name == ".." || !safeZipBaseNameRe.MatchString(name) {
			return "", fmt.Errorf("invalid zip entry filename: %s", name)
		}
		if !isAllowedReplayZipFile(name) {
			return "", fmt.Errorf("disallowed file type in replay zip: %s", name)
		}
		if f.UncompressedSize64 > uint64(maxZipFileBytes) {
			return "", fmt.Errorf("zip entry too large: %s (%d bytes)", name, f.UncompressedSize64)
		}
		outPath := filepath.Join(absSgDir, name)
		if !strings.HasPrefix(outPath, absSgDir+string(filepath.Separator)) {
			return "", fmt.Errorf("zip path escapes target dir: %s", f.Name)
		}

		// Skip if already exists
		if _, err := os.Stat(outPath); err == nil {
			log.Printf("[REPLAY] already exists, skipping: %s", name)
			perm := os.FileMode(0644)
			if name == "replay" {
				perm = 0755
				foundBin = true
			}
			if err := os.Chmod(outPath, perm); err != nil {
				log.Printf("[REPLAY] chmod %o failed for %s: %v", perm, outPath, err)
			}
			continue
		}

		remaining := maxZipTotalBytes - totalWritten
		if remaining <= 0 {
			return "", fmt.Errorf("zip total extracted size exceeds limit (%d bytes)", maxZipTotalBytes)
		}
		entryLimit := maxZipFileBytes
		if remaining < entryLimit {
			entryLimit = remaining
		}

		rc, err := f.Open()
		if err != nil {
			return "", fmt.Errorf("zip entry open failed (%s): %w", name, err)
		}

		tmpFile, terr := os.CreateTemp(absSgDir, ".extract-*")
		if terr != nil {
			rc.Close()
			return "", fmt.Errorf("create temp file failed (%s): %w", name, terr)
		}
		tmpPath := tmpFile.Name()

		written, copyErr := io.Copy(tmpFile, io.LimitReader(rc, entryLimit+1))
		closeErr := tmpFile.Close()
		rc.Close()

		if copyErr != nil || closeErr != nil {
			_ = os.Remove(tmpPath)
			if copyErr != nil {
				return "", fmt.Errorf("zip read/write failed (%s): %w", name, copyErr)
			}
			return "", fmt.Errorf("temp close failed (%s): %w", name, closeErr)
		}
		if written > entryLimit {
			_ = os.Remove(tmpPath)
			return "", fmt.Errorf("zip entry %s exceeded size budget (%d > %d)", name, written, entryLimit)
		}
		totalWritten += written

		perm := os.FileMode(0644)
		if name == "replay" {
			perm = 0755
			foundBin = true
		}
		if err := os.Chmod(tmpPath, perm); err != nil {
			_ = os.Remove(tmpPath)
			return "", fmt.Errorf("chmod failed (%s): %w", name, err)
		}
		if err := os.Rename(tmpPath, outPath); err != nil {
			_ = os.Remove(tmpPath)
			return "", fmt.Errorf("rename failed (%s): %w", name, err)
		}
		log.Printf("[REPLAY] extracted: %s (%d bytes, perm=%o)", name, written, perm)
	}

	if !foundBin {
		return "", fmt.Errorf("replay binary not found in zip")
	}
	return binPath, nil
}

// godotBinary — finds the replay binary automatically.
// Priority: GODOT_BIN env → servergames/ folder (tries all known names) → PATH
func godotBinary() string {
	if env := os.Getenv("GODOT_BIN"); env != "" {
		// Same relative-path trap as SERVERGAMES_DIR — resolve once so it's
		// independent of the launching process's working directory.
		if abs, err := filepath.Abs(env); err == nil {
			return abs
		}
		return env
	}

	_cachedBinMu.Lock()
	defer _cachedBinMu.Unlock()
	if _cachedBinResolved {
		return _cachedBin
	}
	_cachedBinResolved = true

	sgDir := servergamesDir()

	// Try every known binary name in order — works on both Windows and Linux
	// without caring which OS we are on. .exe is ignored by the kernel on Linux,
	// but os.Stat will find it and exec.Command will fail gracefully.
	// We validate by actually running --version below.
	candidates := []string{
		filepath.Join(sgDir, "replay.exe"), // Windows (Godot export)
		filepath.Join(sgDir, "replay"),     // Linux (extracted or placed manually)
		filepath.Join(sgDir, "godot.exe"),
		filepath.Join(sgDir, "godot"),
	}

	for _, c := range candidates {
		if _, err := os.Stat(c); err != nil {
			continue // file does not exist
		}
		// On Linux, skip .exe files — they can't execute
		if runtime.GOOS != "windows" && strings.HasSuffix(c, ".exe") {
			log.Printf("[REPLAY] skipping .exe on linux: %s", c)
			continue
		}
		// THIS is the branch that actually runs for an already-extracted
		// "replay" binary on every subsequent backend restart (the
		// extractLinuxBinary() path below is only reached the very
		// first time, before "replay"/"replay.pck" exist). Without this
		// re-chmod, files left over from a run before these umask fixes
		// existed would keep their old overly-restrictive permissions
		// forever, breaking the Godot worker on every subsequent start.
		if filepath.Base(c) == "replay" {
			ensureReadableBySGDirUser(sgDir, c, filepath.Join(sgDir, "replay.pck"))
		}
		_cachedBin = c
		log.Printf("[REPLAY] binary found: %s (os=%s)", c, runtime.GOOS)
		return _cachedBin
	}

	// Linux only: try extracting from replay.zip (may contain a linux build)
	if runtime.GOOS != "windows" {
		if path, err := extractLinuxBinary(sgDir); err == nil {
			_cachedBin = path
			log.Printf("[REPLAY] Linux binary extracted from zip: %s", path)
			return _cachedBin
		}
	}

	// Last resort: system PATH
	for _, name := range []string{"godot4", "godot", "Godot"} {
		if path, err := exec.LookPath(name); err == nil {
			_cachedBin = path
			log.Printf("[REPLAY] binary found in PATH: %s", path)
			return _cachedBin
		}
	}

	log.Printf("[REPLAY] headless replay binary not configured (set GODOT_BIN or place binary in servergames/ to enable)")
	return _cachedBin
}

// HealthMonitor — replay binary'inin sagligini izler
type HealthMonitor struct {
	mu          sync.Mutex
	lastCheckOK bool
	lastCheck   time.Time
}

var globalMonitor = &HealthMonitor{}

// StartReplayMonitor — arka planda binary'i duzenli olarak test eder
// call only once (from main or server init)
func StartReplayMonitor() {
	go func() {
		time.Sleep(5 * time.Second)
		globalMonitor.check()
		ticker := time.NewTicker(10 * time.Minute)
		defer ticker.Stop()
		for range ticker.C {
			globalMonitor.check()
		}
	}()
}

func (m *HealthMonitor) check() {
	bin := godotBinary()
	if bin == "" {
		m.mu.Lock()
		m.lastCheckOK = false
		m.lastCheck = time.Now()
		m.mu.Unlock()
		log.Printf("[REPLAY_HEALTH] binary not found")
		return
	}

	// Health check: binary file must exist and be executable.
	// We do NOT run --version because Godot 4 may return non-zero exit codes
	// for --version on some builds, causing false negatives.
	info, err := os.Stat(bin)
	ok := err == nil && !info.IsDir() && info.Size() > 1024*1024 // >1MB = real binary
	m.mu.Lock()
	m.lastCheckOK = ok
	m.lastCheck = time.Now()
	m.mu.Unlock()
	if ok {
		log.Printf("[REPLAY_HEALTH] OK - %s (%d MB)", bin, info.Size()/1024/1024)
	} else {
		log.Printf("[REPLAY_HEALTH] FAIL - %s: %v", bin, err)
	}
}

func (m *HealthMonitor) resetCache() {
	m.mu.Lock()
	defer m.mu.Unlock()
	ResetBinaryCache()
}

// ReplayBinaryStatus — health status for admin
func ReplayBinaryStatus() map[string]interface{} {
	globalMonitor.mu.Lock()
	monitorOK := globalMonitor.lastCheckOK
	t := globalMonitor.lastCheck
	globalMonitor.mu.Unlock()

	bin := godotBinary()

	// If monitor hasn't run yet (first 5 seconds), check directly from file stat
	fileOK := false
	if bin != "" {
		if info, err := os.Stat(bin); err == nil && !info.IsDir() && info.Size() > 1024*1024 {
			fileOK = true
		}
	}

	return map[string]interface{}{
		"binary":     bin,
		"healthy":    monitorOK || fileOK, // true if either check passes
		"last_check": t.Format(time.RFC3339),
		"runtime":    runtime.GOOS,
		"sgdir":      servergamesDir(),
	}
}

// SimulateReplay — simulate replay log with Godot headless and return server score
func SimulateReplay(replayLogB64 string, seed int64, charIdx int, gyroActive bool, timeoutSec int, playerSeedOpt ...int64) (*GodotReplayResult, error) {
	var playerSeed int64
	if len(playerSeedOpt) > 0 {
		playerSeed = playerSeedOpt[0]
	}
	// Semaphore: max N parallel Godot processes — wait for slot, no timeout (queue)
	queuePos := len(replaySem) + 1
	if queuePos > 1 {
		log.Printf("[REPLAY_POOL] waiting in queue position=%d", queuePos)
	}
	replaySem <- struct{}{}        // slot al (dolu ise bekle)
	defer func() { <-replaySem }() // done, release slot

	bin := godotBinary()
	if bin == "" {
		return nil, fmt.Errorf("godot binary not found - servergames/replay.exe (Windows) or servergames/replay.zip (Linux) required")
	}

	tmpDir := os.TempDir()
	nano := time.Now().UnixNano()
	logFile := filepath.Join(tmpDir, fmt.Sprintf("replay_%d.b64", nano))
	outFile := filepath.Join(tmpDir, fmt.Sprintf("replay_result_%d.json", nano))
	// Separate dir for Godot crash logs — Godot writes godot.log here
	crashLogDir := filepath.Join(tmpDir, fmt.Sprintf("godot_crash_%d", nano))
	_ = os.MkdirAll(crashLogDir, 0755)

	defer os.Remove(outFile)
	defer os.RemoveAll(crashLogDir)

	raw, err := base64.StdEncoding.DecodeString(replayLogB64)
	if err != nil {
		return nil, fmt.Errorf("replay log decode error: %w", err)
	}

	// RLE decode: count each byte as that many ticks (0xFF = 3-byte delta marker,
	// 0x03 = boss fire marker, 0x07 = ad-revive marker — all zero-tick control bytes).
	var rleDecodedTicks int
	for i := 0; i < len(raw); {
		b := raw[i]
		if b == 0xFF {
			i += 3
			continue
		}
		if b == 0x03 || b == 0x07 {
			i++
			continue
		}
		cnt := (int(b) >> 2) & 0x3F
		if cnt < 1 { cnt = 1 }
		rleDecodedTicks += cnt
		i++
	}
	log.Printf("[REPLAY_SIM] raw_bytes=%d rle_decoded_ticks=%d seed=%d player_seed=%d", len(raw), rleDecodedTicks, seed, playerSeed)

	// 0644 (not 0600): same reasoning as replay_worker.go's job file — the
	// Godot worker process needs to actually be able to read this file.
	if err := os.WriteFile(logFile, raw, 0644); err != nil {
		return nil, fmt.Errorf("log dosyasi yazilamadi: %w", err)
	}
	// os.WriteFile's perm is masked by the process umask (which often runs
	// with umask 077) — explicit chmod bypasses that entirely.
	if err := os.Chmod(logFile, 0644); err != nil {
		log.Printf("[REPLAY_SIM] chmod 0644 failed for %s: %v", logFile, err)
	}

	// Timeout: fast-sim runs all ticks in one blocking frame (seek_to_tick while loop).
	// Startup + asset load ~3-8s on a real server. 30s is a very safe ceiling.
	// Old 4x frame-based approach needed 300s for a 20-min game; no longer needed.
	if timeoutSec <= 0 {
		timeoutSec = 30
	}

	args := []string{
		"--headless",              // rendering + display fully off (Godot 4 standard)
		"--audio-driver", "Dummy", // skip audio thread init
		// Each process writes to its own user-data-dir — no conflicts
		"--user-data-dir", crashLogDir,
		"--",
		"--server-replay",
		"--seed", strconv.FormatInt(seed, 10),
		"--char", strconv.Itoa(charIdx),
		"--log", logFile,
		"--out", outFile,
		"--player-seed", strconv.FormatInt(playerSeed, 10),
	}
	if gyroActive {
		// gyro-only movement ramp — see Player.gd's set_gyro_control_active
		// doc comment. Read on the Godot side in _run_server_replay()
		// (Main.gd) alongside the other --flags above.
		args = append(args, "--gyro")
	}

	// godotBinary() is commonly a path relative to wherever the Go process
	// itself was launched from, not relative to the binary's own directory —
	// exec.Command with no cmd.Dir inherits Go's cwd for the child too, so
	// Godot starts from the wrong directory and can hang indefinitely
	// instead of running (see identical fix + explanation in
	// replay_worker.go's startProcess()). Resolve to an absolute path and
	// run it from its own directory.
	absBin := bin
	if a, err := filepath.Abs(bin); err == nil {
		absBin = a
	} else {
		log.Printf("[REPLAY_SIM] abs path resolve failed for %s: %v", bin, err)
	}
	cmd := lineBufferedCommand(absBin, args...)
	cmd.Dir = filepath.Dir(absBin)
	cmd.Env = append(os.Environ(),
		"DISPLAY=",                     // prevent X11 connection attempt
		"PULSE_SERVER=",                // prevent PulseAudio connection attempt
		"ALSA_CARD=",                   // prevent ALSA device probe
	)

	var stdoutBuf, stderrBuf strings.Builder
	cmd.Stdout = &stdoutBuf
	cmd.Stderr = &stderrBuf

	done := make(chan error, 1)
	if err := cmd.Start(); err != nil {
		globalMonitor.resetCache()
		return nil, fmt.Errorf("godot start failed: %w", err)
	}
	go func() { done <- cmd.Wait() }()

	simTimer := time.NewTimer(time.Duration(timeoutSec) * time.Second)
	defer simTimer.Stop()

	var waitErr error
	select {
	case waitErr = <-done:
		if waitErr != nil {
			log.Printf("[REPLAY_SIM] godot exit: %v", waitErr)
		}
	case <-simTimer.C:
		_ = cmd.Process.Kill()
		log.Printf("[REPLAY_SIM] TIMEOUT log_file=%s stdout=%q stderr=%q",
			logFile, stdoutBuf.String(), stderrBuf.String())
		return nil, fmt.Errorf("godot replay timeout (%ds)", timeoutSec)
	}

	// stdout/stderr her zaman logla
	stdoutStr := stdoutBuf.String()
	if so := strings.TrimSpace(stdoutStr); so != "" {
		log.Printf("[REPLAY_SIM] godot stdout: %s", so)
	}
	if se := strings.TrimSpace(stderrBuf.String()); se != "" {
		log.Printf("[REPLAY_SIM] godot stderr: %s", se)
	}

	data, err := os.ReadFile(outFile)
	if err != nil {
		// Result file missing — Godot may have crashed after writing stdout
		// Try to recover server_score from [QUEST_RESULT] stdout line
		log.Printf("[REPLAY_SIM] result file missing, keeping log_file for debug: %s (wait_err=%v)",
			logFile, waitErr)
		logCrashDetails(crashLogDir, seed)
		// Attempt stdout recovery
		var recovered GodotReplayResult
		parseQuestResult(stdoutStr, &recovered)
		if recovered.QuestHasResult && recovered.ServerScore > 0 {
			log.Printf("[REPLAY_SIM] stdout_recovery: server_score=%d", recovered.ServerScore)
			os.Remove(logFile)
			return &recovered, nil
		}
		return nil, fmt.Errorf("result file could not be read: %w", err)
	}
	os.Remove(logFile)

	var result GodotReplayResult
	if err := json.Unmarshal(data, &result); err != nil {
		return nil, fmt.Errorf("result JSON parse error: %w (raw: %s)", err, string(data))
	}

	// Parse [QUEST_RESULT] line from Godot stdout
	parseQuestResult(stdoutStr, &result)

	return &result, nil
}

// parseQuestResult scans Godot stdout for a "[QUEST_RESULT] {...}" line
// and fills in the quest counter fields of the result struct.
func parseQuestResult(stdout string, result *GodotReplayResult) {
	const prefix = "[QUEST_RESULT] "
	for _, line := range strings.Split(stdout, "\n") {
		line = strings.TrimSpace(line)
		if !strings.HasPrefix(line, prefix) {
			continue
		}
		jsonPart := line[len(prefix):]
		var qr struct {
			Score         int  `json:"score"`
			Ticks         int  `json:"ticks"`
			Kills         int  `json:"kills"`
			FlyingKills   int  `json:"flying_kills"`
			MosquitoKills int  `json:"mosquito_kills"`
			Platforms     int  `json:"platforms"`
			Coins         int  `json:"coins"`
			GoldenCarrots int  `json:"golden_carrots"`
			Powerups      int  `json:"powerups"`
			TookDamage    bool `json:"took_damage"`
			ItemTypes     int  `json:"item_types"`
			LivesLeft     int  `json:"lives_left"`
			UsedMirror    bool `json:"used_mirror"`
			UsedPowerup   bool `json:"used_powerup"`
			NoCoins       bool `json:"no_coins"`
			EnemyTypes    int  `json:"enemy_types"`
			ComboMax      int  `json:"combo_max"`
			NoHitMax       int  `json:"nohit_max"`
			KillsNoDmg     int  `json:"kills_no_dmg"`
			HighestY       int  `json:"highest_y"`
			BossesDefeated int  `json:"bosses_defeated"`
			ChestsFound    int  `json:"chests_found"`
		}
		if err := json.Unmarshal([]byte(jsonPart), &qr); err != nil {
			log.Printf("[QUEST_RESULT] parse error: %v (raw: %s)", err, jsonPart)
			return
		}
		result.ServerScore         = qr.Score
		if qr.Ticks > 0 {
			result.Ticks = qr.Ticks
		}
		result.QuestKills          = qr.Kills
		result.QuestFlyingKills    = qr.FlyingKills
		result.QuestMosquitoKills  = qr.MosquitoKills
		result.QuestPlatforms      = qr.Platforms
		result.QuestCoins          = qr.Coins
		result.QuestGoldenCarrots  = qr.GoldenCarrots
		result.QuestPowerups       = qr.Powerups
		result.QuestTookDamage     = qr.TookDamage
		result.QuestItemTypes      = qr.ItemTypes
		result.QuestLivesLeft      = qr.LivesLeft
		result.QuestUsedMirror     = qr.UsedMirror
		result.QuestUsedPowerup    = qr.UsedPowerup
		result.QuestNoCoins        = qr.NoCoins
		result.QuestEnemyTypes     = qr.EnemyTypes
		result.QuestComboMax       = qr.ComboMax
		result.QuestNoHitMax       = qr.NoHitMax
		result.QuestKillsNoDmg     = qr.KillsNoDmg
		result.QuestHighestY       = qr.HighestY
		result.QuestBossesDefeated  = qr.BossesDefeated
		result.QuestChestsFound     = qr.ChestsFound
		result.QuestHasResult      = true
		log.Printf("[QUEST_RESULT] kills=%d fly=%d mosq=%d plat=%d coins=%d golden=%d pw=%d dmg=%v itypes=%d lives=%d combo=%d nohit=%d hy=%d bosses=%d chests=%d",
			qr.Kills, qr.FlyingKills, qr.MosquitoKills, qr.Platforms, qr.Coins, qr.GoldenCarrots,
			qr.Powerups, qr.TookDamage, qr.ItemTypes, qr.LivesLeft, qr.ComboMax, qr.NoHitMax, qr.HighestY, qr.BossesDefeated, qr.ChestsFound)
		return
	}
}

// logCrashDetails — scans and logs files written by Godot to its user-data-dir.
// Godot 4 headless typically writes crash / print_error output to
// <user-data-dir>/logs/godot.log or directly to stderr.
func logCrashDetails(crashLogDir string, seed int64) {
	// Possible log paths Godot 4 may write to
	candidates := []string{
		filepath.Join(crashLogDir, "logs", "godot.log"),
		filepath.Join(crashLogDir, "godot.log"),
		filepath.Join(crashLogDir, "logs", "godot_crash.log"),
	}

	found := false
	for _, p := range candidates {
		content, err := os.ReadFile(p)
		if err != nil {
			continue
		}
		found = true
		// Log only last 4KB — crash is usually at the end
		text := string(content)
		if len(text) > 4096 {
			text = "...(truncated)...\n" + text[len(text)-4096:]
		}
		log.Printf("[REPLAY_CRASH] seed=%d godot_log=%s:\n%s", seed, p, text)
	}

	if !found {
		// List directory contents
		entries, err := os.ReadDir(crashLogDir)
		if err != nil {
			log.Printf("[REPLAY_CRASH] seed=%d crashLogDir okunamadi: %v", seed, err)
			return
		}
		var names []string
		for _, e := range entries {
			names = append(names, e.Name())
		}
		log.Printf("[REPLAY_CRASH] seed=%d crashLogDir=%s contents: %v (godot.log not found)", seed, crashLogDir, names)

		// Alt dizinlere de bak
		_ = filepath.Walk(crashLogDir, func(path string, info os.FileInfo, err error) error {
			if err != nil || info.IsDir() {
				return nil
			}
			if strings.HasSuffix(path, ".log") || strings.HasSuffix(path, ".txt") {
				content, rerr := os.ReadFile(path)
				if rerr == nil && len(content) > 0 {
					text := string(content)
					if len(text) > 4096 {
						text = "...(truncated)...\n" + text[len(text)-4096:]
					}
					log.Printf("[REPLAY_CRASH] seession log: %s\n%s", path, text)
				}
			}
			return nil
		})
	}
}

// SummaryLine — returns replay sim result as a single log line
func SummaryLine(result *GodotReplayResult, clientScore int) string {
	if result == nil {
		return "result=nil"
	}
	return fmt.Sprintf("server_score=%d client_score=%d ticks=%d err=%q",
		result.ServerScore, clientScore, result.Ticks, result.Error)
}

// checkpointEntry — one decoded entry from a client or server "ckpt" array.
// Loosely typed (map, not a strict struct) on purpose: this is best-effort
// diagnostic logging bolted onto the live scoring path, and it must never be
// able to crash or block a real submission just because a field is missing,
// a client is on an older version that doesn't send checkpoints at all, or a
// future format change adds/removes a key. Any parse problem is logged and
// swallowed, never propagated.
type checkpointEntry = map[string]interface{}

// CheckpointDivergence is LogCheckpointDivergence's finding, in a form
// suitable for folding straight into a FailedReplayEntry's Extra map — see
// that function's doc comment for why this exists (it used to ONLY log.Printf
// this, which meant diagnosing a real occurrence required manually
// correlating an archived entry's session ID against raw server logs that
// may have already rotated out).
type CheckpointDivergence struct {
	// FirstDivergeTick is -1 if no divergence was found among the checked
	// (matching) checkpoints — see Note for why (no data, no overlap, or a
	// genuine full agreement where any real divergence must have happened
	// strictly BETWEEN two sampled checkpoints).
	FirstDivergeTick   int64  `json:"first_diverge_tick"`
	FirstDivergeDetail string `json:"first_diverge_detail,omitempty"`
	MatchedCheckpoints int    `json:"matched_checkpoints"`
	ClientCheckpoints  int    `json:"client_checkpoints"`
	ServerCheckpoints  int    `json:"server_checkpoints"`
	// Note explains what FirstDivergeTick==-1 means in this specific case
	// ("no checkpoint data at all", "no overlapping ticks", or "all matching
	// checkpoints agree") — left empty when a real divergence WAS found,
	// since FirstDivergeDetail already explains that case.
	Note string `json:"note,omitempty"`
}

// LogCheckpointDivergence — best-effort forensic diff between the client's
// own recorded checkpoint log and the server replay's checkpoint log for an
// ALREADY-FLAGGED session. Finds the first tick where they disagree on
// score/position/velocity/rng-state, logs it prominently, AND returns it so
// the caller can attach it to the archived failed-replay entry — so a rare
// client-vs-server desync (whether that's a genuine WASM-vs-native float/libm
// difference, a rare simulate_tick() edge case, or a recording/encoding bug)
// leaves an actual, queryable diagnostic trail instead of just the aggregate
// score-diff percentage from ParseFlagReason and a log line that may have
// already rotated out of the server's log retention by the time anyone looks.
//
// This function must NEVER be able to affect the flagging decision, crash
// the calling goroutine, or block — it only reads already-computed data,
// prints a log line, and returns a plain data struct (nil on any parse
// failure/panic). Wrapped in recover() as an extra safety net since it runs
// inline in the live /submit verification path.
func LogCheckpointDivergence(sessionID string, clientCkptRaw json.RawMessage, result *GodotReplayResult) (div *CheckpointDivergence) {
	defer func() {
		if r := recover(); r != nil {
			log.Printf("[CKPT_DIFF] session=%s recovered panic: %v", sessionID, r)
			div = nil
		}
	}()

	if len(clientCkptRaw) == 0 || result == nil || len(result.Checkpoints) == 0 {
		log.Printf("[CKPT_DIFF] session=%s no checkpoints to compare (client=%d bytes, server=%d bytes) — likely an old client build or a very short run",
			sessionID, len(clientCkptRaw), len(result.GetCheckpointsRaw()))
		return &CheckpointDivergence{
			FirstDivergeTick: -1,
			Note:             "no checkpoint data (old client build or very short run)",
		}
	}

	var clientCkpt, serverCkpt []checkpointEntry
	if err := json.Unmarshal(clientCkptRaw, &clientCkpt); err != nil {
		log.Printf("[CKPT_DIFF] session=%s client checkpoint parse error: %v", sessionID, err)
		return &CheckpointDivergence{FirstDivergeTick: -1, Note: "client checkpoint parse error: " + err.Error()}
	}
	if err := json.Unmarshal(result.Checkpoints, &serverCkpt); err != nil {
		log.Printf("[CKPT_DIFF] session=%s server checkpoint parse error: %v", sessionID, err)
		return &CheckpointDivergence{FirstDivergeTick: -1, Note: "server checkpoint parse error: " + err.Error()}
	}

	// Index server checkpoints by tick for O(1) lookup regardless of ordering.
	serverByTick := make(map[int64]checkpointEntry, len(serverCkpt))
	for _, e := range serverCkpt {
		if t, ok := ckptInt(e["t"]); ok {
			serverByTick[t] = e
		}
	}

	firstDivergeTick := int64(-1)
	var firstDivergeDetail string
	matched := 0
	for _, ce := range clientCkpt {
		t, ok := ckptInt(ce["t"])
		if !ok {
			continue
		}
		se, found := serverByTick[t]
		if !found {
			continue // client outran the server's decoded log or vice versa — not itself a divergence
		}
		matched++
		if diff := ckptFieldDiff(ce, se); diff != "" {
			firstDivergeTick = t
			firstDivergeDetail = diff
			break
		}
	}

	result_ := &CheckpointDivergence{
		FirstDivergeTick:   firstDivergeTick,
		FirstDivergeDetail: firstDivergeDetail,
		MatchedCheckpoints: matched,
		ClientCheckpoints:  len(clientCkpt),
		ServerCheckpoints:  len(serverCkpt),
	}

	if firstDivergeTick >= 0 {
		log.Printf("[CKPT_DIFF] session=%s FIRST DIVERGENCE at tick=%d: %s (checked %d/%d matching checkpoints)",
			sessionID, firstDivergeTick, firstDivergeDetail, matched, len(clientCkpt))
	} else if matched == 0 {
		log.Printf("[CKPT_DIFF] session=%s no overlapping checkpoint ticks between client(%d) and server(%d) — cannot compare",
			sessionID, len(clientCkpt), len(serverCkpt))
		result_.Note = "no overlapping checkpoint ticks between client and server logs"
	} else {
		log.Printf("[CKPT_DIFF] session=%s all %d matching checkpoints agree — divergence (if real) happened between checkpoints, not caught by the %d-tick sampling interval",
			sessionID, matched, matched)
		result_.Note = "all matching checkpoints agree — any real divergence happened strictly between two sampled checkpoints"
	}
	return result_
}

// GetCheckpointsRaw — nil-safe accessor, used only for the byte-length log above.
func (r *GodotReplayResult) GetCheckpointsRaw() json.RawMessage {
	if r == nil {
		return nil
	}
	return r.Checkpoints
}

// ckptInt — best-effort numeric extraction; JSON numbers decode as float64
// via interface{}, so this normalizes that (and tolerates a stringified int).
func ckptInt(v interface{}) (int64, bool) {
	switch n := v.(type) {
	case float64:
		return int64(n), true
	case string:
		iv, err := strconv.ParseInt(n, 10, 64)
		return iv, err == nil
	default:
		return 0, false
	}
}

// ckptFieldDiff — compares the gameplay-relevant fields of two checkpoint
// entries (score, position, velocity, rng state). rng ("rng") is compared as
// a string since it's a full 64-bit value sent as a string to avoid float64
// precision loss; the rest are compared as integers. Returns "" if they agree.
func ckptFieldDiff(a, b checkpointEntry) string {
	for _, field := range []string{"s", "x", "y", "vy"} {
		av, aok := ckptInt(a[field])
		bv, bok := ckptInt(b[field])
		if aok && bok && av != bv {
			return fmt.Sprintf("field=%s client=%d server=%d", field, av, bv)
		}
	}
	as, aok := a["rng"].(string)
	bs, bok := b["rng"].(string)
	if aok && bok && as != bs {
		return fmt.Sprintf("field=rng client=%s server=%s", as, bs)
	}
	return ""
}

// ParseFlagReason — compares client and server score; flags if outside tolerance.
// tolerance: 0.05 = 5% (accounts for rounding vs physics differences)
func ParseFlagReason(clientScore, serverScore int, tolerance float64) (flagged bool, reason string) {
	if serverScore == 0 && clientScore == 0 {
		return false, ""
	}
	if serverScore <= 0 {
		return true, fmt.Sprintf("sim_zero:client=%d,server=%d", clientScore, serverScore)
	}
	diff := math.Abs(float64(clientScore-serverScore) / float64(serverScore))
	if diff > tolerance {
		return true, fmt.Sprintf("score_mismatch:client=%d,server=%d,diff=%.2f%%",
			clientScore, serverScore, diff*100)
	}
	return false, ""
}