<p align="center">
  <img src="assets/AppIcon-1024.png" width="120" alt="MuseMacControl app icon">
</p>

<h1 align="center">MuseMacControl</h1>

<p align="center">
  Native macOS Swift app giving Muse full, permission-scoped computer use and persistent terminal access over Noise-over-WebSocket
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-14%2B%20Apple%20Silicon-black?logo=apple" alt="macOS 14+ Apple Silicon">
  <img src="https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white" alt="Swift 6">
  <img src="https://img.shields.io/badge/License-MIT-green" alt="License: MIT">
  <a href="https://github.com/dimaurovincenzo/muse-mac-control/releases"><img src="https://img.shields.io/badge/Release-v0.4.2-blue" alt="Release v0.4.2"></a>
  <img src="https://img.shields.io/badge/Languages-EN%20%2F%20IT-informational" alt="Languages: EN / IT">
</p>

> **Unofficial Project Disclaimer.** MuseMacControl is an independent open-source project built on Meta's open `muse-gadget-sdk` protocol. It is not affiliated with, endorsed by, or sponsored by Meta.

## Highlights

- **100% native Swift and macOS frameworks.** ScreenCaptureKit, `CGEvent`, `AXUIElement`, and a POSIX PTY. No Python or Node runtime.
- **37 capabilities** advertised in `commands_v2`, including `action.batch` with `capture_after`, `screen.send_to_chat`, `device.guide`, optional `msg.*` messaging, and per-command timing telemetry.
- **Optional Messaging module.** WhatsApp and Telegram stay off until you enable them in the Control Panel.
- **Kill switch.** The **Kill Switch** in the menu bar and the Control Panel share one setting (`UserDefaults` key `killSwitchActive`). While it is on, every command returns `kill_switch_active: remote control is disabled`, the link disconnects, and open PTY sessions close.
- **Native UI.** Four-step onboarding, a control panel, a Dock icon, and a menu-bar item, with live English / Italian localization.
- **Built-in OTA updates.** The app checks GitHub Releases, verifies the zip SHA-256, and can install a newer `MuseMacControl.app` after you confirm.
- **Local secrets stay local.** Device tokens live in the Keychain. Logs and `--status` print `present` or `absent` only.

A paired Muse is a trusted operator of this Mac. Commands run as the signed-in user. The app is not sandboxed.

## Screenshots

Pictures below are rendered from synthetic demo data. They do not come from a Keychain, a network call, or a real machine name.

| Welcome | Control panel |
| --- | --- |
| ![Onboarding welcome](docs/screenshots/onboarding-welcome.png) | ![Control panel](docs/screenshots/dashboard.png) |

<details>
<summary>More screenshots (English and Italian)</summary>

| Screen | English | Italian |
| --- | --- | --- |
| Welcome | ![Welcome](docs/screenshots/onboarding-welcome.png) | ![Welcome IT](docs/screenshots/onboarding-welcome-it.png) |
| Muse sign-in | ![Sign-in](docs/screenshots/onboarding-auth.png) | ![Sign-in IT](docs/screenshots/onboarding-auth-it.png) |
| macOS permissions | ![Permissions](docs/screenshots/onboarding-permissions.png) | ![Permissions IT](docs/screenshots/onboarding-permissions-it.png) |
| Connect and ready | ![Ready](docs/screenshots/onboarding-ready.png) | ![Ready IT](docs/screenshots/onboarding-ready-it.png) |
| Control panel | ![Dashboard](docs/screenshots/dashboard.png) | ![Dashboard IT](docs/screenshots/dashboard-it.png) |

</details>

## Quick install

Requirements: macOS 14 or newer on Apple Silicon for the published zip. The Swift package itself targets macOS 14 (`Package.swift`, `LSMinimumSystemVersion` 14.0).

### Option A — GitHub Release (ad-hoc signed)

1. Download `MuseMacControl-v0.4.2-macos-arm64.zip` from [GitHub Releases](https://github.com/dimaurovincenzo/muse-mac-control/releases).
2. Unzip and move `MuseMacControl.app` to `/Applications`.
3. Clear the Gatekeeper quarantine flag:

```bash
xattr -dr com.apple.quarantine /Applications/MuseMacControl.app
```

The public build is open-source and **ad-hoc signed**. It is not notarized with a paid Apple Developer ID, so macOS quarantines the download until that attribute is removed. After the first launch, grant Screen Recording and Accessibility in System Settings, then restart the app.

Later versions can update in place from the menu item **Check for Updates…** or the Control Panel. The updater downloads the GitHub Release zip, refuses the install unless the SHA-256 matches, and replaces the app after you choose **Update and Restart**.

### Option B — Build from source

```bash
git clone https://github.com/dimaurovincenzo/muse-mac-control.git
cd muse-mac-control
swift test
./scripts/build-app.sh
# Public-style binary with no Apple Development identity:
./scripts/build-app.sh --adhoc
```

`./scripts/build-app.sh` writes `dist/MuseMacControl.app`. Copy that bundle to `/Applications`, or run it from `dist`. Default signing picks the first local `Apple Development` identity so macOS TCC grants survive rebuilds. `--adhoc` (or `SIGN_IDENTITY=-`) always signs with `codesign --force --deep --sign -`.

## Closing the app

Closing the panel with the red button or ⌘W keeps Muse connected. Click the Dock icon to reopen it. Press ⌘Q or choose **Quit MuseMacControl** to stop the app. If the interface is unresponsive, use ⌥⌘Esc and select **MuseMacControl**.

## Capabilities

Every command is registered in `CommandRegistry` and advertised in `commands_v2` on `link.register`. `CommandRegistry.capabilityCount` is **37**. Invalid parameters return `invalid_params: ...`. A missing display, window, or application returns `not_found: ...`. With the kill switch on, every invoke returns `kill_switch_active: remote control is disabled`. Messaging commands (`msg.*`) stay registered and return `messaging_disabled` until Messaging is enabled in settings.

### Screen

| Command | Description |
| --- | --- |
| `screen.capture` | Capture a display, window, or Quartz crop. JPEG, PNG, or WebP, at most 170 KiB. |
| `screen.send_to_chat` | Capture the screen as JPEG or PNG up to 2 MiB and post it to Muse chat. Creates a user turn. Do not poll this in a loop. |

### Input and batch

| Command | Description |
| --- | --- |
| `input.mouse` | Move, click, drag, or scroll. `x` and `y` are Quartz points, or image pixels when `from_image` is set. |
| `input.keyboard` | Type Unicode text, press a key, or send a shortcut using the active keyboard layout. |
| `action.batch` | Run 1 to 30 UI steps in one invoke. Allowed commands: `app.activate`, `app.launch`, `input.mouse`, `input.keyboard`, `ui.action`, `window.list`, `app.list`, `ui.tree`, `wait`. Optional `capture_after` and `ui_tree_after`. |

### UI and windows

| Command | Description |
| --- | --- |
| `window.list` | On-screen windows, front to back. Bounds are Quartz points. |
| `app.list` | Running applications. |
| `app.launch` | Launch an application by `bundle_id`, `app_name`, or `path`. |
| `app.activate` | Bring an application to the front by `pid`, `bundle_id`, or `app_name`. |
| `ui.tree` | Compact accessibility tree for one app or window. Requires Accessibility. Payload stays under 200000 bytes. |
| `ui.action` | Accessibility action on a ref, a query match, or the focused element. Requires Accessibility. |

### Terminal and files

Muse can invoke `system.run` and `terminal.open` directly. Both default to the macOS account’s home directory and include the desktop bridge’s Homebrew paths. They inherit the account’s privileges. No password is passed by the app and no sudo policy is installed.

For an administrative operation the connected GUI accepts a proposal via `system.run` with `as_admin: true`. Review the exact command and the output sharing notice locally, then approve in the macOS authentication dialog or cancel. Each request uses a separate process. The default action is Cancel. Approval covers the entire command, including any subprocesses and side effects. Only approve commands you understand. Never put secrets in a command or return sensitive output.

A proposal accepts one printable ASCII line of up to 160 bytes, without a working directory override. It runs via the macOS system shell with no interactive input. The app suspends new remote commands during review. A timeout or disconnect abandons the request and cannot undo work already started. Inspect the Mac before retrying. Headless mode and persistent PTYs have no administrative approval path.

| Command | Description |
| --- | --- |
| `system.run` | Run a shell command on this Mac and return stdout, stderr and exit code. Output over 96 KiB per stream is truncated. |
| `terminal.open` | Open a persistent PTY session. The child is a new session leader. At most 16 sessions. |
| `terminal.write` | Write UTF-8 text or base64 bytes to a PTY session. Partial writes are retried. |
| `terminal.read` | Read PTY output from a monotonic byte cursor. At most 96000 bytes. |
| `terminal.resize` | Set the PTY window size and send `SIGWINCH` to the foreground process group. |
| `terminal.signal` | Signal the PTY foreground process group (`tcgetpgrp`), or the shell process group if that call fails. |
| `terminal.close` | `SIGHUP` the session, then `SIGTERM`, then `SIGKILL`, waiting 500 ms between each, close the PTY, and reap the shell. |
| `terminal.list` | List open sessions, including shells that have exited and have not been closed. |
| `file.read` | Read up to 64 KiB of a file, base64-encoded. Call again with `next_offset` until `eof`. `sha256` covers the chunk. |
| `file.write` | Write a file in chunks of up to 64 KiB. Start at offset 0. The file is replaced atomically on the final chunk. |

### Device and guide

| Command | Description |
| --- | --- |
| `device.health` | Device status: uptime, load, CPU, memory, disk, and software version. Also returns command timing telemetry with no params, paths, typed text, or file contents. |
| `device.guide` | This device's usage guide (Markdown): what it is, its controls and limits. |

Screen Recording is required for captures and for window titles. Accessibility is required for mouse, keyboard, `ui.tree`, and `ui.action`. Commands never raise the system prompt; they return `permission_denied` when their own check fails.

### Optional Messaging Module (WhatsApp & Telegram)

Messaging is opt-in and disabled by default (`messagingEnabled == false`). Until you turn on **Enable Messaging** in the Control Panel, no WhatsApp or Telegram listener starts, and every `msg.*` command returns `messaging_disabled`.

Forwarding incoming messages to Muse is off by default for accounts added in the Control Panel. Enable it per account and choose where messages go. Existing forwarding preferences are preserved.

Each account is isolated under `~/Library/Application Support/MuseMacControl/messaging/<account-id>/`. WhatsApp uses a linked-device session; Telegram API ID and API Hash stay in the macOS Keychain, never in `accounts.json`. Pair WhatsApp with the in-app QR code or 8-character code, and sign in to Telegram with the step-by-step OTP / 2FA sheet.

The signed app is self-contained: WhatsApp uses `Contents/Helpers/muse-wa-bridge`, Telegram runs in-process with TDLib, and Media AI uses PDFKit plus AVFoundation. `ffmpeg` on `PATH` is an optional fallback for exotic media formats and is never required.

`msg.*` capabilities: `msg.accounts`, `msg.chats`, `msg.messages`, `msg.search`, `msg.resolve_contact`, `msg.send`, `msg.send_media`, `msg.send_voice`, `msg.edit`, `msg.delete`, `msg.get_media`, `msg.process_media`, `msg.media_job_status`, `msg.autonomy`. The kill switch stops every messaging listener.

Protocol internals, payload budgets, and coordinate spaces are in [ARCHITECTURE.md](ARCHITECTURE.md).

## Architecture

```mermaid
flowchart LR
    Muse["Muse cloud"]
    WS["Noise-over-WebSocket"]
    App["MuseMacControl.app"]
    FW["macOS frameworks"]
    PTY["POSIX PTY"]
    Muse <--> WS
    WS <--> App
    App --> FW
    App --> PTY
```

`ConnectionSupervisor` loads Keychain credentials, refreshes the device token when it is at least 10800 seconds old, calls `fetch_vms`, and opens `LinkSession`. The WebSocket bearer is the VM auth token. After Noise XX, `/link-control` carries `link.register`, `link.invoke`, and `link.result`. `screen.send_to_chat` posts `POST /chat/stream` on the same Noise session.

## Security and privacy

- Tokens are generic-password Keychain items (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`). Import is one shot from a path the user chooses (`--import-auth` or the menu). The source file is never written or deleted.
- Screen Recording, Accessibility, and Automation are macOS TCC permissions. The menu opens the matching System Settings panes. Restart the app after granting Screen Recording or Accessibility.
- The kill switch is checked inside `CommandRegistry.run` before dispatch. Enabling it disconnects and closes PTY sessions.
- Noise XX (`Noise_XX_25519_AESGCM_SHA256`) encrypts the WebSocket after the handshake.
- `/link-control` results are capped at 256 KiB. Tokens are redacted from logs, status output, and `String(describing:)`.
- `file.read` and `file.write` require an absolute path and have no path sandbox. `system.run` uses a reduced environment and a new session so a timeout can kill the process group.

See [SECURITY.md](SECURITY.md) for disclosure and the threat-model summary.

## CLI and configuration

One command per invocation. An unknown flag, a second command, or `--dry-run` without install or uninstall prints usage on stderr and exits 2. None of these flags print token values.

| Flag | Effect |
| --- | --- |
| *(none)* | Menu-bar app. Connects when credentials exist and the kill switch is off. |
| `--version` | Print `0.4.2`. |
| `--health` | Print `device.health` JSON. |
| `--status` | Redacted credential fields (`present` / `absent`, or `credentials: absent`), whether the launch-agent plist exists, telemetry, and the three permission states. |
| `--check-permissions` | Print `screen_recording`, `accessibility`, and `automation`. |
| `--help`, `-h` | Print usage. |
| `--import-auth <path>` | Import that muse-auth state file into the Keychain. |
| `--install-launch-agent` | Write and bootstrap the login plist. Add `--dry-run` to print the plan only. |
| `--uninstall-launch-agent` | Bootout and delete the login plist. Add `--dry-run` to print the plan only. |
| `--run-daemon` | Headless connection loop, no menu. Exits 0 on SIGTERM or SIGINT. |
| `--headless` | Stay running with no menu and no connection loop. |
| `--show-onboarding` | Menu-bar app, and open Setup immediately. |
| `--preview-ui <screen>` | Open one screen filled with synthetic demo data. Screens: `onboarding-welcome`, `onboarding-auth`, `onboarding-permissions`, `onboarding-ready`, `dashboard`. |
| `--screenshot-out <path>` | With `--preview-ui`, write a 2x PNG and exit. |
| `--preview-language en\|it\|system` | With `--preview-ui`, render that screen in English, Italian, or the current language. |
| `--send-image <path>` | One-shot `send_image` of a JPEG, PNG, GIF, or WebP file using Keychain credentials. Optional `--message <text>`. |

**Launch at login** writes `~/Library/LaunchAgents/<bundle-id>.plist` and loads it with `launchctl bootstrap gui/<uid>`. The login item starts the GUI with no extra arguments.

| Variable | Used by | Default |
| --- | --- | --- |
| `BUILD_CONFIG` | `scripts/build-app.sh` | `release` |
| `APP_BUNDLE_ID` | `scripts/build-app.sh` | `io.musemaccontrol.app` |
| `APP_SIGN_IDENTITY` | `scripts/build-app.sh` | first `Apple Development` identity, otherwise ad-hoc `-` |
| `SIGN_IDENTITY` | `scripts/build-app.sh` | unset; `-` forces the `--adhoc` path |
| `MUSE_GADGET_SDK_PATH` | `MuseProtocolTests` | unset; the Python Noise interop test skips |

Point `MUSE_GADGET_SDK_PATH` at the `linux/src` directory of a Muse gadget SDK checkout (the directory that contains the `musegadget` package) to run the initiator against that tree's `NoiseXXResponder`. The SDK is not vendored in this repository. `python3` on `PATH` must be able to import `cryptography`.

The HTTP API base URL is `https://api.muse.ai`. Noise host, VM id, and tokens come from the Keychain after an explicit import, then from `fetch_vms` and the default Noise host `hatch.metaaivm.com`.

The interface language is stored in `UserDefaults` under `io.musemaccontrol.language`. **Auto** follows `Locale.preferredLanguages` and uses Italian when the first language starts with `it`.

## Known limitations

- Public release binaries are ad-hoc signed and not notarized. Clear `com.apple.quarantine` after download.
- Developer ID signing, hardened runtime, and notarization are not part of `scripts/build-app.sh`.
- The app is not sandboxed. A paired Muse can run commands, read and write absolute paths, and post input as the current user.
- Screen Recording and Accessibility must be granted in System Settings. Restart the app after granting them.
- Automation stays `unknown` until System Events has a stored decision, and a stopped System Events process can also report `unknown`. Automation is reported and is not required by the current command set.
- `gadget_node_id` and `phone_device_id` in a muse-auth state file are not imported. A parent directory that is itself a symlink is followed by the kernel; the state file itself must not be a symlink.
- The optional Noise interop test needs a separate `muse-gadget-sdk` checkout and `MUSE_GADGET_SDK_PATH`.

## Community

- [Contributing](CONTRIBUTING.md)
- [Security](SECURITY.md)
- [Changelog](CHANGELOG.md)
- [Code of Conduct](CODE_OF_CONDUCT.md)
- [Architecture](ARCHITECTURE.md)
- [Landing page](docs/index.html)

## License

[MIT](LICENSE)
