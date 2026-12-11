#!/usr/bin/env bats
# disk-health scrub PATH: what the monthly scrub timer runs.

load helpers

setup() {
    make_server
}

teardown() {
    destroy_server
    if [ -n "${loop_mnt:-}" ]; then umount "$loop_mnt" 2> /dev/null || true; fi
}

@test "waits for the backup, scrubs with the speed limit, then checks" {
    echo 2 > "$FAKE_SYSTEMD/server-backup.service"     # still running for two looks
    run "$SCRIPT" scrub "$DATA"
    assert_status 0
    assert_line "wait    server-backup.service is running"
    assert_line "scrub   $DATA (at most 100M/s)"
    assert_line "done    all ok"
    grep -qxF "scrub start -B -d --limit 100M $DATA" "$FAKE_BTRFS/calls.log"
    [ "$(grep -c 'is-active -q server-backup.service' "$FAKE_SYSTEMD/calls.log")" = 3 ]
}

@test "gives up waiting after WAIT_MAX_HOURS" {
    set_config WAIT_MAX_HOURS 0
    echo 1000 > "$FAKE_SYSTEMD/server-backup.service"
    run "$SCRIPT" scrub "$DATA"
    assert_line "note    server-backup.service still running after 0 h, scrubbing anyway"
    grep -q "^scrub start " "$FAKE_BTRFS/calls.log"
}

@test "no limit when SCRUB_LIMIT is empty" {
    set_config SCRUB_LIMIT ""
    run "$SCRIPT" scrub "$DATA"
    grep -qxF "scrub start -B -d $DATA" "$FAKE_BTRFS/calls.log"
}

@test "only file systems from the settings, and only when mounted" {
    run "$SCRIPT" scrub /
    assert_status 1
    assert_has "usage: disk-health scrub PATH"
    umount "$DATA"
    run "$SCRIPT" scrub "$DATA"
    assert_status 1
    assert_has "$DATA is not mounted"
    [ ! -s "$FAKE_BTRFS/calls.log" ] || ! grep -q "scrub start" "$FAKE_BTRFS/calls.log"
}

@test "real btrfs: a real scrub on a disk image, and the check reads its result" {
    # Without the fake btrfs, the data disk is a real Btrfs image.
    export PATH=${PATH//$SRC\/tests\/fakebtrfs:/}
    umount "$DATA"
    truncate -s 300M "$B/data.img"
    mkfs.btrfs -q "$B/data.img"
    mount -o loop "$B/data.img" "$DATA"
    loop_mnt=$DATA
    head -c 20M /dev/urandom > "$DATA/file"
    sync
    # The backup disk is still answered by the fake btrfs.
    sed -i "s|^$BACKUP .*||" "$CONF"
    run "$SCRIPT" scrub "$DATA"
    assert_status 0
    assert_has "Starting scrub on devid 1 (limit 100.00MiB/s)"
    assert_has "ok      $DATA: no Btrfs errors, last scrub $(date '+%a %b')"
    assert_has "(finished)"
    assert_line "done    all ok"
}
