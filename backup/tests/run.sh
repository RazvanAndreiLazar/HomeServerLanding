#!/bin/bash
# Runs the server-backup tests in a throwaway container.
#
#   backup/tests/run.sh                  all tests
#   backup/tests/run.sh -f 'postgres'    only tests whose name matches (any bats option works)
#   backup/tests/run.sh sqlite.bats      one file
#
# The container sees only this backup/ folder (read-only): not /srv, not /home, not the Docker
# socket, and it has no network. The script's docker calls go to a fake docker CLI. It runs
# privileged because the tests mount small Btrfs and ext4 disk images (loop devices) to take real
# snapshots; the images live inside the container and are released when it stops.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
image=server-backup-tests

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
