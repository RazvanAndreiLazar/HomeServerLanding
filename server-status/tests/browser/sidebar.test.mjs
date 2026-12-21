// Browser tests of the status sidebar, written from the contract in the header of
// web/assets/status.js and from dev/preview.py (states). Run through run.sh.
import test from "node:test";
import assert from "node:assert/strict";
import { mkdirSync, writeFileSync } from "node:fs";
import { Cdp, browserReady, closeTarget, newTarget, sleep, waitUntil } from "./cdp.mjs";

const BASE = "http://127.0.0.1:8099/";
const SHOTS = process.env.SHOTS_DIR || "/tmp/shots";
const WAIT = 8000;
mkdirSync(SHOTS, { recursive: true });

// Helpers injected into every page before its scripts run.
const PAGE_HELPERS = `(() => {
  const esc = k => k.replace(/["\\\\]/g, "\\\\$&");
  window.__t = {
    key: k => document.querySelector('#status [data-key="' + esc(k) + '"]'),
    // visible: rendered, not display:none / visibility:hidden, and at least partly in the window
    // horizontally (a drawer parked off screen is not visible).
    vis(el) {
      if (!el) return false;
      const cs = getComputedStyle(el);
      if (cs.display === "none" || cs.visibility === "hidden") return false;
      const r = el.getBoundingClientRect();
      if (r.width <= 0 || r.height <= 0) return false;
      return r.right > 0 && r.left < innerWidth;
    },
    rect(el) { const r = el.getBoundingClientRect(); return { l: r.left, r: r.right, t: r.top, b: r.bottom }; },
    center(el) {
      el.scrollIntoView({ block: "center", inline: "nearest" });
      const r = el.getBoundingClientRect();
      const x = r.left + r.width / 2, y = r.top + r.height / 2;
      const hit = document.elementFromPoint(x, y);
      return { x, y, hit: !!hit && (el.contains(hit) || hit.contains(el)),
        covered: hit ? hit.tagName + (hit.id ? "#" + hit.id : "") + (hit.className && hit.className.baseVal === undefined ? "." + hit.className : "") : "nothing" };
    },
    bg(el) {
      for (; el; el = el.parentElement) {
        const c = getComputedStyle(el).backgroundColor;
        if (c && !/rgba?\\(0, 0, 0, 0\\)|transparent/.test(c)) return c;
      }
      return "transparent";
    },
  };
})()`;

let browserUp;
async function ensureBrowser() { return (browserUp ??= browserReady()); }

// A fresh tab on the preview page. opts: w, h, touch, dark.
async function open(state, { w = 1280, h = 900, touch = false, dark = false } = {}) {
  await ensureBrowser();
  const target = await newTarget();
  const cdp = await Cdp.connect(target.webSocketDebuggerUrl);
  const requests = [];
  cdp.on((m, p) => { if (m === "Network.requestWillBeSent") requests.push({ url: p.request.url, at: Date.now() }); });
  await cdp.send("Page.enable");
  await cdp.send("Network.enable");
  await cdp.send("Runtime.enable");
  await cdp.send("Network.setCacheDisabled", { cacheDisabled: true });
  await cdp.send("Page.addScriptToEvaluateOnNewDocument", { source: PAGE_HELPERS });
  await cdp.send("Emulation.setDeviceMetricsOverride",
    { width: w, height: h, deviceScaleFactor: 1, mobile: touch });
  if (touch) await cdp.send("Emulation.setTouchEmulationEnabled", { enabled: true, maxTouchPoints: 1 });
  await cdp.send("Emulation.setEmulatedMedia",
    { features: [{ name: "prefers-color-scheme", value: dark ? "dark" : "light" }] });
  const loaded = cdp.waitEvent("Page.loadEventFired", 15000);
  await cdp.send("Page.navigate", { url: `${BASE}?state=${state}` });
  await loaded;

  const page = {
    cdp, requests, w, h,
    async eval(expr) {
      const r = await cdp.send("Runtime.evaluate", { expression: expr, returnByValue: true, awaitPromise: true });
      if (r.exceptionDetails) throw new Error(`page error in ${expr}: ${r.exceptionDetails.exception?.description ?? r.exceptionDetails.text}`);
      return r.result.value;
    },
    waitFor: (expr, what, ms = WAIT) => waitUntil(() => page.eval(expr), ms, what),
    // The sidebar rendered its values (fails with a clear message when it never does).
    ready: () => page.waitFor(`document.querySelectorAll("#status [data-key]").length > 0`,
      'values with data-key to appear in #status'),
    keyed: () => page.eval(`Object.fromEntries([...document.querySelectorAll("#status [data-key]")].map(e =>
      [e.dataset.key, { text: e.textContent.trim(), details: e.dataset.details ?? null, cls: e.className,
        mark: !!e.querySelector(".mark") }]))`),
    async hover(x, y) {
      await cdp.send("Input.dispatchMouseEvent", { type: "mouseMoved", x, y });
    },
    async tap(x, y) {
      await cdp.send("Input.dispatchTouchEvent", { type: "touchStart", touchPoints: [{ x, y }] });
      await cdp.send("Input.dispatchTouchEvent", { type: "touchEnd", touchPoints: [] });
    },
    async tapSel(sel) {
      const c = await page.eval(`(() => { const e = document.querySelector(${JSON.stringify(sel)});
        return e ? __t.center(e) : null; })()`);
      assert.ok(c, `${sel} not found`);
      assert.ok(c.hit, `${sel} is covered by ${c.covered} at its centre (${c.x},${c.y})`);
      await page.tap(c.x, c.y);
    },
    async tapKey(key) {
      const c = await page.eval(`(() => { const e = __t.key(${JSON.stringify(key)}); return e ? __t.center(e) : null; })()`);
      assert.ok(c, `no value with data-key ${key}`);
      assert.ok(c.hit, `value ${key} is covered by ${c.covered} at its centre`);
      await page.tap(c.x, c.y);
    },
    async escape() {
      for (const type of ["keyDown", "keyUp"]) {
        await cdp.send("Input.dispatchKeyEvent",
          { type, key: "Escape", code: "Escape", windowsVirtualKeyCode: 27, nativeVirtualKeyCode: 27 });
      }
    },
    async shot(name) {
      const r = await cdp.send("Page.captureScreenshot", { format: "png" });
      writeFileSync(`${SHOTS}/${name}.png`, Buffer.from(r.data, "base64"));
    },
    async close() { cdp.close(); await closeTarget(target.id); },
  };
  page.targetId = target.id;
  return page;
}

// Runs fn with a fresh page, always closing it.
async function withPage(state, opts, fn) {
  const page = await open(state, opts);
  try { return await fn(page); } finally { await page.close(); }
}

// Every data-key the contract lists, for the values of status.example.json.
const HW = ["cpu", "gpu", "system", "data", "backup"];
const DISKS = ["system", "data", "backup"];
const CONTRACT_KEYS = [
  "system.uptime", "system.shutdown", "system.reboot", "backup", "disk_health", "containers",
  "power.now", "power.today", "power.month", "power.year",
  ...HW.map(i => `hw.${i}.temp`), "hw.cpu.load", "hw.gpu.load",
  ...DISKS.flatMap(i => [`hw.${i}.read`, `hw.${i}.write`]),
  "fan.1", "fan.2", "fan.3", "memory.ram", "memory.swap", "net.Total", "net.Tailscale",
  "fs./", "fs./var", "fs./home", "fs./srv/data", "fs./srv/backup",
];

// What dev/preview.py warnings() makes warn / crit (JSON path -> data-key).
const WARN_KEYS = ["hw.cpu.temp", "hw.cpu.load", "hw.data.temp", "memory.swap", "fs./var",
  "system.shutdown", "system.reboot", "disk_health"];
const CRIT_KEYS = ["fan.2", "fs./", "backup", "containers"];

const cls = v => v.cls.split(/\s+/);

test("normal @1280: layout, values, details, no warnings", async () => {
  await withPage("normal", {}, async page => {
    await page.ready();
    assert.ok(await page.eval(`__t.vis(document.getElementById("status"))`), "#status is not visible");
    const geo = await page.eval(`({ m: __t.rect(document.querySelector("main")), s: __t.rect(document.getElementById("status")) })`);
    assert.ok(geo.s.l >= geo.m.r - 1, `#status (left ${geo.s.l}) is not beside main (right ${geo.m.r})`);
    assert.equal(await page.eval(`__t.vis(document.getElementById("status-button"))`), false,
      "#status-button is visible at 1280 px");

    const v = await page.keyed();
    const missing = CONTRACT_KEYS.filter(k => !(k in v));
    assert.deepEqual(missing, [], `data-keys missing from #status: ${missing.join(", ")}`);
    const noDetails = CONTRACT_KEYS.filter(k => !v[k].details?.trim());
    assert.deepEqual(noDetails, [], `values without data-details: ${noDetails.join(", ")}`);

    assert.match(v["hw.cpu.temp"].text, /31/, `hw.cpu.temp shows "${v["hw.cpu.temp"].text}"`);
    assert.match(v["fs./var"].text, /61/, `fs./var shows used % (100 - 39 free, D16): "${v["fs./var"].text}"`);
    assert.match(v["hw.gpu.temp"].text, /29/);
    assert.match(v["memory.ram"].text, /60/);
    assert.match(v["containers"].text, /25/);

    const coloured = await page.eval(`[...document.querySelectorAll("#status .warn, #status .crit")].map(e => e.className)`);
    assert.deepEqual(coloured, [], "elements with class warn/crit in the normal state");
    assert.equal(await page.eval(`[...document.querySelectorAll("#status .count")].some(e => __t.vis(e))`), false,
      ".count is visible with no problems");
    assert.equal(await page.eval(`document.getElementById("status").classList.contains("stale")`), false,
      "#status is stale with fresh data");
  });
});

test("warnings @1280: levels by colour only, count, details", async () => {
  const normal = await withPage("normal", {}, async p => { await p.ready(); return p.keyed(); });
  await withPage("warnings", {}, async page => {
    await page.ready();
    await page.waitFor(`__t.key("hw.cpu.temp")?.classList.contains("warn")`, "hw.cpu.temp to become warn");
    const v = await page.keyed();
    for (const k of WARN_KEYS) {
      assert.ok(v[k], `missing ${k}`);
      assert.ok(cls(v[k]).includes("warn"), `${k} should have class warn, has "${v[k].cls}"`);
      assert.ok(!cls(v[k]).includes("crit"), `${k} must not be crit`);
    }
    for (const k of CRIT_KEYS) {
      assert.ok(v[k], `missing ${k}`);
      assert.ok(cls(v[k]).includes("crit"), `${k} should have class crit, has "${v[k].cls}"`);
      assert.ok(!cls(v[k]).includes("warn"), `${k} must not be warn`);
    }
    const flagged = new Set([...WARN_KEYS, ...CRIT_KEYS]);
    for (const [k, val] of Object.entries(v)) {
      if (flagged.has(k)) continue;
      assert.ok(!cls(val).includes("warn") && !cls(val).includes("crit"), `${k} should be plain, has "${val.cls}"`);
    }
    // D17: colour only, no marks; warning, critical and plain must differ in colour.
    for (const [k, val] of Object.entries(v)) assert.ok(!val.mark, `${k} has a .mark (D17: colour only)`);
    const colours = await page.eval(`["hw.cpu.temp", "fan.2", "hw.gpu.temp"].map(k => getComputedStyle(__t.key(k)).color)`);
    assert.equal(new Set(colours).size, 3, `warn / crit / plain colours should all differ: ${colours.join(", ")}`);
    for (const k of flagged) {
      assert.ok(v[k].details?.trim(), `${k} has no data-details`);
      assert.notEqual(v[k].details, normal[k]?.details, `${k}: data-details is the same as in the normal state`);
    }
    // 4 critical (fan 2, /, backup, containers), 8 warnings.
    const count = await page.eval(`(() => { const e = document.querySelector("#status .count");
      return e && __t.vis(e) ? e.textContent : null; })()`);
    assert.ok(count, ".count is not visible with problems");
    assert.match(count, /\b4\b/, `.count "${count}" lacks the 4 critical`);
    assert.match(count, /\b8\b/, `.count "${count}" lacks the 8 warnings`);
  });
});

test("stale: sidebar greyed out, shows when updated", async () => {
  await withPage("stale", {}, async page => {
    await page.waitFor(`document.getElementById("status")?.classList.contains("stale")`, "#status.stale");
    await page.waitFor(`__t.vis(document.querySelector("#status .updated"))`, ".updated visible");
    const text = await page.eval(`document.querySelector("#status .updated").textContent.trim()`);
    assert.ok(text.length > 0, ".updated is empty");
  });
});

test("down: sidebar stale without data", async () => {
  await withPage("down", {}, async page => {
    await page.waitFor(`document.getElementById("status")?.classList.contains("stale")`,
      "#status.stale when /server-status.json answers 502");
    assert.ok(await page.eval(`__t.vis(document.getElementById("status"))`), "#status should still show (as stale)");
  });
});

test("guest: no sidebar, no button", async () => {
  for (const [w, h] of [[1280, 900], [390, 844]]) {
    await withPage("guest", { w, h, touch: w < 1100 }, async page => {
      // The log-in button appears once the login state is known.
      await page.waitFor(`getComputedStyle(document.getElementById("auth-btn")).visibility === "visible"`,
        "login state to be known").catch(() => {});
      await sleep(500);
      assert.equal(await page.eval(`__t.vis(document.getElementById("status"))`), false, `#status visible for a guest @${w}`);
      assert.equal(await page.eval(`document.getElementById("status-button")`), null, `#status-button exists for a guest @${w}`);
      assert.equal(await page.eval(`document.querySelectorAll("#status [data-key]").length`), 0, "values rendered for a guest");
    });
  }
});

test("hover @1280: details tooltip follows the mouse, Escape hides it", async () => {
  await withPage("normal", {}, async page => {
    await page.ready();
    const key = "hw.cpu.temp";
    assert.equal(await page.eval(`__t.vis(document.getElementById("status-details"))`), false, "tooltip visible before hovering");
    const c = await page.eval(`__t.center(__t.key(${JSON.stringify(key)}))`);
    assert.ok(c.hit, `${key} is covered at its centre`);
    await page.hover(c.x, c.y);
    await page.waitFor(`__t.vis(document.getElementById("status-details"))`, "#status-details visible on hover");
    const want = await page.eval(`__t.key(${JSON.stringify(key)}).dataset.details`);
    assert.ok(want.trim());
    assert.equal(await page.eval(`document.getElementById("status-details").textContent.trim()`), want.trim());
    assert.equal(await page.eval(`document.getElementById("status-details").getAttribute("role")`), "tooltip");

    // another value: the text changes
    const c2 = await page.eval(`__t.center(__t.key("fs./var"))`);
    await page.hover(c2.x, c2.y);
    const want2 = await page.eval(`__t.key("fs./var").dataset.details.trim()`);
    await page.waitFor(`document.getElementById("status-details").textContent.trim() === ${JSON.stringify(want2)}`,
      "tooltip to show the details of fs./var");

    await page.hover(2, 2);
    await page.waitFor(`!__t.vis(document.getElementById("status-details"))`, "tooltip hidden when the mouse leaves");

    await page.hover(c.x, c.y);
    await page.waitFor(`__t.vis(document.getElementById("status-details"))`, "tooltip visible again");
    await page.escape();
    await page.waitFor(`!__t.vis(document.getElementById("status-details"))`, "Escape to hide the tooltip");
  });
});

const drawerOpen = `document.getElementById("status").classList.contains("open")`;
const drawerShown = `(() => { const s = document.getElementById("status"); if (!__t.vis(s)) return false;
  const r = s.getBoundingClientRect(); return r.left >= -1 && r.right <= innerWidth + 1; })()`;

// Closed: class open gone and, once the slide-out transition is over, not visible.
async function drawerClosed(page, what) {
  await page.waitFor(`!(${drawerOpen})`, what);
  await page.waitFor(`!__t.vis(document.getElementById("status"))`, `the drawer to slide out of view after: ${what}`, 2000);
}

async function openDrawer(page) {
  await page.waitFor(`__t.vis(document.getElementById("status-button"))`, "#status-button visible");
  await page.tapSel("#status-button");
  await page.waitFor(drawerOpen, "#status to get class open after tapping the button");
  await page.waitFor(drawerShown, "the drawer to be fully inside the viewport");
}

test("narrow @390: button dot shows the worst level", async () => {
  for (const [state, dot] of [["normal", "ok"], ["warnings", "crit"], ["stale", "stale"]]) {
    await withPage(state, { w: 390, h: 844, touch: true }, async page => {
      await page.waitFor(`__t.vis(document.getElementById("status-button"))`, `#status-button visible (${state})`);
      await page.waitFor(`document.querySelector("#status-button .dot")?.classList.contains(${JSON.stringify(dot)})`,
        `#status-button .dot to have class "${dot}" in state ${state}`);
      const c = await page.eval(`document.querySelector("#status-button .dot").className`);
      assert.ok(c.split(/\s+/).includes(dot), `dot class "${c}" in state ${state}`);
    });
  }
});

test("narrow @390: drawer open, details by tap, closing", async () => {
  await withPage("normal", { w: 390, h: 844, touch: true }, async page => {
    await page.ready();
    assert.equal(await page.eval(`__t.vis(document.getElementById("status"))`), false, "sidebar visible before opening");
    assert.equal(await page.eval(`document.getElementById("status-button").getAttribute("aria-expanded")`) === "true", false);
    await openDrawer(page);
    assert.equal(await page.eval(`document.getElementById("status-button").getAttribute("aria-expanded")`), "true");

    // tap a value: popover with its details
    await page.tapKey("hw.cpu.temp");
    const want = (await page.eval(`__t.key("hw.cpu.temp").dataset.details`)).trim();
    await page.waitFor(`document.getElementById("status-details").textContent.trim() === ${JSON.stringify(want)} && __t.vis(document.getElementById("status-details"))`,
      "#status-details to show the tapped value's details");
    await page.tapKey("fs./var");
    const want2 = (await page.eval(`__t.key("fs./var").dataset.details`)).trim();
    await page.waitFor(`document.getElementById("status-details").textContent.trim() === ${JSON.stringify(want2)}`,
      "popover to switch to the second tapped value");

    // Escape: popover first or drawer first, both must end closed
    await page.escape();
    await sleep(300);
    if (await page.eval(drawerOpen) || await page.eval(`__t.vis(document.getElementById("status-details"))`)) await page.escape();
    await page.waitFor(`!__t.vis(document.getElementById("status-details"))`, "popover to be closed after Escape (at most twice)");
    await drawerClosed(page, "Escape (at most twice)");
    assert.equal(await page.eval(`document.getElementById("status-button").getAttribute("aria-expanded")`), "false");
    assert.equal(await page.eval(`__t.vis(document.getElementById("status"))`), false, "drawer still visible after closing");

    // tap outside closes
    await openDrawer(page);
    const left = await page.eval(`document.getElementById("status").getBoundingClientRect().left`);
    assert.ok(left > 12, `drawer covers the whole width (left ${left}): no room to tap outside`);
    await page.tap(5, 400);
    await drawerClosed(page, "a tap outside");

    // #status-close closes
    await openDrawer(page);
    await page.waitFor(`__t.vis(document.getElementById("status-close"))`, "#status-close visible in the open drawer");
    await page.tapSel("#status-close");
    await drawerClosed(page, "#status-close");
    await page.waitFor(`document.getElementById("status-button").getAttribute("aria-expanded") === "false"`, "aria-expanded=false");
  });
});

test("narrow @360: no horizontal scroll, closed or open", async () => {
  await withPage("warnings", { w: 360, h: 740, touch: true }, async page => {
    await page.ready();
    const wide = () => page.eval(`({ sw: document.documentElement.scrollWidth, iw: innerWidth })`);
    let d = await wide();
    assert.ok(d.sw <= d.iw, `horizontal scroll with the drawer closed: scrollWidth ${d.sw} > innerWidth ${d.iw}`);
    await openDrawer(page);
    d = await wide();
    assert.ok(d.sw <= d.iw, `horizontal scroll with the drawer open: scrollWidth ${d.sw} > innerWidth ${d.iw}`);
  });
});

test("refresh: the page fetches /server-status.json again within 7 s", async () => {
  await withPage("normal", {}, async page => {
    const n = () => page.requests.filter(r => r.url.includes("/server-status.json")).length;
    await waitUntil(() => n() >= 1, WAIT, "a first /server-status.json request");
    const first = page.requests.find(r => r.url.includes("/server-status.json")).at;
    await waitUntil(() => n() >= 2, 7500, "a second /server-status.json request (5 s refresh)");
    const second = page.requests.filter(r => r.url.includes("/server-status.json"))[1].at;
    assert.ok(second - first >= 3000, `second request after only ${second - first} ms (expected about 5000)`);
  });
});

test("dark: the sidebar background differs from light", async () => {
  const bg = async dark => withPage("normal", { dark }, async page => {
    await page.ready();
    return page.eval(`__t.bg(document.getElementById("status"))`);
  });
  const light = await bg(false), dark = await bg(true);
  assert.notEqual(dark, light, `sidebar background is ${light} in both light and dark`);
});

test("screenshots", async () => {
  for (const [state, dark] of [["normal", false], ["normal", true], ["warnings", false], ["warnings", true]]) {
    await withPage(state, { dark }, async page => {
      await page.ready();
      await sleep(400);
      await page.shot(`${state}-1280-${dark ? "dark" : "light"}`);
    });
  }
  await withPage("warnings", { w: 390, h: 844, touch: true }, async page => {
    await page.ready();
    await openDrawer(page);
    await sleep(400);
    await page.shot("warnings-390-drawer");
  });
});
