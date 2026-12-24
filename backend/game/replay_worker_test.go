package game

import (
	"errors"
	"sync/atomic"
	"testing"
	"time"
)

func TestWorkerPoolStandbyWithoutGodotBinary(t *testing.T) {
	t.Setenv("GODOT_BIN", "")
	t.Setenv("SERVERGAMES_DIR", t.TempDir())
	t.Setenv("PATH", t.TempDir())
	ResetBinaryCache()

	p := GetWorkerPool()
	p.mu.Lock()
	started := p.workersStarted
	p.mu.Unlock()
	if started {
		t.Fatalf("expected worker pool to stay in standby when no godot binary exists")
	}

	status := WorkerPoolStatus()
	workers, ok := status["workers"].([]map[string]interface{})
	if !ok || len(workers) == 0 {
		t.Fatalf("expected worker status metadata to be populated, got %#v", status["workers"])
	}
	for _, w := range workers {
		if alive, _ := w["alive"].(bool); alive {
			t.Fatalf("expected worker %v to be standby/not alive", w["id"])
		}
	}

	// SimulateReplayFast must fail immediately rather than blocking until timeoutSec.
	start := time.Now()
	_, err := SimulateReplayFast("AAAA", 12345, 0, false, 30)
	if !errors.Is(err, errGodotBinaryNotFound) {
		t.Fatalf("expected errGodotBinaryNotFound, got %v", err)
	}
	if time.Since(start) > 2*time.Second {
		t.Fatalf("expected fast failure without waiting for timeout, took %v", time.Since(start))
	}

	// RestartAllWorkers without a binary must remain safely in standby.
	RestartAllWorkers()
	p.mu.Lock()
	startedAfter := p.workersStarted
	p.mu.Unlock()
	if startedAfter {
		t.Fatalf("expected worker pool to remain in standby after RestartAllWorkers with no binary")
	}
}

func TestWorkerPoolLazyStartAndIdleShutdown(t *testing.T) {
	var startCount atomic.Int32
	var stopCount atomic.Int32
	var runCount atomic.Int32

	p := newWorkerPool(1, t.TempDir(), 80*time.Millisecond)
	p.startFn = func(w *godotWorker) error {
		startCount.Add(1)
		w.mu.Lock()
		w.alive = true
		w.born = time.Now()
		w.mu.Unlock()
		return nil
	}
	p.runJobFn = func(w *godotWorker, jobMsg workerPoolJob, jobNum int) (*GodotReplayResult, error) {
		n := runCount.Add(1)
		return &GodotReplayResult{ServerScore: int(n * 100)}, nil
	}
	p.stopFn = func(w *godotWorker) {
		stopCount.Add(1)
		w.mu.Lock()
		w.alive = false
		w.mu.Unlock()
	}

	p.mu.Lock()
	p.startWorkersLocked()
	p.mu.Unlock()
	defer close(p.jobCh)

	// 1. Lazy start: worker goroutine is running, but process must NOT spawn before a job arrives.
	time.Sleep(40 * time.Millisecond)
	if got := startCount.Load(); got != 0 {
		t.Fatalf("expected 0 process starts while idle before first job, got %d", got)
	}

	submit := func(id string) *GodotReplayResult {
		t.Helper()
		resCh := make(chan workerPoolResult, 1)
		p.jobCh <- workerPoolJob{
			jobID:       id,
			submittedAt: time.Now(),
			timeoutSec:  5,
			cancelled:   &atomic.Bool{},
			result:      resCh,
		}
		select {
		case res := <-resCh:
			if res.err != nil {
				t.Fatalf("job %s failed: %v", id, res.err)
			}
			return res.result
		case <-time.After(2 * time.Second):
			t.Fatalf("job %s timed out", id)
			return nil
		}
	}

	// 2. First job triggers lazy spawn; second job reuses the warm worker without respawning.
	r1 := submit("j1")
	if r1.ServerScore != 100 {
		t.Fatalf("expected score 100, got %d", r1.ServerScore)
	}
	r2 := submit("j2")
	if r2.ServerScore != 200 {
		t.Fatalf("expected score 200, got %d", r2.ServerScore)
	}
	if got := startCount.Load(); got != 1 {
		t.Fatalf("expected warm reuse (1 start for 2 back-to-back jobs), got %d starts", got)
	}
	if got := stopCount.Load(); got != 0 {
		t.Fatalf("expected 0 stops while warm, got %d", got)
	}

	// 3. Idle timeout triggers graceful shutdown to release RAM.
	deadline := time.Now().Add(1 * time.Second)
	for stopCount.Load() == 0 && time.Now().Before(deadline) {
		time.Sleep(15 * time.Millisecond)
	}
	if got := stopCount.Load(); got != 1 {
		t.Fatalf("expected worker to stop after idle timeout, got stopCount=%d", got)
	}
	p.workers[0].mu.Lock()
	aliveAfterIdle := p.workers[0].alive
	p.workers[0].mu.Unlock()
	if aliveAfterIdle {
		t.Fatalf("expected worker alive=false after idle shutdown")
	}

	// 4. Subsequent job after idle shutdown respawns a fresh worker cleanly.
	r3 := submit("j3")
	if r3.ServerScore != 300 {
		t.Fatalf("expected score 300 after respawn, got %d", r3.ServerScore)
	}
	if got := startCount.Load(); got != 2 {
		t.Fatalf("expected 2 total starts (initial + respawn after idle), got %d", got)
	}
}
