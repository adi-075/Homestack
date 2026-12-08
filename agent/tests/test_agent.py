import json
import time
from datetime import datetime, timedelta, timezone

import pytest
from fastapi.testclient import TestClient

from homestack_agent.api import create_app
from homestack_agent.config import ConfigError, load_config
from homestack_agent.scheduler import next_due, tick
from homestack_agent.service import Service
from homestack_agent.validation import valid_name, valid_pubkey

from conftest import wait_job


@pytest.fixture
def client(env):
    svc = Service(env["cfg"])
    c = TestClient(create_app(svc))
    c.headers.update({"Authorization": f"Bearer {env['token']}"})
    return c, svc


def create(c, name="web1", cpus=2, mem=1.5, disk=10):
    r = c.post("/v1/vms", json={"name": name, "cpus": cpus, "memory_gib": mem, "disk_gib": disk})
    return r


# -- validation ----------------------------------------------------------------------
@pytest.mark.parametrize("name", ["web1", "a", "my-vm-2"])
def test_good_names(name):
    assert valid_name(name)


@pytest.mark.parametrize("name", ["", "Web1", "1web", "web_1", "web;rm -rf", "-x", "x-", "a" * 33, "default", "../etc"])
def test_bad_names(name):
    assert not valid_name(name)


def test_pubkeys():
    assert valid_pubkey("ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAA= Secretive@mac")
    assert not valid_pubkey('ssh-ed25519 AAAA" ; touch /pwned "')
    assert not valid_pubkey("ssh-ed25519 AAAA $(whoami)")


# -- auth & config ---------------------------------------------------------------------
def test_requires_token(env):
    c = TestClient(create_app(Service(env["cfg"])))
    assert c.get("/v1/vms").status_code == 401
    assert c.get("/v1/vms", headers={"Authorization": "Bearer nope"}).status_code == 401
    assert c.get("/v1/health").status_code == 200


def test_lockout_after_bad_tokens(env):
    c = TestClient(create_app(Service(env["cfg"])))
    for _ in range(10):
        c.get("/v1/vms", headers={"Authorization": "Bearer wrong"})
    # Even the right token is refused during lockout.
    r = c.get("/v1/vms", headers={"Authorization": f"Bearer {env['token']}"})
    assert r.status_code == 429


def test_rate_limit_allows_busy_menus(env):
    """A menu refreshing during a long create (VMs, schedules, host, jobs) stays well under the limit."""
    c = TestClient(create_app(Service(env["cfg"])))
    h = {"Authorization": f"Bearer {env['token']}"}
    for _ in range(300):
        assert c.get("/v1/limits", headers=h).status_code == 200
    burst = [c.get("/v1/limits", headers=h).status_code for _ in range(400)]
    assert burst.count(429) > 0 and c.get("/v1/limits", headers=h).json() == {"detail": "Slow down."}


def test_config_must_be_private(env):
    env["cfg_path"].chmod(0o644)
    with pytest.raises(ConfigError):
        load_config(env["cfg_path"])


def test_config_rejects_public_listen(env):
    p = env["cfg_path"]
    p.write_text(p.read_text().replace('listen_host = "127.0.0.1"', 'listen_host = "0.0.0.0"'))
    with pytest.raises(ConfigError):
        load_config(p)


def test_init_with_token_hash(tmp_path, capsys):
    import hashlib

    from homestack_agent.cli import main
    from conftest import KEY

    token = "hs_made_on_the_client"
    digest = hashlib.sha256(token.encode()).hexdigest()
    cfg_path = tmp_path / "a.toml"
    assert main(["--config", str(cfg_path), "init", "--key", KEY, "--token-sha256", digest]) == 0
    out = capsys.readouterr().out
    assert "hs_" not in out  # nothing secret printed
    assert load_config(cfg_path).check_token(token)
    assert main(["--config", str(tmp_path / "b.toml"), "init", "--key", KEY, "--token-sha256", "nothex"]) == 1


# -- VM lifecycle ----------------------------------------------------------------------
def test_create_start_stop_delete(client, env):
    c, _ = client
    r = create(c)
    assert r.status_code == 202, r.text
    assert wait_job(c, c.headers, r.json()["id"])["state"] == "done"

    vms = c.get("/v1/vms").json()["vms"]
    assert vms[0]["name"] == "web1" and vms[0]["status"] == "Running"
    assert vms[0]["memory_gib"] == 1.5 and vms[0]["ssh_port"] == 60100

    # Bootstrap got the configured key, not anything from the request.
    script = (env["tmp"] / "lima.json.bootstrap").read_text()
    assert "test@example.invalid" in script and "@@" not in script

    # limactl was called in plain mode with no shell-string arguments.
    calls = [json.loads(l) for l in (env["tmp"] / "lima.json.log").read_text().splitlines()]
    create_call = next(a for a in calls if a[0] == "create")
    assert "--plain" in create_call and "--vm-type=vz" in create_call

    assert c.get("/v1/vms/web1/ssh").json() == {
        "name": "web1", "host": "127.0.0.1", "port": 60100, "user": "dev", "host_alias": "hs-web1"
    }
    assert wait_job(c, c.headers, c.post("/v1/vms/web1/stop").json()["id"])["state"] == "done"
    assert wait_job(c, c.headers, c.delete("/v1/vms/web1").json()["id"])["state"] == "done"
    assert c.get("/v1/vms").json()["vms"] == []


def test_limits_enforced(client):
    c, _ = client
    assert create(c, cpus=99).status_code == 422  # beyond schema
    assert create(c, cpus=8).status_code == 400  # beyond configured limit
    assert create(c, mem=0.7).status_code == 400  # not a 0.5 step
    assert create(c, disk=2).status_code == 422
    assert create(c, name="bad name").status_code == 422


def test_memory_budget(client):
    c, _ = client
    assert wait_job(c, c.headers, create(c, "a1", mem=3).json()["id"])["state"] == "done"
    r = create(c, "a2", mem=3)  # 3 + 3 > 5 GiB budget
    assert r.status_code == 409 and "memory" in r.json()["detail"]


def test_duplicate_and_unknown(client):
    c, _ = client
    wait_job(c, c.headers, create(c).json()["id"])
    assert create(c).status_code == 409
    assert c.post("/v1/vms/nope/start").status_code == 404


def test_failed_create_cleans_up(client, monkeypatch):
    c, svc = client
    monkeypatch.setenv("FAKE_FAIL_CREATE", "1")
    j = wait_job(c, c.headers, create(c).json()["id"])
    assert j["state"] == "failed"
    assert svc.store.used_ports() == set()


def test_ports_are_reused(client):
    c, _ = client
    wait_job(c, c.headers, create(c, "a1", mem=1).json()["id"])
    wait_job(c, c.headers, create(c, "a2", mem=1).json()["id"])
    wait_job(c, c.headers, c.delete("/v1/vms/a1").json()["id"])
    wait_job(c, c.headers, create(c, "a3", mem=1).json()["id"])
    ports = {v["name"]: v["ssh_port"] for v in c.get("/v1/vms").json()["vms"]}
    assert ports == {"a2": 60101, "a3": 60100}


# -- idle auto-stop --------------------------------------------------------------------
def test_idle_stop(client, monkeypatch):
    c, svc = client
    wait_job(c, c.headers, create(c).json()["id"])
    assert svc.check_idle() == []  # no reading yet: never stop blind

    monkeypatch.setenv("FAKE_SESSIONS", "1")  # someone is logged in
    svc.sample_usage(); svc.sample_usage()
    svc.store.set_vm_meta("web1", last_active=time.time() - 31 * 60)
    svc.sample_usage()  # the login marks it active again
    assert svc.check_idle() == []

    monkeypatch.setenv("FAKE_SESSIONS", "0")
    svc.sample_usage()
    svc.store.set_vm_meta("web1", last_active=time.time() - 31 * 60)
    assert svc.check_idle() == ["web1"]
    time.sleep(0.5)
    assert c.get("/v1/vms").json()["vms"][0]["status"] == "Stopped"


def test_busy_vm_without_users_is_not_stopped(client, monkeypatch):
    c, svc = client
    wait_job(c, c.headers, create(c).json()["id"])
    monkeypatch.setenv("FAKE_SESSIONS", "0")
    monkeypatch.setenv("FAKE_CPU", "0.6")  # a build running, nobody logged in
    for _ in range(4):
        svc.store.set_vm_meta("web1", last_active=time.time() - 31 * 60)
        svc.sample_usage()
    assert svc.check_idle() == []
    usage = c.get("/v1/vms").json()["vms"][0]["usage"]
    assert usage["cpu_pct"] == 60.0 and usage["cpu_avg"] > 50 and len(usage["history"]) == 3
    assert usage["mem_used_gib"] == 0.95


def test_keep_awake(client):
    c, svc = client
    wait_job(c, c.headers, create(c).json()["id"])
    c.put("/v1/vms/web1/keep-awake", json={"keep_awake": True})
    svc.store.set_vm_meta("web1", last_active=0)
    assert svc.check_idle() == []


# -- schedules ---------------------------------------------------------------------------
def test_schedule_validation(client):
    c, _ = client
    bad = [
        {"action": "create", "vm": "x1", "when": {"type": "daily", "time": "09:00"}},  # no spec
        {"action": "stop", "vm": "x1", "when": {"type": "daily", "time": "25:00"}},
        {"action": "stop", "vm": "x1", "when": {"type": "once", "at": "2027-01-01T09:00:00"}},  # no tz
        {"action": "stop", "vm": "x1", "when": {"type": "daily", "time": "09:00", "tz": "Mars/Base"}},
        {"action": "reboot", "vm": "x1", "when": {"type": "daily", "time": "09:00"}},
    ]
    for body in bad:
        assert c.post("/v1/schedules", json=body).status_code == 422, body


def test_schedule_runs_once(client):
    c, svc = client
    at = (datetime.now(timezone.utc) - timedelta(seconds=5)).isoformat()
    r = c.post("/v1/schedules", json={
        "action": "create", "vm": "sched1", "when": {"type": "once", "at": at},
        "spec": {"cpus": 1, "memory_gib": 1, "disk_gib": 10},
    })
    assert r.status_code == 201, r.text
    assert tick(svc) == [r.json()["id"]]
    assert tick(svc) == []  # does not fire twice
    deadline = time.time() + 10
    while time.time() < deadline and not c.get("/v1/vms").json()["vms"]:
        time.sleep(0.05)
    while time.time() < deadline and any(j["state"] != "done" for j in c.get("/v1/jobs").json()["jobs"]):
        time.sleep(0.05)
    assert c.get("/v1/vms").json()["vms"][0]["status"] == "Running"


def test_daily_due_logic():
    s = {"when": {"type": "daily", "time": "09:00", "tz": "America/New_York", "days": [0, 1, 2, 3, 4]}}
    mon_905 = datetime(2026, 12, 7, 14, 5, tzinfo=timezone.utc)  # Mon 09:05 New York
    assert next_due(s, mon_905) is not None
    assert next_due(s, mon_905 - timedelta(minutes=10)) is None  # too early
    assert next_due(s, mon_905 + timedelta(hours=1)) is None  # past grace window
    assert next_due(s, mon_905 + timedelta(days=5)) is None  # Saturday
    s["last_run"] = next_due(s, mon_905).timestamp()
    assert next_due(s, mon_905) is None  # already ran today


# -- usage maths -------------------------------------------------------------------------
def test_ring_and_ewma():
    from homestack_agent.usage import EWMA, Ring, parse_sample

    r = Ring(3)
    for v in range(5):
        r.push(v)
    assert r.values() == [2, 3, 4]
    e = EWMA(0.5)
    assert e.update(10) == 10 and e.update(0) == 5
    s = parse_sample("cpu  10 0 10 80 0 0 0 0 0 0\nMemTotal: 100 kB\nMemAvailable: 40 kB\n2\n")
    assert (s.cpu_busy, s.cpu_total, s.sessions) == (20, 100, 2)
    assert parse_sample("garbage") is None


# -- memory pressure: least recently used idle VM goes first ---------------------------------
def test_pressure_stops_lru(client):
    c, svc = client
    for n in ("old", "new"):
        wait_job(c, c.headers, create(c, n, mem=1).json()["id"])
    svc.sample_usage()
    svc.store.set_vm_meta("old", last_active=100)
    svc.store.set_vm_meta("new", last_active=200)
    assert svc.relieve_pressure(level=2) is None  # "warning" is normal on 8 GB Macs: never acts
    assert svc.relieve_pressure(level=2) is None
    assert svc.relieve_pressure(level=4) is None  # critical, but only once so far
    assert svc.relieve_pressure(level=4) is None
    assert svc.relieve_pressure(level=4) == "old"
    assert svc.relieve_pressure(level=1) is None  # back to normal resets


def test_pressure_spares_just_used_vms(client):
    import time as _t
    c, svc = client
    wait_job(c, c.headers, create(c, "fresh", mem=1).json()["id"])
    svc.sample_usage()
    svc.store.set_vm_meta("fresh", last_active=_t.time())  # just made
    for _ in range(5):
        assert svc.relieve_pressure(level=4) is None


# -- desktop VMs & engines ----------------------------------------------------------------------
def test_desktop_vm(client, env):
    c, svc = client
    r = c.post("/v1/vms", json={"name": "desk1", "cpus": 2, "memory_gib": 1, "disk_gib": 20, "kind": "desktop"})
    assert r.status_code == 400 and "Desktop VMs need" in r.json()["detail"]
    r = c.post("/v1/vms", json={"name": "desk1", "cpus": 2, "memory_gib": 2, "disk_gib": 20, "kind": "desktop"})
    assert wait_job(c, c.headers, r.json()["id"])["state"] == "done"
    script = (env["tmp"] / "lima.json.bootstrap").read_text()
    assert 'DESKTOP="true"' in script and "tigervnc" in script
    info = c.get("/v1/vms/desk1/desktop").json()
    assert info["ready"] is True and info["setting_up"] is False
    assert info["rdp"] is True and info["rdp_port"] == 3389 and info["user"] == "dev"
    assert info["vnc_port"] == 5901 and len(info["vnc_password"]) == 8 and info["vnc_password"].isalnum()
    assert info["vnc_password"] in script
    assert c.get("/v1/vms").json()["vms"][0]["kind"] == "desktop"
    wait_job(c, c.headers, create(c, "srv1", mem=1).json()["id"])
    assert c.get("/v1/vms/srv1/desktop").status_code == 409


def test_engine_choice(client, monkeypatch):
    c, _ = client
    import homestack_agent.lima as lima_mod
    monkeypatch.setattr(lima_mod.shutil if hasattr(lima_mod, "shutil") else __import__("shutil"), "which", lambda _: None)
    r = c.post("/v1/vms", json={"name": "q1", "cpus": 1, "memory_gib": 1, "disk_gib": 10, "engine": "qemu"})
    assert r.status_code == 400 and "brew install qemu" in r.json()["detail"]
    assert c.get("/v1/limits").json()["engines"] == ["vz"]


def test_disk_budget(client):
    c, svc = client
    wait_job(c, c.headers, create(c, "d1", mem=1, disk=40).json()["id"])
    wait_job(c, c.headers, create(c, "d2", mem=1, disk=40).json()["id"])
    wait_job(c, c.headers, create(c, "d3", mem=1, disk=40).json()["id"])
    r = create(c, "d4", mem=1, disk=10)
    assert r.status_code == 409 and "Disk budget" in r.json()["detail"]


# -- CLI socket app ------------------------------------------------------------------------------
def test_local_app_needs_no_token(env):
    local = TestClient(create_app(Service(env["cfg"]), local=True))
    assert local.get("/v1/vms").status_code == 200
    assert local.get("/").status_code == 404


def test_no_web_pages(client):
    c, _ = client
    assert TestClient(c.app).get("/").status_code == 404  # the API only; no web dashboard


def test_ctl(env, monkeypatch, capsys):
    from homestack_agent import ctl

    svc = Service(env["cfg"])
    local = TestClient(create_app(svc, local=True))

    def fake_call(method, path, body=None, sock=None):
        r = local.request(method, "/v1" + path, json=body)
        if r.status_code >= 400:
            raise ctl.CtlError(r.json()["detail"])
        return r.json()

    monkeypatch.setattr(ctl, "call", fake_call)
    monkeypatch.setattr(ctl.time, "sleep", lambda _: None)
    assert ctl.main(["create", "cli1", "--mem", "1", "--disk", "10"]) == 0
    assert ctl.main(["ls"]) == 0
    out = capsys.readouterr().out
    assert "cli1" in out and "Running" in out
    assert ctl.main(["top", "--once"]) == 0
    assert ctl.main(["create", "Bad"]) == 1
    assert ctl.main(["create", "deb1", "--distro", "debian", "--mem", "1", "--disk", "10"]) == 0
    assert ctl.main(["update", "--all"]) == 0
    assert ctl.main(["distros"]) == 0
    out = capsys.readouterr().out
    assert "debian" in out and "update deb1" in out and "Fedora" in out


def test_jump_key_line(env, capsys):
    from homestack_agent.cli import main
    from conftest import KEY

    assert main(["--config", str(env["cfg_path"]), "jump-keys"]) == 0
    line = capsys.readouterr().out.strip()
    assert line.startswith("restrict,port-forwarding,")
    assert 'permitopen="127.0.0.1:7878"' in line and 'permitopen="127.0.0.1:60103"' in line
    assert 'permitopen="127.0.0.1:60104"' not in line  # only the VM port pool
    assert 'permitlisten="127.0.0.1:1"' in line and 'command="/usr/bin/false"' in line
    assert line.endswith(KEY)


# -- distros & patching --------------------------------------------------------------------------
def test_distros(client, env):
    c, _ = client
    lim = c.get("/v1/limits").json()
    assert {d["id"] for d in lim["distros"]} >= {"ubuntu", "debian", "fedora", "arch"}
    r = c.post("/v1/vms", json={"name": "f1", "cpus": 1, "memory_gib": 1, "disk_gib": 10, "distro": "fedora"})
    assert wait_job(c, c.headers, r.json()["id"])["state"] == "done"
    state = json.loads((env["tmp"] / "lima.json").read_text())
    assert state["f1"]["template"] == "template:fedora"  # Lima 2 style
    assert c.get("/v1/vms").json()["vms"][0]["distro"] == "fedora"
    # unknown distro / desktop on a server-only distro
    assert c.post("/v1/vms", json={"name": "x1", "cpus": 1, "memory_gib": 1, "disk_gib": 10,
                                   "distro": "windows"}).status_code == 400
    r = c.post("/v1/vms", json={"name": "x2", "cpus": 2, "memory_gib": 2, "disk_gib": 20,
                                "distro": "almalinux", "kind": "desktop"})
    assert r.status_code == 400 and "server-only" in r.json()["detail"]


def test_lima1_template_prefix(client, env, monkeypatch):
    c, _ = client
    monkeypatch.setenv("FAKE_LIMA_VERSION", "1.0.7")
    wait_job(c, c.headers, create(c, "old1", mem=1).json()["id"])
    state = json.loads((env["tmp"] / "lima.json").read_text())
    assert state["old1"]["template"] == "template://ubuntu-lts"


def test_update_vm(client, env, monkeypatch):
    c, _ = client
    wait_job(c, c.headers, create(c, "u1", mem=1).json()["id"])
    monkeypatch.setenv("FAKE_REBOOT", "1")
    j = wait_job(c, c.headers, c.post("/v1/vms/u1/update").json()["id"])
    assert j["state"] == "done"
    vm = c.get("/v1/vms").json()["vms"][0]
    assert vm["needs_reboot"] is True and vm["last_update"]
    # with reboot=true it restarts and clears the flag
    wait_job(c, c.headers, c.post("/v1/vms/u1/update?reboot=true").json()["id"])
    assert c.get("/v1/vms").json()["vms"][0]["needs_reboot"] is False
    # stopped VMs can't be patched
    wait_job(c, c.headers, c.post("/v1/vms/u1/stop").json()["id"])
    assert c.post("/v1/vms/u1/update").status_code == 409


def test_patch_schedule_all(client, env):
    c, svc = client
    for n in ("p1", "p2"):
        wait_job(c, c.headers, create(c, n, mem=1).json()["id"])
    at = (datetime.now(timezone.utc) - timedelta(seconds=1)).isoformat()
    r = c.post("/v1/schedules", json={"action": "update", "vm": "all", "when": {"type": "once", "at": at}})
    assert r.status_code == 201, r.text
    assert c.post("/v1/schedules", json={"action": "stop", "vm": "all",
                                         "when": {"type": "once", "at": at}}).status_code == 422
    tick(svc)
    deadline = time.time() + 10
    upd = env["tmp"] / "lima.json.updates"
    while time.time() < deadline and (not upd.exists() or len(upd.read_text().split()) < 2):
        time.sleep(0.05)
    assert sorted(upd.read_text().split()) == ["p1", "p2"]


def test_config_rejects_unknown_distro(env):
    p = env["cfg_path"]
    p.write_text(p.read_text().replace('distros = ["ubuntu"', 'distros = ["windows", "ubuntu"'))
    with pytest.raises(ConfigError):
        load_config(p)


def test_host_token(tmp_path):
    import hashlib

    from homestack_agent.cli import main
    from conftest import KEY

    client_t, host_t = "hs_client", "hs_host"
    h = lambda t: hashlib.sha256(t.encode()).hexdigest()
    cfg_path = tmp_path / "h.toml"
    assert main(["--config", str(cfg_path), "init", "--key", KEY,
                 "--token-sha256", h(client_t), "--host-token-sha256", h(host_t)]) == 0
    cfg = load_config(cfg_path)
    assert cfg.check_token(client_t) and cfg.check_token(host_t) and not cfg.check_token("nope")
    # without a host token, an empty string never matches
    p2 = tmp_path / "n.toml"
    assert main(["--config", str(p2), "init", "--key", KEY, "--token-sha256", h(client_t)]) == 0
    assert not load_config(p2).check_token("")


# -- snapshots, clone, export/import, exec (0.6) --------------------------------------
def _made(c, env, name="web1", **extra):
    body = {"name": name, "cpus": 1, "memory_gib": 1, "disk_gib": 10, **extra}
    r = c.post("/v1/vms", json=body)
    assert r.status_code == 202, r.text
    assert wait_job(c, None, r.json()["id"])["state"] == "done"


def _disk(svc, name):
    from pathlib import Path
    from homestack_agent.disks import main_disk
    return main_disk(Path(svc.lima.get(name).dir)).read_bytes()


def _write_disk(svc, name, data: bytes):
    from pathlib import Path
    from homestack_agent.disks import main_disk
    main_disk(Path(svc.lima.get(name).dir)).write_bytes(data)


def test_snapshot_and_restore(client, env):
    c, svc = client
    _made(c, env)
    _write_disk(svc, "web1", b"good state")
    j = c.post("/v1/vms/web1/snapshots", json={"label": "before deploy"}).json()
    j = wait_job(c, None, j["id"])
    assert j["state"] == "done" and j["result"]["label"] == "before deploy"
    sid = j["result"]["id"]
    _write_disk(svc, "web1", b"broken state")
    assert svc.lima.get("web1").status == "Running"  # snapshot restarted it
    j = wait_job(c, None, c.post(f"/v1/vms/web1/snapshots/{sid}/restore").json()["id"])
    assert j["state"] == "done"
    assert _disk(svc, "web1") == b"good state"
    snaps = c.get("/v1/vms/web1/snapshots").json()["snapshots"]
    # The broken state was saved automatically before restoring, so the restore can be undone.
    auto = [s for s in snaps if s["auto"]]
    assert len(auto) == 1 and "Before restoring" in auto[0]["label"]
    assert c.get("/v1/vms").json()["vms"][0]["snapshots"] == 2


def test_snapshot_retention_and_delete(client, env):
    c, svc = client
    object.__setattr__(svc.cfg.limits, "max_snapshots", 3)
    _made(c, env)
    ids = []
    for i in range(5):
        ids.append(wait_job(c, None, c.post("/v1/vms/web1/snapshots", json={"label": f"s{i}"}).json()["id"])["result"]["id"])
    snaps = c.get("/v1/vms/web1/snapshots").json()["snapshots"]
    assert [s["label"] for s in snaps] == ["s4", "s3", "s2"]
    assert c.delete(f"/v1/vms/web1/snapshots/{ids[4]}").status_code == 200
    assert c.delete("/v1/vms/web1/snapshots/../../etc").status_code in (400, 404)
    assert c.post("/v1/vms/web1/snapshots/zzzzzzzz/restore").status_code == 400
    # Deleting the VM removes its snapshots too.
    wait_job(c, None, c.delete("/v1/vms/web1").json()["id"])
    assert not (svc.cfg.state_dir / "snapshots" / "web1").exists()


def test_clone(client, env):
    c, svc = client
    _made(c, env, shared_network=True)
    _write_disk(svc, "web1", b"configured")
    r = c.post("/v1/vms/web1/clone", json={"name": "web2"})
    assert r.status_code == 202
    assert wait_job(c, None, r.json()["id"])["state"] == "done"
    vms = {v["name"]: v for v in c.get("/v1/vms").json()["vms"]}
    assert vms["web2"]["ssh_port"] != vms["web1"]["ssh_port"]
    assert vms["web2"]["network"] == "shared"
    assert _disk(svc, "web2") == b"configured"
    assert vms["web1"]["status"] == "Running"  # the source comes back up
    assert c.post("/v1/vms/web1/clone", json={"name": "web2"}).status_code == 409
    assert c.post("/v1/vms/web1/clone", json={"name": "Bad Name"}).status_code == 422


def test_shared_network_flag(client, env):
    c, svc = client
    _made(c, env, shared_network=True)
    created = [json.loads(l) for l in open(str(env["tmp"] / "lima.json.log")) if '"create"' in l][0]
    assert "--network=lima:user-v2" in created
    assert 'SHARED_NET="true"' in open(str(env["tmp"] / "lima.json.bootstrap")).read()


def test_export_import_roundtrip(client, env, monkeypatch):
    c, svc = client
    monkeypatch.setattr("platform.machine", lambda: "arm64")  # act like an Apple silicon Mac
    _made(c, env)
    _write_disk(svc, "web1", b"my whole system")
    j = wait_job(c, None, c.post("/v1/vms/web1/export").json()["id"])
    assert j["state"] == "done", j
    f = j["result"]["file"]
    assert [e["file"] for e in c.get("/v1/exports").json()["exports"]] == [f]
    blob = c.get(f"/v1/exports/{f}").content
    assert c.get("/v1/exports/..%2Fstate.json").status_code in (400, 404)
    r = c.post("/v1/imports?name=copy1", content=blob, headers={"content-type": "application/octet-stream"})
    assert r.status_code == 202, r.text
    j = wait_job(c, None, r.json()["id"])
    assert j["state"] == "done", j
    assert _disk(svc, "copy1") == b"my whole system"
    assert "copy1" in open(str(env["tmp"] / "lima.json.rekey")).read()  # gets this host's key
    assert not list((svc.cfg.state_dir / "imports").iterdir())  # upload cleaned up


def _bad_package(tmp, members):
    import io
    import tarfile
    p = tmp / "bad.hsvm"
    with tarfile.open(p, "w:gz") as tf:
        for name, kind, data in members:
            ti = tarfile.TarInfo(name)
            if kind == "sym":
                ti.type, ti.linkname = tarfile.SYMTYPE, data
                tf.addfile(ti)
            else:
                ti.size = len(data)
                tf.addfile(ti, io.BytesIO(data))
    return p.read_bytes()


GOOD_META = json.dumps({"format": 1, "distro": "ubuntu", "kind": "server", "engine": "vz",
                        "cpus": 1, "memory_gib": 1, "disk_gib": 10}).encode()


@pytest.mark.parametrize("members,expect", [
    ([("homestack.json", "f", GOOD_META), ("basedisk", "f", b"x"), ("../../evil", "f", b"x")], "unexpected"),
    ([("homestack.json", "f", GOOD_META), ("basedisk", "f", b"x"), ("diffdisk", "sym", "/etc/passwd")], "unexpected"),
    ([("homestack.json", "f", GOOD_META), ("basedisk", "f", b"x")], "missing"),
    ([("homestack.json", "f", b'{"format": 99}'), ("basedisk", "f", b"x"), ("diffdisk", "f", b"x")], "newer"),
    ([("homestack.json", "f", GOOD_META), ("basedisk", "f", b"x"),
      ("diffdisk", "f", b"QFI\xfb" + b"\0" * 100)], "qcow2"),
])
def test_import_rejects_bad_files(client, env, members, expect):
    c, svc = client
    blob = _bad_package(env["tmp"], members)
    r = c.post("/v1/imports?name=evil", content=blob)
    assert r.status_code == 202
    j = wait_job(c, None, r.json()["id"])
    assert j["state"] == "failed" and expect in j["error"].lower(), j
    assert svc.lima.get("evil") is None and not svc.store.vm_meta("evil")
    assert not (env["tmp"] / "evil").exists()


def test_import_limits(client, env):
    c, svc = client
    object.__setattr__(svc.cfg.limits, "max_import_gib", 0)
    assert c.post("/v1/imports?name=x1", content=b"abc").status_code == 413
    assert c.post("/v1/imports?name=Bad!", content=b"abc").status_code == 400


def test_exec_with_checkpoint_and_ports(client, env):
    c, svc = client
    _made(c, env)
    r = c.post("/v1/vms/web1/exec", json={"command": "echo hello; echo oops >&2; exit 3", "checkpoint": True})
    j = wait_job(c, None, r.json()["id"])
    assert j["state"] == "done"
    assert j["result"]["stdout"].strip() == "hello" and j["result"]["exit_code"] == 3
    assert "oops" in j["result"]["stderr"]
    snaps = c.get("/v1/vms/web1/snapshots").json()["snapshots"]
    assert snaps and snaps[0]["id"] == j["result"]["checkpoint"] and snaps[0]["label"].startswith("Checkpoint")
    ports = c.get("/v1/vms/web1/ports").json()["ports"]
    assert [p["port"] for p in ports] == [22, 8080] and ports[1]["process"] == "node"
    wait_job(c, None, c.post("/v1/vms/web1/stop").json()["id"])
    assert c.post("/v1/vms/web1/exec", json={"command": "true"}).status_code == 409


def test_scheduled_snapshot(client, env):
    c, svc = client
    _made(c, env)
    r = c.post("/v1/schedules", json={"action": "snapshot", "vm": "web1",
                                      "when": {"type": "daily", "time": "03:00", "tz": "UTC"}})
    assert r.status_code == 201
    now = datetime(2026, 12, 7, 3, 1, tzinfo=timezone.utc)
    assert tick(svc, now) == [r.json()["id"]]
    time.sleep(0.5)
    end = time.time() + 5
    while time.time() < end and not c.get("/v1/vms/web1/snapshots").json()["snapshots"]:
        time.sleep(0.05)
    s = c.get("/v1/vms/web1/snapshots").json()["snapshots"]
    assert s and s[0]["label"] == "Scheduled backup" and s[0]["auto"]


def test_ctl_dev_commands(env, monkeypatch, capsys):
    from homestack_agent import ctl

    svc = Service(env["cfg"])
    local = TestClient(create_app(svc, local=True))

    def fake_call(method, path, body=None, sock=None):
        r = local.request(method, "/v1" + path, json=body)
        if r.status_code >= 400:
            raise ctl.CtlError(r.json()["detail"])
        return r.json()

    monkeypatch.setattr(ctl, "call", fake_call)
    _real_sleep = time.sleep
    monkeypatch.setattr(ctl.time, "sleep", lambda _: _real_sleep(0.02))
    assert ctl.main(["create", "dev1", "--mem", "1", "--disk", "10", "--shared-network"]) == 0
    assert ctl.main(["snapshot", "dev1", "clean"]) == 0
    assert ctl.main(["exec", "dev1", "--checkpoint", "--", "echo", "deployed"]) == 0
    out = capsys.readouterr().out
    assert "deployed" in out and "homestack restore dev1" in out
    assert ctl.main(["snapshots", "dev1"]) == 0
    out = capsys.readouterr().out
    assert "clean" in out and "Checkpoint" in out
    sid = [l.split()[0] for l in out.splitlines() if "clean" in l][0]
    assert ctl.main(["restore", "dev1", sid, "-y"]) == 0
    assert ctl.main(["clone", "dev1", "dev2"]) == 0
    assert ctl.main(["ports", "dev1"]) == 0
    assert "8080" in capsys.readouterr().out
    with pytest.raises(SystemExit) as e:
        ctl.main(["exec", "dev1", "--", "exit 4"])
    assert e.value.code == 4
    assert ctl.main(["import", "vm.hsvm", "x"]) == 1  # must be piped in


def test_vms_made_outside_homestack_are_marked(client, env):
    c, svc = client
    _made(c, env)
    svc.store.drop_vm("web1")  # same as a VM Lima made on its own: no Homestack record
    v = c.get("/v1/vms").json()["vms"][0]
    assert v["managed"] is False


# -- VM sizes follow the host Mac ----------------------------------------------------------------
def test_auto_limits_fit_the_mac():
    from homestack_agent.config import auto_limits
    assert auto_limits(8, 8) == {"max_cpus": 7, "max_memory_gib": 5.0, "total_memory_gib": 5.0}
    assert auto_limits(16, 10)["total_memory_gib"] == 12.0
    assert auto_limits(32, 12)["total_memory_gib"] == 24.0
    assert auto_limits(4, 1) == {"max_cpus": 1, "max_memory_gib": 1.0, "total_memory_gib": 1.0}


def test_auto_and_fixed_limits_in_config(tmp_path, monkeypatch):
    from homestack_agent import config as C
    monkeypatch.setattr(C, "host_specs", lambda: (16.0, 10))
    key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl test"
    p = tmp_path / "agent.toml"
    p.write_text(f'token_sha256 = "{"a" * 64}"\nauthorized_key = "{key}"\n'
                 '[limits]\nmax_cpus = "auto"\nmax_memory_gib = 6.0\n')
    p.chmod(0o600)
    cfg = C.load_config(p)
    assert cfg.limits.max_cpus == 9            # auto
    assert cfg.limits.max_memory_gib == 6.0    # your number is kept
    assert cfg.limits.total_memory_gib == 12.0  # missing = auto
    assert (cfg.host_memory_gib, cfg.host_cpus) == (16.0, 10)


def test_arch_hidden_on_apple_silicon(client, monkeypatch):
    from homestack_agent import distros
    c, svc = client
    monkeypatch.setattr(distros, "on_apple_silicon", lambda: True)
    assert "arch" not in {d["id"] for d in svc.limits()["distros"]}
    r = c.post("/v1/vms", json={"name": "archy", "cpus": 1, "memory_gib": 1, "disk_gib": 10, "distro": "arch"})
    assert r.status_code == 400 and "Apple Silicon" in r.json()["detail"]


# -- desktops: only on strong Macs; styles ---------------------------------------------------------
def test_desktop_gate():
    from homestack_agent.config import desktop_capable
    assert not desktop_capable(8, 8, "Apple M1")
    assert not desktop_capable(16, 8, "Apple M1")        # plain M1, even with 16 GB
    assert not desktop_capable(8, 8, "Apple M2")         # too little memory
    assert not desktop_capable(16, 4, "Apple M2")        # too few cores
    assert desktop_capable(16, 10, "Apple M1 Pro")
    assert desktop_capable(16, 8, "Apple M2")
    assert desktop_capable(32, 12, "Apple M3 Pro")


def test_desktops_off_hides_and_refuses(client):
    c, svc = client
    object.__setattr__(svc.cfg, "desktops", "off")
    lim = c.get("/v1/limits").json()
    assert lim["desktops"] is False and lim["desktop_styles"] == []
    r = c.post("/v1/vms", json={"name": "d1", "cpus": 2, "memory_gib": 2, "disk_gib": 20, "kind": "desktop"})
    assert r.status_code == 400 and "stronger Mac" in r.json()["detail"]
    wait_job(c, c.headers, create(c, "srv", mem=1).json()["id"])  # servers still fine


def test_desktop_styles(client, env):
    c, svc = client
    lim = c.get("/v1/limits").json()
    assert [d["id"] for d in lim["desktop_styles"]] == ["xfce", "mate", "lxqt", "kde"]
    r = c.post("/v1/vms", json={"name": "k1", "cpus": 2, "memory_gib": 2, "disk_gib": 20,
                                "kind": "desktop", "desktop": "kde"})
    assert r.status_code == 400 and "KDE Plasma needs at least 4" in r.json()["detail"]
    r = c.post("/v1/vms", json={"name": "m1", "cpus": 2, "memory_gib": 2, "disk_gib": 20,
                                "kind": "desktop", "desktop": "mate"})
    assert wait_job(c, c.headers, r.json()["id"])["state"] == "done"
    script = (env["tmp"] / "lima.json.bootstrap").read_text()
    assert 'DESKTOP_STYLE="mate"' in script
    assert svc.store.vm_meta("m1")["desktop_style"] == "mate"


# -- importing standard disk images -----------------------------------------------------------------
def _fake_qemu_img(monkeypatch, fmt="qcow2", extra=None, size=10):
    """Pretend qemu-img: probe returns `fmt`; convert copies the bytes."""
    import shutil as _sh
    from homestack_agent import disks as D
    info = {"format": fmt, "virtual-size": size * 1024**3, **(extra or {})}
    monkeypatch.setattr(D, "_qemu_img", lambda: "/fake/qemu-img")
    real_run = D.subprocess.run

    def run(args, *a, **k):
        if args[0] != "/fake/qemu-img":
            return real_run(args, *a, **k)
        if args[1] == "info":
            return D.subprocess.CompletedProcess(args, 0, json.dumps(info), "")
        if args[1] == "convert":
            _sh.copyfile(args[-2], args[-1])
            return D.subprocess.CompletedProcess(args, 0, "", "")
        return D.subprocess.CompletedProcess(args, 0, "", "")
    monkeypatch.setattr(D.subprocess, "run", run)


def _post_image(c, data, filename="cloud.qcow2", name="img1", **q):
    qs = "&".join(f"{k}={v}" for k, v in {"name": name, "filename": filename, "cpus": 1,
                                         "memory_gib": 1, "disk_gib": 10, **q}.items())
    return c.post(f"/v1/images?{qs}", content=data, headers={"content-type": "application/octet-stream"})


@pytest.mark.parametrize("lima", ["2.0.3", "2.1.0"])
def test_import_cloud_image(client, env, monkeypatch, lima):
    c, svc = client
    monkeypatch.setenv("FAKE_LIMA_VERSION", lima)
    monkeypatch.setattr("platform.machine", lambda: "arm64")
    _fake_qemu_img(monkeypatch)
    disk = b"\0" * 4096 + b"BOOTAA64EFI" + b"\0" * 100 + b"my cloud image"
    r = _post_image(c, disk)
    assert r.status_code == 202, r.text
    j = wait_job(c, None, r.json()["id"])
    assert j["state"] == "done", j
    from pathlib import Path
    from homestack_agent.disks import main_disk
    d = main_disk(Path(svc.lima.get("img1").dir))
    with open(d, "rb") as f:
        assert f.read(len(disk)) == disk  # same bytes...
    assert d.stat().st_size == 10 * 1024**3  # ...grown (sparse) to the disk size
    assert 'VM_USER="dev"' in (env["tmp"] / "lima.json.bootstrap").read_text()  # set up like any VM
    assert not list((svc.cfg.state_dir / "imports").iterdir())


@pytest.mark.parametrize("disk,expect", [
    (b"\0" * 4096 + b"BOOTX64 EFI", "Intel/AMD"),
    (b"\0" * 4096 + b"just some bytes", "no UEFI bootloader"),
])
def test_import_image_refuses_disks_that_cant_boot(client, env, monkeypatch, disk, expect):
    c, svc = client
    monkeypatch.setattr("platform.machine", lambda: "arm64")
    _fake_qemu_img(monkeypatch)
    j = wait_job(c, None, _post_image(c, disk).json()["id"])
    assert j["state"] == "failed" and expect in j["error"]
    assert c.get("/v1/vms").json()["vms"] == []  # nothing left behind


@pytest.mark.parametrize("fmt,extra,expect", [
    ("qcow2", {"backing-filename": "/etc/passwd"}, "depends on another file"),
    ("qcow2", {"format-specific": {"data": {"data-file": "/x"}}}, "external data file"),
    ("vmdk", {"format-specific": {"data": {"create-type": "monolithicFlat"}}}, "split across several files"),
    ("luks", {}, "isn't supported"),
])
def test_import_image_refuses_unsafe_disks(client, env, monkeypatch, fmt, extra, expect):
    c, _ = client
    _fake_qemu_img(monkeypatch, fmt, extra)
    j = wait_job(c, None, _post_image(c, b"x" * 512).json()["id"])
    assert j["state"] == "failed" and expect in j["error"], j


def test_import_image_checks_name_and_type(client):
    c, _ = client
    assert _post_image(c, b"x", filename="notes.txt").status_code == 400
    assert _post_image(c, b"x", name="Bad Name").status_code == 400
    assert _post_image(c, b"").status_code in (400, 202)


def test_import_ova(client, env, monkeypatch, tmp_path):
    import io
    import tarfile
    c, svc = client
    monkeypatch.setattr("platform.machine", lambda: "arm64")
    _fake_qemu_img(monkeypatch, "vmdk", {"format-specific": {"data": {"create-type": "streamOptimized"}}})
    disk = b"\0" * 1024 + b"BOOTAA64EFI"
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w") as tf:
        for n, d in (("vm.ovf", b"<xml/>"), ("vm-disk1.vmdk", disk)):
            ti = tarfile.TarInfo(n)
            ti.size = len(d)
            tf.addfile(ti, io.BytesIO(d))
    j = wait_job(c, None, _post_image(c, buf.getvalue(), filename="vm.ova", name="ova1").json()["id"])
    assert j["state"] == "done", j
    # A path-escaping .ova is refused before anything is extracted.
    bad = io.BytesIO()
    with tarfile.open(fileobj=bad, mode="w") as tf:
        ti = tarfile.TarInfo("../evil.vmdk")
        ti.size = 1
        tf.addfile(ti, io.BytesIO(b"x"))
    j = wait_job(c, None, _post_image(c, bad.getvalue(), filename="x.ova", name="ova2").json()["id"])
    assert j["state"] == "failed" and "unexpected item" in j["error"]


@pytest.mark.parametrize("lima", ["2.0.3", "2.1.0"])
def test_snapshots_and_export_on_both_lima_layouts(client, env, monkeypatch, lima):
    c, svc = client
    monkeypatch.setenv("FAKE_LIMA_VERSION", lima)
    monkeypatch.setattr("platform.machine", lambda: "arm64")
    _made(c, env)
    from pathlib import Path
    inst = Path(svc.lima.get("web1").dir)
    assert (inst / ("disk" if lima == "2.1.0" else "diffdisk")).exists()
    _write_disk(svc, "web1", b"good")
    sid = wait_job(c, None, c.post("/v1/vms/web1/snapshots", json={"label": "g"}).json()["id"])["result"]["id"]
    _write_disk(svc, "web1", b"bad")
    assert wait_job(c, None, c.post(f"/v1/vms/web1/snapshots/{sid}/restore").json()["id"])["state"] == "done"
    assert _disk(svc, "web1") == b"good"
    j = wait_job(c, None, c.post("/v1/vms/web1/export").json()["id"])
    blob = c.get(f"/v1/exports/{j['result']['file']}").content
    j = wait_job(c, None, c.post("/v1/imports?name=copy1", content=blob).json()["id"])
    assert j["state"] == "done", j
    assert _disk(svc, "copy1") == b"good"


# -- hostnames ---------------------------------------------------------------------------------------
def test_hostname_at_create_and_later(client, env):
    c, svc = client
    r = c.post("/v1/vms", json={"name": "h1", "cpus": 1, "memory_gib": 1, "disk_gib": 10, "hostname": "web.home.arpa"})
    assert wait_job(c, None, r.json()["id"])["state"] == "done"
    assert c.get("/v1/vms").json()["vms"][0]["hostname"] == "web.home.arpa"
    j = wait_job(c, None, c.post("/v1/vms/h1/hostname", json={"hostname": "api-1"}).json()["id"])
    assert j["state"] == "done" and j["result"]["hostname"] == "api-1"
    log = (env["tmp"] / "lima.json.hostname").read_text().split("\n")
    assert "h1 web.home.arpa" in log and "h1 api-1" in log
    wait_job(c, None, create(c, "h2", mem=1).json()["id"])
    assert {v["name"]: v["hostname"] for v in c.get("/v1/vms").json()["vms"]}["h2"] == "lima-h2"


@pytest.mark.parametrize("bad", ["web_1", "-web", "a" * 64, "web..one", "x;rm -rf /", "web 1", "localhost", "it's"])
def test_bad_hostnames_refused(client, bad):
    c, _ = client
    r = c.post("/v1/vms", json={"name": "h3", "cpus": 1, "memory_gib": 1, "disk_gib": 10, "hostname": bad})
    assert r.status_code == 400
    wait_job(c, None, create(c, "h4", mem=1).json()["id"])
    r = c.post("/v1/vms/h4/hostname", json={"hostname": bad})
    assert r.status_code in (400, 422)


def test_jobs_report_their_step(client, monkeypatch):
    c, svc = client
    seen = []
    real = svc.lima.bootstrap

    def slow_bootstrap(*a, **k):
        seen.append([j for j in c.get("/v1/jobs").json()["jobs"] if j["state"] == "running"][0]["step"])
        return real(*a, **k)
    monkeypatch.setattr(svc.lima, "bootstrap", slow_bootstrap)
    j = wait_job(c, None, create(c, "s1", mem=1).json()["id"])
    assert seen == ["Setting up your login and firewall"]
    assert j["state"] == "done" and j["step"] is None


def test_screen_not_ready_is_reported(client, env, monkeypatch):
    c, svc = client
    r = c.post("/v1/vms", json={"name": "d2", "cpus": 2, "memory_gib": 2, "disk_gib": 20, "kind": "desktop"})
    wait_job(c, c.headers, r.json()["id"])
    monkeypatch.setenv("FAKE_SCREEN_DOWN", "1")
    assert c.get("/v1/vms/d2/desktop").json()["ready"] is False
    wait_job(c, None, c.post("/v1/vms/d2/stop").json()["id"])
    assert c.get("/v1/vms/d2/desktop").status_code == 409


# -- Show in Finder: read-only access to VM folders only -------------------------------------------
def test_share_folder_is_read_only_and_scoped(tmp_path, monkeypatch):
    from homestack_agent import sharing
    home = tmp_path / "vmhost"
    inst = home / ".lima" / "web1"
    (inst / "sub").mkdir(parents=True)
    (inst / "disk").write_bytes(b"x")
    (home / ".lima" / "_config").mkdir()
    calls = []
    monkeypatch.setattr(sharing.platform, "system", lambda: "Darwin")
    monkeypatch.setattr(sharing, "_chmod", lambda *a: calls.append(a) or True)
    monkeypatch.setattr(sharing, "_has_ace", lambda p, ace: False)
    assert sharing.share_folder(inst, "adi")
    aces = [c[1] for c in calls if c[0] == "+a"]
    assert all(a.startswith("user:adi allow") for a in aces)
    assert not any(w in a for a in aces for w in ("write", "delete", "append", "writeattr", "chown"))
    targets = {c[-1] for c in calls}
    assert str(home) in targets and str(home / ".lima") in targets  # pass-through only:
    assert [c for c in calls if c[-1] in (str(home), str(home / ".lima"))] == \
        [("+a", "user:adi allow search", str(home)), ("+a", "user:adi allow search", str(home / ".lima"))]
    assert str(home / ".lima" / "_config") not in targets  # Lima's keys stay closed
    assert str(inst / "disk") in targets and str(inst / "sub") in targets
    # Never Lima's own folders, never odd user names, never off macOS.
    assert not sharing.share_folder(home / ".lima" / "_config", "adi")
    assert not sharing.share_folder(inst, "adi; rm -rf /")
    monkeypatch.setattr(sharing.platform, "system", lambda: "Linux")
    assert not sharing.share_folder(inst, "adi")


def test_vm_list_shows_folder_only_with_owner(client):
    c, svc = client
    wait_job(c, None, create(c, "f1", mem=1).json()["id"])
    assert "folder" not in c.get("/v1/vms").json()["vms"][0]
    object.__setattr__(svc.cfg, "owner_user", "adi")
    assert c.get("/v1/vms").json()["vms"][0]["folder"].endswith("/f1")


def test_error_messages_drop_needrestart_noise():
    from homestack_agent.lima import _is_noise
    assert _is_noise("No containers need to be restarted.")
    assert _is_noise("Running kernel seems to be up-to-date (ABI upgrades are not detected).")
    assert _is_noise("No VM guests are running outdated hypervisor (qemu) binaries on this host.")
    assert not _is_noise("homestack: the kde desktop installed, but its start command is missing")


# -- Kali Linux (official cloud image, downloaded and verified) ---------------------------------------
def _tar_xz(path, members):
    import io
    import tarfile
    with tarfile.open(path, "w:xz") as tf:
        for n, d in members:
            ti = tarfile.TarInfo(n)
            ti.size = len(d)
            tf.addfile(ti, io.BytesIO(d))
    return path


def test_kali_vm(client, env, monkeypatch, tmp_path):
    from homestack_agent import images
    c, svc = client
    monkeypatch.setattr("platform.machine", lambda: "arm64")
    _fake_qemu_img(monkeypatch, "raw")
    tarball = _tar_xz(tmp_path / "kali-linux-2026.3-cloud-genericcloud-arm64.tar.xz",
                      [("disk.raw", b"\0" * 2048 + b"BOOTAA64EFI" + b"kali")])
    monkeypatch.setattr(images, "fetch", lambda src, arch, cache, progress=None: tarball)
    assert "kali" in {d["id"] for d in c.get("/v1/limits").json()["distros"]}
    r = c.post("/v1/vms", json={"name": "kali1", "cpus": 2, "memory_gib": 2, "disk_gib": 20, "distro": "kali"})
    j = wait_job(c, None, r.json()["id"])
    assert j["state"] == "done", j
    vm = c.get("/v1/vms").json()["vms"][0]
    assert vm["distro"] == "kali"
    assert 'VM_USER="dev"' in (env["tmp"] / "lima.json.bootstrap").read_text()
    assert tarball.exists()  # the cached download is kept for the next VM


def test_image_download_must_match_checksum(tmp_path, monkeypatch):
    import hashlib
    import io
    from homestack_agent import images
    with pytest.raises(images.ImageError, match="HTTPS"):
        images._get("http://kali.download/x")  # never plain HTTP
    blob = b"real image"
    sums = f"{hashlib.sha256(b'other').hexdigest()}  kali-linux-2026.3-cloud-genericcloud-arm64.tar.xz\n"

    class Resp(io.BytesIO):
        headers = {}
        def __enter__(self): return self
        def __exit__(self, *a): pass

    monkeypatch.setattr(images, "_get", lambda url, timeout=60: Resp(sums.encode() if url.endswith("SHA256SUMS") else blob))
    with pytest.raises(images.ImageError, match="checksum"):
        images.fetch("kali", "aarch64", tmp_path / "cache")
    assert not list((tmp_path / "cache").iterdir())  # nothing half-downloaded left behind
    sums = f"{hashlib.sha256(blob).hexdigest()}  kali-linux-2026.3-cloud-genericcloud-arm64.tar.xz\n"
    assert images.fetch("kali", "aarch64", tmp_path / "cache").read_bytes() == blob


@pytest.mark.parametrize("members,expect", [
    ([("../evil.raw", b"x")], "unexpected item"),
    ([("/etc/evil.raw", b"x")], "unexpected item"),
    ([("a.raw", b"x"), ("b.raw", b"y")], "exactly one disk"),
    ([("notes.txt", b"x")], "exactly one disk"),
])
def test_tarball_images_are_checked(tmp_path, members, expect):
    from homestack_agent import disks
    t = _tar_xz(tmp_path / "x.tar.xz", members)
    with pytest.raises(disks.DiskError, match=expect):
        disks.extract_tar_disk(t, tmp_path / "out", 10**9)
    assert disks.image_ext("debian-13-genericcloud-arm64.tar.xz") == ".tar.xz"


# -- QEMU VMs' own screen (VNC on the host's 127.0.0.1) -----------------------------------------------
def test_qemu_vms_share_their_screen(client, env, monkeypatch):
    from pathlib import Path
    import shutil as _shutil
    c, svc = client
    monkeypatch.setattr(_shutil, "which", lambda n: "/opt/homebrew/bin/" + n)  # QEMU installed
    calls = []
    real = svc.lima._run
    monkeypatch.setattr(svc.lima, "_run", lambda args, **k: calls.append(args) or real(args, **k))
    r = c.post("/v1/vms", json={"name": "q1", "cpus": 1, "memory_gib": 1, "disk_gib": 10, "engine": "qemu"})
    assert wait_job(c, None, r.json()["id"])["state"] == "done"
    create_args = next(a for a in calls if a[0] == "create")
    port = svc.cfg.console_port_for(svc.store.vm_meta("q1")["ssh_port"])
    assert any('.video.display = "vnc"' in a and f'"127.0.0.1:{port - 5900}"' in a for a in create_args)
    inst = Path(svc.lima.get("q1").dir)
    assert c.get("/v1/vms/q1/console").status_code == 409  # Lima hasn't written the files yet
    (inst / "vncdisplay").write_text(f"127.0.0.1:{port - 5900}\n")
    (inst / "vncpassword").write_text("s3cretpw\n")
    assert c.get("/v1/vms/q1/console").json() == {"name": "q1", "host_port": port, "password": "s3cretpw"}
    (inst / "vncdisplay").write_text("0.0.0.0:3\n")  # never anything but localhost
    assert c.get("/v1/vms/q1/console").status_code == 409


def test_vz_vms_have_no_qemu_screen(client):
    c, _ = client
    wait_job(c, None, create(c, "v1", mem=1).json()["id"])
    r = c.get("/v1/vms/v1/console")
    assert r.status_code == 400 and "QEMU" in r.json()["detail"]


def test_jump_key_allows_screen_ports_only(env):
    from homestack_agent.cli import jump_key_line
    cfg = env["cfg"]
    line = jump_key_line(cfg, "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl x")
    for p in cfg.console_ports():
        assert f'permitopen="127.0.0.1:{p}"' in line
    assert f'permitopen="127.0.0.1:{cfg.console_ports()[-1] + 1}"' not in line


def test_desktop_without_rdp_still_opens_with_vnc(client, env, monkeypatch):
    c, _ = client
    r = c.post("/v1/vms", json={"name": "d3", "cpus": 2, "memory_gib": 2, "disk_gib": 20, "kind": "desktop"})
    wait_job(c, c.headers, r.json()["id"])
    monkeypatch.setenv("FAKE_NO_RDP", "1")  # e.g. a desktop VM made before RDP existed
    info = c.get("/v1/vms/d3/desktop").json()
    assert info["ready"] is True and info["rdp"] is False


def test_desktop_setup_adds_rdp_on_localhost(client, env):
    c, _ = client
    r = c.post("/v1/vms", json={"name": "d4", "cpus": 2, "memory_gib": 2, "disk_gib": 20, "kind": "desktop"})
    wait_job(c, c.headers, r.json()["id"])
    script = (env["tmp"] / "lima.json.bootstrap").read_text()
    assert "xrdp xorgxrdp" in script and "port=tcp://127.0.0.1:3389" in script


# -- storage: see it, free it without touching VMs ---------------------------------------------------
def test_storage_and_clean(client, env, monkeypatch, tmp_path):
    import os
    from pathlib import Path
    c, svc = client
    monkeypatch.setattr(Path, "home", lambda: tmp_path / "home")
    cache = tmp_path / "home" / "Library" / "Caches" / "lima" / "download"
    cache.mkdir(parents=True)
    (cache / "ubuntu.img").write_bytes(os.urandom(12 * 1024 * 1024))
    wait_job(c, None, create(c, "keep1", mem=1).json()["id"])
    _write_disk(svc, "keep1", b"precious")
    (svc.cfg.state_dir / "exports").mkdir(parents=True, exist_ok=True)
    (svc.cfg.state_dir / "exports" / "old.hsvm").write_bytes(os.urandom(12 * 1024 * 1024))
    st = c.get("/v1/storage").json()
    assert st["downloads_gib"] > 0 and st["exports_gib"] > 0 and st["vms"][0]["name"] == "keep1"
    j = wait_job(c, None, c.post("/v1/storage/clean").json()["id"])
    assert j["state"] == "done", j
    assert not (cache / "ubuntu.img").exists()
    assert not any((svc.cfg.state_dir / "exports").iterdir())
    assert _disk(svc, "keep1") == b"precious"  # VMs are never touched


def test_tidy_drops_old_import_leftovers(client):
    import os
    import time as _t
    c, svc = client
    d = svc.cfg.state_dir / "imports"
    d.mkdir(parents=True, exist_ok=True)
    old, new = d / "image-old.qcow2", d / "image-new.qcow2"
    old.write_bytes(b"a")
    new.write_bytes(b"b")
    os.utime(old, (_t.time() - 7200, _t.time() - 7200))
    svc.tidy()
    assert not old.exists() and new.exists()  # an upload in progress is left alone
