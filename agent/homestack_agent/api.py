"""HTTP API. Listens on loopback only; reached from the client Mac through an SSH tunnel."""

from __future__ import annotations

import threading
import time
import uuid
from datetime import datetime
from typing import Literal
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from fastapi import Depends, FastAPI, HTTPException, Request
from fastapi.responses import JSONResponse
from pydantic import BaseModel, Field, field_validator, model_validator

from . import __version__, disks
from .service import Service, ServiceError
from .validation import valid_name


# -- request models ------------------------------------------------------------
class VMSpec(BaseModel):
    cpus: int = Field(ge=1, le=32)
    memory_gib: float = Field(ge=0.5, le=64)
    disk_gib: int = Field(ge=5, le=1024)
    kind: Literal["server", "desktop"] = "server"
    engine: Literal["vz", "qemu"] | None = None
    distro: str = "ubuntu"
    desktop: Literal["xfce", "mate", "lxqt", "kde"] = "xfce"  # desktop style, for desktop VMs
    hostname: str = Field(default="", max_length=253)  # empty: Lima's default (lima-<name>)
    shared_network: bool = False  # join the private network shared by Homestack VMs


class CreateVM(VMSpec):
    name: str

    @field_validator("name")
    @classmethod
    def _name(cls, v: str) -> str:
        if not valid_name(v):
            raise ValueError("lowercase letters, numbers and dashes; start with a letter; max 32")
        return v


class When(BaseModel):
    type: Literal["once", "daily"]
    at: str | None = None  # ISO 8601 with offset, for "once"
    time: str | None = None  # "HH:MM", for "daily"
    days: list[int] | None = None  # 0 = Monday ... 6 = Sunday
    tz: str | None = None  # IANA zone, e.g. "America/New_York"

    @model_validator(mode="after")
    def _check(self):
        if self.type == "once":
            if not self.at:
                raise ValueError("'at' is required for a one-time schedule")
            dt = datetime.fromisoformat(self.at)
            if dt.tzinfo is None:
                raise ValueError("'at' must include a time zone offset")
        else:
            if not self.time or len(self.time) != 5 or self.time[2] != ":":
                raise ValueError("'time' must look like HH:MM")
            hh, mm = self.time.split(":")
            if not (hh.isdigit() and mm.isdigit() and int(hh) < 24 and int(mm) < 60):
                raise ValueError("'time' must look like HH:MM")
            if self.days is not None and (not self.days or any(d not in range(7) for d in self.days)):
                raise ValueError("'days' must be values 0-6")
        if self.tz:
            try:
                ZoneInfo(self.tz)
            except (ZoneInfoNotFoundError, ValueError) as e:
                raise ValueError("unknown time zone") from e
        return self


class CreateSchedule(BaseModel):
    action: Literal["create", "start", "stop", "delete", "update", "snapshot"]
    vm: str
    when: When
    spec: VMSpec | None = None
    label: str | None = Field(default=None, max_length=80)

    @field_validator("vm")
    @classmethod
    def _vm(cls, v: str) -> str:
        if not valid_name(v) and v != "all":
            raise ValueError("invalid VM name")
        return v

    @model_validator(mode="after")
    def _spec(self):
        if self.action == "create" and self.spec is None:
            raise ValueError("'spec' is required when action is 'create'")
        if self.vm == "all" and self.action != "update":
            raise ValueError("'all' only works with the update action")
        return self


class HostnameBody(BaseModel):
    hostname: str = Field(min_length=1, max_length=253)


class KeepAwake(BaseModel):
    keep_awake: bool


class SnapshotBody(BaseModel):
    label: str = Field(default="", max_length=80)


class CloneBody(BaseModel):
    name: str

    @field_validator("name")
    @classmethod
    def _name(cls, v: str) -> str:
        if not valid_name(v):
            raise ValueError("lowercase letters, numbers and dashes; start with a letter; max 32")
        return v


class ExecBody(BaseModel):
    command: str = Field(min_length=1, max_length=20000)
    checkpoint: bool = False  # snapshot first, so you can roll back
    timeout: int = Field(default=600, ge=5, le=3600)


# -- rate limiting ---------------------------------------------------------------
class Throttle:
    """Simple limits: requests per minute, plus a lockout after repeated bad tokens."""

    def __init__(self, per_minute: int = 600, max_failures: int = 10, lockout_s: int = 300):
        self.per_minute = per_minute
        self.max_failures = max_failures
        self.lockout_s = lockout_s
        self._hits: list[float] = []
        self._failures: list[float] = []
        self._locked_until = 0.0
        self._lock = threading.Lock()

    def hit(self) -> None:
        now = time.time()
        with self._lock:
            if now < self._locked_until:
                raise HTTPException(429, "Too many failed logins. Try again later.")
            self._hits = [t for t in self._hits if now - t < 60] + [now]
            if len(self._hits) > self.per_minute:
                raise HTTPException(429, "Slow down.")

    def fail(self) -> None:
        now = time.time()
        with self._lock:
            self._failures = [t for t in self._failures if now - t < self.lockout_s] + [now]
            if len(self._failures) >= self.max_failures:
                self._locked_until = now + self.lockout_s
                self._failures.clear()


# -- app factory -------------------------------------------------------------------
def create_app(service: Service, local: bool = False) -> FastAPI:
    """local=True: the Unix-socket app for the `homestack` CLI. The socket file is
    readable only by vmhost, so the OS does the authentication; no token needed."""
    app = FastAPI(title="Homestack agent", version=__version__, docs_url=None, redoc_url=None, openapi_url=None)
    throttle = Throttle()
    cfg = service.cfg

    def auth(request: Request) -> None:
        if local:
            return
        throttle.hit()
        header = request.headers.get("authorization", "")
        token = header[7:] if header.lower().startswith("bearer ") else ""
        if not token or not cfg.check_token(token):
            throttle.fail()
            raise HTTPException(401, "Bad or missing token.", headers={"WWW-Authenticate": "Bearer"})

    @app.exception_handler(ServiceError)
    async def _service_error(_: Request, exc: ServiceError):
        return JSONResponse({"detail": str(exc)}, status_code=exc.status)

    @app.middleware("http")
    async def _headers(request: Request, call_next):
        # Refuse anything that didn't come from loopback (defence in depth).
        client = request.client.host if request.client else ""
        if not local and client not in ("127.0.0.1", "::1", "testclient"):
            return JSONResponse({"detail": "Forbidden"}, status_code=403)
        resp = await call_next(request)
        resp.headers["Cache-Control"] = "no-store"
        resp.headers["X-Content-Type-Options"] = "nosniff"
        resp.headers["X-Frame-Options"] = "DENY"
        resp.headers["Referrer-Policy"] = "no-referrer"
        resp.headers["Content-Security-Policy"] = (
            "default-src 'none'; script-src 'self'; style-src 'self'; connect-src 'self'; "
            "img-src 'self' data:; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"
        )
        return resp

    if not local:
        # Tiny web dashboard (static files, no build step). Reach it only through the SSH tunnel.
        from importlib import resources

        from fastapi.responses import HTMLResponse, Response

        web = resources.files("homestack_agent").joinpath("web")

        @app.get("/", response_class=HTMLResponse)
        def dashboard():
            return web.joinpath("index.html").read_text()

        @app.get("/app.js")
        def dashboard_js():
            return Response(web.joinpath("app.js").read_text(), media_type="text/javascript")

        @app.get("/style.css")
        def dashboard_css():
            return Response(web.joinpath("style.css").read_text(), media_type="text/css")

    A = [Depends(auth)]

    @app.get("/v1/health")
    def health():
        return {"ok": True, "version": __version__}

    @app.get("/v1/limits", dependencies=A)
    def limits():
        return service.limits()

    @app.get("/v1/vms", dependencies=A)
    def list_vms():
        return {"vms": service.list_vms()}

    @app.post("/v1/vms", status_code=202, dependencies=A)
    def create_vm(body: CreateVM):
        job = service.create_vm(body.name, body.cpus, body.memory_gib, body.disk_gib,
                                kind=body.kind, engine=body.engine, distro=body.distro,
                                shared_network=body.shared_network, desktop=body.desktop,
                                hostname=body.hostname)
        return job.to_dict()

    @app.post("/v1/vms/{name}/start", status_code=202, dependencies=A)
    def start_vm(name: str):
        return service.start_vm(name).to_dict()

    @app.post("/v1/vms/{name}/stop", status_code=202, dependencies=A)
    def stop_vm(name: str):
        return service.stop_vm(name).to_dict()

    @app.delete("/v1/vms/{name}", status_code=202, dependencies=A)
    def delete_vm(name: str):
        return service.delete_vm(name).to_dict()

    @app.put("/v1/vms/{name}/keep-awake", dependencies=A)
    def keep_awake(name: str, body: KeepAwake):
        service.set_keep_awake(name, body.keep_awake)
        return {"ok": True}

    @app.get("/v1/vms/{name}/console", dependencies=A)
    def vm_console(name: str):
        return service.console(name)

    @app.post("/v1/vms/{name}/hostname", status_code=202, dependencies=A)
    def set_hostname(name: str, body: HostnameBody):
        return service.set_hostname(name, body.hostname).to_dict()

    @app.post("/v1/vms/{name}/update", status_code=202, dependencies=A)
    def update_vm(name: str, reboot: bool = False):
        return service.update_vm(name, reboot=reboot).to_dict()

    @app.post("/v1/update-all", status_code=202, dependencies=A)
    def update_all(reboot: bool = False):
        return {"jobs": [j.to_dict() for j in service.update_all(reboot=reboot)]}

    @app.get("/v1/vms/{name}/desktop", dependencies=A)
    def desktop_info(name: str):
        return service.desktop_info(name)

    @app.get("/v1/host", dependencies=A)
    def host_info():
        return service.host_info()

    @app.get("/v1/vms/{name}/ssh", dependencies=A)
    def ssh_info(name: str):
        return service.ssh_info(name)

    @app.get("/v1/jobs", dependencies=A)
    def jobs():
        return {"jobs": [j.to_dict() for j in service.jobs()]}

    @app.get("/v1/jobs/{job_id}", dependencies=A)
    def job(job_id: str):
        j = service.job(job_id)
        if j is None:
            raise HTTPException(404, "No such job.")
        return j.to_dict()

    # -- snapshots, clone, export/import, run commands ------------------------------------
    @app.get("/v1/vms/{name}/snapshots", dependencies=A)
    def list_snapshots(name: str):
        return {"snapshots": service.snapshots(name)}

    @app.post("/v1/vms/{name}/snapshots", status_code=202, dependencies=A)
    def take_snapshot(name: str, body: SnapshotBody):
        return service.snapshot_vm(name, body.label).to_dict()

    @app.post("/v1/vms/{name}/snapshots/{sid}/restore", status_code=202, dependencies=A)
    def restore_snapshot(name: str, sid: str):
        return service.restore_snapshot(name, sid).to_dict()

    @app.delete("/v1/vms/{name}/snapshots/{sid}", dependencies=A)
    def delete_snapshot(name: str, sid: str):
        service.delete_snapshot(name, sid)
        return {"ok": True}

    @app.post("/v1/vms/{name}/clone", status_code=202, dependencies=A)
    def clone_vm(name: str, body: CloneBody):
        return service.clone_vm(name, body.name).to_dict()

    @app.post("/v1/vms/{name}/exec", status_code=202, dependencies=A)
    def exec_vm(name: str, body: ExecBody):
        return service.exec_vm(name, body.command, checkpoint=body.checkpoint, timeout=body.timeout).to_dict()

    @app.get("/v1/vms/{name}/ports", dependencies=A)
    def ports(name: str):
        return {"ports": service.ports(name)}

    @app.post("/v1/vms/{name}/export", status_code=202, dependencies=A)
    def export_vm(name: str):
        return service.export_vm(name).to_dict()

    @app.get("/v1/exports", dependencies=A)
    def exports():
        return {"exports": service.exports()}

    @app.get("/v1/exports/{file}", dependencies=A)
    def download_export(file: str):
        from fastapi.responses import FileResponse

        return FileResponse(service.export_path(file), media_type="application/octet-stream", filename=file)

    @app.delete("/v1/exports/{file}", dependencies=A)
    def delete_export(file: str):
        service.delete_export(file)
        return {"ok": True}

    @app.post("/v1/imports", status_code=202, dependencies=A)
    async def import_vm(request: Request, name: str):
        """Upload a .hsvm file as the raw request body (streamed to disk, size-capped)."""
        if not valid_name(name):
            raise HTTPException(400, "Invalid VM name.")
        cap = service.cfg.limits.max_import_gib * 1024**3
        length = request.headers.get("content-length")
        if length and length.isdigit() and int(length) > cap:
            raise HTTPException(413, f"The file is over the {service.cfg.limits.max_import_gib} GiB import limit.")
        service._need_free_space("import a VM")
        path = service.new_upload_path()
        size = 0
        try:
            with open(path, "wb") as f:
                async for chunk in request.stream():
                    size += len(chunk)
                    if size > cap:
                        raise HTTPException(413, "The file is over the import limit.")
                    f.write(chunk)
        except BaseException:
            path.unlink(missing_ok=True)
            raise
        if size == 0:
            path.unlink(missing_ok=True)
            raise HTTPException(400, "The upload was empty.")
        return service.import_vm(path, name).to_dict()

    @app.post("/v1/images", status_code=202, dependencies=A)
    async def import_image(request: Request, name: str, filename: str, cpus: int = 2, memory_gib: float = 2.0,
                           disk_gib: int = 20, engine: Literal["vz", "qemu"] | None = None,
                           shared_network: bool = False):
        """Upload a disk image (.qcow2 .img .raw .vmdk .vdi .vhdx .vhd .ova .tar.xz .tar.gz) as the raw body."""
        if not valid_name(name):
            raise HTTPException(400, "Invalid VM name.")
        try:
            ext = disks.image_ext(filename)
        except disks.DiskError as e:
            raise HTTPException(400, str(e)) from e
        cap = service.cfg.limits.max_import_gib * 1024**3
        length = request.headers.get("content-length")
        if length and length.isdigit() and int(length) > cap:
            raise HTTPException(413, f"The file is over the {service.cfg.limits.max_import_gib} GiB import limit.")
        service._need_free_space("import a disk image")
        path = service.new_image_upload_path(ext)
        size = 0
        try:
            with open(path, "wb") as f:
                async for chunk in request.stream():
                    size += len(chunk)
                    if size > cap:
                        raise HTTPException(413, "The file is over the import limit.")
                    f.write(chunk)
        except BaseException:
            path.unlink(missing_ok=True)
            raise
        if size == 0:
            path.unlink(missing_ok=True)
            raise HTTPException(400, "The upload was empty.")
        return service.import_image(path, name, cpus, memory_gib, disk_gib, engine=engine,
                                    shared_network=shared_network).to_dict()

    @app.get("/v1/schedules", dependencies=A)
    def schedules():
        items = [{"id": k, **v} for k, v in service.store.schedules().items()]
        return {"schedules": sorted(items, key=lambda s: s.get("created", 0))}

    @app.post("/v1/schedules", status_code=201, dependencies=A)
    def add_schedule(body: CreateSchedule):
        if len(service.store.schedules()) >= 50:
            raise HTTPException(409, "Schedule limit reached (50).")
        if body.action == "create":
            sp = body.spec
            service.check_create(body.vm, sp.cpus, sp.memory_gib, sp.disk_gib, sp.kind, sp.engine, sp.distro,
                                 desktop=sp.desktop, hostname=sp.hostname)
        sid = uuid.uuid4().hex[:10]
        sched = body.model_dump(exclude_none=True)
        sched.update(id=sid, enabled=True, created=time.time())
        service.store.put_schedule(sid, sched)
        return sched

    @app.delete("/v1/schedules/{sid}", dependencies=A)
    def delete_schedule(sid: str):
        if not service.store.delete_schedule(sid):
            raise HTTPException(404, "No such schedule.")
        return {"ok": True}

    return app
