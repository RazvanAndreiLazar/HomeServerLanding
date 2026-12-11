# Helpers shared by the server-backup tests.
#
# make_server BASE builds a small server under BASE (exported as $B):
#   $DATA     = $B/srv/data     Btrfs disk image: DATA_DISK
#   $BACKUP   = $B/srv/backup   Btrfs disk image: BACKUP_DISK, holding the restic repository
#   $HOMEDIR  = $B/home         ext4 disk image, like the server's /home
#   $ETCDIR, $ROOTDIR           plain folders, like /etc and /root on the system disk
#   $B/srv/app_dbs -> ../home/srv/app_dbs, as on the server
#   $CONF     backup.env (the shipped backup.env.example plus the test's paths), excludes.txt
#             (the shipped one), the repository password
#   $FAKE_DOCKER  fixtures for the fake docker CLI (tests/bin/docker)
#   $RESTORE  an empty tmpfs to restore into
# plus a stand-in Uptime Kuma. build_server then fills it with mock data. The script runs as on the
# server: as root, with the real restic, sqlite3, btrfs, unshare, findmnt, curl.

SRC=/src
SCRIPT=$SRC/server-backup
LIB=$SRC/tests/lib
MOCK=$LIB/mock_data.py

if [ ! -e /.server-backup-tests ]; then
    echo "These tests mount disks and run as root: start them with backup/tests/run.sh" >&2
    exit 1
fi

# --- the mock server ---------------------------------------------------------------------------

# mount_disk FSTYPE SIZE MOUNTPOINT: a fresh file system in a disk image, mounted.
mount_disk() {
    local fs=$1 size=$2 target=$3 img dev
    img="$B/disks/$(printf '%s' "${target#"$B"/}" | tr / _).img"
    mkdir -p "$B/disks" "$target"
    truncate -s "$size" "$img"
    case $fs in
        btrfs) mkfs.btrfs -q "$img" ;;
        ext4) mkfs.ext4 -q -F "$img" ;;
    esac
    dev=$(losetup -f)
    [ -b "$dev" ] || mknod "$dev" b 7 "${dev#/dev/loop}"
    losetup "$dev" "$img"
    mount "$dev" "$target"
    # Detached by the kernel once unmounted, also when the container stops mid-test.
    losetup -d "$dev"
}

# background CMD...: starts CMD in the background, stopped by destroy_server.
background() {
    "$@" 3>&- > /dev/null 2>&1 &
    echo $! >> "$B/pids"
}

# wait_for FILE: waits up to 30 s for FILE to appear.
wait_for() {
    local i
    for ((i = 0; i < 600; i++)); do
        [ -e "$1" ] && return 0
        sleep 0.05
    done
    echo "timed out waiting for $1" >&2
    return 1
}

make_server() {
    export B=$1
    export DATA=$B/srv/data BACKUP=$B/srv/backup HOMEDIR=$B/home ETCDIR=$B/etc ROOTDIR=$B/root
    export CONF=$B/conf RESTORE=$B/restore FAKE_DOCKER=$B/docker
    export REPO=$BACKUP/restic STAGING=$BACKUP/staging
    export SERVER_BACKUP_CONFIG=$CONF/backup.env
    export PATH="$B/shim:$SRC/tests/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
    mkdir -p "$B" "$ETCDIR" "$ROOTDIR" "$CONF" "$FAKE_DOCKER" "$B/shim" "$B/kuma" "$RESTORE"
    : > "$B/pids"

    mount_disk btrfs 256M "$DATA"
    mount_disk btrfs 384M "$BACKUP"
    mount_disk ext4 128M "$HOMEDIR"
    mount -t tmpfs -o size=1g tmpfs "$RESTORE"
    mkdir -p "$HOMEDIR/srv/app_dbs" "$HOMEDIR/razvan/git"
    ln -s ../home/srv/app_dbs "$B/srv/app_dbs"

    background python3 "$LIB/kuma.py" serve "$B/kuma"
    wait_for "$B/kuma/port"
    export KUMA_PORT
    KUMA_PORT=$(cat "$B/kuma/port")

    cp "$SRC/excludes.txt" "$CONF/excludes.txt"
    head -c 32 /dev/urandom | base64 > "$CONF/restic-password"
    chmod 600 "$CONF/restic-password"
    {
        cat "$SRC/backup.env.example"
        cat << EOF

# --- test settings ---
RESTIC_REPOSITORY=$REPO
RESTIC_PASSWORD_FILE=$CONF/restic-password
RESTIC_CACHE_DIR=$BACKUP/restic-cache
DATA_DISK=$DATA
BACKUP_DISK=$BACKUP
STAGING_DIR=$STAGING
BACKUP_PATHS='$HOMEDIR $ETCDIR $ROOTDIR $B/var/lib/tailscale'
SQLITE_DIRS='$B/srv/app_dbs $HOMEDIR/razvan/git'
CHECK_DAY=0
KUMA_PUSH_URL=http://127.0.0.1:$KUMA_PORT/api/push/test-token
EOF
    } > "$CONF/backup.env"
    chmod 600 "$CONF/backup.env"
    "$SCRIPT" restic init -q > /dev/null
}

# Fills the mock server: files of every kind, SQLite databases, two PostgreSQL containers, Docker's
# storage on /home (data-root) and containerd's bind-mounted from /home, as on the server.
build_server() {
    python3 "$MOCK" server "$B"
    python3 "$MOCK" sqlite "$DATA/vaultwarden/db.sqlite3" --rows 200 --wal-rows 40 --seed 16
    mount -t tmpfs tmpfs "$HOMEDIR/razvan/mnt"                  # another file system
    echo "on another file system" > "$HOMEDIR/razvan/mnt/other-fs.txt"
    mkdir -p /var/lib/containerd
    mount --bind "$HOMEDIR/containerd" /var/lib/containerd
    ln -s home/docker "$B/docker-root"                            # realpath'd by the script
    echo "$B/docker-root" > "$FAKE_DOCKER/root_dir"

    pg_container immich_postgres /var/lib/postgresql/data \
        /etc/localtime /etc/localtime /var/lib/postgresql/data "$DATA/immich/postgres"
    # postgres:18 keeps PGDATA in a version folder below the mount
    pg_container tripjournal-db-1 /var/lib/postgresql/18/docker \
        /var/lib/postgresql "$HOMEDIR/razvan/git/tripjournal/pgdata"
    other_container immich_redis /data "$DATA/immich/redis"
    other_container immich_server /usr/src/app/upload "$DATA/immich/library"
}

# Stops what the test started and unmounts its disks.
destroy_server() {
    [ -n "${B:-}" ] && [ -d "$B" ] || return 0
    local pid m
    while read -r pid; do kill "$pid" 2> /dev/null || true; done < "$B/pids"
    while read -r pid; do
        while kill -0 "$pid" 2> /dev/null; do sleep 0.05; done
    done < "$B/pids"
    for m in $(findmnt -rno TARGET | awk -v b="$B/" \
            'index($0, b) == 1 || $0 == "/var/lib/containerd" || $0 == "/var/lib/docker"' | sort -r); do
        umount "$m" 2> /dev/null || umount -l "$m"
    done
}

# Lets other users reach the test's folders (bats makes them private to root): for the tests that
# run something as another user.
open_to_users() {
    local d=$B
    while [ "$d" != / ]; do
        chmod o+x "$d"
        d=$(dirname "$d")
    done
}

# set_config KEY VALUE: overrides a setting (the config is sourced, the last line wins).
set_config() {
    printf "%s='%s'\n" "$1" "$2" >> "$CONF/backup.env"
}

# --- fake containers ------------------------------------------------------------------------

# pg_container NAME PGDATA [DESTINATION SOURCE]...: a running PostgreSQL container whose
# pg_dumpall succeeds; its dump is $FAKE_DOCKER/containers/NAME/dump.
pg_container() {
    local name=$1 pgdata=$2 c=$FAKE_DOCKER/containers/$1
    shift 2
    mkdir -p "$c"
    printf '%s\n' "PATH=/usr/local/sbin:/usr/local/bin:/usr/bin:/bin" "POSTGRES_USER=app" \
        "PGDATA=$pgdata" "LANG=en_US.utf8" > "$c/env"
    : > "$c/mounts"
    while [ $# -ge 2 ]; do
        printf '%s|%s\n' "$1" "$2" >> "$c/mounts"
        shift 2
    done
    python3 "$MOCK" pg-dump "$c/dump" --seed "$(printf '%s' "$name" | cksum | cut -d' ' -f1)"
}

# other_container NAME [DESTINATION SOURCE]...: a running container that isn't PostgreSQL.
other_container() {
    local c=$FAKE_DOCKER/containers/$1
    shift
    mkdir -p "$c"
    printf '%s\n' "PATH=/usr/bin:/bin" "REDIS_PASSWORD=x" "NOT_PGDATA=/x" > "$c/env"
    : > "$c/mounts"
    while [ $# -ge 2 ]; do
        printf '%s|%s\n' "$1" "$2" >> "$c/mounts"
        shift 2
    done
}

# --- running and checking ---------------------------------------------------------------------

# Runs server-backup with bats' run; the output is also kept in $B/last-run.log.
run_backup() {
    run "$SCRIPT" "$@"
    printf '%s\n' "$output" > "$B/last-run.log"
}

# restic with the backup's settings, through the script's pass-through.
brestic() {
    "$SCRIPT" restic "$@"
}

# Restores the newest snapshot into $RESTORE (emptied first).
restore_latest() {
    find "$RESTORE" -mindepth 1 -delete
    brestic restore latest --target "$RESTORE" > /dev/null
}

manifest() {
    python3 "$LIB/manifest.py" "$@"
}

# same_tree EXPECTED ACTUAL [manifest options]: fails, showing the differences, unless both trees
# hold the same files with the same content and metadata.
same_tree() {
    local a=$1 b=$2
    shift 2
    diff -u --label "$a" --label "$b" <(manifest "$a" "$@") <(manifest "$b" "$@")
}

# same_db A B: fails unless both SQLite databases hold the same schema and rows.
same_db() {
    diff -u --label "$1" --label "$2" <(sqlite3 "file:$1?mode=ro" .dump) \
        <(sqlite3 "file:$2?mode=ro" .dump)
}

# The pushes the stand-in Kuma received, one "path|status|msg" line each.
kuma_pushes() {
    python3 "$LIB/kuma.py" show "$B/kuma"
}

# The newest snapshot as JSON.
latest_snapshot() {
    brestic snapshots --json latest
}

# Assertions on $output, which print the output when they fail.
show_output() {
    printf -- '--- output (status %s):\n%s\n---\n' "${status:-?}" "$output"
}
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
