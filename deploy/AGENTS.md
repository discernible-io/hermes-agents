# Hermes agents ops notes (IdentyClaw)

**Machine / agent config and secrets live in `../hermes-agents-app/`** (fleet
root + `homes/<profile>/`), never in this synced `hermes-agents` checkout.
This repo only ships installer/operator scripts, catalog drafts, and examples
(`deploy/env.example` → copy into the app dir).

| Concern | Where |
|---------|-------|
| Non-secrets (ports, hosts, deploy mode) | `hermes-agents-app/env.local` or `homes/<id>/env.local` |
| Secrets / gateway env | `hermes-agents-app/.env` or `homes/<id>/.env` |
| File secrets (NEAR, sidecar token) | `hermes-agents-app/secrets/` or `homes/<id>/secrets/` |
| Hermes config | `hermes-agents-app/config.yaml` or `homes/<id>/config.yaml` |

## Naming (glossary)

Stable labels for git refs — no branch renames.

| Role | Git / remote | Name |
|------|----------------|------|
| **Mainstream** | `upstream` → NousResearch/hermes-agent **`main`**; local **`main`** = read-only mirror | **Mainstream Hermes** (stock Hermes) |
| **Fork line** | `origin` → discernible-io/hermes-agents **`fleet/identyclaw`** | **IdentyClaw Fleet Hermes** |
| **Passport plugins** | discernible-io/**hermes-identyclaw** (separate repo) | **IdentyClaw packages** (not a Hermes core fork) |

Shorthand: **Fleet line** = `fleet/identyclaw` (the branch you sync, build, and roll out);
**mirror** = `main`. Fleet Hermes is mainstream Hermes plus this operator layer (`deploy/`,
catalog pins) — not a separate Hermes core fork.

Outsiders: we track **Mainstream Hermes** on `main` and ship **IdentyClaw Fleet Hermes** on
`fleet/identyclaw`.

## Passport core vs optional presence

| Capability | Catalog / plugin | When |
|------------|------------------|------|
| **Passport core** | `identyclaw-auth` (`packages/auth` ≥ 0.4.8) | Always for IdentyClaw identity |
| **Peer stack** | `identyclaw-auth` + `identyclaw-webhooks` (≥ 0.3.0) | RODiT `/hooks/*` **and** Passport A2A (A2A is folded into webhooks — do **not** also enable standalone `identyclaw-a2a`) |
| **Agent presence** | `identyclaw-auth` + `identyclaw-presence` | LiveKit/Anam face **and/or** Recall.ai Zoom/Teams/Meet join |

Presence was removed from auth. QR/MFSK codecs stay in auth (**Face ≠ proof**).

### Passport-only

```bash
hermes plugins install identyclaw-auth --enable
# or pin: discernible-io/hermes-identyclaw#packages/auth
```

No `identyclaw_presence_*` tools. CLI stays `hermes identyclaw …`.

### Presence-enabled (Mateo and similar)

```bash
hermes plugins install identyclaw-auth --enable
hermes plugins install identyclaw-presence --enable
# Staging pin if catalog not merged:
# hermes plugins install discernible-io/hermes-identyclaw#packages/presence \
#   --ref 1d1ff1de406b6b7cf185d2e7c8ef4e211d7ca094 --force --enable --yes-deps
```

Podman wrapper:

```bash
./deploy/hermes.sh -p <profile> identyclaw-presence-install
```

Enable the `identyclaw-presence` toolset on **cli** and messaging platforms this
agent uses (`platform_toolsets` in the profile `config.yaml`).

Presence CLI: `hermes presence <status|start|stop|speak> [--control-url URL]`  
(not `hermes identyclaw presence_status`).

Meeting join (Recall) once the worker control plane is live:

- Tool: `identyclaw_presence_start` with `channel=recall`, `meeting_url`, optional `bot_name`
- CLI: `hermes presence start --channel recall --meeting-url URL [--bot-name NAME]`

Smoke when URL unset: `hermes presence status` → stub with `channels: [livekit, recall]`.
Start a **new session** after install so the model sees the tools (gateway may
defer the tool surface).

### Env (in `../hermes-agents-app`, not this repo)

| Variable | Where | Notes |
|----------|-------|-------|
| `IDENTYCLAW_PRESENCE_CONTROL_URL` | Profile `.env` under `hermes-agents-app` (or `homes/<id>/.env`) only when pointing at the worker control plane | Unset → contract stub |
| `ANAM_*` / LiveKit API / `RECALL_*` secrets | **Never** in Hermes agent envs | Stay on livekitworker-idc |

Real `start|stop|speak|status` waits on livekitworker-idc **TODO item 14** and
`docs/PRESENCE-CONTROL-PLANE.md`.

### Catalog drafts

Staging YAMLs for Nous submission: [`plugin-catalog/`](plugin-catalog/)
(re-pin target SHA `627dec354e15d7d1cb7b77cd4aa87b041ec14d4e` — auth **0.4.12**, webhooks **0.3.3**, presence **0.1.4**).

### deploy/idcp

Symlink to `hermes-identyclaw/packages/auth` only. Do **not** vendor presence
under `deploy/`. Relative README links such as `../presence` resolve inside the
monorepo (`packages/presence`), not under `deploy/presence`.

## Repo topology + upstream sync (2026-12-10 consolidation)

- `main` = **pure mirror** of upstream (NousResearch/hermes-agent); it tracks
  `upstream/main`, and the upstream remote fetches ONLY main
  (`remote.upstream.fetch = +refs/heads/main:refs/remotes/upstream/main`).
- `fleet/identyclaw` = **the canonical fork line** — full upstream + this deploy
  layer + catalog pins current with the running fleet (auth 0.4.12,
  webhooks 0.3.3, presence 0.1.4 @ monorepo `627dec3`) + podman fixes (octal COPY --chmod;
  catalog tree-fallback). The only branch to work on.
- Sync: `deploy/sync-upstream.sh` — fetch → merge into fleet/identyclaw →
  auto-resolves the three known localized conflicts (AGENTS.md, README.md,
  .gitignore: upstream + re-injected fleet blocks) and aborts loudly on any
  conflict outside that set. Sync small and often; rollout is separate and
  operator-gated.
- Rollout: `deploy/rollout-image.sh --capture` (once, on the RUNNING fleet)
  then `deploy/rollout-image.sh` (build → recreate per island → verify).
  `deploy/recreate-gateway.sh <name> <image>` recreates one container from the
  captured inspect and preserves pod membership, env, binds and the
  image-then-Cmd argument order. Verify anything with `deploy/fleet-verify.sh`
  (exit code = failures).
- Recreate lessons, each of which cost an outage on 2026-12-10: pod members
  MUST rejoin via `--pod` (`--network container:` is invalid for them); the
  image argument goes BEFORE the Cmd args; tar deploys extract under the
  SOURCE dir name — rename before restarting anything; a self-built image
  without git-provenance stamps as `vunknown`.
