#!/bin/bash
# Installs server-status, the collector behind the landing page's sidebar. Run on the server; safe
# to run again, also after a git pull.
#
#   ./server-status/scripts/setup.sh
#
#   1. checks what it needs: python3, smartctl, btrfs, docker, nvidia-smi, and disk-health's settings
#   2. creates /etc/server-status/server-status.env on the first run (from the example)
#   3. installs /usr/local/sbin/server-status, the tmpfiles rule for /run/server-status and the units
#   4. starts server-status-mark.service (shutdown marker) and server-status.service
#   5. shows the first JSON
#
# The gateway part (Caddy route, mount, Authelia rule) is separate: see server-status/README.md.
# shellcheck disable=SC2034  # skeleton: used once the steps below are written
set -euo pipefail
[ "$EUID" -eq 0 ] || exec sudo "$0" "$@"

here="$(cd "$(dirname "$0")/.." && pwd)"
etc=/etc/server-status
config=$etc/server-status.env

echo "server-status/scripts/setup.sh is not ready yet: the collector is a skeleton." >&2
exit 1

# --- 1. requirements -------------------------------------------------------------------------------
# TODO

# --- 2. settings -----------------------------------------------------------------------------------
# TODO: install -d -m 755 "$etc"; install -m 644 "$here/server-status.env.example" "$config" if missing

# --- 3. files --------------------------------------------------------------------------------------
# TODO: install -m 755 "$here/server-status" /usr/local/sbin/server-status
#       install -m 644 "$here/tmpfiles/server-status.conf" /etc/tmpfiles.d/; systemd-tmpfiles --create
#       install -m 644 "$here"/systemd/*.service /etc/systemd/system/; systemctl daemon-reload

# --- 4. start --------------------------------------------------------------------------------------
# TODO: systemctl enable --now server-status-mark.service server-status.service

# --- 5. check --------------------------------------------------------------------------------------
# TODO: show /run/server-status/status.json
