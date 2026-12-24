# Server status

The values behind the landing page's **server status sidebar**: runtime, power and energy,
temperatures, fans, loads, memory, network, free space, backup, disk health, containers. A
collector writes them as JSON every 5 s; Caddy serves the file to logged-in users only; the page
(`web/assets/status.js`) shows it. Decisions and design: [docs/monitoring-sidebar.md](../docs/monitoring-sidebar.md).

**Status: collector and sidebar written and tested** in containers (fake `/sys`, `/proc`,
commands and login; not yet run on the server). Gateway pieces and `setup.sh` written; to install,
see below.

```
server-status.service (root)            every 5 s / 60 s / 1 h
  /proc, /sys (hwmon, RAPL), nvidia-smi,  ─►  /run/server-status/status.json  ─►  Caddy  ─►  sidebar
  smartctl, btrfs, docker, systemctl            (RAM, rewritten atomically)       (login)
                                         hourly ─►  /var/lib/server-status (energy per day, results)
server-status-mark.service               boot / shutdown ─►  /var/lib/server-status (clean shutdown?)
```

| Piece | Where |
|---|---|
| `server-status` | the collector (Python 3, standard library only) → `/usr/local/sbin/server-status` |
| `server-status.env.example` | settings → `/etc/server-status/server-status.env`. Disks and disk temperature levels come from disk-health's settings |
| `status.example.json` | the JSON the page reads: the contract between the collector and `web/assets/status.js` |
| `systemd/` | `server-status.service` (collector), `server-status-mark.service` (shutdown marker) |
| `tmpfiles/server-status.conf` | makes `/run/server-status` at boot → `/etc/tmpfiles.d/` |
| `scripts/setup.sh` | installs all of the above (not ready yet) |
| `tests/` | `tests/run.sh`: lint and unit tests in a throwaway container |
| `tests/browser/` | `tests/browser/run.sh [-o DIR] [PATTERN]`: the sidebar in headless Chromium against the preview (states, hover, tap, drawer, refresh, dark) |
| `dev/preview.sh` | the landing page on `http://127.0.0.1:8099/` with a fake login and the example JSON, in a container; `?state=warnings`, `stale`, `down` or `guest` for the other cases |
| `dev/shot.sh` | a screenshot of the preview: `dev/shot.sh OUT.png [STATE] [WIDTHxHEIGHT] [light\|dark]` |
| `dev/browser/` | the image with Chromium used by `shot.sh` and the browser tests |

## Gateway

Not part of `setup.sh`; in `gateway/`:

- `caddy/routes/server-status.caddy`: `GET /server-status.json`, login required, served from the
  mount below with `Cache-Control: no-store`. A missing file gives 404 and the sidebar greys out.
- `docker-compose.yml`: `/run/server-status` mounted read-only into the caddy container at
  `/srv/server-status`.
- `authelia/config/configuration.yml`: rule for `^/server-status\.json$`, any logged-in user
  (like `/me`).

After pulling these: `cd gateway && sudo docker compose up -d caddy && sudo docker compose restart authelia`.
