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

    public static let noisePath = "/v1/noise"
    public static let linkControlPath = "/link-control"
    public static let defaultAPIBaseURL = "https://api.muse.ai"
}

public let museProtocolVersion = "0.1.0"
