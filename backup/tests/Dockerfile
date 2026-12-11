# Test bench for server-backup: the same Debian release and restic as the server, plus bats.
# Built and run by run.sh; nothing of the host is visible inside except backup/ (read-only).
FROM debian:trixie-slim
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        bats btrfs-progs ca-certificates curl e2fsprogs libcap2-bin mount procps python3 restic \
        sqlite3 util-linux \
    && rm -rf /var/lib/apt/lists/* \
    && touch /.server-backup-tests
