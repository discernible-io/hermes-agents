#!/usr/bin/env bash
# recreate-gateway.sh — deterministically recreate a gateway container on a new image
# from the captured inspect JSON. Usage: recreate-gateway.sh <container-name> <new-image>
set -euo pipefail
NAME="${1:?usage: recreate-gateway.sh <container-name> <new-image>}"
IMAGE="${2:?usage: recreate-gateway.sh <container-name> <new-image>}"
INSPECT="${INSPECT_FILE:-/tmp/opencode/fleet-inspect-20261210.json}"
[ -f "$INSPECT" ] || { echo "FATAL: no inspect file at $INSPECT" >&2; exit 1; }

python3 - "$NAME" "$IMAGE" "$INSPECT" <<'PY'
import json, shlex, subprocess, sys

name, image, path = sys.argv[1], sys.argv[2], sys.argv[3]
data = json.load(open(path))
c = next(c for c in data if c["Name"].lstrip("/") == name)

cmd = ["podman", "run", "-d", "--name", name,
       "--restart", c["HostConfig"]["RestartPolicy"]["Name"] or "no"]
for e in c["Config"].get("Env") or []:
    k = e.split("=", 1)[0]
    # Keep PATH from the captured inspect so fleet wrappers under /opt/data/bin
    # (idcp, etc.) stay resolvable. Skip only the host-identity env keys.
    if k not in ("HOME", "HOSTNAME", "container"):
        cmd += ["-e", e]
for m in c.get("Mounts") or []:
    if m.get("Type") == "volume":
        cmd += ["-v", f"{m['Name']}:{m['Destination']}"]
    elif m.get("Type") == "bind":
        mode = "rw" if m.get("RW", True) else "ro"
        cmd += ["-v", f"{m['Source']}:{m['Destination']}:{mode}"]
for p, binds in (c["HostConfig"].get("PortBindings") or {}).items():
    for b in binds:
        cmd += ["-p", f"{b.get('HostIp', '')}:{b['HostPort']}:{p}"]
for a in c["HostConfig"].get("ExtraHosts") or []:
    cmd += ["--add-host", a]
netmode = c["HostConfig"].get("NetworkMode")
if netmode and netmode.startswith("container:"):
    infra = netmode.split(":", 1)[1]
    pods = subprocess.run(["podman", "pod", "list", "--format", "{{.Name}} {{.InfraID}}"],
                          capture_output=True, text=True, check=True).stdout
    pod = next((ln.split()[0] for ln in pods.splitlines()
                if ln.split()[-1] and infra.startswith(ln.split()[-1])), None)
    if not pod:
        sys.exit(f"FATAL: no pod with infra {infra} — cannot join netns safely")
    cmd += ["--pod", pod]
run = cmd + [image] + (c["Config"].get("Cmd") or [])

def redact(seq):
    out, prev_e = [], False
    for x in seq:
        if x == "-e":
            out.append(x); prev_e = True; continue
        if prev_e:
            k = x.split("=", 1)[0].upper()
            out.append(x if not any(t in k for t in ("TOKEN", "SECRET", "KEY", "PASSWORD"))
                       else x.split("=", 1)[0] + "=<redacted>")
            prev_e = False; continue
        out.append(x)
    return out

print(" ".join(shlex.quote(x) for x in redact(run)), file=sys.stderr)
subprocess.run(["podman", "rm", "-f", name], check=True,
               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
r = subprocess.run(run)
sys.exit(r.returncode)
PY
