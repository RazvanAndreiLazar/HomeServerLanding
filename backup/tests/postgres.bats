#!/usr/bin/env bats
# PostgreSQL: every running container with PGDATA is dumped with pg_dumpall. A good dump replaces
# the raw database folder in the backup; when a dump fails, the raw folder is backed up instead
# and the run reports the failure.

load lib/common

setup() {
    make_server "$BATS_TEST_TMPDIR/s"
    echo "$HOMEDIR/docker" > "$FAKE_DOCKER/root_dir"
    for name in good bad; do
        mkdir -p "$DATA/$name/pg"
        python3 "$MOCK" pg-dump "$DATA/$name/pg/raw-table" --kb 20
        echo 16 > "$DATA/$name/pg/PG_VERSION"
    done
    pg_container good-db /var/lib/postgresql/data /var/lib/postgresql/data "$DATA/good/pg"
    pg_container bad-db /var/lib/postgresql/data /var/lib/postgresql/data "$DATA/bad/pg"
    # A dump left by an earlier run must not pass for this run's
    mkdir -p "$STAGING/postgres"
    echo "old dump" | gzip > "$STAGING/postgres/bad-db.sql.gz"
}

teardown() {
    destroy_server
}

assert_bad_dump_handled() {
    assert_status 1
    assert_line "FAIL    postgres dump of bad-db failed (its raw folder is backed up instead)"
    assert_has "ok      postgres good-db ("
    assert_line "ok      restic backup"
    [ ! -e "$STAGING/postgres/bad-db.sql.gz" ] && [ ! -e "$STAGING/postgres/bad-db.sql.gz.tmp" ]
    run kuma_pushes
    [ "$output" = "/api/push/test-token|down|postgres dump of bad-db failed (its raw folder is backed up instead)" ] \
        || show_output
    restore_latest
    same_tree "$DATA/bad/pg" "$RESTORE$DATA/bad/pg"                   # raw folder instead
    [ ! -e "$RESTORE$DATA/good/pg" ]                                   # dump instead
    cmp <(gzip -dc "$RESTORE$STAGING/postgres/good-db.sql.gz") "$FAKE_DOCKER/containers/good-db/dump"
    [ ! -e "$RESTORE$STAGING/postgres/bad-db.sql.gz" ]
}

@test "pg_dumpall fails: FAIL, its raw folder is backed up, the other dumps are made" {
    head -c 5000 "$FAKE_DOCKER/containers/bad-db/dump" > "$B/partial"
    mv "$B/partial" "$FAKE_DOCKER/containers/bad-db/dump"
    echo 1 > "$FAKE_DOCKER/containers/bad-db/exit_code"
    run_backup
    assert_bad_dump_handled
}

@test "a dump cut short without an error (no end marker): treated as failed" {
    python3 "$MOCK" pg-dump "$FAKE_DOCKER/containers/bad-db/dump" --incomplete
    run_backup
    assert_bad_dump_handled
}

@test "an empty dump: treated as failed" {
    : > "$FAKE_DOCKER/containers/bad-db/dump"
    run_backup
    assert_bad_dump_handled
}

@test "PGDATA below the mount: only the PGDATA folder is left out" {
    rm -r "$FAKE_DOCKER/containers"/*
    mkdir -p "$DATA/pg18/18/docker" "$DATA/pg18/17/docker"
    echo 18 > "$DATA/pg18/18/docker/PG_VERSION"
    echo "old major version, not the live one" > "$DATA/pg18/17/docker/PG_VERSION"
    pg_container pg18 /var/lib/postgresql/18/docker /var/lib/postgresql "$DATA/pg18"
    run_backup
    assert_status 0
    restore_latest
    [ ! -e "$RESTORE$DATA/pg18/18/docker" ]
    same_tree "$DATA/pg18/17" "$RESTORE$DATA/pg18/17"
}

@test "nested mounts: the deepest one holding PGDATA is the one left out, in any order" {
    rm -r "$FAKE_DOCKER/containers"/*
    mkdir -p "$DATA/outer/data" "$DATA/inner/pgdata" "$DATA/outer2/data" "$DATA/inner2/pgdata"
    echo a > "$DATA/outer/data/x"
    echo b > "$DATA/inner/pgdata/PG_VERSION"
    echo c > "$DATA/inner/other"
    echo a > "$DATA/outer2/data/x"
    echo b > "$DATA/inner2/pgdata/PG_VERSION"
    pg_container deep-last /var/lib/postgresql/data/pgdata \
        /var/lib/postgresql "$DATA/outer" /var/lib/postgresql/data "$DATA/inner"
    pg_container deep-first /var/lib/postgresql/data/pgdata \
        /var/lib/postgresql/data "$DATA/inner2" /var/lib/postgresql "$DATA/outer2"
    run_backup
    assert_status 0
    grep -qxF "$DATA/inner/pgdata" "$STAGING/excludes.generated"
    grep -qxF "$DATA/inner2/pgdata" "$STAGING/excludes.generated"
    restore_latest
    [ ! -e "$RESTORE$DATA/inner/pgdata" ] && [ ! -e "$RESTORE$DATA/inner2/pgdata" ]
    same_tree "$DATA/outer" "$RESTORE$DATA/outer"
    same_tree "$DATA/outer2" "$RESTORE$DATA/outer2"
    [ -f "$RESTORE$DATA/inner/other" ]
}

@test "a mount whose path only starts like PGDATA's isn't taken for it" {
    rm -r "$FAKE_DOCKER/containers"/*
    mkdir -p "$DATA/lookalike"
    echo keep > "$DATA/lookalike/file"
    pg_container lookalike /var/lib/postgresql/data /var/lib/postgres "$DATA/lookalike"
    run_backup
    assert_status 0
    restore_latest
    same_tree "$DATA/lookalike" "$RESTORE$DATA/lookalike"
}

@test "PGDATA in a named volume (no bind mount): dumped, nothing else left out" {
    rm -r "$FAKE_DOCKER/containers"/*
    pg_container volume-db /var/lib/postgresql/data
    run_backup
    assert_status 0
    assert_has "ok      postgres volume-db ("
    cmp <(gzip -dc "$STAGING/postgres/volume-db.sql.gz") "$FAKE_DOCKER/containers/volume-db/dump"
}

@test "docker ps fails: FAIL, the files are still backed up, raw folders included" {
    touch "$FAKE_DOCKER/ps_fails"
    rm "$FAKE_DOCKER/root_dir"                       # the daemon is down
    run_backup
    assert_status 1
    assert_line "FAIL    docker ps failed: no database dumps"
    assert_line "ok      restic backup"
    restore_latest
    same_tree "$DATA/good/pg" "$RESTORE$DATA/good/pg"
    same_tree "$DATA/bad/pg" "$RESTORE$DATA/bad/pg"
}

@test "no containers running: no dumps, all ok" {
    rm -r "$FAKE_DOCKER/containers"/*
    run_backup
    assert_status 0
    [ -z "$(ls -A "$STAGING/postgres")" ]
}
