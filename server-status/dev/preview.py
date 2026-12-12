"""Preview of the landing page with the sidebar, without the gateway: serves web/ and answers the
gateway's endpoints with fakes (logged in as "Preview", status from status.example.json).

Run through preview.sh (in a container). Add ?state=warnings or ?state=stale to the page's
address to get those cases (TODO: warnings and stale variants of the example).
"""

import json
import os
import time
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer

WEB = os.environ.get("PREVIEW_WEB", "/web")
EXAMPLE = os.environ.get("PREVIEW_EXAMPLE", "/src/status.example.json")
PORT = int(os.environ.get("PREVIEW_PORT", "8099"))

FAKES = {
    "/config.json": {"serverName": "server.example.ts.net", "lanIp": ""},
    "/auth/api/state": {"status": "OK", "data": {"username": "preview", "authentication_level": 1}},
    "/auth/api/user/info": {"status": "OK", "data": {"display_name": "Preview"}},
    "/me": {"groups": "family"},
}


class Handler(SimpleHTTPRequestHandler):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, directory=WEB, **kwargs)

    def do_GET(self):
        path = self.path.split("?", 1)[0]
        if path in FAKES:
            return self.send_json(FAKES[path])
        if path == "/server-status.json":
            with open(EXAMPLE, encoding="utf-8") as f:
                data = json.load(f)
            data["updated"] = int(time.time())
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
