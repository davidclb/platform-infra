# ADR 0032: Boot-time secrets in docker compose — the Grafana admin password case

## Status

Accepted (2026-11-28).

## Context

The Hostinger VPS observability stack (ADR 0026) grew Grafana in compose. The
obvious way to give it a custom admin password without putting it in the
image or the repo was a compose `secrets:` entry read through
`GF_SECURITY_ADMIN_PASSWORD_FILE` — the pattern Alertmanager already uses for
the Telegram token (`bot_token_file`). It did not work: logins kept failing
with the SOPS password while the default `admin`/`admin` worked, and the
startup log showed `GF_SECURITY_ADMIN_USER` applied from the environment but
no trace of the `_FILE` variable.

Two more traps surfaced while fixing it: the admin user is created with the
default password on first boot and the env/file value is only applied when
the user is **created** (an existing `grafana_data` volume keeps its old
password — the env does not override it), and `docker volume rm` fails with
"volume is in use" while the stopped container still references it.

## Decision

For boot-time credentials in compose on this stack:

1. **Grafana gets `GF_SECURITY_ADMIN_PASSWORD=${GRAFANA_ADMIN_PASSWORD}`** — an
   env var, with the value in the stack's `.env` on the VPS (gitignored),
   filled at deploy time by decrypting the SOPS secret
   (`secrets/hostinger-observability/grafana.yaml`) from the repo. The
   `_FILE` variant is documented as not applied at boot by this image.
2. **A boot-time password applies only on a fresh data volume.** To change
   it: `docker rm` the container first, then `docker volume rm`, then
   `up -d` (or `grafana cli admin reset-admin-password` with a real TTY —
   `ssh -tt` + `docker exec -ti`; a plain pipe fails with "input device is
   not a TTY" and a bogus password-policy error).
3. **`*_FILE` stays the pattern where the app supports it** (Alertmanager's
   `bot_token_file` works). The rule of thumb: check the app's startup log
   for "Config overridden from Environment variable" — if the `_FILE` var
   doesn't appear there, it isn't being read.

Trade-off accepted: the password is visible in `docker inspect` on the VPS
(single-user host, `.env` gitignored, SOPS remains the source of truth in
git).

## Consequences

- `hostinger/observability/compose.yaml` uses the env var; the README
  documents the SOPS → `.env` → recreate flow.
- Rotating the Grafana admin password = update the SOPS secret, redeploy the
  `.env` value, recreate with a fresh volume (or CLI with a TTY).
- The same checklist applies to any new service added to the compose stack.
