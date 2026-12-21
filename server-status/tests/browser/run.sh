#!/bin/bash
# Browser tests of the status sidebar, in one throwaway container with no network: the preview
# server (dev/preview.py), headless Chromium and the Node test script (sidebar.test.mjs).
#
#   server-status/tests/browser/run.sh [-o SHOTS_DIR] [TEST_NAME_PATTERN]
#
# -o: folder for the screenshots (default: inside the container, thrown away).
# TEST_NAME_PATTERN: regular expression, runs only the tests whose name matches (e.g. narrow).
# Exit code: 0 when every test passed.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
image=server-status-browser

out=""
if [ "${1:-}" = "-o" ]; then
    out=$(realpath -m "${2:?-o needs a folder}")
    shift 2
    mkdir -p "$out"
fi
pattern=${1:-}

docker build -q -t "$image" "$root/dev/browser" > /dev/null

args=(--rm --network none -v "$root/../web:/web:ro" -v "$root:/src:ro"
    -e PYTHONDONTWRITEBYTECODE=1 -e "TEST_PATTERN=$pattern" -e "HOST_UID=$(id -u):$(id -g)")
if [ -n "$out" ]; then
    args+=(-v "$out:/out" -e SHOTS_DIR=/out)
fi

docker run "${args[@]}" "$image" bash -c '
    python3 /src/dev/preview.py > /tmp/preview.log 2>&1 &
    chromium --headless --no-sandbox --disable-gpu --disable-dev-shm-usage --hide-scrollbars \
        --user-data-dir=/tmp/chrome --remote-debugging-port=9222 about:blank > /tmp/chrome.log 2>&1 &
    node_args=(--experimental-websocket)
    [ -n "$TEST_PATTERN" ] && node_args+=("--test-name-pattern=$TEST_PATTERN")
    status=0
    node "${node_args[@]}" /src/tests/browser/sidebar.test.mjs || status=$?
    [ -d /out ] && chown -R "$HOST_UID" /out
    exit $status'
