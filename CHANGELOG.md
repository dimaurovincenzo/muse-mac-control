# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.4.2] - 2026-12-25

### Fixed

- The Messaging list scrolls within the window, even with many accounts or long names. Pairing controls stay visible in compact windows.
- Cancelling a re-link keeps the saved account settings. Retry can restart a failed listener. Sub-chat names are saved after editing.
- Back lets you correct the sign-in address. Failed connection checks are distinguished from an empty list of virtual machines.
- The panel and menu reflect changes to saved credentials. Update checks show progress and offer a retry after failure.

### Changed

- The Control Panel groups metrics and uses a single Kill Switch. Signing out of Muse requires confirmation and is separate from quitting the app.
- Forwarding incoming messages to Muse is opt-in for accounts added in the Control Panel. Existing preferences are preserved.

## [0.4.1] - 2026-12-24

### Fixed

- Messaging checks account status only while visible. Switching tabs no longer starts listeners or waits for worker shutdown on the UI thread.
- The Dock icon reopens the panel. Command-Q quits with asynchronous cleanup, while closing the window keeps the connection active.
- Direct commands and terminal sessions start in the user’s home directory and include the desktop bridge’s Homebrew paths.

### Added

- The connected Mac app can present a single administrative command for local review and macOS authentication. The owner sees the proposed command and can cancel. The result is returned to Muse on success. No password is stored by MuseMacControl.

## [0.4.0] - 2026-12-20

### Added

- Guided WhatsApp and Telegram account setup wizards in the Control Panel.
- Per-account Muse routing: main chat, a dedicated sub-chat per account, or a sub-chat per contact.
- Native GitHub Releases OTA updater with SHA-256 verification, menu and Control Panel controls, and English / Italian copy.

## [0.3.0] - 2026-12-20

### Added

- Optional multi-account WhatsApp and Telegram Messaging module, off by default. Control Panel tab with enable toggle, native engine status, per-account start/stop/pair/remove, WhatsApp QR or pairing-code sheet, and Telegram OTP / 2FA login.
- `msg.*` capabilities for accounts, chats, messages, search, send, media, and a short autonomy window. Telegram API credentials stay in the Keychain.
- WhatsApp linked-device runtime is a native `muse-wa-bridge` helper (whatsmeow, CGO-free SQLite) bundled in `Contents/Helpers`.
- Telegram runs in-process with TDLib. Media AI uses PDFKit and AVFoundation. The app bundle no longer ships Python, Node, or a dependency installer.

### Fixed

- CI stability on GitHub-hosted macOS runners: wider timing margins in Phase 6/7 tests and async Media AI job polling that no longer blocks the cooperative pool.

## [0.2.0] - 2026-12-18

### Added

- Menu-bar agent with Keychain credential storage, token refresh, and a connection supervisor that survives sleep and network changes.
- Native four-step onboarding, in-app Muse sign-in, and a control panel with connection status, permissions, telemetry, and a redacted activity log.
- Launch at login through a user LaunchAgent plist (`--install-launch-agent` / `--uninstall-launch-agent`, including `--dry-run`).
- `screen.send_to_chat` and CLI `--send-image`, posting a capture to Muse chat on the existing Noise session.
- `action.batch` for 1 to 30 UI steps in one invoke, with `capture_after` and `ui_tree_after`.
- Per-command timing telemetry on `device.health` and in command logs (`exec` and `gap`), with no params or payloads.
- `device.guide`, a Markdown usage guide for the paired Muse.
- Bundled HIG app icon (`assets/AppIcon.icns`) and live English / Italian localization for the menu, Setup, and control panel.
- Synthetic preview screenshots for Setup and the control panel (`--preview-ui`, `--screenshot-out`, `--preview-language`).

### Fixed

- `input.keyboard` `type_text` posts one key pair per character, including composed characters.
- `action.batch` declares `capture_after` and `ui_tree_after` as booleans in `commands_v2`.
- The daemon keeps the main thread alive so MainActor commands do not crash.
- Hostname lookup no longer blocks startup; the GUI exits on SIGTERM.
- Payload hardening keeps `/link-control` results under the 256 KiB outbound cap.

### Security

- Kill switch gate in `CommandRegistry.run`, with disconnect and PTY cleanup.
- Keychain items use `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`. Status and logs never print token values.

## [0.1.0] - 2026-12-18

### Added

- Open-source Muse protocol core: Noise XX, protobuf envelopes, `/link-control`, and the Muse HTTP client.
- Screen, input, window, and application commands: `screen.capture`, `input.mouse`, `input.keyboard`, `window.list`, `app.list`, `app.launch`, `app.activate`.
- Accessibility commands: `ui.tree` and `ui.action`.
- Persistent PTY sessions (`terminal.*`) and SDK-compatible `file.read` / `file.write`.
- `system.run` and `device.health`.
