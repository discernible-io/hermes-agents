#!/usr/bin/env bash
# rollout-image.sh — build the fleet image, recreate every gateway island on it,
# verify. One command per sync; the operator runs this after sync-upstream.sh.
#
# Usage:
#   deploy/rollout-image.sh --capture          # refresh deploy/fleet-inspect.json
#                                              # (chmod 600, gitignored — contains env)
#   deploy/rollout-image.sh [--skip-build]     # build + recreate all islands + verify
#   deploy/rollout-image.sh --skip-build --islands "hermes"   # one island
#
# Env: ISLANDS (default "hermes hermes-cornelius"), ROLLBACK_IMAGE (kept for
# instant recovery; default = the published base the islands ran before).
set -euo pipefail
cd "$(dirname "$0")/.."

TAG="localhost/hermes-agent:$(date +%Y%m%d)"
ISLANDS="${ISLANDS:-hermes hermes-trimegisto}"
INSPECT="deploy/fleet-inspect.json"
# dedalo43 ingress: fleet nginx on 8443 (9088 was cornelius; not on this host)
INGRESS="${INGRESS:-8443}"
SKIP_BUILD=0
CAPTURE=0
ARGS=""
for a in "$@"; do
    case "$a" in
        --capture) CAPTURE=1 ;;
        --skip-build) SKIP_BUILD=1 ;;
        --islands) shift; ISLANDS="$1" ;;
        *) ARGS+=("$a") ;;
    esac
done

if [ $CAPTURE -eq 1 ]; then
    # shellcheck disable=SC2086
    podman inspect $ISLANDS > "$INSPECT"
    chmod 600 "$INSPECT"
    echo "captured $ISLANDS -> $INSPECT (gitignored, contains env)"
    exit 0
fi

if [ $SKIP_BUILD -eq 0 ]; then
    echo "=== building $TAG"
    podman build -t "$TAG" -f Dockerfile .
fi
[ -f "$INSPECT" ] || { echo "FATAL: $INSPECT missing — run 'deploy/rollout-image.sh --capture' on the RUNNING fleet first" >&2; exit 1; }

for island in $ISLANDS; do
    echo "=== recreating $island on $TAG"
    INSPECT_FILE="$INSPECT" deploy/recreate-gateway.sh "$island" "$TAG"
    sleep 45
    st=$(podman ps --format '{{.Names}} {{.Status}}' | awk -v n="$island" '$1==n{print substr($0, index($0,$2))}')
    case "${st:-}" in
        Up*) ;;
        *) echo "FAIL: $island not steady ($st) — check 'podman logs $island'; rollback: recreate with the previous image tag" >&2; exit 1 ;;
    esac
    ISLANDS="$island" INGRESS="$INGRESS" deploy/fleet-verify.sh || { echo "FAIL: verification failed for $island — rollback before proceeding" >&2; exit 1; }
done

echo "=== rollout complete: $ISLANDS on $TAG"
echo "rollback: deploy/recreate-gateway.sh <island> <previous-image-tag>  (with the same $INSPECT)"
