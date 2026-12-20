# Security

## Threat model in one paragraph

`handmedown` runs on hardware you own, on a network you control. The agent-to-brain link is a
WebSocket and the job API is HTTP; both are protected by a shared join token. Transport is plain
HTTP by default, which keeps the first command free of certificates and is meant for a LAN or a
tailnet. If you need encrypted transport, supply a certificate to the brain (`HAND_TLS_CERT` /
`HAND_TLS_KEY`); agents and `hand submit` then verify it, adding a private CA with `--ca` or
`HAND_TLS_CA` when needed. Certification verification is never disabled. The product is still not
designed to be exposed directly to the internet: put it behind a reverse proxy or a tailnet.

## What is protected

| Concern | How |
|---|---|
| Who can join the fleet | A join token, generated per brain, required in the first `hello` frame; the socket is closed otherwise |
| Who can submit a job | The same join token in `Authorization: Bearer`. `POST /api/jobs` returns 401 without it; `hand submit` sends it |
| Transport (optional) | `HAND_TLS_CERT` + `HAND_TLS_KEY` make the brain serve HTTPS/WSS; clients verify the certificate, with `--ca`/`HAND_TLS_CA` adding a private CA to the system roots |
| What a token can do | Enrol a device and run jobs you submit from the brain. It cannot read the database or other devices' journals |
| Command execution | The agent runs exactly the command the brain sends, as the user who started it. That user already has the same power locally |
| Supply chain | Release binaries are published with `SHA256SUMS.txt`; the Windows installer refuses to install on a mismatch |

## What is not protected

- **Plain transport is the default.** Without `HAND_TLS_CERT`/`HAND_TLS_KEY`, the token, job command
  lines and completion digests are readable (and the network is writable) by anyone on the same
  network. Enable TLS or use a trusted LAN/tailnet.
- **Read-only endpoints are unauthenticated.** The dashboard, `/api/state`, `/events` and `/health`
  have no token check; they expose host names, commands and digests to anyone who can reach the port.
- **No per-device authorisation.** One token enrols everything and submits everything; there are no
  roles and no revocation UI. Rotate by stopping the brain, deleting `.hand/token` (or changing
  `HAND_TOKEN`), and starting it again — every existing agent must re-join.
- **No sandboxing.** An agent runs commands with its own privileges. `handmedown` is not a sandbox, a
  container runtime, or a defence against a malicious brain operator.
- **Journals are plain JSONL on disk**, readable by the user who ran the agent.

## Reporting

Open a private security advisory on GitHub, or email the maintainer listed in the repository profile.
Please do not open a public issue for anything exploitable.

Expect an acknowledgement within 48 h. There is no bug bounty; there is a credit line in `CHANGELOG.md`
if you want one.
