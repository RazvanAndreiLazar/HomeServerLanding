# Helpers shared by the disk-health tests.
#
# make_server builds a small server under $B ($BATS_TEST_TMPDIR):
#   three disks: $B/dev/ssd (system), $B/dev/hdd-data (data), $B/dev/hdd-backup (backup), empty
#     files whose SMART data the fake smartctl reads from $FAKE_SMART/<name>.json (from fixtures/)
#   $DATA = $B/srv/data, $BACKUP = $B/srv/backup: tmpfs mounts standing in for the Btrfs disks; the
#     fake btrfs answers for them from $FAKE_BTRFS/<path with _>/{stats,scrub}: no errors, last
#     scrub 3 days ago
#   $CONF: disk-health.env, the shipped example with these disks, file systems and the stand-in Kuma
# The script runs as on the server: as root, with the real jq, curl and date.

SRC=/src
SCRIPT=$SRC/disk-health
FIXTURES=$SRC/tests/fixtures

if [ ! -e /.disk-health-tests ]; then
    echo "These tests mount file systems and run as root: start them with disk-health/tests/run.sh" >&2
    exit 1
fi

make_server() {
    B=$BATS_TEST_TMPDIR
    export DISK_HEALTH_CONFIG=$B/etc/disk-health.env DISK_HEALTH_STATE=$B/state
    export FAKE_SMART=$B/smart FAKE_BTRFS=$B/btrfs FAKE_SYSTEMD=$B/systemd
    export PATH=$SRC/tests/bin:$SRC/tests/fakebtrfs:$PATH
    DATA=$B/srv/data BACKUP=$B/srv/backup CONF=$DISK_HEALTH_CONFIG
    mkdir -p "$B/etc" "$B/dev" "$B/kuma" "$FAKE_SMART" "$FAKE_BTRFS" "$FAKE_SYSTEMD" "$DATA" "$BACKUP"

    touch "$B/dev/ssd" "$B/dev/hdd-data" "$B/dev/hdd-backup"
    cp "$FIXTURES/ssd.json" "$FAKE_SMART/ssd.json"
    jq '.serial_number = "TESTHDD1"' "$FIXTURES/hdd.json" > "$FAKE_SMART/hdd-data.json"
    jq '.serial_number = "TESTHDD2"' "$FIXTURES/hdd.json" > "$FAKE_SMART/hdd-backup.json"

    mount -t tmpfs tmpfs "$DATA"
    mount -t tmpfs tmpfs "$BACKUP"
    for fs in "$DATA" "$BACKUP"; do
        set_stats "$fs" corruption_errs 0
        set_scrub "$fs" "$(date -d '-3 days' '+%a %b %e %H:%M:%S %Y')" finished
    done

    python3 "$SRC/tests/kuma.py" serve "$B/kuma" 3>&- &
    echo $! > "$B/kuma/pid"
    local i
    for i in $(seq 50); do [ -f "$B/kuma/port" ] && break; sleep 0.1; done

    cp "$SRC/disk-health.env.example" "$CONF"
    python3 - "$CONF" "$B" "$(cat "$B/kuma/port")" <<'EOF'
import re, sys
conf, b, port = sys.argv[1:]
s = open(conf).read()
s = re.sub(r'(?ms)^DISKS=".*?^"', f'DISKS="\nsystem  ssd  2  {b}/dev/ssd\ndata    hdd  1  {b}/dev/hdd-data\nbackup  hdd  3  {b}/dev/hdd-backup\n"', s)
s = re.sub(r'(?ms)^FILESYSTEMS=".*?^"', f'FILESYSTEMS="\n{b}/srv/data    2\n{b}/srv/backup  4\n"', s)
s = re.sub(r'(?m)^KUMA_PUSH_URL=.*', f'KUMA_PUSH_URL=http://127.0.0.1:{port}/api/push/test-token', s)
s = re.sub(r'(?m)^WAIT_POLL_SECONDS=.*', 'WAIT_POLL_SECONDS=0', s)
open(conf, "w").write(s)
EOF
}

destroy_server() {
    kill "$(cat "$B/kuma/pid")" 2> /dev/null || true
    umount -R "$DATA" "$BACKUP" 2> /dev/null || true
}

set_config() {   # KEY VALUE
    sed -i "s|^$1=.*|$1='$2'|" "$CONF"
    grep -q "^$1=" "$CONF" || echo "$1='$2'" >> "$CONF"
}

# smart DISK JQ-FILTER: changes what smartctl says about a disk (ssd, hdd-data, hdd-backup).
smart() {
    jq "$2" "$FAKE_SMART/$1.json" > "$FAKE_SMART/$1.json.tmp" && mv "$FAKE_SMART/$1.json.tmp" "$FAKE_SMART/$1.json"
}
set_attr() {     # DISK ID RAW
    smart "$1" "(.ata_smart_attributes.table[] | select(.id == $2) | .raw.value) = $3"
}

# set_stats PATH COUNTER VALUE: btrfs device stats, all counters 0 but this one.
set_stats() {
    local dir="$FAKE_BTRFS/$(printf '%s' "$1" | tr / _)" c v
    mkdir -p "$dir"
    : > "$dir/stats"
    for c in write_io_errs read_io_errs flush_io_errs corruption_errs generation_errs; do
        v=0; [ "$c" = "$2" ] && v=$3
        printf '[/dev/sdz1].%-16s %s\n' "$c" "$v" >> "$dir/stats"
    done
}

# set_scrub PATH STARTED STATUS [COUNTER=N ...]: btrfs scrub status -R of the last scrub.
# STARTED "never": no scrub yet.
set_scrub() {
    local dir="$FAKE_BTRFS/$(printf '%s' "$1" | tr / _)" started=$2 status=$3 c v; shift 3
    mkdir -p "$dir"
    {
        echo "UUID:             a2a9ac5f-4faa-4704-8fe3-3a86f59e6615"
        if [ "$started" = never ]; then
            printf '\tno stats available\n'
        else
            echo "Scrub started:    $started"
            echo "Status:           $status"
            echo "Duration:         0:10:00"
        fi
        for c in data_extents_scrubbed tree_extents_scrubbed data_bytes_scrubbed tree_bytes_scrubbed \
                 read_errors csum_errors verify_errors no_csum csum_discards super_errors malloc_errors \
                 uncorrectable_errors unverified_errors corrected_errors last_physical; do
            v=0
            for a in "$@"; do [ "${a%%=*}" = "$c" ] && v=${a#*=}; done
            printf '\t%s: %s\n' "$c" "$v"
        done
    } > "$dir/scrub"
}

# Pretends the server was restarted (a new boot id in the saved state).
reboot_server() {
    local f
    for f in "$DISK_HEALTH_STATE"/disks/*/power; do sed -i 's/^boot_id .*/boot_id before-reboot/' "$f"; done
}
# Moves the disk's first check back by HOURS (as if installed long ago).
installed_hours_ago() {   # DISK-SERIAL HOURS
    local f="$DISK_HEALTH_STATE/disks/$1/first_hours"
    echo $(( $(cat "$f") - $2 )) > "$f"
}
installed_days_ago() {   # PATH DAYS
    local f="$DISK_HEALTH_STATE/fs/$(printf '%s' "$1" | tr / _)/first_seen"
    echo $(( $(cat "$f") - $2 * 86400 )) > "$f"
}

run_check() {
    run "$SCRIPT" "$@"
}
kuma_pushes() {
    python3 "$SRC/tests/kuma.py" show "$B/kuma"
}
last_push() {
    kuma_pushes | tail -n 1
}

show_output() { printf '%s\n' "$output"; }
assert_status() {
    [ "$status" -eq "$1" ] || { echo "expected exit status $1"; show_output; return 1; }
}
assert_line() {
    grep -qxF -- "$1" <<< "$output" || { echo "missing line: $1"; show_output; return 1; }
}
assert_has() {
    grep -qF -- "$1" <<< "$output" || { echo "missing text: $1"; show_output; return 1; }
}
refute_has() {
    ! grep -qF -- "$1" <<< "$output" || { echo "unexpected text: $1"; show_output; return 1; }
}
assert_push() {
    local p
    p=$(last_push)
    [ "$p" = "$1" ] || { echo "last Kuma push: $p"; echo "expected:       $1"; show_output; return 1; }
}
