# Changelog

All notable changes to this project are documented here.

The format is [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to
[Semantic Versioning](https://semver.org/spec/v2.0.0.html). `0.x` versions make no compatibility
promises; the wire protocol carries a `v` field so the brain can refuse an agent it does not understand
instead of guessing.

## [0.1.1] - 2026-12-20

### Added

- Windows/ARM64 agent target: `hand_windows_arm64.exe` is now part of the release contract. The
  rehearsal builds and verifies its PE header (`0xAA64`), the tagged workflow declares it in the
  matrix and refuses to publish without it, `install.ps1` selects `windows/amd64` or
  `windows/arm64` from `PROCESSOR_ARCHITECTURE` (and fails clearly on anything else), and
  `install.sh` honours `PROCESSOR_ARCHITECTURE` under Git Bash. README, workflow and installer tests
  now describe seven targets.

## [0.1.0] - 2026-12-20

### Added

- Transport security: setting `HAND_TLS_CERT` and `HAND_TLS_KEY` on the brain serves HTTPS/WSS
  through Bandit, switches the boot banner and dashboard join line to `https://`, and leaves plain
  HTTP as the default for a trusted LAN. A half-configured pair fails at boot instead of silently
  falling back to plaintext.
- Agent: `hand join --ca <pem>` and `hand submit --ca <pem>` (or `HAND_TLS_CA`) trust a private brain
  certificate in addition to the system roots. Verification is always on; there is no insecure flag.
- Power-aware scheduling: devices report `ac` / `battery` / `unknown` alongside battery percentage
  and thermal state. A device below 15% on battery is not leased (charging is fine), an AC device
  outranks an equally loaded battery device, and a warm device ranks behind a cool one.
- Battery duty cycle: a shard running on battery rests one third of each input's active time (75%
  duty cycle) before the next input. The rest happens after the journal commits, so cancellation
  during a rest resumes past finished work.
- Proofs: `scripts\tasks.ps1 tls-proof` boots the brain over HTTPS with the localhost-only test
  fixture, proves a client without the CA is refused, joins an agent over WSS, and completes a job
  submitted over HTTPS.
- Tests: first unit tests for `internal/jobrun` (pacing and cancellation during a rest), TLS client
  tests, and a real WSS handshake test for `internal/link`.
- Agent: `hand run [flags] -- <command>` — runs once per input, checkpointing each one, with
  `--inputs`, `--outdir`, `--shard i/n`, `--retries`, `--verbose`.
- Agent: append-only journal with fsync per record. Replay refuses a sequence gap, ignores a torn final
  line, and only counts records that carry a digest as finished work.
- Agent: content-addressed outputs (`<outdir>/<shard>/<name>.<sha256[:12]>`), committed with an atomic
  rename. A resume re-verifies each recorded digest instead of trusting the journal, so a deleted or
  edited output is redone rather than skipped.
- Agent: process runner that keeps the last 4 KB of each stream and reports exit codes as outcomes, not
  as errors.
- Proofs: `scripts\proofs.ps1` hard-terminates a real run mid-job and asserts that finished inputs are
  never executed twice, every input gets exactly one output, and the journal replays cleanly.
- Agent: `hand version`, subcommand dispatch, and a usage error that names the offending command instead
  of printing a wall of help.
- Brain: supervision root with a fleet process registry; `mix release` produces a runnable release.
- Tooling: `scripts\tasks.ps1` as the single task entry point, portable no-admin toolchains under
  `_bootstrap\`, CI across three OSes for the agent, release workflow emitting checksummed binaries.
- Release: `scripts\tasks.ps1 release-rehearsal v0.1.0` cuts the release locally and offline - six
  `hand_<goos>_<goarch>` binaries with the version injected at link time, `SHA256SUMS.txt` in sha256sum
  format, then verifies each artefact by its own header (ELF/Mach-O/PE and the architecture inside it),
  re-derives every digest, runs the native build to check it prints the injected version and platform,
  and proves the verifier rejects a deliberately corrupted copy. `scripts\tasks.ps1 release-test` runs
  the whole thing and re-derives the same facts independently.
- Brain: `Handmedown.Schedule` owns every lease. 30 s TTL, 5 s sweep, retries until the attempt budget
  is spent, and requeue-on-lease-expiry. A device that disconnects loses its shards immediately rather
  than making the fleet wait for a timeout.
- Brain: durable state as a single atomically-rewritten JSON snapshot, so `kill -9` leaves either the
  old state or the new one and never a half-written file.
- Brain: dashboard (server-rendered HTML, pushed over SSE), `/api/jobs`, `/api/state`, `/health`, and a
  WebSocket endpoint for agents.
- Agent: `hand join` dials out to a brain, enrols, heartbeats, and runs whatever it is leased.
- Agent: `hand submit` expands inputs locally and posts a job - so a glob always means what the local
  runner would have meant by it.
- Agent: `hand version` now reports the build target; `hand run` is unchanged for local use.
- Proofs: `scripts\e2e.ps1` runs the whole loop with real processes, including killing the brain's VM
  and restarting it from disk.
- Correctness tests for the scheduler: expiry and requeue, duplicate completion accepted, **different
  digest marked `conflicted` and never resolved by picking a winner**, retry budget, and rebalancing.

### Changed

- `hand run` distinguishes "your tool failed" (exit 1) from "you called me wrong" (exit 2) and from
  an interrupt (exit 130).
- The README examples are now captured from real runs rather than written by hand; the aspirational
  distributed snippet moved to where it is clearly future work.
- The README's status now reflects what is actually shipped and no longer claims 32-bit macOS;
  Go ships no 32-bit Darwin target.

### Fixed

- Upgraded the brain's `hpax` dependency from 1.1.0 to 1.1.1 to clear three HPACK security advisories
  (header-value leakage and two encoder resource-exhaustion issues). `mix hex.audit` is clean again;
  the measured release size below reflects the upgraded package.
- `Scorer.rank/2` now passes the shard into `eligible?/2`, so the attempt budget is honoured when
  ranking, not only when calling `eligible?/2` directly.

### Security

- `POST /api/jobs` now requires the join token in `Authorization: Bearer`. `hand submit` already sent
  the header, but the router ignored it, so any host on the LAN could submit commands to every
  enrolled device. Missing or wrong tokens get `401` and create nothing.

### Measured

Sizes are from a local Windows/amd64 build on 2026-12-20, because they are the argument, not decoration:

| Artifact | Size |
|---|---:|
| `hand.exe` (agent, `-ldflags "-s -w"`) | <!-- size:agent -->7.12 MB<!-- /size:agent --> |
| brain `mix release` | <!-- size:brain -->125.74 MB<!-- /size:brain --> |

The <!-- size:ratio -->17.7x<!-- /size:ratio --> gap is why the agent is Go: it has to run on a phone that already has an OS.

### Notes

- There is no Makefile. `make` is not present on a default Windows install, and a task runner that only
  half the contributors can run is worse than none. Use `scripts\tasks.ps1`.
- v0.1 is single-brain by design; see `docs/DESIGN.md` for the single-writer constraint.
