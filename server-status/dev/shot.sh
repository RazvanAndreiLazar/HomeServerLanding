#!/bin/bash
# Screenshot of the landing page with the sidebar, in a throwaway container: the preview server
# (dev/preview.py, fake login and status) and headless Chromium. Nothing of the live gateway.
#
#   server-status/dev/shot.sh OUT.png [STATE] [WIDTHxHEIGHT] [light|dark]
#
# STATE: normal (default), warnings, stale, down, guest (see dev/preview.py).
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
out=$(realpath -m "$1")
state=${2:-normal}
size=${3:-1280x900}
scheme=${4:-light}
image=server-status-browser

docker build -q -t "$image" "$here/dev/browser" > /dev/null
mkdir -p "$(dirname "$out")"
docker run --rm --network none -v "$here/../web:/web:ro" -v "$here:/src:ro" \
    -v "$(dirname "$out"):/out" -e PYTHONDONTWRITEBYTECODE=1 "$image" sh -c '
        python3 /src/dev/preview.py > /dev/null 2>&1 &
        sleep 1
        dark=""; [ "$3" = dark ] && dark="--force-dark-mode --blink-settings=preferredColorScheme=0"
        chromium --headless --no-sandbox --disable-gpu --hide-scrollbars --user-data-dir=/tmp/c \
            $dark --window-size="$(echo "$2" | tr x ,)" --virtual-time-budget=4000 \
            --screenshot="/out/$4" "http://127.0.0.1:8099/?state=$1" 2> /dev/null' \
    sh "$state" "$size" "$scheme" "$(basename "$out")"
echo "$out"
