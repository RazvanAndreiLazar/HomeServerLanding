#!/bin/bash
# Runs the server-status tests in a throwaway container.
#
#   server-status/tests/run.sh                 lint, then all tests
#   server-status/tests/run.sh -v test_config  one test module (any unittest argument works)
#
# The container sees only this server-status/ folder (read-only) and has no network.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
image=server-status-tests

docker build -q -t "$image" "$here" > /dev/null

tty=()
[ -t 1 ] && tty=(-t)
args=("$@")
[ ${#args[@]} -gt 0 ] || args=(discover -v -s /src/tests -t /src/tests)
exec docker run --rm "${tty[@]}" --network none -e PYTHONDONTWRITEBYTECODE=1 \
    -v "$here/..:/src:ro" -w /src/tests "$image" sh -c '
        set -e
        pyflakes3 /src/server-status /src/tests/*.py /src/dev/*.py
        shellcheck /src/scripts/*.sh /src/tests/*.sh /src/dev/*.sh
        exec python3 -m unittest "$@"' sh "${args[@]}"
