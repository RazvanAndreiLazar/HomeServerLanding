#!/usr/bin/env bats
# SQLite databases under SQLITE_DIRS (not on Btrfs, so not snapshotted): copied with
# sqlite3 .backup while the apps run, checked, and the live files left out. A database that
# can't be copied is backed up as it is, and the run reports it.

load lib/common

setup() {
    make_server "$BATS_TEST_TMPDIR/s"
    echo "$HOMEDIR/docker" > "$FAKE_DOCKER/root_dir"
    APPS=$HOMEDIR/srv/app_dbs
    python3 "$MOCK" sqlite "$APPS/good/good.db" --rows 50
}

teardown() {
    destroy_server
}

copy_of() {
    echo "$STAGING/sqlite$1"
}

@test "every SQLite file name pattern is copied: .db .db3 .sqlite .sqlite3" {
    for ext in db3 sqlite sqlite3; do
        python3 "$MOCK" sqlite "$APPS/ext/file.$ext" --rows 10 --journal delete
    done
    run_backup
    assert_status 0
    assert_line "ok      4 SQLite database(s) copied"
    for f in "$APPS/good/good.db" "$APPS"/ext/file.*; do
        same_db "$f" "$(copy_of "$f")"
    done
}

@test "a damaged database: FAIL, the live file is backed up instead, the others still copied" {
    python3 "$MOCK" sqlite "$APPS/broken/broken.db" --rows 300 --journal delete
    # Garbage over a few pages after the header: still opens, but its tables are damaged
    python3 -c 'import sys; f=open(sys.argv[1], "r+b"); f.seek(4096 * 3); f.write(b"\xa5" * 4096 * 4)' \
        "$APPS/broken/broken.db"
    run_backup
    assert_status 1
    assert_line "FAIL    SQLite copy of $APPS/broken/broken.db failed (the live file is backed up instead)"
    assert_line "ok      sqlite $APPS/good/good.db"
    [ ! -e "$(copy_of "$APPS/broken/broken.db")" ]
    restore_latest
    cmp "$APPS/broken/broken.db" "$RESTORE$APPS/broken/broken.db"
    [ ! -e "$RESTORE$APPS/good/good.db" ]
    same_db "$APPS/good/good.db" "$RESTORE$(copy_of "$APPS/good/good.db")"
}

@test "a quote in the file name: FAIL, the live file is backed up instead" {
    python3 "$MOCK" sqlite "$APPS/odd/it's.db" --rows 10 --journal delete
    run_backup
    assert_status 1
    assert_line "FAIL    SQLite: can't copy $APPS/odd/it's.db (quote in the name)"
    restore_latest
    cmp "$APPS/odd/it's.db" "$RESTORE$APPS/odd/it's.db"
}

@test "a SQLITE_DIRS folder that doesn't exist: FAIL, the other folders still copied" {
    set_config SQLITE_DIRS "$B/srv/gone $B/srv/app_dbs"
    run_backup
    assert_status 1
    assert_line "FAIL    SQLITE_DIRS: $B/srv/gone doesn't exist"
    assert_line "ok      sqlite $APPS/good/good.db"
}

@test "an app writing all through the backup: the copy is whole and consistent" {
    python3 "$MOCK" sqlite "$APPS/busy/busy.db" --rows 100
    mkdir "$B/writer"
    background python3 "$MOCK" writer "$B/writer" "$APPS/busy/busy.db"
    wait_for "$B/writer/ready"
    run_backup
    touch "$B/writer/stop"
    wait_for "$B/writer/rows"
    assert_status 0
    copy=$(copy_of "$APPS/busy/busy.db")
    [ "$(sqlite3 "$copy" 'PRAGMA integrity_check')" = ok ]
    n=$(sqlite3 "$copy" 'SELECT count(*) FROM items')
    [ "$n" -ge 300 ]                                        # all rows from before the run
    [ "$(sqlite3 "$copy" 'SELECT max(id) FROM items')" = "$n" ]   # no gaps: a moment's state
    diff <(sqlite3 "$copy" "SELECT * FROM items ORDER BY id") \
        <(sqlite3 "file:$APPS/busy/busy.db?mode=ro" "SELECT * FROM items WHERE id <= $n ORDER BY id")
}

@test "an app holding a write lock for a few seconds: the copy waits for it" {
    python3 "$MOCK" sqlite "$APPS/locked/locked.db" --rows 40 --journal delete
    mkdir "$B/lock"
    background python3 "$MOCK" lock "$B/lock" "$APPS/locked/locked.db" 4
    wait_for "$B/lock/locked"
    run_backup
    assert_status 0
    [ "$(sqlite3 "$(copy_of "$APPS/locked/locked.db")" 'SELECT count(*) FROM items')" = 41 ]
}

# An app that was stopped uncleanly (crash, docker kill, power cut) leaves recent rows in the WAL.
# The copy must have them, and the backup must not change the app's files: only read them.
@test "rows left in the WAL by a crashed app: copied, and the database and WAL are left as they were" {
    python3 "$MOCK" sqlite "$APPS/crashed/app.db" --rows 100 --wal-rows 30 --uid 1000 --gid 1000
    sha256sum "$APPS/crashed/app.db" "$APPS/crashed/app.db-wal" > "$B/sums"
    run_backup
    assert_status 0
    [ "$(sqlite3 "$(copy_of "$APPS/crashed/app.db")" 'SELECT count(*) FROM items')" = 130 ]
    sha256sum -c "$B/sums"
}

@test "a stopped app's database: unchanged, and anything left next to it is usable by the app" {
    mkdir -p "$APPS/stopped"
    chown 1000:1000 "$APPS/stopped"
    python3 "$MOCK" sqlite "$APPS/stopped/app.db" --rows 60 --uid 1000 --gid 1000 --mode 640
    sha256sum "$APPS/stopped/app.db" > "$B/sums"
    run_backup
    assert_status 0
    sha256sum -c "$B/sums"
    same_db "$APPS/stopped/app.db" "$(copy_of "$APPS/stopped/app.db")"
    for f in "$APPS/stopped"/*; do
        [ "$(stat -c '%u:%g %a' "$f")" = "1000:1000 640" ] || { ls -ln "$APPS/stopped"; return 1; }
    done
    # The app, starting again as its own user, can write
    open_to_users
    setpriv --reuid 1000 --regid 1000 --clear-groups \
        sqlite3 "$APPS/stopped/app.db" "INSERT INTO items (name) VALUES ('after the backup')"
}

# A crash in the middle of a transaction, with a rollback journal: SQLite must roll it back before
# reading, which a read-only copy can't do. So the database is backed up as it is, with its
# journal, and rolled back when opened after a restore.
@test "a crashed app's rollback journal: FAIL, database and journal backed up untouched" {
    python3 "$MOCK" sqlite "$APPS/torn/app.db" --rows 200 --journal delete
    python3 -c '
import os, sqlite3, sys
c = sqlite3.connect(sys.argv[1], isolation_level=None)
c.execute("PRAGMA cache_size=1")            # spill the change into the database file
c.execute("BEGIN")
c.execute("UPDATE items SET name = ?", ("half-written",))
os._exit(0)' "$APPS/torn/app.db"
    [ -s "$APPS/torn/app.db-journal" ]
    sha256sum "$APPS/torn/app.db" "$APPS/torn/app.db-journal" > "$B/sums"
    run_backup
    assert_status 1
    assert_line "FAIL    SQLite copy of $APPS/torn/app.db failed (the live file is backed up instead)"
    sha256sum -c "$B/sums"
    [ ! -e "$(copy_of "$APPS/torn/app.db")" ]
    restore_latest
    cmp "$APPS/torn/app.db-journal" "$RESTORE$APPS/torn/app.db-journal"
    [ "$(sqlite3 "$RESTORE$APPS/torn/app.db" "SELECT count(*), sum(name = 'half-written') FROM items")" = "200|0" ]
}
