#!/usr/bin/env python3
"""A stand-in for limactl used by the tests. Keeps state in $FAKE_LIMA_STATE."""

import json
import os
import sys

STATE = os.environ["FAKE_LIMA_STATE"]
LOG = STATE + ".log"


def load():
    return json.load(open(STATE)) if os.path.exists(STATE) else {}


def save(d):
    json.dump(d, open(STATE, "w"))


def flag(args, name):
    for a in args:
        if a.startswith(f"--{name}="):
            return a.split("=", 1)[1]
    return None


def main():
    args = sys.argv[1:]
    with open(LOG, "a") as f:
        f.write(json.dumps(args) + "\n")
    cmd, rest = args[0], args[1:]
    if cmd == "--version":
        print(f"limactl version {os.environ.get('FAKE_LIMA_VERSION', '2.0.3')}")
        return
    vms = load()
    if cmd == "list":
        for name, v in vms.items():
            print(json.dumps({"name": name, **v}))
    elif cmd == "create":
        name = flag(rest, "name")
        if os.environ.get("FAKE_FAIL_CREATE"):
            print("boom", file=sys.stderr)
            sys.exit(1)
        port = int(flag(rest, "set").split("=")[1].split("|")[0])
        template = rest[-1]
        vms[name] = {
            "status": "Stopped",
            "cpus": int(flag(rest, "cpus")),
            "memory": int(float(flag(rest, "memory")) * 1024**3),
            "disk": int(flag(rest, "disk")) * 1024**3,
            "sshLocalPort": port,
            "vmType": flag(rest, "vm-type"),
            "arch": "aarch64",
            "template": template,
        }
        save(vms)
    elif cmd == "start":
        vms[rest[-1]]["status"] = "Running"
        save(vms)
    elif cmd == "stop":
        vms[rest[-1]]["status"] = "Stopped"
        save(vms)
    elif cmd == "delete":
        vms.pop(rest[-1], None)
        save(vms)
    elif cmd == "shell":
        if "bash" in rest:
            script = sys.stdin.read()
            if "homestack-update-ok" in script:
                with open(STATE + ".updates", "a") as f:
                    f.write(rest[1] + "\n")
                if os.environ.get("FAKE_REBOOT"):
                    print("homestack-reboot-needed")
                print("homestack-update-ok")
            else:
                with open(STATE + ".bootstrap", "w") as f:
                    f.write(script)
                print("homestack-bootstrap-ok")
        elif "sh" in rest:
            # Usage sample: CPU counters grow by 1000 jiffies per call.
            tick_file = STATE + ".ticks"
            ticks = int(open(tick_file).read()) + 1 if os.path.exists(tick_file) else 1
            open(tick_file, "w").write(str(ticks))
            total = 1000 * ticks
            busy = int(float(os.environ.get("FAKE_CPU", "0")) * total)
            print(f"cpu  {busy} 0 0 {total - busy} 0 0 0 0 0 0")
            print("MemTotal:        2000000 kB")
            print("MemAvailable:    1000000 kB")
            print(os.environ.get("FAKE_SESSIONS", "0"))
    else:
        sys.exit(2)


main()
