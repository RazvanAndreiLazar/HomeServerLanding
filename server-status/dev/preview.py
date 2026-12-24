"""Preview of the landing page with the sidebar, without the gateway: serves web/ and answers the
gateway's endpoints with fakes (logged in as "Preview", status from status.example.json).

Run through preview.sh (in a container). Add ?state=... to the page's address for the other
cases (the page's fetches carry it in their Referer):
  warnings  several warnings and critical values (see WARNINGS)
  stale     data two minutes old (the collector stopped)
  down      no data at all (/server-status.json answers 502)
  guest     not logged in: no sidebar
"""

import json
import os
import time
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit

WEB = os.environ.get("PREVIEW_WEB", "/web")
EXAMPLE = os.environ.get("PREVIEW_EXAMPLE", "/src/status.example.json")
PORT = int(os.environ.get("PREVIEW_PORT", "8099"))

FAKES = {
    "/config.json": {"serverName": "server.example.ts.net", "lanIp": ""},
    "/auth/api/state": {"status": "OK", "data": {"username": "preview", "authentication_level": 1}},
    "/auth/api/user/info": {"status": "OK", "data": {"display_name": "Preview"}},
    "/me": {"groups": "family"},
}


GUEST_STATE = {"status": "OK", "data": {"username": "", "authentication_level": 0}}


def warnings(data, now):
    """The example with something wrong in most groups."""
    hw = {h["id"]: h for h in data["hardware"]}
    hw["cpu"]["temp_c"] = {"v": 79, "level": "warn"}
    hw["cpu"]["load_pct"] = {"v": 97, "level": "warn", "high_for_s": 140}
    hw["data"]["temp_c"] = {"v": 51, "level": "warn"}
    data["fans"][1].update(rpm=0, level="crit")
    data["fans"][2].update(mode="manual")
    data["memory"]["swap"].update(used_pct=58, used_b=3487000000, level="warn")
    data["filesystems"][0].update(free_pct=4, free_b=515000000, level="crit")
    data["filesystems"][1].update(free_pct=12, free_b=490000000, level="warn")
    data["system"]["shutdown"] = {"clean": False, "at": now - 2 * 86400 - 3 * 3600, "down_s": 1260,
                                  "level": "warn"}
    data["system"]["uptime_s"] = 2 * 86400 + 2 * 3600
    data["system"]["reboot"] = {"required": True, "packages": ["linux-image-6.12.122+deb13-amd64"],
                                "level": "warn"}
    data["backup"] = {"at": now - 30 * 3600, "result": "exit-code", "level": "crit"}
    data["disk_health"] = {"at": now - 40 * 3600, "result": "success", "level": "warn"}
    data["containers"] = {"running": 23, "total": 25, "level": "crit", "problems": [
        {"name": "immich_machine_learning", "problem": "unhealthy", "severity": "warn"},
        {"name": "jellyfin", "problem": "stopped", "severity": "crit"}]}
    return data


def recount(data):
    counts = {"warn": 0, "crit": 0}

    def walk(x):
        if isinstance(x, dict):
            if x.get("level") in counts:
                counts[x["level"]] += 1
            for v in x.values():
                walk(v)
        elif isinstance(x, list):
            for v in x:
                walk(v)

    walk(data)
    data["counts"] = counts
    data["worst"] = "crit" if counts["crit"] else "warn" if counts["warn"] else "ok"


class Handler(SimpleHTTPRequestHandler):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, directory=WEB, **kwargs)

    def state(self):
        """?state=... of the page itself, or of the page that sent this request."""
        for url in (self.path, self.headers.get("Referer", "")):
            query = parse_qs(urlsplit(url).query)
            if "state" in query:
                return query["state"][0]
        return "normal"

    def do_GET(self):
        path, state = urlsplit(self.path).path, self.state()
        if path == "/auth/api/state" and state == "guest":
            return self.send_json(GUEST_STATE)
        if path in FAKES:
            return self.send_json(FAKES[path])
        if path == "/server-status.json":
            if state == "down":
                return self.send_error(502)
            with open(EXAMPLE, encoding="utf-8") as f:
                data = json.load(f)
            now = int(time.time())
            shift = now - data["updated"]       # the example's times, moved to today
            for part in (data["backup"], data["disk_health"], data["system"]["shutdown"]):
                part["at"] += shift
            data["updated"] = now - 120 if state == "stale" else now
            if state == "warnings":
                recount(warnings(data, now))
            return self.send_json(data)
        return super().do_GET()

    def send_json(self, data):
        body = json.dumps(data).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


if __name__ == "__main__":
    print(f"Preview on http://127.0.0.1:{PORT}/ (Ctrl-C to stop)", flush=True)
    ThreadingHTTPServer(("0.0.0.0", PORT), Handler).serve_forever()
