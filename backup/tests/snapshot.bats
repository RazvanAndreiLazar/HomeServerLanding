#!/usr/bin/env bats
# The Btrfs snapshot of the data disk: the backup reads the snapshot (one moment) under the data
# disk's own path, falls back to the live folder when there is no snapshot, and keeps the newest
# LOCAL_SNAPSHOTS on the disk. Also: a second run finds the first and stores only the changes.

load lib/common

setup() {
    make_server "$BATS_TEST_TMPDIR/s"
    build_server
}

teardown() {
    destroy_server
}

# What the backup leaves out of the data disk in these tests (see full-run.bats).
LEFT_OUT=(--exclude .snapshots --exclude .cache --exclude .Trash-1000 --exclude lost+found
          --exclude jellyfin/cache --exclude cachedir/junk.bin --exclude immich/postgres)

# restic_hook CODE: runs CODE just before each `restic backup`, inside the script's mount
# namespace, where the data disk's path shows the snapshot.
restic_hook() {
    printf '#!/bin/bash\nif [ "${1:-}" = backup ]; then\n%s\nfi\nexec /usr/bin/restic "$@"\n' "$1" \
        > "$B/shim/restic"
    chmod +x "$B/shim/restic"
}

# old_snapshot NAME: a read-only snapshot in .snapshots, as left by an earlier run.
old_snapshot() {
    mkdir -p -m 700 "$DATA/.snapshots"
    btrfs subvolume snapshot -r "$DATA" "$DATA/.snapshots/$1" > /dev/null
}

local_snapshots() {
    find "$DATA/.snapshots" -mindepth 1 -maxdepth 1 -printf '%f\n' | sort
}

@test "files changed while restic runs: the backup holds them as at the snapshot" {
    mkdir "$B/live"
    mount "$(findmnt -no SOURCE "$DATA")" "$B/live"         # the live data disk, a second time
    restic_hook "
        echo changed > '$B/live/photos/2024/IMG_0002.jpg'
        rm '$B/live/misc/script.sh'
        echo new > '$B/live/misc/added.txt'
        touch '$B/hook-ran'"
    run_backup
    assert_status 0
    [ -e "$B/hook-ran" ]
    [ "$(cat "$DATA/photos/2024/IMG_0002.jpg")" = changed ]   # the live disk did change
    snap=$DATA/.snapshots/$(local_snapshots)
    restore_latest
    same_tree "$snap" "$RESTORE$DATA" "${LEFT_OUT[@]}"
    [ ! -e "$RESTORE$DATA/misc/added.txt" ] && [ -f "$RESTORE$DATA/misc/script.sh" ]
}

@test "data disk not on Btrfs: FAIL, the live folder is backed up instead" {
    umount "$DATA"
    mount -t tmpfs tmpfs "$DATA"
    mkdir -p "$DATA/photos" "$DATA/.cache"
    echo photo > "$DATA/photos/a.jpg"
    echo cache > "$DATA/.cache/x"
    run_backup
    assert_status 1
    assert_line "FAIL    snapshot of $DATA failed: backed up the live folder instead"
    assert_line "ok      restic backup"
    run kuma_pushes
    [ "$output" = "/api/push/test-token|down|snapshot of $DATA failed: backed up the live folder instead" ] \
        || show_output
    restore_latest
    same_tree "$DATA" "$RESTORE$DATA" --exclude .snapshots --exclude .cache
}

@test "keeps the newest LOCAL_SNAPSHOTS snapshots, deletes the older ones, leaves other folders" {
    for d in 01 02 03 04 05; do old_snapshot "2026-01-${d}_040000"; done
    old_snapshot manual-before-upgrade
    mkdir "$DATA/.snapshots/notes"
    set_config LOCAL_SNAPSHOTS 3
    run_backup
    assert_status 0
    run local_snapshots
    [ "${#lines[@]}" -eq 5 ] || show_output
    [ "${lines[0]}" = 2026-01-04_040000 ] && [ "${lines[1]}" = 2026-01-05_040000 ]
    [[ ${lines[2]} == "$(date +%F)_"* ]]
    [ "${lines[3]}" = manual-before-upgrade ] && [ "${lines[4]}" = notes ]
    # The snapshots themselves are never in the backup
    restore_latest
    [ ! -e "$RESTORE$DATA/.snapshots" ]
}

@test "LOCAL_SNAPSHOTS=0: no snapshot is kept, the backup is still made from one" {
    old_snapshot 2026-01-01_040000
    set_config LOCAL_SNAPSHOTS 0
    run_backup
    assert_status 0
    assert_has "ok      snapshot "
    [ -z "$(local_snapshots)" ]
    [ "$(btrfs subvolume list -o "$DATA" | wc -l)" = 0 ]
}

@test "a snapshot that can't be deleted: FAIL" {
    mkdir -p "$DATA/.snapshots/2026-01-01_040000"            # a plain folder, not a snapshot
    set_config LOCAL_SNAPSHOTS 1
    run_backup
    assert_status 1
    assert_line "FAIL    couldn't delete snapshot $DATA/.snapshots/2026-01-01_040000"
}

@test "a second run reads only what changed, and both versions can be restored" {
    run_backup
    assert_status 0
    first=$(latest_snapshot | python3 -c 'import json,sys; print(json.load(sys.stdin)[0]["id"])')
    first_snap=$DATA/.snapshots/$(local_snapshots)

    echo "edited" >> "$DATA/opencloud/users/razvan/files/report.pdf"
    rm "$DATA/photos/2024/IMG_0001.jpg"
    echo "new" > "$DATA/photos/2024/IMG_0003.jpg"
    sleep 1                                                  # snapshot names have seconds
    run_backup
    assert_status 0
    # restic found the first run's files at the same paths, so it only read the changed ones:
    # report.pdf, the new photo and this run's dumps and copies in the staging folder.
    assert_has "using parent snapshot ${first:0:8}"
    changed=$((1 + $(find "$STAGING" -type f | wc -l)))
    grep -Eq "^Files: +1 new, +$changed changed, " <<< "$output" || show_output
    second=$(latest_snapshot | python3 -c 'import json,sys; print(json.load(sys.stdin)[0]["id"])')
    run brestic diff "$first" "$second"
    diff <(grep -F "$DATA/" <<< "$output" | grep -v '/$' | sort) - << EOF
+    $DATA/photos/2024/IMG_0003.jpg
-    $DATA/photos/2024/IMG_0001.jpg
M    $DATA/opencloud/users/razvan/files/report.pdf
EOF

    restore_latest
    same_tree "$DATA" "$RESTORE$DATA" "${LEFT_OUT[@]}"
    find "$RESTORE" -mindepth 1 -delete
    brestic restore "$first" --target "$RESTORE" > /dev/null
    same_tree "$first_snap" "$RESTORE$DATA" "${LEFT_OUT[@]}"
}
