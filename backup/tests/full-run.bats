#!/usr/bin/env bats
# One nightly run on a complete mock server, as on the real one: Btrfs data disk, /home on ext4
# with the SQLite apps and Docker's storage, two PostgreSQL containers, apps holding their SQLite
# databases open. Then: was the source only read, and does the restored backup hold exactly the
# data, minus what is meant to be left out?

load lib/common

# What is meant to be missing from the backup, relative to each disk.
DATA_LEFT_OUT=(
    .snapshots                      # the local snapshots
    .cache .Trash-1000 lost+found   # excludes.txt
    jellyfin/cache                  # excludes.txt
    cachedir/junk.bin               # in a folder tagged with CACHEDIR.TAG
    immich/postgres                 # raw PostgreSQL folder: dumped instead
)
HOME_LEFT_OUT=(
    lost+found razvan/.cache razvan/.vscode-server         # excludes.txt
    razvan/mnt/other-fs.txt                                 # on another file system
    docker                                                  # Docker's data-root
    containerd                                              # bind-mounted on /var/lib/containerd
    razvan/git/tripjournal/pgdata/18/docker                 # raw PostgreSQL folder (PGDATA)
    # live SQLite files (copied into the staging folder instead)
    srv/app_dbs/jellyfin/data/{jellyfin,library}.db{,-wal,-shm}
    srv/app_dbs/kuma/kuma.db
    "srv/app_dbs/other/name with spaces.sqlite"
    razvan/git/HomeServerLanding/gateway/authelia/db.sqlite3{,-wal,-shm}
)
SQLITE_DBS=(
    srv/app_dbs/jellyfin/data/jellyfin.db
    srv/app_dbs/jellyfin/data/library.db
    srv/app_dbs/kuma/kuma.db
    "srv/app_dbs/other/name with spaces.sqlite"
    razvan/git/HomeServerLanding/gateway/authelia/db.sqlite3
)
# SQLite's shared-memory index: every reader writes to it, and it is never restored from.
SHM=(
    srv/app_dbs/jellyfin/data/{jellyfin,library}.db-shm
    razvan/git/HomeServerLanding/gateway/authelia/db.sqlite3-shm
)

excludes() {
    local p
    for p in "$@"; do printf -- '--exclude\0%s\0' "$p"; done
}

setup_file() {
    make_server "$BATS_FILE_TMPDIR/s"
    build_server
    set_config CHECK_DAY "$(date +%u)"
    set_config CHECK_SUBSET 100%
    # The apps run: they hold their databases open, with recent rows still in the WAL.
    mkdir -p "$B/app"
    background python3 "$MOCK" app "$B/app" \
        "$HOMEDIR/srv/app_dbs/jellyfin/data/jellyfin.db" \
        "$HOMEDIR/srv/app_dbs/jellyfin/data/library.db" \
        "$HOMEDIR/razvan/git/HomeServerLanding/gateway/authelia/db.sqlite3"
    wait_for "$B/app/ready"

    mkdir -p "$B/before" "$B/after"
    manifest "$DATA" --exclude .snapshots --ignore-mtime . > "$B/before/data"
    xargs -0 python3 "$LIB/manifest.py" "$HOMEDIR" < <(excludes "${SHM[@]}") > "$B/before/home"
    manifest "$ETCDIR" > "$B/before/etc"
    manifest "$ROOTDIR" > "$B/before/root"

    "$SCRIPT" > "$B/run.log" 2>&1
    echo $? > "$B/run.status"

    manifest "$DATA" --exclude .snapshots --ignore-mtime . > "$B/after/data"
    xargs -0 python3 "$LIB/manifest.py" "$HOMEDIR" < <(excludes "${SHM[@]}") > "$B/after/home"
    manifest "$ETCDIR" > "$B/after/etc"
    manifest "$ROOTDIR" > "$B/after/root"

    restore_latest
}

teardown_file() {
    destroy_server
}

setup() {
    output=$(cat "$B/run.log")
    status=$(cat "$B/run.status")
}

@test "the run succeeds and logs every step" {
    assert_status 0
    assert_line "ok      postgres immich_postgres ($(du -h "$STAGING/postgres/immich_postgres.sql.gz" | cut -f1))"
    assert_has "ok      postgres tripjournal-db-1 ("
    for db in "${SQLITE_DBS[@]}"; do assert_line "ok      sqlite $HOMEDIR/$db"; done
    assert_line "ok      5 SQLite database(s) copied"
    assert_has "ok      snapshot $DATA/.snapshots/"
    assert_line "note    $B/var/lib/tailscale doesn't exist, skipped"
    assert_line "ok      restic backup"
    assert_line "ok      retention applied"
    assert_line "ok      restic check (100% of the data read back)"
    assert_has "ok      $BACKUP "
    assert_line "done    all ok"
    refute_has "FAIL"
}

@test "Kuma gets one push: up, OK" {
    run kuma_pushes
    [ "$output" = "/api/push/test-token|up|OK" ] || show_output
}

@test "source data is only read: every file, folder and link is as before" {
    # The data disk's top folder gets .snapshots (the local snapshots), so its time is not compared.
    for d in data home etc root; do
        diff -u "$B/before/$d" "$B/after/$d"
    done
}

@test "the backup disk holds nothing but the repository, its cache and the staging folder" {
    run ls -A "$BACKUP"
    [ "$output" = "$(printf '%s\n' restic restic-cache staging)" ] || show_output
}

@test "the data disk gets one read-only snapshot, identical to the data" {
    run find "$DATA/.snapshots" -mindepth 1 -maxdepth 1
    [ "${#lines[@]}" -eq 1 ] || show_output
    snap=${lines[0]}
    [[ $(basename "$snap") =~ ^20[0-9]{2}-[0-9]{2}-[0-9]{2}_[0-9]{6}$ ]]
    [ "$(stat -c %a "$DATA/.snapshots")" = 700 ]
    [ "$(btrfs property get -ts "$snap" ro)" = "ro=true" ]
    same_tree "$DATA" "$snap" --exclude .snapshots
}

@test "the backup records the data disk at its own path, not the snapshot's" {
    run latest_snapshot
    paths=$(python3 -c 'import json,sys; s=json.load(sys.stdin)[0]; print("\n".join(sorted(s["paths"]) + [s["hostname"], str(s["tags"])]))' <<< "$output")
    expected=$(printf '%s\n' "$DATA" "$ETCDIR" "$HOMEDIR" "$ROOTDIR" "$STAGING" | sort
               printf '%s\n' server "['nightly']")
    [ "$paths" = "$expected" ] || { echo "$paths"; return 1; }
}

@test "restored data disk = the data disk, minus the planned leave-outs" {
    mapfile -d '' args < <(excludes "${DATA_LEFT_OUT[@]}")
    same_tree "$DATA" "$RESTORE$DATA" "${args[@]}"
}

@test "restored /home = /home, minus the planned leave-outs" {
    mapfile -d '' args < <(excludes "${HOME_LEFT_OUT[@]}")
    same_tree "$HOMEDIR" "$RESTORE$HOMEDIR" "${args[@]}"
}

@test "restored /etc and /root = the originals" {
    same_tree "$ETCDIR" "$RESTORE$ETCDIR"
    same_tree "$ROOTDIR" "$RESTORE$ROOTDIR"
}

@test "files that only look like leave-outs are backed up" {
    for f in "$DATA/photos/cache/thumb.jpg" "$DATA/jellyfin/config/system.xml" \
            "$DATA/cachedir/CACHEDIR.TAG" "$HOMEDIR/srv/app_dbs/other/notadb.db" \
            "$HOMEDIR/srv/app_dbs/other/empty.db" "$HOMEDIR/srv/app_dbs/other/data.sqlitedb" \
            "$HOMEDIR/srv/app_dbs/jellyfin/config/system.xml" \
            "$HOMEDIR/razvan/git/tripjournal/pgdata/keep.txt" "$HOMEDIR/razvan/mnt"; do
        [ -e "$RESTORE$f" ] || { echo "not restored: $f"; return 1; }
    done
}

@test "restored PostgreSQL dumps are exactly what pg_dumpall printed" {
    run ls -A "$RESTORE$STAGING/postgres"
    [ "$output" = "$(printf '%s\n' immich_postgres.sql.gz tripjournal-db-1.sql.gz)" ] || show_output
    for c in immich_postgres tripjournal-db-1; do
        cmp <(gzip -dc "$RESTORE$STAGING/postgres/$c.sql.gz") "$FAKE_DOCKER/containers/$c/dump"
        [ "$(stat -c %a "$RESTORE$STAGING/postgres/$c.sql.gz")" = 644 ]
    done
    grep -qxF "exec immich_postgres sh -c pg_dumpall --clean --if-exists -U \"\${POSTGRES_USER:-postgres}\"" \
        "$FAKE_DOCKER/calls.log"
}

@test "only containers with PGDATA are dumped" {
    ! grep -q '^exec immich_redis\|^exec immich_server' "$FAKE_DOCKER/calls.log"
    ! grep -q '^UNEXPECTED' "$FAKE_DOCKER/calls.log"
}

@test "restored SQLite copies hold the live databases' data, rows in the WAL included, with owner and mode" {
    for db in "${SQLITE_DBS[@]}"; do
        live=$HOMEDIR/$db
        copy=$RESTORE$STAGING/sqlite$live
        [ -f "$copy" ] || { echo "no copy of $db"; return 1; }
        [ ! -e "$copy-wal" ] && [ ! -e "$copy-shm" ]
        same_db "$live" "$copy"
        [ "$(sqlite3 "$copy" 'PRAGMA integrity_check')" = ok ]
        [ "$(stat -c '%u:%g %a' "$copy")" = "$(stat -c '%u:%g %a' "$live")" ]
    done
    # The rows the running app has only in its WAL are in the copy
    [ "$(sqlite3 "$RESTORE$STAGING/sqlite$HOMEDIR/srv/app_dbs/jellyfin/data/jellyfin.db" \
        'SELECT count(*) FROM items')" = 450 ]
}

@test "a WAL database on the data disk restores whole, like after a power cut" {
    mkdir "$B/vw" && cp -a "$RESTORE$DATA/vaultwarden/." "$B/vw/"
    [ -f "$B/vw/db.sqlite3-wal" ]
    [ "$(sqlite3 "$B/vw/db.sqlite3" 'PRAGMA integrity_check')" = ok ]
    [ "$(sqlite3 "$B/vw/db.sqlite3" 'SELECT count(*) FROM items')" = 240 ]
}

@test "the repository passes a full check" {
    brestic check --read-data
}

@test "the dumps and copies in the staging folder are private to root" {
    [ "$(stat -c '%u %a' "$STAGING/postgres")" = "0 700" ]
    [ "$(stat -c '%u %a' "$STAGING/sqlite")" = "0 700" ]
}
