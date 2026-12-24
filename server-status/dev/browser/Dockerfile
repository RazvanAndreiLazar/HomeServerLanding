# Headless Chromium for looking at the sidebar: the preview server (dev/preview.py) and the browser
# run in the same throwaway container. Used by dev/shot.sh and the browser tests.
FROM debian:trixie-slim
RUN apt-get update \
    && apt-get install -y --no-install-recommends python3 chromium nodejs fonts-dejavu-core fonts-noto-core \
    && rm -rf /var/lib/apt/lists/*
