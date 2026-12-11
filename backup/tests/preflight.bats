#!/usr/bin/env bats
# Command line, settings and the checks before anything is done: when one fails, the run must
# stop without deleting, creating or backing up anything, and report down.

load lib/common

setup() {
    make_server "$BATS_TEST_TMPDIR/s"
}

teardown() {
    destroy_server
}

# The staging folder and the data disk as they are before the run, to check nothing was touched.
mark_untouched() {
    mkdir -p "$STAGING"
    echo "previous run" > "$STAGING/marker"
    echo "data" > "$DATA/file"
}
assert_untouched() {
    [ "$(cat "$STAGING/marker")" = "previous run" ] || { echo "staging folder was emptied"; return 1; }
    [ ! -e "$DATA/.snapshots" ] || { echo "a snapshot was taken"; return 1; }
    [ "$(brestic snapshots --json)" = "[]" ] || { echo "a backup was made"; return 1; }
}

@test "an unknown argument: usage, exit 2, nothing done" {
    mark_untouched
    run_backup now
    assert_status 2
    assert_has "usage: server-backup | server-backup restic ARGS"
    assert_untouched
}

@test "no config file: exit 1, says which file" {
    SERVER_BACKUP_CONFIG=$B/nowhere/backup.env run_backup
    assert_status 1
    assert_has "Can't read $B/nowhere/backup.env"
}

@test "restic pass-through: restic with the backup's repository, password and host" {
    run_backup restic cat config
    assert_status 0
    assert_has '"chunker_polynomial"'
    run_backup restic snapshots --json
    [ "$output" = "[]" ]
}

@test "not root: refuses to run" {
    mkdir -m 755 "$B/pub"
    cp "$CONF/backup.env" "$B/pub/"
    chmod 644 "$B/pub/backup.env"
    open_to_users
    mark_untouched
    SERVER_BACKUP_CONFIG=$B/pub/backup.env run setpriv --reuid 65534 --regid 65534 --clear-groups "$SCRIPT"
    assert_status 1
    assert_has "Run as root"
    assert_untouched
}

@test "another run still going: refuses without touching its staging folder" {
    background bash -c "exec 9> /run/server-backup.lock; flock 9; touch '$B/locked'; exec sleep 600"
    wait_for "$B/locked"
    mark_untouched
    run_backup
    assert_status 1
    assert_has "Another backup is still running"
    assert_untouched
}

@test "a missing tool: FAIL before touching anything, down in Kuma" {
    for cmd in restic sqlite3 btrfs docker gzip unshare findmnt curl; do
        rm -rf "$B/bin"
        mkdir "$B/bin"
        for dir in "$SRC/tests/bin" /usr/sbin /usr/bin /sbin /bin; do
            for f in "$dir"/*; do
                name=$(basename "$f")
                [ "$name" = "$cmd" ] || [ -e "$B/bin/$name" ] || ln -s "$f" "$B/bin/$name"
            done
        done
        mark_untouched
        : > "$B/kuma/requests"
        PATH=$B/bin run_backup
        assert_status 1
        assert_line "FAIL    $cmd is not installed"
        assert_untouched
        if [ "$cmd" != curl ]; then
            run kuma_pushes
            [ "$output" = "/api/push/test-token|down|$cmd is not installed" ] || show_output
        fi
    done
}

@test "backup disk not mounted: FAIL, nothing written to the empty folder" {
    mkdir -p "$B/srv/backup-unmounted/staging"
    set_config BACKUP_DISK "$B/srv/backup-unmounted"
    set_config STAGING_DIR "$B/srv/backup-unmounted/staging"
    echo "previous run" > "$B/srv/backup-unmounted/staging/marker"
    run_backup
    assert_status 1
    assert_line "FAIL    $B/srv/backup-unmounted is not mounted"
    [ "$(ls -A "$B/srv/backup-unmounted/staging")" = marker ]
    run kuma_pushes
    [ "$output" = "/api/push/test-token|down|$B/srv/backup-unmounted is not mounted" ] || show_output
}

@test "data disk not mounted: FAIL, no snapshot folder created in the empty folder" {
    mkdir -p "$B/srv/data-unmounted"
    set_config DATA_DISK "$B/srv/data-unmounted"
    mark_untouched
    run_backup
    assert_status 1
    assert_line "FAIL    $B/srv/data-unmounted is not mounted"
    [ -z "$(ls -A "$B/srv/data-unmounted")" ]
    assert_untouched
}

@test "no repository: FAIL, nothing touched" {
    set_config RESTIC_REPOSITORY "$BACKUP/elsewhere"
    mark_untouched
    run_backup
    assert_status 1
    assert_line "FAIL    no restic repository at $BACKUP/elsewhere (run setup.sh)"
    [ "$(cat "$STAGING/marker")" = "previous run" ]
    [ ! -e "$DATA/.snapshots" ]
}

@test "STAGING_DIR outside the backup disk: refused, that folder left alone" {
    mkdir -p "$B/elsewhere"
    echo keep > "$B/elsewhere/file"
    set_config STAGING_DIR "$B/elsewhere"
    run_backup
    assert_status 1
    assert_line "FAIL    STAGING_DIR must be a folder inside $BACKUP"
    [ "$(cat "$B/elsewhere/file")" = keep ]
}

@test "STAGING_DIR = the backup disk itself: refused" {
    set_config STAGING_DIR "$BACKUP"
    run_backup
    assert_status 1
    assert_line "FAIL    STAGING_DIR must be a folder inside $BACKUP"
    [ -f "$REPO/config" ]
}

# The staging folder is deleted at the start of every run: a setting that points it at the
# repository, or out of the backup disk with "..", must not delete the backup or the data.
@test "STAGING_DIR = the repository: refused, the repository kept" {
    set_config STAGING_DIR "$REPO"
    run_backup
    assert_status 1
    assert_line "FAIL    STAGING_DIR must be apart from $REPO"
    [ -f "$REPO/config" ] || { echo "the repository was deleted"; show_output; return 1; }
}

@test "STAGING_DIR inside the repository, or its cache: refused" {
    mkdir -p "$BACKUP/restic-cache"
    echo cached > "$BACKUP/restic-cache/file"
    for staging in "$REPO/data" "$REPO/../restic/keys" "$BACKUP/restic-cache" "$BACKUP/restic-cache/x"; do
        set_config STAGING_DIR "$staging"
        run_backup
        assert_status 1
        assert_has "FAIL    STAGING_DIR must be apart from "
    done
    brestic cat config > /dev/null
    [ "$(cat "$BACKUP/restic-cache/file")" = cached ]
}

@test "STAGING_DIR leading out of the backup disk with ..: refused, nothing deleted" {
    echo "precious" > "$DATA/precious.txt"
    for staging in "$BACKUP/../data" "$BACKUP/x/.." "$BACKUP/.."; do
        set_config STAGING_DIR "$staging"
        run_backup
        assert_status 1
        assert_line "FAIL    STAGING_DIR must be a folder inside $BACKUP"
    done
    [ -f "$DATA/precious.txt" ] || { echo "the data disk was emptied"; show_output; return 1; }
    [ -f "$REPO/config" ]
}

@test "STAGING_DIR through a symlink leading out of the backup disk: refused, nothing deleted" {
    echo "precious" > "$DATA/precious.txt"
    ln -s "$DATA" "$BACKUP/staging-link"
    set_config STAGING_DIR "$BACKUP/staging-link"
    run_backup
    assert_status 1
    assert_line "FAIL    STAGING_DIR must be a folder inside $BACKUP"
    [ -f "$DATA/precious.txt" ]
}

@test "STAGING_DIR written with a trailing slash or ./: accepted" {
    set_config STAGING_DIR "$BACKUP/./staging/"
    run_backup
    assert_status 0
    [ -d "$STAGING/postgres" ]
}
