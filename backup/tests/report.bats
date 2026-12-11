#!/usr/bin/env bats
# How a run reports: the exit code (the unit's state), the summary line, and the Uptime Kuma push.
# Also the leave-outs that come from the settings (excludes.txt, BACKUP_PATHS).

load lib/common

setup() {
    make_server "$BATS_TEST_TMPDIR/s"
    echo "$HOMEDIR/docker" > "$FAKE_DOCKER/root_dir"
    mkdir -p "$DATA/photos" "$DATA/.cache"
    echo photo > "$DATA/photos/a.jpg"
    echo cache > "$DATA/.cache/x"
}

teardown() {
    destroy_server
}

@test "several problems: down, with the first one and how many more" {
    set_config SQLITE_DIRS "$B/gone1 $B/gone2"
    set_config DISK_WARN_PERCENT 0
    run_backup
    assert_status 1
    assert_line "done    with problems, see the FAIL lines"
    assert_line "FAIL    $BACKUP is $(df --output=pcent "$BACKUP" | tail -n 1 | tr -dc 0-9)% full"
    run kuma_pushes
    [ "$output" = "/api/push/test-token|down|SQLITE_DIRS: $B/gone1 doesn't exist (and 2 more)" ] \
        || show_output
}

@test "backup disk above DISK_WARN_PERCENT: FAIL, but the backup is made" {
    set_config DISK_WARN_PERCENT 1
    run_backup
    assert_status 1
    assert_has "FAIL    $BACKUP is "
    assert_line "ok      restic backup"
}

@test "a push URL copied with its query string: the query is replaced" {
    set_config KUMA_PUSH_URL "http://127.0.0.1:$KUMA_PORT/api/push/abc?status=up&msg=OK&ping="
    run_backup
    assert_status 0
    run kuma_pushes
    [ "$output" = "/api/push/abc|up|OK" ] || show_output
}

@test "Kuma unreachable: noted, the run still counts as ok" {
    set_config KUMA_PUSH_URL "http://127.0.0.1:9/api/push/abc"
    run_backup
    assert_status 0
    assert_line "note    Kuma push failed"
}

@test "no push URL: no push" {
    set_config KUMA_PUSH_URL ""
    run_backup
    assert_status 0
    [ ! -s "$B/kuma/requests" ]
}

@test "stopped by systemd (SIGTERM) during the backup: down in Kuma" {
    # restic hangs (say, a disk stalls) until the unit is stopped
    printf '#!/bin/bash\nif [ "$1" = backup ]; then touch %q; exec -a %q sleep 600; fi\nexec /usr/bin/restic "$@"\n' \
        "$B/restic-started" "$B/hung-restic" > "$B/shim/restic"
    chmod +x "$B/shim/restic"
    "$SCRIPT" > "$B/last-run.log" 2>&1 3>&- &
    pid=$!
    echo "$pid" >> "$B/pids"
    wait_for "$B/restic-started"
    # systemd stops a unit by sending SIGTERM to all its processes
    kill -TERM "$pid"
    pkill -TERM -f "^$B/hung-restic"
    wait "$pid" && status=0 || status=$?
    output=$(cat "$B/last-run.log")
    [ "$status" -ne 0 ] || show_output
    run kuma_pushes
    [[ $output == "/api/push/test-token|down|"* ]] || show_output
}

@test "a broken setting that stops the script: still reported as down" {
    set_config LOCAL_SNAPSHOTS "seven"
    run_backup
    assert_status 1
    run kuma_pushes
    [ "$output" = "/api/push/test-token|down|stopped unexpectedly (exit code 1)" ] || show_output
}

@test "no excludes.txt: runs, leaving out only the automatic leave-outs" {
    rm "$CONF/excludes.txt"
    run_backup
    assert_status 0
    restore_latest
    [ -f "$RESTORE$DATA/.cache/x" ]
}

@test "BACKUP_PATHS: a symlink is backed up at its real path, a missing path is skipped" {
    mkdir -p "$B/real/tailscale"
    echo state > "$B/real/tailscale/tailscaled.state"
    ln -s real/tailscale "$B/tailscale-link"
    set_config BACKUP_PATHS "$B/tailscale-link $B/missing"
    run_backup
    assert_status 0
    assert_line "note    $B/missing doesn't exist, skipped"
    restore_latest
    [ "$(cat "$RESTORE$B/real/tailscale/tailscaled.state")" = state ]
}
