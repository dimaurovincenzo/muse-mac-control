import Darwin
import Foundation

public struct VirtualMachine: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var vmURL: String
    public var vmAuthToken: String
    public var vmName: String
    public var vmID: String
    public var isDefault: Bool

    public var description: String { "VirtualMachine(redacted)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }

    public init(vmURL: String, vmAuthToken: String, vmName: String, vmID: String, isDefault: Bool) {
        self.vmURL = vmURL
        self.vmAuthToken = vmAuthToken
        self.vmName = vmName
        self.vmID = vmID
        self.isDefault = isDefault
    }
}

public struct DeviceTokenPair: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var accessToken: String
    public var refreshToken: String

    public var description: String { "DeviceTokenPair(redacted)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }

    public init(accessToken: String, refreshToken: String) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
    }
}

public struct MuseAPIResponse<Value: Sendable>: Sendable {
    public var status: Int?
    public var value: Value

    public init(status: Int?, value: Value) {
        self.status = status
        self.value = value
    }
}

public func museUserAgent(version: String = museProtocolVersion) -> String {
    var system = utsname()
    uname(&system)
    let machine = withUnsafePointer(to: &system.machine) { pointer in
        pointer.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) }
    }
    let host = machine.isEmpty ? "macOS" : "macOS \(machine)"
    return "MuseMacControl/\(version) (\(host))"
}

public struct MuseAPIClient: Sendable {
    public var baseURL: URL
    public var session: URLSession
    public var userAgent: String

    public init(
        baseURL: URL = URL(string: MuseLimits.defaultAPIBaseURL)!,
        session: URLSession = .shared,
        userAgent: String = museUserAgent()
    ) {
        var text = baseURL.absoluteString
        while text.hasSuffix("/") { text.removeLast() }
        self.baseURL = URL(string: text) ?? baseURL
        self.session = session
        self.userAgent = userAgent
    }

    public func fetchVMs(accessToken: String) async -> MuseAPIResponse<[VirtualMachine]> {
        var request = URLRequest(url: endpoint("/fetch_vms"))
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("1.0.0", forHTTPHeaderField: "X-API-Version")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode
            guard let status, (200..<300).contains(status) else {
                return MuseAPIResponse(status: status, value: [])
            }
            return MuseAPIResponse(status: status, value: parseVMs(data))
        } catch {
            return MuseAPIResponse(status: nil, value: [])
        }
    }

    public func refreshDeviceToken(
        refreshToken: String,
        deviceID: String,
        sdkToken: String? = nil
    ) async -> MuseAPIResponse<DeviceTokenPair?> {
        var body: [String: JSONValue] = ["device_id": .string(deviceID)]
        if let sdkToken, !sdkToken.isEmpty {
            body["sdk_token"] = .string(sdkToken)
        }
        var request = URLRequest(url: endpoint("/device_token/refresh"))
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("Bearer hatch_refresh:\(rawRefreshToken(refreshToken))", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.httpBody = try? JSONValue.object(body).jsonData()
        do {
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode
            guard let status, (200..<300).contains(status) else {
                return MuseAPIResponse(status: status, value: nil)
            }
            return MuseAPIResponse(status: status, value: parseTokens(data))
        } catch {
            return MuseAPIResponse(status: nil, value: nil)
        }
    }

    private func endpoint(_ path: String) -> URL {
        URL(string: baseURL.absoluteString + path) ?? baseURL
    }
}

public protocol DeviceTokenAPI: Sendable {
    func fetchVMs(accessToken: String) async -> MuseAPIResponse<[VirtualMachine]>
    func refreshDeviceToken(
        refreshToken: String,
        deviceID: String,
        sdkToken: String?
    ) async -> MuseAPIResponse<DeviceTokenPair?>
}

extension MuseAPIClient: DeviceTokenAPI {}

func rawRefreshToken(_ token: String) -> String {
    guard let index = token.lastIndex(of: ":") else { return token }
    return String(token[token.index(after: index)...])
}

private func parseVMs(_ data: Data) -> [VirtualMachine] {
    guard let root = try? JSONValue.parse(data).object else { return [] }
    if root["error_title"] != nil || root["backend_error_code"] != nil {
        let title = root["error_title"]?.string ?? ""
        let code = root["backend_error_code"]?.string ?? ""
        if !title.isEmpty || !code.isEmpty { return [] }
    }
    guard let entries = root["vm_list"]?.arrayValue else { return [] }
    var vms: [VirtualMachine] = []
    for entry in entries {
        guard let object = entry.object else { continue }
        let vmURL = object["vm_ws_url"]?.string ?? object["vm_url"]?.string ?? ""
        let token = object["vm_auth_token"]?.string ?? ""
        guard !vmURL.isEmpty, !token.isEmpty else { continue }
        let isDefault: Bool
        if case .bool(let value) = object["default"] {
            isDefault = value
        } else {
            isDefault = false
        }
        vms.append(
            VirtualMachine(
                vmURL: vmURL,
                vmAuthToken: token,
                vmName: object["vm_name"]?.string ?? "",
                vmID: object["vm_id"]?.string ?? "",
                isDefault: isDefault
            )
        )
    }
    return vms
}

private func parseTokens(_ data: Data) -> DeviceTokenPair? {
    guard var object = try? JSONValue.parse(data).object else { return nil }
    if let payload = object["payload"]?.object { object = payload }
    guard let access = object["access_token"]?.string, !access.isEmpty,
          let refresh = object["refresh_token"]?.string, !refresh.isEmpty else {
        return nil
    }
    return DeviceTokenPair(accessToken: access, refreshToken: refresh)
}
