# BuiltinDisplayGuard

A lightweight, single-file native macOS menu bar utility and `LaunchAgent` daemon for Apple Silicon MacBooks that **automatically disconnects the built-in display whenever at least one external monitor is connected**—allowing you to keep the laptop lid open for Touch ID, keyboard, trackpad, speakers, and better cooling.

## Features

- **Zero-polling background daemon (`0% CPU`)**: reacts directly to `CGDisplayRegisterReconfigurationCallback` and wake-from-sleep events via `NSWorkspace`.
- **True hardware soft-disconnect**: uses Apple's `SkyLight` display configuration API so the cursor never drifts onto an invisible desktop and the GPU stops driving the internal panel.
- **Native Menu Bar UI** (`LSUIElement`, no Dock icon):
  - Shows built-in display state and connected external monitor names.
  - Switch between **Automatic mode** (disable when ≥1 external monitor is online), **Force ON**, and **Force OFF**.
  - **Restore built-in display and quit** action.
- **Built-in CLI**: inspect status or toggle modes from the terminal (`--status`, `--on`, `--off`, `--auto`, `--version`).
- **Automatic EN / PL localization**: follows macOS preferred language (overridable via `DISPLAY_GUARD_LANG=en|pl`).
- **No Xcode required**: compiles in seconds using `swiftc` from Apple Command Line Tools.

## Safety Design

1. **Anti-blackout guard**: refuses to disable the built-in display if 0 external monitors are online, and automatically re-enables it if all external monitors are disconnected—even in Force OFF mode.
2. **Session-scoped configuration (`.forSession`)**: changes are never written permanently to `WindowServer` system preferences, so rebooting or logging out always restores the built-in screen.
3. **Safe uninstallation**: `uninstall.sh` restores the built-in display before unloading and removing the daemon.

## Requirements

- Apple Silicon Mac (M1 / M2 / M3 / M4 / M5 series)
- macOS 14.0 or newer
- Xcode Command Line Tools (`xcode-select --install`)

## Installation

Clone the repository and run the installer:

```bash
./install.sh
```

This will:
1. Compile and ad-hoc sign `build/BuiltinDisplayGuard.app`.
2. Copy the app to `~/Applications/BuiltinDisplayGuard.app` (override with `INSTALL_DIR`).
3. Create the `display-guard` CLI symlink in `~/.local/bin/display-guard` (override with `BIN_DIR`).
4. Install and start the `io.displayguard.builtin-display-guard` `LaunchAgent` in `~/Library/LaunchAgents/`.

*(Make sure `~/.local/bin` is in your `PATH` if you want to invoke `display-guard` directly).*

## CLI Usage

```bash
display-guard --status    # Show built-in and external display status
display-guard --on        # Force built-in display ON
display-guard --off       # Force built-in display OFF (if >=1 external display is online)
display-guard --auto      # Enable automatic mode and reconcile immediately
display-guard --version   # Show version
```

## Building from Source Only

If you only want to compile the `.app` bundle without installing the `LaunchAgent`:

```bash
./build.sh
open ./build/BuiltinDisplayGuard.app
```

## Uninstallation

```bash
./uninstall.sh
```

Restores the built-in display, unloads the `LaunchAgent`, and removes the installed app, plist, and CLI symlink.

## Technical Notes & Disclaimer

- Uses private macOS frameworks (`SkyLight.framework` — `SLSGetDisplayList`, `SLSConfigureDisplayEnabled`, and `CoreDisplay.framework` — `CoreDisplay_DisplayCreateInfoDictionary`) loaded dynamically via `dlopen`/`dlsym`.
- Private APIs may change in future macOS releases; if an OS update changes behavior, rebooting restores normal display operation because `.forSession` is used.

## License

[MIT](LICENSE)
