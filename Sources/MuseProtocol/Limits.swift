import Foundation

/// Wire budgets taken from the Muse gadget protocol.
public enum MuseLimits {
    /// Maximum plaintext bytes inside one `NoiseTransportFrame`.
    public static let maxChunkPayload = 65489
    /// Maximum chunks in one logical payload.
    public static let maxTotalChunks = 256
    /// Reassembly ceiling. A full set of max-sized chunks sits just under this.
    public static let maxAssemblyBytes = 16 * 1024 * 1024
    /// Drop an incomplete assembly this long after it was created.
    public static let assemblyTTL: TimeInterval = 60
    /// Concurrent incomplete assemblies one decoder will track.
    public static let maxPendingAssemblies = 16
    /// `/link-control` JSON payload cap (the uint32 length), not including the prefix.
    public static let linkControlMaxOutboundBytes = 262_144
    /// Inbound `/link-control` JSON payload cap.
    public static let linkControlMaxInboundBytes = 4 * 1024 * 1024
    /// Parallel `link.invoke` handlers.
    public static let maxConcurrentInvocations = 4
    public static let webSocketPingInterval: TimeInterval = 20
    public static let reconnectBackoffBase: TimeInterval = 2
    public static let reconnectBackoffMax: TimeInterval = 60
    public static let handshakeTimeout: TimeInterval = 20
    /// A session that stays up at least this long resets reconnect backoff.
    public static let healthySession: TimeInterval = 30
    /// Device access tokens are rotated at this age, and again when a link returns 401.
    public static let tokenRefreshAge: TimeInterval = 10_800
    /// `terminal.read` and other producers stay under this so a real invoke id still fits in 256 KiB.
    public static let outboundSafeBudget = 240 * 1024

    public static let noisePath = "/v1/noise"
    public static let linkControlPath = "/link-control"
    /// Device-originated chat posts, including `send_image`.
    public static let chatStreamPath = "/chat/stream"
    public static let chatAppID = "musegadget"
    /// Buffered `/chat/stream` request timeout.
    public static let chatRequestTimeout: TimeInterval = 60
    /// Collected `/chat/stream` response body cap.
    public static let maxChatResponseBytes = 1024 * 1024
    /// JSON bodies larger than this are sent as 16 KiB `BodyChunk` frames.
    public static let maxInlineRequestBytes = 64 * 1024
    public static let chatRequestChunkBytes = 16 * 1024
    /// Raw image bytes accepted by `send_image`. 2 MiB exact is allowed.
    public static let maxImageBytes = 2 * 1024 * 1024
    public static let imageMIMETypes = ["image/jpeg", "image/png", "image/gif", "image/webp"]
    public static let defaultAPIBaseURL = "https://api.muse.ai"
    /// Used when a credential import does not include `noise_host`.
    public static let defaultNoiseHost = "hatch.metaaivm.com"
}

public let museProtocolVersion = "0.4.0"
