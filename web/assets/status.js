/* Server status sidebar (docs/monitoring-sidebar.md, design D15). Logged-in users only: the
   values come from /server-status.json, which Caddy serves only after login (server-status/).
   Needs common.js (authReady). Wide windows: beside the tiles. Narrow ones: a drawer opened by
   the "Server status" button, whose dot shows the worst level.

   What the page guarantees (the browser tests rely on it; the look is free):
   - Guests: #status stays hidden and there is no #status-button.
   - #status gets class "stale" when the data is older than STALE_AFTER_S or can't be fetched; it
     then shows when it was last updated (element .updated), or that there is no data yet.
   - .count (in #status): the number of problems (crit) and warnings, hidden when both are 0.
   - Every value shown has data-key (below) and data-details: its full description in words,
     plus the reason for its colour when it has one. A value at a level has class "warn" or
     "crit" (shown by colour alone, D17).
       system.uptime  system.shutdown  system.reboot  backup  disk_health  containers
       power.now  power.today  power.month  power.year
       hw.<id>.temp  (all rows)    hw.<id>.load  (cpu, gpu)    hw.<id>.read  hw.<id>.write  (disks)
       fan.<n>  memory.ram  memory.swap  net.<label>  fs.<path>
     (<id>, <n>, <label>, <path> as in the JSON: hw.cpu.temp, fan.2, net.Total, fs./var)
   - #status-details (role="tooltip"): one popover with the data-details text of the value under
     the mouse (devices with hover) or the value last tapped (touch); hidden otherwise. Tapping
     elsewhere or Escape hides it.
   - Windows 1100 px and wider: the sidebar sits beside the tiles; #status-button isn't shown.
     Narrower: #status-button (in the page header, beside the log-in button) with a .dot whose
     class is the worst level ("ok", "warn", "crit"; "stale" when stale). It opens the drawer:
     #status gets class "open" and the button aria-expanded="true". #status-close, Escape or a
     tap outside the drawer closes it. */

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

// --- thresholds, for the wording of reasons only -------------------------------------------------
// Mirrors the "Colour levels" of server-status.env.example. The colour of a value always comes from
// the "level" in the JSON; these numbers only put the reason into words, so after changing the
// settings of the collector, change them here too.
const LEVELS = {
  temp: { cpu: [75, 85], gpu: [75, 85], ssd: [60, 70], hdd: [50, 55] },   // °C: warning, critical
  cpuLoad: { warn: 90, afterMin: 1 },                                      // %, for over 1 min
  ram: [85, 95], swap: [50, 75],                                           // % used
  free: [25, 10],                                                          // % free: below
  backupH: [26, 50], diskHealthH: 26, uncleanDays: 7,
};

// --- tiny DOM helpers ---------------------------------------------------------------------------

function el(tag, cls, text) {
  const e = document.createElement(tag);
  if (cls) e.className = cls;
  if (text != null) e.textContent = text;
  return e;
}

// A value with details: data-key, data-details, focusable, and the level class.
function val(key, text, details, level, opts = {}) {
  const e = el("span", "v");
  e.dataset.key = key;
  e.dataset.details = details;
  e.tabIndex = 0;
  if (level === "warn" || level === "crit") e.classList.add(level);
  if (opts.asleep) {
    const m = svgIcon("moon", 13);
    m.setAttribute("role", "img");
    m.setAttribute("aria-label", "Asleep");
    m.removeAttribute("aria-hidden");
    e.append(m);
  } else {
    e.append(text);
    if (opts.unit) e.append(el("span", "unit", opts.unit));
  }
  if (opts.badge) e.append(opts.badge);
  return e;
}

function icon(name, size, cls) {
  const s = svgIcon(name, size);
  s.classList.add(cls || "ico");
  return s;
}

function lead(name) {   // icon cell at the start of a labelled line
  const c = el("span", "lead");
  c.append(svgIcon(name));
  return c;
}

function block(cls) { return el("div", "block " + cls); }

// --- words for details --------------------------------------------------------------------------

const num = v => v == null ? "–" : String(v);
const pct = v => v == null ? "–" : v + "%";

function fmtBytes(b) {
  if (b == null) return "–";
  if (b >= 1e12) return (b / 1e12).toFixed(1) + " TB";
  if (b >= 1e9) return (b / 1e9).toFixed(1) + " GB";
  if (b >= 1e6) return Math.round(b / 1e6) + " MB";
  return Math.round(b / 1e3) + " kB";
}

function fmtClockSec(epoch) {
  return new Date(epoch * 1000).toLocaleTimeString(undefined, { hour: "2-digit", minute: "2-digit", second: "2-digit" });
}

// "today 04:10", "yesterday 04:10", "11 Dec 20:02"
function fmtWhen(epoch, now) {
  const d = new Date(epoch * 1000), t = new Date(now * 1000);
  const day = x => new Date(x.getFullYear(), x.getMonth(), x.getDate()).getTime();
  const diff = Math.round((day(t) - day(d)) / 86400000);
  if (diff === 0) return "today " + fmtClock(epoch);
  if (diff === 1) return "yesterday " + fmtClock(epoch);
  return d.getDate() + " " + d.toLocaleString(undefined, { month: "short" }) + " " + fmtClock(epoch);
}

// Short age: the time of day when it was today, else hours or days ago.
function fmtAgo(epoch, now) {
  const d = new Date(epoch * 1000), t = new Date(now * 1000);
  if (d.toDateString() === t.toDateString()) return fmtClock(epoch);
  const h = (now - epoch) / 3600;
  return h < 72 ? Math.max(1, Math.round(h)) + " h ago" : Math.floor(h / 24) + " d ago";
}

function fmtShort(s) {
  return s < 60 ? "less than a minute" : fmtDuration(s);
}

// " Warning from 75 °C." / " Critical from 85 °C." (empty for ok)
function reach(level, warn, crit, unit) {
  if (level === "warn") return ` Warning from ${warn}${unit}.`;
  if (level === "crit") return ` Critical from ${crit}${unit}.`;
  return "";
}

// --- rendering ----------------------------------------------------------------------------------

function render(root, data, now) {
  const stale = !data || now - data.updated > STALE_AFTER_S;
  root.classList.toggle("stale", stale);
  const upd = root.querySelector(".updated");
  if (!data) {
    upd.textContent = "No data yet";
    upd.title = "The server status could not be fetched";
  } else if (stale) {
    upd.textContent = "Stale since " + fmtClock(data.updated);
    upd.title = "No new data since " + fmtClockSec(data.updated);
  } else {
    upd.textContent = fmtClock(data.updated);
    upd.title = "Updated " + fmtClockSec(data.updated);
  }

  const old = root.querySelector(".values");
  const focusKey = root.contains(document.activeElement) ? document.activeElement.dataset.key : null;
  const values = el("div", "values");
  if (data) {
    values.append(renderFacts(data, now), renderPower(data), renderHardware(data), renderFans(data),
      renderMemory(data), renderNetwork(data), renderFree(data));
  } else {
    values.append(el("p", "nodata", "No data yet."));
  }
  old.replaceWith(values);
  if (focusKey) {
    const again = findByKey(root, focusKey);
    if (again) again.focus({ preventScroll: true });
  }
  detailsRefresh(root);

  const crit = values.querySelectorAll(".crit").length, warn = values.querySelectorAll(".warn").length;
  const count = root.querySelector(".count");
  count.hidden = !(crit || warn);
  count.dataset.level = crit ? "crit" : "warn";
  const parts = [];
  if (crit) parts.push(crit + (crit === 1 ? " problem" : " problems"));
  if (warn) parts.push(warn + (warn === 1 ? " warning" : " warnings"));
  count.querySelector("b").textContent = parts.join(", ");

  const dot = document.querySelector("#status-button .dot");
  if (dot) {
    const level = stale ? "stale" : crit ? "crit" : warn ? "warn" : "ok";
    dot.className = "dot " + level;
    dot.setAttribute("aria-label", stale ? "No current data" : { ok: "All fine", warn: "Warnings", crit: "Problems" }[level]);
  }
}

function findByKey(root, key) {
  for (const e of root.querySelectorAll("[data-key]")) if (e.dataset.key === key) return e;
  return null;
}

function renderFacts(data, now) {
  const b = block("facts");
  const fact = (name, v) => { const c = el("span", "fact"); c.append(svgIcon(name), v); b.append(c); };
  const sys = data.system || {};

  // Running time
  const up = sys.uptime_s;
  fact("clock", val("system.uptime", up == null ? "–" : fmtDuration(up),
    up == null ? "Running time: not known yet." :
      `Running for ${fmtDuration(up)}, since ${fmtWhen(data.updated - up, now)}.`));

  // Last shutdown
  const sh = sys.shutdown;
  if (!sh) {
    fact("power", val("system.shutdown", "–", "Last shutdown: not known."));
  } else {
    const when = sh.at ? ", " + fmtWhen(sh.at, now) : "";
    const down = sh.down_s != null ? `, down for ${fmtShort(sh.down_s)}` : "";
    let text, details;
    if (sh.clean === true) { text = "Clean"; details = `Last shutdown: clean${when}${down}.`; }
    else if (sh.clean === false) {
      text = "Unclean";
      details = `Last shutdown: unclean${when}${down}.` +
        (sh.level === "warn" ? ` Warning: unclean shutdowns are flagged for ${LEVELS.uncleanDays} days.` : "");
    } else { text = "Unknown"; details = `Last shutdown${when}: not known whether it was clean.`; }
    fact("power", val("system.shutdown", text, details, sh.level));
  }

  // Restart needed
  const rb = sys.reboot;
  if (!rb) fact("restart", val("system.reboot", "–", "Restart: not known."));
  else {
    const pk = rb.packages && rb.packages.length ? ` (${rb.packages.join(", ")})` : "";
    fact("restart", val("system.reboot", rb.required ? "Restart" : "No restart",
      rb.required ? `A restart is needed to finish updates${pk}.` + (rb.level === "warn" ? " Warning: it is waiting." : "")
        : "No restart needed.", rb.level));
  }

  // Backup
  const bk = data.backup;
  if (!bk || bk.at == null) {
    fact("archive", val("backup", "–", "Last backup: no result yet.", bk && bk.level));
  } else {
    const failed = bk.result !== "success";
    const ageH = (now - bk.at) / 3600;
    let why = "";
    if (bk.level === "crit") why = failed ? " Critical: the backup failed." : ` Critical: older than ${LEVELS.backupH[1]} h.`;
    else if (bk.level === "warn") why = ` Warning: older than ${LEVELS.backupH[0]} h.`;
    const text = failed ? "Failed" : fmtAgo(bk.at, now);
    fact("archive", val("backup", text,
      `Last backup: ${fmtWhen(bk.at, now)}, ${failed ? "failed (" + bk.result + ")" : "OK"}, ${Math.round(ageH)} h ago.` + why, bk.level));
  }

  // Disk health
  const dh = data.disk_health;
  if (!dh || dh.at == null) {
    fact("shield", val("disk_health", dh ? "Never checked" : "–", "Disk health: the check has not run yet.", dh && dh.level));
  } else {
    const bad = dh.result !== "success";
    let why = "";
    if (dh.level === "crit") why = " Critical: disk-health found a problem.";
    else if (dh.level === "warn") why = ` Warning: the last check is older than ${LEVELS.diskHealthH} h.`;
    const text = bad ? "Disk problem" : dh.level === "warn" ? fmtAgo(dh.at, now) : "Disks OK";
    fact("shield", val("disk_health", text,
      `Disk health: ${bad ? "problem found" : "OK"}, checked ${fmtWhen(dh.at, now)}.` + why, dh.level));
  }

  // Containers
  const ct = data.containers;
  if (!ct) fact("box", val("containers", "–", "Containers: not known."));
  else {
    const probs = (ct.problems || []).map(p => `${p.name}: ${p.problem}`);
    let why = "";
    if (ct.level === "crit") why = " Critical: one that should run has stopped.";
    else if (ct.level === "warn") why = " Warning: one is unhealthy or restarting.";
    fact("box", val("containers", `${num(ct.running)} of ${num(ct.total)}`,
      `Containers: ${num(ct.running)} of ${num(ct.total)} running` +
      (probs.length ? ". Problems: " + probs.join("; ") + "." : ", all healthy.") + why, ct.level));
  }
  return b;
}

function renderPower(data) {
  const b = block("grid-lbl power");
  b.style.setProperty("--n", 4);
  const p = data.power || {};
  const d = new Date(data.updated * 1000);
  const since = p.counting_since ? ` Counting since ${p.counting_since}.` : "";
  const items = [
    ["now", "power.now", p.now_w == null ? "–" : String(p.now_w), " W", `Power now: about ${num(p.now_w)} W (estimate).`],
    ["today", "power.today", p.today_kwh == null ? "–" : String(p.today_kwh), "", `Power today: ${num(p.today_kwh)} kWh so far (estimate).`],
    [d.toLocaleString(undefined, { month: "short" }), "power.month", p.month_kwh == null ? "–" : String(p.month_kwh), "",
      `Power this month: ${num(p.month_kwh)} kWh so far (estimate).`],
    [String(d.getFullYear()), "power.year", p.year_kwh == null ? "–" : String(p.year_kwh), " kWh",
      `Power this year: ${num(p.year_kwh)} kWh so far (estimate).` + since],
  ];
  b.append(lead("bolt"));
  for (const it of items) b.append(el("span", "lbl", it[0]));
  for (const it of items) b.append(val(it[1], it[2], it[4], null, { unit: it[3] }));
  return b;
}

const HW_COLS = [["temp", "Temperature, °C"], ["gauge", "Load, %"], ["read", "Read, MB/s"], ["write", "Write, MB/s"]];

function renderHardware(data) {
  const b = block("hw");
  b.append(el("span"));
  for (const [ic, title] of HW_COLS) {
    const h = el("span", "colhead");
    h.title = title;
    h.append(svgIcon(ic, 14));
    b.append(h);
  }
  for (const row of data.hardware || []) {
    const name = el("span", "rowname");
    name.append(icon(row.kind, 14), el("span", null, row.label));
    b.append(name);
    const isDisk = row.kind === "ssd" || row.kind === "hdd";
    const L = LEVELS.temp[row.kind] || [];
    const asleep = isDisk && row.asleep;
    const key = k => `hw.${row.id}.${k}`;

    // temperature
    const t = row.temp_c;
    if (asleep) b.append(val(key("temp"), "", `${row.label}: asleep, so no temperature is read.`, null, { asleep: true }));
    else b.append(val(key("temp"), t && t.v != null ? t.v + "°" : "–",
      `${row.label} temperature: ${t && t.v != null ? t.v + " °C" : "not read yet"}.` + reach(t && t.level, L[0], L[1], " °C"),
      t && t.level));

    // load (cpu, gpu)
    if (row.load_pct !== undefined) {
      const l = row.load_pct;
      let why = "";
      if (l && l.level === "warn") {
        why = ` Warning: above ${LEVELS.cpuLoad.warn}% for over ${LEVELS.cpuLoad.afterMin} min` +
          (l.high_for_s ? ` (for ${fmtDuration(l.high_for_s)} now).` : ".");
      }
      b.append(val(key("load"), l && l.v != null ? l.v + "%" : "–",
        `${row.label} load: ${l && l.v != null ? l.v + "%" : "not read yet"}.` + why, l && l.level));
    } else if (!isDisk) b.append(el("span"));
    else b.append(el("span"));

    // read and write (disks)
    for (const [k, word] of [["read", "read"], ["write", "write"]]) {
      if (!isDisk) { b.append(el("span")); continue; }
      const v = row[k + "_mbs"];
      if (asleep) b.append(val(key(k), "", `${row.label}: asleep, so nothing is being ${word === "read" ? "read" : "written"}.`, null, { asleep: true }));
      else b.append(val(key(k), fmtRate(v), `${row.label} ${word} speed: ${v == null ? "not read yet" : v.toFixed(1) + " MB/s"}.`));
    }
  }
  return b;
}

function renderFans(data) {
  const fans = data.fans || [];
  const b = block("grid-lbl fans");
  b.style.setProperty("--n", Math.max(fans.length, 1));
  b.append(lead("fan"));
  for (const f of fans) b.append(el("span", "lbl", f.label));
  for (const f of fans) {
    const manual = f.mode === "manual";
    const badge = el("span", "badge" + (manual ? " manual" : ""), manual ? "M" : "A");
    badge.title = manual ? "Manual" : "Automatic";
    const why = f.level === "crit" ? " Critical: the fan has stopped." : f.level === "warn" ? " Warning: check this fan." : "";
    b.append(val("fan." + f.n, f.rpm == null ? "–" : String(f.rpm),
      `${f.label} fan: ${f.rpm == null ? "not read yet" : f.rpm + " rpm"}, ${manual ? "speed set manually" : "speed set automatically"}.` + why,
      f.level, { badge }));
  }
  return b;
}

function renderMemory(data) {
  const b = block("pair");
  const m = data.memory || {};
  const one = (key, name, ic, r, L, note) => {
    const used = r && r.used_b != null ? ` (${fmtBytes(r.used_b)} of ${fmtBytes(r.total_b)})` : "";
    const c = el("span", "fact");
    c.append(svgIcon(ic), val(key, r && r.used_pct != null ? String(r.used_pct) : "–",
      `${name}: ${r && r.used_pct != null ? r.used_pct + "% used" + used : "not read yet"}.${note}` + reach(r && r.level, L[0], L[1], "%"),
      r && r.level, { unit: " %" }));
    b.append(c);
  };
  one("memory.ram", "RAM", "ram", m.ram, LEVELS.ram, " Not counting the file cache.");
  one("memory.swap", "Swap", "swap", m.swap, LEVELS.swap, "");
  return b;
}

function renderNetwork(data) {
  const b = block("pair");
  for (const n of data.network || []) {
    const c = el("span", "fact");
    const both = n.down_mbit != null || n.up_mbit != null;
    const who = n.label === "Total" ? "Total network" : n.label;
    c.append(svgIcon(n.label === "Total" ? "globe" : "lock"),
      val("net." + n.label, `${fmtRate(n.down_mbit)} / ${fmtRate(n.up_mbit)}`,
        both ? `${who}: ${fmtRate(n.down_mbit)} Mbit/s down, ${fmtRate(n.up_mbit)} Mbit/s up.` : `${who}: not read yet.`,
        null, { unit: " Mbit/s" }));
    b.append(c);
  }
  return b;
}

function renderFree(data) {
  const fs = data.filesystems || [];
  const b = block("grid-lbl free");
  b.style.setProperty("--n", Math.max(fs.length, 1));
  b.append(lead("drive"));
  for (const f of fs) b.append(el("span", "lbl", f.label));
  // Shown as used % (quicker to read: high = full); the collector reports free % and its levels.
  for (const f of fs) {
    const used = f.free_pct != null ? 100 - f.free_pct : null;
    const why = f.level === "warn" ? ` Warning: over ${100 - LEVELS.free[0]}% used.` : f.level === "crit" ? ` Critical: over ${100 - LEVELS.free[1]}% used.` : "";
    const text = f.free_b != null && f.size_b != null
      ? `${fmtBytes(f.size_b - f.free_b)} of ${fmtBytes(f.size_b)} used, ${fmtBytes(f.free_b)} free`
      : "space not read yet";
    b.append(val("fs." + f.path, pct(used),
      `${f.label} (${f.path}): ${text}` + (used != null ? ` (${used}% used).` : ".") + why, f.level));
  }
  return b;
}

// --- details: hover on desktop, tap on touch screens --------------------------------------------

let detailsEl = null, detailsKey = null;

function setupDetails(root) {
  detailsEl = el("div");
  detailsEl.id = "status-details";
  detailsEl.setAttribute("role", "tooltip");
  detailsEl.hidden = true;
  document.body.append(detailsEl);
  const target = e => e.target.closest ? e.target.closest("[data-details]") : null;

  // Hover is decided per event: only a mouse pointer hovers; touch and pen use the click path.
  root.addEventListener("pointerover", e => {
    if (e.pointerType !== "mouse") return;
    const t = target(e);
    if (t && root.contains(t)) showDetails(t); else hideDetails();
  });
  root.addEventListener("pointerleave", e => { if (e.pointerType === "mouse") hideDetails(); });
  root.addEventListener("focusin", e => { const t = target(e); if (t) showDetails(t); });
  root.addEventListener("focusout", hideDetails);
  document.addEventListener("click", e => {
    const t = target(e);
    if (t && root.contains(t)) showDetails(t); else hideDetails();
  });
  document.addEventListener("scroll", hideDetails, true);
  window.addEventListener("resize", hideDetails);
}

function showDetails(t) {
  detailsKey = t.dataset.key;
  detailsEl.textContent = t.dataset.details;
  detailsEl.hidden = false;
  t.setAttribute("aria-describedby", "status-details");
  const r = t.getBoundingClientRect(), w = detailsEl.offsetWidth, h = detailsEl.offsetHeight;
  const vw = document.documentElement.clientWidth, vh = window.innerHeight;
  const left = Math.max(8, Math.min(r.left + r.width / 2 - w / 2, vw - w - 8));
  const top = r.bottom + 6 + h <= vh - 8 ? r.bottom + 6 : Math.max(8, r.top - 6 - h);
  detailsEl.style.left = left + "px";
  detailsEl.style.top = top + "px";
}

function hideDetails() {
  if (!detailsEl) return;
  detailsEl.hidden = true;
  detailsKey = null;
}

// After a refresh the values are new elements: keep the popover on the same value, or drop it.
function detailsRefresh(root) {
  if (!detailsEl || detailsEl.hidden) return;
  const t = findByKey(root, detailsKey);
  if (t) showDetails(t); else hideDetails();
}

// --- drawer on narrow screens -------------------------------------------------------------------

function setupDrawer(root) {
  // Header of the panel, built once; render() fills .updated and .count and replaces .values.
  const box = el("div", "panel-box");
  const head = el("div", "head");
  const title = el("h2", null, "Server status");
  const updated = el("span", "updated");
  const close = el("button", "close");
  close.type = "button";
  close.id = "status-close";
  close.setAttribute("aria-label", "Close server status");
  const x = svgIcon("power", 18);
  x.firstChild.setAttribute("d", "M4 4l10 10M14 4L4 14");
  x.setAttribute("viewBox", "0 0 18 18");
  close.append(x);
  head.append(title, updated, close);
  const count = el("div", "count");
  count.hidden = true;
  const ctext = el("span");
  ctext.append(el("b"));
  count.append(ctext);
  box.append(head, count, el("div", "values"));
  root.append(box);

  const backdrop = el("div", "status-backdrop");
  root.after(backdrop);

  // "Server status" button in the page header, before the log-in / log-out button.
  const btn = el("button", "btn");
  btn.type = "button";
  btn.id = "status-button";
  btn.setAttribute("aria-controls", "status");
  btn.setAttribute("aria-expanded", "false");
  btn.append("Server status");
  const dot = el("span", "dot stale");
  dot.setAttribute("role", "img");
  dot.setAttribute("aria-label", "No current data");
  btn.append(dot);
  const auth = document.getElementById("auth-btn");
  if (auth && auth.parentNode) auth.before(btn);
  else (document.querySelector("main > header") || document.body).append(btn);

  const wide = matchMedia("(min-width: 1100px)");
  const setOpen = (open) => {
    root.classList.toggle("open", open);
    btn.setAttribute("aria-expanded", String(open));
    if (open) close.focus({ preventScroll: true });
  };
  const closeDrawer = (refocus) => {
    if (!root.classList.contains("open")) return;
    setOpen(false);
    if (refocus) btn.focus({ preventScroll: true });
  };
  btn.addEventListener("click", () => setOpen(!root.classList.contains("open")));
  close.addEventListener("click", () => closeDrawer(true));
  document.addEventListener("click", e => {
    if (root.classList.contains("open") && !root.contains(e.target) && !btn.contains(e.target)) closeDrawer(false);
  });
  document.addEventListener("keydown", e => {
    if (e.key === "Escape") {
      hideDetails();
      closeDrawer(true);
    } else if (e.key === "Tab" && root.classList.contains("open")) {
      // keep the focus inside the open drawer
      const f = [...root.querySelectorAll("button, [tabindex='0']")];
      if (!f.length) return;
      if (e.shiftKey && (document.activeElement === f[0] || !root.contains(document.activeElement))) { e.preventDefault(); f[f.length - 1].focus(); }
      else if (!e.shiftKey && (document.activeElement === f[f.length - 1] || !root.contains(document.activeElement))) { e.preventDefault(); f[0].focus(); }
    }
  });
  wide.addEventListener("change", () => { if (wide.matches) setOpen(false); });
}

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
