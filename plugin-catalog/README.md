# IdentyClaw catalog drafts (staging)

Staging copies of Hermes plugin-catalog entries for
[NousResearch/hermes-agent](https://github.com/NousResearch/hermes-agent)
`plugin-catalog/`. Submit via PR to that repo; this directory is **not** loaded
by stock Hermes.

| Entry | Package | Role |
|-------|---------|------|
| [`identyclaw-auth.yaml`](identyclaw-auth.yaml) | `packages/auth` | Passport core (enroll, sidecar, HOLA, filesign, QR/MFSK) |
| [`identyclaw-presence.yaml`](identyclaw-presence.yaml) | `packages/presence` 0.1.1 | Optional LiveKit/Anam face + Recall meeting join |

Pinned to monorepo commit `967e9161576a9d373120cb810e13c4484aa00076`
([hermes-identyclaw](https://github.com/discernible-io/hermes-identyclaw)) —
auth **0.4.8**, webhooks **0.3.0** (Passport A2A folded in), presence **0.1.1**.
Do not also install standalone `identyclaw-a2a` when using webhooks ≥ 0.3.0.

**Passport vs presence:** install `identyclaw-auth` alone for Passport. Peer
ingress = auth + `identyclaw-webhooks`. Install `identyclaw-presence` only when
an agent needs agent-face or Recall.ai Zoom/Teams/Meet join. Face ≠ proof.
Never put `ANAM_*` / LiveKit / `RECALL_*` secrets in Hermes — those stay on
[livekitworker-idc](https://github.com/discernible-io/livekitworker-idc)
(TODO item 14 + `docs/PRESENCE-CONTROL-PLANE.md`).

Disclosure source of truth:
[`hermes-identyclaw/docs/catalog-disclosures.md`](https://github.com/discernible-io/hermes-identyclaw/blob/main/docs/catalog-disclosures.md).
