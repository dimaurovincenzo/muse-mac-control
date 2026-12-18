import Foundation
import MuseProtocol

public actor TokenRefresher {
    private let store: CredentialStore
    private let api: any DeviceTokenAPI
    private let now: @Sendable () -> Date
    private let logger: RedactingLogger
    private var running = false
    private var waiters: [CheckedContinuation<Bool, Never>] = []

    public init(
        store: CredentialStore,
        api: any DeviceTokenAPI,
        now: @escaping @Sendable () -> Date = { Date() },
        logger: RedactingLogger = RedactingLogger(sink: StandardErrorLog())
    ) {
        self.store = store
        self.api = api
        self.now = now
        self.logger = logger
    }

    /// Refreshes when the saved access token is missing or at least `maxAge` seconds old.
    /// A fresh token returns true without calling the API.
    public func refreshIfStale(maxAge: TimeInterval = MuseLimits.tokenRefreshAge) async -> Bool {
        guard let credentials = store.load(), credentials.hasDeviceTokens else { return false }
        guard let savedAt = credentials.accessTokenSavedAt else {
            return await refreshNow()
        }
        if now().timeIntervalSince(savedAt) >= maxAge {
            return await refreshNow()
        }
        return true
    }

    /// One refresh at a time. This is the path used when the link reports 401.
    public func refreshNow() async -> Bool {
        if running {
            return await withCheckedContinuation { waiters.append($0) }
        }
        running = true
        let ok = await perform()
        running = false
        let pending = waiters
        waiters.removeAll()
        for waiter in pending { waiter.resume(returning: ok) }
        return ok
    }

    private func perform() async -> Bool {
        guard let current = store.load(),
              let refresh = current.refreshToken, !refresh.isEmpty,
              let deviceID = current.deviceID, !deviceID.isEmpty else {
            logger.error("device token refresh skipped")
            return false
        }
        let response = await api.refreshDeviceToken(
            refreshToken: refresh,
            deviceID: deviceID,
            sdkToken: current.sdkToken
        )
        guard let pair = response.value else {
            logger.error("device token refresh failed")
            return false
        }
        var updated = current
        updated.accessToken = pair.accessToken
        updated.refreshToken = pair.refreshToken
        updated.accessTokenSavedAt = now()
        do {
            try store.save(updated)
        } catch {
            logger.error("device token refresh could not be stored")
            return false
        }
        logger.info("device token rotated")
        return true
    }
}
