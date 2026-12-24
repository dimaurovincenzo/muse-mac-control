import Foundation
import Testing
@testable import MuseMacControlCore
@testable import MuseProtocol

struct MuseAuthTests {
    private let secret = "super-secret-token-aaaa"
    private let sdk = "mgst_" + String(repeating: "a", count: 42) + "A"

    @Test func otpAccountSelectionTwoFactorAndMint() async throws {
        let transport = ScriptedAuthTransport([
            jsonResponse(["access_token": "temp-token-0001", "id_for_aymh": "aymh-1"]),
            jsonResponse(["login_options": ["email"]]),
            jsonResponse(["auth_state": "otp-state-1"]),
            jsonResponse([
                "account_selection_required": true,
                "selection_state": "sel-state-1",
                "accounts": [
                    ["account_ref": "acct-1", "profiles": [["display_name": "Demo"]]],
                ],
            ]),
            jsonResponse([
                "two_factor_required": true,
                "two_factor_state": "tf-state-1",
                "two_factor_methods": [
                    ["method_id": "sms-1", "method_type": "SMS", "label": "Phone"],
                ],
            ]),
            jsonResponse(["ok": true]),
            jsonResponse([
                "abra_access_token": "session-access-token-1",
                "abra_user_id": "user-1",
                "frl_access_token": "frl-token",
                "frl_account_id": "frl-1",
            ]),
            jsonResponse([
                "payload": [
                    "access_token": "test-access-token-0001",
                    "refresh_token": "test-refresh-token-0001",
                ],
            ]),
        ])
        let client = MuseAuthClient(transport: transport, userAgent: "MuseMacControl/0.4.1 (test)")
        let flow = try await client.start(phoneDeviceID: "phone-device-1", idForAYMH: nil, waterfallID: "flow-1")
        #expect(flow.tempToken == "temp-token-0001")
        #expect(flow.idForAYMH == "aymh-1")
        _ = try await client.loginOptions(flow: flow)
        let authState = try await client.sendOTP(
            flow: flow,
            contactPoint: " demo@example.com ",
            region: "it",
            previousAuthState: nil
        )
        #expect(authState == "otp-state-1")
        let selection = try await client.confirmOTP(flow: flow, authState: authState, code: "000000")
        guard case .accountSelectionRequired(let selectionState, let accounts) = selection else {
            Issue.record("expected account selection")
            return
        }
        #expect(selectionState == "sel-state-1")
        #expect(accounts == [AccountChoice(accountRef: "acct-1", displayName: "Demo")])
        let twoFactor = try await client.selectAccount(flow: flow, selectionState: selectionState, accountRef: "acct-1")
        guard case .twoFactorRequired(let twoFactorState, let methods) = twoFactor else {
            Issue.record("expected two-factor")
            return
        }
        #expect(methods == [TwoFactorMethod(methodID: "sms-1", methodType: "SMS", label: "Phone")])
        try await client.sendTwoFactorCode(flow: flow, twoFactorState: twoFactorState, methodID: "sms-1")
        let authed = try await client.confirmTwoFactor(
            flow: flow,
            twoFactorState: twoFactorState,
            methodID: "sms-1",
            code: "123456"
        )
        guard case .authenticated(let access, let user, let frl, let frlID) = authed else {
            Issue.record("expected authenticated")
            return
        }
        #expect(access == "session-access-token-1")
        #expect(user == "user-1")
        #expect(frl == "frl-token")
        #expect(frlID == "frl-1")
        let minted = try await client.mintDeviceToken(
            sessionAccessToken: access,
            sdkToken: sdk,
            gadgetNodeID: "HomeLink-A1B2C3"
        )
        #expect(minted.accessToken == "test-access-token-0001")
        #expect(minted.refreshToken == "test-refresh-token-0001")
        #expect(minted.description == "MintedDeviceTokens(redacted)")

        let calls = transport.recorded()
        #expect(calls.count == 8)
        #expect(calls[0].url.absoluteString == "https://hatch-api.meta.ai/hatch/auth/start")
        #expect(calls[0].headers["Authorization"] == nil)
        #expect(calls[0].headers["Accept"] == "application/json")
        #expect(calls[0].headers["X-API-Version"] == "1.0.0")
        #expect(calls[0].headers["Content-Type"] == "application/json; charset=utf-8")
        #expect(calls[0].headers["User-Agent"] == "MuseMacControl/0.4.1 (test)")
        #expect(calls[0].timeout == 30)
        #expect(calls[1].headers["Authorization"] == "Bearer temp-token-0001")
        #expect(calls[1].url.path == "/hatch/auth/login_options")
        let otp = try jsonObject(calls[2])
        #expect(otp["contact_point"]?.string == "demo@example.com")
        #expect(otp["region"]?.string == "IT")
        #expect(otp["auth_state"] == nil)
        #expect(String(decoding: calls[2].body ?? Data(), as: UTF8.self).contains("null") == false)
        let confirm = try jsonObject(calls[3])
        #expect(confirm["supports_account_selection"] == .bool(true))
        #expect(confirm["otp_code"]?.string == "000000")
        #expect(calls[5].url.path == "/hatch/auth/two_factor/send_code")
        #expect(calls[6].url.path == "/hatch/auth/two_factor")
        let mint = try jsonObject(calls[7])
        #expect(calls[7].url.absoluteString == "https://api.muse.ai/device_token/mint")
        #expect(mint["device_id"]?.string == "homelink-a1b2c3")
        #expect(mint["sdk_token"]?.string == sdk)
        #expect(calls[7].headers["Authorization"] == "Bearer session-access-token-1")

        let store = CredentialStore(backend: InMemoryCredentialBackend())
        let savedAt = Date(timeIntervalSince1970: 1_700_000_000)
        try saveMintedCredentials(minted, deviceID: "homelink-a1b2c3", sdkToken: sdk, savedAt: savedAt, to: store)
        let loaded = store.load()
        #expect(loaded?.accessToken == "test-access-token-0001")
        #expect(loaded?.refreshToken == "test-refresh-token-0001")
        #expect(loaded?.deviceID == "homelink-a1b2c3")
        #expect(loaded?.sdkToken == sdk)
        #expect(loaded?.accessTokenSavedAt == savedAt)
    }

    @Test func emptyRegionIsOmittedAndPreviousAuthStateIsSent() async throws {
        let transport = ScriptedAuthTransport([
            jsonResponse(["access_token": "temp-token-0001"]),
            jsonResponse(["auth_state": "otp-state-2"]),
            jsonResponse(["auth_state": "otp-state-3"]),
        ])
        let client = MuseAuthClient(transport: transport, userAgent: "MuseMacControl/0.4.1 (test)")
        let flow = try await client.start(phoneDeviceID: "phone-1", waterfallID: "flow-2")
        _ = try await client.sendOTP(flow: flow, contactPoint: "demo@example.com", region: "  ", previousAuthState: nil)
        _ = try await client.sendOTP(flow: flow, contactPoint: "demo@example.com", region: nil, previousAuthState: "otp-state-2")
        let first = try jsonObject(transport.recorded()[1])
        let second = try jsonObject(transport.recorded()[2])
        #expect(first["region"] == nil)
        #expect(String(decoding: transport.recorded()[1].body ?? Data(), as: UTF8.self).contains("null") == false)
        #expect(second["region"] == nil)
        #expect(second["auth_state"]?.string == "otp-state-2")
    }

    @Test func outcomeBranchesAndTopLevelMint() async throws {
        #expect(MuseAuthClient.parseOutcome(["checkpoint_required": .bool(true)]) == .checkpointRequired)
        #expect(MuseAuthClient.parseOutcome(["requires_name": .bool(true)]) == .registrationCompletionRequired)
        #expect(MuseAuthClient.parseOutcome(["unexpected": .bool(true)]) == .additionalStepRequired)

        let transport = ScriptedAuthTransport([
            jsonResponse(["access_token": "device-access-token-9", "refresh_token": "device-refresh-token-9"]),
        ])
        let client = MuseAuthClient(transport: transport, userAgent: "test")
        let pair = try await client.mintDeviceToken(sessionAccessToken: "session-access-token-1", sdkToken: sdk, gadgetNodeID: "homelink-a1b2c3")
        #expect(pair.accessToken == "device-access-token-9")
        #expect(pair.refreshToken == "device-refresh-token-9")
    }

    @Test func sdkTokenAndNodeAreValidatedBeforeTheNetwork() async {
        let transport = ScriptedAuthTransport([])
        let client = MuseAuthClient(transport: transport, userAgent: "test")
        #expect(MuseAuthClient.isValidSDKToken(sdk))
        #expect(MuseAuthClient.isValidSDKToken("mgst_short") == false)
        #expect(MuseAuthClient.isValidSDKToken("mgst_" + String(repeating: "a", count: 42) + "b") == false)
        await #expect(throws: MuseAuthError.invalidSDKToken) {
            try await client.mintDeviceToken(sessionAccessToken: "session-access-token-1", sdkToken: "mgst_short", gadgetNodeID: "homelink-a1b2c3")
        }
        await #expect(throws: MuseAuthError.emptyGadgetNodeID) {
            try await client.mintDeviceToken(sessionAccessToken: "session-access-token-1", sdkToken: sdk, gadgetNodeID: "  ")
        }
        await #expect(throws: MuseAuthError.sessionRequired) {
            try await client.mintDeviceToken(sessionAccessToken: sdk, sdkToken: sdk, gadgetNodeID: "homelink-a1b2c3")
        }
        #expect(transport.recorded().isEmpty)
        #expect(GadgetNodeID.make { _ in [0xA1, 0xB2, 0xC3] } == "homelink-a1b2c3")
    }

    @Test func errorsStayRedacted() async {
        let body = Data("{\"detail\":\"Bearer \(secret)\"}".utf8)
        let transport = ScriptedAuthTransport([
            MuseAuthHTTPResponse(status: 400, body: body),
            MuseAuthHTTPResponse(status: 200, body: Data(count: MuseAuth.maxResponseBytes + 1)),
        ])
        let client = MuseAuthClient(transport: transport, userAgent: "test")
        let flow = AuthFlow(phoneDeviceID: "phone-1", waterfallID: "flow-1", tempToken: secret)
        do {
            _ = try await client.loginOptions(flow: flow)
            Issue.record("expected HTTP error")
        } catch let error as MuseAuthError {
            let text = error.description
            #expect(text == "HTTP 400 at /hatch/auth/login_options")
            #expect(text.contains(secret) == false)
            #expect(text.contains("Bearer") == false)
        } catch {
            Issue.record("unexpected error")
        }
        do {
            _ = try await client.loginOptions(flow: flow)
            Issue.record("expected size error")
        } catch let error as MuseAuthError {
            #expect(error == .responseTooLarge)
            #expect(error.description.contains(secret) == false)
        } catch {
            Issue.record("unexpected error")
        }
    }

    @Test func redirectDelegateReturnsNil() throws {
        let transport = URLSessionAuthTransport()
        let session = URLSession(configuration: .ephemeral)
        let url = try #require(URL(string: "https://example.test/"))
        let next = try #require(URL(string: "https://example.test/next"))
        let task = session.dataTask(with: url)
        let box = RedirectBox()
        let response = try #require(HTTPURLResponse(
            url: url,
            statusCode: 302,
            httpVersion: nil,
            headerFields: nil
        ))
        transport.urlSession(
            session,
            task: task,
            willPerformHTTPRedirection: response,
            newRequest: URLRequest(url: next),
            completionHandler: { request in
                box.request = request
                box.called = true
            }
        )
        #expect(box.called)
        #expect(box.request == nil)
        task.cancel()
        session.invalidateAndCancel()
    }
}

private final class ScriptedAuthTransport: MuseAuthHTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var queue: [MuseAuthHTTPResponse]
    private var requests: [MuseAuthHTTPRequest] = []

    init(_ responses: [MuseAuthHTTPResponse]) {
        queue = responses
    }

    func send(_ request: MuseAuthHTTPRequest) async throws -> MuseAuthHTTPResponse {
        try dequeue(request)
    }

    private func dequeue(_ request: MuseAuthHTTPRequest) throws -> MuseAuthHTTPResponse {
        lock.lock()
        defer { lock.unlock() }
        requests.append(request)
        guard !queue.isEmpty else { throw MuseAuthError.network }
        return queue.removeFirst()
    }

    func recorded() -> [MuseAuthHTTPRequest] {
        lock.lock()
        defer { lock.unlock() }
        return requests
    }
}

private final class RedirectBox: @unchecked Sendable {
    var called = false
    var request: URLRequest?
}

private func jsonResponse(_ object: [String: Any]) -> MuseAuthHTTPResponse {
    let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    return MuseAuthHTTPResponse(status: 200, body: data)
}

private func jsonObject(_ request: MuseAuthHTTPRequest) throws -> [String: JSONValue] {
    try JSONValue.parse(request.body ?? Data()).object ?? [:]
}
