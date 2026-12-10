#!/usr/bin/env bash
# fleet-verify.sh — one-shot fleet health gate. Exit code = number of failures.
# Usage: deploy/fleet-verify.sh
# Env overrides: ISLANDS ("hermes hermes-cornelius"), INGRESS ("8443 9088"),
#                PROBE_PATH (default /opt/data/a2a-probe.sh inside each island)
set -u
ISLANDS="${ISLANDS:-hermes hermes-cornelius}"
INGRESS="${INGRESS:-8443 9088}"
PROBE_PATH="${PROBE_PATH:-/opt/data/a2a-probe.sh}"

fails=0
say() { printf '%s\n' "$*"; }
fail() { fails=$((fails+1)); say "FAIL  $*"; }
pass() { say "PASS  $*"; }

for island in $ISLANDS; do
    st=$(podman ps --format '{{.Names}} {{.Status}}' | awk -v n="$island" '$1==n{print $2, $3}')
    case "$st" in
        Up*) pass "$island: $st" ;;
        *)   fail "$island: not Up ($st)"; continue ;;
    esac
    if podman exec "$island" sh -c \
        'tail -n 400 "$HERMES_HOME/logs/agent.log" 2>/dev/null | grep -q "identyclaw_a2a connected"'; then
        pass "$island: identyclaw_a2a connected"
    else
        fail "$island: no recent a2a connect in agent.log"
    fi
    if timeout 240 podman exec "$island" bash "$PROBE_PATH" > /tmp/fv-probe-$island.log 2>&1; then
        pass "$island: probe $(tail -1 /tmp/fv-probe-$island.log)"
    else
        fails=$((fails+1))
        say "FAIL  $island: probe exit $? — $(tail -2 /tmp/fv-probe-$island.log | tr '\n' ' ' | cut -c1-160)"
    fi
done

for port in $INGRESS; do
    code=$(curl -sk -o /dev/null -w '%{http_code}' --max-time 10 "https://127.0.0.1:$port/health" 2>/dev/null)
    [ "$code" = "200" ] && pass "ingress :$port -> 200" || fail "ingress :$port -> ${code:-none}"
done

say "# fleet-verify: $fails failure(s)"
exit "$fails"
