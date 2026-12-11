#!/usr/bin/env python3
"""Stand-in for an Uptime Kuma push monitor.

    kuma.py serve DIR     answers every GET with 200, appends its path to DIR/requests and writes
                          the port it listens on (127.0.0.1) to DIR/port
    kuma.py show DIR      prints each push received as "status|msg", decoded
"""
import http.server
import os
import sys
import urllib.parse


def serve(folder):
    log = os.path.join(folder, "requests")

    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            with open(log, "a") as f:
                f.write(self.path + "\n")
            body = b'{"ok":true}'
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, *args):
            pass

    server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
    open(log, "a").close()
    tmp = os.path.join(folder, "port.tmp")
    with open(tmp, "w") as f:
        f.write(str(server.server_address[1]))
    os.rename(tmp, os.path.join(folder, "port"))
    server.serve_forever()


def show(folder):
    with open(os.path.join(folder, "requests")) as f:
        for line in f:
            url = urllib.parse.urlsplit(line.strip())
            q = urllib.parse.parse_qs(url.query, keep_blank_values=True)
            extra = sorted(set(q) - {"status", "msg"})
            print(f"{url.path}|{q.get('status', [''])[0]}|{q.get('msg', [''])[0]}"
                  + (f"|extra:{','.join(extra)}" if extra else ""))


if __name__ == "__main__":
    {"serve": serve, "show": show}[sys.argv[1]](sys.argv[2])
