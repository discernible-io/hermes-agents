"""Import-free index of plugin CLI command names declared in ``plugin.yaml``.

``hermes <plugin-command>`` used to import every enabled plugin just to learn
which one registered that argparse name. Manifests now declare ``provides_cli``,
so dispatch can map the first positional token to one plugin and load only that
plugin. The index is rebuilt from manifests when the plugin tree or enable lists
change; a JSON cache under ``$HERMES_HOME/cache`` avoids repeating the scan.
"""

from __future__ import annotations

import hashlib
import json
import logging
from dataclasses import dataclass
from pathlib import Path
from typing import Optional

from hermes_constants import get_hermes_home
from hermes_cli.plugins_discovery import (
    _get_disabled_plugins,
    _get_enabled_plugins,
    collect_directory_manifests,
    discover_entrypoint_manifests,
    gate_manifest,
    resolve_manifest_winners,
)
from hermes_cli.plugins_manifest import PluginManifest, manifest_key, normalize_cli_names

logger = logging.getLogger("hermes_cli.plugins")

_CACHE_VERSION = 3
_INDEX_CACHE: dict[str, "PluginCliIndex"] = {}


@dataclass(frozen=True)
class PluginCliCommand:
    """One declared top-level ``hermes <name>`` command."""

    name: str
    plugin_key: str
    plugin_name: str
    help: str
    description: str
    kind: str
    source: str
    path: Optional[str]
    # The winning manifest's file (plugin.yaml|.yml) for directory plugins —
    # lets dispatch parse ONLY the owner's manifest instead of re-collecting
    # every plugin on each invocation. None for entry-point/portable plugins.
    manifest_file: Optional[str] = None


@dataclass(frozen=True)
class PluginCliIndex:
    """Declared CLI commands for the active profile, keyed by command name."""

    commands: dict[str, PluginCliCommand]
    signature: str


def _cache_path() -> Path:
    return get_hermes_home() / "cache" / "plugin-cli-index.json"


def _manifest_stamp(manifest: PluginManifest) -> tuple:
    path = Path(manifest.path) / "plugin.yaml" if manifest.path else None
    if path is None or not path.is_file():
        alt = Path(manifest.path) / "plugin.yml" if manifest.path else None
        path = alt if alt is not None and alt.is_file() else None
    try:
        stat = path.stat() if path is not None else None
    except OSError:
        stat = None
    return (
        manifest_key(manifest),
        manifest.source,
        str(path) if path is not None else (manifest.path or ""),
        None if stat is None else stat.st_mtime_ns,
        None if stat is None else stat.st_size,
        tuple(normalize_cli_names(manifest.provides_cli)),
    )


def _entrypoint_stamps() -> list[tuple]:
    """Cheap identity of entry-point plugins (no yaml, no source classification)."""
    from hermes_cli.plugins_discovery import _select_entry_point_group, ENTRY_POINTS_GROUP
    try:
        eps = __import__("importlib.metadata", fromlist=["entry_points"]).entry_points()
    except Exception:
        return []
    stamps = []
    for ep in _select_entry_point_group(eps, ENTRY_POINTS_GROUP):
        try:
            dist = getattr(ep, "dist", None)
            stamps.append((str(ep.name), str(ep.value), str(getattr(dist, "version", "") or "")))
        except Exception:
            continue
    return stamps


def _stat_signature() -> str:
    """Parse-free cache signature: file stats over the discovery roots.

    The old flow collected and ruamel-parsed every manifest just to compute the
    signature it needed to *check* the cache — the cache never avoided the
    ~2s scan. This one stats the same files (walk is shared with
    :func:`scan_directory` via :func:`manifest_file_stamps`), so a hit costs
    directory stats only, and any install/remove/edit changes mtime or the
    file set, invalidating immediately.
    """
    from hermes_cli.plugins_discovery import manifest_file_stamps

    enabled = _get_enabled_plugins()
    payload = {
        "v": _CACHE_VERSION,
        "kind": "stat",
        "enabled": None if enabled is None else sorted(enabled),
        "disabled": sorted(_get_disabled_plugins()),
        "files": manifest_file_stamps(),
        "entrypoints": _entrypoint_stamps(),
    }
    blob = json.dumps(payload, separators=(",", ":"), sort_keys=True).encode("utf-8")
    return hashlib.sha256(blob).hexdigest()


def _index_signature(manifests: list[PluginManifest]) -> str:
    enabled = _get_enabled_plugins()
    payload = {
        "v": _CACHE_VERSION,
        "enabled": None if enabled is None else sorted(enabled),
        "disabled": sorted(_get_disabled_plugins()),
        "manifests": [_manifest_stamp(m) for m in manifests],
    }
    blob = json.dumps(payload, separators=(",", ":"), sort_keys=True).encode("utf-8")
    return hashlib.sha256(blob).hexdigest()


def _help_text(manifest: PluginManifest) -> str:
    label = (manifest.description or "").strip().splitlines()
    first = label[0].strip() if label else ""
    return first or f"Commands from the {manifest.name} plugin"


def _build_index(manifests: list[PluginManifest], signature: str) -> PluginCliIndex:
    winners = resolve_manifest_winners(manifests)
    disabled, enabled = _get_disabled_plugins(), _get_enabled_plugins()
    keys = frozenset(winners)
    commands: dict[str, PluginCliCommand] = {}
    for key, manifest in winners.items():
        names = normalize_cli_names(manifest.provides_cli)
        if not names:
            continue
        verdict = gate_manifest(manifest, disabled, enabled, keys)
        if verdict.action not in {"load", "load_now", "defer"}:
            continue
        help_text = _help_text(manifest)
        manifest_file = None
        if manifest.source in {"user", "project", "bundled"} and manifest.path:
            plugin_dir = Path(manifest.path)
            manifest_file = next(
                (str(f) for f in (plugin_dir / "plugin.yaml", plugin_dir / "plugin.yml") if f.is_file()),
                None,
            )
        for name in names:
            commands[name] = PluginCliCommand(
                name=name,
                plugin_key=key,
                plugin_name=manifest.name,
                help=help_text,
                description=manifest.description or "",
                kind=manifest.kind,
                source=manifest.source,
                path=manifest.path,
                manifest_file=manifest_file,
            )
    return PluginCliIndex(commands=commands, signature=signature)


def _read_cache(signature: str) -> Optional[PluginCliIndex]:
    path = _cache_path()
    try:
        blob = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError, UnicodeError):
        return None
    if not isinstance(blob, dict) or blob.get("version") != _CACHE_VERSION:
        return None
    if blob.get("signature") != signature:
        return None
    raw_commands = blob.get("commands")
    if not isinstance(raw_commands, dict):
        return None
    commands: dict[str, PluginCliCommand] = {}
    for name, item in raw_commands.items():
        if not isinstance(name, str) or not isinstance(item, dict):
            return None
        try:
            commands[name] = PluginCliCommand(
                name=name,
                plugin_key=str(item["plugin_key"]),
                plugin_name=str(item["plugin_name"]),
                help=str(item.get("help") or ""),
                description=str(item.get("description") or ""),
                kind=str(item.get("kind") or "standalone"),
                source=str(item.get("source") or ""),
                path=item.get("path"),
                manifest_file=item.get("manifest_file"),
            )
        except KeyError:
            return None
    return PluginCliIndex(commands=commands, signature=signature)


def _write_cache(index: PluginCliIndex) -> None:
    path = _cache_path()
    payload = {
        "version": _CACHE_VERSION,
        "signature": index.signature,
        "commands": {
            name: {
                "plugin_key": cmd.plugin_key,
                "plugin_name": cmd.plugin_name,
                "help": cmd.help,
                "description": cmd.description,
                "kind": cmd.kind,
                "source": cmd.source,
                "path": cmd.path,
                "manifest_file": cmd.manifest_file,
            }
            for name, cmd in index.commands.items()
        },
    }
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        tmp = path.with_suffix(".tmp")
        tmp.write_text(json.dumps(payload, indent=2, sort_keys=True) + "\n", encoding="utf-8")
        tmp.replace(path)
    except OSError:
        logger.debug("Could not write plugin CLI index cache at %s", path, exc_info=True)


def collect_cli_manifests() -> list[PluginManifest]:
    """Directory + entry-point manifests, import-free, in discovery precedence order."""
    manifests = collect_directory_manifests()
    directory_keys = {manifest_key(m) for m in manifests}
    manifests.extend(
        m for m in discover_entrypoint_manifests() if manifest_key(m) not in directory_keys
    )
    return manifests


def declared_plugin_cli_index(*, use_cache: bool = True) -> PluginCliIndex:
    """Return the declared plugin CLI index for the active ``HERMES_HOME``.

    Stat-first: the parse-free signature is checked against the in-process and
    disk caches before a single manifest is read; only a miss pays the scan.
    """
    home_key = str(get_hermes_home())
    signature = _stat_signature()
    cached = _INDEX_CACHE.get(home_key)
    if cached is not None and cached.signature == signature:
        return cached
    if use_cache:
        disk = _read_cache(signature)
        if disk is not None:
            _INDEX_CACHE[home_key] = disk
            return disk
    manifests = collect_cli_manifests()
    index = _build_index(manifests, signature)
    _INDEX_CACHE[home_key] = index
    if use_cache:
        _write_cache(index)
    return index


def declared_plugin_cli_commands() -> dict[str, PluginCliCommand]:
    return declared_plugin_cli_index().commands


def plugin_cli_command_owner(command_name: str) -> Optional[PluginCliCommand]:
    return declared_plugin_cli_commands().get(command_name)


def invalidate_plugin_cli_index() -> None:
    """Drop the in-process index; the next lookup rebuilds from manifests."""
    _INDEX_CACHE.clear()
