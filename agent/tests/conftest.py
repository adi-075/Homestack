import os
import stat
import sys
import time
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from homestack_agent.cli import main as cli_main  # noqa: E402
from homestack_agent.config import load_config  # noqa: E402

KEY = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICN5bUri50fP4VngcKaFWAZqhUgTtewB6SfEbr5hV8IT test@example.invalid"


@pytest.fixture
def env(tmp_path, monkeypatch, capsys):
    fake = tmp_path / "limactl"
    fake.write_text(f"#!/bin/sh\nexec {sys.executable} {Path(__file__).parent / 'fake_limactl.py'} \"$@\"\n")
    fake.chmod(fake.stat().st_mode | stat.S_IXUSR)
    monkeypatch.setenv("FAKE_LIMA_STATE", str(tmp_path / "lima.json"))
    monkeypatch.setenv("HOMESTACK_FAKE_VZ", "1")
    # Same answers on every machine: an 8 GB, 5-core Mac -> 4 CPUs, 5 GiB per VM and in total.
    import homestack_agent.config as _cfg
    monkeypatch.setattr(_cfg, "host_specs", lambda: (8.0, 5))

    cfg_path = tmp_path / "agent.toml"
    assert cli_main(["--config", str(cfg_path), "init", "--key", KEY]) == 0
    token = [l.strip() for l in capsys.readouterr().out.splitlines() if l.strip().startswith("hs_")][0]
    text = cfg_path.read_text()
    text = text.replace('limactl = "', f'limactl = "{fake}" #', 1)
    text = text.replace("listen_port = 7878", f'listen_port = 7878\nstate_dir = "{tmp_path / "state"}"')
    text = text.replace('desktops = "auto"', 'desktops = "on"', 1)  # tests run on any machine
    cfg_path.write_text(text)
    os.chmod(cfg_path, 0o600)
    return {"cfg": load_config(cfg_path), "token": token, "tmp": tmp_path, "cfg_path": cfg_path}


def wait_job(client, headers, job_id, timeout=10):
    end = time.time() + timeout
    while time.time() < end:
        j = client.get(f"/v1/jobs/{job_id}", headers=headers).json()
        if j["state"] in ("done", "failed"):
            return j
        time.sleep(0.05)
    raise AssertionError("job did not finish")
