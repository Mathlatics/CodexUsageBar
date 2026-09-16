#!/bin/zsh

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SOURCE_ARCHIVE="$ROOT_DIR/build/CodexUsageBar.zip"
DESTINATION_DIR="$HOME/Applications"
DESTINATION_APP="$DESTINATION_DIR/CodexUsageBar.app"

"$ROOT_DIR/Scripts/build-app.sh"

mkdir -p "$DESTINATION_DIR"
pkill -x CodexUsageBar 2>/dev/null || true
for _ in {1..20}; do
  pgrep -x CodexUsageBar >/dev/null || break
  sleep 0.1
done
if pgrep -x CodexUsageBar >/dev/null; then
  echo "CodexUsageBar 未能退出；为避免覆盖正在运行的应用，安装已中止。" >&2
  exit 1
fi
rm -rf "$DESTINATION_APP"
ditto -x -k "$SOURCE_ARCHIVE" "$DESTINATION_DIR"
codesign --verify --deep --strict "$DESTINATION_APP"
open "$DESTINATION_APP"

echo "已安装并启动：$DESTINATION_APP"
