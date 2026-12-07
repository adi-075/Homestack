// Homestack web dashboard. No frameworks, no innerHTML with server data.
"use strict";

const $ = (id) => document.getElementById(id);
let token = sessionStorage.getItem("hs_token") || "";
let timer = null;

// The Mac app opens this page with #token=... (fragments never reach the server).
if (location.hash.startsWith("#token=")) {
  token = decodeURIComponent(location.hash.slice(7));
  sessionStorage.setItem("hs_token", token);
  history.replaceState(null, "", location.pathname);
}

async function api(method, path, body) {
  const res = await fetch("/v1" + path, {
    method,
    headers: { Authorization: "Bearer " + token, ...(body ? { "Content-Type": "application/json" } : {}) },
    body: body ? JSON.stringify(body) : undefined,
  });
  const data = await res.json().catch(() => ({}));
  if (res.status === 401) { logout(); throw new Error("Token rejected."); }
  if (!res.ok) {
    const d = data.detail;
    throw new Error(Array.isArray(d) ? d.map((x) => x.msg).join("; ") : d || "Error " + res.status);
  }
  return data;
}

function el(tag, text, cls) {
  const e = document.createElement(tag);
  if (text !== undefined) e.textContent = text;
  if (cls) e.className = cls;
  return e;
}

const BARS = "▁▂▃▄▅▆▇█";
function sparkline(values) {
  return values.slice(-24).map((v) => BARS[Math.min(7, Math.floor((v / 100) * 8))]).join("");
}

function button(label, onClick, cls) {
  const b = el("button", label, cls);
  b.addEventListener("click", onClick);
  return b;
}

async function act(promise) {
  $("msg").textContent = "";
  try { await promise; } catch (e) { $("msg").textContent = e.message; }
  refresh();
}

async function refresh() {
  try {
    const [{ vms }, host, { jobs }] = await Promise.all([api("GET", "/vms"), api("GET", "/host"), api("GET", "/jobs")]);
    const busy = new Map(jobs.filter((j) => j.state === "queued" || j.state === "running").map((j) => [j.vm, j.action]));
    $("host").textContent =
      `${host.running}/${host.vms} running · ${host.running_memory_gib} GB RAM in use · ${host.free_disk_gib} GB free`;
    const tbody = $("vms");
    tbody.replaceChildren();
    $("empty").hidden = vms.length > 0;
    for (const vm of vms) {
      const tr = document.createElement("tr");
      tr.append(el("td", vm.name));
      const st = el("td");
      const job = busy.get(vm.name);
      st.append(el("span", job ? job + "…" : vm.status, "pill " + (job ? "busy" : vm.status)));
      tr.append(st);
      tr.append(el("td", `${vm.kind} · ${vm.engine === "vz" ? "Apple VZ" : "QEMU"}`));
      tr.append(el("td", `${vm.cpus} CPU · ${vm.memory_gib} GB · ${vm.disk_gib} GB`));
      const cpu = el("td");
      if (vm.usage && vm.usage.history.length) {
        cpu.append(el("span", sparkline(vm.usage.history), "spark"));
        cpu.append(el("span", ` ${vm.usage.cpu_pct ?? 0}%`, "muted"));
      } else {
        cpu.append(el("span", "–", "muted"));
      }
      tr.append(cpu);
      const actions = el("td", undefined, "actions");
      if (!job) {
        if (vm.status === "Running") actions.append(button("Stop", () => act(api("POST", `/vms/${vm.name}/stop`))));
        else actions.append(button("Start", () => act(api("POST", `/vms/${vm.name}/start`))));
        actions.append(button("Delete", () => {
          if (confirm(`Delete ${vm.name}? Its disk is removed for good.`)) act(api("DELETE", `/vms/${vm.name}`));
        }));
      }
      tr.append(actions);
      tbody.append(tr);
    }
    clearTimeout(timer);
    timer = setTimeout(refresh, busy.size ? 2000 : 10000);
  } catch (e) {
    $("msg").textContent = e.message;
  }
}

async function start() {
  if (!token) { $("login").hidden = false; $("main").hidden = true; $("logout").hidden = true; return; }
  $("login").hidden = true; $("main").hidden = false; $("logout").hidden = false;
  try {
    const lim = await api("GET", "/limits");
    const sel = $("engine");
    sel.replaceChildren();
    for (const e of lim.engines) {
      const o = el("option", e === "vz" ? "Apple Virtualization (fast)" : "QEMU");
      o.value = e;
      if (e === lim.default_engine) o.selected = true;
      sel.append(o);
    }
  } catch (e) { $("msg").textContent = e.message; }
  refresh();
}

function logout() {
  token = "";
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

$("logout").addEventListener("click", logout);

$("create").addEventListener("submit", (ev) => {
  ev.preventDefault();
  const f = new FormData(ev.target);
  act(api("POST", "/vms", {
    name: f.get("name"), kind: f.get("kind"), engine: f.get("engine"),
    cpus: Number(f.get("cpus")), memory_gib: Number(f.get("memory_gib")), disk_gib: Number(f.get("disk_gib")),
  }).then(() => ev.target.reset()));
});

start();
