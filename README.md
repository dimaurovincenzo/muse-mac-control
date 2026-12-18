# MuseMacControl

Menu-bar agent that speaks the Muse gadget protocol on macOS. Phase 1 is the Swift package: Noise XX, the protobuf service envelopes, `/link-control`, and the first two commands (`system.run`, `device.health`).

The default bundle identifier is `io.musemaccontrol.app`. Override it with `APP_BUNDLE_ID` when assembling the app. No credentials, tokens, or machine-specific paths are built into the tree.

## Layout

| Target | Role |
| --- | --- |
| `MuseProtocol` | Noise XX, protobuf wire codec, chunking, `/link-control`, WebSocket `LinkSession`, Muse HTTP client |
| `MuseMacControlCore` | `commands_v2` registry, `system.run`, `device.health` |
| `MuseMacControlApp` | Menu-bar shell and CLI flags |
| `MuseProtocolTests` | Unit tests, including an optional Python interop check |

`system.run` executes a shell on this Mac. Treat a paired Muse as a trusted operator.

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
- Gate future UI-automation commands behind the matching TCC prompts. `system.run` is intentionally unsandboxed so it can spawn processes.
