/* Landing page: greeting, app tiles, login/logout button. Apps are listed in /apps.json. */

const grid = document.getElementById("apps");
const authBtn = document.getElementById("auth-btn");
let userName = "";

authReady.then(auth => {
  userName = auth.userName;
  tick();
  authBtn.textContent = auth.loggedIn ? "Log Out" : "Log In";
  authBtn.style.visibility = "visible";
  authBtn.addEventListener("click", () => {
    if (!auth.loggedIn) return logIn();
    authBtn.disabled = true;
    authBtn.textContent = "Logging out…";
    logOut();
  });
});

// Tile links depend on whether someone is logged in; tiles with "groups" need one of them.
Promise.all([appsReady, authReady]).then(([apps, auth]) => {
  const checks = apps.filter(app => visibleTo(app, auth.groups))
    .map(app => renderApp(app, auth.loggedIn));
  startChecks(checks);
});

// Re-check every app every 10 s while the tab is visible. Hidden tabs check nothing, and a tab
// that becomes visible again checks at once instead of showing stale dots.
const CHECK_EVERY_MS = 10000;
function startChecks(checks) {
  let timer = null, running = false;
  const run = async () => {
    clearTimeout(timer);
    if (running) return;              // the round in flight schedules the next one
    running = true;
    await Promise.all(checks.map(c => c()));
    running = false;
    if (!document.hidden) timer = setTimeout(run, CHECK_EVERY_MS);
  };
  document.addEventListener("visibilitychange", () => {
    if (document.hidden) clearTimeout(timer);
    else run();
  });
  run();
}

function renderApp(app, loggedIn) {
  const card = document.createElement("a");
  card.className = "card";
  card.href = (!loggedIn && app.guestUrl) || app.url;

  const top = document.createElement("div");
  top.className = "top";
  const icon = document.createElement("span");
  icon.className = "icon"; icon.textContent = app.icon || "•";
  const name = document.createElement("span");
  name.className = "name"; name.textContent = app.name;
  const dot = document.createElement("span");
  dot.className = "dot"; dot.title = "Checking…";
  top.append(icon, name, dot);

  const desc = document.createElement("p");
  desc.className = "desc"; desc.textContent = app.description || "";
  card.append(top, desc);

  if (app.lanUrl) {
    const lan = document.createElement("a");
    lan.className = "lan"; lan.href = app.lanUrl;
    lan.textContent = "Open on home network";
    lan.addEventListener("click", e => e.stopPropagation());
    card.append(lan);
  }
  grid.append(card);
  return () => check(app.checkUrl || app.url, dot);
}

// Rough reachability check: an opaque response means the host answered. A response with
// Cross-Origin-Resource-Policy: same-origin is blocked and looks the same as a failure, so such
// apps set checkUrl to a path without that header.
async function check(url, dot) {
  const ctrl = new AbortController();
  const t = setTimeout(() => ctrl.abort(), 5000);
  try {
    await fetch(url, { mode: "no-cors", cache: "no-store", signal: ctrl.signal });
    setDot(dot, true);
  } catch {
    setDot(dot, false);
  } finally { clearTimeout(t); }
}

function setDot(dot, ok) {
  dot.classList.toggle("ok", ok);
  dot.classList.toggle("down", !ok);
  dot.title = ok ? "Reachable" : "Not reachable";
}

function tick() {
  const now = new Date();
  const h = now.getHours();
  document.getElementById("greeting").textContent =
    (h < 12 ? "Good morning" : h < 18 ? "Good afternoon" : "Good evening") +
    (userName ? `, ${userName}` : "");
  document.getElementById("clock").textContent = now.toLocaleString(undefined, {
    weekday: "long", day: "numeric", month: "long", hour: "2-digit", minute: "2-digit"
  });
}
tick(); setInterval(tick, 30000);
