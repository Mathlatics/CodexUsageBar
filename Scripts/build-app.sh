#!/bin/zsh

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
ARCHIVE_PATH="$BUILD_DIR/CodexUsageBar.zip"
STAGING_DIR="$(mktemp -d "${TMPDIR:-/tmp}/CodexUsageBar-build.XXXXXX")"
APP_DIR="$STAGING_DIR/CodexUsageBar.app"

trap 'rm -rf "$STAGING_DIR"' EXIT

swift build --package-path "$ROOT_DIR" -c release
BIN_DIR="$(swift build --package-path "$ROOT_DIR" -c release --show-bin-path)"

mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp "$BIN_DIR/CodexUsageBar" "$APP_DIR/Contents/MacOS/CodexUsageBar"
cp "$BIN_DIR/CodexCreditsBridge" "$APP_DIR/Contents/MacOS/CodexCreditsBridge"
cp "$ROOT_DIR/Support/Info.plist" "$APP_DIR/Contents/Info.plist"
sips -s format png -z 72 72 "$ROOT_DIR/Support/CodexMenuBarIcon.svg" \
    --out "$APP_DIR/Contents/Resources/CodexMenuBarIcon.png" >/dev/null

# Workspace folders can carry FinderInfo/resource-fork xattrs that invalidate a
# bundle signature when copied into the app. Strip them before local signing.
xattr -cr "$APP_DIR"
codesign --force --deep --sign - "$APP_DIR"
codesign --verify --deep --strict "$APP_DIR"

mkdir -p "$BUILD_DIR"
rm -f "$ARCHIVE_PATH"
ditto -c -k --sequesterRsrc --keepParent "$APP_DIR" "$ARCHIVE_PATH"

echo "$ARCHIVE_PATH"
