#!/usr/bin/env python3
"""Homestack MCP server: lets AI assistants (Claude Code, Claude Desktop, Cursor, ...) run
your Homestack VMs. Create dev boxes, run commands, deploy with a checkpoint, roll back.

One file, Python standard library only (macOS ships python3 with the Command Line Tools).
Talks MCP over stdio. Supports protocol 2026-07-28 (stateless, server/discover) and the
older initialize-based versions (2025-11-25 and earlier).

How it finds your Homestack agent, in order:
  1. HOMESTACK_AGENT_URL + HOMESTACK_TOKEN environment variables.
  2. Same-Mac setup: the agent on 127.0.0.1:7878 and the host token in your Keychain.
  3. Two-Mac setup: opens its own SSH tunnel with the Homestack app's ssh_config and
     the token in your Keychain (the app must be paired first).

Add it to Claude Code:
  claude mcp add homestack -- python3 ~/Developer/Homestack/mcp/homestack_mcp.py
"""

from __future__ import annotations

import atexit
import http.client
import json
import os
import socket
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

VERSION = "0.6.0"
MODERN = ["2026-07-28"]
LEGACY = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
SUPPORTED = MODERN + LEGACY
SERVER_INFO = {"name": "homestack", "title": "Homestack", "version": VERSION}
INSTRUCTIONS = (
    "Homestack runs Linux VMs on the user's Mac. Use run_command to work inside a VM. "
    "Before risky changes use deploy (it takes a checkpoint first) or snapshot_vm, and "
    "restore_snapshot to roll back. Long jobs return a job id: poll get_job. "
    "Ask the user before deleting VMs or restoring snapshots."
)
APP_DIR = Path("~/Library/Application Support/Homestack").expanduser()

_out_lock = threading.Lock()


def log(*a):
    print("[homestack-mcp]", *a, file=sys.stderr, flush=True)


# -- connecting to the agent ------------------------------------------------------------------
class AgentError(Exception):
    pass


def _keychain(service: str, account: str = "agent-token") -> str | None:
    try:
        r = subprocess.run(["/usr/bin/security", "find-generic-password", "-s", service, "-a", account, "-w"],
                           capture_output=True, text=True, timeout=30)
    except (OSError, subprocess.TimeoutExpired):
        return None
    return r.stdout.strip() if r.returncode == 0 and r.stdout.strip() else None


def _open(host: str, port: int) -> bool:
    try:
        with socket.create_connection((host, port), timeout=0.5):
            return True
    except OSError:
        return False


def _free_port() -> int:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


class Agent:
    def __init__(self):
        self.base: str | None = None
        self.token: str | None = None
        self.mode = ""
        self._tunnel: subprocess.Popen | None = None
        self._lock = threading.Lock()

    def connect(self) -> None:
        with self._lock:
            if self.base and (self._tunnel is None or self._tunnel.poll() is None):
                return
            url, tok = os.environ.get("HOMESTACK_AGENT_URL"), os.environ.get("HOMESTACK_TOKEN")
            if url and tok:
                self.base, self.token, self.mode = url.rstrip("/"), tok, "env"
                return
            host_tok = _keychain("dev.homestack.host")
            if host_tok and _open("127.0.0.1", 7878):
                self.base, self.token, self.mode = "http://127.0.0.1:7878", host_tok, "this Mac"
                return
            cfg = APP_DIR / "ssh_config"
            tok = _keychain("dev.homestack.app")
            if not (cfg.exists() and tok):
                raise AgentError(
                    "Can't find Homestack. Set it up with the Homestack app first (same Mac or paired Macs). "
                    "If macOS asked to allow Keychain access, click Always Allow and try again.")
            port = _free_port()
            self._tunnel = subprocess.Popen(
                ["/usr/bin/ssh", "-F", str(cfg), "-N", "-o", "ExitOnForwardFailure=yes",
                 "-o", "BatchMode=yes", "-L", f"127.0.0.1:{port}:127.0.0.1:7878", "homestack-jump"],
                stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
            atexit.register(self.close)
            for _ in range(100):
                if _open("127.0.0.1", port):
                    break
                if self._tunnel.poll() is not None:
                    err = (self._tunnel.stderr.read() or b"").decode()[-300:]
                    raise AgentError(f"Couldn't reach the host Mac over SSH: {err.strip() or 'connection failed'}")
                time.sleep(0.1)
            else:
                raise AgentError("Timed out connecting to the host Mac.")
            self.base, self.token, self.mode = f"http://127.0.0.1:{port}", tok, "host Mac"

    def close(self) -> None:
        if self._tunnel and self._tunnel.poll() is None:
            self._tunnel.terminate()

    def call(self, method: str, path: str, body: dict | None = None, timeout: float = 60):
        self.connect()
        data = json.dumps(body).encode() if body is not None else None
        req = urllib.request.Request(self.base + "/v1" + path, data=data, method=method, headers={
            "Authorization": f"Bearer {self.token}", "Content-Type": "application/json"})
        try:
            with urllib.request.urlopen(req, timeout=timeout) as r:
                raw = r.read()
                return json.loads(raw) if r.headers.get("content-type", "").startswith("application/json") else raw
        except urllib.error.HTTPError as e:
            try:
                detail = json.loads(e.read()).get("detail")
            except (ValueError, AttributeError):
                detail = e.reason
            if isinstance(detail, list):
                detail = "; ".join(f"{'.'.join(map(str, d.get('loc', [])[1:]))}: {d.get('msg')}" for d in detail)
            raise AgentError(str(detail)) from e
        except (urllib.error.URLError, OSError) as e:
            self.base = None  # reconnect next time
            raise AgentError(f"Can't reach the Homestack agent: {e}") from e

    def download(self, path: str, dest: Path) -> None:
        self.connect()
        req = urllib.request.Request(self.base + "/v1" + path, headers={"Authorization": f"Bearer {self.token}"})
        tmp = dest.with_suffix(dest.suffix + ".part")
        with urllib.request.urlopen(req, timeout=60) as r, open(tmp, "wb") as f:
            while chunk := r.read(1 << 20):
                f.write(chunk)
        os.replace(tmp, dest)

    def upload(self, path: str, src: Path):
        self.connect()
        u = urllib.parse.urlparse(self.base)
        conn = http.client.HTTPConnection(u.hostname, u.port, timeout=600)
        with open(src, "rb") as f:
            conn.request("POST", "/v1" + path, body=f, headers={
                "Authorization": f"Bearer {self.token}", "Content-Type": "application/octet-stream",
                "Content-Length": str(src.stat().st_size)})
            resp = conn.getresponse()
            data = json.loads(resp.read() or b"{}")
        conn.close()
        if resp.status >= 400:
            raise AgentError(str(data.get("detail")))
        return data


AGENT = Agent()


def wait_job(job: dict, wait_seconds: float) -> dict:
    end = time.time() + max(0.0, wait_seconds)
    while job.get("state") in ("queued", "running") and time.time() < end:
        time.sleep(1.0)
        job = AGENT.call("GET", f"/jobs/{job['id']}")
    return job


def job_text(job: dict) -> str:
    if job["state"] == "done":
        return f"{job['action']} {job['vm']}: done."
    if job["state"] == "failed":
        return f"{job['action']} {job['vm']}: failed: {job.get('error')}"
    return (f"{job['action']} {job['vm']}: still running (job {job['id']}). "
            "Call get_job with this id to check on it.")


# -- tools --------------------------------------------------------------------------------------
NAME = {"type": "string", "pattern": "^[a-z]([a-z0-9-]{0,30}[a-z0-9])?$", "description": "VM name"}
WAIT = {"type": "number", "minimum": 0, "maximum": 300, "default": 50,
        "description": "Seconds to wait for the job before returning its id."}


def tool(name, title, description, props=None, required=(), read_only=False, destructive=False,
         idempotent=False):
    def deco(fn):
        TOOLS[name] = {
            "fn": fn,
            "spec": {
                "name": name, "title": title, "description": description,
                "inputSchema": {"type": "object", "properties": props or {}, "required": list(required),
                                "additionalProperties": False},
                "annotations": {"title": title, "readOnlyHint": read_only, "destructiveHint": destructive,
                                "idempotentHint": idempotent, "openWorldHint": False},
            },
        }
        return fn
    return deco


TOOLS: dict[str, dict] = {}


@tool("list_vms", "List VMs", "List all VMs with status, distro, size, network, snapshot count and live usage.",
      read_only=True, idempotent=True)
def t_list(_):
    vms = AGENT.call("GET", "/vms")["vms"]
    keep = ("name", "status", "distro", "kind", "engine", "cpus", "memory_gib", "disk_gib", "network",
            "snapshots", "ssh_port", "ssh_user", "needs_reboot", "usage")
    rows = [{k: v.get(k) for k in keep} for v in vms]
    text = "\n".join(f"{v['name']}: {v['status']}, {v['distro']} {v['kind']}, {v['cpus']} CPU, "
                     f"{v['memory_gib']} GiB RAM, {v['network']} network, {v['snapshots']} snapshots"
                     for v in rows) or "No VMs yet."
    return text, {"vms": rows}


@tool("host_status", "Host status", "Memory, disk and memory pressure on the Mac that runs the VMs, plus limits.",
      read_only=True, idempotent=True)
def t_host(_):
    host = AGENT.call("GET", "/host")
    lim = AGENT.call("GET", "/limits")
    data = {"host": host, "limits": {k: lim[k] for k in ("max_vms", "max_cpus", "max_memory_gib", "max_disk_gib",
                                                         "total_memory_gib", "engines", "default_engine")},
            "distros": [d["id"] for d in lim["distros"]], "connected_via": AGENT.mode}
    text = (f"{host['running']} of {host['vms']} VMs running, {host['running_memory_gib']} GiB RAM in use "
            f"(budget {lim['total_memory_gib']}), {host['free_disk_gib']} GiB free disk. "
            f"Distros: {', '.join(data['distros'])}.")
    return text, data


@tool("create_vm", "Create VM",
      "Create a Linux VM. First VM of a distro downloads its image (a few minutes). "
      "shared_network lets VMs reach each other at lima-<name>.internal.",
      {"name": NAME, "distro": {"type": "string", "default": "ubuntu"},
       "cpus": {"type": "integer", "minimum": 1, "default": 2},
       "memory_gib": {"type": "number", "minimum": 0.5, "default": 2},
       "disk_gib": {"type": "integer", "minimum": 5, "default": 20},
       "kind": {"type": "string", "enum": ["server", "desktop"], "default": "server"},
       "engine": {"type": "string", "enum": ["vz", "qemu"]},
       "shared_network": {"type": "boolean", "default": False}, "wait_seconds": WAIT},
      required=["name"])
def t_create(a):
    body = {"name": a["name"], "distro": a.get("distro", "ubuntu"), "cpus": a.get("cpus", 2),
            "memory_gib": a.get("memory_gib", 2), "disk_gib": a.get("disk_gib", 20),
            "kind": a.get("kind", "server"), "shared_network": a.get("shared_network", False)}
    if a.get("engine"):
        body["engine"] = a["engine"]
    job = wait_job(AGENT.call("POST", "/vms", body), a.get("wait_seconds", 50))
    return job_text(job), job


def _simple(action, method, path_fmt):
    def fn(a):
        job = wait_job(AGENT.call(method, path_fmt.format(**a)), a.get("wait_seconds", 50))
        return job_text(job), job
    return fn


tool("start_vm", "Start VM", "Start a stopped VM.", {"name": NAME, "wait_seconds": WAIT}, ["name"],
     idempotent=True)(_simple("start", "POST", "/vms/{name}/start"))
tool("stop_vm", "Stop VM", "Stop a running VM (frees its memory).", {"name": NAME, "wait_seconds": WAIT},
     ["name"], idempotent=True)(_simple("stop", "POST", "/vms/{name}/stop"))
tool("delete_vm", "Delete VM", "Delete a VM, its disk and its snapshots for good. Ask the user first.",
     {"name": NAME, "wait_seconds": WAIT}, ["name"], destructive=True)(_simple("delete", "DELETE", "/vms/{name}"))


@tool("run_command", "Run command",
      "Run a bash command inside a VM as the login user (has sudo). Returns stdout, stderr and exit code.",
      {"vm": NAME, "command": {"type": "string", "minLength": 1},
       "timeout": {"type": "integer", "minimum": 5, "maximum": 3600, "default": 600},
       "checkpoint": {"type": "boolean", "default": False,
                      "description": "Snapshot the VM first so this can be rolled back (restarts the VM)."}},
      required=["vm", "command"], destructive=True)
def t_run(a):
    timeout = a.get("timeout", 600)
    job = AGENT.call("POST", f"/vms/{a['vm']}/exec",
                     {"command": a["command"], "timeout": timeout, "checkpoint": a.get("checkpoint", False)})
    job = wait_job(job, timeout + 120)
    if job["state"] != "done":
        return job_text(job), job
    r = job["result"]
    parts = [f"exit code {r['exit_code']}"]
    if r.get("checkpoint"):
        parts.append(f"checkpoint {r['checkpoint']} (restore_snapshot to roll back)")
    text = "; ".join(parts) + (f"\n--- stdout ---\n{r['stdout']}" if r["stdout"] else "") + \
        (f"\n--- stderr ---\n{r['stderr']}" if r["stderr"] else "")
    return text, r, r["exit_code"] != 0


@tool("deploy", "Deploy with rollback",
      "Snapshot the VM, then run deploy commands. If they fail and rollback_on_failure is true, "
      "the VM is restored to the snapshot automatically.",
      {"vm": NAME, "command": {"type": "string", "minLength": 1},
       "rollback_on_failure": {"type": "boolean", "default": True},
       "timeout": {"type": "integer", "minimum": 5, "maximum": 3600, "default": 900}},
      required=["vm", "command"], destructive=True)
def t_deploy(a):
    timeout = a.get("timeout", 900)
    job = wait_job(AGENT.call("POST", f"/vms/{a['vm']}/exec",
                              {"command": a["command"], "timeout": timeout, "checkpoint": True}), timeout + 300)
    if job["state"] != "done":
        return job_text(job), job, True
    r = job["result"]
    ok = r["exit_code"] == 0
    rolled = False
    if not ok and a.get("rollback_on_failure", True) and r.get("checkpoint"):
        rj = wait_job(AGENT.call("POST", f"/vms/{a['vm']}/snapshots/{r['checkpoint']}/restore"), 300)
        rolled = rj["state"] == "done"
    text = (("Deployed." if ok else f"Deploy failed (exit {r['exit_code']})."
             + (" Rolled back to the checkpoint." if rolled else "")) +
            f" Checkpoint: {r.get('checkpoint')}." +
            (f"\n--- stdout ---\n{r['stdout']}" if r["stdout"] else "") +
            (f"\n--- stderr ---\n{r['stderr']}" if r["stderr"] else ""))
    return text, {**r, "rolled_back": rolled}, not ok


@tool("snapshot_vm", "Take snapshot", "Save the VM's disk so you can roll back later. Briefly restarts a running VM.",
      {"vm": NAME, "label": {"type": "string", "maxLength": 80}, "wait_seconds": WAIT}, ["vm"])
def t_snap(a):
    job = wait_job(AGENT.call("POST", f"/vms/{a['vm']}/snapshots", {"label": a.get("label", "")}),
                   a.get("wait_seconds", 50))
    if job["state"] == "done":
        return f"Snapshot {job['result']['id']} saved: {job['result']['label']}", job["result"]
    return job_text(job), job


@tool("list_snapshots", "List snapshots", "List a VM's snapshots, newest first.", {"vm": NAME}, ["vm"],
      read_only=True, idempotent=True)
def t_snaps(a):
    snaps = AGENT.call("GET", f"/vms/{a['vm']}/snapshots")["snapshots"]
    text = "\n".join(f"{s['id']}  {time.strftime('%Y-%m-%d %H:%M', time.localtime(s['created']))}  "
                     f"{'auto ' if s['auto'] else ''}{s['label']}" for s in snaps) or "No snapshots."
    return text, {"snapshots": snaps}


@tool("restore_snapshot", "Restore snapshot",
      "Roll a VM back to a snapshot. The current state is saved first as an automatic snapshot. Ask the user first.",
      {"vm": NAME, "snapshot_id": {"type": "string", "pattern": "^[0-9a-f]{8}$"}, "wait_seconds": WAIT},
      ["vm", "snapshot_id"], destructive=True)
def t_restore(a):
    job = wait_job(AGENT.call("POST", f"/vms/{a['vm']}/snapshots/{a['snapshot_id']}/restore"),
                   a.get("wait_seconds", 50))
    return job_text(job), job


@tool("delete_snapshot", "Delete snapshot", "Delete one snapshot.",
      {"vm": NAME, "snapshot_id": {"type": "string", "pattern": "^[0-9a-f]{8}$"}}, ["vm", "snapshot_id"],
      destructive=True, idempotent=True)
def t_delsnap(a):
    AGENT.call("DELETE", f"/vms/{a['vm']}/snapshots/{a['snapshot_id']}")
    return "Deleted.", {"ok": True}


@tool("clone_vm", "Clone VM", "Make an independent copy of a VM (instant on APFS). The source restarts briefly.",
      {"vm": NAME, "new_name": NAME, "wait_seconds": WAIT}, ["vm", "new_name"])
def t_clone(a):
    job = wait_job(AGENT.call("POST", f"/vms/{a['vm']}/clone", {"name": a["new_name"]}), a.get("wait_seconds", 50))
    return job_text(job), job


@tool("list_ports", "List open ports", "TCP ports something is listening on inside a VM.", {"vm": NAME}, ["vm"],
      read_only=True, idempotent=True)
def t_ports(a):
    ports = AGENT.call("GET", f"/vms/{a['vm']}/ports")["ports"]
    text = "\n".join(f"{p['port']} {p['process']}".strip() for p in ports) or "Nothing listening."
    return text + "\nOpen one on this Mac with the Homestack menu: VM > Forward port.", {"ports": ports}


@tool("ssh_command", "SSH command", "The command to open a shell in a VM from this Mac's terminal.",
      {"vm": NAME}, ["vm"], read_only=True, idempotent=True)
def t_ssh(a):
    info = AGENT.call("GET", f"/vms/{a['vm']}/ssh")
    cfg = APP_DIR / "ssh_config"
    cmd = f'ssh -F "{cfg}" {info["host_alias"]}' if cfg.exists() else \
        f"ssh -p {info['port']} {info['user']}@127.0.0.1"
    return cmd, {"command": cmd, **info}


@tool("export_vm", "Export VM",
      "Package a VM as a .hsvm file anyone with Homestack can import, and save it to ~/Downloads. "
      "The file contains everything on the VM's disk.",
      {"vm": NAME}, ["vm"])
def t_export(a):
    job = wait_job(AGENT.call("POST", f"/vms/{a['vm']}/export"), 1800)
    if job["state"] != "done":
        return job_text(job), job, True
    f = job["result"]["file"]
    dest = Path("~/Downloads").expanduser() / f
    AGENT.download(f"/exports/{urllib.parse.quote(f)}", dest)
    return f"Saved {dest} ({job['result']['size_gib']} GiB).", {"path": str(dest), **job["result"]}


@tool("import_vm", "Import VM", "Create a VM from a .hsvm file on this Mac.",
      {"path": {"type": "string"}, "name": NAME, "wait_seconds": WAIT}, ["path", "name"])
def t_import(a):
    src = Path(a["path"]).expanduser()
    if not src.is_file() or src.suffix != ".hsvm":
        raise AgentError("Give the path of a .hsvm file.")
    job = AGENT.upload(f"/imports?name={urllib.parse.quote(a['name'])}", src)
    job = wait_job(job, a.get("wait_seconds", 50))
    return job_text(job), job


@tool("get_job", "Check job", "Check a long-running job (create, snapshot, clone, export, ...).",
      {"job_id": {"type": "string", "pattern": "^[0-9a-f]{12}$"}, "wait_seconds": WAIT}, ["job_id"],
      read_only=True, idempotent=True)
def t_job(a):
    job = wait_job(AGENT.call("GET", f"/jobs/{a['job_id']}"), a.get("wait_seconds", 50))
    return job_text(job), job


# -- MCP plumbing -------------------------------------------------------------------------------
def send(msg: dict) -> None:
    line = json.dumps(msg, separators=(",", ":"))
    with _out_lock:
        sys.stdout.write(line + "\n")
        sys.stdout.flush()


def error(mid, code, message, data=None):
    err = {"code": code, "message": message}
    if data is not None:
        err["data"] = data
    send({"jsonrpc": "2.0", "id": mid, "error": err})


def capabilities() -> dict:
    return {"tools": {"listChanged": False}}


def call_tool(params: dict) -> dict:
    name = params.get("name")
    args = params.get("arguments") or {}
    if name not in TOOLS:
        return {"content": [{"type": "text", "text": f"Unknown tool: {name}"}], "isError": True}
    spec = TOOLS[name]["spec"]["inputSchema"]
    missing = [r for r in spec["required"] if r not in args]
    extra = [k for k in args if k not in spec["properties"]]
    if missing or extra:
        msg = (f"Missing: {', '.join(missing)}. " if missing else "") + (f"Unknown: {', '.join(extra)}." if extra else "")
        return {"content": [{"type": "text", "text": msg.strip()}], "isError": True}
    try:
        out = TOOLS[name]["fn"](args)
        text, data = out[0], out[1]
        is_error = bool(out[2]) if len(out) > 2 else False
        return {"content": [{"type": "text", "text": text}], "structuredContent": data, "isError": is_error}
    except AgentError as e:
        return {"content": [{"type": "text", "text": str(e)}], "isError": True}


def handle(msg: dict) -> None:
    method, mid = msg.get("method"), msg.get("id")
    params = msg.get("params") or {}
    is_request = "id" in msg
    meta = params.get("_meta") or {}
    requested = meta.get("io.modelcontextprotocol/protocolVersion")
    try:
        if method == "initialize":  # legacy (2025-11-25 and earlier)
            want = params.get("protocolVersion")
            chosen = want if want in LEGACY else LEGACY[0]
            result = {"protocolVersion": chosen, "capabilities": capabilities(), "serverInfo": SERVER_INFO,
                      "instructions": INSTRUCTIONS}
        elif method in ("notifications/initialized", "notifications/cancelled"):
            return
        elif requested is not None and requested not in SUPPORTED:
            return error(mid, -32022, "Unsupported protocol version",
                         {"supported": SUPPORTED, "requested": requested})
        elif method == "server/discover":
            result = {"supportedVersions": SUPPORTED, "capabilities": capabilities(),
                      "instructions": INSTRUCTIONS, "ttlMs": 3600000, "cacheScope": "private"}
        elif method == "ping":
            result = {}
        elif method == "tools/list":
            result = {"tools": [TOOLS[k]["spec"] for k in sorted(TOOLS)], "ttlMs": 3600000, "cacheScope": "private"}
        elif method == "tools/call":
            result = call_tool(params)
        elif not is_request:
            return  # unknown notification
        else:
            return error(mid, -32601, f"Method not found: {method}")
    except Exception as e:  # noqa: BLE001 - never crash the server
        log("error:", repr(e))
        if is_request:
            error(mid, -32603, "Internal error")
        return
    if not is_request:
        return
    if method != "initialize":
        result["resultType"] = "complete"
        result.setdefault("_meta", {})["io.modelcontextprotocol/serverInfo"] = SERVER_INFO
    send({"jsonrpc": "2.0", "id": mid, "result": result})


def main() -> int:
    log(f"Homestack MCP {VERSION} ready")
    running: list[threading.Thread] = []
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            msg = json.loads(line)
        except json.JSONDecodeError:
            error(None, -32700, "Parse error")
            continue
        if not isinstance(msg, dict):
            error(None, -32600, "Invalid request")
            continue
        t = threading.Thread(target=handle, args=(msg,), daemon=True)
        t.start()
        running.append(t)
        running[:] = [x for x in running if x.is_alive()]
    for t in running:  # finish answering before exiting
        t.join(timeout=600)
    AGENT.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
