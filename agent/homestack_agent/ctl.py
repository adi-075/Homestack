"""`homestack`: command line for the host Mac (talks to the agent's private Unix socket).

    homestack ls
    homestack create web1 --cpus 2 --mem 2 --disk 20 [--distro fedora] [--desktop] [--engine qemu]
    homestack start|stop|rm web1
    homestack update web1 | --all [--reboot]   # install updates inside VMs
    homestack distros
    homestack top                     # live CPU / memory per VM
    homestack schedules
    homestack schedule rm <id>
    homestack host
    homestack snapshot web1 ["before upgrade"]   # save the VM's disk (instant on APFS)
    homestack snapshots web1
    homestack restore web1 <snapshot-id>        # roll back (current state is saved first)
    homestack clone web1 web2
    homestack exec web1 [--checkpoint] -- 'cd app && git pull && make deploy'
    homestack ports web1
    homestack export web1                       # makes a .hsvm file you can share
    cat vm.hsvm | homestack import - newname    # import someone's .hsvm

Run it as vmhost (the setup script installs a `homestack` wrapper that does this).
"""

from __future__ import annotations

import argparse
import http.client
import json
import os
import socket
import sys
import time
from pathlib import Path

DEFAULT_SOCK = Path(os.environ.get("HOMESTACK_SOCKET", "~/.local/state/homestack/agent.sock")).expanduser()
BARS = "▁▂▃▄▅▆▇█"


class UnixHTTPConnection(http.client.HTTPConnection):
    def __init__(self, path: Path):
        super().__init__("localhost", timeout=30)
        self._path = str(path)

    def connect(self):
        s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        s.settimeout(self.timeout)
        s.connect(self._path)
        self.sock = s


class CtlError(Exception):
    pass


def call(method: str, path: str, body: dict | None = None, sock: Path = DEFAULT_SOCK):
    if not sock.exists():
        raise CtlError(f"Agent socket not found at {sock}. Is the agent running? (sudo launchctl list | grep homestack)")
    conn = UnixHTTPConnection(sock)
    try:
        payload = json.dumps(body) if body is not None else None
        conn.request(method, "/v1" + path, body=payload,
                     headers={"Content-Type": "application/json"} if payload else {})
        resp = conn.getresponse()
        data = json.loads(resp.read() or b"{}")
    except PermissionError as e:
        raise CtlError("Permission denied. Run as vmhost (use the `homestack` wrapper).") from e
    finally:
        conn.close()
    if resp.status >= 400:
        d = data.get("detail")
        raise CtlError("; ".join(x.get("msg", "") for x in d) if isinstance(d, list) else str(d))
    return data


def spark(values: list[float]) -> str:
    return "".join(BARS[min(7, int(v / 100 * 8))] for v in values[-20:])


def wait(job: dict) -> None:
    sys.stdout.write(f"{job['action']} {job['vm']} ")
    sys.stdout.flush()
    while True:
        j = call("GET", f"/jobs/{job['id']}")
        if j["state"] in ("done", "failed"):
            print("✓" if j["state"] == "done" else f"✗ {j.get('error')}")
            if j["state"] == "failed":
                sys.exit(1)
            return j
        sys.stdout.write(".")
        sys.stdout.flush()
        time.sleep(2)


def cmd_ls(_):
    vms = call("GET", "/vms")["vms"]
    if not vms:
        print("No VMs. Try: homestack create web1")
        return
    print(f"{'NAME':<16}{'STATUS':<10}{'DISTRO':<10}{'KIND':<9}{'ENGINE':<7}{'CPU':>4}{'RAM':>7}{'DISK':>7}  SSH")
    for v in vms:
        flag = "  (restart needed)" if v.get("needs_reboot") else ""
        print(f"{v['name']:<16}{v['status']:<10}{v.get('distro', ''):<10}{v['kind']:<9}{v['engine']:<7}{v['cpus']:>4}"
              f"{v['memory_gib']:>6g}G{v['disk_gib']:>6g}G  127.0.0.1:{v['ssh_port']}{flag}")


def cmd_top(args):
    try:
        while True:
            vms = [v for v in call("GET", "/vms")["vms"] if v["status"] == "Running"]
            host = call("GET", "/host")
            lines = [f"Homestack · {host['running']} running · {host['running_memory_gib']} GB RAM · "
                     f"{host['free_disk_gib']} GB free · memory pressure {host['memory_pressure'] or '?'}", ""]
            lines.append(f"{'NAME':<16}{'CPU%':>6}{'AVG':>6}{'RAM':>8}  {'USERS':<6} HISTORY")
            for v in vms:
                u = v.get("usage") or {}
                cpu = u.get("cpu_pct")
                avg = u.get("cpu_avg")
                mem = u.get("mem_used_gib")
                lines.append(f"{v['name']:<16}{'-' if cpu is None else cpu:>6}{'-' if avg is None else avg:>6}"
                             f"{'-' if mem is None else f'{mem:.1f}G':>8}  {u.get('sessions', 0):<6} "
                             f"{spark(u.get('history', []))}")
            if not vms:
                lines.append("(nothing running)")
            if args.once:
                print("\n".join(lines))
                return
            sys.stdout.write("\033[2J\033[H" + "\n".join(lines) + "\n\n(updates every minute, Ctrl-C to quit)\n")
            sys.stdout.flush()
            time.sleep(10)
    except KeyboardInterrupt:
        print()


def cmd_create(args):
    body = {"name": args.name, "cpus": args.cpus, "memory_gib": args.mem, "disk_gib": args.disk,
            "kind": "desktop" if args.desktop else "server", "distro": args.distro,
            "shared_network": args.shared_network}
    if args.engine:
        body["engine"] = args.engine
    wait(call("POST", "/vms", body))


def cmd_simple(action):
    def run(args):
        if action == "rm" and not args.yes:
            if input(f"Delete {args.name} and its disk for good? [y/N] ").strip().lower() != "y":
                return
        method, path = {"start": ("POST", "/start"), "stop": ("POST", "/stop"), "rm": ("DELETE", "")}[action]
        wait(call(method, f"/vms/{args.name}{path}"))
    return run


def cmd_update(args):
    q = "?reboot=true" if args.reboot else ""
    if args.all:
        jobs = call("POST", f"/update-all{q}")["jobs"]
        if not jobs:
            print("No running VMs to update.")
        for j in jobs:
            wait(j)
    elif args.name:
        wait(call("POST", f"/vms/{args.name}/update{q}"))
    else:
        raise CtlError("Give a VM name or --all")


def cmd_distros(_):
    for d in call("GET", "/limits")["distros"]:
        extra = [] if d["auto_updates"] else ["updates via `homestack update`"]
        if d["desktop"]:
            extra.insert(0, "server + desktop")
        else:
            extra.insert(0, "server")
        print(f"{d['id']:<11}{d['name']:<16}{', '.join(extra)}")


def cmd_schedules(_):
    items = call("GET", "/schedules")["schedules"]
    if not items:
        print("No schedules.")
    for s in items:
        w = s["when"]
        when = w.get("at") if w["type"] == "once" else f"daily {w.get('time')} days={w.get('days', 'all')}"
        print(f"{s['id']}  {s['action']:<7}{s['vm']:<16}{when}{'' if s.get('enabled', True) else '  (done)'}")


def cmd_schedule_rm(args):
    call("DELETE", f"/schedules/{args.id}")
    print("Removed.")


def cmd_snapshot(args):
    j = wait(call("POST", f"/vms/{args.name}/snapshots", {"label": args.label or ""}))
    print(f"Snapshot {j['result']['id']}: {j['result']['label']}")


def cmd_snapshots(args):
    snaps = call("GET", f"/vms/{args.name}/snapshots")["snapshots"]
    if not snaps:
        print(f"No snapshots of {args.name}. Try: homestack snapshot {args.name}")
    for x in snaps:
        when = time.strftime("%Y-%m-%d %H:%M", time.localtime(x["created"]))
        print(f"{x['id']}  {when}  {x['size_gib']:>5.1f}G  {'auto ' if x['auto'] else ''}{x['label']}")


def cmd_restore(args):
    if not args.yes and input(f"Roll {args.name} back to {args.id}? Its current state is saved first. [y/N] "
                              ).strip().lower() != "y":
        return
    wait(call("POST", f"/vms/{args.name}/snapshots/{args.id}/restore"))


def cmd_clone(args):
    wait(call("POST", f"/vms/{args.src}/clone", {"name": args.dst}))


def cmd_exec(args):
    parts = args.command[1:] if args.command[:1] == ["--"] else args.command
    command = " ".join(parts).strip()
    if not command:
        raise CtlError("Give a command after --")
    j = wait(call("POST", f"/vms/{args.name}/exec", {"command": command, "checkpoint": args.checkpoint}))
    r = j["result"]
    sys.stdout.write(r["stdout"])
    sys.stderr.write(r["stderr"])
    if r.get("checkpoint"):
        print(f"(checkpoint {r['checkpoint']}: undo with `homestack restore {args.name} {r['checkpoint']}`)")
    if r["exit_code"]:
        sys.exit(r["exit_code"])


def cmd_ports(args):
    ports = call("GET", f"/vms/{args.name}/ports")["ports"]
    for p in ports:
        print(f"{p['port']:>6}  {p['address']:<16} {p['process']}")
    if not ports:
        print("Nothing is listening (or the VM is stopped).")


def cmd_export(args):
    j = wait(call("POST", f"/vms/{args.name}/export"))
    sock_dir = DEFAULT_SOCK.parent
    print(f"{sock_dir / 'exports' / j['result']['file']}  ({j['result']['size_gib']} GiB)")


def cmd_import(args):
    if args.file != "-":
        raise CtlError("Pipe the file in, so it's read with your permissions: cat vm.hsvm | homestack import - NAME")
    if not DEFAULT_SOCK.exists():
        raise CtlError(f"Agent socket not found at {DEFAULT_SOCK}. Is the agent running?")
    conn = UnixHTTPConnection(DEFAULT_SOCK)
    conn.timeout = None
    conn.request("POST", f"/v1/imports?name={args.name}", body=sys.stdin.buffer, encode_chunked=True,
                 headers={"Content-Type": "application/octet-stream", "Transfer-Encoding": "chunked"})
    resp = conn.getresponse()
    data = json.loads(resp.read() or b"{}")
    conn.close()
    if resp.status >= 400:
        raise CtlError(str(data.get("detail")))
    wait(data)


def cmd_host(_):
    print(json.dumps(call("GET", "/host"), indent=2))


def main(argv: list[str] | None = None) -> int:
    p = argparse.ArgumentParser(prog="homestack", description="Manage Homestack VMs on this Mac.")
    sub = p.add_subparsers(dest="cmd", required=True)
    sub.add_parser("ls", help="list VMs").set_defaults(fn=cmd_ls)
    t = sub.add_parser("top", help="live usage")
    t.add_argument("--once", action="store_true")
    t.set_defaults(fn=cmd_top)

    c = sub.add_parser("create", help="create a VM")
    c.add_argument("name")
    c.add_argument("--cpus", type=int, default=2)
    c.add_argument("--mem", type=float, default=2.0, help="GiB")
    c.add_argument("--disk", type=int, default=20, help="GiB")
    c.add_argument("--distro", default="ubuntu", help="see `homestack distros`")
    c.add_argument("--desktop", action="store_true", help="Linux desktop you can view with Screen Sharing")
    c.add_argument("--engine", choices=["vz", "qemu"])
    c.add_argument("--shared-network", action="store_true", help="let this VM reach other shared-network VMs")
    c.set_defaults(fn=cmd_create)

    sn = sub.add_parser("snapshot", help="save the VM's disk")
    sn.add_argument("name")
    sn.add_argument("label", nargs="?")
    sn.set_defaults(fn=cmd_snapshot)
    sl = sub.add_parser("snapshots", help="list snapshots")
    sl.add_argument("name")
    sl.set_defaults(fn=cmd_snapshots)
    rs = sub.add_parser("restore", help="roll back to a snapshot")
    rs.add_argument("name")
    rs.add_argument("id")
    rs.add_argument("-y", "--yes", action="store_true")
    rs.set_defaults(fn=cmd_restore)
    cl = sub.add_parser("clone", help="copy a VM")
    cl.add_argument("src")
    cl.add_argument("dst")
    cl.set_defaults(fn=cmd_clone)
    ex = sub.add_parser("exec", help="run a command in a VM")
    ex.add_argument("name")
    ex.add_argument("--checkpoint", action="store_true", help="snapshot first, so you can roll back")
    ex.add_argument("command", nargs="+", help="put it after --, e.g. -- make deploy")
    ex.set_defaults(fn=cmd_exec)
    po = sub.add_parser("ports", help="ports listening in a VM")
    po.add_argument("name")
    po.set_defaults(fn=cmd_ports)
    xp = sub.add_parser("export", help="make a shareable .hsvm file")
    xp.add_argument("name")
    xp.set_defaults(fn=cmd_export)
    im = sub.add_parser("import", help="make a VM from a .hsvm file (pipe it in)")
    im.add_argument("file", help="- for stdin")
    im.add_argument("name")
    im.set_defaults(fn=cmd_import)

    for action in ("start", "stop", "rm"):
        a = sub.add_parser(action, help=f"{action} a VM")
        a.add_argument("name")
        if action == "rm":
            a.add_argument("-y", "--yes", action="store_true")
        a.set_defaults(fn=cmd_simple(action))

    u = sub.add_parser("update", help="install updates inside VMs")
    u.add_argument("name", nargs="?")
    u.add_argument("--all", action="store_true", help="every running VM")
    u.add_argument("--reboot", action="store_true", help="restart VMs that need it")
    u.set_defaults(fn=cmd_update)
    sub.add_parser("distros", help="list available distros").set_defaults(fn=cmd_distros)

    sub.add_parser("schedules", help="list schedules").set_defaults(fn=cmd_schedules)
    s = sub.add_parser("schedule", help="manage schedules")
    ssub = s.add_subparsers(dest="sub", required=True)
    r = ssub.add_parser("rm")
    r.add_argument("id")
    r.set_defaults(fn=cmd_schedule_rm)
    sub.add_parser("host", help="host usage").set_defaults(fn=cmd_host)

    args = p.parse_args(argv)
    try:
        args.fn(args)
    except CtlError as e:
        print(f"homestack: {e}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
