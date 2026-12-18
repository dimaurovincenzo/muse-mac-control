# MuseMacControl

Menu-bar agent that speaks the Muse gadget protocol on macOS. The Swift package implements Noise XX, the protobuf service envelopes, `/link-control`, and the command set below.

The default bundle identifier is `io.musemaccontrol.app`. Override it with `APP_BUNDLE_ID` when assembling the app. No credentials, tokens, or machine-specific paths are built into the tree.

## Layout

| Target | Role |
| --- | --- |
| `MuseProtocol` | Noise XX, protobuf wire codec, chunking, `/link-control`, WebSocket `LinkSession`, Muse HTTP client |
| `MuseMacControlPlatform` | ScreenCaptureKit, CGEvent, Carbon key layout, NSWorkspace, Accessibility |
| `MuseMacControlCore` | `commands_v2` registry and command dispatch |
| `MuseMacControlApp` | Menu-bar shell and CLI flags |
| `MuseProtocolTests` | Protocol and command tests, including an optional Python interop check |
| `MuseMacControlPlatformTests` | Coordinate mapping, image budget, input planning, accessibility snapshots, live window and app lists |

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

### ui.tree

Returns a compact accessibility tree for one running app. `pid`, `bundle_id`, and `app_name` are mutually exclusive. If all three are omitted, the target is `NSWorkspace`'s frontmost application. `window_title` (case-insensitive substring) and `window_index` are also mutually exclusive. `window_index` counts `AXWindow` elements in the application's `AXChildren` order, starting at 0. It is not the sibling index used in a ref.

The root is `AXUIElementCreateApplication`. With a window selector, the snapshot root is that window and the payload includes `window` `{index, ref, title?}`. Otherwise the root ref is `app`.

Each node may contain `ref`, `role`, `subrole`, `title`, `description`, `identifier`, `value`, `enabled`, `focused`, `frame` `{x, y, width, height}`, `actions`, and `children`. Empty strings, missing attributes, empty action lists, and empty child lists are omitted. `value` is stringified and cut to 256 characters. Other text attributes are read up to 1024 characters. `frame` is `kAXPositionAttribute` plus `kAXSizeAttribute`. The Accessibility position is already the top-left corner in logical points, origin at the menu-bar screen, y down, which is the same Quartz space as `screen.capture`. `actions` are the element's AX action names (`AXPress`, `AXRaise`, and so on). At most 1024 children are read from one element.

A ref is a stable path for `ui.action`. `app` means the application. Every other ref is one or more segments separated by `/`. A segment is a role code plus the 0-based index of that element among its parent's children, in `AXChildren` order. The code is case-sensitive. `w0/c2/b1` is child 0 (a window), its child 2 (a role whose code is `c`), its child 1 (a button). A window-scoped tree does not renumber: if the menu bar is child 0 and the first window is child 1, that window's ref is `w1` even when `window_index` is 0.

| Code | Roles |
| --- | --- |
| `w` | `AXWindow` |
| `b` | `AXButton`, `AXMenuButton` |
| `k` | `AXCheckBox` |
| `r` | `AXRadioButton` |
| `p` | `AXPopUpButton` |
| `cb` | `AXComboBox` |
| `t` / `ta` / `sf` | `AXTextField` / `AXTextArea` / `AXSearchField` |
| `s` / `h` | `AXStaticText` / `AXHeading` |
| `l` | `AXLink` |
| `m` / `mi` / `mb` / `mbi` | `AXMenu` / `AXMenuItem` / `AXMenuBar` / `AXMenuBarItem` |
| `sl` / `inc` / `vi` | `AXSlider` / `AXIncrementor` / `AXValueIndicator` |
| `g` / `sc` | `AXGroup` / `AXScrollArea` |
| `li` / `o` / `tbl` / `rw` / `ce` | `AXList` / `AXOutline` / `AXTable` / `AXRow` / `AXCell` |
| `i` / `tb` / `sh` / `d` / `web` | `AXImage` / `AXToolbar` / `AXSheet` / `AXDialog` / `AXWebArea` |
| `dt` / `tab` / `sw` / `tg` / `cw` | `AXDisclosureTriangle` / `AXTab` / `AXSwitch` / `AXToggle` / `AXColorWell` |
| `c` | every other role |

`max_depth` is 1 through 12 (default 6). The snapshot root is level 1, so 1 returns only the root. `max_nodes` is 1 through 600 (default 250). Values outside those ranges are `invalid_params`. `max_bytes` is the UTF-8 size of the command result `{"ok":true,"payload":...}` (default 180000). A value below 1 is `invalid_params`. A value above 200000 is clamped to 200000, which is under 220000 and leaves room for the `link.result` method and id under the 256 KiB outbound cap. The walk drops nodes for depth, node count, the 1024-child read cap, or the deadline first. If the encoded result is still over `max_bytes`, the deepest node, then the last node at that depth, is removed until it fits. `truncated` is true when any of that happens, and `truncation_reason` is the first of `max_depth`, `max_nodes`, `timeout`, or `max_bytes`.

`interactive_only` keeps buttons, menu buttons, pop-ups, combo boxes, text fields, text areas, search fields, checkboxes, radio buttons, switches, toggles, sliders, incrementors, value indicators, menus, menu items, menu bars, menu bar items, links, disclosure triangles, tabs, color wells, and date/time areas. `AXStaticText` and `AXHeading` are kept only when title, description, or value is non-empty. Any other node is structural: it stays only when a kept descendant remains, and the snapshot root always stays. Empty structural nodes are pruned. Children are not promoted and indexes are not compacted, so a ref from the filtered tree still resolves on the raw child list.

`focused_only` returns the application's focused element as one node, with the same fields and no descendants. `ref` is included when a bounded walk can find that element. The payload also has `app` `{pid, app_name, bundle_id}`, `node_count`, and `truncated`.

`timeout_ms` is 1 through 30000 (default 8000). Each element used by the command gets `AXUIElementSetMessagingTimeout` of at most 2 seconds, so one hung attribute cannot block for the system default. The process-wide timeout is not changed. Parameters are validated before the Accessibility check. If `AXIsProcessTrusted` is false the result is `permission_denied: accessibility`. The command does not prompt.

### ui.action

Performs one action on one element in the same app and window scope as `ui.tree`. The target is exactly one of `ref`, `query`, or `focused: true`. A ref is resolved by replaying `AXChildren` indexes from the application and checking the role code at each step. The same window selector must be used, because the first segment has to be that window. If the index is missing, the result is `not_found: ref ...`. If the index exists but the role code changed, the result is `stale_ref: ...` and nothing is performed. `query` is an object with `role`, exact `title`, case-insensitive `title_contains`, `identifier`, and `index` (default 0). The fields that are present are combined. The walk is preorder, depth 12, at most 600 nodes. `focused: true` uses `AXFocusedUIElement` and, when a window is selected, requires the element to sit inside that window.

| `action` | Effect |
| --- | --- |
| `press` | `AXPress` |
| `raise` | `AXRaise` |
| `confirm` | `AXConfirm` |
| `cancel` | `AXCancel` |
| `show_menu` | `AXShowMenu` |
| `focus` | sets `AXFocused` to true, then `AXRaise` on the containing window when that window supports it |
| `set_value` | sets `AXValue` from `value` (string, number, or bool) after checking the attribute is settable |
| `move_window` | sets `AXPosition` on the target window, or the window that contains the target. `x` and `y` are Quartz points |
| `resize_window` | sets `AXSize` on that window. `width` and `height` must be positive |
| `perform` | runs `name`, which must look like `AXIncrement` and must be one of the element's actions |

An action that the element does not list returns `action_unsupported`. An attribute that is not settable returns `attribute_unsupported`. The success payload is `ok`, `action`, `target_role`, `target_title` when present, `frame` when available, and `ref` when known.

`AXError` values map as follows. There is no AX timeout code; a missed command deadline is `timeout: accessibility request exceeded the deadline`.

| `AXError` | Message |
| --- | --- |
| failure | `failed: ...` |
| illegal argument | `illegal_argument: ...` |
| invalid element | `invalid_element: ...` |
| invalid observer | `invalid_element: observer ...` |
| cannot complete | `cannot_complete: ...` |
| attribute unsupported | `attribute_unsupported: ...` |
| action unsupported | `action_unsupported: ...` |
| notification unsupported | `notification_unsupported: ...` |
| not implemented | `not_implemented: ...` |
| notification already registered | `notification_already_registered: ...` |
| notification not registered | `notification_not_registered: ...` |
| API disabled | `api_disabled: permission_denied: accessibility` |
| no value | `no_value: ...` |
| parameterized attribute unsupported | `parameterized_attribute_unsupported: ...` |
| not enough precision | `not_enough_precision: ...` |

The Accessibility check is the same as `ui.tree`: after parameter validation, `permission_denied: accessibility` when the process is not trusted, and no prompt.

## Coordinates

Quartz global points use the top-left of the primary display as origin and increase y downward. AppKit points use the bottom-left of that same display and increase y upward. Displays may have negative origins and different backing scales. Image pixels are relative to `logical_bounds` of one capture: pixel `(0, 0)` is the top-left of that rect. After a budget downscale, convert with `image_to_logical_scale` (encoded pixels per point), not with the pre-scale `scale_factor`.

## Permissions

Screen Recording is required for real captures and for window titles. Accessibility is required to post mouse and keyboard events and to read or change the accessibility tree (`ui.tree`, `ui.action`). The commands never raise the system prompt; they return `permission_denied` when the check fails. The assembled app includes `NSScreenCaptureUsageDescription`. Grant both in System Settings, Privacy & Security, then restart the app.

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
