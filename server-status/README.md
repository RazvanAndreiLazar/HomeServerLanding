# Server status

The values behind the landing page's **server status sidebar**: runtime, power and energy,
temperatures, fans, loads, memory, network, free space, backup, disk health, containers. A
collector writes them as JSON every 5 s; Caddy serves the file to logged-in users only; the page
(`web/assets/status.js`) shows it. Decisions and design: [docs/monitoring-sidebar.md](../docs/monitoring-sidebar.md).

**Status: skeleton.** The structure is in place; the data sources, the sidebar's rendering and
`setup.sh` are not written yet.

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
| `dev/preview.sh` | the landing page on `http://127.0.0.1:8099/` with a fake login and the example JSON, in a container |

## Gateway (to do, not part of setup.sh)

- `gateway/caddy/routes/server-status.caddy`: `handle /server-status.json`, `import protected`,
  files from the mount below, `Cache-Control: no-store`.
- `gateway/docker-compose.yml`: mount `/run/server-status` read-only into the caddy container.
- `gateway/authelia/config/configuration.yml`: rule for `^/server-status\.json$`, any logged-in user
  (like `/me`).
- `web/index.html`: `status.css`, `status.js`, the `<aside id="status" hidden>` and the wrapper
  that puts it beside the tiles.
