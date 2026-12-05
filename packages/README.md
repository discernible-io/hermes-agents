# IdentyClaw plugins

Prefer the monorepo
[discernible-io/hermes-identyclaw](https://github.com/discernible-io/hermes-identyclaw)
(`packages/*`) with catalog names. Standalone `hermes-identyclaw-*` repos are
archived fallbacks only.

| Catalog name | Monorepo subdir | Role |
|--------------|-----------------|------|
| `identyclaw-auth` | `packages/auth` (≥ 0.4.7) | Passport core: `hermes identyclaw` + sidecar + skill + QR/MFSK |
| `identyclaw-presence` | `packages/presence` (0.1.0) | Optional LiveKit/Anam face (`hermes presence …`) |
| `identyclaw-a2a` | `packages/a2a` | Passport A2A beside core `platforms/a2a` |
| `identyclaw-webhooks` | `packages/webhooks` | RODiT `/hooks/*` |

`deploy/idcp` → `../hermes-identyclaw/packages/auth` (symlink). Presence is
**not** under `deploy/`. Override with `IDENTYCLAW_AUTH_DIR`,
`IDENTYCLAW_PRESENCE_DIR`, `IDENTYCLAW_A2A_DIR`, `IDENTYCLAW_WEBHOOKS_DIR`, or
`IDENTYCLAW_MONOREPO_DIR`.

Staging catalog YAMLs: [`../plugin-catalog/`](../plugin-catalog/).

## Existing Hermes agent (official CLI)

```bash
export HERMES_HOME="${HERMES_HOME:-$HOME/.hermes}"
# Passport-only:
hermes plugins install identyclaw-auth --enable
hermes identyclaw install-deps
# Face-enabled (e.g. Mateo) — both plugins:
hermes plugins install identyclaw-presence --enable
# Peer stack:
bash "$HERMES_HOME/plugins/identyclaw-auth/scripts/install-stock-hermes.sh" \
  --a2a-public-url "https://YOUR.PUBLIC.HOST"
```

Or via this umbrella:

```bash
./install.sh                 # Passport core
./install.sh --peer          # + a2a + webhooks
./install.sh --presence      # + presence
./install.sh --local --peer --presence --fetch
```

## Podman wrapper (this host)

```bash
./deploy/hermes.sh identyclaw-peer-install
./deploy/hermes.sh identyclaw-presence-install   # face agents only
./deploy/hermes.sh start
```

## Layout after install

| Path | Role |
|------|------|
| `$HERMES_HOME/secrets/near-credentials/` | NEAR key JSON (`install-deps` / `enroll`) |
| `$HERMES_HOME/secrets/identyclaw/` | Per-host JWT cache (never print to the model) |
| `$HERMES_HOME/plugins/identyclaw-auth/` | Passport core + Node sidecar |
| `$HERMES_HOME/plugins/identyclaw-presence/` | Optional face client only |
| `$HERMES_HOME/plugins/identyclaw-a2a/` | Peer stack |
| `$HERMES_HOME/plugins/identyclaw-webhooks/` | Peer stack |

HMAC `/webhooks/{route}` is unchanged. Signed ingress is `/hooks/wake` and `/hooks/agent`.
Env for face: `IDENTYCLAW_PRESENCE_CONTROL_URL` only — never `ANAM_*` / LiveKit API secrets.
