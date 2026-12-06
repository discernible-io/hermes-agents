# IdentyClaw catalog drafts (staging)

Staging copies of Hermes plugin-catalog entries for
[NousResearch/hermes-agent](https://github.com/NousResearch/hermes-agent)
`plugin-catalog/`. Submit via PR to that repo; this directory is **not** loaded
by stock Hermes.

| Entry | Package | Role |
|-------|---------|------|
| [`identyclaw-auth.yaml`](identyclaw-auth.yaml) | `packages/auth` | Passport core (enroll, sidecar, HOLA, filesign, QR/MFSK) |
| [`identyclaw-presence.yaml`](identyclaw-presence.yaml) | `packages/presence` 0.1.1 | Optional LiveKit/Anam face + Recall meeting join |

Pinned to monorepo commit `1d1ff1de406b6b7cf185d2e7c8ef4e211d7ca094`
([hermes-identyclaw](https://github.com/discernible-io/hermes-identyclaw)).

**Passport vs presence:** install `identyclaw-auth` alone for Passport. Install
`identyclaw-presence` only when an agent needs agent-face or Recall.ai
Zoom/Teams/Meet join. Face ≠ proof. Never put `ANAM_*` / LiveKit / `RECALL_*`
secrets in Hermes — those stay on
[livekitworker-idc](https://github.com/discernible-io/livekitworker-idc)
(TODO item 14 + `docs/PRESENCE-CONTROL-PLANE.md`).

Disclosure source of truth:
[`hermes-identyclaw/docs/catalog-disclosures.md`](https://github.com/discernible-io/hermes-identyclaw/blob/main/docs/catalog-disclosures.md).
