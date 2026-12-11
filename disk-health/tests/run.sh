#!/bin/bash
# Runs the disk-health tests in a throwaway container.
#
#   disk-health/tests/run.sh                  all tests
#   disk-health/tests/run.sh -f 'scrub'       only tests whose name matches (any bats option works)
#   disk-health/tests/run.sh check.bats       one file
#
# The container sees only this disk-health/ folder (read-only): no disks, not /srv, not the Docker
# socket, and it has no network. smartctl, btrfs and systemctl are fakes answering from fixtures
# (tests/bin, tests/fakebtrfs). It runs privileged for the mounts: tmpfs folders as file systems
# and, in one test, a small Btrfs disk image that gets a real scrub.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
image=disk-health-tests

docker build -q -t "$image" "$here" > /dev/null

files=()
opts=()
for a in "$@"; do
    if [[ $a == *.bats ]]; then files+=("/src/tests/$(basename "$a")"); else opts+=("$a"); fi
done
[ ${#files[@]} -gt 0 ] || files=(/src/tests)

tty=()
[ -t 1 ] && tty=(-t)
exec docker run --rm "${tty[@]}" --privileged --network none \
    -v "$here/..:/src:ro" "$image" bats "${opts[@]}" "${files[@]}"
