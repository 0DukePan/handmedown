package jobrun

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// The test binary acts as the job's command, the same trick the cli tests use: no shell, no external
// tool, and the exact environment contract the engine promises.
func TestMain(m *testing.M) {
	if os.Getenv("HAND_JOBRUN_HELPER") == "copy" {
		content, err := os.ReadFile(os.Getenv("HAND_INPUT"))
		if err != nil {
			os.Exit(3)
		}
		if err := os.WriteFile(os.Getenv("HAND_OUTPUT"), append([]byte("out:"), content...), 0o644); err != nil {
			os.Exit(4)
		}
		os.Exit(0)
	}
	os.Exit(m.Run())
}

func writeInputs(t *testing.T, dir string, names ...string) []string {
	t.Helper()
	inputs := make([]string, 0, len(names))
	for _, name := range names {
		path := filepath.Join(dir, name)
		if err := os.WriteFile(path, []byte("payload-"+name), 0o644); err != nil {
			t.Fatalf("write %s: %v", path, err)
		}
		inputs = append(inputs, path)
	}
	return inputs
}

func options(t *testing.T, work string, inputs []string) Options {
	t.Helper()
	exe, err := os.Executable()
	if err != nil {
		t.Fatalf("os.Executable: %v", err)
	}
	return Options{
		Command:     []string{exe},
		Inputs:      inputs,
		OutDir:      filepath.Join(work, "out"),
		ShardID:     "1-of-1",
		JobID:       "j-test",
		JournalPath: filepath.Join(work, "journal", "1-of-1.jsonl"),
		Env:         map[string]string{"HAND_JOBRUN_HELPER": "copy"},
	}
}

func TestIdleAfterPacesBetweenInputs(t *testing.T) {
	work := t.TempDir()
	inputs := writeInputs(t, work, "a.txt", "b.txt", "c.txt")

	opts := options(t, work, inputs)
	opts.IdleAfter = func(time.Duration) time.Duration { return 25 * time.Millisecond }

	started := time.Now()
	result, err := Run(context.Background(), opts, nil)
	elapsed := time.Since(started)

	if err != nil {
		t.Fatalf("Run: %v", err)
	}
	if result.Done != 3 {
		t.Fatalf("Done = %d, want 3", result.Done)
	}
	// Three rests of 25 ms cannot finish in under 75 ms unless pacing is not actually applied.
	if elapsed < 70*time.Millisecond {
		t.Errorf("Run took %v, want at least the three pacing rests", elapsed)
	}
}

func TestIdleStopsWhenTheShardIsCancelled(t *testing.T) {
	work := t.TempDir()
	inputs := writeInputs(t, work, "a.txt", "b.txt")

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	opts := options(t, work, inputs)
	opts.IdleAfter = func(time.Duration) time.Duration { return time.Hour }

	result, err := Run(ctx, opts, func(event Event) {
		if event.Index == 0 && event.Outcome == OutcomeOK {
			cancel()
		}
	})

	if err == nil || !strings.Contains(err.Error(), "cancelled") {
		t.Fatalf("err = %v, want a cancellation during the rest", err)
	}
	if result.Done != 1 {
		t.Errorf("Done = %d, want 1 (checkpointed before the rest)", result.Done)
	}
}
