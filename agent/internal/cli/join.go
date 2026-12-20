package cli

import (
	"context"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/0DukePan/handmedown/agent/internal/facts"
	"github.com/0DukePan/handmedown/agent/internal/jobrun"
	"github.com/0DukePan/handmedown/agent/internal/link"
	"github.com/0DukePan/handmedown/agent/internal/tlsclient"
	"github.com/0DukePan/handmedown/agent/internal/version"
)

const joinUsage = `usage: hand join --brain <url> --token <token> [--ca <pem>] [--verbose]

Enrols this machine and stays connected, running whatever the brain leases.

flags:
  --brain <url>    http://host:port or https://host:port   (default http://127.0.0.1:4100)
  --token <token>  the join token the brain printed at boot (or HAND_TOKEN)
  --ca <pem>       certificate to trust for an https brain (or HAND_TLS_CA)
  --verbose, -v    stream command output, and say what is happening

TLS: when the brain runs with HAND_TLS_CERT and HAND_TLS_KEY, point --brain at https:// and pass the
same certificate with --ca (or HAND_TLS_CA). Verification is always on; there is no insecure switch.

Stop with ctrl-c. Shards in progress are cancelled but their checkpoints stay on disk, so the work is
recovered - here or on another device - without repeating what already finished.
`

// joinCommand implements `hand join`: dial out, stay connected, run leases.
func joinCommand(args []string, stdout, stderr io.Writer) int {
	brain := "http://127.0.0.1:4100"
	token := os.Getenv("HAND_TOKEN")
	ca := os.Getenv("HAND_TLS_CA")
	verbose := false

	for index := 0; index < len(args); index++ {
		switch {
		case args[index] == "--brain":
			if index+1 >= len(args) {
				fmt.Fprintf(stderr, "hand join: --brain wants a URL\n")
				return exitUsage
			}
			brain = args[index+1]
			index++
		case strings.HasPrefix(args[index], "--brain="):
			brain = strings.TrimPrefix(args[index], "--brain=")
		case args[index] == "--token":
			if index+1 >= len(args) {
				fmt.Fprintf(stderr, "hand join: --token wants a value\n")
				return exitUsage
			}
			token = args[index+1]
			index++
		case strings.HasPrefix(args[index], "--token="):
			token = strings.TrimPrefix(args[index], "--token=")
		case args[index] == "--ca":
			if index+1 >= len(args) {
				fmt.Fprintf(stderr, "hand join: --ca wants a PEM file\n")
				return exitUsage
			}
			ca = args[index+1]
			index++
		case strings.HasPrefix(args[index], "--ca="):
			ca = strings.TrimPrefix(args[index], "--ca=")
		case args[index] == "--verbose" || args[index] == "-v":
			verbose = true
		case args[index] == "--help" || args[index] == "-h":
			fmt.Fprint(stdout, joinUsage)
			return exitOK
		default:
			fmt.Fprintf(stderr, "hand join: unexpected argument %q\n\n%s", args[index], joinUsage)
			return exitUsage
		}
	}

	if token == "" {
		fmt.Fprintf(stderr, "hand join: no token. Pass --token, or set HAND_TOKEN.\n\n%s", joinUsage)
		return exitUsage
	}

	httpClient, err := tlsclient.Client(ca)
	if err != nil {
		fmt.Fprintf(stderr, "hand join: %v\n", err)
		return exitFailure
	}

	ctx, stop := signalContext()
	defer stop()

	client := &link.Client{
		URL:        socketURL(brain),
		Token:      token,
		HTTPClient: httpClient,
		Facts: func() map[string]any {
			current := facts.Collect()
			return map[string]any{
				"host":          current.Host,
				"os":            current.OS,
				"arch":          current.Arch,
				"cores":         current.Cores,
				"mem_mb":        current.MemMB,
				"disk_free_mb":  current.DiskFreeMB,
				"battery":       current.Battery,
				"power":         current.Power,
				"thermal":       current.Thermal,
				"agent_version": version.Version,
			}
		},
		Log: stdout,
		Run: shardRunner(stdout, verbose),
	}

	current := facts.Collect()
	fmt.Fprintf(stdout, "hand %s (%s) joining %s\n", version.Version, version.Runtime(), brain)
	fmt.Fprintf(stdout, "  %s\n", current.Summary())
	fmt.Fprintln(stdout, "  ctrl-c to leave; work in progress is checkpointed and can be resumed anywhere")

	if err := client.ConnectAndServe(ctx); err != nil {
		if errors.Is(err, link.ErrUnauthorized) {
			fmt.Fprintf(stderr, "hand join: %v\nThe token must match the one printed by the brain.\n", err)
			return exitFailure
		}
		fmt.Fprintf(stderr, "hand join: %v\n", err)
		return exitFailure
	}

	return exitOK
}

// shardRunner adapts the shared job engine into the shape the socket client expects.
func shardRunner(stdout io.Writer, verbose bool) link.Executor {
	return func(ctx context.Context, lease link.Lease, progress func(done, total int)) (link.Done, error) {
		outDir := lease.OutDir
		if outDir == "" {
			outDir = "out"
		}

		journalPath := filepath.Join(".hand", "journal", lease.JobID, lease.ShardID+".jsonl")
		started := time.Now()

		// A device running on battery holds a 75% duty cycle for the whole shard, so one shard cannot
		// warm a phone between heartbeats. Wired devices have no hook and run at full speed.
		current := facts.Collect()
		var idleAfter func(time.Duration) time.Duration
		if current.OnBattery() {
			idleAfter = current.DutyIdle
		}

		result, err := jobrun.Run(ctx, jobrun.Options{
			Command:     lease.Cmd,
			Inputs:      lease.Inputs,
			OutDir:      outDir,
			ShardID:     lease.ShardID,
			JobID:       lease.JobID,
			JournalPath: journalPath,
			Verbose:     verbose,
			IdleAfter:   idleAfter,
		}, func(event jobrun.Event) {
			if event.Outcome == jobrun.OutcomeFail {
				fmt.Fprintf(stdout, "  %s failed: %v\n", event.Name, event.Err)
			}
			progress(event.Index+1, event.Total)
		})

		if err != nil {
			return link.Done{}, err
		}

		duration := time.Since(started)
		return link.Done{
			ShardID:    lease.ShardID,
			Digest:     result.Digest,
			InputsDone: result.Done,
			DurationMS: duration.Milliseconds(),
		}, nil
	}
}

// socketURL accepts what a human would type and produces what the websocket needs.
func socketURL(brain string) string {
	brain = strings.TrimSuffix(brain, "/")
	switch {
	case strings.HasPrefix(brain, "ws://"), strings.HasPrefix(brain, "wss://"):
		if strings.HasSuffix(brain, "/ws") {
			return brain
		}
		return brain + "/ws"
	case strings.HasPrefix(brain, "http://"):
		return "ws://" + strings.TrimPrefix(brain, "http://") + "/ws"
	case strings.HasPrefix(brain, "https://"):
		return "wss://" + strings.TrimPrefix(brain, "https://") + "/ws"
	default:
		return "ws://" + brain + "/ws"
	}
}
