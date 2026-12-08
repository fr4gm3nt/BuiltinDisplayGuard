#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INSTALL_DIR="${INSTALL_DIR:-$HOME/Applications}"
BIN_DIR="${BIN_DIR:-$HOME/.local/bin}"
LABEL="io.displayguard.builtin-display-guard"
AGENTS_DIR="$HOME/Library/LaunchAgents"
PLIST_PATH="$AGENTS_DIR/$LABEL.plist"
LOG_PATH="${LOG_PATH:-$HOME/Library/Logs/builtin-display-guard.log}"
UID_NUM="$(id -u)"

"$ROOT_DIR/build.sh"

mkdir -p "$INSTALL_DIR" "$BIN_DIR" "$AGENTS_DIR"
rm -rf "$INSTALL_DIR/BuiltinDisplayGuard.app"
cp -R "$ROOT_DIR/build/BuiltinDisplayGuard.app" "$INSTALL_DIR/BuiltinDisplayGuard.app"
ln -sfn "$INSTALL_DIR/BuiltinDisplayGuard.app/Contents/MacOS/BuiltinDisplayGuard" "$BIN_DIR/display-guard"

cat > "$PLIST_PATH" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>$LABEL</string>
	<key>ProgramArguments</key>
	<array>
		<string>$INSTALL_DIR/BuiltinDisplayGuard.app/Contents/MacOS/BuiltinDisplayGuard</string>
	</array>
	<key>ProcessType</key>
	<string>Interactive</string>
	<key>RunAtLoad</key>
	<true/>
	<key>KeepAlive</key>
	<dict>
		<key>SuccessfulExit</key>
		<false/>
	</dict>
	<key>StandardOutPath</key>
	<string>$LOG_PATH</string>
	<key>StandardErrorPath</key>
	<string>$LOG_PATH</string>
</dict>
</plist>
EOF

plutil -lint "$PLIST_PATH" >/dev/null
launchctl bootout "gui/$UID_NUM/$LABEL" 2>/dev/null || true
launchctl bootstrap "gui/$UID_NUM" "$PLIST_PATH"

echo "Installed app: $INSTALL_DIR/BuiltinDisplayGuard.app"
echo "Installed CLI: $BIN_DIR/display-guard"
echo "Started LaunchAgent: $LABEL"
