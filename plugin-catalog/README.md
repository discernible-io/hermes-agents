# IdentyClaw catalog drafts (staging)

Staging copies of Hermes plugin-catalog entries for
[NousResearch/hermes-agent](https://github.com/NousResearch/hermes-agent)
`plugin-catalog/`. Submit via PR to that repo; this directory is **not** loaded
by stock Hermes.

| Entry | Package | Role |
|-------|---------|------|
| [`identyclaw-auth.yaml`](identyclaw-auth.yaml) | `packages/auth` | Passport core (enroll, sidecar, HOLA, filesign, QR/MFSK) |
| [`identyclaw-presence.yaml`](identyclaw-presence.yaml) | `packages/presence` | Optional LiveKit/Anam agent-face (thin HTTP client) |

Pinned to monorepo commit `3a45ad1bcc11a2ac791f3cb7820eed41b8abbd1a`
([hermes-identyclaw](https://github.com/discernible-io/hermes-identyclaw)).

**Passport vs presence:** install `identyclaw-auth` alone for Passport. Install
`identyclaw-presence` only when an agent needs agent-face. Face ≠ proof. Never
put `ANAM_*` / LiveKit API secrets in Hermes — those stay on
[livekitworker-idc](https://github.com/discernible-io/livekitworker-idc)
(TODO item 14 + `docs/PRESENCE-CONTROL-PLANE.md`).

Disclosure source of truth:
[`hermes-identyclaw/docs/catalog-disclosures.md`](https://github.com/discernible-io/hermes-identyclaw/blob/main/docs/catalog-disclosures.md).
