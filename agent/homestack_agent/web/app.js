// Homestack web dashboard. No frameworks, no build step, and never innerHTML with server data:
// everything from the API goes in as text nodes. Only reachable through the SSH tunnel.
"use strict";

const $ = (id) => document.getElementById(id);
const SVG = "http://www.w3.org/2000/svg";
let token = sessionStorage.getItem("hs_token") || "";
let timer = null;
let limits = null;
let failures = 0;

// The Mac app opens this page with #token=... (fragments never reach the server).
if (location.hash.startsWith("#token=")) {
  token = decodeURIComponent(location.hash.slice(7));
  sessionStorage.setItem("hs_token", token);
  history.replaceState(null, "", location.pathname);
}

// ---- helpers ------------------------------------------------------------------------------
async function api(method, path, body) {
  const res = await fetch("/v1" + path, {
    method,
    headers: { Authorization: "Bearer " + token, ...(body ? { "Content-Type": "application/json" } : {}) },
    body: body ? JSON.stringify(body) : undefined,
  });
  const data = await res.json().catch(() => ({}));
  if (res.status === 401) { lock(); throw new Error("That token didn't work."); }
  if (!res.ok) {
    const d = data.detail;
    throw new Error(Array.isArray(d) ? d.map((x) => x.msg).join("; ") : d || "Error " + res.status);
  }
  return data;
}

function el(tag, text, cls) {
  const e = document.createElement(tag);
  if (text !== undefined && text !== null) e.textContent = String(text);
  if (cls) e.className = cls;
  return e;
}

function button(label, onClick, cls = "small") {
  const b = el("button", label, cls);
  b.type = "button";
  b.addEventListener("click", onClick);
  return b;
}

let toastTimer = null;
function toast(text, isError = false) {
  const t = $("toast");
  t.textContent = text;
  t.className = "toast" + (isError ? " error" : "");
  t.hidden = false;
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => { t.hidden = true; }, isError ? 7000 : 3500);
}

async function act(promise, done) {
  try {
    await promise;
    if (done) toast(done);
  } catch (e) {
    toast(e.message, true);
  }
  refresh();
}

const gb = (x) => (x == null ? "–" : `${Math.round(x * 10) / 10} GB`);
const safeColor = (c) => (/^#[0-9a-fA-F]{6}$/.test(c || "") ? c : "#8e8e93");

function ago(ts) {
  if (!ts) return "";
  const s = Math.max(0, Date.now() / 1000 - ts);
  if (s < 60) return "just now";
  if (s < 3600) return `${Math.floor(s / 60)} min ago`;
  if (s < 86400) return `${Math.floor(s / 3600)} h ago`;
  return new Date(ts * 1000).toLocaleDateString();
}

function minutes(ts) {
  const m = Math.floor(Math.max(0, Date.now() / 1000 - ts) / 60);
  return m >= 1 ? `${m} min` : "";
}

/** CPU history as a small SVG area chart (0–100%). */
function sparkline(values) {
  const svg = document.createElementNS(SVG, "svg");
  svg.setAttribute("class", "spark");
  svg.setAttribute("viewBox", "0 0 100 30");
  svg.setAttribute("preserveAspectRatio", "none");
  const v = values.slice(-40);
  if (v.length < 2) return svg;
  const pts = v.map((y, i) => [(i / (v.length - 1)) * 100, 29 - Math.min(100, Math.max(0, y)) * 0.28]);
  const line = pts.map(([x, y], i) => `${i ? "L" : "M"}${x.toFixed(1)},${y.toFixed(1)}`).join(" ");
  const area = document.createElementNS(SVG, "path");
  area.setAttribute("class", "area");
  area.setAttribute("d", `${line} L100,30 L0,30 Z`);
  const path = document.createElementNS(SVG, "path");
  path.setAttribute("class", "line");
  path.setAttribute("d", line);
  svg.append(area, path);
  return svg;
}

const distroOf = (id) => (limits?.distros || []).find((d) => d.id === id);
const DOING = { create: "Creating", start: "Starting", stop: "Stopping", delete: "Deleting", snapshot: "Snapshotting",
                restore: "Restoring", update: "Updating", import: "Importing", clone: "Cloning", export: "Exporting",
                hostname: "Renaming", exec: "Running a command" };
const doing = (action) => `${DOING[action] || action}…`;

// ---- rendering --------------------------------------------------------------------------
function renderStats(host) {
  $("s-running").textContent = `${host.running} of ${host.vms}`;
  const budget = limits?.total_memory_gib;
  $("s-mem").textContent = budget ? `${gb(host.running_memory_gib)} of ${gb(budget)}` : gb(host.running_memory_gib);
  const pct = budget ? Math.min(100, (host.running_memory_gib / budget) * 100) : 0;
  $("s-mem-bar").style.width = pct + "%";
  $("s-mem-wrap").classList.toggle("warn", pct > 85);
  $("s-disk").textContent = gb(host.free_disk_gib);
  $("s-snap").textContent = gb((host.snapshots_gib || 0) + (host.exports_gib || 0));
  if (limits?.host_memory_gib) {
    $("subtitle").textContent = `VMs on your Mac · ${Math.round(limits.host_memory_gib)} GB, ${limits.host_cpus} cores`;
  }
}

function vmCard(vm, job) {
  const card = el("article", undefined, "vm");
  const d = distroOf(vm.distro);

  const head = el("div", undefined, "vm-head");
  const badge = el("div", d?.badge || "L", "badge");
  badge.style.background = safeColor(d?.color);
  const title = el("div", undefined, "vm-title");
  title.append(el("div", vm.name, "name"));
  const style = (limits?.desktop_styles || []).find((x) => x.id === vm.desktop_style)?.name || vm.desktop_style;
  const parts = [d?.name || "Linux", vm.kind === "desktop" ? (style ? `${style} desktop` : "desktop") : "server",
                 vm.engine === "qemu" ? "QEMU" : null, vm.hostname].filter(Boolean);
  title.append(el("div", parts.join(" · "), "sub"));
  const running = vm.status === "Running";
  const pill = job ? el("span", doing(job.action), "pill busy")
                   : el("span", vm.status, "pill" + (running ? " running" : ""));
  head.append(badge, title, pill);
  card.append(head);

  if (job) {
    const bits = [job.step, minutes(job.created)].filter(Boolean);
    if (bits.length) card.append(el("div", bits.join(" · "), "step"));
  }

  if (running) {
    const meters = el("div", undefined, "meters");
    const cpu = el("div", undefined, "meter");
    const cpuLabel = el("div", undefined, "label");
    cpuLabel.append(el("span", "CPU"), el("span", vm.usage ? `${vm.usage.cpu_pct ?? 0}%` : "–"));
    cpu.append(cpuLabel, sparkline(vm.usage ? vm.usage.history || [] : []));
    const mem = el("div", undefined, "meter");
    const memLabel = el("div", undefined, "label");
    const used = vm.usage ? vm.usage.mem_used_gib : null;
    memLabel.append(el("span", "Memory"), el("span", used != null ? `${gb(used)} of ${gb(vm.memory_gib)}` : gb(vm.memory_gib)));
    const bar = el("span", undefined, "bar");
    const fill = el("span");
    fill.style.width = used != null && vm.memory_gib ? Math.min(100, (used / vm.memory_gib) * 100) + "%" : "0";
    bar.append(fill);
    mem.append(memLabel, bar);
    meters.append(cpu, mem);
    card.append(meters);
  }
  card.append(el("div", `${vm.cpus} CPU · ${gb(vm.memory_gib)} memory · ${vm.disk_gib} GB disk`
    + (vm.keep_awake ? " · kept awake" : ""), "specs"));

  const actions = el("div", undefined, "vm-actions");
  if (!job) {
    if (running) {
      actions.append(button("Stop", () => act(api("POST", `/vms/${vm.name}/stop`), `Stopping ${vm.name}`)));
      actions.append(button("Snapshot", () => {
        const label = prompt(`Name this snapshot of ${vm.name}:`, "Before changes");
        if (label !== null) act(api("POST", `/vms/${vm.name}/snapshots`, { label: label || "Snapshot" }), "Taking a snapshot");
      }));
      actions.append(button("Install updates", () => act(api("POST", `/vms/${vm.name}/update`), `Updating ${vm.name}`)));
    } else {
      actions.append(button("Start", () => act(api("POST", `/vms/${vm.name}/start`), `Starting ${vm.name}`), "small primary"));
    }
    actions.append(el("span", undefined, "spacer"));
    actions.append(button(vm.keep_awake ? "Allow auto-stop" : "Keep awake", () =>
      act(api("PUT", `/vms/${vm.name}/keep-awake`, { keep_awake: !vm.keep_awake }))));
    actions.append(button("Delete", () => {
      if (confirm(`Delete ${vm.name}? Its disk and snapshots are removed for good.`)) {
        act(api("DELETE", `/vms/${vm.name}`), `Deleting ${vm.name}`);
      }
    }, "small danger"));
  }
  card.append(actions);
  return card;
}

/** A VM that's being made but doesn't exist yet (downloading an image, unpacking a disk). */
function upcomingCard(job) {
  const card = el("article", undefined, "vm");
  const head = el("div", undefined, "vm-head");
  head.append(el("div", "…", "badge"));
  const title = el("div", undefined, "vm-title");
  title.append(el("div", job.vm, "name"), el("div", job.action === "import" ? "Importing" : "Creating", "sub"));
  head.append(title, el("span", doing(job.action), "pill busy"));
  card.append(head);
  const bits = [job.step || (job.state === "queued" ? "Waiting to start" : "Getting ready"), minutes(job.created)].filter(Boolean);
  card.append(el("div", bits.join(" · "), "step"));
  const m = /(\d{1,3})%/.exec(job.step || "");
  if (m) {
    const bar = el("span", undefined, "bar");
    const fill = el("span");
    fill.style.width = Math.min(100, Number(m[1])) + "%";
    bar.append(fill);
    card.append(bar);
  }
  return card;
}

function renderJobs(jobs) {
  const list = $("jobs");
  list.replaceChildren();
  const recent = jobs.slice().sort((a, b) => (b.created || 0) - (a.created || 0)).slice(0, 12);
  $("jobs-empty").hidden = recent.length > 0;
  for (const j of recent) {
    const li = el("li");
    li.append(el("span", ago(j.finished || j.created), "when"));
    const what = el("span", undefined, "what");
    what.append(document.createTextNode(`${j.action} ${j.vm || "all VMs"}`));
    if (j.state === "failed" && j.error) what.append(el("span", j.error, "err"));
    li.append(what);
    const cls = j.state === "failed" ? "pill failed" : j.state === "done" ? "pill running" : "pill busy";
    li.append(el("span", j.state === "done" ? "done" : j.state, cls));
    list.append(li);
  }
}

const DAYS = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"];
function whenText(w) {
  if (!w) return "";
  if (w.type === "once") return w.at ? new Date(w.at).toLocaleString([], { dateStyle: "medium", timeStyle: "short" }) : "once";
  const days = w.days && w.days.length && w.days.length < 7 ? w.days.map((d) => DAYS[d] || "").join(" ") : "Daily";
  return `${days} ${w.time || ""}`.trim();
}

function renderSchedules(schedules) {
  $("schedules-section").hidden = !schedules.length;
  const list = $("schedules");
  list.replaceChildren();
  for (const s of schedules) {
    const li = el("li");
    li.append(el("span", whenText(s.when), "when"));
    li.append(el("span", `${s.label || s.action} · ${s.vm === "all" ? "all VMs" : s.vm}`, "what"));
    if (s.enabled === false) li.append(el("span", "paused", "pill"));
    list.append(li);
  }
}

// ---- refresh loop -------------------------------------------------------------------------
async function refresh() {
  clearTimeout(timer);
  if (document.hidden || !token) return;  // paused while the tab is in the background
  let busy = false;
  try {
    const [{ vms }, host, { jobs }, sched] = await Promise.all([
      api("GET", "/vms"), api("GET", "/host"), api("GET", "/jobs"),
      api("GET", "/schedules").catch(() => ({ schedules: [] })),
    ]);
    failures = 0;
    $("live").classList.remove("off");
    $("live-text").textContent = "Live";
    const active = jobs.filter((j) => j.state === "queued" || j.state === "running");
    busy = active.length > 0;
    const byVm = new Map(active.map((j) => [j.vm, j]));
    renderStats(host);
    const box = $("vms");
    box.replaceChildren();
    const names = new Set(vms.map((v) => v.name));
    for (const j of active) {
      if (!names.has(j.vm) && (j.action === "create" || j.action === "import")) box.append(upcomingCard(j));
    }
    for (const vm of vms) box.append(vmCard(vm, byVm.get(vm.name)));
    $("empty").hidden = box.childElementCount > 0;
    renderJobs(jobs);
    renderSchedules(sched.schedules || []);
  } catch (e) {
    failures += 1;
    $("live").classList.add("off");
    $("live-text").textContent = "Reconnecting…";
    if (failures === 1) toast(e.message, true);
  }
  const wait = failures ? Math.min(30000, 2000 * 2 ** failures) : busy ? 2000 : 8000;
  timer = setTimeout(refresh, wait);
}

document.addEventListener("visibilitychange", () => { if (!document.hidden) refresh(); });

// ---- New VM -------------------------------------------------------------------------------
function fillCreateForm() {
  if (!limits) return;
  const distro = $("distro");
  distro.replaceChildren();
  for (const d of limits.distros || []) {
    const o = el("option", d.name);
    o.value = d.id;
    distro.append(o);
  }
  const engine = $("engine");
  engine.replaceChildren();
  for (const e of limits.engines || []) {
    const o = el("option", e === "vz" ? "Apple Virtualization (fast)" : "QEMU (shows its own screen)");
    o.value = e;
    if (e === limits.default_engine) o.selected = true;
    engine.append(o);
  }
  const styles = $("desktop-style");
  styles.replaceChildren();
  for (const s of limits.desktop_styles || []) {
    const o = el("option", `${s.name}${s.min_memory_gib > 2 ? ` (${s.min_memory_gib} GB+)` : ""}`);
    o.value = s.id;
    styles.append(o);
  }
  const f = $("create");
  f.cpus.max = limits.max_cpus;
  f.memory_gib.max = limits.max_memory_gib;
  f.disk_gib.max = limits.max_disk_gib;
  $("create-hint").textContent =
    `Up to ${limits.max_cpus} CPUs, ${gb(limits.max_memory_gib)} memory and ${limits.max_disk_gib} GB disk per VM on this Mac.`;
  updateKind();
}

function updateKind() {
  const f = $("create");
  const d = distroOf(f.distro.value);
  const allowed = limits?.desktops !== false && d?.desktop !== false;
  const label = $("kind-desktop-label");
  label.classList.toggle("disabled", !allowed);
  label.querySelector("input").disabled = !allowed;
  if (!allowed && f.kind.value === "desktop") f.kind.value = "server";
  const note = $("desktop-note");
  note.hidden = allowed;
  note.textContent = limits?.desktops === false
    ? "Desktops need a Mac with 16 GB+ memory and 8+ cores."
    : `${d?.name || "This distro"} has no desktop option.`;
  const desktop = f.kind.value === "desktop";
  $("style-row").hidden = !desktop || !(limits?.desktop_styles || []).length;
  if (desktop && Number(f.memory_gib.value) < 2) f.memory_gib.value = 2;
}

function openCreate() {
  if (!limits) { toast("Still loading. Try again in a second.", true); return; }
  $("create").reset();
  fillCreateForm();
  for (const b of document.querySelectorAll(".sizes button")) b.classList.toggle("on", b.dataset.size === "2,2,20");
  $("create-dialog").showModal();
  $("create").name.focus();
}

for (const b of document.querySelectorAll(".sizes button")) {
  b.addEventListener("click", () => {
    const [c, m, dsk] = b.dataset.size.split(",").map(Number);
    const f = $("create");
    f.cpus.value = Math.min(c, limits?.max_cpus || c);
    f.memory_gib.value = Math.min(m, limits?.max_memory_gib || m);
    f.disk_gib.value = dsk;
    for (const o of document.querySelectorAll(".sizes button")) o.classList.toggle("on", o === b);
  });
}

$("create").addEventListener("change", (ev) => { if (ev.target.name === "distro" || ev.target.name === "kind") updateKind(); });
$("create-cancel").addEventListener("click", () => $("create-dialog").close());
$("new-vm").addEventListener("click", openCreate);
$("new-vm-2").addEventListener("click", openCreate);

$("create").addEventListener("submit", (ev) => {
  ev.preventDefault();
  const f = new FormData(ev.target);
  const body = {
    name: f.get("name"), distro: f.get("distro"), kind: f.get("kind"), engine: f.get("engine"),
    cpus: Number(f.get("cpus")), memory_gib: Number(f.get("memory_gib")), disk_gib: Number(f.get("disk_gib")),
    shared_network: f.get("shared_network") === "on",
  };
  if (body.kind === "desktop" && f.get("desktop")) body.desktop = f.get("desktop");
  const host = String(f.get("hostname") || "").trim().toLowerCase();
  if (host) body.hostname = host;
  $("create-go").disabled = true;
  api("POST", "/vms", body)
    .then(() => { $("create-dialog").close(); toast(`Creating ${body.name}. Progress shows on its card.`); refresh(); })
    .catch((e) => toast(e.message, true))
    .finally(() => { $("create-go").disabled = false; });
});

$("update-all").addEventListener("click", () => {
  if (confirm("Install updates on every running VM? They restart only if an update needs it.")) {
    act(api("POST", "/update-all"), "Installing updates on running VMs");
  }
});

// ---- unlock / lock ------------------------------------------------------------------------
async function start() {
  const unlocked = Boolean(token);
  $("login").hidden = unlocked;
  $("main").hidden = !unlocked;
  $("logout").hidden = !unlocked;
  $("live").hidden = !unlocked;
  if (!unlocked) { $("token").focus(); return; }
  try {
    limits = await api("GET", "/limits");
  } catch (e) {
    toast(e.message, true);
  }
  refresh();
}

function lock() {
  token = "";
  limits = null;
  sessionStorage.removeItem("hs_token");
  clearTimeout(timer);
  start();
}

$("login-form").addEventListener("submit", (ev) => {
  ev.preventDefault();
  token = $("token").value.trim();
  sessionStorage.setItem("hs_token", token);
  $("token").value = "";
  start();
});
$("logout").addEventListener("click", lock);

start();
