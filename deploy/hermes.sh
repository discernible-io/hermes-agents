#!/usr/bin/env bash
# Hermes Agent — Podman operator CLI (sibling app-dir layout).
#
# Repo (synced):   ~/hermes-agents  — wrapper lives in deploy/
# Runtime (local): ~/hermes-agents-app  → mounted at /opt/data
#
# Usage:
#   ./hermes.sh init
#   ./hermes.sh nuke [--yes]   # delete -app and re-seed (overwrites; confirmation required)
#   ./hermes.sh setup          # populate -app (wizard, mail, Passport); NEAR enroll; self-signed TLS last
#   ./hermes.sh start
#   ./hermes.sh stop
#   ./hermes.sh status
#   ./hermes.sh logs
#   ./hermes.sh pull
#   ./hermes.sh chat
#   ./hermes.sh exec -- hermes config set model.provider openrouter
#   ./hermes.sh own host       # reclaim app dir after stop
#   ./hermes.sh idcp-setup     # Resume Passport: auto enroll → purchase → session
#   ./hermes.sh idcp-install   # IdentyClaw helper + skill into app dir
#   ./hermes.sh idcp <cmd…>    # ensure_session | create_hola | …
#   ./hermes.sh identyclaw-peer-install     # Passport peer: auth + webhooks (A2A folded in; no presence)
#   ./hermes.sh identyclaw-presence-install # optional LiveKit/Anam face (auth + presence)
#   ./hermes.sh identyclaw-auth-start       # start localhost auth sidecar on host
#   ./hermes.sh identyclaw-auth-stop
#   ./hermes.sh himalaya-install
#   ./hermes.sh himalaya-password
#   ./hermes.sh himalaya-test
#   ./hermes.sh generate-certs [--force]
#   ./hermes.sh build-nginx
#   ./hermes.sh -p trimegisto|default|all start|stop|status
#   ./hermes.sh migrate-olivia [--dry-run] [--cutover]   # legacy → trimegisto
#   ./hermes.sh migrate-cornelius [--dry-run] [--cutover]

set -euo pipefail
[[ "${TRACE:-0}" == 1 ]] && set -x

HERMES_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HERMES_REPO="$(cd "${HERMES_ROOT}/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "$HERMES_ROOT/scripts/lib.sh"

usage() {
  sed -n '2,30p' "$0" | sed 's/^# \?//'
}

identyclaw_peer_enabled() {
  # App dir is often 0700/UID 10000 after prepare_app_for_container — host test -f fails.
  local flag
  flag="$(hermes_app_dir)/.identyclaw-peer-enabled"
  [[ -n "${IDENTYCLAW_PEER_ACTIVE:-}" ]] && return 0
  [[ -f "$flag" ]] && return 0
  command -v podman >/dev/null 2>&1 && podman unshare test -f "$flag" 2>/dev/null
}

# Snapshot while the app tree is still host-readable (before prepare_app_for_container).
identyclaw_peer_snapshot() {
  if [[ -f "$(hermes_app_dir)/.identyclaw-peer-enabled" ]]; then
    export IDENTYCLAW_PEER_ACTIVE=1
  else
    unset IDENTYCLAW_PEER_ACTIVE || true
  fi
}

identyclaw_plugin_parent() {
  # Sibling checkouts live next to hermes-agents by default.
  printf '%s' "$(cd "${HERMES_REPO}/.." && pwd)"
}

# Prefer the monorepo (discernible-io/hermes-identyclaw packages/*). Standalone
# hermes-identyclaw-{auth,a2a,webhook} repos are deprecated and only a fallback.
identyclaw_monorepo_pkg() {
  local sub="$1"
  local parent mono
  parent="$(identyclaw_plugin_parent)"
  mono="${IDENTYCLAW_MONOREPO_DIR:-${parent}/hermes-identyclaw}"
  if [[ -d "${mono}/packages/${sub}" ]]; then
    printf '%s' "${mono}/packages/${sub}"
    return 0
  fi
  return 1
}

identyclaw_auth_pkg() {
  if [[ -n "${IDENTYCLAW_AUTH_DIR:-}" ]]; then
    printf '%s' "$IDENTYCLAW_AUTH_DIR"
    return 0
  fi
  if identyclaw_monorepo_pkg auth; then
    return 0
  fi
  printf '%s' "$(identyclaw_plugin_parent)/hermes-identyclaw-auth"
}

identyclaw_a2a_pkg() {
  if [[ -n "${IDENTYCLAW_A2A_DIR:-}" ]]; then
    printf '%s' "$IDENTYCLAW_A2A_DIR"
    return 0
  fi
  if identyclaw_monorepo_pkg a2a; then
    return 0
  fi
  printf '%s' "$(identyclaw_plugin_parent)/hermes-identyclaw-a2a"
}

identyclaw_webhooks_pkg() {
  if [[ -n "${IDENTYCLAW_WEBHOOKS_DIR:-}" ]]; then
    printf '%s' "$IDENTYCLAW_WEBHOOKS_DIR"
    return 0
  fi
  if identyclaw_monorepo_pkg webhooks; then
    return 0
  fi
  local parent
  parent="$(identyclaw_plugin_parent)"
  # GitHub repo is singular; local sibling may still be plural.
  if [[ -d "${parent}/hermes-identyclaw-webhook" ]]; then
    printf '%s' "${parent}/hermes-identyclaw-webhook"
  else
    printf '%s' "${parent}/hermes-identyclaw-webhooks"
  fi
}

# Optional agent-face client (packages/presence). Not part of Passport peer stack.
identyclaw_presence_pkg() {
  if [[ -n "${IDENTYCLAW_PRESENCE_DIR:-}" ]]; then
    printf '%s' "$IDENTYCLAW_PRESENCE_DIR"
    return 0
  fi
  if identyclaw_monorepo_pkg presence; then
    return 0
  fi
  printf '%s' "$(identyclaw_plugin_parent)/hermes-identyclaw-presence"
}

identyclaw_auth_container() {
  printf '%s' "${HERMES_IDENTYCLAW_AUTH_CONTAINER:-hermes-identyclaw-auth}"
}

camofox_container() {
  printf '%s' "${HERMES_CAMOFOX_CONTAINER:-$(profile_camofox_container "${HERMES_PROFILE:-default}")}"
}

# Write CAMOFOX_URL into the profile gateway .env (host-writable phase).
ensure_camofox_gateway_env() {
  local envf url
  profile_camofox_enabled "${HERMES_PROFILE:-default}" || return 0
  url="${HERMES_CAMOFOX_URL:-http://127.0.0.1:$(profile_camofox_api_port "${HERMES_PROFILE:-default}")}"
  envf="$(hermes_gateway_env_file)"
  upsert_env_local_kv "$envf" CAMOFOX_URL "$url" || true
}

# Persistent Camoufox browser per profile. noVNC is loopback-only (not in
# infra-app public ports). Hermes reaches CAMOFOX_URL via the shared pod netns.
start_camofox_container() {
  local state z name image passfile novnc api_port vnc_port profile
  profile="${HERMES_PROFILE:-default}"
  profile_camofox_enabled "$profile" || return 0

  if ! hermes_is_pod_mode || ! podman pod exists "${HERMES_POD:-}" 2>/dev/null; then
    echo "Camofox requires pod mode with an existing pod (${HERMES_POD:-unset}); skipping." >&2
    return 0
  fi

  state="${HERMES_CAMOFOX_STATE:-$(profile_camofox_state "$profile")}"
  z="$(selinux_mount_suffix)"
  name="$(camofox_container)"
  image="${HERMES_CAMOFOX_IMAGE:-ghcr.io/jo-inc/camofox-browser:1.18.1}"
  novnc="${HERMES_CAMOFOX_NOVNC_PORT:-$(profile_camofox_novnc_port "$profile")}"
  api_port="${HERMES_CAMOFOX_API_PORT:-$(profile_camofox_api_port "$profile")}"
  vnc_port="${HERMES_CAMOFOX_VNC_PORT:-$(profile_camofox_vnc_port "$profile")}"

  mkdir -p "$state"
  chmod 700 "$state"
  passfile="${state}/vnc-password"
  if [[ ! -s "$passfile" ]]; then
    umask 077
    openssl rand -base64 18 >"$passfile"
  fi
  chmod 600 "$passfile"
  umask 077
  {
    printf 'CAMOFOX_PORT=%s\n' "$api_port"
    printf 'ENABLE_VNC=1\n'
    printf 'VNC_BIND=0.0.0.0\n'
    printf 'NOVNC_PORT=%s\n' "$novnc"
    printf 'VNC_PORT=%s\n' "$vnc_port"
    printf 'BROWSER_IDLE_TIMEOUT_MS=0\n'
    printf 'VNC_PASSWORD=%s\n' "$(tr -d '\n' <"$passfile")"
  } >"${state}/camofox.env"
  chmod 600 "${state}/camofox.env"

  if ! podman image exists "$image" 2>/dev/null; then
    echo "Pulling ${image} ..."
    podman pull "$image"
  fi
  podman rm -f "$name" 2>/dev/null || true
  podman run -d --replace \
    --pod "${HERMES_POD}" \
    --name "$name" \
    --restart always \
    --env-file "${state}/camofox.env" \
    -v "${state}:/root/.camofox:rw${z}" \
    "$image"
  # Camoufox disables the X RENDER extension, which leaves noVNC on a black screen.
  podman exec "$name" python3 -c '
from pathlib import Path
p = Path("/app/node_modules/camoufox-js/dist/virtdisplay.js")
text = p.read_text()
old = "\n".join(["            \"-extension\",", "            \"RENDER\","])
new = "\n".join(["            \"+extension\",", "            \"RENDER\","])
if old in text:
    p.write_text(text.replace(old, new, 1))
    print("render-enabled")
elif new in text:
    print("render-already-enabled")
else:
    raise SystemExit("virtdisplay.js RENDER flag not found")
'
  podman restart "$name" >/dev/null

  # noVNC stays black until a tab paints on the virtual display. Open a landing
  # page so the operator can sign in without a separate curl.
  local landing
  landing="${HERMES_CAMOFOX_LANDING_URL:-}"
  if [[ -z "$landing" ]]; then
    landing="$(profile_env_value "$profile" CAMOFOX_LANDING_URL "")"
  fi
  if [[ -z "$landing" && "$profile" == "default" ]]; then
    landing="https://www.linkedin.com/login"
  fi
  if [[ -n "$landing" ]]; then
    local i ok=0
    for i in 1 2 3 4 5 6 7 8 9 10; do
      if podman exec "$name" curl -fsS --max-time 3 "http://127.0.0.1:${api_port}/health" >/dev/null 2>&1; then
        ok=1
        break
      fi
      sleep 1
    done
    if [[ "$ok" == "1" ]]; then
      local landing_json
      landing_json="$(printf '%s' "$landing" | python3 -c 'import json,sys; print(json.dumps(sys.stdin.read().rstrip("\n")))')"
      if podman exec "$name" curl -fsS --max-time 60 \
        -X POST "http://127.0.0.1:${api_port}/tabs" \
        -H 'Content-Type: application/json' \
        -d "{\"userId\":\"hermes\",\"sessionKey\":\"default\",\"url\":${landing_json}}" \
        >/dev/null; then
        echo "Camofox [${profile}] opened landing tab: ${landing}"
      else
        echo "Warning: Camofox [${profile}] health OK but failed to open landing tab ${landing}" >&2
      fi
    else
      echo "Warning: Camofox [${profile}] did not become healthy in time to open landing tab" >&2
    fi
  fi

  if pod_publishes_host_port "${HERMES_POD}" "$novnc"; then
    echo "Camofox [${profile}] in pod ${HERMES_POD} (API :${api_port}, noVNC 127.0.0.1:${novnc} — tunnel only)"
  else
    echo "Camofox [${profile}] in pod ${HERMES_POD} (API :${api_port}; noVNC :${novnc} not published on host — recreate this pod to tunnel)" >&2
  fi
}

stop_camofox_container() {
  local name
  name="$(camofox_container)"
  podman stop "$name" 2>/dev/null || true
  podman rm -f "$name" 2>/dev/null || true
}

# Auth sidecar shares the gateway network namespace (localhost-only bind). Sidecar
# intentionally refuses non-loopback hosts — do not use host.containers.internal.
# Load secrets/identyclaw/sidecar-token into IDENTYCLAW_SIDECAR_TOKEN when unset.
ensure_identyclaw_sidecar_token() {
  local app token_file token
  [[ -n "${IDENTYCLAW_SIDECAR_TOKEN:-}" ]] && return 0
  app="$(hermes_app_dir)"
  token_file="${app}/secrets/identyclaw/sidecar-token"
  if [[ -r "$token_file" ]]; then
    token="$(tr -d '[:space:]' <"$token_file" 2>/dev/null || true)"
  elif command -v podman >/dev/null 2>&1 && podman unshare test -r "$token_file" 2>/dev/null; then
    token="$(podman unshare tr -d '[:space:]' <"$token_file" 2>/dev/null || true)"
  else
    token=""
  fi
  [[ -n "$token" ]] || return 0
  export IDENTYCLAW_SIDECAR_TOKEN="$token"
  upsert_env_local_kv "$(hermes_env_file)" IDENTYCLAW_SIDECAR_TOKEN "$token" || true
  if [[ -e "$(hermes_gateway_env_file)" ]] || podman unshare test -e "$(hermes_gateway_env_file)" 2>/dev/null; then
    upsert_env_local_kv "$(hermes_gateway_env_file)" IDENTYCLAW_SIDECAR_TOKEN "$token" || true
  fi
}

start_identyclaw_auth_container() {
  identyclaw_peer_enabled || return 0
  local app z name port cred args=()
  app="$(hermes_app_dir)"
  z="$(selinux_mount_suffix)"
  name="$(identyclaw_auth_container)"
  port="${IDENTYCLAW_AUTH_PORT:-9910}"
  cred="${NEAR_CREDENTIALS_FILE_PATH:-}"
  ensure_identyclaw_sidecar_token || true

  podman rm -f "$name" 2>/dev/null || true

  args=(
    run -d --replace
    --name "$name"
    --restart always
  )
  if hermes_is_pod_mode && podman pod exists "${HERMES_POD:-hermes-agent-pod}" 2>/dev/null; then
    args+=(--pod "${HERMES_POD}")
  else
    # Standalone: share hermes netns — gateway must already be running.
    args+=(--network "container:${HERMES_CONTAINER}")
  fi
  args+=(
    -v "${app}:/opt/data:rw${z}"
    -v "${app}:${app}:rw${z}"
    -v "${HERMES_ROOT}/idcp:/opt/idcp:ro${z}"
    -e "IDENTYCLAW_HOME=${app}"
    -e "HERMES_HOME=${app}"
    -e "IDENTYCLAW_AUTH_PORT=${port}"
    -e "IDENTYCLAW_NEAR_CONTRACT_ID=${IDENTYCLAW_NEAR_CONTRACT_ID:-genaaaa-identyclaw-com.near}"
    -e "NEAR_CONTRACT_ID=${IDENTYCLAW_NEAR_CONTRACT_ID:-genaaaa-identyclaw-com.near}"
  )
  # Host-API allowlist for the sidecar's RoditClient (lives in env.local, not .env).
  [[ -n "${IDENTYCLAW_BASE_URL:-}" ]] && args+=(-e "IDENTYCLAW_BASE_URL=${IDENTYCLAW_BASE_URL}")
  [[ -n "${IDENTYCLAW_ALLOWED_BASE_URLS:-}" ]] && args+=(-e "IDENTYCLAW_ALLOWED_BASE_URLS=${IDENTYCLAW_ALLOWED_BASE_URLS}")
  if [[ -n "$cred" ]]; then
    args+=(-e "NEAR_CREDENTIALS_FILE_PATH=${cred}" -e "CREDENTIALS_FILE_PATH=${cred}" -e "RODIT_NEAR_CREDENTIALS_SOURCE=file")
  fi
  if [[ -n "${IDENTYCLAW_JWT_AUDIENCE:-}" ]]; then
    args+=(-e "IDENTYCLAW_JWT_AUDIENCE=${IDENTYCLAW_JWT_AUDIENCE}")
  fi
  # Prefer explicit token; otherwise the sidecar loads/creates
  # $IDENTYCLAW_HOME/secrets/identyclaw/sidecar-token (0600).
  if [[ -n "${IDENTYCLAW_SIDECAR_TOKEN:-}" ]]; then
    args+=(-e "IDENTYCLAW_SIDECAR_TOKEN=${IDENTYCLAW_SIDECAR_TOKEN}")
  fi
  # Reuse the Hermes image (ships Node); override entrypoint to the auth sidecar.
  args+=(--entrypoint node "$HERMES_IMAGE" /opt/idcp/bin/sidecar.mjs --port "$port")
  podman "${args[@]}"
  echo "Auth sidecar ${name} on gateway network 127.0.0.1:${port}"
}

# Peer plugins refuse to enable until /health is up — wait after starting the sidecar.
wait_identyclaw_auth_healthy() {
  identyclaw_peer_enabled || return 0
  local name port i
  name="$(identyclaw_auth_container)"
  port="${IDENTYCLAW_AUTH_PORT:-9910}"
  for i in $(seq 1 30); do
    if podman exec "$name" curl -fsS "http://127.0.0.1:${port}/health" >/dev/null 2>&1; then
      echo "Auth sidecar healthy on 127.0.0.1:${port}"
      return 0
    fi
    sleep 1
  done
  echo "Warning: auth sidecar ${name} did not become healthy on :${port} within 30s" >&2
  return 1
}

# Shared hermes gateway run args (caller adds --pod or host -p ports).
# Secrets come from --env-file $(hermes_app_dir)/.env — never -e KEY=secret.
# Prefer HERMES_GATEWAY_ENV_FILE_HOST (host-readable staging copy) when set:
# prepare_app_for_container chowns the app tree to UID 10000 before podman run,
# which makes the live .env unreadable to the deploy user for --env-file.
hermes_gateway_run_args() {
  local app z podman_sock envf
  app="$(hermes_app_dir)"
  z="$(selinux_mount_suffix)"
  local -n _out="$1"

  _out=(
    run -d --replace
    --name "$HERMES_CONTAINER"
    --restart always
    -v "${app}:/opt/data:rw${z}"
    -v "${app}:${app}:rw${z}"
    -v "${HERMES_ROOT}/idcp:/opt/idcp:ro${z}"
    -v "${HERMES_ROOT}/idcp:${HERMES_ROOT}/idcp:ro${z}"
    -e "HERMES_HOME=${app}"
    -e "IDENTYCLAW_HOME=${app}"
    -e "HOME=${app}"
    -e "PATH=${app}/bin:/opt/data/bin:/opt/hermes/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
  )

  # Named profiles (homes/<id>) only mount their own tree. Hermes Nous OAuth
  # still resolves the shared store to <fleet>/shared via get_default_hermes_root()
  # (and homes/<id>/shared often symlinks there). Without this bind, Trimegisto
  # hits PermissionError on /…/hermes-agents-app/shared and every turn fails.
  if [[ "$app" != "$(hermes_fleet_dir)" ]]; then
    local fleet_shared
    fleet_shared="$(hermes_fleet_dir)/shared"
    if [[ -w "$(hermes_fleet_dir)" ]]; then
      mkdir -p "$fleet_shared"
    elif command -v podman >/dev/null 2>&1; then
      podman unshare mkdir -p "$fleet_shared" 2>/dev/null || true
    fi
    _out+=(-v "${fleet_shared}:${fleet_shared}:rw${z}")
    _out+=(-e "HERMES_SHARED_AUTH_DIR=${fleet_shared}")
  fi

  # Passport peer stack: auth sidecar shares the gateway netns (127.0.0.1).
  if identyclaw_peer_enabled; then
    _out+=(-e "IDENTYCLAW_AUTH_HOST=${IDENTYCLAW_AUTH_HOST:-127.0.0.1}")
    _out+=(-e "IDENTYCLAW_AUTH_PORT=${IDENTYCLAW_AUTH_PORT:-9910}")
    _out+=(-e "IDENTYCLAW_HOOKS_PORT=${IDENTYCLAW_HOOKS_PORT:-9911}")
    _out+=(-e "IDENTYCLAW_HOOKS_HOST=${IDENTYCLAW_HOOKS_HOST:-127.0.0.1}")
    if [[ -n "${NEAR_CREDENTIALS_FILE_PATH:-}" ]]; then
      _out+=(-e "NEAR_CREDENTIALS_FILE_PATH=${NEAR_CREDENTIALS_FILE_PATH}")
      _out+=(-e "RODIT_NEAR_CREDENTIALS_SOURCE=file")
    fi
    if [[ -n "${IDENTYCLAW_JWT_AUDIENCE:-}" ]]; then
      _out+=(-e "IDENTYCLAW_JWT_AUDIENCE=${IDENTYCLAW_JWT_AUDIENCE}")
    fi
    if [[ -n "${IDENTYCLAW_SIDECAR_TOKEN:-}" ]]; then
      _out+=(-e "IDENTYCLAW_SIDECAR_TOKEN=${IDENTYCLAW_SIDECAR_TOKEN}")
    fi
    if [[ -n "${A2A_PUBLIC_URL:-}" ]]; then
      _out+=(-e "A2A_PUBLIC_URL=${A2A_PUBLIC_URL}")
    fi
    if [[ -n "${A2A_TRUSTED_PEERS:-}" ]]; then
      _out+=(-e "A2A_TRUSTED_PEERS=${A2A_TRUSTED_PEERS}")
    fi
    if [[ -n "${A2A_ALLOW_ALL_USERS:-}" ]]; then
      _out+=(-e "A2A_ALLOW_ALL_USERS=${A2A_ALLOW_ALL_USERS}")
    fi
  fi

  envf="${HERMES_GATEWAY_ENV_FILE_HOST:-}"
  if [[ -z "$envf" || ! -f "$envf" ]]; then
    envf="$(hermes_gateway_env_file)"
  fi
  if [[ -f "$envf" ]]; then
    _out+=(--env-file "$envf")
  else
    echo "Warning: missing ${envf} — gateway starts without --env-file secrets" >&2
  fi

  podman_sock="${PODMAN_SOCK:-/run/user/$(id -u)/podman/podman.sock}"
  if [[ -S "$podman_sock" ]]; then
    _out+=(-v "${podman_sock}:/var/run/docker.sock")
    _out+=(-e HERMES_DOCKER_BINARY=docker)
    # Hermes process runs as uid 10000; sock is root-owned in the userns.
    _out+=(--group-add root)
  else
    echo "Warning: ${podman_sock} missing — Docker terminal backend will fail." >&2
    echo "  Enable with: systemctl --user enable --now podman.socket" >&2
  fi

  if [[ -n "${HERMES_DASHBOARD:-}" ]]; then
    _out+=(-e "HERMES_DASHBOARD=${HERMES_DASHBOARD}")
  fi
}

cmd_start_standalone() {
  local args=()
  # Drop leftover pod/nginx if switching from pod mode.
  if podman pod exists "${HERMES_POD:-hermes-agent-pod}" 2>/dev/null; then
    stop_hermes_pod_stack
  else
    podman rm -f "$(identyclaw_auth_container)" 2>/dev/null || true
    podman rm -f "$HERMES_CONTAINER" 2>/dev/null || true
  fi
  hermes_gateway_run_args args
  args+=(-p "$(hermes_api_publish_spec "${HERMES_API_PORT}" "${API_SERVER_PORT:-8642}")")
  # Telegram Bot API inbound webhooks: 443, 80, 88, or 8443 only.
  args+=(-p "${HERMES_TELEGRAM_PORT}:${TELEGRAM_WEBHOOK_PORT:-8443}")
  if [[ -n "${HERMES_DASHBOARD_PORT:-}" ]]; then
    args+=(-p "${HERMES_DASHBOARD_PORT}:9119")
  elif [[ "${HERMES_DASHBOARD:-}" == "1" || "${HERMES_DASHBOARD:-}" == "true" ]]; then
    args+=(-p "${HERMES_DASHBOARD_PORT:-11919}:9119")
  fi
  args+=("$HERMES_IMAGE" gateway run)

  podman "${args[@]}"
  start_identyclaw_auth_container
  wait_identyclaw_auth_healthy || true
  echo "Started ${HERMES_CONTAINER} (standalone, restart=always) — API ${HERMES_API_PORT}, Telegram webhook ${HERMES_TELEGRAM_PORT}"
}

# Recreate fleet hermes-nginx from fleet-home rendered conf (Lemuel + Trimegisto SNI).
refresh_fleet_hermes_nginx() {
  local fleet z cert_dir nginx_conf nginx_name saved_profile
  fleet="$(hermes_fleet_dir)"
  z="$(selinux_mount_suffix)"
  nginx_name="${HERMES_DEFAULT_NGINX_CONTAINER:-hermes-nginx}"
  nginx_conf="${fleet}/nginx/nginx.conf"
  saved_profile="${HERMES_PROFILE:-}"

  # Render from default/fleet context so AGENT_B_* Trimegisto upstreams are included.
  select_profile default
  ensure_hermes_nginx_conf || {
    [[ -n "$saved_profile" ]] && select_profile "$saved_profile"
    return 1
  }

  cert_dir="${fleet}/certs"
  if [[ ! -s "${cert_dir}/fullchain.pem" && -s "${HOME}/openclaw-agents-app/certs/fullchain.pem" ]]; then
    cert_dir="${HOME}/openclaw-agents-app/certs"
  fi
  ensure_pod_logs_for_container "${fleet}/logs/nginx"
  echo "Refreshing shared nginx ${nginx_name} (fleet ingress) ..."
  podman run -d \
    --pod "${HERMES_DEFAULT_POD:-hermes-agent-pod}" \
    --name "$nginx_name" \
    --replace \
    --restart always \
    -v "${cert_dir}:/app/certs:ro${z}" \
    -v "${fleet}/logs/nginx:/var/log/nginx${z}" \
    -v "${fleet}/nginx/inc:/etc/nginx/inc:ro${z}" \
    -v "${nginx_conf}:/etc/nginx/nginx.conf:ro${z}" \
    "$HERMES_NGINX_IMAGE"

  [[ -n "$saved_profile" ]] && select_profile "$saved_profile"
  return 0
}

cmd_start_pod() {
  local app z args=() nginx_conf join_existing=0 share_nginx=0 api_listen
  app="$(hermes_app_dir)"
  z="$(selinux_mount_suffix)"
  api_listen="${API_SERVER_PORT:-8642}"

  # Force webhook adapter on in pod mode.
  export WEBHOOK_ENABLED=true
  export WEBHOOK_PORT="${WEBHOOK_PORT:-8644}"

  normalize_tls_certs
  ensure_pod_logs_for_container "${app}/logs/nginx"

  if ! podman image exists "$HERMES_NGINX_IMAGE" 2>/dev/null; then
    build_hermes_nginx_image
  fi

  # Stop only this profile's containers; keep foreign / shared fleet pods.
  stop_hermes_pod_stack

  if [[ "${HERMES_PROFILE:-default}" != "default" ]] \
    && [[ "$HERMES_POD" == "${HERMES_DEFAULT_POD:-hermes-agent-pod}" ]]; then
    share_nginx=1
  fi

  # nginx owns HERMES_INGRESS_PORT. Adapter must listen elsewhere.
  if [[ "${TELEGRAM_WEBHOOK_PORT}" == "${HERMES_INGRESS_PORT}" ]]; then
    export TELEGRAM_WEBHOOK_PORT=8643
    echo "Note: TELEGRAM_WEBHOOK_PORT set to 8643 (nginx listens on ${HERMES_INGRESS_PORT})" >&2
  fi

  if podman pod exists "$HERMES_POD" 2>/dev/null; then
    # Recreate only when we own the pod and Camofox noVNC publishes are incomplete.
    local can_recreate_pod=0
    case "$HERMES_POD" in
      hermes-agent-pod|hermes-*-pod) can_recreate_pod=1 ;;
    esac
    if [[ "${HERMES_PROFILE:-default}" != "default" && "$HERMES_POD" == "identyclaw-agents-pod" ]]; then
      can_recreate_pod=0
    fi
    if [[ "$can_recreate_pod" == "1" ]] \
      && [[ -n "$(profiles_with_camofox_on_pod "$HERMES_POD")" ]] \
      && ! pod_has_all_camofox_novnc_ports "$HERMES_POD"; then
      echo "Recreating ${HERMES_POD} to publish Camofox noVNC loopback ports"
      podman pod rm -f "$HERMES_POD" 2>/dev/null || true
    else
      join_existing=1
      echo "Joining existing pod ${HERMES_POD} (profile=${HERMES_PROFILE:-default})"
    fi
  fi

  if [[ "$join_existing" != "1" ]]; then
    # Optional Passport mint-time aliases (e.g. HERMES_EXTRA_INGRESS_PORTS=7443 →
    # host:7443 → container HERMES_INGRESS_PORT). Same nginx TLS listener.
    local pod_ports=(
      -p "${HERMES_INGRESS_PORT}:${HERMES_INGRESS_PORT}"
      -p "$(hermes_api_publish_spec "${HERMES_API_PORT}" "${api_listen}")"
    )
    local extras extra_port
    extras="${HERMES_EXTRA_INGRESS_PORTS:-}"
    extras="${extras//,/ }"
    for extra_port in $extras; do
      extra_port="${extra_port//[[:space:]]/}"
      [[ -n "$extra_port" ]] || continue
      if [[ "$extra_port" == "${HERMES_INGRESS_PORT}" || "$extra_port" == "$api_listen" ]]; then
        continue
      fi
      pod_ports+=(-p "${extra_port}:${HERMES_INGRESS_PORT}")
      echo "Extra ingress publish: host :${extra_port} → nginx :${HERMES_INGRESS_PORT}"
    done

    # When creating the fleet pod, also publish Trimegisto's API if it joins.
    if [[ "${HERMES_PROFILE:-default}" == "default" ]]; then
      local peer_api_host peer_api_listen
      peer_api_host="${AGENT_B_API_PORT:-}"
      peer_api_listen="${AGENT_B_API_SERVER_PORT:-8742}"
      if [[ -n "$peer_api_host" && "$peer_api_host" != "${HERMES_API_PORT}" ]]; then
        pod_ports+=(-p "$(hermes_api_publish_spec "$peer_api_host" "$peer_api_listen")")
        echo "Trimegisto API publish: $(hermes_api_publish_spec "$peer_api_host" "$peer_api_listen")"
      fi
    fi

    # Loopback noVNC for every Camofox profile that lives on this pod.
    append_camofox_pod_publish_args "$HERMES_POD" pod_ports

    echo "Creating pod ${HERMES_POD} (ingress ${HERMES_INGRESS_PORT}, API ${HERMES_API_PORT}→${api_listen}) ..."
    podman pod create \
      --name "$HERMES_POD" \
      "${pod_ports[@]}"
  fi

  # Camofox before gateway so the browser API is up when Hermes boots.
  start_camofox_container

  hermes_gateway_run_args args
  args+=(--pod "$HERMES_POD")
  if [[ -n "${HERMES_DASHBOARD_PORT:-}" ]]; then
    echo "Note: HERMES_DASHBOARD_PORT is ignored in pod mode; use loopback API or extend the pod publish list." >&2
  fi
  # Peer plugins gate on sidecar /health at gateway boot — start auth first.
  start_identyclaw_auth_container
  wait_identyclaw_auth_healthy || true
  args+=("$HERMES_IMAGE" gateway run)
  podman "${args[@]}"

  if [[ "$share_nginx" == "1" ]]; then
    # Trimegisto (or other joiner): no per-profile nginx — refresh shared fleet nginx.
    podman rm -f "hermes-${HERMES_PROFILE}-nginx" 2>/dev/null || true
    refresh_fleet_hermes_nginx || echo "Warning: failed to refresh fleet hermes-nginx" >&2
  else
    nginx_conf="${app}/nginx/nginx.conf"
    echo "Starting nginx sidecar ${HERMES_NGINX_CONTAINER} ..."
    local cert_dir="${app}/certs"
    if [[ ! -s "${cert_dir}/fullchain.pem" && -s "$(hermes_fleet_dir)/certs/fullchain.pem" ]]; then
      cert_dir="$(hermes_fleet_dir)/certs"
    fi
    if [[ ! -s "${cert_dir}/fullchain.pem" && -s "${HOME}/openclaw-agents-app/certs/fullchain.pem" ]]; then
      cert_dir="${HOME}/openclaw-agents-app/certs"
    fi
    podman run -d \
      --pod "$HERMES_POD" \
      --name "$HERMES_NGINX_CONTAINER" \
      --replace \
      --restart always \
      -v "${cert_dir}:/app/certs:ro${z}" \
      -v "${app}/logs/nginx:/var/log/nginx${z}" \
      -v "${app}/nginx/inc:/etc/nginx/inc:ro${z}" \
      -v "${nginx_conf}:/etc/nginx/nginx.conf:ro${z}" \
      "$HERMES_NGINX_IMAGE"
  fi

  if [[ "$join_existing" == "1" ]]; then
    echo "Started profile ${HERMES_PROFILE:-default} in existing pod ${HERMES_POD}"
  else
    echo "Started pod ${HERMES_POD} (restart=always)"
  fi
  echo "  API:      http://127.0.0.1:${HERMES_API_PORT}"
  echo "  Ingress:  https://${HERMES_PUBLIC_HOST}:${HERMES_INGRESS_PORT}/health"
  echo "  Webhooks: https://${HERMES_PUBLIC_HOST}:${HERMES_INGRESS_PORT}/webhooks/<route>"
  echo "  Telegram: https://${HERMES_PUBLIC_HOST}:${HERMES_INGRESS_PORT}/telegram"
}

cmd_start_one() {
  require_podman
  ensure_app_layout
  ensure_idcp_layout
  load_env
  # load_env sources fleet HERMES_* (Lemuel) first — re-apply the selected profile
  # so AGENT_B_*/homes/<id> overrides win for non-default profiles.
  if [[ -n "${HERMES_PROFILE:-}" ]]; then
    select_profile "$HERMES_PROFILE"
    # select_profile → load_fleet_env_only re-imports fleet NEAR/JWT; restore the
    # profile env.local identity so -e NEAR_CREDENTIALS / JWT_AUDIENCE stay correct.
    local _prof_env
    _prof_env="$(hermes_env_file)"
    if [[ "$_prof_env" != "$(hermes_fleet_dir)/env.local" ]]; then
      _hermes_source_env_file "$_prof_env" || true
    fi
  fi

  # Rootless Podman: linger so pods survive SSH/Cursor logout (SKIP_LINGER=1 to skip).
  bash "${HERMES_ROOT}/scripts/ensure-podman-linger.sh" || true

  # Default profile may already be running (mode 700 on fleet root) when we start
  # named homes/<id> profiles in the same -p all pass.
  ensure_fleet_root_traversable || true

  # Host-owned writes before prepare_app_for_container (which chowns to hermes 10000).
  # Sync secrets into .env for --env-file; never inject them as -e KEY=value.
  ensure_identyclaw_sidecar_token || true
  sync_gateway_env_file || true
  ensure_camofox_gateway_env || true

  if hermes_is_pod_mode; then
    require_pod_webhook_env
    ensure_pod_internal_listen_ports
    export WEBHOOK_ENABLED=true
    export WEBHOOK_PORT="${WEBHOOK_PORT:-8644}"
    # Ensure toggles land in .env after pod-mode defaults.
    sync_gateway_env_file || true
    ensure_camofox_gateway_env || true
    ensure_webhook_pod_layout
    # Skip self-signed generation when joining a pod that already has shared certs.
    if [[ ! -s "$(hermes_app_dir)/certs/fullchain.pem" ]] \
      && [[ ! -s "$(hermes_fleet_dir)/certs/fullchain.pem" ]] \
      && [[ ! -s "${HOME}/openclaw-agents-app/certs/fullchain.pem" ]]; then
      ensure_tls_certs || true
    fi
    ensure_hermes_nginx_conf
    ensure_webhook_config_seed || true
    normalize_tls_certs || true
  fi

  # Stage a host-readable .env copy for podman --env-file (app tree becomes
  # UID-10000-only after prepare_app_for_container).
  local staged_env=""
  staged_env="$(mktemp)"
  if [[ -r "$(hermes_gateway_env_file)" ]]; then
    cp "$(hermes_gateway_env_file)" "$staged_env"
    chmod 600 "$staged_env"
    export HERMES_GATEWAY_ENV_FILE_HOST="$staged_env"
  else
    rm -f "$staged_env"
    staged_env=""
    unset HERMES_GATEWAY_ENV_FILE_HOST || true
  fi

  # Peer flag must be snapshotted before chown hides the 0700 app tree from the host.
  identyclaw_peer_snapshot

  prepare_app_for_container

  if hermes_is_pod_mode; then
    cmd_start_pod
  else
    cmd_start_standalone
  fi

  [[ -n "$staged_env" ]] && rm -f "$staged_env"
  unset HERMES_GATEWAY_ENV_FILE_HOST || true

  # Persist in volume config so rebuilds keep terminal sandboxes usable.
  ensure_egress_defaults
  ensure_sandbox_volumes
  # Optional Migadu mail (when HERMES_EMAIL is set in env.local).
  ensure_himalaya || echo "Warning: himalaya setup incomplete" >&2
  # Re-assert after gateway boot may have tightened HERMES_HOME to 0700.
  ensure_fleet_root_traversable || true
  echo "App dir owned by container hermes UID while running; use ./hermes.sh stop to reclaim for host edits."
  if hermes_is_pod_mode; then
    podman ps --filter "pod=${HERMES_POD}" --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}'
  else
    podman ps --filter "name=^${HERMES_CONTAINER}$" --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}'
  fi
}

cmd_start() {
  local targets t
  targets="$(resolve_profile_targets "${1:-}")"
  for t in $targets; do
    echo "==> start profile ${t}"
    select_profile "$t"
    ensure_profile_home "$t"
    cmd_start_one
  done
}

cmd_init() {
  local app env_file existed=0
  require_podman
  require_setup_prereqs || exit 1
  app="$(hermes_app_dir)"
  env_file="$(hermes_env_file)"
  [[ -f "$env_file" ]] && existed=1
  ensure_app_layout
  load_env
  echo "Pulling ${HERMES_IMAGE} ..."
  podman pull "$HERMES_IMAGE"
  echo "App dir: ${app}"
  if [[ "$existed" == "1" ]]; then
    echo "env.local already exists (leaving unchanged). To replace the -app dir: $0 nuke"
  fi
  echo "Next: ./hermes.sh setup   # populate -app; last: auto NEAR account + Passport mint"
}

# Wipe sibling -app (env.local, secrets, Passport keys, Hermes data) and re-run init.
cmd_nuke() {
  local yes=0 arg app
  for arg in "$@"; do
    case "$arg" in
      --yes|-y) yes=1 ;;
      -h|--help)
        echo "Usage: $0 nuke [--yes]"
        echo "  Deletes $(hermes_app_dir) and re-seeds env.local from the template."
        echo "  init never overwrites; nuke is the overwrite path."
        return 0
        ;;
      *)
        echo "Usage: $0 nuke [--yes]" >&2
        exit 1
        ;;
    esac
  done
  app="$(hermes_app_dir)"
  if ! app_dir_is_nukeable "$app"; then
    echo "Refusing to nuke ${app} (expected a sibling *-app directory, not HOME or the git checkout)" >&2
    exit 1
  fi
  if [[ -e "$app" ]]; then
    confirm_app_nuke "$app" "$yes" || { echo "aborted"; exit 1; }
    if command -v podman >/dev/null 2>&1; then
      cmd_stop >/dev/null 2>&1 || true
    fi
    restore_app_ownership 2>/dev/null || true
    remove_app_dir "$app" || exit 1
  else
    echo "No app dir yet at ${app} — running init"
  fi
  cmd_init
}

# Host-side idcp (used during setup when the gateway is stopped).
_idcp_host() {
  local app
  app="$(hermes_app_dir)"
  IDENTYCLAW_HOME="$app" HERMES_HOME="$app" HERMES_APP_DIR="$app" \
    node "$HERMES_ROOT/idcp/bin/idcp.mjs" "$@"
}

_idcp_account_id() {
  local app dir
  app="$(hermes_app_dir)"
  dir="${app}/secrets/near-credentials"
  if command -v python3 >/dev/null 2>&1; then
    python3 - "$dir" <<'PY'
import json, pathlib, sys
d = pathlib.Path(sys.argv[1])
if not d.is_dir():
    sys.exit(0)
files = sorted(d.glob("*.json"))
if not files:
    sys.exit(0)
try:
    raw = json.loads(files[0].read_text())
except Exception:
    sys.exit(0)
aid = raw.get("account_id") or raw.get("implicit_account_id") or ""
if aid:
    print(aid)
PY
  fi
}

# Install idcp deps + skill + volume hints.
_idcp_install_core() {
  ensure_app_layout
  ensure_idcp_layout
  local app
  app="$(hermes_app_dir)"
  if ! command -v npm >/dev/null 2>&1; then
    echo "npm required on host for IdentyClaw (idcp-install)" >&2
    exit 1
  fi
  if ! command -v node >/dev/null 2>&1; then
    echo "node required on host for IdentyClaw" >&2
    exit 1
  fi
  echo "Installing idcp deps in ${HERMES_ROOT}/idcp ..."
  (cd "$HERMES_ROOT/idcp" && npm install --omit=dev)

  # So Docker/Podman sandboxes (terminal backend) can reach idcp + secrets via host paths.
  if command -v python3 >/dev/null 2>&1 && [[ -f "$app/config.yaml" ]]; then
    python3 - "$app" "$HERMES_ROOT" <<'PY'
import sys, pathlib
app, repo = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
cfg = app / "config.yaml"
text = cfg.read_text()
vols = [
    f'    - "{repo / "idcp"}:/opt/idcp:ro"',
    f'    - "{app / "secrets"}:/opt/data/secrets:ro"',
    f'    - "{app / "secrets" / "identyclaw"}:/opt/data/secrets/identyclaw:rw"',
    f'    - "{app / "bin"}:/opt/data/bin:ro"',
]
marker = "# idcp-docker-volumes (managed by hermes.sh idcp-install)"
if marker in text:
    print("config.yaml already has idcp docker_volumes marker")
else:
    # Comment every volume line — bare "- ..." after a mapping breaks YAML parse.
    block = "\n".join([
        "",
        marker,
        "# Ensure terminal.docker_volumes includes:",
        *[("# " + v.lstrip()) for v in vols],
        "",
    ])
    cfg.write_text(text.rstrip() + "\n" + block)
    print(f"Appended idcp volume hints to {cfg}")
    print("Merge those lines into terminal.docker_volumes in config.yaml if not already listed.")
PY
  fi

  echo "Skill → ${app}/skills/identity/identyclaw/"
  echo "Secrets → ${app}/secrets/"
}

cmd_setup() {
  require_setup_prereqs || exit 1
  require_podman
  ensure_app_layout
  load_env
  if container_is_running "$HERMES_CONTAINER" || hermes_is_pod_mode; then
    echo "Stopping running gateway before setup..."
    if hermes_is_pod_mode; then
      stop_hermes_pod_stack
    else
      podman stop "$HERMES_CONTAINER" >/dev/null 2>&1 || true
      podman rm -f "$HERMES_CONTAINER" 2>/dev/null || true
    fi
  fi
  # Bypass s6 entrypoint — otherwise reconcile can start the gateway mid-wizard
  # and leave root-owned kanban locks hermes cannot write.
  clear_gateway_runtime_state
  echo "Running interactive setup (no gateway). Complete Nous Portal / API prompts in this TTY."
  run_hermes_cli "$HERMES_IMAGE" setup
  load_env
  ensure_egress_defaults
  restore_app_ownership
  _hermes_collect_operator_secrets
  _hermes_collect_passport_fields
  echo ""
  echo "=== IdentyClaw Passport ==="
  cmd_idcp_setup || true
  setup_ensure_self_signed_certs || true
  echo ""
  echo "Setup finished. Start with: ./hermes.sh start"
  echo "Then chat: ./hermes.sh chat    # console; or Telegram if configured during the wizard"
}

# Mail password + public host when missing (wizard does not collect these).
_hermes_collect_operator_secrets() {
  local envf password host
  envf="$(hermes_env_file)"
  load_env
  echo ""
  echo "==> Operator secrets (Enter skips; values already on disk are kept)"
  if [[ -n "${HERMES_EMAIL:-}" ]]; then
    if [[ -n "${HERMES_MAIL_PASSWORD:-}" ]]; then
      write_himalaya_secrets "$HERMES_MAIL_PASSWORD" || true
    elif ! podman unshare test -s "$(hermes_app_dir)/secrets/himalaya/imap.pass" 2>/dev/null \
      && ! [[ -s "$(hermes_app_dir)/secrets/himalaya/imap.pass" ]]; then
      password="$(identyclaw_prompt_secret "  Migadu mailbox password for ${HERMES_EMAIL} (Enter skips)")"
      if [[ -n "$password" ]]; then
        write_himalaya_secrets "$password" || true
      else
        echo "    (no mailbox password — later: ./hermes.sh himalaya-password)"
      fi
    fi
    ensure_himalaya || echo "    (himalaya layout incomplete — later: ./hermes.sh himalaya-install)" >&2
  fi
  if [[ -z "${HERMES_PUBLIC_HOST:-}" ]]; then
    host="$(identyclaw_prompt_with_default "  Public hostname (HERMES_PUBLIC_HOST, Enter skips)" "")"
    if [[ -n "$host" ]]; then
      upsert_env_local_kv "$envf" HERMES_PUBLIC_HOST "$host"
      export HERMES_PUBLIC_HOST="$host"
    fi
  fi
}

_hermes_collect_passport_fields() {
  local envf webhook avatar contact dotenv
  envf="$(hermes_env_file)"
  dotenv="$(hermes_gateway_env_file)"
  if [[ -r "$dotenv" ]]; then
    set -a
    # shellcheck disable=SC1090
    source "$dotenv" || true
    set +a
  fi
  load_env
  echo ""
  echo "==> Passport fields (Enter keeps the value; empty means collect at purchase.identyclaw.com)"
  webhook="$(hermes_passport_webhook_url)"
  avatar="${IDENTYCLAW_AVATAR_URL:-}"
  contact="$(hermes_passport_contact_uri)"
  if [[ -t 0 && "${SKIP_SETUP_PROMPTS:-0}" != "1" ]]; then
    [[ -z "$webhook" || "$webhook" == *127.0.0.1* || "$webhook" == *localhost* ]] \
      && webhook="$(identyclaw_prompt_with_default "  A2A / webhook URL" "$webhook")"
    [[ -z "$avatar" ]] && avatar="$(identyclaw_prompt_with_default "  Avatar image URL" "$avatar")"
    [[ -z "$contact" ]] && contact="$(identyclaw_prompt_with_default "  ContactURI" "$contact")"
  fi
  upsert_env_local_kv "$envf" IDENTYCLAW_WEBHOOK_URL "$webhook"
  upsert_env_local_kv "$envf" IDENTYCLAW_AVATAR_URL "$avatar"
  upsert_env_local_kv "$envf" IDENTYCLAW_CONTACT_URI "$contact"
  [[ -n "$webhook" ]] && export IDENTYCLAW_WEBHOOK_URL="$webhook"
  [[ -n "$avatar" ]] && export IDENTYCLAW_AVATAR_URL="$avatar"
  [[ -n "$contact" ]] && export IDENTYCLAW_CONTACT_URI="$contact"
}

# Natural IdentyClaw path: auto enroll (no operator input) → purchase guide → session.
# Invoked from setup (last step) or standalone to resume after mint.
cmd_idcp_setup() {
  ensure_app_layout
  load_env
  _idcp_install_core

  echo ""
  echo "Creating NEAR implicit account (automatic — no operator input) ..."
  local enroll_json account_id
  enroll_json="$(_idcp_host enroll)"
  echo "$enroll_json"
  account_id="$(
    printf '%s' "$enroll_json" | python3 -c '
import json,sys
try:
    d=json.load(sys.stdin)
except Exception:
    d={}
print(d.get("account_id") or "")
' 2>/dev/null || true
  )"
  account_id="${account_id//[[:space:]]/}"
  if [[ -z "$account_id" ]]; then
    account_id="$(_idcp_account_id)"
    account_id="${account_id//[[:space:]]/}"
  fi
  if [[ -z "$account_id" ]]; then
    echo "Could not determine implicit_account_id after enroll." >&2
    return 1
  fi
  echo "Recipient account (automatic): ${account_id}"

  local tmp_sess tmp_me
  tmp_sess="$(mktemp)"
  tmp_me="$(mktemp)"
  if _idcp_host ensure_session >"$tmp_sess" 2>/dev/null \
    && _idcp_host me >"$tmp_me" 2>/dev/null; then
    echo ""
    echo "Passport already active on home (api.identyclaw.com):"
    cat "$tmp_me"
    rm -f "$tmp_sess" "$tmp_me"
    _hermes_print_chat_next
    return 0
  fi
  rm -f "$tmp_sess" "$tmp_me"

  local dotenv
  dotenv="$(hermes_gateway_env_file)"
  if [[ -r "$dotenv" ]]; then
    set -a
    # shellcheck disable=SC1090
    source "$dotenv" || true
    set +a
  fi
  print_passport_purchase_guide \
    "$account_id" \
    "${IDENTYCLAW_WEBHOOK_URL:-$(hermes_passport_webhook_url)}" \
    "${IDENTYCLAW_AVATAR_URL:-}" \
    "${IDENTYCLAW_CONTACT_URI:-$(hermes_passport_contact_uri)}"

  if [[ ! -t 0 ]]; then
    echo "Non-interactive TTY: after minting, re-run: ./hermes.sh idcp-setup" >&2
    echo "Account id saved under $(hermes_app_dir)/secrets/near-credentials/" >&2
    return 0
  fi

  # shellcheck disable=SC2162
  read -r -p "Press Enter after the Passport mint confirms (Ctrl-C to pause; resume with ./hermes.sh idcp-setup) ... "

  local attempt=1 max_attempts=8
  while (( attempt <= max_attempts )); do
    echo "Activating home session (attempt ${attempt}/${max_attempts}) ..."
    if _idcp_host ensure_session && _idcp_host me; then
      echo ""
      echo "IdentyClaw home session ready."
      _hermes_print_chat_next
      return 0
    fi
    if (( attempt == max_attempts )); then
      break
    fi
    echo "Login failed — Passport may still be indexing, or mint not finished."
    # shellcheck disable=SC2162
    read -r -p "Press Enter to retry (or Ctrl-C and later: ./hermes.sh idcp-setup) ... "
    (( ++attempt ))
  done

  echo "Could not activate session yet. After mint confirms:" >&2
  echo "  ./hermes.sh idcp-setup" >&2
  echo "  # or: ./hermes.sh idcp ensure_session && ./hermes.sh idcp me" >&2
  return 1
}

_hermes_print_chat_next() {
  local tg="${TELEGRAM_BOT_USERNAME:-}"
  tg="${tg#@}"
  echo ""
  echo "After mint + start, chat as the operator:"
  echo "  Console:   ./hermes.sh chat"
  if [[ -n "$tg" ]]; then
    echo "  Telegram:  @${tg}"
  else
    echo "  Telegram:  configure during ./hermes.sh setup (Hermes wizard) or in $(hermes_gateway_env_file)"
  fi
}

cmd_idcp_install() {
  load_env
  _idcp_install_core
  echo "Next: ./hermes.sh idcp-setup   # enroll → purchase → ensure_session"
  if container_is_running "${HERMES_CONTAINER:-hermes}"; then
    echo "Gateway is running — recreate to pick up /opt/idcp mount: ./hermes.sh start"
  fi
}

# Opt-in Passport peer stack: auth + consolidated webhooks (RODiT /hooks/* + Passport A2A).
# Does not replace HMAC webhooks. Standalone identyclaw-a2a is removed — A2A lives under webhooks/a2a.
# App dir is often owned by container UID 10000 while the gateway runs — write via podman unshare then.
cmd_identyclaw_peer_install() {
  ensure_app_layout
  ensure_idcp_layout
  load_env
  local app pkg_auth pkg_hooks plugins_dir
  app="$(hermes_app_dir)"
  pkg_auth="$(identyclaw_auth_pkg)"
  pkg_hooks="$(identyclaw_webhooks_pkg)"
  plugins_dir="${app}/plugins"

  if ! command -v npm >/dev/null 2>&1 || ! command -v node >/dev/null 2>&1; then
    echo "node + npm required for IdentyClaw peer stack" >&2
    exit 1
  fi
  [[ -d "$pkg_auth" && -d "$pkg_hooks" ]] || {
    echo "missing IdentyClaw plugin checkouts:" >&2
    echo "  auth     → ${pkg_auth}" >&2
    echo "  webhooks → ${pkg_hooks}" >&2
    echo "Clone hermes-identyclaw next to hermes-agents (packages/auth + packages/webhooks)," >&2
    echo "or set IDENTYCLAW_AUTH_DIR / IDENTYCLAW_WEBHOOKS_DIR / IDENTYCLAW_MONOREPO_DIR." >&2
    exit 1
  }
  if [[ ! -d "${pkg_hooks}/a2a" ]]; then
    echo "webhooks package missing vendored A2A at ${pkg_hooks}/a2a" >&2
    echo "Run scripts/sync-a2a-into-webhooks.sh in hermes-identyclaw, or pull a newer checkout." >&2
    exit 1
  fi

  _idcp_install_core
  echo "Installing auth package deps in ${pkg_auth} ..."
  (cd "$pkg_auth" && npm install --omit=dev)

  # Host cannot mkdir/cp into a 0700 tree owned by the running gateway — use userns root.
  # Plugin dirs: identyclaw-auth + identyclaw-webhooks. Remove standalone identyclaw-a2a /
  # legacy a2a-platform so they cannot double-register platform identyclaw_a2a.
  if [[ ! -w "$app" ]]; then
    if ! command -v podman >/dev/null 2>&1; then
      echo "App dir ${app} is not writable (gateway owns it) and podman is missing." >&2
      echo "Stop the gateway and reclaim: ./hermes.sh stop && ./hermes.sh own host" >&2
      exit 1
    fi
    echo "App dir owned by gateway UID — installing plugins via podman unshare ..."
    podman unshare bash -c "
      set -euo pipefail
      mkdir -p $(printf '%q' "$app/plugins") $(printf '%q' "$app/bin") \
        $(printf '%q' "$app/run") $(printf '%q' "$app/logs")
      rm -rf $(printf '%q' "$app/plugins/a2a-platform") \
        $(printf '%q' "$app/plugins/identyclaw-a2a") \
        $(printf '%q' "$app/plugins/identyclaw-auth") \
        $(printf '%q' "$app/plugins/identyclaw-webhooks")
      mkdir -p $(printf '%q' "$app/plugins/identyclaw-auth") \
        $(printf '%q' "$app/plugins/identyclaw-webhooks")
      cp -a $(printf '%q' "$pkg_auth")/. $(printf '%q' "$app/plugins/identyclaw-auth/")
      cp -a $(printf '%q' "$pkg_hooks")/. $(printf '%q' "$app/plugins/identyclaw-webhooks/")
      rm -rf $(printf '%q' "$app/plugins/identyclaw-auth/.git") \
        $(printf '%q' "$app/plugins/identyclaw-webhooks/.git") \
        $(printf '%q' "$app/plugins/identyclaw-auth/__pycache__") \
        $(printf '%q' "$app/plugins/identyclaw-webhooks/__pycache__") \
        $(printf '%q' "$app/plugins/identyclaw-webhooks/a2a/__pycache__")
    "
    podman unshare touch "${app}/.identyclaw-peer-enabled"
    # Keep hermes ownership on new files when the tree is UID 10000.
    podman unshare bash -c "
      app=$(printf '%q' "$app")
      owner=\$(stat -c '%u' \"\$app\" 2>/dev/null || echo 10000)
      chown -R \"\$owner:\$owner\" \
        \"\$app/plugins/identyclaw-auth\" \
        \"\$app/plugins/identyclaw-webhooks\" \
        \"\$app/.identyclaw-peer-enabled\" 2>/dev/null || true
    "
  else
    mkdir -p "$plugins_dir" "$app/bin"
    rm -rf "${plugins_dir}/a2a-platform" \
      "${plugins_dir}/identyclaw-a2a" \
      "${plugins_dir}/identyclaw-auth" \
      "${plugins_dir}/identyclaw-webhooks"
    mkdir -p "${plugins_dir}/identyclaw-auth" \
      "${plugins_dir}/identyclaw-webhooks"
    cp -a "$pkg_auth"/. "${plugins_dir}/identyclaw-auth/"
    cp -a "$pkg_hooks"/. "${plugins_dir}/identyclaw-webhooks/"
    rm -rf "${plugins_dir}/identyclaw-auth/.git" \
      "${plugins_dir}/identyclaw-webhooks/.git" \
      "${plugins_dir}/identyclaw-auth/__pycache__" \
      "${plugins_dir}/identyclaw-webhooks/__pycache__" \
      "${plugins_dir}/identyclaw-webhooks/a2a/__pycache__"
    touch "${app}/.identyclaw-peer-enabled"
  fi
  # Refresh container-safe /opt/idcp wrappers (never bake a host packages path).
  ensure_idcp_layout

  # Enable plugins in config.yaml (opt-in). Merge into existing keys — never append a
  # second top-level plugins:/platforms: block (YAML last-wins would wipe Telegram).
  if command -v python3 >/dev/null 2>&1; then
    local merge_py="${HERMES_ROOT}/scripts/merge-identyclaw-peer-config.py"
    if [[ -w "$app" ]]; then
      python3 "$merge_py" "$app"
    else
      podman unshare python3 "$merge_py" "$app"
    fi
  fi

  # Resolve NEAR creds path for sidecar / gateway (upsert_env_local_kv already handles UID 10000)
  # Prefer .active pin when multiple *.json leftovers exist.
  local cred=""
  if [[ -w "$app" ]]; then
    if [[ -f "${app}/secrets/near-credentials/.active" ]]; then
      local base
      base="$(tr -d '[:space:]' <"${app}/secrets/near-credentials/.active")"
      [[ -n "$base" && -f "${app}/secrets/near-credentials/${base}" ]] \
        && cred="${app}/secrets/near-credentials/${base}"
    fi
    if [[ -z "$cred" && -d "${app}/secrets/near-credentials" ]]; then
      cred="$(find "${app}/secrets/near-credentials" -maxdepth 1 -name '*.json' | head -1 || true)"
    fi
  else
    cred="$(podman unshare bash -c "
      d=$(printf '%q' "${app}/secrets/near-credentials")
      if [[ -f \"\$d/.active\" ]]; then
        base=\$(tr -d '[:space:]' <\"\$d/.active\")
        if [[ -n \"\$base\" && -f \"\$d/\$base\" ]]; then
          echo \"\$d/\$base\"
          exit 0
        fi
      fi
      find \"\$d\" -maxdepth 1 -name '*.json' 2>/dev/null | head -1
    " || true)"
  fi
  if [[ -n "$cred" ]]; then
    upsert_env_local_kv "$(hermes_env_file)" NEAR_CREDENTIALS_FILE_PATH "$cred"
    upsert_env_local_kv "$(hermes_env_file)" RODIT_NEAR_CREDENTIALS_SOURCE file
    if [[ -e "$(hermes_gateway_env_file)" ]] || podman unshare test -e "$(hermes_gateway_env_file)" 2>/dev/null; then
      upsert_env_local_kv "$(hermes_gateway_env_file)" NEAR_CREDENTIALS_FILE_PATH "$cred"
      upsert_env_local_kv "$(hermes_gateway_env_file)" RODIT_NEAR_CREDENTIALS_SOURCE file
    fi
  fi
  upsert_env_local_kv "$(hermes_env_file)" IDENTYCLAW_AUTH_PORT "${IDENTYCLAW_AUTH_PORT:-9910}"
  upsert_env_local_kv "$(hermes_env_file)" IDENTYCLAW_HOOKS_PORT "${IDENTYCLAW_HOOKS_PORT:-9911}"

  echo ""
  echo "IdentyClaw peer stack installed (opt-in)."
  echo "  Plugins → ${plugins_dir}/identyclaw-auth , identyclaw-webhooks (A2A under webhooks/a2a)"
  echo "  Removed → standalone identyclaw-a2a (catalog consolidation — avoid double register)"
  echo "  Flag    → ${app}/.identyclaw-peer-enabled"
  if container_is_running "${HERMES_CONTAINER:-hermes}"; then
    echo ""
    echo "Gateway is running — recreate after env edits so plugins load:"
    echo "  ./hermes.sh start"
  fi
  echo ""
  echo "Next:"
  echo "  1. Ensure NEAR_CREDENTIALS_FILE_PATH → secrets/near-credentials/*.json"
  echo "     (JWT aud = RoditClient.getConfigOwnRodit().own_rodit.owner_id — do not hardcode)"
  echo "  2. Set A2A_PUBLIC_URL to your public HTTPS base (Agent Card / discovery)"
  echo "  3. ./hermes.sh start   # recreates gateway + in-pod auth sidecar + nginx /hooks + /api/login"
  echo "  4. ./hermes.sh build-nginx && restart if nginx routes are stale"
  echo "  (Optional host-only debug: ./hermes.sh identyclaw-auth-start — not used by the gateway)"
  echo "  (Optional agent-face: ./hermes.sh identyclaw-presence-install — separate from Passport peer)"
}

# Optional presence (identyclaw-presence): LiveKit/Anam face + Recall meeting join.
# Does NOT install peer A2A/webhooks. Passport core = auth alone.
# Face/meeting agents (e.g. Mateo): auth + presence.
# Never writes ANAM_* / LIVEKIT_* / RECALL_* — only optional IDENTYCLAW_PRESENCE_CONTROL_URL.
cmd_identyclaw_presence_install() {
  ensure_app_layout
  ensure_idcp_layout
  load_env
  local app pkg_auth pkg_presence plugins_dir
  app="$(hermes_app_dir)"
  pkg_auth="$(identyclaw_auth_pkg)"
  pkg_presence="$(identyclaw_presence_pkg)"
  plugins_dir="${app}/plugins"

  [[ -d "$pkg_auth" && -d "$pkg_presence" ]] || {
    echo "missing IdentyClaw checkouts for agent-face:" >&2
    echo "  auth     → ${pkg_auth}" >&2
    echo "  presence → ${pkg_presence}" >&2
    echo "Clone hermes-identyclaw next to hermes-agents (packages/auth + packages/presence)," >&2
    echo "or set IDENTYCLAW_AUTH_DIR / IDENTYCLAW_PRESENCE_DIR / IDENTYCLAW_MONOREPO_DIR." >&2
    exit 1
  }

  _idcp_install_core
  echo "Installing auth package deps in ${pkg_auth} ..."
  (cd "$pkg_auth" && npm install --omit=dev)

  if [[ ! -w "$app" ]]; then
    if ! command -v podman >/dev/null 2>&1; then
      echo "App dir ${app} is not writable (gateway owns it) and podman is missing." >&2
      echo "Stop the gateway and reclaim: ./hermes.sh stop && ./hermes.sh own host" >&2
      exit 1
    fi
    echo "App dir owned by gateway UID — installing presence plugins via podman unshare ..."
    podman unshare bash -c "
      set -euo pipefail
      mkdir -p $(printf '%q' "$app/plugins") $(printf '%q' "$app/bin")
      rm -rf $(printf '%q' "$app/plugins/identyclaw-auth") \
        $(printf '%q' "$app/plugins/identyclaw-presence")
      mkdir -p $(printf '%q' "$app/plugins/identyclaw-auth") \
        $(printf '%q' "$app/plugins/identyclaw-presence")
      cp -a $(printf '%q' "$pkg_auth")/. $(printf '%q' "$app/plugins/identyclaw-auth/")
      cp -a $(printf '%q' "$pkg_presence")/. $(printf '%q' "$app/plugins/identyclaw-presence/")
      rm -rf $(printf '%q' "$app/plugins/identyclaw-auth/.git") \
        $(printf '%q' "$app/plugins/identyclaw-presence/.git") \
        $(printf '%q' "$app/plugins/identyclaw-auth/__pycache__") \
        $(printf '%q' "$app/plugins/identyclaw-presence/__pycache__")
    "
    podman unshare bash -c "
      app=$(printf '%q' "$app")
      owner=\$(stat -c '%u' \"\$app\" 2>/dev/null || echo 10000)
      chown -R \"\$owner:\$owner\" \
        \"\$app/plugins/identyclaw-auth\" \
        \"\$app/plugins/identyclaw-presence\" 2>/dev/null || true
    "
  else
    mkdir -p "$plugins_dir" "$app/bin"
    rm -rf "${plugins_dir}/identyclaw-auth" "${plugins_dir}/identyclaw-presence"
    mkdir -p "${plugins_dir}/identyclaw-auth" "${plugins_dir}/identyclaw-presence"
    cp -a "$pkg_auth"/. "${plugins_dir}/identyclaw-auth/"
    cp -a "$pkg_presence"/. "${plugins_dir}/identyclaw-presence/"
    rm -rf "${plugins_dir}/identyclaw-auth/.git" \
      "${plugins_dir}/identyclaw-presence/.git" \
      "${plugins_dir}/identyclaw-auth/__pycache__" \
      "${plugins_dir}/identyclaw-presence/__pycache__"
  fi
  ensure_idcp_layout

  if command -v python3 >/dev/null 2>&1; then
    local merge_py="${HERMES_ROOT}/scripts/merge-identyclaw-presence-config.py"
    if [[ -w "$app" ]]; then
      python3 "$merge_py" "$app"
    else
      podman unshare python3 "$merge_py" "$app"
    fi
  fi

  # Wire control URL only when already set (do not invent ANAM_*/LIVEKIT_*/RECALL_*).
  if [[ -n "${IDENTYCLAW_PRESENCE_CONTROL_URL:-}" ]]; then
    upsert_env_local_kv "$(hermes_env_file)" IDENTYCLAW_PRESENCE_CONTROL_URL \
      "$IDENTYCLAW_PRESENCE_CONTROL_URL"
    if [[ -e "$(hermes_gateway_env_file)" ]] || podman unshare test -e "$(hermes_gateway_env_file)" 2>/dev/null; then
      upsert_env_local_kv "$(hermes_gateway_env_file)" IDENTYCLAW_PRESENCE_CONTROL_URL \
        "$IDENTYCLAW_PRESENCE_CONTROL_URL"
    fi
  fi

  echo ""
  echo "IdentyClaw presence (agent-face + Recall meeting join) installed."
  echo "  Plugins → ${plugins_dir}/identyclaw-auth , identyclaw-presence"
  echo "  CLI     → hermes presence <status|start|stop|speak>  (NOT hermes identyclaw presence_*)"
  echo "  Recall  → hermes presence start --channel recall --meeting-url URL [--bot-name NAME]"
  echo "  Env     → IDENTYCLAW_PRESENCE_CONTROL_URL only (unset → contract stub)"
  echo "  Secrets → never set ANAM_* / LIVEKIT_* / RECALL_* here; they stay on livekitworker-idc"
  echo "  Control → worker TODO item 14 + docs/PRESENCE-CONTROL-PLANE.md"
  echo "  Session → start a new chat session so the model sees presence_* tools"
  if container_is_running "${HERMES_CONTAINER:-hermes}"; then
    echo ""
    echo "Gateway is running — recreate so plugins load:"
    echo "  ./hermes.sh start"
  fi
}

cmd_identyclaw_auth_start() {
  ensure_app_layout
  load_env
  local app pkg pidfile logfile port
  app="$(hermes_app_dir)"
  pkg="$(identyclaw_auth_pkg)"
  pidfile="${app}/run/identyclaw-auth.pid"
  logfile="${app}/logs/identyclaw-auth.log"
  port="${IDENTYCLAW_AUTH_PORT:-9910}"
  if [[ -w "$app" ]]; then
    mkdir -p "${app}/run" "${app}/logs"
  else
    podman unshare mkdir -p "${app}/run" "${app}/logs"
  fi
  if [[ -r "$pidfile" ]] || podman unshare test -r "$pidfile" 2>/dev/null; then
    local oldpid
    oldpid="$(cat "$pidfile" 2>/dev/null || podman unshare cat "$pidfile" 2>/dev/null || true)"
    if [[ -n "$oldpid" ]] && kill -0 "$oldpid" 2>/dev/null; then
      echo "Auth sidecar already running (pid ${oldpid})"
      return 0
    fi
  fi
  [[ -d "$pkg/node_modules" ]] || (cd "$pkg" && npm install --omit=dev)
  if [[ -z "${NEAR_CREDENTIALS_FILE_PATH:-}" ]]; then
    local cred
    if [[ -w "$app" ]]; then
      cred="$(find "${app}/secrets/near-credentials" -maxdepth 1 -name '*.json' 2>/dev/null | head -1 || true)"
    else
      cred="$(podman unshare bash -c "find $(printf '%q' "${app}/secrets/near-credentials") -maxdepth 1 -name '*.json' 2>/dev/null | head -1" || true)"
    fi
    [[ -n "$cred" ]] && export NEAR_CREDENTIALS_FILE_PATH="$cred" RODIT_NEAR_CREDENTIALS_SOURCE=file
  fi
  export IDENTYCLAW_HOME="$app" HERMES_HOME="$app" IDENTYCLAW_AUTH_PORT="$port"
  # Sidecar binds host 127.0.0.1; logs/pid may live under container-owned app dir.
  if [[ -w "$app" ]]; then
    nohup node "${pkg}/bin/sidecar.mjs" --port "$port" >>"$logfile" 2>&1 &
    echo $! >"$pidfile"
  else
    # Log on host-writable path under the package; keep pid via unshare.
    logfile="${pkg}/.sidecar.log"
    nohup node "${pkg}/bin/sidecar.mjs" --port "$port" >>"$logfile" 2>&1 &
    echo $! | podman unshare tee "$pidfile" >/dev/null
  fi
  sleep 0.3
  local pid
  pid="$(cat "$pidfile" 2>/dev/null || podman unshare cat "$pidfile" 2>/dev/null || true)"
  if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
    echo "Auth sidecar listening on 127.0.0.1:${port} (pid ${pid}, log ${logfile})"
  else
    echo "Auth sidecar failed to start — see ${logfile}" >&2
    exit 1
  fi
}

cmd_identyclaw_auth_stop() {
  local app pidfile
  app="$(hermes_app_dir)"
  pidfile="${app}/run/identyclaw-auth.pid"
  if [[ -f "$pidfile" ]]; then
    kill "$(cat "$pidfile")" 2>/dev/null || true
    rm -f "$pidfile"
    echo "Auth sidecar stopped"
  else
    echo "No auth sidecar pidfile"
  fi
}

cmd_idcp() {
  ensure_app_layout
  ensure_idcp_layout
  load_env
  local app
  app="$(hermes_app_dir)"
  if [[ ! -d "$HERMES_ROOT/idcp/node_modules" ]]; then
    echo "Run ./hermes.sh setup (or idcp-install) first" >&2
    exit 1
  fi
  if container_is_running "$HERMES_CONTAINER"; then
    # Prefer in-container helper (same UID / mounts as the agent).
    local path_env
    path_env="${app}/bin:/opt/data/bin:/opt/hermes/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
    podman exec \
      -e "IDENTYCLAW_HOME=${app}" \
      -e "HERMES_HOME=${app}" \
      -e "PATH=${path_env}" \
      "$HERMES_CONTAINER" \
      node /opt/idcp/bin/idcp.mjs "$@"
  else
    _idcp_host "$@"
  fi
}

cmd_stop() {
  local targets t
  require_podman
  targets="$(resolve_profile_targets "${1:-}")"
  for t in $targets; do
    echo "==> stop profile ${t}"
    select_profile "$t"
    load_env
    if hermes_is_pod_mode || podman pod exists "${HERMES_POD:-hermes-agent-pod}" 2>/dev/null \
      || container_is_running "${HERMES_CONTAINER:-hermes}" 2>/dev/null; then
      stop_hermes_pod_stack
      echo "Stopped containers for profile ${t} (pod ${HERMES_POD:-hermes-agent-pod})"
    else
      podman rm -f "$(identyclaw_auth_container)" 2>/dev/null || true
      podman stop "$HERMES_CONTAINER" 2>/dev/null || true
      podman rm -f "$HERMES_CONTAINER" 2>/dev/null || true
      echo "Stopped ${HERMES_CONTAINER}"
    fi
    restore_app_ownership
  done
}

cmd_status() {
  local targets t
  require_podman
  load_fleet_env_only
  echo "Repo:     $HERMES_ROOT"
  echo "Fleet:    $(hermes_fleet_dir)"
  echo "Profiles: $(configured_profile_ids)"
  echo "Image:    ${HERMES_IMAGE:-?(run init)}"
  targets="$(resolve_profile_targets "${1:-}")"
  for t in $targets; do
    select_profile "$t"
    load_env
    echo ""
    echo "── profile ${t} ──"
    echo "  Home:    $(hermes_app_dir)"
    echo "  Mode:    ${HERMES_DEPLOY_MODE:-standalone}"
    echo "  Pod:     ${HERMES_POD:-}"
    echo "  Container: ${HERMES_CONTAINER:-}"
    if [[ -n "${HERMES_PUBLIC_HOST:-}" ]]; then
      echo "  Ingress: https://${HERMES_PUBLIC_HOST}:${HERMES_INGRESS_PORT:-8443}/health"
    fi
    if container_is_running "${HERMES_CONTAINER:-}"; then
      podman ps --filter "name=^${HERMES_CONTAINER}$" \
        --format '  {{.Names}}  {{.Status}}  {{.Ports}}' || true
    else
      echo "  (gateway not running)"
    fi
    if profile_camofox_enabled "$t"; then
      local camo novnc state
      camo="$(profile_camofox_container "$t")"
      novnc="$(profile_camofox_novnc_port "$t")"
      state="$(profile_camofox_state "$t")"
      if container_is_running "$camo"; then
        podman ps --filter "name=^${camo}$" \
          --format '  {{.Names}}  {{.Status}}' || true
        if pod_publishes_host_port "${HERMES_POD}" "$novnc"; then
          echo "  Camofox noVNC: http://127.0.0.1:${novnc}/vnc.html (tunnel; password in ${state}/vnc-password)"
        else
          echo "  Camofox noVNC: :${novnc} not on host loopback (API still in-pod; recreate owned pod to tunnel)"
        fi
        echo "  Camofox API:  ${HERMES_CAMOFOX_URL:-http://127.0.0.1:$(profile_camofox_api_port "$t")} (pod-local)"
      else
        echo "  Camofox: enabled but not running"
      fi
    else
      echo "  Camofox: disabled (set $(profile_env_prefix "$t")_CAMOFOX=1 in fleet env.local)"
    fi
  done
}

cmd_generate_certs() {
  require_podman
  ensure_app_layout
  load_env
  ensure_tls_certs "$@"
  echo "Next (pod mode): ./hermes.sh build-nginx && ./hermes.sh start"
}

cmd_build_nginx() {
  require_podman
  load_env
  build_hermes_nginx_image
}

cmd_logs() {
  require_podman
  load_env
  podman logs --tail "${LINES:-100}" -f "$HERMES_CONTAINER"
}

cmd_pull() {
  require_podman
  load_env
  podman pull "$HERMES_IMAGE"
  echo "Pulled ${HERMES_IMAGE}. Recreate with: ./hermes.sh start"
}

cmd_chat() {
  require_podman
  ensure_app_layout
  ensure_idcp_layout
  load_env
  local app path_env
  app="$(hermes_app_dir)"
  path_env="${app}/bin:/opt/data/bin:/opt/hermes/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
  if container_is_running "$HERMES_CONTAINER"; then
    # Gateway may have left host-root-owned crumbs; hermes must own .env (0600).
    prepare_app_for_container || true
    # Gateway image PATH may omit /opt/hermes/bin when we prepend app bin.
    exec podman exec -it \
      -e "PATH=${path_env}" \
      -e "HERMES_HOME=${app}" \
      -e "IDENTYCLAW_HOME=${app}" \
      -e "HOME=${app}" \
      "$HERMES_CONTAINER" \
      /opt/hermes/bin/hermes "$@"
  fi
  echo "Note: gateway '${HERMES_CONTAINER}' is not running — starting ephemeral chat with Podman socket." >&2
  echo "  For a persistent gateway (recommended): ./hermes.sh start" >&2
  run_hermes_cli "$HERMES_IMAGE" "$@"
  restore_app_ownership
}

cmd_exec() {
  require_podman
  ensure_app_layout
  load_env
  if [[ "${1:-}" == "--" ]]; then shift; fi
  if [[ $# -eq 0 ]]; then
    echo "usage: ./hermes.sh exec -- <cmd...>" >&2
    exit 1
  fi
  if container_is_running "$HERMES_CONTAINER"; then
    local app path_env
    app="$(hermes_app_dir)"
    path_env="${app}/bin:/opt/data/bin:/opt/hermes/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
    podman exec -it \
      -e "PATH=${path_env}" \
      -e "HERMES_HOME=${app}" \
      -e "IDENTYCLAW_HOME=${app}" \
      -e "HOME=${app}" \
      "$HERMES_CONTAINER" "$@"
  else
    # If first arg is already "hermes", drop it — entrypoint is hermes.
    if [[ "$1" == "hermes" ]]; then shift; fi
    run_hermes_cli "$HERMES_IMAGE" "$@"
    restore_app_ownership
  fi
}

cmd_own() {
  require_podman
  load_env
  local who="${1:-host}"
  case "$who" in
    host)
      if container_is_running "$HERMES_CONTAINER" \
        || container_is_running "${HERMES_NGINX_CONTAINER:-hermes-nginx}"; then
        echo "Stop the gateway first: ./hermes.sh stop" >&2
        exit 1
      fi
      restore_app_ownership
      echo "App dir owned by host user: $(hermes_app_dir)"
      ;;
    *)
      echo "usage: ./hermes.sh own host" >&2
      exit 1
      ;;
  esac
}

cmd_himalaya_install() {
  require_podman
  ensure_app_layout
  load_env
  if ! himalaya_has_accounts; then
    export HERMES_EMAIL="${HERMES_EMAIL:-hermes@agenthood.me}"
    export HERMES_EMAIL_DISPLAY_NAME="${HERMES_EMAIL_DISPLAY_NAME:-Hermes Trimegisto}"
  fi
  echo "Installing Himalaya accounts:"
  himalaya_account_defs | while IFS='|' read -r acct email display def; do
    if [[ "$def" == "1" ]]; then
      echo "  - ${acct}: ${email} (${display}) [default]"
    else
      echo "  - ${acct}: ${email} (${display})"
    fi
  done
  install_himalaya_binary
  write_himalaya_config
  write_himalaya_helpers
  if [[ -n "${HERMES_MAIL_IMPORT_DIR:-}" && -d "${HERMES_MAIL_IMPORT_DIR}" ]]; then
    import_himalaya_passwords_from_dir "${HERMES_MAIL_IMPORT_DIR}"
  elif [[ -n "${HERMES_MAIL_PASSWORD:-}" ]]; then
    write_himalaya_secrets "$HERMES_MAIL_PASSWORD"
  else
    echo "Password not in env — next: ./hermes.sh himalaya-password [--from-infra]"
  fi
  if container_is_running "${HERMES_CONTAINER:-hermes}"; then
    ensure_sandbox_volumes || true
  fi
  echo "Done. Test with: ./hermes.sh himalaya-test"
}

# True if NAME is a configured Himalaya account (hermes, founder, …).
himalaya_is_known_account() {
  local want="${1:?}" line name
  while IFS= read -r line; do
    IFS='|' read -r name _ _ _ <<<"$line"
    [[ "$name" == "$want" ]] && return 0
  done < <(himalaya_account_defs 2>/dev/null || true)
  return 1
}

cmd_himalaya_password() {
  require_podman
  ensure_app_layout
  load_env
  local arg="${1:-}" acct="" password=""
  local usage=$'usage:\n  ./hermes.sh himalaya-password              # prompt for default account\n  ./hermes.sh himalaya-password hermes       # prompt for account "hermes"\n  ./hermes.sh himalaya-password --account hermes\n  ./hermes.sh himalaya-password --from-infra\n  ./hermes.sh himalaya-password --password SECRET [--account NAME]'

  case "$arg" in
    --from-infra|--import)
      local dir="${HERMES_MAIL_IMPORT_DIR:-}"
      if [[ -z "$dir" ]]; then
        dir="$(cd "${HERMES_ROOT}/../infra-app/mail" 2>/dev/null && pwd || true)"
      fi
      [[ -n "$dir" && -d "$dir" ]] || {
        echo "$usage" >&2
        echo "  set HERMES_MAIL_IMPORT_DIR to infra-app/mail (smtp.env + smtp-password.*)" >&2
        exit 1
      }
      export HERMES_MAIL_IMPORT_DIR="$dir"
      import_himalaya_passwords_from_dir "$dir"
      return
      ;;
    --account|-a)
      acct="${2:?account name required}"
      shift 2 || true
      # optional --password after --account
      if [[ "${1:-}" == "--password" || "${1:-}" == "-p" ]]; then
        password="${2:?}"
        shift 2 || true
      fi
      ;;
    --password)
      password="${2:?}"
      shift 2 || true
      if [[ "${1:-}" == "--account" || "${1:-}" == "-a" ]]; then
        acct="${2:?}"
        shift 2 || true
      fi
      ;;
    --help|-h)
      echo "$usage"
      return 0
      ;;
    "")
      ;;
    *)
      # Bare name of a known account → prompt for that account (NOT treat as password).
      if himalaya_is_known_account "$arg"; then
        acct="$arg"
      else
        # Legacy: PASSWORD [ACCOUNT]
        password="$arg"
        acct="${2:-}"
      fi
      ;;
  esac

  acct="${acct:-$(himalaya_default_account 2>/dev/null || echo default)}"
  password="${password:-${HERMES_MAIL_PASSWORD:-}}"

  if [[ -z "$password" ]]; then
    if [[ -t 0 ]]; then
      printf "Migadu password for account %s: " "$acct" >&2
      # shellcheck disable=SC2162
      read -rs password
      echo >&2
    else
      echo "$usage" >&2
      exit 1
    fi
  fi
  [[ -n "$password" ]] || {
    echo "empty password — aborted" >&2
    exit 1
  }
  # Guard the footgun that stored the literal account name as the password.
  if [[ "$password" == "$acct" ]]; then
    echo "refusing to store password equal to account name '${acct}'" >&2
    echo "Run: ./hermes.sh himalaya-password ${acct}" >&2
    echo "  then paste the Migadu mailbox password at the prompt." >&2
    exit 1
  fi

  write_himalaya_account_secret "$acct" "$password" \
    "$([[ "$acct" == "$(himalaya_default_account 2>/dev/null || true)" ]] && echo 1 || echo 0)"
}

cmd_himalaya_test() {
  require_podman
  ensure_app_layout
  load_env
  himalaya_test
}

cmd_migrate_olivia() {
  bash "${HERMES_ROOT}/scripts/migrate-olivia-from-openclaw.sh" "$@"
}

cmd_migrate_cornelius() {
  bash "${HERMES_ROOT}/scripts/migrate-cornelius-from-openclaw.sh" "$@"
}

# Optional leading profile selector: ./hermes.sh [-p PROFILE|all] <cmd> …
# Also accepts legacy OpenClaw ids (agent-b → trimegisto, agent-c → cornelius, agent-l → default).
main() {
  local cmd profile_arg=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -p|--profile)
        profile_arg="${2:-}"
        shift 2 || true
        ;;
      --profile=*)
        profile_arg="${1#--profile=}"
        shift
        ;;
      *)
        break
        ;;
    esac
  done
  cmd="${1:-}"
  shift || true

  # Bare profile as first positional for start/stop/status/logs: ./hermes.sh start trimegisto
  case "$cmd" in
    start|stop|status|logs)
      if [[ -z "$profile_arg" && -n "${1:-}" ]]; then
        case "$1" in
          all|default|trimegisto|hermes|olivia|cornelius|agent-b|agent-c|agent-l|lemuel)
            profile_arg="$1"
            shift || true
            ;;
        esac
      fi
      ;;
  esac

  if [[ -n "$profile_arg" ]]; then
    case "$cmd" in
      start|stop|status)
        # These commands iterate targets themselves.
        ;;
      logs|chat|exec|idcp|idcp-setup|idcp-install|identyclaw-peer-install|identyclaw-presence-install|identyclaw-auth-start|identyclaw-auth-stop|himalaya-install|himalaya-password|himalaya-test|generate-certs|own)
        select_profile "$(hermes_normalize_profile_id "$profile_arg")"
        ;;
    esac
  fi

  case "$cmd" in
    init) cmd_init "$@" ;;
    nuke) cmd_nuke "$@" ;;
    setup) cmd_setup "$@" ;;
    start) cmd_start "${profile_arg:-${1:-}}" ;;
    stop) cmd_stop "${profile_arg:-${1:-}}" ;;
    status) cmd_status "${profile_arg:-${1:-}}" ;;
    logs)
      [[ -n "$profile_arg" ]] || select_profile default
      load_env
      cmd_logs "$@"
      ;;
    pull) cmd_pull "$@" ;;
    chat)
      [[ -n "$profile_arg" ]] || select_profile default
      load_env
      cmd_chat "$@"
      ;;
    exec)
      [[ -n "$profile_arg" ]] || select_profile default
      load_env
      cmd_exec "$@"
      ;;
    own) cmd_own "$@" ;;
    idcp-setup) cmd_idcp_setup "$@" ;;
    idcp-install) cmd_idcp_install "$@" ;;
    idcp) cmd_idcp "$@" ;;
    identyclaw-peer-install) cmd_identyclaw_peer_install "$@" ;;
    identyclaw-presence-install) cmd_identyclaw_presence_install "$@" ;;
    identyclaw-auth-start) cmd_identyclaw_auth_start "$@" ;;
    identyclaw-auth-stop) cmd_identyclaw_auth_stop "$@" ;;
    himalaya-install) cmd_himalaya_install "$@" ;;
    himalaya-password) cmd_himalaya_password "$@" ;;
    himalaya-test) cmd_himalaya_test "$@" ;;
    generate-certs) cmd_generate_certs "$@" ;;
    build-nginx) cmd_build_nginx "$@" ;;
    migrate-olivia) cmd_migrate_olivia "$@" ;;
    migrate-cornelius) cmd_migrate_cornelius "$@" ;;
    -h|--help|help|"") usage ;;
    *)
      echo "Unknown command: $cmd" >&2
      usage
      exit 1
      ;;
  esac
}

main "$@"
