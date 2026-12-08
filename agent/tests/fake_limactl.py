#!/usr/bin/env python3
"""A stand-in for limactl used by the tests. Keeps state in $FAKE_LIMA_STATE."""

import json
import os
import sys

STATE = os.environ["FAKE_LIMA_STATE"]
LOG = STATE + ".log"
HOME = os.environ.get("LIMA_HOME", STATE + ".home")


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
            "dir": os.path.join(HOME, name),
            "networks": [a.split("=", 1)[1] for a in rest if a.startswith("--network=")],
        }
        os.makedirs(vms[name]["dir"], exist_ok=True)
        open(os.path.join(vms[name]["dir"], "lima.yaml"), "w").write("fake\n")
        open(os.path.join(vms[name]["dir"], "lima-version"), "w").write(os.environ.get("FAKE_LIMA_VERSION", "2.0.3"))
        save(vms)
    elif cmd == "start":
        v = vms[rest[-1]]
        v["status"] = "Running"
        ver = open(os.path.join(v["dir"], "lima-version")).read().strip()
        if tuple(int(x) for x in ver.split(".")[:2]) >= (2, 1):
            # Lima 2.1+: one standalone disk, made on first start.
            path = os.path.join(v["dir"], "disk")
            if not os.path.exists(path):
                open(path, "wb").write(b"DISK-" + rest[-1].encode())
        else:
            # First start: Lima downloads the image (basedisk) and makes the VM disk (diffdisk).
            for f, content in (("basedisk", b"BASE-" + rest[-1].encode()), ("diffdisk", b"DISK-" + rest[-1].encode())):
                path = os.path.join(v["dir"], f)
                if not os.path.exists(path):
                    open(path, "wb").write(content)
        save(vms)
    elif cmd == "stop":
        vms[rest[-1]]["status"] = "Stopped"
        save(vms)
    elif cmd == "delete":
        v = vms.pop(rest[-1], None)
        if v:
            import shutil
            shutil.rmtree(v["dir"], ignore_errors=True)
        save(vms)
    elif cmd == "shell":
        if "-u" in rest:  # run_command as the login user
            import subprocess
            p = subprocess.run(["bash", "-s"], input=sys.stdin.read(), capture_output=True, text=True)
            sys.stdout.write(p.stdout)
            sys.stderr.write(p.stderr)
            sys.exit(p.returncode)
        if "bash" in rest:
            script = sys.stdin.read()
            if "homestack-update-ok" in script:
                with open(STATE + ".updates", "a") as f:
                    f.write(rest[1] + "\n")
                if os.environ.get("FAKE_REBOOT"):
                    print("homestack-reboot-needed")
                print("homestack-update-ok")
            elif "homestack-screen-checked" in script:
                if not os.environ.get("FAKE_SCREEN_DOWN"):
                    print("homestack-screen-ok")
                    if not os.environ.get("FAKE_NO_RDP"):
                        print("homestack-rdp-ok")
                print("homestack-screen-checked")
            elif "homestack-hostname-ok" in script:
                with open(STATE + ".hostname", "a") as f:
                    f.write(rest[1] + " " + script.split("H='")[1].split("'")[0] + "\n")
                print("homestack-hostname-ok")
            elif "homestack-rekey-ok" in script:
                with open(STATE + ".rekey", "a") as f:
                    f.write(rest[1] + "\n")
                print("homestack-rekey-ok")
            else:
                with open(STATE + ".bootstrap", "w") as f:
                    f.write(script)
                print("homestack-bootstrap-ok")
        elif "sh" in rest and "ss -ltn" in rest[-1]:
            print('LISTEN 0 4096 0.0.0.0:8080 0.0.0.0:* users:(("node",pid=12,fd=3))')
            print('LISTEN 0 128 0.0.0.0:22 0.0.0.0:* users:(("sshd",pid=1,fd=3))')
            print('LISTEN 0 128 [::]:22 [::]:*')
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
