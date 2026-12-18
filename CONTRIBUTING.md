# Contributing

## Build

Requirements: Swift 6, macOS 14 or newer. Apple system frameworks only. No third-party packages.

```bash
swift build
./scripts/build-app.sh
./scripts/build-app.sh --adhoc
codesign --verify --deep --strict dist/MuseMacControl.app
```

`scripts/build-app.sh` writes `dist/MuseMacControl.app`. Default signing uses a local Apple Development identity when one exists, otherwise an ad-hoc signature. `--adhoc` or `SIGN_IDENTITY=-` always signs ad-hoc for a public binary.

Do not commit `dist/`, `.build/`, credentials, or a signed `.app`.

## Tests

```bash
swift test
```

The optional Noise interop test runs only when `MUSE_GADGET_SDK_PATH` points at the `linux/src` directory of a Muse gadget SDK checkout (the directory that contains the `musegadget` package). The SDK is not vendored here. Leave the variable unset to skip that test.

## Coding style

- Match the surrounding Swift: explicit names, no new third-party dependencies, no unused abstractions.
- Keep secrets out of logs, tests, fixtures, and screenshots. Use synthetic demo data (`--preview-ui`) for UI pictures.
- User-facing docs must match the code: capability names, CLI flags, paths, and config keys.

## Pull requests

1. Open an issue first for large behavior changes.
2. Keep the diff scoped to the problem.
3. Run `swift test` and, if you touch packaging, `./scripts/build-app.sh --adhoc`.
4. Describe what changed and how you verified it.
5. Do not include generated build products.

## Personal paths and secrets

Do not commit:

- Home-directory paths, machine names, or device names
- Personal names, personal emails, Apple Developer Team IDs, or signing identities
- Tokens, Keychain dumps, muse-auth JSON, `.env` files, or private keys

Use placeholders such as `~/.config/...`, `/Applications/MuseMacControl.app`, and `demo@example.com`. Check `git diff` before you commit. If a secret lands in a commit, rotate it and report it through GitHub Security Advisories.
