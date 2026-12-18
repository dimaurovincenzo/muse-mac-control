# Security Policy

## Supported versions

| Version | Supported |
| --- | --- |
| 0.2.x | Yes |
| < 0.2 | No |

## Reporting a vulnerability

Report security issues through GitHub Security Advisories on this repository: **Security → Report a vulnerability** (private vulnerability reporting).

Do not open a public issue for a vulnerability. Do not include tokens, Keychain exports, muse-auth JSON, or screenshots of credentials.

Include the affected version, a short impact statement, and reproduction steps that do not require sharing secrets. You should receive an acknowledgement through the advisory thread.

## Threat model summary

MuseMacControl gives a paired Muse permission-scoped control of this Mac. A paired Muse is a trusted operator. The app is not sandboxed. Commands run as the signed-in user.

- **Keychain-stored tokens.** Device access and refresh tokens, the device id, and related fields are generic-password Keychain items with `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`. Import reads one explicit file and never writes or deletes the source. Logs, `--status`, and `String(describing:)` print presence only, or redact known secret values.
- **macOS TCC permissions.** Screen Recording is required for captures and window titles. Accessibility is required to post mouse and keyboard events and to read or change the accessibility tree. Automation is reported for System Events and is not required by the current command set. Commands return `permission_denied` instead of prompting.
- **Kill switch.** The menu item, **Pause**, and the control-panel toggle set `UserDefaults` key `killSwitchActive`. While the switch is on, `CommandRegistry.run` returns `kill_switch_active: remote control is disabled` before the command body runs, the supervisor disconnects, and open PTY sessions close. The app does not register a global hotkey.
- **Noise XX end-to-end encryption.** After the VM authenticates the WebSocket, both sides run `Noise_XX_25519_AESGCM_SHA256`. Application bytes then travel as protobuf envelopes inside encrypted Noise frames. `/link-control` and `/chat/stream` share that session.

`file.read` and `file.write` require an absolute path and have no path sandbox. `system.run` and PTY sessions execute as the current user. Treat physical access to an unlocked Mac, and possession of the paired Muse account, as in scope for an attacker who can already operate the device.
