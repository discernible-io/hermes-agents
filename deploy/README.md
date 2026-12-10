# IdentyClaw for Hermes

Umbrella repo: rootless Podman operator (`deploy/`) plus helpers for
[IdentyClaw Passport](https://purchase.identyclaw.com) on stock
[Nous Research Hermes Agent](https://github.com/NousResearch/hermes-agent).

Passport plugins live in the
[hermes-identyclaw](https://github.com/discernible-io/hermes-identyclaw)
monorepo (catalog `subdir` pins). Hermes core stays upstream — install with the
official Hermes CLI:
[Plugins](https://hermes-agent.nousresearch.com/docs/user-guide/features/plugins).

| Piece | Source |
|---|---|
| Passport core | `identyclaw-auth` → `packages/auth` (≥ 0.4.7; QR/MFSK stay here) |
| Optional face | `identyclaw-presence` → `packages/presence` (0.1.0; LiveKit/Anam HTTP client) |
| Webhooks | `identyclaw-webhooks` → `packages/webhooks` |
| A2A | `identyclaw-a2a` → `packages/a2a` |
| Catalog drafts | [`plugin-catalog/`](plugin-catalog/) (Nous submission staging) |
| Ops notes | [`AGENTS.md`](AGENTS.md) |
| [`install.sh`](install.sh) | Optional one-shot installer into `$HERMES_HOME` |
| [`deploy/`](deploy/README.md) | Optional Podman operator for this host |

**Passport ≠ presence.** Install auth alone for identity. Install presence only
when an agent needs LiveKit/Anam face (e.g. Mateo). Face ≠ proof. Never put
`ANAM_*` / LiveKit API secrets in Hermes agent envs.

## Install on an existing Hermes agent (official Nous CLI)

Prerequisite: Hermes already installed from
[NousResearch/hermes-agent](https://github.com/NousResearch/hermes-agent)
([docs](https://hermes-agent.nousresearch.com/)). `$HERMES_HOME` defaults to
`~/.hermes`.

### Tier 1 — Passport core (client)

```bash
hermes plugins install identyclaw-auth --enable
# or: hermes plugins install discernible-io/hermes-identyclaw#packages/auth --enable
hermes identyclaw install-deps
# Mint Passport at https://purchase.identyclaw.com (recipient = printed account_id)
hermes identyclaw ensure_session
hermes identyclaw me
```

No `identyclaw_presence_*` tools. Optional docs MCP:
`hermes mcp add IdentyClawDocs --url https://api.identyclaw.com/mcp`

### Optional — agent-face (presence)

```bash
hermes plugins install identyclaw-presence --enable
# or: discernible-io/hermes-identyclaw#packages/presence
# optional: IDENTYCLAW_PRESENCE_CONTROL_URL=http://127.0.0.1:PORT
hermes presence status   # NOT: hermes identyclaw presence_status
```

Unset control URL → contract stub until livekitworker-idc TODO item 14 /
`docs/PRESENCE-CONTROL-PLANE.md`.

### Tier 2 — Be a Passport peer (A2A + signed /hooks/*)

Requires Tier 1 with the auth sidecar healthy on `:9910`:

```bash
hermes identyclaw sidecar start
hermes plugins install identyclaw-a2a --enable
hermes plugins install identyclaw-webhooks --enable
```

`identyclaw-a2a` registers platform `identyclaw_a2a` and `identyclaw_a2a_*` tools
**beside** bundled `platforms/a2a` (no `tools.override`). Configure peers under
`a2a_agents`. Ingress is **authn-open** (any valid Passport JWT may converse);
elevated methods use `A2A_PEER_TIERS` (`A2A_TRUSTED_PEERS` is a deprecated alias
for the trusted tier).

```bash
hermes plugins list
hermes plugins capabilities identyclaw-a2a
hermes identyclaw sidecar status
```

HMAC `/webhooks/{route}` is unchanged. Signed ingress is `/hooks/wake` and
`/hooks/agent`.

NixOS users can declare the same GitHub sources via
[`extraPlugins`](https://hermes-agent.nousresearch.com/docs/getting-started/nix-setup)
instead of `hermes plugins install`.

### Optional: one-shot helper from this umbrella

```bash
git clone https://github.com/discernible-io/hermes-agents.git
cd hermes-agents
./install.sh                      # Passport core via hermes plugins install
./install.sh --peer               # + A2A + webhooks
./install.sh --presence           # + optional presence (face)
./install.sh --local --fetch --peer --presence
```

## Podman on this host

```bash
cd ~/hermes-agents
./hermes.sh init && ./hermes.sh setup
./hermes.sh identyclaw-peer-install       # Passport peer (no presence)
./hermes.sh identyclaw-presence-install   # face agents (auth + presence)
./hermes.sh start
```

Runtime state: `~/hermes-agents-app/` (`HERMES_APP_DIR`). See [`deploy/README.md`](deploy/README.md).

## What this repo does not do

- It does not vendor Hermes core or Anam/LiveKit SDKs.
- `deploy/idcp` is Passport auth only (symlink to `packages/auth`); presence is a separate plugin install.
- Passport replaces federated peer API keys, not model-provider keys.
- NEAR private keys, JWTs, and worker face secrets never go in git, skills, or chat.

<!-- discernible-io:product-links -->
## Links

Maintained by [Discernible](https://www.discernible.io/).

- **Product:** [discernible.io](https://www.discernible.io/)
- **Get a Passport:** [purchase.identyclaw.com](https://purchase.identyclaw.com) (buy once — no subscription)
- **Verify HOLA:** [verify.identyclaw.com](https://verify.identyclaw.com)
<!-- /discernible-io:product-links -->
