import Foundation
import MuseMacControlPlatform
import TDLibKit

public enum NativeTelegramLoginState: Sendable, Equatable {
    case idle
    case waitingPhoneNumber
    case waitingCode
    case waitingPassword(hint: String)
    case ready(userId: Int64, username: String?, displayName: String)
    case error(String)
}

public enum NativeTelegramError: Swift.Error, Equatable, CustomStringConvertible {
    case missingCredentials
    case notReady
    case timeout
    case remote(String)
    case invalidChat
    case killSwitch

    public var description: String {
        switch self {
        case .missingCredentials:
            return "Telegram api_id/api_hash missing from Keychain"
        case .notReady:
            return "Telegram session is not authorized"
        case .timeout:
            return "Telegram request timed out"
        case .remote(let message):
            return message
        case .invalidChat:
            return "invalid Telegram chat id"
        case .killSwitch:
            return killSwitchError
        }
    }
}

/// In-process TDLib engine. One client per enabled Telegram account.
public final class NativeTelegramManager: @unchecked Sendable {
    public static let shared = NativeTelegramManager()

    private let lock = NSLock()
    private var manager: TDLibClientManager?
    private var sessions: [String: Session] = [:]

    public init() {}

    public func loginState(accountID: String) -> NativeTelegramLoginState {
        lock.lock()
        defer { lock.unlock() }
        return sessions[accountID]?.loginState ?? .idle
    }

    public func workerStatus(accountID: String) -> MessagingWorkerStatus {
        lock.lock()
        defer { lock.unlock() }
        guard let session = sessions[accountID] else { return .stopped }
        switch session.loginState {
        case .ready:
            return .running
        case .waitingPhoneNumber, .waitingCode, .waitingPassword:
            return .pairing
        case .error:
            return .error
        case .idle:
            return session.started ? .starting : .stopped
        }
    }

    public func lastError(accountID: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        if case .error(let message) = sessions[accountID]?.loginState { return message }
        return sessions[accountID]?.lastError
    }

    public func startAccount(_ account: MessagingAccount) throws {
        try ensureSession(accountID: account.id, phoneNumber: nil, loginOnly: false)
        if let session = try? requireSession(account.id) {
            session.loginOnly = false
            if case .ready = session.snapshotState() {
                Task { await session.backfill() }
            }
        }
    }

    public func ensureReady(_ account: MessagingAccount, timeout: TimeInterval = 30) throws {
        try startAccount(account)
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            switch loginState(accountID: account.id) {
            case .ready:
                return
            case .error(let message):
                throw NativeTelegramError.remote(message)
            default:
                Thread.sleep(forTimeInterval: 0.05)
            }
        }
        throw NativeTelegramError.timeout
    }

    public func stopAccount(_ accountID: String) {
        lock.lock()
        let session = sessions.removeValue(forKey: accountID)
        lock.unlock()
        session?.close()
    }

    public func stopAll() {
        lock.lock()
        let all = Array(sessions.values)
        sessions.removeAll()
        lock.unlock()
        for session in all { session.close() }
    }

    @discardableResult
    public func startLogin(
        accountID: String,
        phoneNumber: String,
        credentials: (id: String, hash: String)? = nil
    ) async throws -> NativeTelegramLoginState {
        try Task.checkCancellation()
        try ensureSession(accountID: accountID, phoneNumber: phoneNumber, loginOnly: true, credentials: credentials)
        let session = try requireSession(accountID)
        let current = try await session.waitUntilLoginProgress(timeout: 45)
        if case .ready = current { return current }
        if case .waitingPhoneNumber = current {
            try await session.submitPhone(phoneNumber)
        }
        return try await session.waitUntilLoginProgress(timeout: 45)
    }

    @discardableResult
    public func submitLoginCode(accountID: String, code: String) async throws -> NativeTelegramLoginState {
        let session = try requireSession(accountID)
        try await session.submitCode(code)
        return try await session.waitUntilLoginProgress(timeout: 45)
    }

    @discardableResult
    public func submitLoginPassword(accountID: String, password: String) async throws -> NativeTelegramLoginState {
        let session = try requireSession(accountID)
        try await session.submitPassword(password)
        return try await session.waitUntilLoginProgress(timeout: 45)
    }

    public func logout(accountID: String) async throws {
        let session = try requireSession(accountID)
        try await session.logout()
        stopAccount(accountID)
        if let dir = try? MessagingStoreFiles.accountDir(id: accountID) {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent("authorized"))
        }
    }

    public func sendText(account: MessagingAccount, chatID: String, text: String, threadID: Int?) async throws -> String {
        try requireSendAllowed()
        let session = try readySession(account.id)
        let chat = try await session.resolveChat(chatID)
        let message = try await session.client.sendMessage(
            chatId: chat,
            inputMessageContent: .inputMessageText(InputMessageText(
                clearDraft: true,
                linkPreviewOptions: nil,
                text: FormattedText(entities: [], text: text)
            )),
            options: nil,
            replyMarkup: nil,
            replyTo: nil,
            topicId: topic(threadID)
        )
        try session.archive.logSend(chatID: chatID, text: text, result: "ok id \(message.id)")
        try await session.store(message)
        return "Sent (id \(message.id))."
    }

    public func sendMedia(
        account: MessagingAccount,
        chatID: String,
        path: String,
        caption: String,
        kind: String,
        voice: Bool,
        threadID: Int?
    ) async throws -> String {
        try requireSendAllowed()
        let session = try readySession(account.id)
        let chat = try await session.resolveChat(chatID)
        let local = InputFile.inputFileLocal(InputFileLocal(path: path))
        let captionText = caption.isEmpty ? nil : FormattedText(entities: [], text: caption)
        let content: InputMessageContent
        if voice {
            content = .inputMessageVoiceNote(InputMessageVoiceNote(
                caption: captionText,
                selfDestructType: nil,
                voiceNote: InputVoiceNote(duration: 0, voiceNote: local, waveform: Data())
            ))
        } else if kind == "image" || kind == "photo" {
            content = .inputMessagePhoto(InputMessagePhoto(
                caption: captionText,
                hasSpoiler: false,
                photo: InputPhoto(
                    addedStickerFileIds: [],
                    height: 0,
                    photo: local,
                    thumbnail: nil,
                    video: nil,
                    width: 0
                ),
                selfDestructType: nil,
                showCaptionAboveMedia: false
            ))
        } else {
            content = .inputMessageDocument(InputMessageDocument(
                caption: captionText,
                document: InputDocument(disableContentTypeDetection: false, document: local, thumbnail: nil)
            ))
        }
        let message = try await session.client.sendMessage(
            chatId: chat,
            inputMessageContent: content,
            options: nil,
            replyMarkup: nil,
            replyTo: nil,
            topicId: topic(threadID)
        )
        try session.archive.logSend(
            chatID: chatID,
            text: caption,
            result: "\(voice ? "voice" : "media") ok id \(message.id)"
        )
        try await session.store(message)
        return "Sent \(voice ? "voice" : "media") (id \(message.id))."
    }

    public func editMessage(account: MessagingAccount, chatID: String, msgID: String, text: String) async throws -> String {
        try requireSendAllowed()
        let session = try readySession(account.id)
        let chat = try await session.resolveChat(chatID)
        guard let messageID = Int64(msgID) else { throw NativeTelegramError.invalidChat }
        let edited = try await session.client.editMessageText(
            chatId: chat,
            inputMessageContent: .inputMessageText(InputMessageText(
                clearDraft: false,
                linkPreviewOptions: nil,
                text: FormattedText(entities: [], text: text)
            )),
            messageId: messageID,
            replyMarkup: nil
        )
        try session.archive.logSend(chatID: chatID, text: text, result: "edit ok \(msgID)")
        try await session.store(edited)
        return "Edited."
    }

    public func deleteMessage(account: MessagingAccount, chatID: String, msgID: String) async throws -> String {
        try requireSendAllowed()
        let session = try readySession(account.id)
        let chat = try await session.resolveChat(chatID)
        guard let messageID = Int64(msgID) else { throw NativeTelegramError.invalidChat }
        _ = try await session.client.deleteMessages(chatId: chat, messageIds: [messageID], revoke: true)
        try session.archive.deleteMessages(chatID: String(chat), msgIDs: [msgID])
        try session.archive.logSend(chatID: chatID, text: "", result: "delete ok \(msgID) revoke=true")
        return "Deleted."
    }

    public func downloadMedia(account: MessagingAccount, chatID: String, msgID: String) async throws -> String {
        try requireSendAllowed()
        let session = try readySession(account.id)
        let chat = try await session.resolveChat(chatID)
        guard let messageID = Int64(msgID) else { throw NativeTelegramError.invalidChat }
        let message = try await session.client.getMessage(chatId: chat, messageId: messageID)
        guard let fileID = NativeTelegramMedia.fileID(message.content) else {
            throw NativeTelegramError.remote("No media in this message.")
        }
        let file = try await session.client.downloadFile(
            fileId: fileID,
            limit: 0,
            offset: 0,
            priority: 32,
            synchronous: true
        )
        guard file.local.isDownloadingCompleted, !file.local.path.isEmpty else {
            throw NativeTelegramError.remote("media download failed")
        }
        let mediaDir = session.accountDir.appendingPathComponent("media", isDirectory: true)
        try FileManager.default.createDirectory(at: mediaDir, withIntermediateDirectories: true, attributes: [
            .posixPermissions: 0o700,
        ])
        let ext = URL(fileURLWithPath: file.local.path).pathExtension
        let dest = mediaDir.appendingPathComponent(ext.isEmpty ? msgID : "\(msgID).\(ext)")
        if FileManager.default.fileExists(atPath: dest.path) {
            try FileManager.default.removeItem(at: dest)
        }
        try FileManager.default.copyItem(at: URL(fileURLWithPath: file.local.path), to: dest)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dest.path)
        return dest.path
    }

    public func sendTextSync(account: MessagingAccount, chatID: String, text: String, threadID: Int?) throws -> String {
        try SyncWait.value(timeout: 120) {
            try await self.sendText(account: account, chatID: chatID, text: text, threadID: threadID)
        }
    }

    public func sendMediaSync(
        account: MessagingAccount,
        chatID: String,
        path: String,
        caption: String,
        kind: String,
        voice: Bool,
        threadID: Int?
    ) throws -> String {
        try SyncWait.value(timeout: 120) {
            try await self.sendMedia(
                account: account, chatID: chatID, path: path, caption: caption,
                kind: kind, voice: voice, threadID: threadID
            )
        }
    }

    public func editMessageSync(account: MessagingAccount, chatID: String, msgID: String, text: String) throws -> String {
        try SyncWait.value(timeout: 120) {
            try await self.editMessage(account: account, chatID: chatID, msgID: msgID, text: text)
        }
    }

    public func deleteMessageSync(account: MessagingAccount, chatID: String, msgID: String) throws -> String {
        try SyncWait.value(timeout: 120) {
            try await self.deleteMessage(account: account, chatID: chatID, msgID: msgID)
        }
    }

    public func downloadMediaSync(account: MessagingAccount, chatID: String, msgID: String) throws -> String {
        try SyncWait.value(timeout: 120) {
            try await self.downloadMedia(account: account, chatID: chatID, msgID: msgID)
        }
    }

    private func requireSendAllowed() throws {
        if KillSwitch.shared.isActive() { throw NativeTelegramError.killSwitch }
    }

    private func topic(_ threadID: Int?) -> MessageTopic? {
        guard let threadID, threadID >= 1 else { return nil }
        return .messageTopicForum(MessageTopicForum(forumTopicId: threadID))
    }

    private func ensureSession(
        accountID: String, phoneNumber: String?, loginOnly: Bool,
        credentials: (id: String, hash: String)? = nil
    ) throws {
        try MessagingStoreFiles.validateAccountID(accountID)
        guard let creds = credentials ?? MessagingStoreFiles.telegramCredentials(accountID: accountID) else {
            throw NativeTelegramError.missingCredentials
        }
        guard let apiID = Int(creds.id) else {
            throw NativeTelegramError.remote("TG_API_ID must be numeric")
        }
        lock.lock()
        if sessions[accountID] != nil {
            if let phoneNumber { sessions[accountID]?.pendingPhone = phoneNumber }
            sessions[accountID]?.started = true
            lock.unlock()
            return
        }
        if manager == nil { manager = TDLibClientManager() }
        let clientManager = manager!
        lock.unlock()

        let dir = try MessagingStoreFiles.accountDir(id: accountID)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [
            .posixPermissions: 0o700,
        ])
        let dbDir = dir.appendingPathComponent("tdlib", isDirectory: true)
        let filesDir = dir.appendingPathComponent("tdlib-files", isDirectory: true)
        try FileManager.default.createDirectory(at: dbDir, withIntermediateDirectories: true, attributes: [
            .posixPermissions: 0o700,
        ])
        try FileManager.default.createDirectory(at: filesDir, withIntermediateDirectories: true, attributes: [
            .posixPermissions: 0o700,
        ])
        let archive = try NativeTelegramArchiveWriter(path: dir.appendingPathComponent("messages.db").path)
        let session = Session(
            accountID: accountID,
            accountDir: dir,
            apiID: apiID,
            apiHash: creds.hash,
            databaseDirectory: dbDir.path,
            filesDirectory: filesDir.path,
            archive: archive,
            webhook: NativeTelegramWebhook(dataDir: dir),
            pendingPhone: phoneNumber,
            loginOnly: loginOnly
        )
        let client = clientManager.createClient { [weak session] data, client in
            session?.handle(data: data, client: client)
        }
        session.client = client
        session.started = true
        lock.lock()
        if Task.isCancelled {
            lock.unlock()
            session.close()
            throw CancellationError()
        }
        sessions[accountID] = session
        lock.unlock()
        Task { await session.bootstrap() }
    }

    private func requireSession(_ accountID: String) throws -> Session {
        lock.lock()
        defer { lock.unlock() }
        guard let session = sessions[accountID] else { throw NativeTelegramError.notReady }
        return session
    }

    private func readySession(_ accountID: String) throws -> Session {
        let session = try requireSession(accountID)
        guard case .ready = session.snapshotState() else { throw NativeTelegramError.notReady }
        return session
    }

    final class Session: @unchecked Sendable {
        let accountID: String
        let accountDir: URL
        let apiID: Int
        let apiHash: String
        let databaseDirectory: String
        let filesDirectory: String
        let archive: NativeTelegramArchiveWriter
        let webhook: NativeTelegramWebhook
        var client: TDLibClient!
        var pendingPhone: String?
        var loginOnly: Bool
        var started = false
        var lastError: String?
        var loginState: NativeTelegramLoginState = .idle
        private var chatNames: [Int64: String] = [:]
        private var userNames: [Int64: String] = [:]
        private let lock = NSLock()
        private var waiters: [CheckedContinuation<NativeTelegramLoginState, Swift.Error>] = []

        private func withLock<T>(_ body: () -> T) -> T {
            lock.lock()
            defer { lock.unlock() }
            return body()
        }

        init(
            accountID: String,
            accountDir: URL,
            apiID: Int,
            apiHash: String,
            databaseDirectory: String,
            filesDirectory: String,
            archive: NativeTelegramArchiveWriter,
            webhook: NativeTelegramWebhook,
            pendingPhone: String?,
            loginOnly: Bool
        ) {
            self.accountID = accountID
            self.accountDir = accountDir
            self.apiID = apiID
            self.apiHash = apiHash
            self.databaseDirectory = databaseDirectory
            self.filesDirectory = filesDirectory
            self.archive = archive
            self.webhook = webhook
            self.pendingPhone = pendingPhone
            self.loginOnly = loginOnly
        }

        func handle(data: Data, client: TDLibClient) {
            do {
                let update = try client.decoder.decode(Update.self, from: data)
                Task { await self.apply(update) }
            } catch {
                lastError = error.localizedDescription
            }
        }

        func bootstrap() async {
            do {
                let state = try await client.getAuthorizationState()
                await apply(.updateAuthorizationState(UpdateAuthorizationState(authorizationState: state)))
            } catch {
                setState(.error(error.localizedDescription))
            }
        }

        func apply(_ update: Update) async {
            switch update {
            case .updateAuthorizationState(let value):
                await handleAuth(value.authorizationState)
            case .updateNewChat(let value):
                rememberChat(value.chat)
            case .updateChatTitle(let value):
                withLock { chatNames[value.chatId] = value.title }
                try? archive.updateChatName(chatID: String(value.chatId), name: value.title)
            case .updateNewMessage(let value):
                try? await store(value.message, live: true)
            case .updateMessageContent(let value):
                let extracted = NativeTelegramMedia.extract(value.newContent)
                try? archive.updateMessageContent(
                    chatID: String(value.chatId),
                    msgID: String(value.messageId),
                    text: extracted.text,
                    media: extracted.media
                )
            case .updateDeleteMessages(let value):
                if value.isPermanent {
                    try? archive.deleteMessages(
                        chatID: String(value.chatId),
                        msgIDs: value.messageIds.map(String.init)
                    )
                }
            default:
                break
            }
        }

        func handleAuth(_ state: AuthorizationState) async {
            switch state {
            case .authorizationStateWaitTdlibParameters:
                do {
                    _ = try await client.setTdlibParameters(
                        apiHash: apiHash,
                        apiId: apiID,
                        applicationVersion: "1.0",
                        databaseDirectory: databaseDirectory,
                        databaseEncryptionKey: nil,
                        deviceModel: "MuseMacControl",
                        filesDirectory: filesDirectory,
                        systemLanguageCode: "en",
                        systemVersion: ProcessInfo.processInfo.operatingSystemVersionString,
                        useChatInfoDatabase: true,
                        useFileDatabase: true,
                        useMessageDatabase: true,
                        useSecretChats: false,
                        useTestDc: false
                    )
                } catch {
                    setState(.error(describe(error)))
                }
            case .authorizationStateWaitPhoneNumber:
                setState(.waitingPhoneNumber)
                if let phone = pendingPhone, !phone.isEmpty {
                    try? await submitPhone(phone)
                }
            case .authorizationStateWaitCode:
                setState(.waitingCode)
            case .authorizationStateWaitPassword(let info):
                setState(.waitingPassword(hint: info.passwordHint))
            case .authorizationStateReady:
                await finishReady()
            case .authorizationStateClosed:
                setState(.idle)
            case .authorizationStateClosing, .authorizationStateLoggingOut:
                break
            default:
                setState(.error("unsupported Telegram authorization state"))
            }
        }

        func finishReady() async {
            do {
                let me = try await client.getMe()
                let username = me.usernames?.activeUsernames.first
                let display = [me.firstName, me.lastName].filter { !$0.isEmpty }.joined(separator: " ")
                let marker = accountDir.appendingPathComponent("authorized")
                try Data("ok".utf8).write(to: marker, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: marker.path)
                setState(.ready(userId: me.id, username: username, displayName: display.isEmpty ? (username ?? String(me.id)) : display))
                if !loginOnly {
                    await backfill()
                }
            } catch {
                setState(.error(describe(error)))
            }
        }

        func backfill() async {
            _ = try? await client.loadChats(chatList: .chatListMain, limit: 50)
            guard let chats = try? await client.getChats(chatList: .chatListMain, limit: 50) else { return }
            for chatID in chats.chatIds {
                guard let history = try? await client.getChatHistory(
                    chatId: chatID, fromMessageId: 0, limit: 20, offset: 0, onlyLocal: false
                ) else { continue }
                for message in history.messages ?? [] {
                    try? await store(message)
                }
            }
        }

        func store(_ message: Message, live: Bool = false) async throws {
            let chatName = await chatName(message.chatId)
            let sender = await senderInfo(message.senderId)
            let extracted = NativeTelegramMedia.extract(message.content)
            let date = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: TimeInterval(message.date)))
            let thread = NativeTelegramMedia.threadID(message.topicId)
            let inserted = try archive.upsertMessage(
                msgID: String(message.id),
                chatID: String(message.chatId),
                chatName: chatName,
                senderID: sender.id,
                senderName: sender.name,
                outgoing: message.isOutgoing,
                text: extracted.text,
                media: extracted.media,
                date: date,
                threadID: thread
            )
            if !message.isOutgoing, inserted, webhook.isWatched(chatID: String(message.chatId)) {
                webhook.notify([
                    "platform": "telegram",
                    "chat_id": String(message.chatId),
                    "chat_name": chatName as Any,
                    "msg_id": String(message.id),
                    "thread_id": thread as Any,
                    "ts": date,
                    "type": extracted.type,
                ])
            }
            if live, !loginOnly, !message.isOutgoing, inserted {
                let body = extracted.text.trimmingCharacters(in: .whitespacesAndNewlines)
                let text = body.isEmpty ? (extracted.media ?? "") : body
                if !text.isEmpty {
                    MessagingSupervisor.shared.handleIncoming(MessagingIncomingMessage(
                        accountID: accountID,
                        chatID: String(message.chatId),
                        chatName: chatName ?? "",
                        sender: sender.name ?? "",
                        text: text,
                        msgID: String(message.id)
                    ))
                }
            }
        }

        func submitPhone(_ phone: String) async throws {
            pendingPhone = phone
            _ = try await client.setAuthenticationPhoneNumber(phoneNumber: phone, settings: nil)
        }

        func submitCode(_ code: String) async throws {
            _ = try await client.checkAuthenticationCode(code: code.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        func submitPassword(_ password: String) async throws {
            _ = try await client.checkAuthenticationPassword(password: password)
        }

        func logout() async throws {
            _ = try await client.logOut()
        }

        func close() {
            try? client?.close(completion: { _ in })
            setState(.idle)
        }

        func waitUntilLoginProgress(timeout: TimeInterval) async throws -> NativeTelegramLoginState {
            let current = snapshotState()
            switch current {
            case .waitingCode, .waitingPassword, .ready, .error:
                return current
            default:
                break
            }
            return try await withThrowingTaskGroup(of: NativeTelegramLoginState.self) { group in
                group.addTask { try await self.waitForChange() }
                group.addTask {
                    try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                    throw NativeTelegramError.timeout
                }
                let result = try await group.next()!
                group.cancelAll()
                return result
            }
        }

        func resolveChat(_ raw: String) async throws -> Int64 {
            if let id = Int64(raw) {
                _ = try? await client.getChat(chatId: id)
                return id
            }
            let username = raw.hasPrefix("@") ? String(raw.dropFirst()) : raw
            let chat = try await client.searchPublicChat(username: username)
            rememberChat(chat)
            return chat.id
        }

        private func waitForChange() async throws -> NativeTelegramLoginState {
            try await withCheckedThrowingContinuation { continuation in
                let current: NativeTelegramLoginState? = withLock {
                    switch loginState {
                    case .waitingCode, .waitingPassword, .ready, .error:
                        return loginState
                    default:
                        waiters.append(continuation)
                        return nil
                    }
                }
                if let current { continuation.resume(returning: current) }
            }
        }

        func snapshotState() -> NativeTelegramLoginState {
            withLock { loginState }
        }

        private func setState(_ state: NativeTelegramLoginState) {
            let pending = withLock { () -> [CheckedContinuation<NativeTelegramLoginState, Swift.Error>] in
                loginState = state
                let waiters = self.waiters
                self.waiters.removeAll()
                return waiters
            }
            for waiter in pending { waiter.resume(returning: state) }
        }

        private func rememberChat(_ chat: Chat) {
            withLock { chatNames[chat.id] = chat.title }
        }

        private func chatName(_ chatID: Int64) async -> String? {
            if let cached = withLock({ chatNames[chatID] }) { return cached }
            if let chat = try? await client.getChat(chatId: chatID) {
                rememberChat(chat)
                return chat.title
            }
            return nil
        }

        private func senderInfo(_ sender: MessageSender) async -> (id: String?, name: String?) {
            switch sender {
            case .messageSenderUser(let user):
                if let cached = withLock({ userNames[user.userId] }) {
                    return (String(user.userId), cached)
                }
                if let info = try? await client.getUser(userId: user.userId) {
                    let name = [info.firstName, info.lastName].filter { !$0.isEmpty }.joined(separator: " ")
                    let display = name.isEmpty ? (info.usernames?.activeUsernames.first ?? String(user.userId)) : name
                    withLock { userNames[user.userId] = display }
                    try? archive.upsertContact(id: String(user.userId), name: display)
                    return (String(user.userId), display)
                }
                return (String(user.userId), nil)
            case .messageSenderChat(let chat):
                return (String(chat.chatId), await chatName(chat.chatId))
            }
        }

        private func describe(_ error: Swift.Error) -> String {
            if let td = error as? TDLibKit.Error { return td.message }
            return error.localizedDescription
        }
    }
}

enum NativeTelegramMedia {
    static func extract(_ content: MessageContent) -> (text: String, media: String?, type: String) {
        switch content {
        case .messageText(let value):
            return (value.text.text, nil, "text")
        case .messagePhoto(let value):
            return (value.caption.text, "[photo]", "image")
        case .messageVoiceNote(let value):
            return (value.caption.text, "[voice]", "voice")
        case .messageVideo(let value):
            return (value.caption.text, "[video]", "video")
        case .messageVideoNote:
            return ("", "[video]", "video")
        case .messageSticker:
            return ("", "[sticker]", "sticker")
        case .messageDocument(let value):
            let name = value.document.fileName
            let placeholder = name.isEmpty ? "[document]" : "[document: \(name)]"
            return (value.caption.text, placeholder, "document")
        case .messageAudio(let value):
            return (value.caption.text, "[audio]", "audio")
        case .messageAnimation(let value):
            return (value.caption.text, "[animation]", "animation")
        case .messageLocation, .messageLiveLocation:
            return ("", "[location]", "location")
        case .messageContact:
            return ("", "[contact]", "contact")
        default:
            return ("", "[media]", "media")
        }
    }

    static func fileID(_ content: MessageContent) -> Int? {
        switch content {
        case .messagePhoto(let value):
            return value.photo.sizes.max(by: { $0.photo.size < $1.photo.size })?.photo.id
                ?? value.photo.sizes.last?.photo.id
        case .messageVoiceNote(let value):
            return value.voiceNote.voice.id
        case .messageDocument(let value):
            return value.document.document.id
        case .messageVideo(let value):
            return value.video.video.id
        case .messageAudio(let value):
            return value.audio.audio.id
        case .messageAnimation(let value):
            return value.animation.animation.id
        case .messageSticker(let value):
            return value.sticker.sticker.id
        default:
            return nil
        }
    }

    static func threadID(_ topic: MessageTopic?) -> String? {
        switch topic {
        case .messageTopicForum(let forum):
            return String(forum.forumTopicId)
        case .messageTopicThread(let thread):
            return String(thread.messageThreadId)
        default:
            return nil
        }
    }
}
