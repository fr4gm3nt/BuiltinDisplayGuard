#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_BUNDLE="$ROOT_DIR/build/BuiltinDisplayGuard.app"

rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
cp "$ROOT_DIR/Resources/Info.plist" "$APP_BUNDLE/Contents/Info.plist"

swiftc -swift-version 5 -O -module-cache-path "${TMPDIR:-/tmp}/swift-module-cache" \
  "$ROOT_DIR/Sources/main.swift" \
  -o "$APP_BUNDLE/Contents/MacOS/BuiltinDisplayGuard"

codesign --force --deep --sign - "$APP_BUNDLE"

echo "Built and signed: $APP_BUNDLE"
