# Architecture

MuseMacControl is a macOS peer of the Muse gadget. The VM authenticates the WebSocket, then both sides run Noise_XX_25519_AESGCM_SHA256. After the handshake, application bytes are protobuf envelopes inside encrypted Noise frames. The long-lived control stream is `POST /link-control`: length-prefixed JSON, not a second socket.

```mermaid
flowchart LR
    subgraph app [MuseMacControlApp]
        CLI["CLI flags"]
        Menu["Menu bar"]
        Hooks["Sleep and path monitor"]
    end
    subgraph core [MuseMacControlCore]
        Supervisor["ConnectionSupervisor"]
        Store["CredentialStore"]
        Refresh["TokenRefresher"]
        Kill["Kill switch"]
        Registry["commands_v2"]
    end
    subgraph platform [MuseMacControlPlatform]
        Screen["ScreenCaptureKit"]
        Input["CGEvent and Carbon"]
        Apps["NSWorkspace windows and apps"]
        AX["Accessibility tree and actions"]
        PTY["PTY sessions"]
        Files["File read and write"]
    end
    subgraph protocol [MuseProtocol]
        API["MuseAPIClient"]
        Session["LinkSession"]
        Noise["Noise XX + NoiseTransport"]
        Frames["Protobuf frames and chunking"]
        Control["/link-control codec"]
    end
    Menu --> Supervisor
    CLI --> Store
    Hooks --> Supervisor
    Supervisor --> Store
    Supervisor --> Refresh
    Supervisor --> Session
    Refresh --> API
    Refresh --> Store
    Session --> Kill
    Kill --> Registry
    Registry --> Screen
    Registry --> Input
    Registry --> Apps
    Registry --> AX
    Registry --> PTY
    Registry --> Files
    Session --> Noise
    Noise --> Frames
    Session --> Control
    API --> Session
```

## Protocol layers

1. **HTTP API** (`MuseAPIClient`). `GET /fetch_vms` with `Authorization: Bearer <access token>` and `X-API-Version: 1.0.0`. `POST /device_token/refresh` with `Authorization: Bearer hatch_refresh:<raw refresh token>`. The raw token is the substring after the last `:`, so a value that already includes the `hatch_refresh:` prefix is not doubled. The base URL defaults to `https://api.muse.ai` and is always supplied by the caller.

2. **WebSocket**. `wss://<noise_host>/v1/noise?vm_id=<vm_id>`. `vm_id` is encoded like `encodeURIComponent`. The upgrade carries the per-VM bearer. `URLSessionWebSocketTask` sends a ping every 20 seconds; a failed ping closes the socket. `MuseTransport` hides the socket so tests can use an in-memory pipe.

3. **Noise XX**. Initiator messages are `-> e`, `<- e, ee, s, es`, `-> s, se`. The handshake hash is the associated data. Message 1 is only the 32-byte ephemeral public key because the cipher is still unkeyed. Transport IVs are `0x00000000 || uint64_be(nonce)`. X25519 rejects the seven low-order public keys and an all-zero shared secret. `split` yields the initiator send key first; the responder swaps the pair.

4. **Service envelopes**. A request is `ServiceRequest` (`SERVICE_DAEMON = 0`, omitted on the wire) around a `ServiceFrame`. Frames are multiplexed by `stream_id` and carry one of `ApplicationRequest`, `ApplicationResponse`, `BodyChunk`, or `Reset`. Responses come back as `ServiceResponse`.

5. **Chunking**. Payloads larger than 65489 bytes are split. At most 256 chunks, 16 incomplete assemblies, and 16 MiB of buffered bytes. An assembly is dropped 60 seconds after it was created. Any framing error poisons that decoder.

6. **`/link-control`**. Each JSON object is prefixed with a little-endian `uint32` length. A length of 0 is a keepalive and is not parsed. `link.register` is the first device message and includes `platform`, `device_family`, `model_id`, `is_wakeup_supported`, and the live `commands_v2` map. `link.invoke` runs a handler and answers with `link.result`. At most 4 invokes run at once. `link.unpaired` and `node.unpaired` end the session. Reconnect delay starts at 2 seconds and doubles up to 60 seconds. A session that stays up for 30 seconds resets the delay.

7. **`/chat/stream`**. `LinkSession.sendImage` posts `POST /chat/stream` on the same Noise WebSocket, multiplexed by a fresh `stream_id`. Target service is daemon (`0`). Headers are `Content-Type: application/json`, `x-request-id`, and `x-app-id: musegadget`. JSON bodies of at most 64 KiB go in one `ApplicationRequest` with `end_body = true`. Larger bodies start with an empty request and follow with 16 KiB `BodyChunk` frames. The response is collected on that `stream_id` up to 1 MiB. Timeout is 60 seconds; timeout or cancellation sends a stream reset. Encryption and WebSocket send share one lock so Noise nonces stay ordered when a chat upload runs beside `/link-control`. `send_image` creates a user turn in Muse chat, so unbounded periodic polling must be avoided. `screen.send_to_chat` uses this path and returns `status`, `byte_size`, `image_width`, `image_height`, and `mime_type`.

## Payload budgets

| Budget | Limit | Where it is enforced |
| --- | --- | --- |
| `/link-control` outbound JSON | 256 KiB (`262144` bytes), excluding the 4-byte length prefix | `boundedLinkResult` and `OutboundBudget.enforce` replace an oversized `link.result` with `result exceeds 256 KiB outbound cap` before framing. `encodeLinkControlPayload` still throws `LinkControlError.payloadTooLarge` |
| Producer safe budget | 240 KiB (`245760` bytes) of the same `link.result` JSON, measured with a 36-character probe id | `terminal.read` shrinks or switches to base64 before it returns. The hard cap stays 262144 so a 170 KiB screenshot still fits |
| `/link-control` inbound JSON | 4 MiB | `LinkControlDecoder` |
| Noise chunk | 65489 bytes | encoder chunk count and decoder |
| Chunks per payload | 256 | encoder and decoder |
| Reassembly | 16 MiB and 60 seconds | `NoiseFrameDecoder` |
| Command output | 96 KiB (`98304` bytes) per stream | `system.run`, with `truncated: true` |
| Screenshot binary | 170 KiB (`174080` bytes) | `ImageBudgetEncoder` before base64 |
| Chat image binary | 2 MiB (`2097152` bytes) | `send_image` validation; `screen.send_to_chat` capture budget |
| `ui.tree` result JSON | 200000 bytes, caller default 180000 | UTF-8 size of `{"ok":true,"payload":...}` in `AXTreeEngine`. Requested `max_bytes` above 200000 is clamped. 200000 is below 220000, so `method` and `id` on `link.result` still fit under 256 KiB |
| `terminal.read` data | 96000 bytes, then the 240 KiB JSON budget | `max_bytes` is clamped to 96000. Text is kept when the whole `link.result` fits in 240 KiB. Otherwise base64 is used when it carries more bytes, or the chunk is shortened on a UTF-8 boundary and `next_cursor` matches the bytes returned |
| `file.read` / `file.write` chunk | 64 KiB (`65536` bytes) | Decoded chunk cap. `file.read` repeats the bytes in `data_b64` and `data_base64`; both fields plus JSON stay under 256 KiB |

96 KiB per stream is what keeps a normal ASCII `link.result` under the 256 KiB cap after JSON framing. Control bytes expand to `\u00XX`, so `terminal.read` does not rely on the byte cap alone: it serializes the full `link.result` and, above 240 KiB, prefers base64 or a shorter prefix. A screenshot is capped at 170 KiB of image bytes so that base64 (about 4/3) plus the JSON fields stay under the same 256 KiB cap. The encoder drops JPEG quality along a fixed ladder, then scales the bitmap down uniformly, and repeats. PNG does not use the quality ladder. If a result still does not fit, the registry or the session sends `result exceeds 256 KiB outbound cap` instead of the oversized payload.

## Coordinates

Quartz global points and AppKit points share the primary display but not the origin or the y direction. Quartz origin is the top-left of the primary display, y increases downward. AppKit origin is the bottom-left of that display, y increases upward. A point converts with `appKit.y = primaryHeight - quartz.y`. A rect converts with `appKit.y = primaryHeight - quartz.y - height`, which is its own inverse. Displays with negative Quartz origins and different backing scales stay in the same global space.

`screen.capture` reports `logical_bounds` in Quartz points. `scale_factor` is pixels per point of the captured bitmap before the budget encoder runs. `image_to_logical_scale` is encoded `image_width / logical_bounds.width` after any downscale. `input.mouse` `from_image` uses that same mapping: image pixel to Quartz point via `logical_bounds`, then to AppKit only when a caller needs the bottom-left space. ScreenCaptureKit `sourceRect` is expressed in the display's own frame; if that frame matches the AppKit flip of `CGDisplayBounds`, the crop is flipped inside the display before it is passed to the filter.

## Module boundaries

`MuseProtocol` does not import AppKit and does not know about commands. It accepts a `CommandHandler` and a `DeviceDescription` whose `commandsV2` map is whatever the caller registered.

`MuseMacControlPlatform` is the only target that imports ScreenCaptureKit, AppKit, ApplicationServices, and Carbon. It also imports `MuseProtocol` so an accessibility snapshot can be encoded as `JSONValue`. It captures images, plans CGEvents without posting them until a caller asks, lists windows, launches or activates applications, and reads or performs Accessibility actions. Planning and coordinate conversion do not require TCC. Accessibility calls run off the main thread. `NSWorkspace` lookups stay on the main thread.

`MuseMacControlCore` depends on `MuseProtocol` and `MuseMacControlPlatform`. It owns the command schemas and dispatches 37 `commands_v2` capabilities: `system.run`, `device.health`, `device.guide`, `screen.capture`, `screen.send_to_chat`, `input.mouse`, `input.keyboard`, `window.list`, `app.list`, `app.launch`, `app.activate`, `ui.tree`, `ui.action`, `action.batch`, `terminal.open`, `terminal.write`, `terminal.read`, `terminal.resize`, `terminal.signal`, `terminal.close`, `terminal.list`, `file.read`, `file.write`, and the optional `msg.*` set (`msg.accounts`, `msg.chats`, `msg.messages`, `msg.search`, `msg.resolve_contact`, `msg.send`, `msg.send_media`, `msg.send_voice`, `msg.edit`, `msg.delete`, `msg.get_media`, `msg.process_media`, `msg.media_job_status`, `msg.autonomy`). `action.batch` runs 1 to 30 UI steps in one invoke. `CommandTelemetry` keeps the last 200 command timings with no params. `screen.send_to_chat` captures up to 2 MiB and calls `LinkSession.sendImage` on the live session. `device.guide` returns a Markdown usage guide of at most 4096 bytes. `macDeviceDescription` fills the wire fields the VM already understands: `platform = "macos"`, `device_family = "mac"`. Messaging is off by default: with `messagingEnabled == false` or no configured accounts, no WhatsApp or Telegram worker is spawned, and `msg.*` returns `messaging_disabled`. Enabling the kill switch stops messaging workers.

## Terminal sessions

`TerminalSessions` is a lock-protected manager. `terminal.open` allocates a PTY with `posix_openpt` (`O_NOCTTY`, so the parent does not adopt the slave), then `fork` and `exec`. The child calls `setsid`, `ioctl(TIOCSCTTY)`, and `dup2` onto 0, 1, and 2, closes other descriptors, and resets signals before `execve`. The default shell is an absolute `$SHELL`, or `/bin/zsh`. Default args are `["-l"]`. The default working directory is the user’s home. PATH starts with the same Homebrew and system directories as the desktop bridge. The remaining environment is the process environment plus `TERM=xterm-256color` unless the caller overrides it. `system.run` does not inherit that environment.

At most 16 sessions exist. The 17th open returns `session_limit`. Each session has a reader thread and a 1 MiB ring. The ring records a monotonic produced offset. `terminal.read` `cursor` addresses that offset. An omitted cursor continues from the previous `next_cursor` for the session, or 0. Bytes overwritten before `cursor` are reported as `dropped_bytes` and are not returned. `max_bytes` defaults to 65536 and is clamped to 96000. `wait_ms` defaults to 0 and is clamped to 5000. UTF-8 text is returned in `data` when that `link.result` is at most 240 KiB. Invalid UTF-8, and control-heavy text that would exceed that budget, is returned as `data_base64` with `encoding` `base64`. A shortened chunk re-reads from the original cursor with `max_bytes` equal to the bytes actually returned, so the session cursor and `next_cursor` stay aligned. An incomplete sequence at the end of a chunk is held back while more output is buffered.

`terminal.signal` sends the signal to the foreground process group from `tcgetpgrp(master)`. If that call does not return a group, the signal goes to the shell's process group (`kill(-pid, sig)`, because `setsid` makes the pid the process group id). Accepted names are `SIGINT`, `SIGTERM`, `SIGKILL`, `SIGHUP`, `SIGTSTP`, and `SIGCONT`. `terminal.resize` uses `TIOCSWINSZ` and then `SIGWINCH` to that same group.

`terminal.close` sends `SIGHUP`, waits 500 ms, then `SIGTERM`, waits 500 ms, then `SIGKILL` if needed, closes the master, reaps the child with `waitpid`, and drops the session. A shell that exits on its own stays in `terminal.list` with `exit_code` until `terminal.close`. In that list, `next_cursor` is the produced high-water mark. App termination and `atexit` close every session.

On macOS a non-blocking read of the master can keep returning `EAGAIN` after the child has become a zombie, and `poll` can report `POLLHUP` while the slave is still open. The reader treats a zero read or `EIO` as EOF and also calls `waitpid(WNOHANG)` while idle, so `running` and `exit_code` update after the shell exits.

## File operations

`file.read` and `file.write` use the Muse gadget SDK names and the aliases `max_bytes`, `data_base64`, `expected_sha256`, and `create_dirs`. Paths are absolute. The decoded chunk cap is 64 KiB so the base64 JSON result stays under the 256 KiB `/link-control` outbound limit.

`file.read` returns `path`, `size`, `offset`, `next_offset`, `eof`, `data_b64`, plus `total_size`, `bytes_read`, `data_base64`, and `sha256`. `sha256` covers the returned chunk only.

`file.write` stores chunks in `.<filename>.musemaccontrol-partial` beside the target. Offset 0 truncates that partial, which also drops an abandoned upload. Each later `offset` must equal the bytes already in the partial. On the final chunk the partial is hashed, checked against `sha256` or `expected_sha256` when one was sent, and `rename`d over the target. A hash mismatch or `overwrite: false` when the target exists deletes the partial and returns `failed`. If `final` is omitted and `offset` is 0, the write is final, so a single-chunk upload is atomic. If `final` is omitted on a later chunk, the chunk is not final. There is no separate append mode. Leftover partials are not garbage-collected except by a new upload at offset 0, a hash mismatch, or an overwrite refusal.

## Credentials, supervisor, and lifecycle

`CredentialStore` sits on a `CredentialBackend`. The app uses `KeychainCredentialBackend` (generic password, service = bundle identifier, `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`). Tests use `InMemoryCredentialBackend`. `importAuthState` reads one explicit file and writes the store. `TokenRefresher` calls `DeviceTokenAPI.refreshDeviceToken` when `access_token_saved_at` is missing or at least 10800 seconds old, and when `refreshNow` is asked after a 401. The new pair is saved before the caller reconnects. One refresh runs at a time.

`ConnectionSupervisor` selects the VM, builds `LinkSessionConfig` with the VM auth token, and passes a handler that calls `CommandRegistry.run`. `LinkSession` exposes `stop()`, `reconnectNow()` (sets the reconnect flag, resets backoff, closes the transport), `updateAuthorizationToken`, and `updateConnection`. `notices` is an `AsyncStream` of phase and attempt events. `run()` still returns `unpaired` without reconnecting, and a plain close still uses the 2–60 second backoff unless `reconnectNow` was requested. `StatusCache` is readable from the menu without awaiting the actor.

`LifecycleMonitor` takes a sleep source, a network-path source, and a `LinkControlling` target. The app adapters are `NSWorkspace` will-sleep / did-wake and `NWPathMonitor`. Sleep calls `suspendForSleep`. Wake calls `ensureFreshToken` then `reconnectWithBackoffReset`, which starts a new session rather than continuing the old backoff. An unsatisfied path calls `markOffline`. A later satisfied path, or a change in the sorted interface list, reconnects. The same event twice is dropped.

`KillSwitch.shared` is checked at the start of `CommandRegistry.run` while a recursive lock is held, so a test can force the switch for one invoke without racing other tests. The default store is in memory. The app replaces it with `UserDefaults` key `killSwitchActive`. The menu item, **Pause** / **Resume**, and the control-panel toggle share that gate. The app does not register a global keyboard shortcut. `setKillSwitch(active: true)` stops the session and closes PTY sessions.

SIGTERM and SIGINT are caught with retained `DispatchSource` signal sources. The daemon stops the supervisor and closes PTY sessions, then exits 0. The GUI returns `terminateLater` from `applicationShouldTerminate` and replies asynchronously after cleanup or a 1.5 second timeout. The same gate prevents duplicate cleanup on a concurrent signal.

The launch-agent plist is `Label`, `ProgramArguments` = `[executable]`, `RunAtLoad` = true. `LaunchAgentFiles` only writes the directory it is given. `launchctl bootstrap` / `bootout gui/<uid>` runs only from the CLI and the menu toggle, not from tests.

## macOS TCC and signing

The app is not sandboxed. `device.health` uses `sysctl`, `host_statistics64`, and `FileManager` / `statfs`, which do not prompt. `system.run` uses `posix_spawn` of `/bin/bash` in a new session so a timeout can `killpg` the child. The child gets a small environment (`PATH`, `HOME`, `USER`, `LOGNAME`, `LANG`, `TMPDIR`) rather than the parent's variables.

Screen Recording and Accessibility are checked and never requested. `screen.capture` calls `CGPreflightScreenCaptureAccess` and returns `permission_denied: screen_recording` when it is false. `input.mouse`, `input.keyboard`, `ui.tree`, and `ui.action` call `AXIsProcessTrusted` and return `permission_denied: accessibility` when it is false. Parameters are validated before that check, so a bad request does not post events, does not touch an accessibility element, and does not depend on the permission. The menu and `--check-permissions` also call `AEDeterminePermissionToAutomateTarget` on System Events with `askUserIfNeeded` false. `noErr` is granted, `errAEEventNotPermitted` is missing, and `errAEEventWouldRequireUserConsent` or any other status is unknown. `scripts/build-app.sh` sets `NSScreenCaptureUsageDescription` and `NSAppleEventsUsageDescription`. There is no Accessibility usage string because the process does not call `AXIsProcessTrustedWithOptions`. `CFBundleShortVersionString` is 0.4.1 and `CFBundleVersion` is 5, matching `museProtocolVersion`.

`ui.tree` walks `AXChildren` from `AXUIElementCreateApplication`. Refs are role-code plus sibling index (`w0/c2/b1`). `ui.action` replays that path and refuses a role mismatch with `stale_ref` instead of acting on a different element. Each element used for the command gets its own `AXUIElementSetMessagingTimeout` (at most 2 seconds). The process-wide timeout is left unchanged because it is shared by concurrent invokes. `kAXPositionAttribute` is already the Quartz top-left point (menu-bar screen origin, y down), so window moves do not flip coordinates. The encoded command result is capped at 200000 bytes, under the 256 KiB `/link-control` outbound limit.

`window.list` uses `CGWindowListCopyWindowInfo`. Without Screen Recording the window titles can be empty; ids, bounds, and owning apps are still filled from the window list and `NSWorkspace`.

`scripts/build-app.sh` signs `dist/MuseMacControl.app` and copies `assets/AppIcon.icns` into `Contents/Resources`. `APP_SIGN_IDENTITY` wins when set. Otherwise the script takes the first `Apple Development` identity from `security find-identity -v -p codesigning`, and falls back to an ad-hoc signature (`-`) when the machine has none. `--adhoc` or `SIGN_IDENTITY=-` skips identity lookup and signs with `codesign --force --deep --sign -`. The GUI uses regular activation with a Dock icon and a status item. Reopening restores the control panel or setup window. `LSMinimumSystemVersion` is 14.0.

Distribution signing (Developer ID, hardened runtime, notarization) is intentionally not part of this build.
