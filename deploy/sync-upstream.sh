#!/usr/bin/env bash
# sync-upstream.sh — sync the canonical fork branch (fleet/identyclaw) with upstream.
# Usage: deploy/sync-upstream.sh [--no-push]
#
# Repo topology (see deploy/AGENTS.md): `main` is a PURE MIRROR of upstream
# (NousResearch/hermes-agent); `fleet/identyclaw` is the only maintained branch:
# upstream + the IdentyClaw fleet layer (deploy/ scripts, catalog pins, fixes).
# The upstream remote is configured to fetch ONLY main
# (remote.upstream.fetch = +refs/heads/main:refs/remotes/upstream/main).
#
# Known localized conflicts (AGENTS.md / README.md / .gitignore) are resolved
# automatically: upstream's version + the fleet blocks re-injected from this
# script. ANY other conflict aborts loudly — resolve by hand or extend the
# known set here; never guess.
set -euo pipefail
cd "$(dirname "$0")/.."

BRANCH="fleet/identyclaw"
UPSTREAM="upstream"
PUSH=1
[ "${1:-}" = "--no-push" ] && PUSH=0

git fetch "$UPSTREAM"
behind=$(git rev-list --count "$BRANCH..$UPSTREAM/main")
ahead=$(git rev-list --count "$UPSTREAM/main..$BRANCH")
echo "fleet/identyclaw: $ahead ahead, $behind behind $UPSTREAM/main"
[ "$behind" -eq 0 ] && { echo "Already in sync."; exit 0; }
echo "incoming: $(git log --oneline "$BRANCH..$UPSTREAM/main" | wc -l) commits"

git checkout "$BRANCH"
if git merge "$UPSTREAM/main" --no-edit 2>/dev/null; then
    echo "Merged cleanly."
else
    # --- known localized conflicts: upstream wins, fleet blocks re-injected ---
    resolve_known() {
        local f="$1"
        case "$f" in
            .gitignore)
                # union: keep whatever both sides have (stage 3 = upstream), then
                # re-add fleet-only lines from the pre-merge branch (stage 2)
                python3 - "$f" <<'PY'
import subprocess, sys
f = sys.argv[1]
def show(s): return subprocess.run(["git", "show", f":{s}:{f}"], capture_output=True, text=True).stdout.splitlines()
theirs, ours = show(3), show(2)
have = {l.strip() for l in theirs if l.strip() and not l.strip().startswith("#")}
out = list(theirs)
for l in ours:
    s = l.strip()
    if s and s not in have:
        out.append(l)
        have.add(s)
open(f, "w").write("\n".join(out) + "\n")
PY
                ;;
            AGENTS.md | README.md)
                # upstream's version; re-inject the fleet note after the first H1
                git checkout --theirs "$f"
                python3 - "$f" <<'PY'
import sys
from pathlib import Path
f = sys.argv[1]
t = Path(f).read_text()
lines = t.splitlines(keepends=True)
note = (
    "> **IdentyClaw Fleet Hermes (dedalo43):** branch `fleet/identyclaw`; `main` = upstream\n"
    "> mirror only. Machine config/secrets live in `../hermes-agents-app/` (fleet root +\n"
    "> `homes/<profile>/`), never in this checkout. Operator layer: `deploy/` — glossary and\n"
    "> podman ops in `deploy/AGENTS.md`; Passport: github.com/discernible-io/hermes-identyclaw\n"
    "> (IdentyClaw packages, catalog `subdir` pins). Sync: `deploy/sync-upstream.sh`;\n"
    "> rollout: `deploy/rollout-image.sh`.\n"
)
for i, line in enumerate(lines):
    if line.startswith("# "):
        lines.insert(i + 1, "\n" + note)
        break
Path(f).write_text("".join(lines))
PY
                ;;
            *)
                return 1 ;;
        esac
        git add "$f"
    }

    known=".gitignore AGENTS.md README.md"
    failed=""
    for f in $(git status --porcelain | grep -E '^(UU|AA|DD|DU|UD|AU|UA)' | cut -c4-); do
        if echo "$known" | grep -qw "$f"; then
            resolve_known "$f" || failed="$failed $f"
        else
            failed="$failed $f"
        fi
    done
    if [ -n "$failed" ]; then
        echo "STOP: conflicts outside the known set — resolve by hand or extend sync-upstream.sh:" >&2
        for f in $failed; do echo "  $f" >&2; done
        git status --short | grep -E '^(UU|AA|DD|DU|UD|AU|UA)' >&2 || true
        exit 1
    fi
    git commit --no-edit
    echo "Known conflicts auto-resolved; merge committed."
fi

if [ "$PUSH" -eq 1 ]; then
    git push origin "$BRANCH"
    echo "fleet/identyclaw pushed. Rollout is SEPARATE and operator-gated:"
else
    echo "Skipped push (--no-push). Rollout is SEPARATE and operator-gated:"
fi
echo "  deploy/rollout-image.sh   (build + recreate islands + verify)"
