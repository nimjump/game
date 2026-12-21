package game

import (
	"errors"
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
