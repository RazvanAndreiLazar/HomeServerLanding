// A small Chrome DevTools Protocol client: no packages, Node 20 with --experimental-websocket.

export const sleep = ms => new Promise(r => setTimeout(r, ms));

export async function waitUntil(fn, timeoutMs, what) {
  const end = Date.now() + timeoutMs;
  let last;
  for (;;) {
    try { last = await fn(); if (last) return last; } catch (e) { last = e; }
    if (Date.now() > end) {
      throw new Error(`timed out after ${timeoutMs} ms waiting for: ${what}` +
        (last instanceof Error ? ` (last error: ${last.message})` : ""));
    }
    await sleep(100);
  }
}

export class Cdp {
  constructor(ws) {
    this.ws = ws;
    this.nextId = 1;
    this.pending = new Map();
    this.listeners = [];
    ws.addEventListener("message", ev => {
      const msg = JSON.parse(ev.data);
      if (msg.id) {
        const p = this.pending.get(msg.id);
        this.pending.delete(msg.id);
        if (!p) return;
        if (msg.error) p.reject(new Error(`${p.method}: ${msg.error.message}`));
        else p.resolve(msg.result);
      } else {
        for (const l of this.listeners) l(msg.method, msg.params);
      }
    });
  }

  static async connect(url) {
    const ws = new WebSocket(url);
    await new Promise((resolve, reject) => {
      ws.addEventListener("open", resolve, { once: true });
      ws.addEventListener("error", () => reject(new Error(`cannot connect to ${url}`)), { once: true });
    });
    return new Cdp(ws);
  }

  send(method, params = {}) {
    const id = this.nextId++;
    return new Promise((resolve, reject) => {
      this.pending.set(id, { resolve, reject, method });
      this.ws.send(JSON.stringify({ id, method, params }));
    });
  }

  on(fn) { this.listeners.push(fn); }

  waitEvent(name, timeoutMs = 10000) {
    return new Promise((resolve, reject) => {
      const t = setTimeout(() => reject(new Error(`no ${name} event within ${timeoutMs} ms`)), timeoutMs);
      const l = (m, p) => {
        if (m !== name) return;
        clearTimeout(t);
        this.listeners = this.listeners.filter(x => x !== l);
        resolve(p);
      };
      this.listeners.push(l);
    });
  }

  close() { this.ws.close(); }
}

// Waits for Chromium's debugging endpoint.
export async function browserReady(port = 9222) {
  await waitUntil(async () => (await fetch(`http://127.0.0.1:${port}/json/version`)).ok, 20000,
    "Chromium's DevTools endpoint");
}

export async function newTarget(port = 9222) {
  const r = await fetch(`http://127.0.0.1:${port}/json/new?about:blank`, { method: "PUT" });
  return r.json();
}

export async function closeTarget(id, port = 9222) {
  await fetch(`http://127.0.0.1:${port}/json/close/${id}`).catch(() => {});
}
