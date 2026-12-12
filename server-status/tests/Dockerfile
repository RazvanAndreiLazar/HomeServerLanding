# Test bench for server-status: the same Debian release as the server. Built and run by run.sh;
# nothing of the host is visible inside except server-status/ (read-only). The commands the
# collector calls (nvidia-smi, smartctl, btrfs, docker, systemctl) are fakes in tests/bin, and
# /sys and /proc are fake trees in tests/fixtures.
FROM debian:trixie-slim
RUN apt-get update \
    && apt-get install -y --no-install-recommends python3 pyflakes3 shellcheck \
    && rm -rf /var/lib/apt/lists/*
