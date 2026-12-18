import Foundation
import MuseProtocol

public func mimeTypeForImagePath(_ path: String) -> String? {
    switch URL(fileURLWithPath: path).pathExtension.lowercased() {
    case "jpg", "jpeg":
        return "image/jpeg"
    case "png":
        return "image/png"
    case "gif":
        return "image/gif"
    case "webp":
        return "image/webp"
    default:
        return nil
    }
}

public func loadImageForChat(path: String) throws -> (Data, String) {
    guard let mime = mimeTypeForImagePath(path) else {
        throw ChatImageError.unsupportedMIME
    }
    let url = URL(fileURLWithPath: path)
    let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
    guard values.isRegularFile == true else {
        throw ChatImageError.empty
    }
    if let size = values.fileSize, size > MuseLimits.maxImageBytes {
        throw ChatImageError.tooLarge(size)
    }
    let data = try Data(contentsOf: url, options: [.mappedIfSafe])
    try checkImage(data, mimeType: mime)
    return (data, mime)
}

/// One-shot `send_image` using Keychain credentials. Prints no secrets.
public func sendImageCLI(
    path: String,
    message: String?,
    store: CredentialStore,
    api: any DeviceTokenAPI = MuseAPIClient()
) async -> Int32 {
    let image: Data
    let mime: String
    do {
        (image, mime) = try loadImageForChat(path: path)
    } catch let error as ChatImageError {
        fputs("\(error.message)\n", stderr)
        return 1
    } catch {
        fputs("could not read the image\n", stderr)
        return 1
    }

    guard var credentials = store.load(), credentials.hasDeviceTokens,
          credentials.accessToken != nil, let deviceID = credentials.deviceID else {
        fputs("credentials: absent\n", stderr)
        return 1
    }
    let refresher = TokenRefresher(store: store, api: api)
    _ = await refresher.refreshIfStale()
    credentials = store.load() ?? credentials
    guard let access = credentials.accessToken, !access.isEmpty else {
        fputs("credentials: absent\n", stderr)
        return 1
    }
    var listed = await api.fetchVMs(accessToken: access)
    if listed.status == 401 {
        guard await refresher.refreshNow(), let rotated = store.load()?.accessToken else {
            fputs("device token rejected\n", stderr)
            return 1
        }
        listed = await api.fetchVMs(accessToken: rotated)
    }
    guard let vm = selectVM(listed.value, preferred: credentials.vmID) else {
        fputs("no virtual machine available\n", stderr)
        return 1
    }
    let host = credentials.noiseHost.flatMap { $0.isEmpty ? nil : $0 } ?? MuseLimits.defaultNoiseHost
    let resolvedID = vm.vmID.isEmpty ? vm.vmName : vm.vmID
    let description = macDeviceDescription(nodeID: deviceID, displayName: localMachineName())
    let config = LinkSessionConfig(
        noiseHost: host,
        vmID: resolvedID,
        authorizationToken: vm.vmAuthToken,
        device: description
    )
    let box = SessionBox()
    let session = LinkSession(config: config) { command, params, timeout in
        CommandRegistry.run(
            command: command,
            params: params,
            timeoutMS: timeout,
            chatSession: box.session
        ).jsonObject()
    }
    box.session = session
    let runTask = Task { await session.run() }
    let registered = await waitUntilRegistered(session, timeout: 25)
    guard registered else {
        await session.stop()
        _ = await runTask.value
        fputs("could not register the Muse session\n", stderr)
        return 1
    }
    do {
        let filename = URL(fileURLWithPath: path).lastPathComponent
        let result = try await session.sendImage(
            imageBytes: image,
            mimeType: mime,
            message: message ?? "",
            filename: filename.isEmpty ? nil : filename
        )
        await session.stop()
        _ = await runTask.value
        let payload: [String: JSONValue] = [
            "ok": .bool(result.ok),
            "status": .int(result.status),
            "bytes": .int(image.count),
            "mime_type": .string(mime),
        ]
        if let text = try? JSONValue.object(payload).jsonText() {
            print(text)
        }
        return result.ok ? 0 : 1
    } catch {
        await session.stop()
        _ = await runTask.value
        fputs("send-image failed\n", stderr)
        return 1
    }
}

private func waitUntilRegistered(_ session: LinkSession, timeout: TimeInterval) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if await session.registeredAt != nil { return true }
        try? await Task.sleep(for: .milliseconds(50))
    }
    return false
}
