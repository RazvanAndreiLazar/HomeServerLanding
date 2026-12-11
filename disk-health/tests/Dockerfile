# Test bench for disk-health: the same Debian release as the server, plus bats. Built and run by
# run.sh; nothing of the host is visible inside except disk-health/ (read-only).
# systemd is only here for systemd-analyze and systemd-escape, and smartmontools for smartd to read
# the generated smartd.conf; neither runs as a service.
FROM debian:trixie-slim
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        bats btrfs-progs ca-certificates curl jq mount procps python3 smartmontools systemd util-linux \
    && rm -rf /var/lib/apt/lists/* \
    && touch /.disk-health-tests
