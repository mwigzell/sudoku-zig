#!/usr/bin/env bash
# Re-shoot the layout reference images in docs/assets from the page as it is now.
# Usage: scripts/reshoot-references.sh
# Per image: starts scripts/shot-server.mjs with that image's host config, shoots it with headless Chromium,
# copies it over docs/assets, stops the server. Each image line names its own host config (handedness, theme, ...).
set -euo pipefail

SCRIPTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPTS_DIR/.." && pwd)"
ASSETS_DIR="$REPO_DIR/docs/assets"
URL="http://127.0.0.1:8765/"
SETTLE_MS=5000
SERVER_WAIT_S=1
RIGHT_CONFIG="$SCRIPTS_DIR/shot-hostcfg-right.json"
LEFT_CONFIG="$SCRIPTS_DIR/shot-hostcfg-left.json"
MINIMUM_CONFIG="$SCRIPTS_DIR/shot-hostcfg-minimum-right.json"
# Optional first argument: shoot only the images whose file name contains it (e.g. "minimum").
ONLY="${1:-}"

# One image per line: "<file name> <width> <height> <host config>". Portrait ignores handedness.
IMAGES=(
  "layout-portrait-compressed-360x568.png 360 568 $RIGHT_CONFIG"
  "layout-portrait-compressed-width-360x720.png 360 720 $RIGHT_CONFIG"
  "layout-portrait-uncompressed-600x900.png 600 900 $RIGHT_CONFIG"
  "layout-landscape-compressed-720x360-left.png 720 360 $LEFT_CONFIG"
  "layout-landscape-compressed-720x360-right.png 720 360 $RIGHT_CONFIG"
  "layout-landscape-uncompressed-720x520-left.png 720 520 $LEFT_CONFIG"
  "layout-landscape-uncompressed-720x520-right.png 720 520 $RIGHT_CONFIG"
  "layout-portrait-compressed-360x568-minimum.png 360 568 $MINIMUM_CONFIG"
  "layout-landscape-compressed-720x360-right-minimum.png 720 360 $MINIMUM_CONFIG"
)

TMP_DIR="$(mktemp -d /tmp/reshoot.XXXXXX)"
SERVER_PID=""
stop_server() {
  if [ -n "$SERVER_PID" ]; then
    kill "$SERVER_PID" 2>/dev/null || true
    wait "$SERVER_PID" 2>/dev/null || true
    SERVER_PID=""
  fi
}
cleanup() {
  stop_server
}
trap cleanup EXIT

for entry in "${IMAGES[@]}"; do
  read -r name width height host_config <<<"$entry"
  if [ -n "$ONLY" ] && [[ "$name" != *"$ONLY"* ]]; then continue; fi
  node "$SCRIPTS_DIR/shot-server.mjs" "$host_config" >"$TMP_DIR/server.log" 2>&1 &
  SERVER_PID=$!
  sleep "$SERVER_WAIT_S"
  # Headless Chromium on its own: virtual time lets the wasm boot and the boot splash go before the shot.
  chromium --headless --disable-gpu --hide-scrollbars --window-size="$width,$height" \
    --virtual-time-budget="$SETTLE_MS" --screenshot="$TMP_DIR/$name" "$URL" >/dev/null 2>&1
  cp "$TMP_DIR/$name" "$ASSETS_DIR/$name"
  stop_server
  echo "shot $name (${width}x${height}, $(basename "$host_config"))"
done
