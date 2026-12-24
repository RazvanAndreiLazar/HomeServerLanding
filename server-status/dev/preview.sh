#!/bin/bash
# Landing page with the sidebar on http://127.0.0.1:8099/, in a throwaway container: web/ and
# server-status/ read-only, fake login and fake status (dev/preview.py). The live gateway is not
# involved. Ctrl-C stops it.
#
#   server-status/dev/preview.sh [PORT]
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
port=${1:-8099}
image=server-status-tests

docker build -q -t "$image" "$here/tests" > /dev/null
exec docker run --rm -it -p "127.0.0.1:$port:8099" \
    -v "$here/../web:/web:ro" -v "$here:/src:ro" -e PYTHONDONTWRITEBYTECODE=1 \
    "$image" python3 /src/dev/preview.py
