#!/usr/bin/env bash
# Shared fleet image rollout script.
# Machine-specific settings are supplied through environment variables.

set -euo pipefail
cd "$(dirname "$0")/.."

TAG="localhost/hermes-agent:$(date +%Y%m%d)"
ISLANDS="${ISLANDS:-hermes hermes-cornelius}"
INGRESS="${INGRESS:-8443 9088}"
INSPECT="${INSPECT_FILE:-/tmp/opencode/fleet-inspect-20261210.json}"
STARTUP_WAIT="${STARTUP_WAIT:-45}"

SKIP_BUILD=0
CAPTURE=0

while (($#)); do
    case "$1" in
        --capture)
            CAPTURE=1
            shift
            ;;
        --skip-build)
            SKIP_BUILD=1
            shift
            ;;
        --islands)
            [[ $# -ge 2 ]] || {
                echo "FATAL: --islands requires a value" >&2
                exit 2
            }
            ISLANDS="$2"
            shift 2
            ;;
        *)
            echo "FATAL: unknown argument: $1" >&2
            exit 2
            ;;
    esac
done

read -r -a island_list <<< "$ISLANDS"

((${#island_list[@]})) || {
    echo "FATAL: no islands configured" >&2
    exit 1
}

[[ "$STARTUP_WAIT" =~ ^[0-9]+$ ]] || {
    echo "FATAL: STARTUP_WAIT must be an integer" >&2
    exit 1
}

if ((CAPTURE)); then
    mkdir -p "$(dirname "$INSPECT")"
    podman inspect "${island_list[@]}" > "$INSPECT"
    chmod 600 "$INSPECT"
    echo "Captured ${ISLANDS} -> ${INSPECT}"
    exit 0
fi

if ((SKIP_BUILD == 0)); then
    echo "=== building $TAG"
    podman build -t "$TAG" -f Dockerfile .
fi

[[ -f "$INSPECT" ]] || {
    echo "FATAL: inspection file missing: $INSPECT" >&2
    echo "Run rollout-image.sh --capture first" >&2
    exit 1
}

for island in "${island_list[@]}"; do
    echo "=== recreating $island on $TAG"

    INSPECT_FILE="$INSPECT" \
        deploy/recreate-gateway.sh "$island" "$TAG"

    sleep "$STARTUP_WAIT"

    st=$(podman ps --format '{{.Names}} {{.Status}}' |
        awk -v n="$island" '$1 == n {$1=""; sub(/^ /,""); print; exit}')

    case "${st:-}" in
        Up*) echo "PASS: $island is $st" ;;
        *)
            echo "FAIL: $island not steady ($st)" >&2
            echo "Check: podman logs $island" >&2
            exit 1
            ;;
    esac

    if ! ISLANDS="$island" INGRESS="$INGRESS" \
        deploy/fleet-verify.sh; then
        echo "FAIL: verification failed for $island" >&2
        echo "Rollback before proceeding" >&2
        exit 1
    fi
done

echo "=== rollout complete: ${ISLANDS} on ${TAG}"
echo "Rollback: deploy/recreate-gateway.sh <island> <previous-image-tag>"
