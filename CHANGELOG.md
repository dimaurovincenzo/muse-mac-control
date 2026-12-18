# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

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
