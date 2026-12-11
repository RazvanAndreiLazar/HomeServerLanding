#!/bin/bash
# Installs the nightly backup. Run on the server; safe to run again, also to install a newer
# version of the backup script and the systemd units after a git pull.
#
#   ./backup/scripts/setup.sh
#
#   1. installs restic and sqlite3 if they are missing
#   2. creates /etc/server-backup/ on the first run: backup.env (from backup.env.example, asking
#      for the Kuma push URL), excludes.txt and a random repository password
#   3. creates the restic repository on the backup disk
#   4. installs the backup as /usr/local/sbin/server-backup and starts its timer (daily, 04:00)
# Saving the password off the server and the first run are separate steps (see ../README.md).
set -euo pipefail
[ "$EUID" -eq 0 ] || exec sudo "$0" "$@"

here="$(cd "$(dirname "$0")/.." && pwd)"
repo="$(cd "$here/.." && pwd)"
etc=/etc/server-backup
config=$etc/backup.env

# Replaces KEY=... in the config with KEY='value'.
set_env() {
    local key=$1 value=$2 line tmp
    tmp=$(mktemp)
    while IFS= read -r line || [ -n "$line" ]; do
        if [[ $line == "$key="* ]]; then
            printf "%s='%s'\n" "$key" "$value"
        else
            printf '%s\n' "$line"
        fi
    done < "$config" > "$tmp"
    cat "$tmp" > "$config"
    rm -f "$tmp"
}

# --- 1. packages ---------------------------------------------------------------
missing=()
command -v restic > /dev/null || missing+=(restic)
command -v sqlite3 > /dev/null || missing+=(sqlite3)
if [ ${#missing[@]} -gt 0 ]; then
    apt-get install -y "${missing[@]}"
fi
echo "ok      $(restic version | cut -d' ' -f1-2), sqlite3 $(sqlite3 --version | cut -d' ' -f1)"

# --- 2. settings and password --------------------------------------------------
install -d -m 700 "$etc"
if [ ! -f "$config" ]; then
    install -m 600 "$here/backup.env.example" "$config"
    # The folder holding this repository also holds the git-ignored databases (Authelia's, other projects').
    set_env SQLITE_DIRS "/srv/app_dbs $(dirname "$repo")"
    read -rp "Uptime Kuma push URL (empty: add it later in $config): " url
    [ -z "$url" ] || set_env KUMA_PUSH_URL "${url%%\?*}"
    echo "ok      $config created"
else
    echo "keep    $config"
fi
if [ ! -f "$etc/excludes.txt" ]; then
    install -m 600 "$here/excludes.txt" "$etc/excludes.txt"
    echo "ok      $etc/excludes.txt created"
else
    echo "keep    $etc/excludes.txt"
fi

set -a; . "$config"; set +a

if ! mountpoint -q "$BACKUP_DISK"; then
    echo "FAIL    $BACKUP_DISK is not mounted" >&2
    exit 1
fi
if [ ! -s "$RESTIC_PASSWORD_FILE" ]; then
    if [ -f "$RESTIC_REPOSITORY/config" ]; then
        echo "FAIL    $RESTIC_REPOSITORY exists, but $RESTIC_PASSWORD_FILE is missing: put its password there" >&2
        exit 1
    fi
    (umask 077; openssl rand -base64 32 > "$RESTIC_PASSWORD_FILE")
    echo "ok      password created in $RESTIC_PASSWORD_FILE"
else
    echo "keep    $RESTIC_PASSWORD_FILE"
fi

# --- 3. repository ---------------------------------------------------------------
if [ -f "$RESTIC_REPOSITORY/config" ]; then
    if ! restic cat config > /dev/null; then
        echo "FAIL    $RESTIC_PASSWORD_FILE doesn't open $RESTIC_REPOSITORY" >&2
        exit 1
    fi
    echo "keep    repository $RESTIC_REPOSITORY"
else
    restic init
    echo "ok      repository $RESTIC_REPOSITORY created"
fi

# --- 4. script and timer -----------------------------------------------------------
install -m 755 "$here/server-backup" /usr/local/sbin/server-backup
install -m 644 "$here/systemd/server-backup.service" "$here/systemd/server-backup.timer" /etc/systemd/system/
systemctl daemon-reload
systemctl enable --now server-backup.timer > /dev/null
echo "ok      /usr/local/sbin/server-backup, server-backup.timer"
systemctl list-timers server-backup.timer --no-pager | head -n 2

echo
echo "Next (see backup/README.md):"
echo "  1. Save the password somewhere off this server:  sudo cat $RESTIC_PASSWORD_FILE"
echo "     Without it the backup can't be read."
echo "  2. First run (takes a while):  sudo systemctl start --no-block server-backup; journalctl -fu server-backup"
