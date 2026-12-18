import Foundation

public enum MuseAuth {
    public static let authBaseURL = URL(string: "https://hatch-api.meta.ai")!
    public static let deviceBaseURL = URL(string: "https://api.muse.ai")!
    public static let timeout: TimeInterval = 30
    public static let maxResponseBytes = 1_048_576
    public static let apiVersion = "1.0.0"
}

public struct AuthFlow: Sendable, Equatable {
    public var phoneDeviceID: String
    public var waterfallID: String
    public var tempToken: String
    public var idForAYMH: String?

    public init(phoneDeviceID: String, waterfallID: String, tempToken: String, idForAYMH: String? = nil) {
        self.phoneDeviceID = phoneDeviceID
        self.waterfallID = waterfallID
        self.tempToken = tempToken
        self.idForAYMH = idForAYMH
    }
}

public struct AccountChoice: Sendable, Equatable {
    public var accountRef: String
    public var displayName: String

    public init(accountRef: String, displayName: String) {
        self.accountRef = accountRef
        self.displayName = displayName
    }
}

public struct TwoFactorMethod: Sendable, Equatable {
    public var methodID: String
    public var methodType: String
    public var label: String

    public init(methodID: String, methodType: String, label: String) {
        self.methodID = methodID
        self.methodType = methodType
        self.label = label
    }
}

public enum AuthOutcome: Sendable, Equatable {
    case authenticated(accessToken: String, userID: String, frlAccessToken: String, frlAccountID: String)
    case accountSelectionRequired(selectionState: String, accounts: [AccountChoice])
    case twoFactorRequired(twoFactorState: String, methods: [TwoFactorMethod])
    case checkpointRequired
    case registrationCompletionRequired
    case additionalStepRequired
}

public struct MintedDeviceTokens: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var accessToken: String
    public var refreshToken: String

    public init(accessToken: String, refreshToken: String) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
    }

    public var description: String { "MintedDeviceTokens(redacted)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

public enum MuseAuthError: Error, Equatable, CustomStringConvertible, LocalizedError {
    case http(status: Int, path: String)
    case network
    case responseTooLarge
    case invalidResponse
    case unexpectedTarget
    case missingTemporaryToken
    case missingAuthState
    case missingContact
    case emptyCode
    case invalidSDKToken
    case emptyGadgetNodeID
    case sessionRequired
    case incompleteTokenPair

    public var description: String {
        switch self {
        case .http(let status, let path):
            return "HTTP \(status) at \(path)"
        case .network:
            return "Network request failed"
        case .responseTooLarge:
            return "API response exceeded 1 MiB"
        case .invalidResponse:
            return "API response was not a JSON object"
        case .unexpectedTarget:
            return "Unexpected API target"
        case .missingTemporaryToken:
            return "Bootstrap returned no temporary access token"
        case .missingAuthState:
            return "OTP response did not contain auth_state"
        case .missingContact:
            return "An email address or international phone number is required"
        case .emptyCode:
            return "Verification code must be nonempty"
        case .invalidSDKToken:
            return "SDK token does not match the published format"
        case .emptyGadgetNodeID:
            return "Gadget node ID must be nonempty"
        case .sessionRequired:
            return "Minting requires an authenticated Muse session token"
        case .incompleteTokenPair:
            return "Response did not contain a complete token pair"
        }
    }

    public var errorDescription: String? { description }
}

public enum GadgetNodeID {
    public static func make(random: (Int) -> [UInt8] = { count in
        (0..<count).map { _ in UInt8.random(in: 0...255) }
    }) -> String {
        let hex = random(3).map { String(format: "%02x", $0) }.joined()
        return "homelink-\(hex)"
    }
}

public struct MuseAuthHTTPRequest: Sendable, Equatable {
    public var url: URL
    public var method: String
    public var headers: [String: String]
    public var body: Data?
    public var timeout: TimeInterval

    public init(
        url: URL,
        method: String,
        headers: [String: String],
        body: Data?,
        timeout: TimeInterval = MuseAuth.timeout
    ) {
        self.url = url
        self.method = method
        self.headers = headers
        self.body = body
        self.timeout = timeout
    }
}

public struct MuseAuthHTTPResponse: Sendable, Equatable {
    public var status: Int
    public var body: Data

    public init(status: Int, body: Data) {
        self.status = status
        self.body = body
    }
}

public protocol MuseAuthHTTPTransport: Sendable {
    func send(_ request: MuseAuthHTTPRequest) async throws -> MuseAuthHTTPResponse
}

public final class URLSessionAuthTransport: NSObject, MuseAuthHTTPTransport, URLSessionTaskDelegate, @unchecked Sendable {
    private var session: URLSession!

    public override init() {
        super.init()
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = MuseAuth.timeout
        config.timeoutIntervalForResource = MuseAuth.timeout
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }

    deinit {
        session.invalidateAndCancel()
    }

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }

    public func send(_ request: MuseAuthHTTPRequest) async throws -> MuseAuthHTTPResponse {
        var urlRequest = URLRequest(url: request.url, timeoutInterval: request.timeout)
        urlRequest.httpMethod = request.method
        urlRequest.httpBody = request.body
        for (field, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: field)
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: urlRequest)
        } catch {
            throw MuseAuthError.network
        }
        // ponytail: the cap is applied after URLSession buffers the body. A streaming delegate would stop earlier.
        if data.count > MuseAuth.maxResponseBytes {
            throw MuseAuthError.responseTooLarge
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        return MuseAuthHTTPResponse(status: status, body: data)
    }
}

public struct MuseAuthClient: Sendable {
    public var transport: any MuseAuthHTTPTransport
    public var authBase: URL
    public var deviceBase: URL
    public var userAgent: String

    public init(
        transport: any MuseAuthHTTPTransport,
        authBase: URL = MuseAuth.authBaseURL,
        deviceBase: URL = MuseAuth.deviceBaseURL,
        userAgent: String = museUserAgent()
    ) {
        self.transport = transport
        self.authBase = authBase
        self.deviceBase = deviceBase
        self.userAgent = userAgent
    }

    public static func isValidSDKToken(_ token: String) -> Bool {
        token.wholeMatch(of: /^mgst_[A-Za-z0-9_-]{42}[AEIMQUYcgkosw048]$/) != nil
    }

    public func start(
        phoneDeviceID: String,
        idForAYMH: String? = nil,
        waterfallID: String = UUID().uuidString
    ) async throws -> AuthFlow {
        var body: [String: Any] = [
            "device_id": phoneDeviceID,
            "waterfall_id": waterfallID,
        ]
        if let idForAYMH, !idForAYMH.isEmpty {
            body["id_for_aymh"] = idForAYMH
        }
        let object = try await post(base: authBase, path: "/hatch/auth/start", body: body, bearer: nil)
        guard let token = nonempty(object["access_token"]) else { throw MuseAuthError.missingTemporaryToken }
        let returned = nonempty(object["id_for_aymh"])
        return AuthFlow(
            phoneDeviceID: phoneDeviceID,
            waterfallID: waterfallID,
            tempToken: token,
            idForAYMH: returned ?? (idForAYMH?.isEmpty == false ? idForAYMH : nil)
        )
    }

    public func loginOptions(flow: AuthFlow) async throws -> [String: JSONValue] {
        try await post(
            base: authBase,
            path: "/hatch/auth/login_options",
            body: flowFields(flow),
            bearer: flow.tempToken
        )
    }

    public func sendOTP(
        flow: AuthFlow,
        contactPoint: String,
        region: String?,
        previousAuthState: String?
    ) async throws -> String {
        let contact = contactPoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !contact.isEmpty else { throw MuseAuthError.missingContact }
        var body = flowFields(flow)
        body["contact_point"] = contact
        if let region {
            let trimmed = region.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                body["region"] = trimmed.uppercased()
            }
        }
        if let previousAuthState, !previousAuthState.isEmpty {
            body["auth_state"] = previousAuthState
        }
        let object = try await post(base: authBase, path: "/hatch/auth/send_otp", body: body, bearer: flow.tempToken)
        guard let state = nonempty(object["auth_state"]) else { throw MuseAuthError.missingAuthState }
        return state
    }

    public func confirmOTP(flow: AuthFlow, authState: String, code: String) async throws -> AuthOutcome {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw MuseAuthError.emptyCode }
        var body = flowFields(flow)
        body["auth_state"] = authState
        body["otp_code"] = trimmed
        body["supports_account_selection"] = true
        let object = try await post(base: authBase, path: "/hatch/auth/confirm_otp", body: body, bearer: flow.tempToken)
        return Self.parseOutcome(object)
    }

    public func selectAccount(flow: AuthFlow, selectionState: String, accountRef: String) async throws -> AuthOutcome {
        var body = flowFields(flow)
        body["selection_state"] = selectionState
        body["account_ref"] = accountRef
        let object = try await post(base: authBase, path: "/hatch/auth/select_account", body: body, bearer: flow.tempToken)
        return Self.parseOutcome(object)
    }

    public func sendTwoFactorCode(flow: AuthFlow, twoFactorState: String, methodID: String) async throws {
        var body = flowFields(flow)
        body["two_factor_state"] = twoFactorState
        body["method_id"] = methodID
        _ = try await post(
            base: authBase,
            path: "/hatch/auth/two_factor/send_code",
            body: body,
            bearer: flow.tempToken
        )
    }

    public func confirmTwoFactor(
        flow: AuthFlow,
        twoFactorState: String,
        methodID: String,
        code: String
    ) async throws -> AuthOutcome {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw MuseAuthError.emptyCode }
        var body = flowFields(flow)
        body["two_factor_state"] = twoFactorState
        body["method_id"] = methodID
        body["code"] = trimmed
        let object = try await post(base: authBase, path: "/hatch/auth/two_factor", body: body, bearer: flow.tempToken)
        return Self.parseOutcome(object)
    }

    public func mintDeviceToken(
        sessionAccessToken: String,
        sdkToken: String,
        gadgetNodeID: String
    ) async throws -> MintedDeviceTokens {
        guard Self.isValidSDKToken(sdkToken) else { throw MuseAuthError.invalidSDKToken }
        let node = gadgetNodeID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !node.isEmpty else { throw MuseAuthError.emptyGadgetNodeID }
        guard !sessionAccessToken.isEmpty, !sessionAccessToken.hasPrefix("mgst_") else {
            throw MuseAuthError.sessionRequired
        }
        let object = try await post(
            base: deviceBase,
            path: "/device_token/mint",
            body: ["device_id": node, "sdk_token": sdkToken],
            bearer: sessionAccessToken
        )
        guard let pair = Self.tokenPair(object) else { throw MuseAuthError.incompleteTokenPair }
        return pair
    }

    public static func parseOutcome(_ object: [String: JSONValue]) -> AuthOutcome {
        if flag(object["checkpoint_required"]) { return .checkpointRequired }
        if flag(object["account_selection_required"]) {
            return .accountSelectionRequired(
                selectionState: object["selection_state"]?.string ?? "",
                accounts: accounts(from: object)
            )
        }
        if flag(object["two_factor_required"]) {
            return .twoFactorRequired(
                twoFactorState: object["two_factor_state"]?.string ?? "",
                methods: methods(from: object)
            )
        }
        if flag(object["requires_birthday"]) || flag(object["requires_name"]) || flag(object["requires_consent"]) {
            return .registrationCompletionRequired
        }
        if let access = nonempty(object["abra_access_token"]), let user = nonempty(object["abra_user_id"]) {
            return .authenticated(
                accessToken: access,
                userID: user,
                frlAccessToken: object["frl_access_token"]?.string ?? "",
                frlAccountID: object["frl_account_id"]?.string ?? ""
            )
        }
        return .additionalStepRequired
    }

    private func post(
        base: URL,
        path: String,
        body: [String: Any],
        bearer: String?
    ) async throws -> [String: JSONValue] {
        guard path.hasPrefix("/") else { throw MuseAuthError.unexpectedTarget }
        guard let url = URL(string: path, relativeTo: base)?.absoluteURL else {
            throw MuseAuthError.unexpectedTarget
        }
        var headers = [
            "Accept": "application/json",
            "X-API-Version": MuseAuth.apiVersion,
            "User-Agent": userAgent,
            "Content-Type": "application/json; charset=utf-8",
        ]
        if let bearer {
            headers["Authorization"] = "Bearer \(bearer)"
        }
        let encoded = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        let request = MuseAuthHTTPRequest(
            url: url,
            method: "POST",
            headers: headers,
            body: encoded,
            timeout: MuseAuth.timeout
        )
        let response: MuseAuthHTTPResponse
        do {
            response = try await transport.send(request)
        } catch let error as MuseAuthError {
            throw error
        } catch {
            throw MuseAuthError.network
        }
        if response.body.count > MuseAuth.maxResponseBytes {
            throw MuseAuthError.responseTooLarge
        }
        guard (200..<300).contains(response.status) else {
            throw MuseAuthError.http(status: response.status, path: path)
        }
        guard let object = try? JSONValue.parse(response.body).object else {
            throw MuseAuthError.invalidResponse
        }
        return object
    }

    private func flowFields(_ flow: AuthFlow) -> [String: Any] {
        [
            "device_id": flow.phoneDeviceID,
            "waterfall_id": flow.waterfallID,
        ]
    }

    private static func tokenPair(_ object: [String: JSONValue]) -> MintedDeviceTokens? {
        let source = object["payload"]?.object ?? object
        guard let access = nonempty(source["access_token"]), let refresh = nonempty(source["refresh_token"]) else {
            return nil
        }
        return MintedDeviceTokens(accessToken: access, refreshToken: refresh)
    }

    private static func accounts(from object: [String: JSONValue]) -> [AccountChoice] {
        guard let list = object["accounts"]?.arrayValue else { return [] }
        return list.compactMap { item in
            guard let fields = item.object, let ref = nonempty(fields["account_ref"]) else { return nil }
            let profileName = fields["profiles"]?.arrayValue?.compactMap { profile in
                nonempty(profile.object?["display_name"])
            }.first
            let name = profileName ?? nonempty(fields["display_name"]) ?? "Account"
            return AccountChoice(accountRef: ref, displayName: name)
        }
    }

    private static func methods(from object: [String: JSONValue]) -> [TwoFactorMethod] {
        guard let list = object["two_factor_methods"]?.arrayValue else { return [] }
        return list.compactMap { item in
            guard let fields = item.object, let id = nonempty(fields["method_id"]) else { return nil }
            let type = fields["method_type"]?.string ?? ""
            let label = nonempty(fields["label"]) ?? (type.isEmpty ? "Method" : type)
            return TwoFactorMethod(methodID: id, methodType: type, label: label)
        }
    }
}

private func nonempty(_ value: JSONValue?) -> String? {
    guard let text = value?.string, !text.isEmpty else { return nil }
    return text
}

private func flag(_ value: JSONValue?) -> Bool {
    switch value {
    case .bool(let on):
        return on
    case .string(let text):
        return !text.isEmpty
    case .int(let number):
        return number != 0
    default:
        return false
    }
}
