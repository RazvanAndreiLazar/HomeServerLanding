#!/bin/bash
# Installs the disk health checks. Run on the server; safe to run again, also after changing
# /etc/disk-health/disk-health.env or after a git pull.
#
#   ./disk-health/scripts/setup.sh
#   ./disk-health/scripts/setup.sh --test-alert   only: make smartd send a test alert per disk to Kuma
#
#   1. installs smartmontools, jq and curl if they are missing
#   2. creates /etc/disk-health/disk-health.env on the first run: finds the disks under /,
#      FILESYSTEMS and any other disk, by serial (/dev/disk/by-id), and asks for the Kuma push URL
#   3. writes /etc/smartd.conf from it (self-test schedule, alerts to disk-health), after checking
#      it with smartd, and restarts smartd. Debian's original is kept as /etc/smartd.conf.debian.
#   4. installs disk-health and its timers: the daily check and one monthly scrub per file system
#   5. runs the first check, which takes the disks' current counters as their baseline
set -euo pipefail
[ "$EUID" -eq 0 ] || exec sudo "$0" "$@"

here="$(cd "$(dirname "$0")/.." && pwd)"
etc=/etc/disk-health
config=$etc/disk-health.env

# smartd's own test alert (-M test): one "up" push per disk, with the disk's name in the message.
if [ "${1:-}" = --test-alert ]; then
    [ -x /usr/local/sbin/disk-health ] || { echo "Install first: $0" >&2; exit 1; }
    conf=$(mktemp)
    trap 'rm -f "$conf"' EXIT
    DISK_HEALTH_CONFIG=$config /usr/local/sbin/disk-health smartd-conf | sed 's/^DEFAULT .*/& -M test/' > "$conf"
    smartd -q onecheck -c "$conf" > /dev/null
    echo "ok      sent; Kuma's disk monitor should show \"smartd test alert from the ... disk\" for each disk"
    exit 0
fi

# --- 1. packages ---------------------------------------------------------------
missing=()
command -v smartctl > /dev/null || missing+=(smartmontools)
command -v jq > /dev/null || missing+=(jq)
command -v curl > /dev/null || missing+=(curl)
if [ ${#missing[@]} -gt 0 ]; then
    apt-get install -y "${missing[@]}"
fi
echo "ok      $(smartctl --version | head -n 1 | cut -d' ' -f1-2), $(jq --version)"

# --- 2. settings -----------------------------------------------------------------
# The whole disk under a mount point (sdc for /dev/sdc1), and that disk's stable name.
disk_of() {
    local src
    src=$(findmnt -nvo SOURCE "$1") || return 1
    lsblk -ndo PKNAME "$src" 2> /dev/null | grep . || basename "$src"
}
by_id() {
    local link
    for link in /dev/disk/by-id/ata-* /dev/disk/by-id/nvme-* /dev/disk/by-id/scsi-*; do
        [ -e "$link" ] && [[ $link != *-part* ]] && [[ $link != */nvme-eui.* ]] || continue
        [ "$(readlink -f "$link")" = "/dev/$1" ] && { echo "$link"; return 0; }
    done
    return 1
}
# Replaces the block KEY="..." (one or more lines) in the config with KEY="VALUE".
set_block() {
    local key=$1 value=$2 tmp
    tmp=$(mktemp)
    awk -v key="$key" -v value="$value" '
        skip && /^"/ { skip = 0; next }
        skip { next }
        index($0, key "=\"") == 1 { print key "=\"\n" value "\""; if ($0 !~ /"$/ || $0 == key "=\"") skip = 1; next }
        { print }' "$config" > "$tmp"
    cat "$tmp" > "$config"
    rm -f "$tmp"
}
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

install -d -m 700 "$etc"
if [ ! -f "$config" ]; then
    FILESYSTEMS=$(. "$here/disk-health.env.example"; printf '%s' "$FILESYSTEMS")
    declare -A name_of=() week_of=()
    sysdisk=$(disk_of /)
    name_of[$sysdisk]=system
    fs_paths=()
    w=1
    while read -r path _; do
        [ -n "$path" ] || continue
        if ! mountpoint -q "$path" || [ "$(findmnt -no FSTYPE "$path")" != btrfs ]; then
            echo "skip    $path: not a mounted Btrfs file system"
            continue
        fi
        fs_paths+=("$path")
        k=$(disk_of "$path")
        if [ -z "${week_of[$k]:-}" ]; then
            name_of[$k]=$(basename "$path")
            week_of[$k]=$w
            w=$(( w + 2 > 4 ? 4 : w + 2 ))
        fi
    done <<< "$FILESYSTEMS"
    week_of[$sysdisk]=${week_of[$sysdisk]:-2}

    disks="" filesystems=""
    while read -r k rota; do
        if ! dev=$(by_id "$k"); then
            echo "skip    /dev/$k: no /dev/disk/by-id name"
            continue
        fi
        type=ssd; [ "$rota" = 1 ] && type=hdd
        disks+=$(printf '%-7s %s  %s  %s' "${name_of[$k]:-$k}" "$type" "${week_of[$k]:-4}" "$dev")$'\n'
    done < <(lsblk -dnpo NAME,TYPE,ROTA,RM | awk '$2 == "disk" && $4 == 0 { sub("/dev/", "", $1); print $1, $3 }')
    for path in "${fs_paths[@]}"; do
        k=$(disk_of "$path")
        sw=$(( ${week_of[$k]} + 1 > 4 ? 4 : ${week_of[$k]} + 1 ))
        filesystems+=$(printf '%-12s %s' "$path" "$sw")$'\n'
    done

    echo
    echo "DISKS (name, type, week of the long self-test, device):"
    printf '%s' "$disks" | sed 's/^/  /'
    echo "FILESYSTEMS (mount point, week of the scrub):"
    printf '%s' "$filesystems" | sed 's/^/  /'
    read -rp "Write $config with these? (you can edit it later and run this again) [y/N] " ok
    [[ $ok == [yY]* ]] || { echo "Nothing changed."; exit 1; }

    install -m 600 "$here/disk-health.env.example" "$config"
    set_block DISKS "$disks"
    set_block FILESYSTEMS "$filesystems"
    read -rp "Uptime Kuma push URL (empty: add it later in $config): " url
    [ -z "$url" ] || set_env KUMA_PUSH_URL "${url%%\?*}"
    echo "ok      $config created"
else
    echo "keep    $config"
fi

# --- 3. smartd -------------------------------------------------------------------
install -m 755 "$here/disk-health" /usr/local/sbin/disk-health
install -d /usr/local/lib/disk-health
install -m 755 "$here/smartd-alert" /usr/local/lib/disk-health/smartd-alert

conf=$(mktemp)
trap 'rm -f "$conf"' EXIT
DISK_HEALTH_CONFIG=$config /usr/local/sbin/disk-health smartd-conf > "$conf"
if ! smartd -q showtests -c "$conf" > "$conf.tests" 2>&1; then
    cat "$conf.tests" >&2
    echo "FAIL    smartd doesn't accept the generated config (above); /etc/smartd.conf unchanged" >&2
    rm -f "$conf.tests"
    exit 1
fi
if [ -f /etc/smartd.conf ] && [ ! -f /etc/smartd.conf.debian ] && ! grep -q 'disk-health smartd-conf' /etc/smartd.conf; then
    cp -p /etc/smartd.conf /etc/smartd.conf.debian
    echo "ok      Debian's smartd.conf kept as /etc/smartd.conf.debian"
fi
install -m 644 "$conf" /etc/smartd.conf
systemctl restart smartmontools.service
echo "ok      /etc/smartd.conf, smartd restarted"
echo "        self-tests in the next 90 days (smartd -q showtests):"
grep -E 'will do test .* of type L' "$conf.tests" | sed 's/^/          /' || true
rm -f "$conf.tests"

# --- 4. timers -----------------------------------------------------------------------
install -m 644 "$here/systemd/disk-health.service" "$here/systemd/disk-health.timer" \
    "$here/systemd/disk-scrub@.service" "$here/systemd/disk-scrub@.timer" /etc/systemd/system/
wanted=()
while IFS=$'\t' read -r path cal; do
    unit="disk-scrub@$(systemd-escape -p "$path").timer"
    wanted+=("$unit")
    install -d "/etc/systemd/system/$unit.d"
    printf '[Timer]\nOnCalendar=%s\n' "$cal" > "/etc/systemd/system/$unit.d/schedule.conf"
done < <(DISK_HEALTH_CONFIG=$config /usr/local/sbin/disk-health calendar)
# Scrub timers of file systems no longer in the settings
for dir in /etc/systemd/system/disk-scrub@*.timer.d; do
    [ -d "$dir" ] || continue
    unit=$(basename "$dir" .d)
    [[ " ${wanted[*]} " == *" $unit "* ]] && continue
    systemctl disable --now "$unit" > /dev/null 2>&1 || true
    rm -rf "$dir"
    echo "ok      $unit removed"
done
systemctl daemon-reload
systemctl enable --now disk-health.timer "${wanted[@]}" > /dev/null
echo "ok      /usr/local/sbin/disk-health, disk-health.timer, ${wanted[*]}"
systemctl list-timers disk-health.timer 'disk-scrub@*' --no-pager

# --- 5. first check ----------------------------------------------------------------------
echo
echo "Schedule:"
DISK_HEALTH_CONFIG=$config /usr/local/sbin/disk-health schedule | sed 's/^/  /'
echo
echo "First check:"
/usr/local/sbin/disk-health || true

echo
echo "Next (see disk-health/README.md):"
echo "  - Test that smartd's alerts reach Kuma:  sudo disk-health/scripts/setup.sh --test-alert"
echo "  - Scrub now instead of waiting for the timers (takes minutes while the disks are nearly empty):"
for unit in "${wanted[@]}"; do echo "      sudo systemctl start --no-block ${unit%.timer}.service"; done
