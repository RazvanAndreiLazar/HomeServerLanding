# Monitoring sidebar: decisions and status

Planning log for the monitoring sidebar on the landing page. Each decision is recorded here when
we make it; open questions stay listed until they are answered.

**Status:** scope and design decisions made (D1–D15), visual design chosen (mock-up D). No open
questions. Implementation not started.

## Decided

### Placement and visibility

| # | Decision |
|---|---|
| D1 | The sidebar sits on the right side of the landing page. |
| D2 | Only logged-in users see it. Guests see the landing page without it. |
| D14 | Windows wider than about 1100 px: the sidebar sits beside the tiles, stays in view while the page scrolls (and scrolls on its own if taller than the window), grouped into short sections (System, Power, Temperatures, Fans, Load, Memory, Network, Storage, Services). Narrower windows (phones): a **"Server status" button** opens it as a drawer sliding in from the right. The button carries a dot in the colour of the worst current level (D11), so a warning shows without opening the drawer. |
| D15 | Visual design: **mock-up D, compact with icons** (about 280 × 450 px). Icons stand in for section headings and most labels. Lines from top to bottom: status facts (running time, last shutdown, restart needed, last backup, disk health, containers) in two columns; power now and energy today / month / year; a table with one row each for CPU, GPU, SSD, data disk and backup disk, and columns for temperature, load, read and write; fans, each with an A (automatic) or M (manual) tag; RAM and swap on one line; network Total and Tailscale on one line; free space per file system. Each value's full description and the reason for its colour show **on hover on desktop and on tap on a phone**. With any warning, a line under the title gives the count of problems and warnings. Warning amber with a diamond, critical red with a circle (D11). It fits on screen, so it doesn't need to scroll on its own as D14 allowed. Mock-ups: the "Server status sidebar mock-ups" canvas in Claude, artboard D. |

### Data

| # | Decision | Why |
|---|---|---|
| D3 | Our own collector: a script on the server writes the current values as JSON, served by Caddy to logged-in users only. | Covers every item. Beszel lacks fan modes, shutdown and reboot flags, backup, disk health and energy, and it is admin-only on another address, so family members couldn't read from it. |
| D4 | Three refresh tiers in the collector. **5 s:** CPU/GPU load, disk read/write, network, CPU/GPU temperatures, fans, power now, RAM/swap. **60 s:** disk temperatures, free space, containers. **1 h:** backup, disk health, reboot required, last shutdown, energy totals. | Loads are averages over the interval: 5 s shows spikes without flicker. The rest changes slowly. |
| D5 | Never wake a sleeping HDD: a disk in standby is skipped and its temperature shown as "asleep". | Waking the disks every minute just to read a temperature would keep them spinning. |
| D6 | The fast tier must not affect the hardware. The GPU is read by one long-running `nvidia-smi` that reports every 5 s, not a new call each time. The JSON file is written to RAM (`/run`), not the SSD. Only the hourly tier writes to disk. | Sensors, `/proc` counters and the CPU's power counter are reads with no side effects. With persistence mode off, each separate `nvidia-smi` call starts the driver up and can briefly lift the GPU out of its idle state. Writing every 5 s to the SSD would mean about 17,000 small writes a day. |
| D7 | The page fetches new values every 5 s while the tab is visible and stops when it's hidden. If the data is older than about 30 s, the sidebar greys out and shows when it was last updated. | Same behaviour as the app status dots. Old numbers never look live. |
| D8 | Power estimate = (CPU + GPU + HDDs + rest) ÷ power supply efficiency. CPU: **measured** (RAPL). GPU: from its load and power state, about 5 W idle (P8) to 75 W. HDDs: from each disk's state, read without waking it, using datasheet values (asleep about 1 W, idle about 4 W, busy about 6 W). Rest (motherboard, RAM, SSD, fans, network card): a fixed 15–20 W. Efficiency about 85%. The fixed values live in the collector's settings. **No calibration for now**, so expect about ±20%. | A plug-in power meter can calibrate the fixed values later (to about ±5–10%) without changing anything else. |
| D9 | Energy totals: power is added up every 5 s in memory and saved hourly as one total per day in a small file under `/var/lib/`. Today, this month and this year are sums of those daily totals. | Survives reboots, keeps per-day values for a possible history later, and loses at most an hour of counting after a crash. |
| D10 | Clean or unclean shutdown: our own marker. A unit writes "running" at boot and "clean" at a normal shutdown or reboot, and the hourly tier saves a "last seen alive" time. If the marker still says "running" at boot, the last shutdown was unclean, shown with its approximate time and how long the server was down. | Simple and independent of the journal's settings (only one boot visible in it when checked) and of login records (changed in Debian 13). |
| D12 | Fans: the collector's settings list which fans to show and name each one. Only listed fans are shown, and a listed fan without a name is shown as "fanN". Each fan's manual/automatic mode comes from the setting with the same number (`pwmN_enable`). For now: fan1 = "CPU", fan2 = "System 1", fan3 = "System 2". fan4 (0 RPM, nothing connected) is not listed. | The names are the usual Gigabyte mapping for this board (B360M D3H), **not verified**. To confirm, check which header each cable is plugged into next time the case is open. Hiding fan4 keeps it from triggering the 0 RPM critical colour. |
| D13 | Network throughput: two lines, each down/up. **Total** from `eno1` (the cable: everything entering or leaving the server) and **Tailscale** from `tailscale0`. Both interface names are settings. Docker's internal interfaces are left out. | Shows how much of the traffic comes through Tailscale (remote app use, exit node). "Tailscale" means through Tailscale, not necessarily from outside the home. Exit-node traffic is counted on both lines. |

### Colour thresholds (D11)

The collector holds the levels in its settings and labels each value normal, warning or critical.
The page only colours it. Normal values stay in plain text, warnings are amber and critical values
red.

| Value | Warning | Critical | Notes |
|---|---|---|---|
| CPU temperature | 75 °C | 85 °C | The CPU reports 82 °C as its "max"; it throttles at 100 °C |
| GPU temperature | 75 °C | 85 °C | The GPU slows itself down at about 97 °C |
| SSD / HDD temperature | 60 / 50 °C | 70 / 55 °C | Read from disk-health's settings file (`*_TEMP_WARN` / `*_TEMP_CRIT`), so they always match the disk alerts |
| CPU load | 90% for over 1 min | — | Brief spikes stay uncoloured |
| GPU load, disk r/w, network, power | — | — | High values here are normal work |
| RAM | 85% | 95% | What apps actually use, not counting the file cache |
| Swap | 50% | 75% | Raised from 25%: swap sits at about 37% in normal use |
| Free space (each file system) | below 15% | below 5% | Btrfs's own free-space estimate on the Btrfs disks (`df` can mislead there) |
| Fans | — | 0 RPM | A fan that normally spins has stopped |
| Last backup | older than 26 h | failed, or older than 50 h | The backup runs daily at 04:00 |
| Disk health | last check older than 26 h, or never ran | disk-health found a problem | Its daily verdict, as is. disk-health has only OK or problem (a temperature above `*_TEMP_WARN` is already a problem), so amber means the verdict is stale |
| Containers | one unhealthy or restarting | one that should run has stopped | |
| Reboot required | yes | — | |
| Last shutdown | unclean, for 7 days | — | Shown without colour after that |

### Contents

| # | Group | Item | Notes |
|---|---|---|---|
| C1 | System | Runtime since last shutdown | |
| C2 | System | Whether the last shutdown was clean | Clean shutdown or a crash/power loss |
| C3 | System | Reboot required | |
| C4 | Power | Estimated power use, now | No wattage sensor on the machine, so this is an estimate (see Facts) |
| C5 | Power | Energy used: today, this month, this year | In kWh, no cost |
| C6 | Temperatures | CPU, GPU, SSD, HDD (data), HDD (backup) | |
| C7 | Fans | fan1, fan2, fan3: speed | Each marked manual or automatic |
| C8 | Load | CPU, GPU | |
| C9 | Load | SSD read/write, HDD read/write | |
| C10 | Memory | RAM and swap use | |
| C11 | Network | Throughput | |
| C12 | Storage | Free space | Five file systems: /, /var, /home, data (`/srv/data`), backup (`/srv/backup`) |
| C13 | Storage | Last backup | |
| C14 | Storage | Disk health | |
| C15 | Services | Container status | |
| C16 | Presentation | Colour thresholds | Values shown in colour when they cross a warning or critical level |

## Not chosen (for now)

Suggested but not taken: CPU load average and clock speed, pending OS updates, Jellyfin
streams/transcodes, Immich job queue, AdGuard query stats, Uptime Kuma monitors down, energy cost,
sparklines, telling a power cut from a crash after an unclean shutdown (from the HDDs'
`Power-Off_Retract_Count`).

Later, maybe: a larger full-screen monitoring dashboard with more information at a glance. The
sidebar stays compact; anything that needs more room goes there.

## Facts found on the server

Checked read-only.

- **Fans:** the motherboard's sensor chip shows fan1–fan3 turning, with fan4 at 0 RPM. Each fan
  has a mode, `pwmN_enable` in `/sys/class/hwmon`: 2 = automatic, 1 = manual. All fans were on
  automatic when checked.
- **CPU:** Intel i5-8400 (6 cores; `context.md` still says i5-750). Temperature from `coretemp`
  (package and per core).
- **CPU power is measured:** the CPU's own energy counter (Intel RAPL,
  `/sys/class/powercap/intel-rapl:0`) gives the package's real power use. Only root can read it.
- **GPU:** GTX 1050 Ti. `nvidia-smi` gives the temperature and load. Its power draw shows as
  N/A, so GPU power has to be estimated. Persistence mode is off, and the GPU idles in P8.
- **Power:** nothing measures the whole machine's power. C4/C5 combine the measured CPU power
  with estimates for the rest. Real totals would need a smart plug with an API.
- **HDDs:** both are 4 TB Seagate disks (data: IronWolf ST4000VN006, backup: SkyHawk
  ST4000VX016).
- **Disks:** `smartctl` isn't installed on the host. disk-health uses it, and so does Beszel's
  agent, which runs in a container. Disks are identified by `/dev/disk/by-id` in disk-health's
  configuration.
- The landing page and everything under `web/` is public and static, so live values need a data
  source behind the login.

## Feasibility (checked 2026-12-12)

All decisions fit; about the size of disk-health to build. Notes for the implementation:

- Collector: one Python script (standard library only) running as a root systemd service, needed
  for RAPL, `btrfs filesystem usage` and the Docker socket.
- Backup and disk-health results come from systemd (`Result`, `ExecMainExitTimestamp`). systemd
  forgets them at reboot, so the collector keeps the last one in its hourly state file.
- Reboot required: `/run/reboot-required`, created by unattended-upgrades' kernel hook (kernel
  updates only).
- `smartctl` and `hdparm` are installed in `/usr/sbin`. `smartctl -n standby` reads a disk's
  temperature without waking it.
- The JSON folder in `/run` is created by tmpfiles.d, not by `RuntimeDirectory=`: systemd would
  delete and recreate that folder whenever the service restarts, leaving Caddy's mount pointing at
  the deleted folder.
- While the long-running `nvidia-smi` runs, it keeps the driver loaded, the same as persistence
  mode. The GPU still idles in P8.
- Containers that "should run" are those with restart policy `always` or `unless-stopped`; one
  stopped with `docker compose stop` shows red until it is removed (`down`).

## Implementation plan

New component `server-status/`, laid out like `disk-health/` and `backup/`: one executable, a
settings example, `scripts/setup.sh`, `systemd/`, `tests/` run in a throwaway container.

| Piece | What | Tool | Where it runs |
|---|---|---|---|
| Collector | Reads every source in the three tiers (D4), works out levels (D11), power (D8) and energy (D9), writes the JSON atomically (`/run/server-status/status.json`) | **Python 3.13, standard library only** (installed on the host; no pip, no venv). Shell would mean many processes every 5 s; Python keeps counters in memory between rounds | root systemd service `server-status.service` (root for RAPL, `smartctl`, `btrfs`, Docker) |
| GPU | One long-running `nvidia-smi --query-gpu=... -l 5`, read line by line in a thread (D6) | `nvidia-smi` | started by the collector |
| Disk sleep and temperature | `smartctl -n standby -j -A` per disk (D5): exits without waking a sleeping disk | `smartctl` (smartmontools, already installed for disk-health) | 60 s tier |
| Btrfs free space | `btrfs filesystem usage -b` (estimated free) on Btrfs file systems, `os.statvfs` elsewhere | `btrfs-progs` | 60 s tier |
| Containers | `docker ps -aq` + `docker inspect`: state, health, restart policy | `docker` CLI | 60 s tier |
| Backup, disk health | `systemctl show` of `server-backup.service` / `disk-health.service`: `Result`, `ExecMainExitTimestamp`; last value kept in the state folder (systemd forgets at reboot) | `systemctl` | 1 h tier |
| Shutdown marker (D10) | `server-status mark-boot` at boot, `server-status mark-clean` at shutdown | oneshot unit `server-status-mark.service` (`RemainAfterExit`) | boot / shutdown |
| JSON folder | `/run/server-status`, made at boot | `tmpfiles.d` (not `RuntimeDirectory=`, see Feasibility) | boot |
| Settings | `/etc/server-status/server-status.env`, same `KEY=value` format as disk-health. Disks and disk temperature levels come from `/etc/disk-health/disk-health.env` | read by the collector | |
| Serving | `GET /server-status.json`, login required | Caddy route file + read-only mount of `/run/server-status` + Authelia rule (any logged-in user, like `/me`) | gateway |
| Sidebar | Fetch every 5 s while visible (D7), render design D, details on hover / tap, drawer on narrow screens (D14) | plain JS + CSS like the rest of `web/` (no build step): `web/assets/status.js`, `web/assets/status.css` | browser |
| Tests | Collector: `unittest` against fake `/sys` and `/proc` trees and fake commands (`nvidia-smi`, `smartctl`, `btrfs`, `docker`, `systemctl`); `pyflakes`; `shellcheck` on `setup.sh` | Docker image `debian:trixie-slim` (as disk-health's tests), nothing of the host visible | `server-status/tests/run.sh` |
| Preview | The landing page with a fake login and `status.example.json`, to work on the sidebar without touching the live gateway | Python `http.server` in a container, bound to `127.0.0.1` | `server-status/dev/preview.sh` |

Not available on the host and not needed there: `bats`, `shellcheck`, `ruff`, `pyflakes`, Caddy
(all used inside containers only). Node 24 is installed for the user but not used: the page has
no build step.

### Order of work

1. JSON contract (`server-status/status.example.json`) and settings (`server-status.env.example`).
2. Collector, source by source, each with its tests.
3. Sidebar against the example JSON in the preview.
4. Gateway: route, mount, Authelia rule. Then install with `setup.sh`.

## Open questions

None.
