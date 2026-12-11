#!/usr/bin/env bats
# restic's side: the retention (forget --prune) of the nightly snapshots, the weekly read-back
# check, and what happens when restic itself fails.

load lib/common

setup() {
    make_server "$BATS_TEST_TMPDIR/s"
    echo "$HOMEDIR/docker" > "$FAKE_DOCKER/root_dir"
    mkdir -p "$DATA/photos" "$B/old"
    echo photo > "$DATA/photos/a.jpg"
    echo "an older version" > "$B/old/file"
}

teardown() {
    destroy_server
}

# fake_snapshot TIME HOST TAG: a snapshot as an earlier run (or someone by hand) made it.
fake_snapshot() {
    brestic backup -q --time "$1" --host "$2" --tag "$3" "$B/old" > /dev/null
}

# Lists the snapshots of all hosts as "date host tags", oldest first. (RESTIC_HOST from the config
# would limit the list to this host's.)
snapshot_list() {
    (set -a; . "$CONF/backup.env"; unset RESTIC_HOST; restic snapshots --json) | python3 -c '
import json, sys
for s in sorted(json.load(sys.stdin), key=lambda s: s["time"]):
    print(s["time"][:10], s["hostname"], ",".join(s.get("tags", [])))'
}

@test "retention: forget --prune keeps what KEEP_* say, only for this host's nightly snapshots" {
    for t in 2026-01-10 2026-01-20 2026-02-05 2026-02-25; do fake_snapshot "$t 04:00:00" server nightly; done
    fake_snapshot "2025-06-01 12:00:00" server before-upgrade
    fake_snapshot "2025-06-01 04:00:00" laptop nightly
    set_config KEEP_DAILY 1
    set_config KEEP_WEEKLY 0
    set_config KEEP_MONTHLY 2
    run_backup
    assert_status 0
    assert_line "ok      retention applied"
    run snapshot_list
    expected="2025-06-01 laptop nightly
2025-06-01 server before-upgrade
2026-02-25 server nightly
$(date +%F) server nightly"
    [ "$output" = "$expected" ] || { echo "expected:"; echo "$expected"; show_output; return 1; }
    # Pruned: the forgotten snapshots' data is gone from the repository, and what is left is whole
    brestic check --read-data > /dev/null
}

@test "CHECK_DAY: the read-back check runs on that day of the week only" {
    set_config CHECK_DAY "$(( $(date +%u) % 7 + 1 ))"         # tomorrow
    run_backup
    assert_status 0
    refute_has "restic check"
    set_config CHECK_DAY "$(date +%u)"
    set_config CHECK_SUBSET 50%
    run_backup
    assert_status 0
    assert_line "ok      restic check (50% of the data read back)"
}

@test "a damaged repository: the check reports it" {
    run_backup
    assert_status 0
    # Flip bytes in the middle of the largest data file of the repository
    pack=$(find "$REPO/data" -type f -printf '%s %p\n' | sort -n | tail -n 1 | cut -d' ' -f2)
    chmod u+w "$pack"
    python3 -c 'import os,sys; f=open(sys.argv[1], "r+b"); n=os.path.getsize(sys.argv[1]); f.seek(n // 2); f.write(b"\x00" * 64)' "$pack"
    set_config CHECK_DAY "$(date +%u)"
    set_config CHECK_SUBSET 100%
    run_backup
    assert_status 1
    assert_line "FAIL    restic check found problems"
}

@test "a wrong repository password: FAIL with restic's exit code, no retention" {
    fake_snapshot "2026-01-10 04:00:00" server nightly
    head -c 32 /dev/urandom | base64 > "$B/wrong-password"
    set_config RESTIC_PASSWORD_FILE "$B/wrong-password"
    run_backup
    assert_status 1
    assert_has "FAIL    restic backup failed (exit code "
    refute_has "retention applied"
    refute_has "forget/prune failed"
    run kuma_pushes
    [[ $output == "/api/push/test-token|down|restic backup failed (exit code "* ]] || show_output
}

@test "files restic can't read: FAIL, but the snapshot is saved and retention still runs" {
    mkdir -p "$DATA/locked"
    echo secret > "$DATA/locked/file"
    chown -R 1234:1234 "$DATA/locked"
    chmod 000 "$DATA/locked/file"
    echo readable > "$DATA/photos/b.jpg"
    # Root without the right to bypass file permissions: the 000 file can't be read
    run capsh --drop=cap_dac_override,cap_dac_read_search -- -c "$SCRIPT"
    printf '%s\n' "$output" > "$B/last-run.log"
    assert_status 1
    assert_line "FAIL    restic: some files could not be read (journalctl -u server-backup)"
    assert_line "ok      retention applied"
    restore_latest
    [ "$(cat "$RESTORE$DATA/photos/b.jpg")" = readable ]
}
