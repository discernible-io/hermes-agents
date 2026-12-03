#!/usr/bin/env python3
"""Merge IdentyClaw peer plugin enablement into Hermes config.yaml.

Path A (2026-12): identyclaw-a2a runs beside bundled platforms/a2a — no
tools.override, do not disable platforms/a2a for Passport.

Never append a second top-level plugins:/platforms: block — YAML last-wins
would wipe Telegram/webhook settings.
"""
from __future__ import annotations

import re
import sys
from pathlib import Path

try:
    import yaml
except ImportError:
    print(
        "pyyaml missing — enable identyclaw-auth + identyclaw-a2a + identyclaw-webhooks in config.yaml manually",
        file=sys.stderr,
    )
    raise SystemExit(0)

MARKER = "# identyclaw-peer (managed by hermes.sh identyclaw-peer-install)"


def first_mapping_block(src: str, key: str):
    m = re.search(rf"(?ms)^{re.escape(key)}:\n(.*?)(?=^[a-zA-Z_][\w-]*:|\Z)", src)
    if not m:
        return None
    try:
        return (yaml.safe_load(f"{key}:\n{m.group(1)}") or {}).get(key)
    except Exception:
        return None


def main() -> int:
    if len(sys.argv) != 2:
        print(f"usage: {sys.argv[0]} <hermes-app-dir>", file=sys.stderr)
        return 2
    app = Path(sys.argv[1])
    cfg = app / "config.yaml"
    if not cfg.is_file():
        print(f"skip config enablement — missing {cfg}")
        return 0

    text = cfg.read_text()
    data = yaml.safe_load(text) or {}
    if not isinstance(data, dict):
        print(f"skip config enablement — {cfg} root is not a mapping", file=sys.stderr)
        return 0

    # Recover first platforms map if a prior append duplicated top-level keys.
    if len(re.findall(r"(?m)^platforms:\s*$", text)) > 1:
        first = first_mapping_block(text, "platforms")
        if isinstance(first, dict):
            merged = dict(first)
            merged.update(data.get("platforms") or {})
            data["platforms"] = merged

    plugins = data.setdefault("plugins", {})
    if not isinstance(plugins, dict):
        plugins = {}
        data["plugins"] = plugins
    enabled = plugins.setdefault("enabled", [])
    if not isinstance(enabled, list):
        enabled = []
        plugins["enabled"] = enabled
    # Drop legacy install-dir id (yaml name a2a-platform hits bundled platforms/a2a).
    while "a2a-platform" in enabled:
        enabled.remove("a2a-platform")
    for name in ("identyclaw-auth", "identyclaw-a2a", "identyclaw-webhooks"):
        if name not in enabled:
            enabled.append(name)

    disabled = plugins.setdefault("disabled", [])
    if not isinstance(disabled, list):
        disabled = []
        plugins["disabled"] = disabled
    # Path A: keep bundled platforms/a2a; strip accidental non-plugin junk
    # (e.g. docker_volumes paths previously leaked into disabled).
    cleaned = []
    for item in disabled:
        s = str(item).strip()
        if not s or s.startswith("/") or ":" in s:
            continue
        if s in {"platforms/a2a", "a2a-platform"}:
            continue
        if s not in cleaned:
            cleaned.append(s)
    plugins["disabled"] = cleaned

    entries = plugins.setdefault("entries", {})
    if not isinstance(entries, dict):
        entries = {}
        plugins["entries"] = entries
    entries.pop("a2a-platform", None)
    for plug_id in ("identyclaw-auth", "identyclaw-a2a", "identyclaw-webhooks"):
        entry = entries.setdefault(plug_id, {})
        if not isinstance(entry, dict):
            entry = {}
            entries[plug_id] = entry
        entry["enabled"] = True
        # Path A: no tools.override — platform beside core a2a.
        entry.pop("allow_tool_override", None)
        caps = entry.get("granted_capabilities")
        if isinstance(caps, list):
            caps = [c for c in caps if c != "tools.override"]
            if caps:
                entry["granted_capabilities"] = caps
            else:
                entry.pop("granted_capabilities", None)
        else:
            entry.pop("granted_capabilities", None)

    platforms = data.setdefault("platforms", {})
    if not isinstance(platforms, dict):
        platforms = {}
        data["platforms"] = platforms
    # Bundled platforms/a2a plugin stays enabled for stock a2a_* tools, but its
    # inbound listener must yield A2A_PORT to platform identyclaw_a2a (nginx /a2a).
    a2a_plat = platforms.setdefault("a2a", {})
    if not isinstance(a2a_plat, dict):
        a2a_plat = {}
        platforms["a2a"] = a2a_plat
    a2a_plat["enabled"] = False
    ic_plat = platforms.setdefault("identyclaw_a2a", {})
    if not isinstance(ic_plat, dict):
        ic_plat = {}
        platforms["identyclaw_a2a"] = ic_plat
    ic_plat["enabled"] = True
    ih = platforms.setdefault("identyclaw_hooks", {})
    if not isinstance(ih, dict):
        ih = {}
        platforms["identyclaw_hooks"] = ih
    ih["enabled"] = True

    out = yaml.safe_dump(data, sort_keys=False, default_flow_style=False)
    if MARKER not in out:
        out = out.rstrip() + f"\n\n{MARKER}\n"
    if not out.endswith("\n"):
        out += "\n"
    cfg.write_text(out)
    print(f"Merged identyclaw-peer Path A plugin enablement into {cfg}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
