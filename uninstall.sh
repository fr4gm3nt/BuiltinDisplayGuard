#!/bin/bash
set -euo pipefail

INSTALL_DIR="${INSTALL_DIR:-$HOME/Applications}"
BIN_DIR="${BIN_DIR:-$HOME/.local/bin}"
LABEL="io.displayguard.builtin-display-guard"
PLIST_PATH="$HOME/Library/LaunchAgents/$LABEL.plist"
UID_NUM="$(id -u)"

if [ -x "$INSTALL_DIR/BuiltinDisplayGuard.app/Contents/MacOS/BuiltinDisplayGuard" ]; then
  "$INSTALL_DIR/BuiltinDisplayGuard.app/Contents/MacOS/BuiltinDisplayGuard" --on >/dev/null 2>&1 || true
fi

launchctl bootout "gui/$UID_NUM/$LABEL" 2>/dev/null || true
rm -f "$PLIST_PATH" "$BIN_DIR/display-guard"
rm -rf "$INSTALL_DIR/BuiltinDisplayGuard.app"

echo "Restored built-in display and uninstalled $LABEL."
