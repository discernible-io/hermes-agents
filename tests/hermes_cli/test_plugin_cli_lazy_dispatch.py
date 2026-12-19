"""Plugin CLI dispatch loads only the plugin that declared the command."""

from __future__ import annotations

import os
import subprocess
import sys
from pathlib import Path

import pytest

import hermes_yaml as yaml

from hermes_cli.plugin_cli_index import (
    declared_plugin_cli_commands,
    invalidate_plugin_cli_index,
)
from hermes_cli.plugins import (
    PluginManager,
    _reset_plugin_managers_for_tests,
    load_plugin_cli_command,
)
from hermes_cli.plugins_discovery import scan_directory

REPO_ROOT = Path(__file__).resolve().parents[2]


def _write_plugin(base: Path, name: str, *, cli_name: str | None, marker: Path | None = None, declare: bool = True):
    plugin_dir = base / name
    plugin_dir.mkdir(parents=True, exist_ok=True)
    manifest = {
        "name": name,
        "version": "0.1.0",
        "description": f"{name} plugin",
        "manifest_version": 2,
    }
    if declare and cli_name:
        manifest["provides_cli"] = [cli_name]
    (plugin_dir / "plugin.yaml").write_text(yaml.safe_dump(manifest), encoding="utf-8")
    marker_line = (
        f"    open({str(marker)!r}, 'w', encoding='utf-8').write({name!r})\n" if marker is not None else ""
    )
    cli = cli_name or name
    (plugin_dir / "__init__.py").write_text(
        "def register(ctx):\n"
        f"{marker_line}"
        "    ctx.register_cli_command(\n"
        f"        name={cli!r},\n"
        f"        help={cli!r},\n"
        "        setup_fn=lambda parser: None,\n"
        "        handler_fn=lambda args: print('ok-' + " + repr(cli) + "),\n"
        "    )\n",
        encoding="utf-8",
    )
    return plugin_dir


def _enable(home: Path, names: list[str]) -> None:
    (home / "config.yaml").write_text(yaml.safe_dump({"plugins": {"enabled": names}}), encoding="utf-8")


@pytest.fixture
def hermes_home(tmp_path, monkeypatch):
    home = tmp_path / "hermes_home"
    (home / "plugins").mkdir(parents=True)
    bundled = tmp_path / "empty-bundled"
    bundled.mkdir()
    monkeypatch.setenv("HERMES_HOME", str(home))
    monkeypatch.setenv("HERMES_ENABLE_PROJECT_PLUGINS", "0")
    monkeypatch.setenv("HERMES_BUNDLED_PLUGINS", str(bundled))
    invalidate_plugin_cli_index()
    _reset_plugin_managers_for_tests()
    yield home
    invalidate_plugin_cli_index()
    _reset_plugin_managers_for_tests()


def test_provides_cli_is_parsed_from_manifest(hermes_home):
    _write_plugin(hermes_home / "plugins", "alpha", cli_name="alpha-cli")
    manifests = {m.name: m for m in scan_directory(hermes_home / "plugins", "user")}
    assert manifests["alpha"].provides_cli == ["alpha-cli"]


def test_index_maps_declared_cli_without_importing(hermes_home, tmp_path):
    marker = tmp_path / "imported-alpha"
    _write_plugin(hermes_home / "plugins", "alpha", cli_name="alpha-cli", marker=marker)
    _enable(hermes_home, ["alpha"])
    commands = declared_plugin_cli_commands()
    assert "alpha-cli" in commands
    assert commands["alpha-cli"].plugin_key == "alpha"
    assert not marker.exists()


def test_load_cli_command_plugin_imports_only_the_owner(hermes_home, tmp_path):
    alpha_marker = tmp_path / "imported-alpha"
    beta_marker = tmp_path / "imported-beta"
    _write_plugin(hermes_home / "plugins", "alpha", cli_name="alpha-cli", marker=alpha_marker)
    _write_plugin(hermes_home / "plugins", "beta", cli_name="beta-cli", marker=beta_marker)
    _enable(hermes_home, ["alpha", "beta"])

    assert load_plugin_cli_command("alpha-cli") is True
    assert alpha_marker.exists()
    assert not beta_marker.exists()

    manager = PluginManager()
    # The process manager loaded alpha; a fresh manager is undiscovered until asked.
    from hermes_cli.plugins import get_plugin_manager

    live = get_plugin_manager()
    assert "alpha-cli" in live._cli_commands
    assert live._discovered is False
    assert "beta" not in live._plugins
    del manager


def test_undeclared_cli_command_still_loads_via_full_discovery(hermes_home, tmp_path, monkeypatch):
    marker = tmp_path / "imported-legacy"
    _write_plugin(
        hermes_home / "plugins", "legacy", cli_name="legacy-cli", marker=marker, declare=False,
    )
    _enable(hermes_home, ["legacy"])
    monkeypatch.setattr(sys, "argv", ["hermes", "legacy-cli"])

    from hermes_cli.main import _build_cli_parser, _parse_cli_args

    parser, subparsers = _build_cli_parser()
    args = _parse_cli_args(parser, subparsers, ["legacy-cli"])
    assert args.command == "legacy-cli"
    assert marker.exists()


def test_declared_cli_help_does_not_import_unrelated_plugins(hermes_home, tmp_path):
    alpha_marker = tmp_path / "imported-alpha"
    beta_marker = tmp_path / "imported-beta"
    _write_plugin(hermes_home / "plugins", "alpha", cli_name="alpha-cli", marker=alpha_marker)
    _write_plugin(hermes_home / "plugins", "beta", cli_name="beta-cli", marker=beta_marker)
    _enable(hermes_home, ["alpha", "beta"])

    env = dict(os.environ)
    env["HERMES_HOME"] = str(hermes_home)
    env["HERMES_BUNDLED_PLUGINS"] = os.environ["HERMES_BUNDLED_PLUGINS"]
    env["HERMES_ENABLE_PROJECT_PLUGINS"] = "0"
    env["PYTHONPATH"] = str(REPO_ROOT)
    proc = subprocess.run(
        [sys.executable, "-m", "hermes_cli.main", "alpha-cli", "--help"],
        cwd=str(REPO_ROOT),
        env=env,
        capture_output=True,
        text=True,
        timeout=60,
        check=False,
    )
    diagnostics = (proc.returncode, proc.stdout[-2000:], proc.stderr[-2000:])
    assert proc.returncode == 0, diagnostics
    assert "alpha-cli" in proc.stdout
    assert alpha_marker.exists()
    assert not beta_marker.exists()
