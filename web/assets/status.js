/* Server status sidebar (docs/monitoring-sidebar.md, design D15). Logged-in users only: the
   values come from /server-status.json, which Caddy serves only after login (server-status/).
   Needs common.js (authReady). Wide windows: beside the tiles. Narrow ones: a drawer opened by
   the "Server status" button, whose dot shows the worst level. */

const STATUS_URL = "/server-status.json";
const STATUS_EVERY_MS = 5000;        // D7: while the tab is visible
const STALE_AFTER_S = 30;            // D7: older data greys out

// Icon paths (24×24, stroked), from the mock-up.
const circle = (x, y, r) => `M${x - r} ${y}a${r} ${r} 0 1 0 ${2 * r} 0a${r} ${r} 0 1 0 ${-2 * r} 0`;
const ICONS = {
  clock: circle(12, 12, 9) + "M12 7v5l3 2",
  power: "M12 3v8M6.3 6.6a8 8 0 1 0 11.4 0",
  restart: "M4 4v5h5M4.6 15a8 8 0 1 0 1.9-8.3L4 9",
  archive: "M3 4h18v4H3zM5 8v12h14V8M10 12h4",
  shield: "M12 3l8 3v6c0 5-3.5 8-8 9-4.5-1-8-4-8-9V6zM9 12l2 2 4-4",
  box: "M12 3l8 4.5v9L12 21l-8-4.5v-9zM4 7.5l8 4.5 8-4.5M12 12v9",
  bolt: "M13 2L4 14h7l-1 8 9-12h-7z",
  cpu: "M7 7h10v10H7zM10 10h4v4h-4zM9 3v4M15 3v4M9 17v4M15 17v4M3 9h4M3 15h4M17 9h4M17 15h4",
  gpu: "M2 7h20v10H2zM5 17v3M9 17v3" + circle(15, 12, 3) + "M6 10h3M6 14h3",
  ssd: "M3 6h18v12H3zM7 10h6v4H7zM16 10h2M16 14h2",
  hdd: "M4 4h16v16H4z" + circle(12, 11, 4.5) + "M12 11l3.5 5.5",
  temp: "M14 14.8V5a2 2 0 0 0-4 0v9.8a4 4 0 1 0 4 0z",
  gauge: "M4 17a8 8 0 1 1 16 0M12 17l4-5",
  read: "M12 3v12M7 10l5 5 5-5M4 20h16",
  write: "M12 21V9M7 14l5-5 5 5M4 4h16",
  fan: circle(12, 12, 1.5) + "M12 10.5C11 7 11.5 3.5 14.5 4c2.5.5 1.5 4-1 6.5M13.5 12c3.5-1 7-.5 6.5 2.5-.5 2.5-4 1.5-6.5-1M12 13.5c1 3.5.5 7-2.5 6.5-2.5-.5-1.5-4 1-6.5M10.5 12c-3.5 1-7 .5-6.5-2.5.5-2.5 4-1.5 6.5 1",
  ram: "M3 7h18v8H3zM7 15v3M11 15v3M15 15v3M7 10h2v2H7zM11 10h2v2h-2zM15 10h2v2h-2z",
  swap: "M4 8h14M14 4l4 4-4 4M20 16H6M10 12l-4 4 4 4",
  globe: circle(12, 12, 9) + "M3 12h18M12 3c3 3.5 3 14.5 0 18M12 3c-3 3.5-3 14.5 0 18",
  lock: "M5 11h14v10H5zM8 11V7a4 4 0 0 1 8 0v4",
  drive: "M3 12h18M5 6h14l2 6v6H3v-6zM7 15.5h.01",
  moon: "M20 14.5A8 8 0 0 1 9.5 4a8 8 0 1 0 10.5 10.5z",
};

authReady.then(auth => { if (auth.loggedIn) startStatus(); });

function startStatus() {
  const root = document.getElementById("status");      // <aside id="status" hidden> in index.html
  if (!root) return;
  root.hidden = false;
  setupDrawer(root);
  setupDetails(root);

  // Same rhythm as the app checks: a hidden tab fetches nothing, a tab shown again fetches at once.
  let timer = null, running = false, last = null;
  const run = async () => {
    clearTimeout(timer);
    if (running) return;
    running = true;
    last = (await fetchStatus()) || last;
    render(root, last, Date.now() / 1000);
    running = false;
    if (!document.hidden) timer = setTimeout(run, STATUS_EVERY_MS);
  };
  document.addEventListener("visibilitychange", () => {
    if (document.hidden) clearTimeout(timer);
    else run();
  });
  run();
}

// The JSON, or null (not logged in any more, server-status stopped, network).
async function fetchStatus() {
  const ctrl = new AbortController();
  const t = setTimeout(() => ctrl.abort(), 4000);
  try {
    const r = await fetch(STATUS_URL, { cache: "no-store", signal: ctrl.signal });
    if (!r.ok) return null;
    return await r.json();
  } catch {
    return null;
  } finally { clearTimeout(t); }
}

// --- rendering (TODO) ---------------------------------------------------------------------------

function render(root, data, now) {
  const stale = !data || now - data.updated > STALE_AFTER_S;
  root.classList.toggle("stale", stale);
  // TODO: header (updated / stale since), problem count, then the blocks below.
}

function renderFacts(data) {}       // TODO: running time, last shutdown, restart, backup, disk health, containers
function renderPower(data) {}       // TODO: now W, today / month / year kWh
function renderHardware(data) {}    // TODO: CPU, GPU, disks × temperature, load, read, write
function renderFans(data) {}        // TODO: rpm and A/M per fan
function renderMemory(data) {}      // TODO: RAM and swap, one line
function renderNetwork(data) {}     // TODO: Total and Tailscale, one line
function renderFree(data) {}        // TODO: free % per file system

// --- details: hover on desktop, tap on touch screens (TODO) -------------------------------------

function setupDetails(root) {}      // TODO: one popover; each value carries its text in data-details

// --- drawer on narrow screens (TODO) ------------------------------------------------------------

function setupDrawer(root) {}       // TODO: "Server status" button with the worst-level dot, drawer, Escape / tap outside closes

// --- formatting ---------------------------------------------------------------------------------

function fmtDuration(s) {
  const d = Math.floor(s / 86400), h = Math.floor(s % 86400 / 3600), m = Math.floor(s % 3600 / 60);
  return d ? `${d} d ${h} h` : h ? `${h} h ${m} min` : `${m} min`;
}

// 0.0–9.9 with one decimal, whole numbers from 10.
function fmtRate(v) {
  return v == null ? "–" : v < 10 ? v.toFixed(1) : String(Math.round(v));
}

function fmtClock(epoch) {
  return new Date(epoch * 1000).toLocaleTimeString(undefined, { hour: "2-digit", minute: "2-digit" });
}

function svgIcon(name, size = 15) {
  const ns = "http://www.w3.org/2000/svg";
  const svg = document.createElementNS(ns, "svg");
  for (const [k, v] of Object.entries({ width: size, height: size, viewBox: "0 0 24 24", fill: "none",
    stroke: "currentColor", "stroke-width": 1.8, "stroke-linecap": "round", "stroke-linejoin": "round",
    "aria-hidden": "true" })) svg.setAttribute(k, v);
  const path = document.createElementNS(ns, "path");
  path.setAttribute("d", ICONS[name]);
  svg.append(path);
  return svg;
}
