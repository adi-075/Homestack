"""End-to-end: the MCP server (a separate process) driving a real agent over HTTP."""

import json
import socket
import subprocess
import sys
import threading
import time
from pathlib import Path

import pytest
import uvicorn

from homestack_agent.api import create_app
from homestack_agent.service import Service

MCP = Path(__file__).resolve().parents[2] / "mcp" / "homestack_mcp.py"


@pytest.fixture
def mcp(env, monkeypatch, tmp_path):
    monkeypatch.setattr("platform.machine", lambda: "arm64")
    svc = Service(env["cfg"])
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        port = s.getsockname()[1]
    server = uvicorn.Server(uvicorn.Config(create_app(svc), host="127.0.0.1", port=port, log_level="warning"))
    threading.Thread(target=server.run, daemon=True).start()
    for _ in range(100):
        if server.started:
            break
        time.sleep(0.05)
    home = tmp_path / "home"
    (home / "Downloads").mkdir(parents=True)
    proc = subprocess.Popen([sys.executable, str(MCP)], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                            stderr=subprocess.PIPE, text=True,
                            env={"HOMESTACK_AGENT_URL": f"http://127.0.0.1:{port}", "HOMESTACK_TOKEN": env["token"],
                                 "HOME": str(home), "PATH": "/usr/bin:/bin"})
    ids = iter(range(1, 10000))

    def rpc(method, params=None, modern=False):
        mid = next(ids)
        params = dict(params or {})
        if modern:
            params["_meta"] = {"io.modelcontextprotocol/protocolVersion": "2026-07-28"}
        proc.stdin.write(json.dumps({"jsonrpc": "2.0", "id": mid, "method": method, "params": params}) + "\n")
        proc.stdin.flush()
        line = proc.stdout.readline()
        assert line, proc.stderr.read()
        msg = json.loads(line)
        assert msg["id"] == mid
        return msg

    def call(_tool, **args):
        r = rpc("tools/call", {"name": _tool, "arguments": args}, modern=True)["result"]
        return r

    yield rpc, call, svc, home
    proc.stdin.close()
    proc.wait(timeout=10)
    server.should_exit = True


def test_handshakes(mcp):
    rpc, call, svc, _ = mcp
    legacy = rpc("initialize", {"protocolVersion": "2025-11-25", "capabilities": {},
                                "clientInfo": {"name": "t", "version": "1"}})["result"]
    assert legacy["protocolVersion"] == "2025-11-25" and "tools" in legacy["capabilities"]
    old = rpc("initialize", {"protocolVersion": "1999-01-01"})["result"]
    assert old["protocolVersion"] == "2025-11-25"
    d = rpc("server/discover", modern=True)["result"]
    assert "2026-07-28" in d["supportedVersions"] and d["resultType"] == "complete"
    assert d["_meta"]["io.modelcontextprotocol/serverInfo"]["name"] == "homestack"
    bad = rpc("tools/list", {"_meta": {"io.modelcontextprotocol/protocolVersion": "1900-01-01"}})
    assert bad["error"]["code"] == -32022 and "2026-07-28" in bad["error"]["data"]["supported"]
    tools = rpc("tools/list", modern=True)["result"]["tools"]
    names = [t["name"] for t in tools]
    assert names == sorted(names) and {"create_vm", "deploy", "restore_snapshot", "export_vm"} <= set(names)
    assert next(t for t in tools if t["name"] == "delete_vm")["annotations"]["destructiveHint"] is True
    assert rpc("nope/nope")["error"]["code"] == -32601


def test_dev_workflow(mcp):
    rpc, call, svc, home = mcp
    r = call("create_vm", name="dev1", memory_gib=1, disk_gib=10, shared_network=True)
    assert not r["isError"] and "done" in r["content"][0]["text"], r
    r = call("run_command", vm="dev1", command="echo hi from vm")
    assert r["structuredContent"]["stdout"].strip() == "hi from vm" and not r["isError"]
    r = call("run_command", vm="dev1", command="exit 2")
    assert r["isError"] and r["structuredContent"]["exit_code"] == 2
    # Deploy fails -> automatic rollback to the checkpoint.
    vm_dir = Path(svc.lima.get("dev1").dir)
    (vm_dir / "diffdisk").write_bytes(b"v1")
    r = call("deploy", vm="dev1", command="echo deploying; exit 1")
    assert r["isError"] and r["structuredContent"]["rolled_back"] is True
    assert (vm_dir / "diffdisk").read_bytes() == b"v1"
    r = call("list_snapshots", vm="dev1")
    assert "Checkpoint" in r["content"][0]["text"]
    assert not call("clone_vm", vm="dev1", new_name="dev2")["isError"]
    assert "8080" in call("list_ports", vm="dev1")["content"][0]["text"]
    r = call("export_vm", vm="dev1")
    assert not r["isError"], r
    exported = Path(r["structuredContent"]["path"])
    assert exported.parent == home / "Downloads" and exported.stat().st_size > 0
    r = call("import_vm", path=str(exported), name="dev3")
    assert not r["isError"] and "done" in r["content"][0]["text"], r
    names = [v["name"] for v in call("list_vms")["structuredContent"]["vms"]]
    assert sorted(names) == ["dev1", "dev2", "dev3"]
    assert "running" in call("host_status")["content"][0]["text"]
    # Agent errors come back as tool errors, not protocol errors.
    r = call("start_vm", name="ghost")
    assert r["isError"] and "No VM named" in r["content"][0]["text"]
    r = call("create_vm", name="x", bogus=1)
    assert r["isError"] and "bogus" in r["content"][0]["text"]
