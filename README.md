# MuseMacControl

Menu-bar agent that speaks the Muse gadget protocol on macOS. The Swift package implements Noise XX, the protobuf service envelopes, `/link-control`, and the command set below.

The default bundle identifier is `io.musemaccontrol.app`. Override it with `APP_BUNDLE_ID` when assembling the app. No credentials, tokens, or machine-specific paths are built into the tree.

## Layout

| Target | Role |
| --- | --- |
| `MuseProtocol` | Noise XX, protobuf wire codec, chunking, `/link-control`, WebSocket `LinkSession`, Muse HTTP client |
| `MuseMacControlPlatform` | ScreenCaptureKit, CGEvent, Carbon key layout, NSWorkspace |
| `MuseMacControlCore` | `commands_v2` registry and command dispatch |
| `MuseMacControlApp` | Menu-bar shell and CLI flags |
| `MuseProtocolTests` | Protocol and command tests, including an optional Python interop check |
| `MuseMacControlPlatformTests` | Coordinate mapping, image budget, input planning, live window and app lists |

`system.run` executes a shell on this Mac. `input.mouse` and `input.keyboard` post events into the current session. Treat a paired Muse as a trusted operator.

## Commands

Every command is registered in `CommandRegistry` and advertised in `commands_v2` on `link.register`. `platform` stays `macos` and `device_family` stays `mac`. Invalid parameters return `invalid_params: ...`. A missing display, window, or application returns `not_found: ...`.

### screen.capture

Captures the main display, a `display_id`, a `window_id`, or a `crop` rect `{x, y, width, height}` in logical Quartz global points (top-left origin, y down). Optional `max_width` and `max_height` fit the bitmap before encoding. `format` is `jpeg` (default), `png`, or `webp`. WebP is used only when ImageIO can encode it; otherwise the result is `unsupported_format: webp`. `quality` is 1–100 (default 80).

The encoder lowers JPEG quality, then scales the bitmap down, until the binary image is at most 170 KiB (174080 bytes). That keeps the base64 JSON result under the 256 KiB `/link-control` outbound cap.

Result fields: `image_base64`, `mime_type`, `byte_size`, `image_width`, `image_height`, `logical_bounds` `{x, y, width, height}` (Quartz points), `scale_factor`, `image_to_logical_scale`, and `display_id` or `window_id` when the capture is a single display or window. `scale_factor` is source pixels per logical point before any budget downscale (2.0 on a Retina display captured at native resolution). `image_to_logical_scale` is encoded pixels per logical point after that downscale. A crop that spans more than one display omits `display_id`.

If Screen Recording is not granted, the command returns `permission_denied: screen_recording`. It checks `CGPreflightScreenCaptureAccess` and does not call `CGRequestScreenCaptureAccess`.

### input.mouse

`action` is `move`, `click`, `double_click`, `triple_click`, `right_click`, `middle_click`, `down`, `up`, `drag`, or `scroll`. Coordinates are logical Quartz `x` and `y`. `drag` uses `from_x`, `from_y`, `to_x`, `to_y` and posts interpolated steps. `scroll` uses `delta_x`, `delta_y`, and `unit` (`pixel` or `line`). Optional `button` (`left`, `right`, `middle`) and `modifiers` (`cmd`/`command`, `ctrl`/`control`, `opt`/`alt`/`option`, `shift`, `fn`).

`from_image` reinterprets those coordinates as pixels of a previous capture. It requires `image_width`, `image_height`, and `logical_bounds`. The same converter used by `screen.capture` maps them to Quartz points.

If Accessibility is not granted, the command returns `permission_denied: accessibility`. It checks `AXIsProcessTrusted` and does not prompt.

### input.keyboard

`action` is `type_text`, `key_press`, or `shortcut`. `type_text` sends the full Unicode string, including composed characters, with `CGEventKeyboardSetUnicodeString`, split so a chunk never breaks a grapheme cluster or a surrogate pair. `shortcut` requires `key` and `modifiers`. `key_press` takes `key` and optional modifiers.

Named keys: `return`/`enter`, `tab`, `escape`/`esc`, `space`, `delete`/`backspace`, `forward_delete`/`del`, arrows (`up`, `down`, `left`, `right`), `home`, `end`, `page_up`, `page_down`, and `f1`–`f12`. Other characters are resolved with `UCKeyTranslate` on the active layout (`TISCopyCurrentKeyboardLayoutInputSource`), so `c`, `v`, and `/` follow that layout under Command. A US ANSI table is used only when layout data is unavailable. The result `keycode_method` is `layout`, `us_ansi_fallback`, `special_key`, or `unicode`. The same Accessibility check as the mouse applies.

### window.list, app.list, app.launch, app.activate

`window.list` returns on-screen windows, front to back, optionally filtered by `app_name` or `bundle_id`. Each window has `window_id`, `pid`, `app_name`, `bundle_id`, `title`, `bounds` `{x, y, width, height}` in Quartz points, `layer`, and `is_on_screen`. Without Screen Recording, titles may be empty; the list itself still returns.

`app.list` returns running applications: `pid`, `name`, `bundle_id`, `is_active`, `is_hidden`.

`app.launch` opens an application by `path`, otherwise `bundle_id`, otherwise `app_name`, and waits up to `timeout_ms` (default 30000, max 120000). `app.activate` brings one to the front by `pid`, otherwise `bundle_id`, otherwise `app_name`.

## Coordinates

Quartz global points use the top-left of the primary display as origin and increase y downward. AppKit points use the bottom-left of that same display and increase y upward. Displays may have negative origins and different backing scales. Image pixels are relative to `logical_bounds` of one capture: pixel `(0, 0)` is the top-left of that rect. After a budget downscale, convert with `image_to_logical_scale` (encoded pixels per point), not with the pre-scale `scale_factor`.

## Permissions

Screen Recording is required for real captures and for window titles. Accessibility is required to post mouse and keyboard events. The commands never raise the system prompt; they return `permission_denied` when the check fails. The assembled app includes `NSScreenCaptureUsageDescription`. Grant both in System Settings, Privacy & Security, then restart the app.

## Build, test, sign

Requirements: Swift 6, macOS 14 or newer.

```bash
swift test
swift run MuseMacControl --version
swift run MuseMacControl --health
./scripts/build-app.sh
```

`scripts/build-app.sh` runs `swift build`, writes `dist/MuseMacControl.app` (`LSUIElement` so it stays out of the Dock), and checks the signature with `codesign --verify --deep --strict`.

The app binary accepts:

- `--version` — print the version and exit
- `--health` — print `device.health` JSON and exit
- `--headless` — stay running without a status item
- no flag — menu-bar mode

## Configuration

| Variable | Used by | Default |
| --- | --- | --- |
| `BUILD_CONFIG` | `scripts/build-app.sh` | `release` |
| `APP_BUNDLE_ID` | `scripts/build-app.sh` | `io.musemaccontrol.app` |
| `APP_SIGN_IDENTITY` | `scripts/build-app.sh` | first `Apple Development` identity, otherwise ad-hoc `-` |
| `MUSE_GADGET_SDK_PATH` | `MuseProtocolTests` | unset; the Python Noise interop test skips |

Point `MUSE_GADGET_SDK_PATH` at the `linux/src` directory of a Muse gadget SDK checkout (the directory that contains the `musegadget` package) to run the initiator against that tree's `NoiseXXResponder`. The test never embeds a home directory. `python3` on `PATH` must be able to import `cryptography`.

Connection parameters (API base URL, Noise host, VM id, bearer tokens) are passed into `MuseAPIClient` and `LinkSessionConfig` by the caller. Nothing in this repository stores them.

## Roadmap

- Persist pairing state and run `LinkSession` from the menu-bar app, with the 2s–60s reconnect loop already implemented in the library.
- Add file commands and a launchd agent.
- Developer ID signing and notarization. Ad-hoc and Apple Development signing are enough for local builds.
