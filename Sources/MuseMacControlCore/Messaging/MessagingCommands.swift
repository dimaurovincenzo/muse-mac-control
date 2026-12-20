import Foundation
import MuseMacControlPlatform
import MuseProtocol

func messagingCommandSpecs() -> [String: JSONValue] {
    [
        "msg.accounts": spec(
            "List configured messaging accounts and worker status. Messaging is opt-in and off by default.",
            required: [:],
            optional: [:]
        ),
        "msg.chats": spec(
            "List chats of one messaging account, newest activity first.",
            required: ["account": field("string", "Account id from msg.accounts.")],
            optional: [
                "limit": field("integer", "Maximum chats to return. Default 50, max 100."),
                "query": field("string", "Optional name or id filter."),
            ]
        ),
        "msg.messages": spec(
            "Read messages of one chat, newest first. Telegram forum messages carry thread_id.",
            required: [
                "account": field("string", "Account id from msg.accounts."),
                "chat_id": field("string", "Chat id from msg.chats or msg.resolve_contact."),
            ],
            optional: [
                "limit": field("integer", "Maximum messages. Default 50, max 200."),
                "before": field("string", "ISO date: return messages older than this."),
                "thread_id": field("integer", "Telegram forum topic id. 1 is General."),
            ]
        ),
        "msg.search": spec(
            "Search message text of one account, newest first.",
            required: [
                "account": field("string", "Account id from msg.accounts."),
                "query": field("string", "Text to search for."),
            ],
            optional: ["limit": field("integer", "Maximum hits. Default 20, max 100.")]
        ),
        "msg.resolve_contact": spec(
            "Resolve a person to a chat_id without sending. Pass exactly one of query or phone. Phone resolution is WhatsApp-only.",
            required: ["account": field("string", "Account id from msg.accounts.")],
            optional: [
                "query": field("string", "Name search over local listener data."),
                "phone": field("string", "International phone number, WhatsApp only."),
            ]
        ),
        "msg.send": spec(
            "Send one text message. The call is the explicit confirmation unless autonomous is true, which requires an open autonomy window.",
            required: [
                "account": field("string", "Account id from msg.accounts."),
                "chat_id": field("string", "Destination chat id."),
                "text": field("string", "Message text."),
            ],
            optional: [
                "thread_id": field("integer", "Telegram forum topic id."),
                "autonomous": field("boolean", "When true, require an open autonomy window."),
            ]
        ),
        "msg.send_media": spec(
            "Send one media file. data_base64 is the file bytes, max 20 MB.",
            required: [
                "account": field("string", "Account id from msg.accounts."),
                "chat_id": field("string", "Destination chat id."),
                "filename": field("string", "File name."),
                "data_base64": field("string", "File bytes, base64."),
            ],
            optional: [
                "mime": field("string", "MIME type."),
                "caption": field("string", "Optional caption."),
                "kind": field("string", "image, audio, or document."),
                "thread_id": field("integer", "Telegram forum topic id."),
                "autonomous": field("boolean", "When true, require an open autonomy window."),
            ]
        ),
        "msg.send_voice": spec(
            "Speak text with Muse TTS and send it as a voice note.",
            required: [
                "account": field("string", "Account id from msg.accounts."),
                "chat_id": field("string", "Destination chat id."),
                "text": field("string", "Text to speak."),
            ],
            optional: [
                "thread_id": field("integer", "Telegram forum topic id."),
                "autonomous": field("boolean", "When true, require an open autonomy window."),
            ]
        ),
        "msg.edit": spec(
            "Edit one of your own messages.",
            required: [
                "account": field("string", "Account id from msg.accounts."),
                "chat_id": field("string", "Chat id."),
                "msg_id": field("string", "Message id."),
                "text": field("string", "Replacement text."),
            ],
            optional: ["autonomous": field("boolean", "When true, require an open autonomy window.")]
        ),
        "msg.delete": spec(
            "Delete one of your own messages.",
            required: [
                "account": field("string", "Account id from msg.accounts."),
                "chat_id": field("string", "Chat id."),
                "msg_id": field("string", "Message id."),
            ],
            optional: ["autonomous": field("boolean", "When true, require an open autonomy window.")]
        ),
        "msg.get_media": spec(
            "Download media of one message. Returns base64 when the file is 5 MB or less.",
            required: [
                "account": field("string", "Account id from msg.accounts."),
                "msg_id": field("string", "Message id."),
            ],
            optional: ["chat_id": field("string", "Required for Telegram.")]
        ),
        "msg.process_media": spec(
            "Start on-demand transcription or description of chat media. Poll msg.media_job_status.",
            required: [
                "account": field("string", "Account id from msg.accounts."),
                "chat_id": field("string", "Chat id."),
            ],
            optional: [
                "limit": field("integer", "Items to process. Default 5, max 20."),
                "order": field("string", "newest (default) or oldest."),
            ]
        ),
        "msg.media_job_status": spec(
            "Poll a msg.process_media job.",
            required: ["job_id": field("string", "Job id from msg.process_media.")],
            optional: [:]
        ),
        "msg.autonomy": spec(
            "Open, inspect, or close the autonomy window. action is open, status, or close.",
            required: ["action": field("string", "open, status, or close.")],
            optional: [
                "account": field("string", "Account id. Required for open."),
                "minutes": field("integer", "Window length for open. 1 to 480."),
            ]
        ),
    ]
}

func runMessagingCommand(
    command: String,
    params: [String: JSONValue],
    chatSession: LinkSession?
) -> CommandResult? {
    guard command.hasPrefix("msg.") else { return nil }
    if !MessagingSettings.messagingEnabled {
        return .failure(MessagingSettings.disabledError)
    }
    do {
        switch command {
        case "msg.accounts":
            return .success(try accountsPayload())
        case "msg.chats":
            return .success(try chatsPayload(params))
        case "msg.messages":
            return .success(try messagesPayload(params))
        case "msg.search":
            return .success(try searchPayload(params))
        case "msg.resolve_contact":
            return .success(try resolvePayload(params))
        case "msg.send":
            return .success(try sendPayload(params))
        case "msg.send_media":
            return .success(try sendMediaPayload(params))
        case "msg.send_voice":
            return .success(try sendVoicePayload(params, chatSession: chatSession))
        case "msg.edit":
            return .success(try editPayload(params))
        case "msg.delete":
            return .success(try deletePayload(params))
        case "msg.get_media":
            return .success(try getMediaPayload(params))
        case "msg.process_media":
            return .success(try processMediaPayload(params, chatSession: chatSession))
        case "msg.media_job_status":
            return .success(try jobStatusPayload(params))
        case "msg.autonomy":
            return .success(try autonomyPayload(params))
        default:
            return .failure("unsupported command: \(command)")
        }
    } catch let error as PlatformError {
        return .failure(error.message)
    } catch {
        return .failure(String(describing: error))
    }
}

private func spec(_ description: String, required: [String: JSONValue], optional: [String: JSONValue]) -> JSONValue {
    .object([
        "description": .string(description),
        "required": .object(required),
        "optional": .object(optional),
    ])
}

private func accountsPayload() throws -> [String: JSONValue] {
    MessagingSupervisor.shared.startIfEnabled()
    let snapshots = Dictionary(uniqueKeysWithValues: MessagingSupervisor.shared.snapshots().map { ($0.accountID, $0) })
    let health = MessagingRuntimeSupport.health()
    let accounts = MessagingStoreFiles.loadConfig().accounts.map { account -> JSONValue in
        let snap = snapshots[account.id]
        return .object([
            "id": .string(account.id),
            "platform": .string(account.platform.rawValue),
            "label": .string(account.label),
            "enabled": .bool(account.enabled),
            "status": .string((snap?.status ?? .stopped).rawValue),
        ])
    }
    return [
        "accounts": .array(accounts),
        "tools": .object([
            "whatsapp_bridge": .bool(health.whatsappBridgeReady),
            "telegram_tdlib": .bool(health.telegramEngineReady),
            "pdfkit": .bool(health.mediaEngineReady),
            "avfoundation": .bool(health.mediaEngineReady),
            "ffmpeg": .bool(health.ffmpegFallbackAvailable),
        ]),
    ]
}

private func requireAccount(_ params: [String: JSONValue]) throws -> MessagingAccount {
    guard let id = try optionalString(params, "account"), !id.isEmpty else {
        throw PlatformError.invalidParams("account is required")
    }
    do {
        return try MessagingStoreFiles.account(id: id)
    } catch {
        throw PlatformError.notFound("account \(id)")
    }
}

private func chatsPayload(_ params: [String: JSONValue]) throws -> [String: JSONValue] {
    let account = try requireAccount(params)
    let store = try MessagingSQLiteStore.open(account: account)
    let limit = params["limit"]?.int ?? 50
    let query = try optionalString(params, "query")
    let rows = try store.listChats(limit: limit, query: query)
    return ["chats": jsonArray(rows), "account": .string(account.id), "platform": .string(account.platform.rawValue)]
}

private func messagesPayload(_ params: [String: JSONValue]) throws -> [String: JSONValue] {
    let account = try requireAccount(params)
    guard let chatID = try optionalString(params, "chat_id"), !chatID.isEmpty else {
        throw PlatformError.invalidParams("chat_id is required")
    }
    let thread = try optionalThread(params, platform: account.platform)
    let store = try MessagingSQLiteStore.open(account: account)
    let rows = try store.getMessages(
        chatID: chatID,
        limit: params["limit"]?.int ?? 50,
        before: try optionalString(params, "before"),
        threadID: thread
    )
    return ["messages": jsonArray(rows)]
}

private func searchPayload(_ params: [String: JSONValue]) throws -> [String: JSONValue] {
    let account = try requireAccount(params)
    guard let query = try optionalString(params, "query"), !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        throw PlatformError.invalidParams("query is required")
    }
    let store = try MessagingSQLiteStore.open(account: account)
    return ["messages": jsonArray(try store.searchMessages(query: query, limit: params["limit"]?.int ?? 20))]
}

private func resolvePayload(_ params: [String: JSONValue]) throws -> [String: JSONValue] {
    let account = try requireAccount(params)
    let store = try MessagingSQLiteStore.open(account: account)
    let result = try store.resolveContact(query: try optionalString(params, "query"), phone: try optionalString(params, "phone"))
    return jsonObject(result)
}

private func sendPayload(_ params: [String: JSONValue]) throws -> [String: JSONValue] {
    let account = try requireAccount(params)
    try requireAutonomy(account.id, params)
    guard let chatID = try optionalString(params, "chat_id"), !chatID.isEmpty,
          let text = try optionalString(params, "text"), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        throw PlatformError.invalidParams("chat_id and non-empty text are required")
    }
    let thread = try optionalThread(params, platform: account.platform)
    if account.platform == .whatsapp {
        let dir = try MessagingStoreFiles.accountDir(id: account.id)
        let result = try MessagingTransport.whatsappCall(accountDir: dir, endpoint: "/send", payload: [
            "jid": chatID, "text": text, "confirm": true,
        ])
        return jsonObject(result)
    }
    let output = try MessagingTransport.telegramSend(account: account, chatID: chatID, text: text, threadID: thread)
    return ["ok": .bool(true), "output": .string(output.trimmingCharacters(in: .whitespacesAndNewlines))]
}

private func sendMediaPayload(_ params: [String: JSONValue]) throws -> [String: JSONValue] {
    let account = try requireAccount(params)
    try requireAutonomy(account.id, params)
    guard let chatID = try optionalString(params, "chat_id"), !chatID.isEmpty,
          let filename = try optionalString(params, "filename"), !filename.isEmpty,
          let b64 = try optionalString(params, "data_base64"),
          let data = Data(base64Encoded: b64) else {
        throw PlatformError.invalidParams("chat_id, filename and data_base64 are required")
    }
    guard !data.isEmpty, data.count <= 20 * 1024 * 1024 else {
        throw PlatformError.invalidParams("media size must be 1 byte to 20 MB")
    }
    let thread = try optionalThread(params, platform: account.platform)
    let dir = try MessagingStoreFiles.accountDir(id: account.id)
    let tmpDir = dir.appendingPathComponent("tmp", isDirectory: true)
    try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    let tmp = tmpDir.appendingPathComponent(UUID().uuidString + "-" + URL(fileURLWithPath: filename).lastPathComponent)
    try data.write(to: tmp, options: .atomic)
    defer { try? FileManager.default.removeItem(at: tmp) }
    let kind = try optionalString(params, "kind") ?? "image"
    let mime = try optionalString(params, "mime") ?? ""
    let caption = try optionalString(params, "caption") ?? ""
    if account.platform == .whatsapp {
        let result = try MessagingTransport.whatsappCall(accountDir: dir, endpoint: "/send-media", payload: [
            "jid": chatID, "kind": kind, "path": tmp.path, "mime": mime, "filename": filename,
            "caption": caption, "confirm": true,
        ])
        return jsonObject(result)
    }
    let output = try MessagingTransport.telegramSendMedia(
        account: account, chatID: chatID, path: tmp.path, caption: caption,
        kind: kind, voice: false, threadID: thread
    )
    return ["ok": .bool(true), "output": .string(output.trimmingCharacters(in: .whitespacesAndNewlines))]
}

private func sendVoicePayload(_ params: [String: JSONValue], chatSession: LinkSession?) throws -> [String: JSONValue] {
    let account = try requireAccount(params)
    try requireAutonomy(account.id, params)
    guard let chatID = try optionalString(params, "chat_id"), !chatID.isEmpty,
          let text = try optionalString(params, "text"), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        throw PlatformError.invalidParams("chat_id and non-empty text are required")
    }
    _ = try optionalThread(params, platform: account.platform)
    let ogg = try SyncWait.value(timeout: 60) {
        try await MessagingMediaAI.shared.synthesizeVoice(text: text, chatSession: chatSession)
    }
    defer { try? FileManager.default.removeItem(at: ogg) }
    if account.platform == .whatsapp {
        let dir = try MessagingStoreFiles.accountDir(id: account.id)
        let result = try MessagingTransport.whatsappCall(accountDir: dir, endpoint: "/send-media", payload: [
            "jid": chatID, "kind": "audio", "path": ogg.path, "mime": "audio/ogg",
            "filename": "voice.ogg", "ptt": true, "confirm": true,
        ])
        return jsonObject(result)
    }
    let thread = try optionalThread(params, platform: account.platform)
    let output = try MessagingTransport.telegramSendMedia(
        account: account, chatID: chatID, path: ogg.path, caption: "",
        kind: "audio", voice: true, threadID: thread
    )
    return ["ok": .bool(true), "output": .string(output.trimmingCharacters(in: .whitespacesAndNewlines))]
}

private func editPayload(_ params: [String: JSONValue]) throws -> [String: JSONValue] {
    let account = try requireAccount(params)
    try requireAutonomy(account.id, params)
    guard let chatID = try optionalString(params, "chat_id"),
          let msgID = try optionalString(params, "msg_id"),
          let text = try optionalString(params, "text"), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        throw PlatformError.invalidParams("chat_id, msg_id and non-empty text are required")
    }
    if account.platform == .whatsapp {
        let dir = try MessagingStoreFiles.accountDir(id: account.id)
        return jsonObject(try MessagingTransport.whatsappCall(accountDir: dir, endpoint: "/edit", payload: [
            "jid": chatID, "msg_id": msgID, "text": text, "confirm": true,
        ]))
    }
    let output = try MessagingTransport.telegramEdit(account: account, chatID: chatID, msgID: msgID, text: text)
    return ["ok": .bool(true), "output": .string(output.trimmingCharacters(in: .whitespacesAndNewlines))]
}

private func deletePayload(_ params: [String: JSONValue]) throws -> [String: JSONValue] {
    let account = try requireAccount(params)
    try requireAutonomy(account.id, params)
    guard let chatID = try optionalString(params, "chat_id"),
          let msgID = try optionalString(params, "msg_id") else {
        throw PlatformError.invalidParams("chat_id and msg_id are required")
    }
    if account.platform == .whatsapp {
        let dir = try MessagingStoreFiles.accountDir(id: account.id)
        return jsonObject(try MessagingTransport.whatsappCall(accountDir: dir, endpoint: "/delete", payload: [
            "jid": chatID, "msg_id": msgID, "confirm": true,
        ]))
    }
    let output = try MessagingTransport.telegramDelete(account: account, chatID: chatID, msgID: msgID)
    return ["ok": .bool(true), "output": .string(output.trimmingCharacters(in: .whitespacesAndNewlines))]
}

private func getMediaPayload(_ params: [String: JSONValue]) throws -> [String: JSONValue] {
    let account = try requireAccount(params)
    guard let msgID = try optionalString(params, "msg_id"), !msgID.isEmpty else {
        throw PlatformError.invalidParams("msg_id is required")
    }
    var file: String?
    var mime: String?
    var kind: String?
    if account.platform == .whatsapp {
        let store = try MessagingSQLiteStore.open(account: account)
        guard let row = try store.mediaFile(msgID: msgID) else {
            throw PlatformError.notFound("media")
        }
        file = row["path"] as? String
        mime = row["mime"] as? String
        kind = row["kind"] as? String
        if (row["status"] as? String) != "ok" || file == nil || !FileManager.default.fileExists(atPath: file!) {
            let dir = try MessagingStoreFiles.accountDir(id: account.id)
            _ = try? MessagingTransport.whatsappCall(accountDir: dir, endpoint: "/download", payload: [
                "msg_id": msgID, "chat_id": (row["chat_id"] as? String) ?? "", "force": true,
            ])
            if let again = try store.mediaFile(msgID: msgID) {
                file = again["path"] as? String
            }
        }
    } else {
        guard let chatID = try optionalString(params, "chat_id"), !chatID.isEmpty else {
            throw PlatformError.invalidParams("chat_id is required for Telegram media")
        }
        file = try MessagingTransport.telegramDownload(account: account, chatID: chatID, msgID: msgID)
    }
    guard let file, FileManager.default.fileExists(atPath: file) else {
        throw PlatformError.notFound("media file")
    }
    let size = (try FileManager.default.attributesOfItem(atPath: file)[.size] as? NSNumber)?.intValue ?? 0
    var payload: [String: JSONValue] = [
        "path": .string(file),
        "size": .int(size),
    ]
    if let mime { payload["mime"] = .string(mime) }
    if let kind { payload["kind"] = .string(kind) }
    if size <= 5 * 1024 * 1024 {
        payload["base64"] = .string(try Data(contentsOf: URL(fileURLWithPath: file)).base64EncodedString())
    } else {
        payload["note"] = .string("file over 5 MB, not inlined")
    }
    return payload
}

private func processMediaPayload(_ params: [String: JSONValue], chatSession: LinkSession?) throws -> [String: JSONValue] {
    let account = try requireAccount(params)
    guard let chatID = try optionalString(params, "chat_id"), !chatID.isEmpty else {
        throw PlatformError.invalidParams("chat_id is required")
    }
    let jobID = try MessagingMediaAI.shared.startChatJob(
        account: account,
        chatID: chatID,
        limit: params["limit"]?.int ?? 5,
        order: try optionalString(params, "order") ?? "newest",
        chatSession: chatSession
    )
    return ["job_id": .string(jobID), "account": .string(account.id), "chat_id": .string(chatID)]
}

private func jobStatusPayload(_ params: [String: JSONValue]) throws -> [String: JSONValue] {
    guard let jobID = try optionalString(params, "job_id"), !jobID.isEmpty else {
        throw PlatformError.invalidParams("job_id is required")
    }
    let job = try MessagingMediaAI.shared.jobStatus(jobID)
    return [
        "job_id": .string(job.id),
        "status": .string(job.status),
        "account": .string(job.account),
        "chat_id": .string(job.chatID),
        "order": .string(job.order),
        "done": .int(job.done),
        "total": .int(job.total),
        "error": job.error.map { .string($0) } ?? .null,
        "results": .array(job.results.map { row in
            .object(row.mapValues { .string($0) })
        }),
    ]
}

private func autonomyPayload(_ params: [String: JSONValue]) throws -> [String: JSONValue] {
    guard let action = try optionalString(params, "action") else {
        throw PlatformError.invalidParams("action is required")
    }
    switch action {
    case "open":
        guard let account = try optionalString(params, "account"), let minutes = params["minutes"]?.int else {
            throw PlatformError.invalidParams("account and minutes are required")
        }
        let window = try MessagingAutonomy.open(account: account, minutes: minutes)
        return [
            "ok": .bool(true),
            "account": .string(window.account),
            "minutes": .int(window.minutes),
            "opened_at": .string(window.openedAt),
            "until": .string(window.until),
            "active": .bool(true),
        ]
    case "status":
        let status = MessagingAutonomy.status()
        var payload: [String: JSONValue] = ["active": .bool(status.active)]
        if let window = status.window {
            payload["account"] = .string(window.account)
            payload["minutes"] = .int(window.minutes)
            payload["opened_at"] = .string(window.openedAt)
            payload["until"] = .string(window.until)
        }
        return payload
    case "close":
        MessagingAutonomy.close()
        return ["ok": .bool(true), "active": .bool(false)]
    default:
        throw PlatformError.invalidParams("action must be open, status, or close")
    }
}

private func requireAutonomy(_ account: String, _ params: [String: JSONValue]) throws {
    guard params["autonomous"]?.bool == true else { return }
    if MessagingStoreFiles.autonomyActive(account: account) == nil {
        throw PlatformError.failed("autonomy window is not active for this account")
    }
}

private func optionalThread(_ params: [String: JSONValue], platform: MessagingPlatform) throws -> Int? {
    guard params["thread_id"] != nil else { return nil }
    guard let value = params["thread_id"]?.int else {
        throw PlatformError.invalidParams("thread_id must be an integer")
    }
    if platform != .telegram {
        throw PlatformError.invalidParams("thread_id is Telegram forum topics only")
    }
    guard value >= 1 else {
        throw PlatformError.invalidParams("thread_id must be a positive integer")
    }
    return value
}

private func jsonArray(_ rows: [[String: Any]]) -> JSONValue {
    .array(rows.map { .object(jsonObject($0)) })
}

private func jsonObject(_ row: [String: Any]) -> [String: JSONValue] {
    var out: [String: JSONValue] = [:]
    for (key, value) in row {
        out[key] = jsonValue(value)
    }
    return out
}

private func jsonValue(_ value: Any) -> JSONValue {
    switch value {
    case is NSNull:
        return .null
    case let v as Bool:
        return .bool(v)
    case let v as Int:
        return .int(v)
    case let v as Int64:
        return .int(Int(v))
    case let v as Double:
        return .double(v)
    case let v as String:
        return .string(v)
    case let v as [String: Any]:
        return .object(jsonObject(v))
    case let v as [[String: Any]]:
        return jsonArray(v)
    case let v as [Any]:
        return .array(v.map(jsonValue))
    default:
        return .string(String(describing: value))
    }
}
