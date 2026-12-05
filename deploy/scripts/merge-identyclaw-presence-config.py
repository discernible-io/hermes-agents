#!/usr/bin/env python3
"""Enable identyclaw-auth + identyclaw-presence in Hermes config.yaml.

Passport core is auth alone. Presence is optional agent-face (LiveKit/Anam
HTTP client). Does not touch A2A / webhooks peer enablement.
"""
from __future__ import annotations

import sys
from pathlib import Path

try:
    import yaml
except ImportError:
    print(
        "pyyaml missing — enable identyclaw-auth + identyclaw-presence in config.yaml manually",
        file=sys.stderr,
    )
    raise SystemExit(0)

MARKER = "# identyclaw-presence (managed by hermes.sh identyclaw-presence-install)"


def main() -> int:
    if len(sys.argv) != 2:
        print(f"usage: {sys.argv[0]} <hermes-app-dir>", file=sys.stderr)
        return 2
    app = Path(sys.argv[1])
    cfg = app / "config.yaml"
    if not cfg.is_file():
        print(f"skip config enablement — missing {cfg}")
        return 0

    data = yaml.safe_load(cfg.read_text()) or {}
    if not isinstance(data, dict):
        print(f"skip config enablement — {cfg} root is not a mapping", file=sys.stderr)
        return 0

    plugins = data.setdefault("plugins", {})
    if not isinstance(plugins, dict):
        plugins = {}
        data["plugins"] = plugins
    enabled = plugins.setdefault("enabled", [])
    if not isinstance(enabled, list):
        enabled = []
        plugins["enabled"] = enabled
    for name in ("identyclaw-auth", "identyclaw-presence"):
        if name not in enabled:
            enabled.append(name)

    entries = plugins.setdefault("entries", {})
    if not isinstance(entries, dict):
        entries = {}
        plugins["entries"] = entries
    for plug_id in ("identyclaw-auth", "identyclaw-presence"):
        entry = entries.setdefault(plug_id, {})
        if not isinstance(entry, dict):
            entry = {}
            entries[plug_id] = entry
        entry["enabled"] = True

    out = yaml.safe_dump(data, sort_keys=False, default_flow_style=False)
    if MARKER not in out:
        out = out.rstrip() + f"\n\n{MARKER}\n"
    if not out.endswith("\n"):
        out += "\n"
    cfg.write_text(out)
    print(f"Merged identyclaw-presence enablement into {cfg}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
