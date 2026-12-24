import MuseProtocol

enum DeviceGuide {
    static let maxBytes = 4096
    static let markdown = """
    # MuseMacControl

    This Mac is a Muse device. Commands run as the signed-in user. Screen Recording is required for captures. Accessibility is required for mouse, keyboard, `ui.tree`, and `ui.action`.

    ## Direct terminal access

    Use `system.run` for one Bash command, or `terminal.open`, `terminal.write`, `terminal.read` and `terminal.close` for a persistent shell. Both start in the user’s home with Homebrew on PATH. No Terminal window or Accessibility permission is needed. Respect macOS permissions. For a necessary administrative task, explain it first and propose one short command via `system.run` with `as_admin: true`, no cwd. The Mac owner must review and authenticate locally. Never request passwords, automate approval, or retry a refusal.

    ## Prefer fewer round trips

    Each cloud invoke costs about 6 seconds. Local Mac execution is about 0.2 seconds. For a multi-step UI sequence, use `action.batch` with `capture_after: true` or `ui_tree_after: true` so the screenshot or tree returns in the same invoke. `action.batch` accepts at most 30 steps.

    Tune a post-batch capture with `capture_format`, `capture_display`, `capture_window_id`, and `capture_max_bytes`. Tune a post-batch tree with `ui_tree_pid` and `ui_tree_max_depth`.

    ## See and act

    Prefer `ui.tree` plus `ui.action` over blind coordinate clicks. Coordinates are macOS Quartz points with a top-left origin and y down.

    `input.keyboard` `type_text` types one character at a time. Optional `delay_ms` is 0 to 200 (default 10). Newlines send Return and tabs send Tab.

    ## Screenshots

    Use `screen.capture` for inline vision inspection. The encoded image stays under the 256 KiB `/link-control` cap (binary budget 170 KiB).

    Use `screen.send_to_chat` to post a full-resolution JPEG or PNG to Muse chat, up to 2 MiB. Do not poll it in a loop.

    ## Limits

    - `/link-control` results are capped at 256 KiB.
    - Kill switch: toggle from the menu bar (**Kill Switch** / **Pause**) or the Control Panel. There is no global hotkey. While it is on, every command returns `kill_switch_active`.
    - `file.read` and `file.write` need absolute paths. `system.run` and terminals run as the current user.
    """

    static func spec() -> JSONValue {
        .object([
            "description": .string("This device's usage guide (Markdown): what it is, its controls and limits."),
            "required": .object([:]),
            "optional": .object([:]),
        ])
    }

    static func payload() -> [String: JSONValue] {
        [
            "format": .string("markdown"),
            "guide": .string(markdown),
        ]
    }
}
