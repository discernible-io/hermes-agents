#!/usr/bin/env bash
# Install IdentyClaw into an existing Hermes home (vanilla Hermes, not this Podman wrapper).
#
# Preferred path (stock Hermes Plugins CLI — catalog / monorepo subdir pins):
#   hermes plugins install identyclaw-auth --enable
#   hermes identyclaw install-deps
#   # optional face: hermes plugins install identyclaw-presence --enable
#   # Tier 2 peer:
#   bash "$HERMES_HOME/plugins/identyclaw-auth/scripts/install-stock-hermes.sh"
#
# This script wraps that when `hermes` is on PATH. With --local / without hermes,
# it copies monorepo packages (or --fetch clones) into $HERMES_HOME/plugins/.
#
# Plugin source (preferred):
#   https://github.com/discernible-io/hermes-identyclaw  (packages/{auth,presence,a2a,webhooks})
#
# Usage:
#   ./install.sh                 # Passport core via hermes plugins install (or local fallback)
#   ./install.sh --peer          # + A2A + signed /hooks/*
#   ./install.sh --presence      # + optional LiveKit/Anam face (identyclaw-presence)
#   ./install.sh --local --peer --presence  # sibling-copy install (no hermes plugins CLI)
#   ./install.sh --fetch --peer  # clone monorepo if missing, then local install
#   HERMES_HOME=/path ./install.sh --peer
#
# Requires: node + npm (Node ≥ 22.19). Does not start Hermes by itself.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PARENT="$(cd "${ROOT}/.." && pwd)"
HERMES_HOME="${HERMES_HOME:-${IDENTYCLAW_HOME:-$HOME/.hermes}}"
MODE=client
WITH_PRESENCE=0
ENABLE_CONFIG=1
FETCH=0
FORCE_LOCAL=0

MONOREPO_URL="${IDENTYCLAW_MONOREPO_REPO:-https://github.com/discernible-io/hermes-identyclaw.git}"
# Deprecated standalone fallbacks (archived):
AUTH_REPO_URL="${IDENTYCLAW_AUTH_REPO:-https://github.com/discernible-io/hermes-identyclaw-auth.git}"
A2A_REPO_URL="${IDENTYCLAW_A2A_REPO:-https://github.com/discernible-io/hermes-identyclaw-a2a.git}"
WEBHOOKS_REPO_URL="${IDENTYCLAW_WEBHOOKS_REPO:-https://github.com/discernible-io/hermes-identyclaw-webhook.git}"

usage() {
  sed -n '2,28p' "$0" | sed 's/^# \?//'
  cat <<EOF

Options:
  --client          Install auth plugin only (default; Passport core)
  --peer            Also install identyclaw-a2a + identyclaw-webhooks
  --presence        Also install identyclaw-presence (agent-face; Face ≠ proof)
  --fetch           Clone missing hermes-identyclaw monorepo into ${PARENT}/
  --local           Copy packages into \$HERMES_HOME/plugins (skip hermes plugins install)
  --no-enable       Install files but do not edit config.yaml (local mode only)
  -h, --help        Show this help

Environment:
  HERMES_HOME                 Target Hermes profile (default: ~/.hermes)
  IDENTYCLAW_HOME             Optional override preferred by idcp for secrets layout
  IDENTYCLAW_MONOREPO_DIR     Path to hermes-identyclaw checkout
  IDENTYCLAW_AUTH_DIR         Path to packages/auth (or legacy hermes-identyclaw-auth)
  IDENTYCLAW_PRESENCE_DIR     Path to packages/presence
  IDENTYCLAW_A2A_DIR          Path to packages/a2a
  IDENTYCLAW_WEBHOOKS_DIR     Path to packages/webhooks
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --client) MODE=client; shift ;;
    --peer) MODE=peer; shift ;;
    --presence) WITH_PRESENCE=1; shift ;;
    --fetch) FETCH=1; shift ;;
    --local) FORCE_LOCAL=1; shift ;;
    --no-enable) ENABLE_CONFIG=0; shift ;;
    -h|--help) usage; exit 0 ;;
    *)
      echo "Unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

die() { echo "error: $*" >&2; exit 1; }

require_cmds() {
  command -v node >/dev/null 2>&1 || die "node is required (Node ≥ 22.19)"
  command -v npm >/dev/null 2>&1 || die "npm is required"
}

resolve_monorepo() {
  if [[ -n "${IDENTYCLAW_MONOREPO_DIR:-}" && -d "${IDENTYCLAW_MONOREPO_DIR}/packages" ]]; then
    printf '%s' "$IDENTYCLAW_MONOREPO_DIR"
    return 0
  fi
  local sibling="${PARENT}/hermes-identyclaw"
  if [[ -d "${sibling}/packages" ]]; then
    printf '%s' "$sibling"
    return 0
  fi
  if [[ "$FETCH" == 1 ]]; then
    command -v git >/dev/null 2>&1 || die "git is required for --fetch"
    echo "Cloning ${MONOREPO_URL} → ${sibling} ..." >&2
    git clone --depth 1 "$MONOREPO_URL" "$sibling"
    printf '%s' "$sibling"
    return 0
  fi
  return 1
}

resolve_plugin_dir() {
  # Usage: resolve_plugin_dir <override> <monorepo-subdir> <git-url> <sibling-name>...
  local override="$1" sub="$2" url="$3"
  shift 3
  local names=("$@") name sibling tried=() mono
  if [[ -n "$override" ]]; then
    printf '%s' "$override"
    return 0
  fi
  if mono="$(resolve_monorepo)"; then
    if [[ -d "${mono}/packages/${sub}" ]]; then
      printf '%s' "${mono}/packages/${sub}"
      return 0
    fi
  fi
  for name in "${names[@]}"; do
    sibling="${PARENT}/${name}"
    tried+=("$sibling")
    if [[ -d "$sibling" ]]; then
      printf '%s' "$sibling"
      return 0
    fi
  done
  sibling="${PARENT}/$(basename "${url%.git}")"
  if [[ "$FETCH" == 1 ]]; then
    command -v git >/dev/null 2>&1 || die "git is required for --fetch"
    echo "Cloning ${url} → ${sibling} ..." >&2
    git clone --depth 1 "$url" "$sibling"
    printf '%s' "$sibling"
    return 0
  fi
  die "missing plugin checkout — tried monorepo packages/${sub} and: ${tried[*]} (set IDENTYCLAW_*_DIR or pass --fetch)"
}

use_hermes_plugins_cli() {
  [[ "$FORCE_LOCAL" == 0 ]] && command -v hermes >/dev/null 2>&1
}

install_auth_via_cli() {
  if [[ -d "${HERMES_HOME}/plugins/identyclaw-auth" ]]; then
    hermes plugins install identyclaw-auth --enable --force 2>/dev/null \
      || hermes plugins install discernible-io/hermes-identyclaw#packages/auth --enable --force 2>/dev/null \
      || hermes plugins enable identyclaw-auth 2>/dev/null || true
  else
    hermes plugins install identyclaw-auth --enable 2>/dev/null \
      || hermes plugins install discernible-io/hermes-identyclaw#packages/auth --enable
  fi
}

install_presence_via_cli() {
  if [[ -d "${HERMES_HOME}/plugins/identyclaw-presence" ]]; then
    hermes plugins install identyclaw-presence --enable --force 2>/dev/null \
      || hermes plugins install discernible-io/hermes-identyclaw#packages/presence --enable --force 2>/dev/null \
      || hermes plugins enable identyclaw-presence 2>/dev/null || true
  else
    hermes plugins install identyclaw-presence --enable 2>/dev/null \
      || hermes plugins install discernible-io/hermes-identyclaw#packages/presence --enable
  fi
}

install_via_hermes_cli() {
  export HERMES_HOME
  export PATH="${HERMES_HOME}/bin:${HOME}/.local/bin:${PATH}"

  echo "Installing via hermes plugins install (catalog / monorepo#packages/*) ..."
  install_auth_via_cli

  hermes identyclaw install-deps 2>/dev/null \
    || echo "Note: run 'hermes identyclaw install-deps' after Node deps if needed"

  if [[ "$WITH_PRESENCE" == 1 ]]; then
    echo "Installing optional identyclaw-presence (agent-face) ..."
    install_presence_via_cli
    echo "  CLI: hermes presence <status|start|stop|speak>"
    echo "  Env: IDENTYCLAW_PRESENCE_CONTROL_URL only (never ANAM_*/LIVEKIT_*)"
  fi

  if [[ "$MODE" != peer ]]; then
    echo ""
    echo "Passport core complete. Next:"
    echo "  # Mint Passport at https://purchase.identyclaw.com (recipient = printed account_id)"
    echo "  hermes identyclaw me"
    echo "  hermes identyclaw ensure_session"
    if [[ "$WITH_PRESENCE" == 1 ]]; then
      echo "  hermes presence status   # unset CONTROL_URL → contract stub"
    fi
    return 0
  fi

  local playbook="${HERMES_HOME}/plugins/identyclaw-auth/scripts/install-stock-hermes.sh"
  if [[ -x "$playbook" ]]; then
    echo "Delegating peer stack to ${playbook} ..."
    bash "$playbook" --skip-enroll
    return 0
  fi

  # Fallback if playbook missing from an older auth install (Path A: no tools.override)
  hermes identyclaw sidecar start 2>/dev/null || true
  hermes plugins install identyclaw-a2a --enable 2>/dev/null \
    || hermes plugins install discernible-io/hermes-identyclaw#packages/a2a --enable
  hermes plugins install identyclaw-webhooks --enable 2>/dev/null \
    || hermes plugins install discernible-io/hermes-identyclaw#packages/webhooks --enable
}

copy_plugin_tree() {
  local src="$1" dest="$2"
  mkdir -p "$dest"
  cp -a "${src}/." "$dest/"
  rm -rf "${dest}/.git" "${dest}/__pycache__" "${dest}/.pytest_cache"
}

install_local_auth() {
  local pkg_auth skill_src
  pkg_auth="$(resolve_plugin_dir "${IDENTYCLAW_AUTH_DIR:-}" auth "$AUTH_REPO_URL" hermes-identyclaw-auth)"
  if [[ -d "${pkg_auth}/skills/identyclaw" ]]; then
    skill_src="${pkg_auth}/skills/identyclaw"
  elif [[ -d "${pkg_auth}/skills/identity/identyclaw" ]]; then
    skill_src="${pkg_auth}/skills/identity/identyclaw"
  else
    die "missing skill under ${pkg_auth}/skills/identyclaw"
  fi

  mkdir -p "${HERMES_HOME}/bin" \
    "${HERMES_HOME}/plugins" \
    "${HERMES_HOME}/skills/identity/identyclaw" \
    "${HERMES_HOME}/secrets/near-credentials" \
    "${HERMES_HOME}/secrets/identyclaw"

  echo "Installing auth package deps in ${pkg_auth} ..."
  (cd "$pkg_auth" && npm ci 2>/dev/null || npm install --omit=dev)

  copy_plugin_tree "$pkg_auth" "${HERMES_HOME}/plugins/identyclaw-auth"
  ln -sfn "${HERMES_HOME}/plugins/identyclaw-auth/bin/idcp.mjs" "${HERMES_HOME}/bin/idcp"
  chmod +x "${HERMES_HOME}/plugins/identyclaw-auth/bin/"*.mjs 2>/dev/null || true
  cp -a "${skill_src}/." "${HERMES_HOME}/skills/identity/identyclaw/"

  echo "Installed auth → ${HERMES_HOME}/plugins/identyclaw-auth"
}

install_local_presence() {
  local pkg_presence
  pkg_presence="$(resolve_plugin_dir "${IDENTYCLAW_PRESENCE_DIR:-}" presence "$MONOREPO_URL" hermes-identyclaw-presence)"
  mkdir -p "${HERMES_HOME}/plugins"
  rm -rf "${HERMES_HOME}/plugins/identyclaw-presence"
  copy_plugin_tree "$pkg_presence" "${HERMES_HOME}/plugins/identyclaw-presence"
  echo "Installed presence → ${HERMES_HOME}/plugins/identyclaw-presence"
}

install_local_peer() {
  local pkg_a2a pkg_hooks
  pkg_a2a="$(resolve_plugin_dir "${IDENTYCLAW_A2A_DIR:-}" a2a "$A2A_REPO_URL" hermes-identyclaw-a2a)"
  pkg_hooks="$(resolve_plugin_dir "${IDENTYCLAW_WEBHOOKS_DIR:-}" webhooks "$WEBHOOKS_REPO_URL" \
    hermes-identyclaw-webhook hermes-identyclaw-webhooks)"

  local plugins_dir="${HERMES_HOME}/plugins"
  mkdir -p "$plugins_dir"
  rm -rf "${plugins_dir}/a2a-platform" \
    "${plugins_dir}/identyclaw-a2a" \
    "${plugins_dir}/identyclaw-webhooks"
  copy_plugin_tree "$pkg_a2a" "${plugins_dir}/identyclaw-a2a"
  copy_plugin_tree "$pkg_hooks" "${plugins_dir}/identyclaw-webhooks"
  echo "Installed plugins → ${plugins_dir}/identyclaw-a2a , identyclaw-webhooks"
}

enable_local_config() {
  [[ "$ENABLE_CONFIG" == 1 ]] || {
    echo "Skipping config.yaml enablement (--no-enable)"
    return 0
  }
  command -v python3 >/dev/null 2>&1 || {
    echo "python3 missing — enable plugins manually in ${HERMES_HOME}/config.yaml" >&2
    return 0
  }
  if [[ ! -f "${HERMES_HOME}/config.yaml" ]]; then
    cat > "${HERMES_HOME}/config.yaml" <<'YAML'
# Minimal Hermes config stub created by IdentyClaw install.sh.
# Merge with your real config if Hermes setup writes a fuller file later.
YAML
    echo "Created stub ${HERMES_HOME}/config.yaml"
  fi

  local enable_presence="$WITH_PRESENCE" enable_peer=0
  [[ "$MODE" == peer ]] && enable_peer=1

  ENABLE_PEER="$enable_peer" ENABLE_PRESENCE="$enable_presence" python3 - "$HERMES_HOME" <<'PY'
import os, pathlib, sys
home = pathlib.Path(sys.argv[1])
cfg = home / "config.yaml"
text = cfg.read_text() if cfg.is_file() else ""
peer = os.environ.get("ENABLE_PEER") == "1"
presence = os.environ.get("ENABLE_PRESENCE") == "1"
marker = "# identyclaw (managed by install.sh)"
enabled = ["identyclaw-auth"]
if peer:
    enabled.extend(["identyclaw-a2a", "identyclaw-webhooks"])
if presence:
    enabled.append("identyclaw-presence")
entries = "\n".join(f"    - {n}" for n in enabled)
entry_blocks = "\n".join(
    f"    {n}:\n      enabled: true" for n in enabled
)
block = f"""
{marker}
plugins:
  enabled:
{entries}
  entries:
{entry_blocks}
"""
if marker in text:
    print(f"{cfg} already has install.sh marker (left unchanged)")
else:
    cfg.write_text(text.rstrip() + "\n" + block + "\n")
    print(f"Appended IdentyClaw enablement to {cfg}")
    print("Review/merge if you already had a plugins: section.")
PY
}

print_local_next_steps() {
  echo ""
  echo "Installed into HERMES_HOME=${HERMES_HOME} (local/sibling copy mode)"
  echo "  plugins → ${HERMES_HOME}/plugins/identyclaw-auth"
  if [[ "$WITH_PRESENCE" == 1 ]]; then
    echo "           ${HERMES_HOME}/plugins/identyclaw-presence"
  fi
  if [[ "$MODE" == peer ]]; then
    echo "           ${HERMES_HOME}/plugins/identyclaw-a2a"
    echo "           ${HERMES_HOME}/plugins/identyclaw-webhooks"
  fi
  echo "  bin/idcp → ${HERMES_HOME}/bin/idcp"
  echo ""
  echo "Prefer catalog installs when possible:"
  echo "  hermes plugins install identyclaw-auth --enable"
  [[ "$WITH_PRESENCE" == 1 ]] && echo "  hermes plugins install identyclaw-presence --enable"
  echo ""
  echo "Next (Passport core):"
  echo "  export PATH=\"${HERMES_HOME}/bin:\$PATH\""
  echo "  hermes identyclaw install-deps   # or: idcp enroll"
  echo "  # mint Passport at https://purchase.identyclaw.com (recipient = printed account_id)"
  echo "  hermes identyclaw me"
  if [[ "$WITH_PRESENCE" == 1 ]]; then
    echo ""
    echo "Presence (Face ≠ proof):"
    echo "  # optional: IDENTYCLAW_PRESENCE_CONTROL_URL=…  (never ANAM_*/LIVEKIT_*)"
    echo "  hermes presence status"
  fi
  if [[ "$MODE" == peer ]]; then
    echo ""
    echo "Next (peer stack):"
    echo "  hermes identyclaw sidecar start"
    echo "  curl -fsS http://127.0.0.1:9910/health"
    echo "  # restart Hermes gateway so plugins load"
  fi
}

require_cmds
[[ -d "$HERMES_HOME" ]] || mkdir -p "$HERMES_HOME"

if use_hermes_plugins_cli; then
  install_via_hermes_cli
else
  [[ "$FORCE_LOCAL" == 1 ]] || echo "hermes CLI not on PATH — using sibling/local install (pass --local to silence)"
  install_local_auth
  if [[ "$WITH_PRESENCE" == 1 ]]; then
    install_local_presence
  fi
  if [[ "$MODE" == peer ]]; then
    install_local_peer
  fi
  if [[ "$MODE" == peer || "$WITH_PRESENCE" == 1 ]]; then
    enable_local_config
  fi
  print_local_next_steps
fi
