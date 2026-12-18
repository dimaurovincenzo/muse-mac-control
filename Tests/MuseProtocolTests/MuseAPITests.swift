import Foundation
import Testing
@testable import MuseProtocol

struct MuseAPITests {
    @Test func fetchAndRefreshUseTheCallerToken() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let client = MuseAPIClient(
            baseURL: URL(string: "https://api.test.example/root/")!,
            session: session,
            userAgent: "MuseMacControl/test"
        )

        StubURLProtocol.handler = { request in
            #expect(request.url?.absoluteString == "https://api.test.example/root/fetch_vms")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer access-test")
            #expect(request.value(forHTTPHeaderField: "X-API-Version") == "1.0.0")
            let body = """
            {"vm_list":[
              {"vm_id":"vm-1","vm_name":"One","vm_ws_url":"wss://vm.example/a","vm_auth_token":"vm-token","default":true},
              {"vm_id":"skip"},
              {"vm_url":"wss://vm.example/b","vm_auth_token":"other","vm_name":"Two","vm_id":"vm-2","default":false}
            ]}
            """
            return (200, Data(body.utf8))
        }
        let fetched = await client.fetchVMs(accessToken: "access-test")
        #expect(fetched.status == 200)
        #expect(fetched.value.count == 2)
        #expect(fetched.value[0].vmID == "vm-1")
        #expect(fetched.value[0].isDefault)
        #expect(fetched.value[0].vmAuthToken == "vm-token")
        #expect(fetched.value[1].vmURL == "wss://vm.example/b")

        StubURLProtocol.handler = { request in
            #expect(request.url?.absoluteString == "https://api.test.example/root/device_token/refresh")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer hatch_refresh:abc")
            let json = try JSONValue.parse(requestBody(request))
            #expect(json.object?["device_id"] == .string("mac-1"))
            #expect(json.object?["sdk_token"] == nil)
            let body = #"{"payload":{"access_token":"new-access","refresh_token":"new-refresh"}}"#
            return (200, Data(body.utf8))
        }
        let refreshed = await client.refreshDeviceToken(refreshToken: "hatch_refresh:abc", deviceID: "mac-1")
        #expect(refreshed.status == 200)
        #expect(refreshed.value?.accessToken == "new-access")
        #expect(refreshed.value?.refreshToken == "new-refresh")

        StubURLProtocol.handler = { _ in (401, Data("{}".utf8)) }
        let rejected = await client.fetchVMs(accessToken: "expired")
        #expect(rejected.status == 401)
        #expect(rejected.value.isEmpty)
        StubURLProtocol.handler = nil
    }
}

private func requestBody(_ request: URLRequest) -> Data {
    if let body = request.httpBody { return body }
    guard let stream = request.httpBodyStream else { return Data() }
    stream.open()
    defer { stream.close() }
    var data = Data()
    let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
    defer { buffer.deallocate() }
    while stream.hasBytesAvailable {
        let count = stream.read(buffer, maxLength: 4096)
        if count <= 0 { break }
        data.append(buffer, count: count)
    }
    return data
}

final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (Int, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (status, data) = try handler(request)
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: status,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
