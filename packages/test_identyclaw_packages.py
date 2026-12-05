"""Checks for the hermes-agents umbrella after the monorepo Passport split."""

from __future__ import annotations

import json
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]
PARENT = REPO.parent
MONOREPO = PARENT / "hermes-identyclaw"


def _mono(sub: str) -> Path:
    return MONOREPO / "packages" / sub


def test_monorepo_packages_exist():
    assert MONOREPO.is_dir(), "expected sibling hermes-identyclaw monorepo"
    assert _mono("auth").is_dir()
    assert _mono("presence").is_dir()
    assert _mono("a2a").is_dir()
    assert _mono("webhooks").is_dir()


def test_auth_has_no_presence_tools():
    auth = (_mono("auth") / "plugin.yaml").read_text()
    assert "name: identyclaw-auth" in auth
    assert "version: 0.4.7" in auth or 'version: "0.4.7"' in auth
    assert "identyclaw_presence_" not in auth
    assert "identyclaw_encode_qr" in auth
    assert "identyclaw_encode_mfsk" in auth


def test_presence_plugin_surface():
    text = (_mono("presence") / "plugin.yaml").read_text()
    assert "name: identyclaw-presence" in text
    assert "version: 0.1.0" in text or 'version: "0.1.0"' in text
    for tool in (
        "identyclaw_presence_status",
        "identyclaw_presence_start",
        "identyclaw_presence_stop",
        "identyclaw_presence_speak",
    ):
        assert tool in text
    assert "IDENTYCLAW_PRESENCE_CONTROL_URL" in text
    # Disclosure may mention ANAM_/LiveKit; they must not be required/optional env.
    assert "name: ANAM_" not in text
    assert "name: LIVEKIT_" not in text
    assert text.count("optional_env:") == 1
    assert "IDENTYCLAW_PRESENCE_CONTROL_URL" in text.split("optional_env:", 1)[1]


def test_a2a_manifest_path_a():
    text = (_mono("a2a") / "plugin.yaml").read_text()
    assert "name: identyclaw-a2a" in text
    assert "requires_plugins" in text


def test_auth_is_hermes_plugin():
    root = _mono("auth")
    assert (root / "plugin.yaml").is_file()
    assert (root / "cli.py").is_file()
    assert (root / "scripts" / "install-stock-hermes.sh").is_file()


def test_webhooks_stay_off_hmac_routes():
    text = (_mono("webhooks") / "plugin.yaml").read_text()
    assert "HMAC" in text
    assert "/webhooks/{route}" in text


def test_auth_ships_skill():
    skill = _mono("auth") / "skills" / "identyclaw" / "SKILL.md"
    assert skill.is_file()
    body = skill.read_text()
    assert "identyclaw-presence" in body
    assert "Face ≠ proof" in body or "Face != proof" in body or "Face ≠ proof" in body


def test_deploy_idcp_symlink_points_at_monorepo_auth():
    link = REPO / "deploy" / "idcp"
    assert link.is_symlink()
    target = link.resolve()
    assert target == _mono("auth").resolve()
    assert (target / "bin" / "idcp.mjs").is_file()
    # Presence must not be vendored beside the auth symlink under deploy/.
    assert not (REPO / "deploy" / "presence").exists()


def test_catalog_drafts_pin_presence_split():
    cat = REPO / "plugin-catalog"
    auth = (cat / "identyclaw-auth.yaml").read_text()
    presence = (cat / "identyclaw-presence.yaml").read_text()
    assert "3a45ad1bcc11a2ac791f3cb7820eed41b8abbd1a" in auth
    assert "3a45ad1bcc11a2ac791f3cb7820eed41b8abbd1a" in presence
    assert "identyclaw_presence_" not in auth.split("capabilities:")[1].split("provides_hooks:")[0]
    assert "identyclaw_presence_status" in presence
    assert "IDENTYCLAW_PRESENCE_CONTROL_URL" in presence
    assert "ANAM_" not in presence or "never" in presence.lower()


def test_install_script_supports_presence_and_monorepo():
    text = (REPO / "install.sh").read_text()
    assert "hermes-identyclaw" in text
    assert "--presence" in text
    assert "identyclaw-presence" in text
    assert "IDENTYCLAW_PRESENCE_DIR" in text
    assert "packages/auth" in text


def test_nginx_renderer_includes_hooks_and_login():
    script = (REPO / "deploy" / "scripts" / "render-nginx-conf.sh").read_text()
    assert "/hooks/" in script
    assert "/api/login" in script
    assert "hermes_identyclaw_hooks" in script


def test_wake_normalize_contract():
    def _normalize_wake(raw: str) -> dict:
        try:
            payload = json.loads(raw)
        except Exception:
            return {"ok": False, "error": "invalid json"}
        if not isinstance(payload, dict):
            return {"ok": False, "error": "object required"}
        if isinstance(payload.get("text"), str) and payload["text"].strip():
            return {"ok": True, "text": payload["text"].strip(), "mode": "now"}
        return {"ok": False, "error": "text required"}

    assert _normalize_wake(json.dumps({"text": "ping"}))["ok"] is True
    assert _normalize_wake("{}")["ok"] is False
