# MuseMacControl

Menu-bar agent that speaks the Muse gadget protocol on macOS. Version **0.2.0** (`CFBundleVersion` 2). The Swift package implements Noise XX, the protobuf service envelopes, `/link-control`, the command set below, Keychain credential storage, and a connection supervisor.

The default bundle identifier is `io.musemaccontrol.app`. Override it with `APP_BUNDLE_ID` when assembling the app. No credentials, tokens, or machine-specific paths are built into the tree.

## Layout

| Target | Role |
| --- | --- |
| `MuseProtocol` | Noise XX, protobuf wire codec, chunking, `/link-control`, WebSocket `LinkSession`, Muse HTTP client |
| `MuseMacControlPlatform` | ScreenCaptureKit, CGEvent, Carbon key layout, NSWorkspace, Accessibility, PTY sessions, file IO, permission checks |
| `MuseMacControlCore` | `commands_v2` registry, credential store, token refresh, connection supervisor, lifecycle, kill switch, launch-agent plist |
| `MuseMacControlApp` | Menu bar, CLI, Keychain-backed store, sleep and network adapters |
| `MuseProtocolTests` | Protocol, credentials, lifecycle, kill switch, and command tests, including an optional Python interop check |
| `MuseMacControlPlatformTests` | Coordinate mapping, image budget, input planning, accessibility snapshots, live window and app lists, PTY sessions, file IO |

`system.run` executes a shell on this Mac. `terminal.*` keeps PTY sessions. `file.read` and `file.write` follow the Muse gadget SDK file contract and run as the current user on absolute paths. `input.mouse` and `input.keyboard` post events into the current session. Treat a paired Muse as a trusted operator.

## Onboarding and control panel

The menu-bar app opens Setup when the Keychain has no device token, or when Screen Recording or Accessibility is missing. **Open Setup / Onboarding…** and **Open Control Panel…** are always in the menu. `--show-onboarding` opens Setup on launch.

The interface is bilingual. **Language** in the menu, and the Auto / EN / IT control in Setup and the control panel, switch English and Italian immediately. **Auto** follows `Locale.preferredLanguages` and uses Italian when the first language starts with `it`. The choice is stored in `UserDefaults` under `io.musemaccontrol.language`. The assembled app ships `Contents/Resources/AppIcon.icns` and declares `CFBundleIconFile` = `AppIcon`.

```mermaid
flowchart LR
    Welcome["Welcome and local security"] --> SignIn["Muse sign-in"]
    SignIn --> Permissions["macOS permissions"]
    Permissions --> Ready["Connect and ready"]
    Ready --> Panel["Control panel"]
```

Sign-in is native: email or phone, optional region, one-time code, then account choice or two-factor when Muse asks for it, then a gadget SDK token minted into the Keychain. **Import from muse-auth JSON…** still reads a file you pick. Credentials that are already stored show an **Already Signed In** banner with present or absent only.

The control panel is the daily surface: connection pill, kill switch, uptime, command count, PTY sessions, the 23 exposed commands, permission status, connect and disconnect, launch at login, and a redacted activity log.

The pictures below are rendered from synthetic demo data in English. The same screens in Italian are `docs/screenshots/*-it.png`. They do not come from a Keychain, a network call, or a real machine name.

![Welcome](docs/screenshots/onboarding-welcome.png)

![Muse sign-in](docs/screenshots/onboarding-auth.png)

![macOS permissions](docs/screenshots/onboarding-permissions.png)

![Connect and ready](docs/screenshots/onboarding-ready.png)

![Control panel](docs/screenshots/dashboard.png)

## Runtime

`ConnectionSupervisor` owns one link. It loads credentials, refreshes the device token when it is at least 10800 seconds old, calls `fetch_vms`, and opens `LinkSession`. The WebSocket bearer is the VM auth token from that list, not the device access token. The VM is the stored `vm_id` when it is still in the list, otherwise the default VM, otherwise the first VM. The Noise host is the stored `noise_host`, or `hatch.metaaivm.com` when that field was not imported. The `link.register` node id is `device_id`. `identity_id` is stored when present and is not used as the node id.

Status is `disconnected`, `connecting`, `connected`, `reconnecting`, `killSwitchActive`, or `missingCredentials`, plus VM id, connected-since / uptime, commands executed, and the active PTY count. A command counts only when it is not rejected by the kill switch.

Phase changes, the VM list count, `authRejected`, `unpaired`, and each command result (`name` plus `ok` or `error`) are written to stderr and to an in-memory activity log of 100 entries. Every line passes through the same redaction as the credential logger. The log stores the phase and the count. It does not store tokens, URLs, parameters, or payloads.

On HTTP 401 from `fetch_vms`, and on a link close reported as `authRejected`, the supervisor refreshes the device pair, writes the new pair and `access_token_saved_at` before reconnecting, fetches VMs again, and updates the session's VM token. Refreshes are serialized: a second caller waits for the in-flight refresh.

Sleep closes the current session and cancels in-flight invokes. Wake refreshes a stale token, then connects again with backoff reset. An unsatisfied network path marks the link offline and stops it. The path becoming satisfied again, or the interface set changing, forces a clean reconnect with backoff reset. The first satisfied path only records a baseline. Duplicate sleep, wake, and path events are ignored.

`link.unpaired` stops the session and does not start another one. Disconnect does the same until Connect. Launch of the menu-bar app and `--run-daemon` call Connect when credentials exist and the kill switch is off. Import does not connect by itself.

`--run-daemon` treats the first `SIGTERM` or `SIGINT` as shutdown. It logs `[info] shutting down`, stops the sleep and network monitors, cancels an in-flight connect, stops the link, and closes PTY sessions. If that work is still running after 1.5 seconds, the process still exits 0. A second signal does not start a second shutdown.

Network and Keychain work for Connect, Disconnect, import, and the launch-agent toggle run off the main thread. The menu reads a cached status snapshot.

## Credentials

Import is one shot and only from a path the user gives: `--import-auth <path>` or the menu item **Import muse-auth credentials...** (`NSOpenPanel`). There is no default path. The import opens the file with `O_NOFOLLOW`, requires a regular file, and refuses a symlink. It reads at most 1 MiB and never writes or deletes the source. The JSON must be an object. `schema`, when present, must be the integer `1`. `device.access_token`, `device.refresh_token`, and `device.device_id` are required and non-empty. Optional `sdk_token`, `vm_id`, `noise_host`, `identity_id`, and `access_token_saved_at` are taken from the top level or from `device`. A missing optional field is listed in the success line (`imported; missing: ...`) and filled later: `vm_id` from `fetch_vms`, `noise_host` from the default host. `gadget_node_id` and `phone_device_id` are ignored. Errors name the problem and do not include file bytes.

Values are stored as generic-password Keychain items. The service string is the app bundle identifier, or `io.musemaccontrol.app` when the process has none. Accessibility is `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`. Account names are `access_token`, `refresh_token`, `device_id`, `sdk_token`, `vm_id`, `noise_host`, `identity_id`, and `access_token_saved_at`. `--status` and logs print `present` or `absent` only. Types that hold tokens redact `String(describing:)`, debug output, and reflection. The logger replaces known secret values of length 8 or more, `Authorization: Bearer ...`, `Bearer ...`, and `hatch_refresh:...` with `[redacted]`.

## Kill switch

The menu item **Kill Switch** and `UserDefaults` key `killSwitchActive` share one gate. The app installs that store at GUI and daemon start. Tests use an in-memory store and do not touch `UserDefaults`. While the switch is on, `CommandRegistry.run` returns `kill_switch_active: remote control is disabled` before the command runs, the supervisor disconnects, and reconnects are not started. Enabling the switch closes open PTY sessions. Disabling it leaves the link disconnected until Connect.

## Menu bar

`LSUIElement` is true and the process uses the accessory activation policy, so there is no Dock icon. The status item uses template SF Symbols: checkmark when connected, a circular arrow while connecting or reconnecting, a raised hand for the kill switch, a key when credentials are missing, and an empty circle when disconnected.

Opening the menu rebuilds it from the current snapshot: state, VM id, uptime, commands executed, active PTY sessions, the kill switch, **Pause** or **Resume**, permission lines, **Import muse-auth credentials...**, **Connect**, **Disconnect**, **Launch at login**, **Open Control Panel…**, **Open Setup / Onboarding…**, **Language** (System / English / Italiano), and **Quit**.

## Permissions

Screen Recording is required for real captures and for window titles. Accessibility is required to post mouse and keyboard events and to read or change the accessibility tree. Automation is reported for System Events and is not required by the current command set.

The commands never raise the system prompt; they return `permission_denied` when their own check fails. The menu and `--check-permissions` call `CGPreflightScreenCaptureAccess`, `AXIsProcessTrusted`, and `AEDeterminePermissionToAutomateTarget` against `com.apple.systemevents` with `askUserIfNeeded` false. Automation is `granted`, `missing`, or `unknown`. `unknown` covers a not-yet-determined consent (`errAEEventWouldRequireUserConsent`) and any other status, including a target that is not running. That check does not prompt, and it does not send an Apple event.

Grant the privacy items in System Settings. The menu opens:

- `x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture`
- `x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility`
- `x-apple.systempreferences:com.apple.preference.security?Privacy_Automation`

**Recheck permissions** rebuilds the menu. Restart the app after granting Screen Recording or Accessibility so the process picks up the new TCC state.

The assembled app sets `NSScreenCaptureUsageDescription` and `NSAppleEventsUsageDescription`. There is no Accessibility usage string because the process does not call `AXIsProcessTrustedWithOptions`.

## Launch at login

**Launch at login** writes `~/Library/LaunchAgents/<bundle-id>.plist` and loads it with `launchctl bootstrap gui/<uid> <plist>`. Turning it off runs `launchctl bootout` for that plist and deletes the file. The plist is built with `PropertyListSerialization`. `Label` is the bundle identifier, `ProgramArguments` is the current bundle executable alone, and `RunAtLoad` is true. No extra arguments: login starts the menu-bar app, not `--run-daemon`. If bootstrap fails, the plist is removed. `launchctl` output is discarded. A failure is reported as `launchctl failed (<status>)`.

`--install-launch-agent` and `--uninstall-launch-agent` do the same. `--dry-run` prints the destination path and does not write a file or call `launchctl`. It is valid only together with those two flags. Plist generation is pure; tests write only under a temporary directory.

## Security model

The app is not sandboxed. Commands run as the current user. `file.read` and `file.write` require an absolute path and have no path sandbox. `system.run` uses a reduced environment and a new session so a timeout can kill the process group. A paired Muse is a trusted operator of this Mac.

The kill switch is checked inside `CommandRegistry.run`, before dispatch. Every command result is measured as a `link.result` JSON object. Anything over 256 KiB (`262144` bytes) is replaced with `result exceeds 256 KiB outbound cap` before framing. Producers aim for a 240 KiB (`245760` byte) budget so a real invoke id still fits. Tokens are not written to logs, status output, or `String(describing:)`. Import errors do not echo file contents.

## Commands

Every command is registered in `CommandRegistry` and advertised in `commands_v2` on `link.register`. `platform` stays `macos` and `device_family` stays `mac`. Invalid parameters return `invalid_params: ...`. A missing display, window, or application returns `not_found: ...`. With the kill switch on, every invoke returns `kill_switch_active: remote control is disabled` and the command body does not run.

### system.run

Required `command` is a non-empty shell line. Optional `cwd` defaults to the current user's home and must be an existing directory. Optional `timeout_ms` defaults to 120000 and is capped at 600000. The child is `/bin/bash` in a new session. Its environment is `HOME`, `USER`, `LOGNAME`, a fixed `PATH`, `LANG=C.UTF-8`, and `TMPDIR`. Each of stdout and stderr is clipped at 98304 bytes. The result is `stdout`, `stderr`, `exit_code`, `timed_out`, `truncated`, and `duration_ms`.

### device.health

No parameters. The result may include `version`, `hostname`, `uptime_s`, `load` (1, 5, and 15 minutes), `memory_mb` `{total, available}`, `disk_gb` `{total, free}`, `cpu` `{user, system, idle, nice}`, and `model` when it is not the fallback string `mac`. It also includes `telemetry` `{total_commands, recent_count, avg_exec_ms, avg_gap_ms, last_commands}`. Each `last_commands` item has `command`, `ok`, `exec_ms`, and `since_prev_ms`. Telemetry never stores params, paths, typed text, or file contents.

### device.guide

No parameters. The result is `{"format":"markdown","guide":"..."}`. The Markdown is UTF-8 and at most 4096 bytes. It tells Muse how to use this Mac: prefer `action.batch` with `capture_after` or `ui_tree_after`, prefer `ui.tree` plus `ui.action`, and use `screen.send_to_chat` for full-resolution chat images.

### screen.capture

Captures the main display, a `display_id`, a `window_id`, or a `crop` rect `{x, y, width, height}` in logical Quartz global points (top-left origin, y down). Optional `max_width` and `max_height` fit the bitmap before encoding. `format` is `jpeg` (default), `png`, or `webp`. WebP is used only when ImageIO can encode it; otherwise the result is `unsupported_format: webp`. `quality` is 1–100 (default 80).

The encoder lowers JPEG quality, then scales the bitmap down, until the binary image is at most 170 KiB (174080 bytes). That keeps the base64 JSON result under the 256 KiB `/link-control` outbound cap.

Result fields: `image_base64`, `mime_type`, `byte_size`, `image_width`, `image_height`, `logical_bounds` `{x, y, width, height}` (Quartz points), `scale_factor`, `image_to_logical_scale`, and `display_id` or `window_id` when the capture is a single display or window. `scale_factor` is source pixels per logical point before any budget downscale (2.0 on a Retina display captured at native resolution). `image_to_logical_scale` is encoded pixels per logical point after that downscale. A crop that spans more than one display omits `display_id`.

If Screen Recording is not granted, the command returns `permission_denied: screen_recording`. It checks `CGPreflightScreenCaptureAccess` and does not call `CGRequestScreenCaptureAccess`.

### screen.send_to_chat

Captures the screen with the same ScreenCaptureKit path as `screen.capture`, then posts the image to Muse chat with `LinkSession.sendImage`. The encoded JPEG or PNG may be up to 2 MiB (`2097152` bytes). The 170 KiB `/link-control` screenshot cap does not apply, because the image travels on `POST /chat/stream` of the existing Noise session.

Optional `message` is chat text. Optional `session_id` targets a side chat; omit it for the main chat. Capture selectors match `screen.capture`: `display_id`, `window_id`, `crop`, `max_width`, `max_height`, `format` (`jpeg` or `png`), `quality`, and `timeout_ms`.

The result stays small: `status`, `byte_size`, `image_width`, `image_height`, and `mime_type`. The image itself is not returned on `/link-control`.

`send_image` creates a user turn in Muse chat. Do not poll `screen.send_to_chat` on an unbounded timer. Whether the image actually appears in the user's Muse chat is unverified.

### input.mouse

`action` is `move`, `click`, `double_click`, `triple_click`, `right_click`, `middle_click`, `down`, `up`, `drag`, or `scroll`. Coordinates are logical Quartz `x` and `y`. `drag` uses `from_x`, `from_y`, `to_x`, `to_y` and posts interpolated steps. `scroll` uses `delta_x`, `delta_y`, and `unit` (`pixel` or `line`). Optional `button` (`left`, `right`, `middle`) and `modifiers` (`cmd`/`command`, `ctrl`/`control`, `opt`/`alt`/`option`, `shift`, `fn`).

`from_image` reinterprets those coordinates as pixels of a previous capture. It requires `image_width`, `image_height`, and `logical_bounds`. The same converter used by `screen.capture` maps them to Quartz points.

If Accessibility is not granted, the command returns `permission_denied: accessibility`. It checks `AXIsProcessTrusted` and does not prompt.

### input.keyboard

`action` is `type_text`, `key_press`, or `shortcut`. `type_text` posts one `keyDown`/`keyUp` pair per `Character`, including composed characters, with `CGEventKeyboardSetUnicodeString`. `\n` and `\r` send Return (key code 36). `\t` sends Tab (key code 48). Optional `delay_ms` is the pause between characters (default 10, range 0...200). The result `events` count is `2 * charactersTyped`. `shortcut` requires `key` and `modifiers`. `key_press` takes `key` and optional modifiers.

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

### action.batch

Runs 1 to 30 UI steps in one invoke. Required `steps` is an array of objects. Each step has `command` and optional `params`. Allowed commands: `app.activate`, `app.launch`, `input.mouse`, `input.keyboard`, `ui.action`, `window.list`, `app.list`, `ui.tree`, and `wait`. Nested `action.batch`, `system.run`, `file.*`, `terminal.*`, and any other command return `illegal_argument` naming the step index and command.

`wait` sleeps `delay_ms` (0 to 5000). Any other step may also set `delay_ms` on the step object; that sleep runs after the command. Total sleep in one batch is at most 15000 ms. The kill switch is checked before every step and during waits. Optional `stop_on_error` defaults to true. Optional `capture_after` is a boolean and runs `screen.capture` after the steps. Optional `ui_tree_after` is a boolean and runs `ui.tree` after the steps. Optional tuning fields: `capture_format`, `capture_display`, `capture_window_id`, `capture_max_bytes`, `ui_tree_pid`, `ui_tree_max_depth`. Direct invokes may still pass `capture_after` or `ui_tree_after` as `"true"` / `"false"` or as an object.

The success payload is `steps_executed`, `steps_total`, `total_ms`, `stopped_on_error`, and `results`. Each result is `{index, command, ok, ms, payload}` or `{index, command, ok, ms, error}`. Optional `screenshot` and `ui_tree` hold the post-capture data. Intermediate payloads, the screenshot, and the tree are trimmed if needed so the `link.result` JSON stays at most 256 KiB. GUI steps use the same main-thread dispatch as the standalone commands.

Each invoke is timed. Logs look like `command: input.mouse ok (exec=4ms, gap=1840ms)`. `gap` is the milliseconds from the previous command finish to this command start.

### terminal.open, terminal.write, terminal.read, terminal.resize, terminal.signal, terminal.close, terminal.list

Persistent PTY sessions. The child is started with `posix_openpt`, `setsid`, and `TIOCSCTTY`, so it is a new session leader and the slave is its controlling terminal. File descriptors other than 0, 1, and 2 are closed before `exec`. `TERM` defaults to `xterm-256color`. The rest of the environment is the current process environment, with `LANG` and `PATH` filled in when they are empty. `env` is merged on top of that. `system.run` uses a smaller environment.

At most 16 sessions stay open. Another `terminal.open` returns `session_limit: at most 16 open sessions`. An unknown `session_id` returns `not_found: session`. Bad types or ranges return `invalid_params`.

`terminal.open` takes optional `shell` (absolute path; default `$SHELL`, otherwise `/bin/zsh`), `args` (default `["-l"]`), `cwd` (default the process working directory), `env` (string to string), `cols` (default 120), and `rows` (default 40). `cols` and `rows` are 1 through 1024. The result is `session_id`, `pid`, `shell`, `cwd`, `cols`, and `rows`.

`terminal.write` takes `session_id` and either `data` (UTF-8) or `data_base64`, not both. Partial writes are retried. Decoded input is capped at 1 MiB. The result is `bytes_written`.

`terminal.read` takes `session_id` and optional `cursor`, `max_bytes`, and `wait_ms`. `cursor` is a monotonic byte offset into every byte the session has produced. Omit it to continue from the last `next_cursor` for that session, or from 0 when the session has never been read. `max_bytes` defaults to 65536 and is clamped to 96000. A non-positive value is `invalid_params`. `wait_ms` defaults to 0 and is clamped to 5000. A negative value is `invalid_params`. The call waits up to `wait_ms` for bytes past `cursor`.

Each session keeps a 1 MiB ring buffer. The ring's produced offset only increases, so a cursor stays meaningful after old bytes are overwritten. `dropped_bytes` is the number of bytes before `cursor` that the ring no longer holds. `next_cursor` is the offset just after the returned chunk. Valid UTF-8 is returned as `data` when the full `link.result` JSON stays within 240 KiB. Bytes that are not valid UTF-8 use `data_base64` and `encoding` `base64`, with no `data` field. Control bytes are valid UTF-8 and JSON-escape as `\u00XX` (six bytes each), so a 96 KiB control-heavy chunk is switched to `data_base64` when that encoding fits and text does not. If neither encoding of the whole chunk fits, the returned prefix is shortened on a UTF-8 boundary, `next_cursor` advances only by the bytes in that prefix, and the session read cursor is rewound to the same point so the next read does not skip. A full-chunk encoding change keeps the original `next_cursor`. If nothing fits, the read is rewound and the result is `result exceeds 256 KiB outbound cap`. A trailing incomplete UTF-8 sequence is held back while more bytes are buffered or the stream is not at EOF. `eof` is true when the reader has seen the end of the stream and `next_cursor` has reached it. `running` is false and `exit_code` is set after the shell exits. An exited shell stays listed until `terminal.close`.

`terminal.resize` sets the size with `ioctl(TIOCSWINSZ)` and sends `SIGWINCH` to the foreground process group.

`terminal.signal` accepts `SIGINT`, `SIGTERM`, `SIGKILL`, `SIGHUP`, `SIGTSTP`, and `SIGCONT`. The signal is sent with `kill(-pgid, sig)`. `pgid` is the foreground group from `tcgetpgrp` on the master when that call returns a group. Otherwise it is the shell pid, which is the session process group. The result includes `pgid`.

`terminal.close` sends `SIGHUP` to the shell group, the foreground group, and known descendant processes, waits 500 ms, then `SIGTERM`, waits 500 ms, then `SIGKILL` if the shell is still alive. It closes the master fd, reaps the child, and removes the session. The same cleanup runs when the app terminates. The result is `session_id`, `pid`, `signaled` (`SIGHUP`, `SIGTERM`, `SIGKILL`, or `none`), `killed`, `exit_code`, and `closed: true`.

`terminal.list` returns `sessions` for shells that are running and for shells that have exited and have not been closed. Each item has `session_id`, `pid`, `running`, `exit_code`, `cols`, `rows`, `buffered_bytes`, and `next_cursor`. In this list, `next_cursor` is the total number of bytes produced, not the saved read cursor.

A `terminal.read` chunk is at most 96000 bytes. ASCII text at that size stays under the 256 KiB `/link-control` outbound cap (`262144` bytes). Control-heavy text does not, so the producer switches to base64 or shrinks the chunk before the result is framed. `CommandRegistry` still replaces any result whose `link.result` JSON exceeds 262144 bytes. The link layer does the same if a frame is still too large.

### file.read and file.write

These match the Muse gadget SDK `file.read` and `file.write` fields and also accept the aliases below. `path` must be absolute. A relative path, a negative offset, invalid base64, or a chunk larger than 64 KiB (`65536` bytes) returns `invalid_params`. A missing file returns `not_found: file`. A directory returns `failed: path is a directory`. The commands run as the current user. There is no path sandbox.

`file.read` requires `path`. Optional `offset` defaults to 0. Optional `limit` (SDK name) and `max_bytes` (alias) mean the same thing: how many bytes to return. The default is 65536. The hard cap is 65536, so base64 plus JSON stays under the 256 KiB outbound cap. When both names are present, the smaller value is used and then capped. The SDK fields are `path`, `size`, `offset`, `next_offset`, `eof`, and `data_b64`. Aliases on the same result are `total_size` (same as `size`), `bytes_read`, and `data_base64` (same bytes as `data_b64`). `sha256` is the lowercase hex SHA-256 of the returned chunk, not of the whole file. `eof` is true when `next_offset` is at or past the file size. Call again with `offset` set to `next_offset` until `eof`.

`file.write` requires `path` and chunk bytes in `data_b64` (SDK name) or `data_base64` (alias). If both are present they must be the same string. The decoded chunk is at most 64 KiB. Optional fields:

| Field | Meaning |
| --- | --- |
| `offset` | Byte offset of this chunk. Default 0. Must equal the bytes already stored in the partial file. |
| `final` | SDK: true on the last chunk. See the omitted-`final` rule below. |
| `sha256` | Hex SHA-256 of the whole file, checked only on the final chunk. Comparison ignores case. Alias: `expected_sha256`. If both are set they must match, ignoring case. |
| `create_parents` | Create missing parent directories on a write at offset 0. Default false. Alias: `create_dirs`. The two names must not disagree. |
| `overwrite` | Replace an existing target. Default true. |
| `mode` | POSIX permission bits for the written file: an integer from 0 to 0777, or an octal string such as `"644"` or `"0644"`. |

Offset 0 starts a new upload. It creates or truncates a hidden partial in the same directory as the target, named `.<filename>.musemaccontrol-partial`, which discards an abandoned partial from an earlier attempt. Later chunks append to that partial. A chunk whose `offset` is not the current partial size returns `invalid_params: expected offset N, got M`. A non-final result is `path`, `received`, and `complete: false`.

On the final chunk the partial file is hashed. If `sha256` / `expected_sha256` is present and does not match, the partial is deleted and the result is `failed: sha256 mismatch; write discarded`. If the target already exists and `overwrite` is false, the partial is deleted and the result is `failed: file exists and overwrite is false`. Otherwise `rename` replaces the target in the same directory. The success result is `path`, `size`, `sha256`, and `complete: true`.

If `final` is omitted on a write at offset 0, that write is treated as final, so a one-shot full-file write is atomic. If `final` is omitted on a later chunk, the chunk is not final. Explicit `final: false` at offset 0 starts a multi-chunk upload. There is no extra append mode.

An abandoned partial is removed when a write restarts at offset 0, when the hash does not match, or when overwrite is refused. Nothing else scans for leftover partials.

## Coordinates

Quartz global points use the top-left of the primary display as origin and increase y downward. AppKit points use the bottom-left of that same display and increase y upward. Displays may have negative origins and different backing scales. Image pixels are relative to `logical_bounds` of one capture: pixel `(0, 0)` is the top-left of that rect. After a budget downscale, convert with `image_to_logical_scale` (encoded pixels per point), not with the pre-scale `scale_factor`.

## Build, test, sign

Requirements: Swift 6, macOS 14 or newer. Apple system frameworks only. No third-party packages.

```bash
swift test
swift build
./scripts/build-app.sh
codesign --verify --deep --strict dist/MuseMacControl.app
```

`scripts/build-app.sh` runs `swift build -c "$BUILD_CONFIG"`, writes `dist/MuseMacControl.app`, copies `assets/AppIcon.icns` into `Contents/Resources`, and checks the signature with `codesign --verify --deep --strict`. The bundle is assembled in a staging directory and swapped into place with `mv`, so a process already running from `dist/MuseMacControl.app` keeps its open executable. `LSUIElement` is true. `LSMinimumSystemVersion` is 14.0. `CFBundleShortVersionString` is 0.2.0 and `CFBundleVersion` is 2. `CFBundleIconFile` is `AppIcon`. `APP_SIGN_IDENTITY` wins when set. Otherwise the script takes the first `Apple Development` identity from `security find-identity -v -p codesigning`, and falls back to an ad-hoc signature (`-`) when the machine has none. Copy `dist/MuseMacControl.app` to `/Applications` or run it from `dist`. Developer ID signing and notarization are not part of this script.

## CLI

One command per invocation. An unknown flag, a second command, or `--dry-run` without install or uninstall prints usage on stderr and exits 2. `--import-auth` without a path does the same. Import failure and launch-agent failure exit 1. The flags below exit 0. None of them print token values.

| Flag | Effect |
| --- | --- |
| *(none)* | Menu-bar app. Connects when credentials exist and the kill switch is off. |
| `--version` | Print `0.2.0`. |
| `--health` | Print `device.health` JSON. |
| `--status` | Redacted credential fields (`present` / `absent`, or `credentials: absent`), whether the launch-agent plist exists, and the three permission states. |
| `--check-permissions` | Print `screen_recording`, `accessibility`, and `automation`. |
| `--help`, `-h` | Print usage. |
| `--import-auth <path>` | Import that muse-auth state file into the Keychain. |
| `--install-launch-agent` | Write and bootstrap the login plist. Add `--dry-run` to print the plan only. |
| `--uninstall-launch-agent` | Bootout and delete the login plist. Add `--dry-run` to print the plan only. |
| `--run-daemon` | Headless connection loop, no menu. Exits 0 on SIGTERM or SIGINT after stopping the link and closing PTY sessions. A second signal is ignored. Exit is forced after 1.5 seconds. |
| `--headless` | Stay running with no menu and no connection loop. |
| `--show-onboarding` | Menu-bar app, and open Setup immediately. |
| `--preview-ui <screen>` | Open one screen filled with synthetic demo data. No Keychain and no network. Screens: `onboarding-welcome`, `onboarding-auth`, `onboarding-permissions`, `onboarding-ready`, `dashboard`. An unknown screen exits 2. |
| `--screenshot-out <path>` | With `--preview-ui`, write a 2x PNG (onboarding 1840×1200, dashboard 1720×1360) and exit 0. No window is left open. |
| `--preview-language en\|it\|system` | With `--preview-ui`, render that screen in English, Italian, or the current language. Does not change the saved language choice. |
| `--send-image <path>` | One-shot `send_image` of a JPEG, PNG, GIF, or WebP file using Keychain credentials. Optional `--message <text>`. Prints status JSON and no secrets. |

## Configuration

| Variable | Used by | Default |
| --- | --- | --- |
| `BUILD_CONFIG` | `scripts/build-app.sh` | `release` |
| `APP_BUNDLE_ID` | `scripts/build-app.sh` | `io.musemaccontrol.app` |
| `APP_SIGN_IDENTITY` | `scripts/build-app.sh` | first `Apple Development` identity, otherwise ad-hoc `-` |
| `MUSE_GADGET_SDK_PATH` | `MuseProtocolTests` | unset; the Python Noise interop test skips |

Point `MUSE_GADGET_SDK_PATH` at the `linux/src` directory of a Muse gadget SDK checkout (the directory that contains the `musegadget` package) to run the initiator against that tree's `NoiseXXResponder`. The test never embeds a home directory. `python3` on `PATH` must be able to import `cryptography`.

The HTTP API base URL is `https://api.muse.ai` unless a caller of `MuseAPIClient` passes another one. The running app does not. Noise host, VM id, and tokens come from the Keychain after an explicit import, then from `fetch_vms` and the default Noise host.

## Known limitations

These are not verified by the automated suite or by the local smoke checks:

- A live VM WebSocket, Noise handshake, and `link.invoke` against Muse.
- Whether `send_image` / `screen.send_to_chat` actually shows the picture in the user's Muse chat.
- The system TCC prompt UI and a grant that sticks after restart.
- A Keychain access prompt. The suite uses an in-memory credential backend. `--status` on a machine with no items for this service only looks up missing items.
- A real LaunchAgent install. Tests write a temporary directory. `--dry-run` does not call `launchctl`.
- Automation stays `unknown` until System Events has a stored decision, and a stopped System Events process can also report `unknown`.
- Developer ID signing and notarization.

`gadget_node_id` and `phone_device_id` in a muse-auth state file are not imported. A parent directory that is itself a symlink is followed by the kernel; the state file itself must not be a symlink.
