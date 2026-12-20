# TLS test fixture

`localhost-cert.pem` and `localhost-key.pem` are a self-signed certificate for `localhost`,
`127.0.0.1` and `::1`, valid 2026-12-20 through 2036-12-20.

They exist only for `scripts/e2e-tls.ps1`, which boots the brain with `HAND_TLS_CERT`/`HAND_TLS_KEY`
and checks that an agent and `hand submit` verify the certificate before connecting. The private key
is deliberately public and must never be used for anything else.
