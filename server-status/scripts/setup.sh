#!/bin/bash
# Installs server-status, the collector behind the landing page's sidebar. Run on the server; safe
# to run again, also after changing /etc/server-status/server-status.env or after a git pull.
#
#   ./server-status/scripts/setup.sh
#
#   1. checks what it needs: python3 and disk-health's settings (required); smartctl, btrfs,
#      docker, nvidia-smi and the CPU's energy counter (without them those values stay empty)
#   2. creates /etc/server-status/server-status.env on the first run (from the example) and checks
#      the fan chip and network interfaces it names
#   3. installs /usr/local/sbin/server-status, the tmpfiles rule for /run/server-status and the units
#   4. starts server-status-mark.service (shutdown marker) and (re)starts server-status.service
#   5. shows a summary of the first JSON
#
# The gateway part (Caddy route, mount, Authelia rule) is in gateway/: see server-status/README.md.
set -euo pipefail
[ "$EUID" -eq 0 ] || exec sudo "$0" "$@"

here="$(cd "$(dirname "$0")/.." && pwd)"
etc=/etc/server-status
config=$etc/server-status.env
json=/run/server-status/status.json

# --- 1. requirements -------------------------------------------------------------------------------
command -v python3 > /dev/null || { echo "FAIL    python3 is missing" >&2; exit 1; }
echo "ok      $(python3 --version)"
for cmd in smartctl btrfs docker nvidia-smi; do
    if command -v "$cmd" > /dev/null; then
        echo "ok      $cmd"
    else
        echo "warn    $cmd not found: the values it gives stay empty in the sidebar"
    fi
done
if [ -r /sys/class/powercap/intel-rapl:0/energy_uj ]; then
    echo "ok      CPU energy counter (RAPL)"
else
    echo "warn    no CPU energy counter (/sys/class/powercap/intel-rapl:0): no power estimate"
fi

# --- 2. settings -----------------------------------------------------------------------------------
install -d -m 755 "$etc"
if [ ! -f "$config" ]; then
    install -m 644 "$here/server-status.env.example" "$config"
    echo "ok      $config created from the example; check the fan names and labels in it"
else
    echo "keep    $config"
fi
# shellcheck source=/dev/null
. "$config"
dh=${DISK_HEALTH_CONFIG:-/etc/disk-health/disk-health.env}
if [ ! -r "$dh" ]; then
    echo "FAIL    $dh not found: install disk-health first (disk-health/scripts/setup.sh);" >&2
    echo "        server-status takes the disks and their temperature levels from it" >&2
    exit 1
fi
echo "ok      disks from $dh"
chip=${FAN_CHIP:-}
found=""
for f in /sys/class/hwmon/hwmon*/name; do
    name=$(cat "$f" 2> /dev/null) || continue
    if [ "$name" = "$chip" ] || [[ $name == "${chip}_"* ]]; then found=$name; fi
done
if [ -n "$chip" ] && [ -n "$found" ]; then
    echo "ok      fans from $found"
else
    echo "warn    no fan sensor chip named '$chip' (FAN_CHIP): fans stay empty"
fi
for key in NET_TOTAL NET_TAILSCALE; do
    iface=${!key:-}
    if [ -n "$iface" ] && [ ! -e "/sys/class/net/$iface" ]; then
        echo "warn    no network interface $iface ($key): that line is left out"
    fi
done

# --- 3. files --------------------------------------------------------------------------------------
install -m 755 "$here/server-status" /usr/local/sbin/server-status
install -m 644 "$here/tmpfiles/server-status.conf" /etc/tmpfiles.d/server-status.conf
systemd-tmpfiles --create /etc/tmpfiles.d/server-status.conf
install -m 644 "$here/systemd/server-status.service" "$here/systemd/server-status-mark.service" \
    /etc/systemd/system/
systemctl daemon-reload
echo "ok      /usr/local/sbin/server-status, /etc/tmpfiles.d/server-status.conf, units"

# --- 4. start --------------------------------------------------------------------------------------
# The marker unit runs mark-boot once; at the first install the last shutdown is "unknown".
systemctl enable --now server-status-mark.service
systemctl enable server-status.service
rm -f "$json"
systemctl restart server-status.service
echo "ok      server-status-mark.service, server-status.service"

# --- 5. check --------------------------------------------------------------------------------------
for _ in $(seq 30); do
    [ -s "$json" ] && break
    sleep 1
done
if [ ! -s "$json" ]; then
    echo "FAIL    no $json after 30 s; see: journalctl -u server-status -n 50" >&2
    exit 1
fi
sleep 6     # a second round, so loads and rates are filled in
echo
echo "First values ($json):"
python3 - "$json" << 'EOF'
import json, sys

d = json.load(open(sys.argv[1]))
v = lambda x, unit="": "–" if x is None else f"{x}{unit}"
print(f"  worst: {d['worst']}, warnings: {d['counts']['warn']}, critical: {d['counts']['crit']}")
for h in d["hardware"]:
    t = h["temp_c"]
    temp = "asleep" if h.get("asleep") else "–" if not t or t["v"] is None else f"{t['v']} °C"
    print(f"  {h['label']:10} {temp}")
print("  fans:      ", ", ".join(f"{f['label']} {v(f['rpm'], ' rpm')} {v(f['mode'])}" for f in d["fans"]) or "none")
print("  power:     ", v(d["power"]["now_w"], " W"))
print("  free:      ", ", ".join(f"{f['label']} {v(f['free_pct'], '%')}" for f in d["filesystems"] or []) or "–")
c = d["containers"]
print("  containers:", f"{c['running']} of {c['total']} running" if c else "–")
for k in ("backup", "disk_health"):
    print(f"  {k + ':':11} {v(d[k]['result'])} ({d[k]['level']})")
EOF

echo
echo "Next (see server-status/README.md):"
echo "  - The gateway serves the JSON to logged-in users. After pulling its changes:"
echo "      cd gateway && sudo docker compose up -d caddy && sudo docker compose restart authelia"
echo "    (recreates caddy with the new mount and route; authelia reads its new rule)"
echo "  - Full JSON: sudo server-status once    Logs: journalctl -u server-status"
