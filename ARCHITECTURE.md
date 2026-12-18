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
        Run["system.run"]
        Health["device.health"]
    end
    subgraph protocol [MuseProtocol]
        API["MuseAPIClient"]
        Session["LinkSession"]
        Noise["Noise XX + NoiseTransport"]
        Frames["Protobuf frames and chunking"]
        Control["/link-control codec"]
    end
    CLI --> Health
    Menu --> Health
    Session --> Registry
    Registry --> Run
    Registry --> Health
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

96 KiB per stream is what keeps a normal `link.result` under the 256 KiB cap after JSON framing. If a result still does not fit, the session sends a short `ok: false` error instead of the oversized payload.

## Module boundaries

`MuseProtocol` does not import AppKit and does not know about `system.run`. It accepts a `CommandHandler` and a `DeviceDescription` whose `commandsV2` map is whatever the caller registered.

`MuseMacControlCore` depends on `MuseProtocol`. It owns the command schemas and the two handlers. `macDeviceDescription` fills the wire fields the VM already understands: `platform = "macos"`, `device_family = "mac"`.

`MuseMacControlApp` is a shell. It does not open a socket and it does not embed a token. A later phase will own the pairing file and call `LinkSession.run()`.

## macOS TCC and signing

Phase 1 is not sandboxed and does not request TCC-protected entitlements. `device.health` uses `sysctl`, `host_statistics64`, and `FileManager` / `statfs`, which do not prompt. `system.run` uses `posix_spawn` of `/bin/bash` in a new session so a timeout can `killpg` the child. The child gets a small environment (`PATH`, `HOME`, `USER`, `LOGNAME`, `LANG`, `TMPDIR`) rather than the parent's variables.

`scripts/build-app.sh` signs `dist/MuseMacControl.app`. `APP_SIGN_IDENTITY` wins when set. Otherwise the script takes the first `Apple Development` identity from `security find-identity -v -p codesigning`, and falls back to an ad-hoc signature (`-`) when the machine has none. `LSUIElement` is true, so a signed menu-bar launch does not show a Dock icon. The runtime also sets the accessory activation policy for `swift run`.

Distribution signing (Developer ID, hardened runtime, notarization) is intentionally not part of this build. Future commands that drive other apps will need the matching TCC usage strings and entitlements added in one place, not scattered through the protocol target.
