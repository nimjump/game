package game

// Persistent Godot worker pool — dosya-polling mimarisi
//
// Mimari:
//   Go  → /tmp/wrk_job_<wid>_<nano>.json  yazar
//   Godot → dosyayı okur, siler, replay simüle eder
//   Godot → /tmp/wrk_result_<nano>.json   yazar
//   Go  → sonuç dosyasını polling ile okur
//
// Her worker = bir kalıcı Godot headless process.
// Crash → otomatik restart (2s bekleme).
// 500 iş → sağlıklı restart (memory leak önlemi).
// 24 saatte bir → tüm worker'ları sırayla restart.
//
// ── FIX (2026-06-30): "result timeout" zincirleme hatası ──────────────────────
//
// ESKİ DAVRANIŞ (bug):
//   SimulateReplayFast çağıranı 60s sonra pes ediyordu, ama worker'ın
//   processJobs/runJob döngüsü işi GÖRMEZDEN GELMİYORDU — worker hâlâ
//   90 saniyeye kadar o "terk edilmiş" (orphan) job ile meşgul kalıyordu.
//   Bu sırada retry mekanizması YENİ bir job kuyruğa atıyordu, ama worker
//   meşgul olduğu için o da bekliyordu. Tek worker varsa (varsayılan!) bu
//   3-4 dakikalık zincirleme tıkanmaya yol açıyordu — loglarda görülen tam
//   olarak buydu (attempt 1 → 60s bekle → worker hâlâ eski job'da →
//   attempt 2 → worker restart olunca yeni job alır → tekrar 60s → ...).
//
// YENİ DAVRANIŞ (fix):
//   1. Her job'a submittedAt + bir "cancelled" flag eklendi. Caller
//      timeout'ta pes ettiğinde flag set edilir.
//   2. processJobs, kuyruktan bir job çekince ÖNCE flag'e bakar — eğer
//      caller zaten pes etmişse (kuyrukta timeoutSec'ten uzun bekleyen
//      job), worker o işi hiç Godot'a yazmadan atlar → worker anında boşa
//      çıkar, sıradaki gerçek job'a geçer.
//   3. runJob artık sabit 90s değil, job'un KENDİ timeout'una göre bir
//      deadline kullanır (submittedAt + timeoutSec + küçük tampon). Yani
//      caller 60s'de pes ediyorsa, worker da ~65s'de pes eder — 90s'lik
//      fazladan orphan bekleme süresi ortadan kalkar.
//   4. Her aşamada (queue wait, exec time, deadline) detaylı log basılır,
//      böylece "Godot mu yavaş, yoksa kuyrukta mı bekliyor" net ayrılır.
//   5. Varsayılan worker sayısı 1'den 2'ye çıkarıldı — tek worker, tek bir
//      yavaş job'un TÜM oyuncuları kilitlemesi anlamına geliyordu.

import (
	"bufio"
	"crypto/rand"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"sync"
	"sync/atomic"
	"time"
)

var errGodotBinaryNotFound = errors.New("godot binary not found")

// ── Tipler ────────────────────────────────────────────────────────────────────

type workerJob struct {
	Seed       string `json:"seed"`        // string — int64 > 2^53, JSON float64 precision loss olur
	Char       int    `json:"char"`
	GyroActive bool   `json:"gyro_active"` // gyro-only movement ramp — see Player.gd's set_gyro_control_active doc comment
	PlayerSeed string `json:"player_seed"` // string — aynı sebep
	Log        string `json:"log"`         // hex-encoded raw replay bytes
	Out        string `json:"out"`         // result JSON path (written by Godot)
}

type godotWorker struct {
	mu       sync.Mutex
	cmd      *exec.Cmd
	doneCh   chan struct{}
	crashDir string
	id       int
	alive    bool
	jobs     int
	born     time.Time
	lastJob  time.Time
}

type workerPool struct {
	mu             sync.Mutex
	workers        []*godotWorker
	jobCh          chan workerPoolJob
	size           int
	jobDir         string // dir for job/result files
	workersStarted bool
	wakeCh         chan struct{}
	idleTimeout    time.Duration

	// Optional test hooks; nil in production (defaults to startProcess/runJob/killWorker).
	startFn  func(w *godotWorker) error
	runJobFn func(w *godotWorker, jobMsg workerPoolJob, jobNum int) (*GodotReplayResult, error)
	stopFn   func(w *godotWorker)
}

type workerPoolJob struct {
	job         workerJob
	result      chan workerPoolResult
	jobID       string        // kısa trace ID — loglarda job'u takip etmek için
	submittedAt time.Time     // kuyruğa eklendiği an
	timeoutSec  int           // caller'ın bekleyeceği max süre
	cancelled   *atomic.Bool  // caller pes ettiğinde true olur
}

type workerPoolResult struct {
	result *GodotReplayResult
	err    error
}

// ── Singleton pool ─────────────────────────────────────────────────────────────

var (
	_pool     *workerPool
	_poolOnce sync.Once
)

// jobDirFromEnv — REPLAY_JOB_DIR env override for the worker job/result file
// directory. Falls back to os.TempDir() if unset or if the dir can't be created.
//
// FIX: if REPLAY_JOB_DIR is set to a RELATIVE path (e.g. "data/replay-jobs"
// in .env), this used to hand that relative string straight to the Godot
// child via the WORKER_JOB_DIR env var. This Go process resolves that
// relative path against ITS OWN cwd (wherever `go run .` / the binary was
// started from, e.g. backend/) when creating the directory — but Godot, for
// a self-contained export with an adjacent .pck, chdir()s into ITS OWN
// binary's directory (e.g. backend/replay-verifier/) as part of resolving
// its resource path, and THEN looks up WORKER_JOB_DIR relative to THAT
// different cwd. The two processes end up resolving the exact same
// relative string to two DIFFERENT absolute paths — Godot polls a
// directory that never exists, ENOENT-loops forever, and never prints
// "[WORKER#N] READY", which is exactly the long-standing "worker READY
// timeout" mystery (confirmed via strace: repeated
// chdir(".../replay-verifier/data/replay-jobs") = -1 ENOENT). Resolving to
// an absolute path here means the same string means the same location
// regardless of which directory either process's cwd happens to be.
func jobDirFromEnv() string {
	dir := os.Getenv("REPLAY_JOB_DIR")
	if dir == "" {
		return os.TempDir()
	}
	if abs, err := filepath.Abs(dir); err == nil {
		dir = abs
	} else {
		log.Printf("[WORKER_POOL] REPLAY_JOB_DIR abs path resolve failed (%s): %v — using as-is", dir, err)
	}

	// Find the deepest already-existing ancestor BEFORE creating anything —
	// this tells us exactly which directory levels MkdirAll below is about
	// to create fresh, so we know which ones are safe/necessary to re-chmod
	// afterward (see loop below) without ever touching a pre-existing
	// directory (like /root itself) that the operator manages themselves.
	existingBase := dir
	for {
		if _, err := os.Stat(existingBase); err == nil {
			break // found the deepest dir that already exists
		}
		parent := filepath.Dir(existingBase)
		if parent == existingBase {
			break // hit filesystem root without finding anything — bail
		}
		existingBase = parent
	}

	if err := os.MkdirAll(dir, 0755); err != nil {
		log.Printf("[WORKER_POOL] REPLAY_JOB_DIR mkdir failed (%s): %v — falling back to os.TempDir()", dir, err)
		return os.TempDir()
	}

	// os.MkdirAll's perm is masked by the process umask, which can silently
	// leave newly-created intermediate directories (e.g. ".../data" here,
	// NOT just the final ".../replay-jobs" leaf) more restrictive than
	// requested. Walk every level THIS call actually created (stopping at
	// existingBase, found above — never touching anything that already
	// existed before this call) and force each one to 0755 explicitly,
	// bypassing umask entirely (os.Chmod always sets the exact bits given).
	for p := dir; p != existingBase && p != "" && p != "."; p = filepath.Dir(p) {
		if err := os.Chmod(p, 0755); err != nil {
			log.Printf("[WORKER_POOL] chmod 0755 failed for %s: %v", p, err)
		}
	}

	return dir
}

func workerCount() int {
	if env := os.Getenv("REPLAY_WORKERS"); env != "" {
		var n int
		if _, err := fmt.Sscan(env, &n); err == nil && n > 0 && n <= 20 {
			return n
		}
	}
	// FIX: varsayılan 1 → 2. Tek worker, tek bir yavaş/sorunlu job geldiğinde
	// arkasındaki TÜM oyuncuların replay'ini kilitliyordu. 2 worker, bir job
	// takılsa bile diğer worker'ın işlemeye devam etmesini sağlar.
	return 2
}

const defaultReplayWorkerIdleSec = 60

// replayWorkerIdleTimeout returns how long an idle Godot worker stays warm
// after completing its last job before gracefully shutting down to free RAM.
// Controlled by REPLAY_WORKER_IDLE_SEC (default 60s; <= 0 disables idle shutdown).
func replayWorkerIdleTimeout() time.Duration {
	if env := os.Getenv("REPLAY_WORKER_IDLE_SEC"); env != "" {
		if sec, err := strconv.Atoi(env); err == nil {
			if sec <= 0 {
				return 0
			}
			return time.Duration(sec) * time.Second
		}
	}
	return defaultReplayWorkerIdleSec * time.Second
}

func newWorkerPool(size int, jobDir string, idleTimeout time.Duration) *workerPool {
	p := &workerPool{
		size:        size,
		jobCh:       make(chan workerPoolJob, size*8),
		jobDir:      jobDir,
		wakeCh:      make(chan struct{}),
		idleTimeout: idleTimeout,
	}
	p.workers = make([]*godotWorker, size)
	for i := 0; i < size; i++ {
		p.workers[i] = &godotWorker{id: i + 1}
	}
	return p
}

func (p *workerPool) startWorkersLocked() {
	if p.workersStarted {
		return
	}
	p.workersStarted = true
	for _, w := range p.workers {
		go p.runWorker(w)
	}
	go p.dailyRestart()
}

func (p *workerPool) waitForWake() {
	p.mu.Lock()
	ch := p.wakeCh
	p.mu.Unlock()
	<-ch
}

func (p *workerPool) wakeWorkersLocked() {
	if p.wakeCh != nil {
		close(p.wakeCh)
	}
	p.wakeCh = make(chan struct{})
}

// GetWorkerPool — singleton, ilk çağrıda başlatılır (lazy-start: Godot process
// ilk replay job gelene kadar başlatılmaz, idle_timeout sonrası kapatılır).
func GetWorkerPool() *workerPool {
	_poolOnce.Do(func() {
		jobDir := jobDirFromEnv()
		size := workerCount()
		idleTimeout := replayWorkerIdleTimeout()
		p := newWorkerPool(size, jobDir, idleTimeout)
		if godotBinary() != "" {
			p.mu.Lock()
			p.startWorkersLocked()
			p.mu.Unlock()
			log.Printf("[WORKER_POOL] lazy pool ready size=%d idle_timeout=%s job_dir=%s (Godot spawns on demand)",
				size, idleTimeout, jobDir)
		} else {
			log.Printf("[WORKER_POOL] standby size=%d job_dir=%s — headless godot binary not configured", size, jobDir)
		}
		_pool = p
	})
	return _pool
}

// ── Public API ─────────────────────────────────────────────────────────────────

// jobIDCounter — trace ID üretmek için basit atomik sayaç (nano time çakışmasın diye)
var jobIDCounter int64

func nextJobID(seed int64) string {
	n := atomic.AddInt64(&jobIDCounter, 1)
	return fmt.Sprintf("j%d_seed%d", n, seed%100000)
}

// SimulateReplayFast — persistent worker pool kullanır, SimulateReplay ile aynı imza
func SimulateReplayFast(replayLogB64 string, seed int64, charIdx int, gyroActive bool, timeoutSec int, playerSeedOpt ...int64) (*GodotReplayResult, error) {
	if godotBinary() == "" {
		return nil, errGodotBinaryNotFound
	}
	var playerSeed int64
	if len(playerSeedOpt) > 0 {
		playerSeed = playerSeedOpt[0]
	}

	raw, err := base64.StdEncoding.DecodeString(replayLogB64)
	if err != nil {
		return nil, fmt.Errorf("replay log decode: %w", err)
	}

	pool := GetWorkerPool()
	jobID := nextJobID(seed)
	var rb [4]byte
	_, _ = rand.Read(rb[:])
	outFile := filepath.Join(pool.jobDir, fmt.Sprintf("wrk_result_%s_%s.json", jobID, hex.EncodeToString(rb[:])))

	job := workerJob{
		Seed:       fmt.Sprintf("%d", seed),
		Char:       charIdx,
		GyroActive: gyroActive,
		PlayerSeed: fmt.Sprintf("%d", playerSeed),
		Log:        hex.EncodeToString(raw),
		Out:        outFile,
	}

	if timeoutSec <= 0 {
		timeoutSec = 60
	}

	cancelled := &atomic.Bool{}
	submittedAt := time.Now()

	resultCh := make(chan workerPoolResult, 1)
	poolJob := workerPoolJob{
		job:         job,
		result:      resultCh,
		jobID:       jobID,
		submittedAt: submittedAt,
		timeoutSec:  timeoutSec,
		cancelled:   cancelled,
	}

	qLenBefore := len(pool.jobCh)
	log.Printf("[REPLAY_JOB] %s queued seed=%d char=%d timeout=%ds queue_len_before=%d",
		jobID, seed, charIdx, timeoutSec, qLenBefore)

	pool.jobCh <- poolJob

	timeoutTimer := time.NewTimer(time.Duration(timeoutSec) * time.Second)
	defer timeoutTimer.Stop()

	select {
	case res := <-resultCh:
		waited := time.Since(submittedAt)
		if res.err != nil {
			log.Printf("[REPLAY_JOB] %s FAILED after %.1fs: %v", jobID, waited.Seconds(), res.err)
		} else {
			log.Printf("[REPLAY_JOB] %s OK after %.1fs score=%d", jobID, waited.Seconds(), res.result.ServerScore)
		}
		return res.result, res.err
	case <-timeoutTimer.C:
		// FIX: caller pes ediyor — cancelled flag'i set et ki processJobs/runJob
		// bu işi hâlâ kuyrukta veya çalışıyorsa erkenden terk edebilsin.
		cancelled.Store(true)
		os.Remove(outFile)
		log.Printf("[REPLAY_JOB] %s CALLER TIMEOUT after %ds — marking cancelled (queue_len_now=%d)",
			jobID, timeoutSec, len(pool.jobCh))
		return nil, fmt.Errorf("worker pool timeout (%ds) seed=%d job=%s", timeoutSec, seed, jobID)
	}
}

// SimulateReplayWithRetry — worker bizim hatamızdan fail edebilir (crash, restart, timeout).
// Max 3 deneme (ilk + 2 retry). Hepsi başarısız olursa nil döner → caller StateReplayFailed yazar.
// Backoff: 3s → 6s
func SimulateReplayWithRetry(sessionID, replayLogB64 string, seed int64, charIdx int, gyroActive bool, playerSeed int64, ticks int) *GodotReplayResult {
	sid8 := sessionID
	if len(sid8) > 8 {
		sid8 = sid8[:8]
	}

	timeoutSec := ReplayTimeoutSec(ticks)
	const maxAttempts = 3
	backoff := []time.Duration{3 * time.Second, 6 * time.Second}

	var lastErr error
	for attempt := 1; attempt <= maxAttempts; attempt++ {
		attemptStart := time.Now()
		result, err := SimulateReplayFast(replayLogB64, seed, charIdx, gyroActive, timeoutSec, playerSeed)
		if err == nil {
			if attempt > 1 {
				log.Printf("[REPLAY_RETRY] success session=%s attempt=%d elapsed=%.1fs",
					sid8, attempt, time.Since(attemptStart).Seconds())
			}
			return result
		}
		lastErr = err
		if attempt < maxAttempts {
			wait := backoff[attempt-1]
			log.Printf("[REPLAY_RETRY] attempt=%d/%d session=%s err=%v — retry in %s (pool_status: queue_len=%d timeout=%ds ticks=%d)",
				attempt, maxAttempts, sid8, err, wait, len(GetWorkerPool().jobCh), timeoutSec, ticks)
			time.Sleep(wait)
		}
	}
	log.Printf("[REPLAY_RETRY] FAILED after %d attempts session=%s last_err=%v timeout=%ds ticks=%d", maxAttempts, sid8, lastErr, timeoutSec, ticks)
	return nil
}

// ReplayTimeoutSec — uzun replay'ler için dinamik süre (60s sabit timeout worker'ı erken kesiyordu).
func ReplayTimeoutSec(ticks int) int {
	sec := 45 + ticks/15
	if sec < 90 {
		sec = 90
	}
	if sec > 600 {
		sec = 600
	}
	return sec
}

// WorkerPoolStatus — admin/debug için pool durumu
func WorkerPoolStatus() map[string]interface{} {
	p := GetWorkerPool()
	p.mu.Lock()
	defer p.mu.Unlock()

	workers := make([]map[string]interface{}, len(p.workers))
	for i, w := range p.workers {
		w.mu.Lock()
		workers[i] = map[string]interface{}{
			"id":       w.id,
			"alive":    w.alive,
			"jobs":     w.jobs,
			"born":     w.born.Format(time.RFC3339),
			"last_job": w.lastJob.Format(time.RFC3339),
		}
		w.mu.Unlock()
	}
	return map[string]interface{}{
		"size":             p.size,
		"queue_len":        len(p.jobCh),
		"queue_cap":        cap(p.jobCh),
		"lazy":             true,
		"idle_timeout_sec": int(p.idleTimeout.Seconds()),
		"workers":          workers,
	}
}

// ── Worker lifecycle ───────────────────────────────────────────────────────────

func (p *workerPool) startWorkerProcess(w *godotWorker) error {
	if p.startFn != nil {
		return p.startFn(w)
	}
	return p.startProcess(w)
}

func (p *workerPool) execWorkerJob(w *godotWorker, jobMsg workerPoolJob, jobNum int) (*GodotReplayResult, error) {
	if p.runJobFn != nil {
		return p.runJobFn(w, jobMsg, jobNum)
	}
	return p.runJob(w, jobMsg, jobNum)
}

func (p *workerPool) stopWorkerProcess(w *godotWorker) {
	if p.stopFn != nil {
		p.stopFn(w)
		return
	}
	p.killWorker(w)
}

// nextValidJob blocks waiting for a non-cancelled, non-stale job from jobCh.
// Returns (zero, false) if jobCh is closed.
func (p *workerPool) nextValidJob(w *godotWorker) (workerPoolJob, bool) {
	for jobMsg := range p.jobCh {
		queueWait := time.Since(jobMsg.submittedAt)
		if jobMsg.cancelled != nil && jobMsg.cancelled.Load() {
			log.Printf("[WORKER#%d] %s SKIPPED (lazy standby) — caller already gave up (queue_wait=%.1fs)",
				w.id, jobMsg.jobID, queueWait.Seconds())
			continue
		}
		if jobMsg.timeoutSec > 0 && queueWait > time.Duration(jobMsg.timeoutSec)*time.Second {
			log.Printf("[WORKER#%d] %s SKIPPED (lazy standby) — queue_wait=%.1fs exceeded caller timeout=%ds (stale job)",
				w.id, jobMsg.jobID, queueWait.Seconds(), jobMsg.timeoutSec)
			continue
		}
		return jobMsg, true
	}
	return workerPoolJob{}, false
}

// runWorker — lazy-start + idle-shutdown lifecycle for each worker goroutine:
// waits for an actual replay job before spawning Godot, keeps the process warm
// while jobs arrive, and gracefully stops it after idleTimeout so idle RAM stays minimal.
func (p *workerPool) runWorker(w *godotWorker) {
	for {
		firstJob, ok := p.nextValidJob(w)
		if !ok {
			return
		}

		if err := p.startWorkerProcess(w); err != nil {
			if errors.Is(err, errGodotBinaryNotFound) {
				select {
				case firstJob.result <- workerPoolResult{err: err}:
				default:
				}
				p.waitForWake()
				continue
			}
			log.Printf("[WORKER#%d] lazy start failed: %v", w.id, err)
			select {
			case firstJob.result <- workerPoolResult{err: err}:
			default:
			}
			time.Sleep(2 * time.Second)
			continue
		}

		idleStopped := p.processJobs(w, firstJob)

		w.mu.Lock()
		jobsDone := w.jobs
		oldCrashDir := w.crashDir
		w.crashDir = ""
		w.cmd = nil
		w.doneCh = nil
		w.jobs = 0
		w.alive = false
		w.mu.Unlock()
		if oldCrashDir != "" {
			_ = os.RemoveAll(oldCrashDir)
		}
		if idleStopped {
			log.Printf("[WORKER#%d] idle timeout (%s) after %d jobs — stopped Godot, back to lazy standby",
				w.id, p.idleTimeout, jobsDone)
		} else {
			log.Printf("[WORKER#%d] exited after %d jobs — back to lazy standby", w.id, jobsDone)
			time.Sleep(1 * time.Second)
		}
	}
}

// startProcess — Godot'u başlatır, stdout'tan "[WORKER#N] READY" bekler
func (p *workerPool) startProcess(w *godotWorker) error {
	bin := godotBinary()
	if bin == "" {
		return errGodotBinaryNotFound
	}

	crashDir := filepath.Join(os.TempDir(), fmt.Sprintf("godot_wkr_%d_%d", w.id, time.Now().UnixNano()))
	_ = os.MkdirAll(crashDir, 0755)
	cleanupCrashDir := true
	defer func() {
		if cleanupCrashDir {
			_ = os.RemoveAll(crashDir)
		}
	}()

	wid := fmt.Sprintf("%d", w.id)
	// godotBinary() commonly returns a path relative to wherever the Go
	// process itself was launched from (e.g. "replay-verifier/replay" when
	// started via `go run .` from backend/), NOT relative to the binary's
	// own directory. exec.Command with no cmd.Dir set inherits Go's cwd for
	// the child process too — so Godot ends up starting from backend/
	// instead of backend/replay-verifier/. Manually running "./replay"
	// after cd-ing into replay-verifier/ works instantly; spawned this way
	// it hangs forever and never prints READY. Resolve to an absolute path
	// and explicitly run it from its own directory so the two match.
	absBin := bin
	if a, err := filepath.Abs(bin); err == nil {
		absBin = a
	} else {
		log.Printf("[WORKER#%d] abs path resolve failed for %s: %v", w.id, bin, err)
	}
	cmd := lineBufferedCommand(absBin,
		"--headless",
		"--audio-driver", "Dummy",
		"--user-data-dir", crashDir,
		"--", "--server-worker",
	)
	cmd.Dir = filepath.Dir(absBin)
	cmd.Env = append(os.Environ(),
		"WORKER_JOB_DIR="+p.jobDir,
		"WORKER_ID="+wid,
		"DISPLAY=",
		"PULSE_SERVER=",
	)

	// stdout → pipe; okuma goroutine'i READY satırını arar, geri kalanını loglar
	pr, pw := io.Pipe()
	cmd.Stdout = pw
	cmd.Stderr = os.Stderr

	if err := cmd.Start(); err != nil {
		pw.Close()
		return fmt.Errorf("cmd.Start: %w", err)
	}

	// process bitince alive=false yap, yazma ucunu kapat → scanner EOF görür, doneCh kapanır
	doneCh := make(chan struct{})
	go func() {
		cmd.Wait()
		w.mu.Lock()
		w.alive = false
		w.mu.Unlock()
		pw.Close()
		close(doneCh)
	}()

	w.mu.Lock()
	w.cmd = cmd
	w.doneCh = doneCh
	w.born = time.Now()
	w.alive = false
	w.mu.Unlock()

	readyCh := make(chan bool, 1)
	readyLine := fmt.Sprintf("[WORKER#%s] READY", wid)
	go func() {
		scanner := bufio.NewScanner(pr)
		for scanner.Scan() {
			line := scanner.Text()
			log.Printf("[WORKER#%d] %s", w.id, line)
			if line == readyLine {
				readyCh <- true
				// Kalan satırları loglamaya devam et
				for scanner.Scan() {
					log.Printf("[WORKER#%d] %s", w.id, scanner.Text())
				}
				return
			}
		}
		readyCh <- false
	}()

	readyTimer := time.NewTimer(30 * time.Second)
	defer readyTimer.Stop()

	select {
	case ok := <-readyCh:
		if !ok {
			cmd.Process.Kill()
			return fmt.Errorf("worker did not send READY")
		}
	case <-readyTimer.C:
		cmd.Process.Kill()
		return fmt.Errorf("worker READY timeout")
	}

	w.mu.Lock()
	w.crashDir = crashDir
	w.alive = true
	w.mu.Unlock()
	cleanupCrashDir = false
	log.Printf("[WORKER#%d] ready (pid=%d)", w.id, cmd.Process.Pid)
	return nil
}

// processJobs — handles the initial job that woke the worker, then stays warm
// processing subsequent jobs until idleTimeout elapses, an error occurs, or
// the 500-job ceiling is reached. Returns true if stopped due to idle timeout.
func (p *workerPool) processJobs(w *godotWorker, firstJob workerPoolJob) bool {
	var idleTimer *time.Timer
	var idleCh <-chan time.Time
	if p.idleTimeout > 0 {
		idleTimer = time.NewTimer(p.idleTimeout)
		defer idleTimer.Stop()
		idleCh = idleTimer.C
	}

	resetIdle := func() {
		if idleTimer == nil {
			return
		}
		if !idleTimer.Stop() {
			select {
			case <-idleTimer.C:
			default:
			}
		}
		idleTimer.Reset(p.idleTimeout)
	}

	haveJob := true
	jobMsg := firstJob

	for {
		if !haveJob {
			select {
			case next, ok := <-p.jobCh:
				if !ok {
					p.stopWorkerProcess(w)
					return false
				}
				jobMsg = next
			case <-idleCh:
				p.stopWorkerProcess(w)
				return true
			}
		}
		haveJob = false

		// ── FIX: caller zaten pes etmiş mi? ──────────────────────────────────
		queueWait := time.Since(jobMsg.submittedAt)
		if jobMsg.cancelled != nil && jobMsg.cancelled.Load() {
			log.Printf("[WORKER#%d] %s SKIPPED — caller already gave up (queue_wait=%.1fs)",
				w.id, jobMsg.jobID, queueWait.Seconds())
			resetIdle()
			continue
		}
		if jobMsg.timeoutSec > 0 && queueWait > time.Duration(jobMsg.timeoutSec)*time.Second {
			log.Printf("[WORKER#%d] %s SKIPPED — queue_wait=%.1fs exceeded caller timeout=%ds (stale job)",
				w.id, jobMsg.jobID, queueWait.Seconds(), jobMsg.timeoutSec)
			resetIdle()
			continue
		}

		w.mu.Lock()
		if !w.alive {
			w.mu.Unlock()
			go func(j workerPoolJob) { p.jobCh <- j }(jobMsg) // işi geri koy
			return false
		}
		w.lastJob = time.Now()
		w.jobs++
		jobNum := w.jobs
		w.mu.Unlock()

		log.Printf("[WORKER#%d] %s START job#%d queue_wait=%.1fs", w.id, jobMsg.jobID, jobNum, queueWait.Seconds())

		execStart := time.Now()
		var res *GodotReplayResult
		var err error
		func() {
			defer func() {
				if r := recover(); r != nil {
					err = fmt.Errorf("runJob panic: %v", r)
				}
			}()
			res, err = p.execWorkerJob(w, jobMsg, jobNum)
		}()
		execElapsed := time.Since(execStart)

		if err != nil {
			log.Printf("[WORKER#%d] %s job#%d ERROR after exec=%.1fs (queue_wait was %.1fs): %v",
				w.id, jobMsg.jobID, jobNum, execElapsed.Seconds(), queueWait.Seconds(), err)
			select {
			case jobMsg.result <- workerPoolResult{err: err}:
			default:
			}
			// Hata → process'i öldür, runWorker lazy standby'a döner
			w.mu.Lock()
			w.alive = false
			cmd := w.cmd
			w.mu.Unlock()
			if cmd != nil && cmd.Process != nil {
				cmd.Process.Kill()
			}
			return false
		}

		log.Printf("[WORKER#%d] %s job#%d DONE exec=%.1fs (queue_wait was %.1fs) score=%d",
			w.id, jobMsg.jobID, jobNum, execElapsed.Seconds(), queueWait.Seconds(), res.ServerScore)
		select {
		case jobMsg.result <- workerPoolResult{result: res}:
		default:
			log.Printf("[WORKER#%d] %s job#%d result discarded — caller already timed out", w.id, jobMsg.jobID, jobNum)
		}

		// 500 işten sonra graceful restart
		if jobNum >= 500 {
			log.Printf("[WORKER#%d] 500 jobs — graceful restart", w.id)
			p.stopWorkerProcess(w)
			return false
		}

		resetIdle()
	}
}

// ── Failed replay archive ────────────────────────────────────────────────────
//
// İki ayrı "başarısız replay" senaryosu var, ikisi de aynı arşive düşüyor:
//   1. Worker pool timeout/cancel/crash (runJob içinde) — simülasyon hiç
//      sonuçlanamadı.
//   2. Score mismatch (server.go handleSubmit, replay_handlers.go admin retry
//      içinde) — simülasyon bitti ama server_score ile client_score 5%
//      toleransın dışında, ParseFlagReason flagged döndü.
//
// Eski davranış ikisinde de delili (replay log) siliyordu — bir sonraki
// sefere aynı şüpheli seed/oyunu debug etmek için elle log toplaman
// gerekiyordu. Artık her iki durum da otomatik olarak failedReplayDir altına
// JSON olarak arşivleniyor: seed, char, player_seed, orijinal base64 replay
// log'u, kategori ("worker_timeout" | "worker_cancelled" | "worker_died" |
// "score_mismatch"), detaylı sebep ve zaman damgası.
//
// Manuel debug için: bu dosyadaki "log_base64" alanını --log argümanıyla
// replay binary'sine ver (önce base64 decode et), --seed/--char/--player-seed
// de aynı dosyadan oku.

// NOTE: the failed-replay archive used to be a folder of JSON files on
// disk (failed_replays/). It now lives in BadgerDB instead — see
// game/failed_replay_store.go for ArchiveFailedReplay, ListFailedReplays,
// ClearFailedReplays, ArchiveFailedReplayDefaultDir. Downloadable from the
// admin panel's Database tab.

// RestartAllWorkers — restarts every persistent Godot worker so they pick
// up a newly uploaded binary (see admin replay-binary upload). Reuses the
// same sequential kill used by the daily restart.
func RestartAllWorkers() {
	p := GetWorkerPool()
	p.mu.Lock()
	defer p.mu.Unlock()
	if godotBinary() == "" {
		log.Printf("[WORKER_POOL] restart requested — still in standby (no replay binary installed)")
		return
	}
	if !p.workersStarted {
		log.Printf("[WORKER_POOL] replay binary detected — starting %d workers", p.size)
		p.startWorkersLocked()
		return
	}
	log.Printf("[WORKER_POOL] restart requested (new replay binary uploaded)")
	p.wakeWorkersLocked()
	for _, w := range p.workers {
		p.killWorker(w)
		time.Sleep(1 * time.Second)
	}
}

// archiveFailedReplay — internal helper used by runJob (worker pool tarafı).
// job.Log burada hex-encoded (workerJob.Log formatı) — orijinal base64'e çeviriyoruz
// ki ArchiveFailedReplay'e geçen log'la format tutarlı olsun (handleReplay endpoint'i
// de replay_log'u base64 döner).
func archiveFailedReplay(jobDir string, job workerJob, jobID, category, reason string, queueWait, execWait time.Duration) {
	rawBytes, hexErr := hex.DecodeString(job.Log)
	logB64 := ""
	if hexErr == nil {
		logB64 = base64.StdEncoding.EncodeToString(rawBytes)
	}
	decodeErrStr := ""
	if hexErr != nil {
		decodeErrStr = hexErr.Error()
	}

	ArchiveFailedReplay(jobDir, "", job.Seed, job.Char, job.PlayerSeed, logB64, category, reason, map[string]any{
		"job_id":           jobID,
		"log_decode_error": decodeErrStr,
		"queue_wait_sec":   queueWait.Seconds(),
		"exec_wait_sec":    execWait.Seconds(),
	})
}

// runJob — job dosyasını yazar, result dosyasını polling ile okur
//
// FIX: deadline artık sabit 90s değil, jobMsg.submittedAt + timeoutSec + tampon.
// Böylece worker, caller'ın zaten pes ettiği bir job için fazladan ~30s daha
// beklemiyor — kendi deadline'ı caller'ınkiyle hizalı.
func (p *workerPool) runJob(w *godotWorker, jobMsg workerPoolJob, jobNum int) (*GodotReplayResult, error) {
	job := jobMsg.job

	// Job dosyası: wrk_job_<wid>_<nano>.json
	jobFile := filepath.Join(p.jobDir,
		fmt.Sprintf("wrk_job_%d_%d.json", w.id, time.Now().UnixNano()))

	data, err := json.Marshal(job)
	if err != nil {
		return nil, fmt.Errorf("marshal: %w", err)
	}

	// Atomik yazma: önce .tmp, sonra rename.
	// 0644 (not 0600): the Godot worker process needs to be able to read
	// this file. It's transient replay-log data in a scratch temp dir, not
	// a secret, so world-readable here is fine.
	tmpFile := jobFile + ".tmp"
	if err := os.WriteFile(tmpFile, data, 0644); err != nil {
		return nil, fmt.Errorf("write job file: %w", err)
	}
	// os.WriteFile's perm is masked by the process umask (root often runs
	// with umask 077) — explicit chmod bypasses that entirely.
	if err := os.Chmod(tmpFile, 0644); err != nil {
		log.Printf("[WORKER#%d] chmod 0644 failed for %s: %v", w.id, tmpFile, err)
	}
	if err := os.Rename(tmpFile, jobFile); err != nil {
		os.Remove(tmpFile)
		return nil, fmt.Errorf("rename job file: %w", err)
	}

	// Deadline: caller'ın submittedAt'ından itibaren timeoutSec + 5s tampon.
	// Eski kod burada sabit "time.Now().Add(90*time.Second)" kullanıyordu —
	// bu da caller 60s'de pes ettiğinde worker'ın 30s fazladan, kimsenin
	// beklemediği bir sonucu beklemesine sebep oluyordu.
	deadline := jobMsg.submittedAt.Add(time.Duration(jobMsg.timeoutSec)*time.Second + 5*time.Second)
	if time.Now().After(deadline) {
		// Zaten kuyrukta çok beklemiş, en azından minimal bir pencere ver
		deadline = time.Now().Add(5 * time.Second)
	}

	w.mu.Lock()
	doneCh := w.doneCh
	w.mu.Unlock()

	pollCount := 0
	pollDelay := 100 * time.Millisecond
	pollTimer := time.NewTimer(pollDelay)
	defer pollTimer.Stop()

	for time.Now().Before(deadline) {
		pollCount++

		// FIX: caller iptal ettiyse hemen çık, gereksiz beklemeyi kes
		if jobMsg.cancelled.Load() {
			os.Remove(jobFile)
			os.Remove(job.Out)
			reason := fmt.Sprintf("cancelled by caller mid-flight (polled %dx)", pollCount)
			archiveFailedReplay(p.jobDir, job, jobMsg.jobID, "worker_cancelled", reason, time.Since(jobMsg.submittedAt), time.Since(jobMsg.submittedAt))
			return nil, fmt.Errorf("cancelled by caller mid-flight seed=%s worker#%d job#%d (polled %dx)",
				job.Seed, w.id, jobNum, pollCount)
		}

		rdata, rerr := os.ReadFile(job.Out)
		if rerr == nil && len(rdata) > 5 {
			var result GodotReplayResult
			if jerr := json.Unmarshal(rdata, &result); jerr == nil {
				os.Remove(job.Out)
				return &result, nil
			}
		}
		// Process ölü mü?
		w.mu.Lock()
		alive := w.alive
		w.mu.Unlock()
		if !alive {
			os.Remove(jobFile) // job dosyası hâlâ varsa temizle
			reason := fmt.Sprintf("worker died mid-job (polled %dx)", pollCount)
			archiveFailedReplay(p.jobDir, job, jobMsg.jobID, "worker_died", reason, time.Since(jobMsg.submittedAt), time.Since(jobMsg.submittedAt))
			return nil, fmt.Errorf("worker#%d died during job#%d (polled %dx)", w.id, jobNum, pollCount)
		}

		if pollCount == 10 {
			pollDelay = 200 * time.Millisecond
		} else if pollCount == 30 {
			pollDelay = 400 * time.Millisecond
		}
		if !pollTimer.Stop() {
			select {
			case <-pollTimer.C:
			default:
			}
		}
		pollTimer.Reset(pollDelay)

		select {
		case <-doneCh:
			// Worker exited mid-job; loop once more to check if result was written right before exit
		case <-pollTimer.C:
		}
	}

	reason := fmt.Sprintf("result timeout (polled %dx, deadline=%s)", pollCount, deadline.Format(time.RFC3339))
	archiveFailedReplay(p.jobDir, job, jobMsg.jobID, "worker_timeout", reason, time.Since(jobMsg.submittedAt), time.Since(jobMsg.submittedAt))
	os.Remove(jobFile)
	os.Remove(job.Out)
	return nil, fmt.Errorf("result timeout seed=%s worker#%d job#%d deadline=%s (polled %dx)",
		job.Seed, w.id, jobNum, deadline.Format(time.RFC3339), pollCount)
}

// killWorker — QUIT job dosyası yazar, erken çıkışı bekler, sonra zorla öldürür
func (p *workerPool) killWorker(w *godotWorker) {
	w.mu.Lock()
	wasAlive := w.alive
	cmd := w.cmd
	doneCh := w.doneCh
	w.alive = false
	wid := w.id
	w.mu.Unlock()

	if !wasAlive && cmd == nil {
		return
	}

	quitFile := filepath.Join(p.jobDir, fmt.Sprintf("wrk_job_%d_quit.json", wid))
	_ = os.WriteFile(quitFile, []byte("QUIT"), 0644)
	if doneCh != nil {
		killTimer := time.NewTimer(2 * time.Second)
		select {
		case <-doneCh:
			killTimer.Stop()
		case <-killTimer.C:
		}
	} else {
		time.Sleep(2 * time.Second)
	}
	_ = os.Remove(quitFile)

	if cmd != nil && cmd.Process != nil {
		_ = cmd.Process.Kill()
	}
}

// dailyRestart — her 24 saatte bir çalışan worker'ları sırayla durdurur (lazy standby'dakilere dokunmaz)
func (p *workerPool) dailyRestart() {
	for {
		time.Sleep(24 * time.Hour)
		log.Printf("[WORKER_POOL] daily restart")
		p.mu.Lock()
		for _, w := range p.workers {
			w.mu.Lock()
			alive := w.alive
			w.mu.Unlock()
			if alive {
				p.killWorker(w)
				time.Sleep(1 * time.Second)
			}
		}
		p.mu.Unlock()
	}
}