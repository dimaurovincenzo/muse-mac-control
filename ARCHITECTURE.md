# Architecture

MuseMacControl is a macOS peer of the Muse gadget. The VM authenticates the WebSocket, then both sides run Noise_XX_25519_AESGCM_SHA256. After the handshake, application bytes are protobuf envelopes inside encrypted Noise frames. The long-lived control stream is `POST /link-control`: length-prefixed JSON, not a second socket.

```mermaid
flowchart LR
    subgraph app [MuseMacControlApp]
        CLI["CLI flags"]
        Menu["Menu bar"]
    end
    subgraph core [MuseMacControlCore]
        Registry["commands_v2"]
    end
    subgraph platform [MuseMacControlPlatform]
        Screen["ScreenCaptureKit"]
        Input["CGEvent and Carbon"]
        Apps["NSWorkspace windows and apps"]
        AX["Accessibility tree and actions"]
    end
    subgraph protocol [MuseProtocol]
        API["MuseAPIClient"]
        Session["LinkSession"]
        Noise["Noise XX + NoiseTransport"]
        Frames["Protobuf frames and chunking"]
        Control["/link-control codec"]
    end
    CLI --> Registry
    Menu --> Registry
    Session --> Registry
    Registry --> Screen
    Registry --> Input
    Registry --> Apps
    Registry --> AX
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

## Payload budgets

| Budget | Limit | Where it is enforced |
| --- | --- | --- |
| `/link-control` outbound JSON | 256 KiB (`262144` bytes), excluding the 4-byte length prefix | `encodeLinkControlPayload` throws `LinkControlError.payloadTooLarge` before any byte is framed or written |
| `/link-control` inbound JSON | 4 MiB | `LinkControlDecoder` |
| Noise chunk | 65489 bytes | encoder chunk count and decoder |
| Chunks per payload | 256 | encoder and decoder |
| Reassembly | 16 MiB and 60 seconds | `NoiseFrameDecoder` |
| Command output | 96 KiB (`98304` bytes) per stream | `system.run`, with `truncated: true` |
| Screenshot binary | 170 KiB (`174080` bytes) | `ImageBudgetEncoder` before base64 |
| `ui.tree` result JSON | 200000 bytes, caller default 180000 | UTF-8 size of `{"ok":true,"payload":...}` in `AXTreeEngine`. Requested `max_bytes` above 200000 is clamped. 200000 is below 220000, so `method` and `id` on `link.result` still fit under 256 KiB |

96 KiB per stream is what keeps a normal `link.result` under the 256 KiB cap after JSON framing. A screenshot is capped at 170 KiB of image bytes so that base64 (about 4/3) plus the JSON fields stay under the same 256 KiB cap. The encoder drops JPEG quality along a fixed ladder, then scales the bitmap down uniformly, and repeats. PNG does not use the quality ladder. If a result still does not fit, the session sends a short `ok: false` error instead of the oversized payload.

## Coordinates

Quartz global points and AppKit points share the primary display but not the origin or the y direction. Quartz origin is the top-left of the primary display, y increases downward. AppKit origin is the bottom-left of that display, y increases upward. A point converts with `appKit.y = primaryHeight - quartz.y`. A rect converts with `appKit.y = primaryHeight - quartz.y - height`, which is its own inverse. Displays with negative Quartz origins and different backing scales stay in the same global space.

`screen.capture` reports `logical_bounds` in Quartz points. `scale_factor` is pixels per point of the captured bitmap before the budget encoder runs. `image_to_logical_scale` is encoded `image_width / logical_bounds.width` after any downscale. `input.mouse` `from_image` uses that same mapping: image pixel to Quartz point via `logical_bounds`, then to AppKit only when a caller needs the bottom-left space. ScreenCaptureKit `sourceRect` is expressed in the display's own frame; if that frame matches the AppKit flip of `CGDisplayBounds`, the crop is flipped inside the display before it is passed to the filter.

## Module boundaries

`MuseProtocol` does not import AppKit and does not know about commands. It accepts a `CommandHandler` and a `DeviceDescription` whose `commandsV2` map is whatever the caller registered.

`MuseMacControlPlatform` is the only target that imports ScreenCaptureKit, AppKit, ApplicationServices, and Carbon. It also imports `MuseProtocol` so an accessibility snapshot can be encoded as `JSONValue`. It captures images, plans CGEvents without posting them until a caller asks, lists windows, launches or activates applications, and reads or performs Accessibility actions. Planning and coordinate conversion do not require TCC. Accessibility calls run off the main thread. `NSWorkspace` lookups stay on the main thread.

`MuseMacControlCore` depends on `MuseProtocol` and `MuseMacControlPlatform`. It owns the command schemas and dispatches `system.run`, `device.health`, `screen.capture`, `input.mouse`, `input.keyboard`, `window.list`, `app.list`, `app.launch`, `app.activate`, `ui.tree`, and `ui.action`. `macDeviceDescription` fills the wire fields the VM already understands: `platform = "macos"`, `device_family = "mac"`.

`MuseMacControlApp` is a shell. It does not open a socket and it does not embed a token. A later phase will own the pairing file and call `LinkSession.run()`.

## macOS TCC and signing

The app is not sandboxed. `device.health` uses `sysctl`, `host_statistics64`, and `FileManager` / `statfs`, which do not prompt. `system.run` uses `posix_spawn` of `/bin/bash` in a new session so a timeout can `killpg` the child. The child gets a small environment (`PATH`, `HOME`, `USER`, `LOGNAME`, `LANG`, `TMPDIR`) rather than the parent's variables.

Screen Recording and Accessibility are checked and never requested. `screen.capture` calls `CGPreflightScreenCaptureAccess` and returns `permission_denied: screen_recording` when it is false. `input.mouse`, `input.keyboard`, `ui.tree`, and `ui.action` call `AXIsProcessTrusted` and return `permission_denied: accessibility` when it is false. Parameters are validated before that check, so a bad request does not post events, does not touch an accessibility element, and does not depend on the permission. `scripts/build-app.sh` sets `NSScreenCaptureUsageDescription` on the app bundle. There is no Accessibility usage string because the process does not call `AXIsProcessTrustedWithOptions`.

`ui.tree` walks `AXChildren` from `AXUIElementCreateApplication`. Refs are role-code plus sibling index (`w0/c2/b1`). `ui.action` replays that path and refuses a role mismatch with `stale_ref` instead of acting on a different element. Each element used for the command gets its own `AXUIElementSetMessagingTimeout` (at most 2 seconds). The process-wide timeout is left unchanged because it is shared by concurrent invokes. `kAXPositionAttribute` is already the Quartz top-left point (menu-bar screen origin, y down), so window moves do not flip coordinates. The encoded command result is capped at 200000 bytes, under the 256 KiB `/link-control` outbound limit.

`window.list` uses `CGWindowListCopyWindowInfo`. Without Screen Recording the window titles can be empty; ids, bounds, and owning apps are still filled from the window list and `NSWorkspace`.

`scripts/build-app.sh` signs `dist/MuseMacControl.app`. `APP_SIGN_IDENTITY` wins when set. Otherwise the script takes the first `Apple Development` identity from `security find-identity -v -p codesigning`, and falls back to an ad-hoc signature (`-`) when the machine has none. `LSUIElement` is true, so a signed menu-bar launch does not show a Dock icon. The runtime also sets the accessory activation policy for `swift run`.

Distribution signing (Developer ID, hardened runtime, notarization) is intentionally not part of this build.
