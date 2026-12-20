import CoreGraphics
import Foundation
import ImageIO
import SQLite3
import Testing
@testable import MuseMacControlCore
import MuseProtocol

@Suite(.serialized)
struct MessagingTests {
    @Test func configPersistsAndIsolatesAccounts() throws {
        let env = try MessagingTestEnv()
        defer { env.cleanup() }

        #expect(MessagingSettings.messagingEnabled == false)
        #expect(MessagingStoreFiles.loadConfig().accounts.isEmpty)

        let wa = MessagingAccount(id: "wa-one", platform: .whatsapp, label: "One")
        let tg = MessagingAccount(id: "tg-two", platform: .telegram, label: "Two", sessionName: "two")
        try MessagingStoreFiles.saveConfig(MessagingConfig(accounts: [wa, tg]), baseDir: env.base)

        let loaded = MessagingStoreFiles.loadConfig(baseDir: env.base)
        #expect(loaded.accounts.count == 2)
        #expect(loaded.accounts[0].id == "wa-one")
        #expect(loaded.accounts[1].sessionName == "two")

        let waDir = try MessagingStoreFiles.accountDir(id: "wa-one", baseDir: env.base)
        let tgDir = try MessagingStoreFiles.accountDir(id: "tg-two", baseDir: env.base)
        #expect(waDir.path != tgDir.path)
        #expect(waDir.lastPathComponent == "wa-one")
        #expect(throws: MessagingConfigError.self) {
            try MessagingStoreFiles.accountDir(id: "../escape", baseDir: env.base)
        }

        try MessagingStoreFiles.saveTelegramCredentials(accountID: "tg-two", apiID: "12345", apiHash: "hash-value")
        let creds = MessagingStoreFiles.telegramCredentials(accountID: "tg-two")
        #expect(creds?.id == "12345")
        #expect(creds?.hash == "hash-value")
        let accountsJSON = try String(contentsOf: MessagingStoreFiles.accountsURL(baseDir: env.base), encoding: .utf8)
        #expect(!accountsJSON.contains("12345"))
        #expect(!accountsJSON.contains("hash-value"))
    }

    @Test func sqliteStoreReadsWhatsAppAndTelegramSchemas() throws {
        let env = try MessagingTestEnv()
        defer { env.cleanup() }

        let waDir = env.base.appendingPathComponent("wa-one", isDirectory: true)
        let tgDir = env.base.appendingPathComponent("tg-two", isDirectory: true)
        try FileManager.default.createDirectory(at: waDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: tgDir, withIntermediateDirectories: true)
        try seedWhatsAppDB(waDir.appendingPathComponent("messages.db"))
        try seedTelegramDB(tgDir.appendingPathComponent("messages.db"))

        let wa = try MessagingSQLiteStore(path: waDir.appendingPathComponent("messages.db").path, platform: .whatsapp)
        let chats = try wa.listChats(limit: 10)
        #expect(chats.contains { ($0["chat_id"] as? String) == "111@s.whatsapp.net" })
        let messages = try wa.getMessages(chatID: "111@s.whatsapp.net", limit: 10)
        #expect(messages.count == 2)
        #expect((messages.first?["text"] as? String) == "later hello")
        let hits = try wa.searchMessages(query: "hello", limit: 10)
        #expect(hits.count == 2)
        let resolved = try wa.resolveContact(query: "Ada", phone: nil)
        let candidates = resolved["candidates"] as? [[String: Any]] ?? []
        #expect(candidates.contains { ($0["chat_id"] as? String) == "111@s.whatsapp.net" })
        let phone = try wa.resolveContact(query: nil, phone: "+15551234567")
        #expect(phone["chat_id"] as? String == "15551234567@s.whatsapp.net")
        #expect(phone["known"] as? Bool == false)

        let tg = try MessagingSQLiteStore(path: tgDir.appendingPathComponent("messages.db").path, platform: .telegram)
        let tgChats = try tg.listChats(limit: 10, query: "Ops")
        #expect(tgChats.count == 1)
        let tgMessages = try tg.getMessages(chatID: "42", limit: 10, threadID: 7)
        #expect(tgMessages.count == 1)
        #expect((tgMessages.first?["text"] as? String) == "topic note")
        let tgHits = try tg.searchMessages(query: "topic", limit: 5)
        #expect(tgHits.count == 1)
        let tgResolved = try tg.resolveContact(query: "Ops", phone: nil)
        let tgCandidates = tgResolved["candidates"] as? [[String: Any]] ?? []
        #expect(tgCandidates.count == 1)
    }

    @Test func autonomyOpenStatusCloseAndExpiry() throws {
        let env = try MessagingTestEnv()
        defer { env.cleanup() }
        try MessagingStoreFiles.saveConfig(
            MessagingConfig(accounts: [MessagingAccount(id: "wa-one", platform: .whatsapp)]),
            baseDir: env.base
        )

        let opened = try MessagingAutonomy.open(account: "wa-one", minutes: 15, now: Date(), baseDir: env.base)
        #expect(opened.account == "wa-one")
        #expect(MessagingAutonomy.status(baseDir: env.base).active == true)
        #expect(MessagingStoreFiles.autonomyActive(account: "wa-one", baseDir: env.base) != nil)
        #expect(MessagingStoreFiles.autonomyActive(account: "other", baseDir: env.base) == nil)

        let expired = try MessagingAutonomy.open(
            account: "wa-one",
            minutes: 1,
            now: Date().addingTimeInterval(-120),
            baseDir: env.base
        )
        #expect(expired.minutes == 1)
        #expect(MessagingAutonomy.status(now: Date(), baseDir: env.base).active == false)

        MessagingAutonomy.close(baseDir: env.base)
        #expect(MessagingAutonomy.status(baseDir: env.base).window == nil)
        #expect(MessagingAutonomy.status(baseDir: env.base).active == false)
    }

    @Test func messagingCommandsAreDisabledByDefaultAndGuarded() throws {
        let env = try MessagingTestEnv()
        defer { env.cleanup() }

        let names = [
            "msg.accounts", "msg.chats", "msg.messages", "msg.search", "msg.resolve_contact",
            "msg.send", "msg.send_media", "msg.send_voice", "msg.edit", "msg.delete",
            "msg.get_media", "msg.process_media", "msg.media_job_status", "msg.autonomy",
        ]
        let specs = CommandRegistry.specs()
        #expect(CommandRegistry.capabilityCount == 37)
        for name in names {
            let spec = try #require(specs[name]?.object)
            try assertPrimitiveSchema(spec["required"])
            try assertPrimitiveSchema(spec["optional"])
            let disabled = CommandRegistry.run(command: name, params: [:], timeoutMS: nil)
            #expect(disabled.ok == false)
            #expect(disabled.error == MessagingSettings.disabledError)
        }

        MessagingSettings.messagingEnabled = true
        try MessagingStoreFiles.saveConfig(
            MessagingConfig(accounts: [MessagingAccount(id: "wa-one", platform: .whatsapp)]),
            baseDir: env.base
        )
        let listed = CommandRegistry.run(command: "msg.accounts", params: [:], timeoutMS: nil)
        #expect(listed.ok)
        #expect(listed.payload["accounts"] != nil)

        let blocked = KillSwitch.shared.whileActive {
            CommandRegistry.run(command: "msg.accounts", params: [:], timeoutMS: nil)
        }
        #expect(blocked.ok == false)
        #expect(blocked.error == killSwitchError)

        MessagingSupervisor.shared.stopAll()
        #expect(MessagingSupervisor.shared.snapshots().isEmpty)
    }

    @Test func accountIDSlugGenerationIsUniqueAndValid() throws {
        #expect(MessagingAccountIDs.makeID(platform: .whatsapp, label: "WhatsApp Personale", existingIDs: []) == "wa-personale")
        #expect(MessagingAccountIDs.makeID(platform: .whatsapp, label: "WhatsApp", existingIDs: []) == "wa-1")
        #expect(MessagingAccountIDs.makeID(platform: .whatsapp, label: "WhatsApp", existingIDs: ["wa-1"]) == "wa-2")
        #expect(MessagingAccountIDs.makeID(platform: .whatsapp, label: "WhatsApp 2", existingIDs: ["wa-1"]) == "wa-2")
        #expect(MessagingAccountIDs.makeID(platform: .telegram, label: "Telegram", existingIDs: []) == "tg-1")
        #expect(MessagingAccountIDs.makeID(platform: .telegram, label: "Telegram", existingIDs: ["tg-1"]) == "tg-2")
        #expect(MessagingAccountIDs.makeID(platform: .whatsapp, label: "WhatsApp Personale", existingIDs: ["wa-personale"]) == "wa-personale-2")
        #expect(MessagingAccountIDs.defaultLabel(platform: .whatsapp, existing: [], platformName: "WhatsApp") == "WhatsApp")
        #expect(MessagingAccountIDs.defaultLabel(
            platform: .whatsapp,
            existing: [MessagingAccount(id: "wa-1", platform: .whatsapp, label: "WhatsApp")],
            platformName: "WhatsApp"
        ) == "WhatsApp 2")
        for id in ["wa-personale", "wa-1", "wa-2", "tg-1", "wa-personale-2"] {
            try MessagingStoreFiles.validateAccountID(id)
        }
    }

    @Test func nativeRuntimeHealthAndWhatsAppPairParsing() throws {
        let env = try MessagingTestEnv()
        defer { env.cleanup() }

        let health = MessagingRuntimeSupport.health()
        #expect(health.telegramEngineReady)
        #expect(health.mediaEngineReady)
        #expect(MessagingRuntimeSupport.parseWhatsAppPairingCode(#"{"type":"pair_code","code":"ABCD-1234"}"#) == "ABCD-1234")
        #expect(MessagingRuntimeSupport.parseWhatsAppPairEvent(#"{"type":"qr","code":"qr-payload"}"#)?["code"] == "qr-payload")
        #expect(MessagingSettings.messagingEnabled == false)
    }

    @Test func oldAccountJSONDecodesWithoutRoutingFields() throws {
        let json = """
        {"accounts":[{"id":"wa-one","platform":"whatsapp","label":"One","enabled":true}]}
        """
        let decoded = try JSONDecoder().decode(MessagingConfig.self, from: Data(json.utf8))
        #expect(decoded.accounts.count == 1)
        #expect(decoded.accounts[0].id == "wa-one")
        #expect(decoded.accounts[0].museForwardingEnabled == false)
        #expect(decoded.accounts[0].museRoutingMode == .mainChat)
        #expect(decoded.accounts[0].museSubchatSlug == nil)
    }

    @Test func museChatRouterBuildsSafeDeterministicSessionIDs() throws {
        let main = MessagingAccount(id: "wa-1", platform: .whatsapp, museRoutingMode: .mainChat)
        #expect(MuseChatRouter.sessionID(for: main, chatID: "chat-a", contactName: "Ada") == nil)

        let accountDefault = MessagingAccount(id: "wa-1", platform: .whatsapp, museRoutingMode: .accountSubchat)
        #expect(MuseChatRouter.sessionID(for: accountDefault, chatID: "chat-a", contactName: "Ada") == "msg-wa-1")

        let accountCustom = MessagingAccount(
            id: "wa-1",
            platform: .whatsapp,
            museRoutingMode: .accountSubchat,
            museSubchatSlug: "Work Desk"
        )
        #expect(MuseChatRouter.sessionID(for: accountCustom, chatID: "chat-a", contactName: "Ada") == "work-desk")

        let contact = MessagingAccount(id: "wa-1", platform: .whatsapp, museRoutingMode: .contactSubchat)
        let first = MuseChatRouter.sessionID(for: contact, chatID: "chat-a", contactName: "Ada")
        let again = MuseChatRouter.sessionID(for: contact, chatID: "chat-a", contactName: "Ada")
        #expect(first == again)
        #expect(first?.contains("..") == false)
        #expect(first?.contains("/") == false)
        #expect((first?.count ?? 99) <= 64)

        let traversal = MuseChatRouter.sessionID(for: contact, chatID: "../escape", contactName: "../../etc")
        #expect(traversal?.contains("..") == false)
        #expect(traversal?.contains("/") == false)
        #expect((traversal?.count ?? 99) <= 64)

        let emojiA = MuseChatRouter.sessionID(for: contact, chatID: "chat-emoji-a", contactName: "Ada 🎉")
        let emojiB = MuseChatRouter.sessionID(for: contact, chatID: "chat-emoji-b", contactName: "Ada 🎉")
        #expect(emojiA != nil)
        #expect(emojiA != emojiB)
        #expect(emojiA?.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || $0 == "-" } == true)
        #expect((emojiA?.count ?? 99) <= 64)

        let sameNameA = MuseChatRouter.sessionID(for: contact, chatID: "chat-1", contactName: "Sam")
        let sameNameB = MuseChatRouter.sessionID(for: contact, chatID: "chat-2", contactName: "Sam")
        #expect(sameNameA != sameNameB)

        let longName = String(repeating: "ContactName", count: 20)
        let longID = MuseChatRouter.sessionID(for: contact, chatID: "chat-long", contactName: longName)
        #expect((longID?.count ?? 99) <= 64)
        #expect(longID?.contains("/") == false)
    }

    @Test func everyLocalizationKeyIsNonEmptyInEnglishAndItalian() {
        let english = AppLocalization.catalog(for: .english)
        let italian = AppLocalization.catalog(for: .italian)
        #expect(english.count == LocalizationKey.allCases.count)
        #expect(italian.count == LocalizationKey.allCases.count)
        for key in LocalizationKey.allCases {
            #expect(!(english[key] ?? "").isEmpty)
            #expect(!(italian[key] ?? "").isEmpty)
        }
    }

    @Test func nativeTelegramArchiveWriterMatchesSQLiteReader() throws {
        let env = try MessagingTestEnv()
        defer { env.cleanup() }
        let dir = env.base.appendingPathComponent("tg-native", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let db = dir.appendingPathComponent("messages.db")
        let writer = try NativeTelegramArchiveWriter(path: db.path)
        let inserted = try writer.upsertMessage(
            msgID: "9", chatID: "42", chatName: "Ops", senderID: "7", senderName: "Bea",
            outgoing: false, text: "topic note", media: nil, date: "2026-01-02T10:00:00Z", threadID: "7"
        )
        #expect(inserted)
        let again = try writer.upsertMessage(
            msgID: "9", chatID: "42", chatName: "Ops", senderID: "7", senderName: "Bea",
            outgoing: false, text: "topic note edited", media: nil, date: "2026-01-02T10:00:00Z", threadID: "7"
        )
        #expect(!again)
        try writer.upsertContact(id: "7", name: "Bea")
        let store = try MessagingSQLiteStore(path: db.path, platform: .telegram)
        let messages = try store.getMessages(chatID: "42", limit: 10, threadID: 7)
        #expect(messages.count == 1)
        #expect((messages.first?["text"] as? String) == "topic note edited")
    }

    @Test func oggOpusMuxerWritesCRCPagesAndHeaders() throws {
        let packet = Data([0xF8, 0xFF, 0xFE])
        let ogg = try OggOpusMuxer.mux(packets: [packet], serial: 0x4D55_5345)
        #expect(ogg.starts(with: Data("OggS".utf8)))
        #expect(OggOpusMuxer.looksLikeOggOpus(ogg))
        #expect(ogg.dropFirst(28).starts(with: Data("OpusHead".utf8)))
        #expect(ogg.range(of: Data("OpusTags".utf8)) != nil)
        #expect(throws: OggOpusMuxerError.self) {
            _ = try OggOpusMuxer.mux(packets: [])
        }

        var offset = 0
        var pages = 0
        while offset + 27 <= ogg.count {
            #expect(ogg[offset..<(offset + 4)] == Data("OggS".utf8))
            let stored = UInt32(ogg[offset + 22])
                | UInt32(ogg[offset + 23]) << 8
                | UInt32(ogg[offset + 24]) << 16
                | UInt32(ogg[offset + 25]) << 24
            let segments = Int(ogg[offset + 26])
            var body = 0
            for i in 0..<segments {
                body += Int(ogg[offset + 27 + i])
            }
            let pageLen = 27 + segments + body
            var page = ogg.subdata(in: offset..<(offset + pageLen))
            page.replaceSubrange(22..<26, with: Data([0, 0, 0, 0]))
            #expect(OggOpusMuxer.oggCRC(page) == stored)
            offset += pageLen
            pages += 1
        }
        #expect(pages == 3)
        #expect(offset == ogg.count)
    }

    @Test func mediaAIValidatesPipelinesAndTracksJobs() async throws {
        let env = try MessagingTestEnv()
        defer { env.cleanup() }

        let pdfURL = env.base.appendingPathComponent("doc.pdf")
        try writeMinimalPDF(pdfURL, text: "Hello PDF text from native extractor")
        let pdfText = try MessagingMediaAI.extractPDFText(path: pdfURL.path)
        #expect(pdfText.contains("Hello PDF text"))
        #expect(throws: MessagingMediaAIError.self) {
            _ = try MessagingMediaAI.extractPDFText(path: "")
        }

        let wavIn = env.base.appendingPathComponent("tone.wav")
        let wavOut = env.base.appendingPathComponent("tone-16k.wav")
        try writeSilentWAV(wavIn, sampleRate: 8_000, samples: 800)
        try MessagingMediaAI.convertToWAV(src: wavIn.path, dst: wavOut.path)
        #expect(FileManager.default.fileExists(atPath: wavOut.path))
        let duration = try MessagingMediaAI.probeDuration(path: wavIn.path)
        #expect(duration > 0)

        let jpegIn = env.base.appendingPathComponent("in.jpg")
        let jpegOut = env.base.appendingPathComponent("out.jpg")
        try writeTinyJPEG(jpegIn)
        try MessagingMediaAI.convertToJPEG(src: jpegIn.path, dst: jpegOut.path, maxDim: 16)
        #expect(FileManager.default.fileExists(atPath: jpegOut.path))

        try MessagingStoreFiles.saveConfig(
            MessagingConfig(accounts: [MessagingAccount(id: "wa-one", platform: .whatsapp)]),
            baseDir: env.base
        )
        let waDir = env.base.appendingPathComponent("wa-one", isDirectory: true)
        try FileManager.default.createDirectory(at: waDir, withIntermediateDirectories: true)
        try seedWhatsAppDB(waDir.appendingPathComponent("messages.db"))
        MessagingSettings.messagingEnabled = true

        let account = try MessagingStoreFiles.account(id: "wa-one", baseDir: env.base)
        let jobID = try MessagingMediaAI.shared.startChatJob(
            account: account,
            chatID: "111@s.whatsapp.net",
            limit: 5,
            order: "newest",
            chatSession: nil
        )
        var job = try MessagingMediaAI.shared.jobStatus(jobID)
        let deadline = Date().addingTimeInterval(10)
        while job.status == "running", Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
            job = try MessagingMediaAI.shared.jobStatus(jobID)
        }
        #expect(job.status == "done")
        #expect(job.total >= 0)
        #expect(throws: MessagingMediaAIError.self) {
            _ = try MessagingMediaAI.shared.jobStatus("missing-job")
        }

        let status = CommandRegistry.run(command: "msg.media_job_status", params: ["job_id": .string(jobID)], timeoutMS: nil)
        #expect(status.ok)
        #expect(status.payload["job_id"]?.string == jobID)
    }
}

private struct MessagingTestEnv {
    let base: URL
    let suite: String
    let defaults: UserDefaults

    init() throws {
        suite = "messaging-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        base = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        MessagingSettings.resetForTests(defaults: defaults, baseDir: base)
        MessagingSupervisor.shared.stopAll()
        MessagingAutonomy.close(baseDir: base)
    }

    func cleanup() {
        MessagingSupervisor.shared.stopAll()
        MessagingSettings.messagingEnabled = false
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: base)
        MessagingSettings.defaults = .standard
        MessagingSettings.baseDirOverride = nil
        MessagingSettings.resetRuntimeOverrides()
        MessagingSettings.credentialBackend = KeychainCredentialBackend()
    }
}

private func assertPrimitiveSchema(_ value: JSONValue?) throws {
    guard let object = value?.object else { return }
    let allowed: Set<String> = ["string", "integer", "boolean", "number", "object", "array"]
    for (_, field) in object {
        let type = field.object?["type"]?.string ?? ""
        #expect(allowed.contains(type))
        #expect(type != "any")
    }
}

private func seedWhatsAppDB(_ url: URL) throws {
    try execSQL(url, """
        PRAGMA journal_mode=WAL;
        CREATE TABLE messages(
          id INTEGER PRIMARY KEY, msg_id TEXT NOT NULL, chat_id TEXT NOT NULL, chat_name TEXT,
          sender_id TEXT, sender_name TEXT, outgoing INTEGER NOT NULL DEFAULT 0,
          text TEXT, media TEXT, date TEXT NOT NULL, reviewed INTEGER NOT NULL DEFAULT 0,
          UNIQUE(chat_id, msg_id));
        CREATE TABLE contacts(jid TEXT PRIMARY KEY, name TEXT);
        CREATE TABLE chat_list(jid TEXT PRIMARY KEY, name TEXT, is_group INTEGER NOT NULL DEFAULT 0,
          archived INTEGER, pinned INTEGER, mute_end INTEGER, unread INTEGER, last_ts INTEGER, participants INTEGER,
          sources TEXT, updated TEXT NOT NULL);
        CREATE TABLE address_book(jid TEXT PRIMARY KEY, name TEXT, notify TEXT, phone TEXT, lid TEXT,
          sources TEXT, updated TEXT NOT NULL);
        CREATE TABLE media_files(chat_id TEXT NOT NULL, msg_id TEXT NOT NULL, kind TEXT, mime TEXT,
          seconds INTEGER, size INTEGER, path TEXT, status TEXT NOT NULL, error TEXT, updated TEXT NOT NULL,
          PRIMARY KEY(chat_id, msg_id));
        INSERT INTO chat_list(jid,name,is_group,last_ts,unread,participants,updated)
          VALUES('111@s.whatsapp.net','Ada',0,100,1,NULL,'2026-01-01T00:00:00Z');
        INSERT INTO contacts(jid,name) VALUES('111@s.whatsapp.net','Ada');
        INSERT INTO messages(msg_id,chat_id,chat_name,sender_id,sender_name,outgoing,text,media,date,reviewed)
          VALUES('m1','111@s.whatsapp.net','Ada','111@s.whatsapp.net','Ada',0,'hello there',NULL,'2026-01-01T10:00:00Z',0);
        INSERT INTO messages(msg_id,chat_id,chat_name,sender_id,sender_name,outgoing,text,media,date,reviewed)
          VALUES('m2','111@s.whatsapp.net','Ada','111@s.whatsapp.net','Ada',0,'later hello',NULL,'2026-01-01T11:00:00Z',0);
        """)
}

private func seedTelegramDB(_ url: URL) throws {
    try execSQL(url, """
        PRAGMA journal_mode=WAL;
        CREATE TABLE messages(
          id INTEGER PRIMARY KEY, msg_id TEXT NOT NULL, chat_id TEXT NOT NULL, chat_name TEXT,
          sender_id TEXT, sender_name TEXT, outgoing INTEGER NOT NULL DEFAULT 0,
          text TEXT, media TEXT, date TEXT NOT NULL, reviewed INTEGER NOT NULL DEFAULT 0, thread_id TEXT,
          UNIQUE(chat_id, msg_id));
        INSERT INTO messages(msg_id,chat_id,chat_name,sender_id,sender_name,outgoing,text,media,date,reviewed,thread_id)
          VALUES('9','42','Ops','7','Bea',0,'topic note',NULL,'2026-01-02T10:00:00Z',0,'7');
        INSERT INTO messages(msg_id,chat_id,chat_name,sender_id,sender_name,outgoing,text,media,date,reviewed,thread_id)
          VALUES('8','42','Ops','7','Bea',0,'general note',NULL,'2026-01-02T09:00:00Z',0,'1');
        """)
}

private func writeMinimalPDF(_ url: URL, text: String) throws {
    let escaped = text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "(", with: "\\(").replacingOccurrences(of: ")", with: "\\)")
    let stream = "BT /F1 12 Tf 20 100 Td (\(escaped)) Tj ET"
    let objects = [
        "1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj\n",
        "2 0 obj << /Type /Pages /Kids [3 0 R] /Count 1 >> endobj\n",
        "3 0 obj << /Type /Page /Parent 2 0 R /MediaBox [0 0 300 200] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >> endobj\n",
        "4 0 obj << /Length \(stream.utf8.count) >> stream\n\(stream)\nendstream endobj\n",
        "5 0 obj << /Type /Font /Subtype /Type1 /BaseFont /Helvetica >> endobj\n",
    ]
    var body = "%PDF-1.1\n"
    var offsets = [0]
    for object in objects {
        offsets.append(body.utf8.count)
        body += object
    }
    let xref = body.utf8.count
    body += "xref\n0 6\n0000000000 65535 f \n"
    for offset in offsets.dropFirst() {
        body += String(format: "%010d 00000 n \n", offset)
    }
    body += "trailer << /Size 6 /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
    try body.write(to: url, atomically: true, encoding: .utf8)
}

private func writeSilentWAV(_ url: URL, sampleRate: Int, samples: Int) throws {
    var data = Data()
    func append(_ string: String) { data.append(contentsOf: string.utf8) }
    func append32(_ value: UInt32) {
        var le = value.littleEndian
        data.append(Data(bytes: &le, count: 4))
    }
    func append16(_ value: UInt16) {
        var le = value.littleEndian
        data.append(Data(bytes: &le, count: 2))
    }
    let dataSize = UInt32(samples * 2)
    append("RIFF")
    append32(36 + dataSize)
    append("WAVE")
    append("fmt ")
    append32(16)
    append16(1)
    append16(1)
    append32(UInt32(sampleRate))
    append32(UInt32(sampleRate * 2))
    append16(2)
    append16(16)
    append("data")
    append32(dataSize)
    data.append(Data(count: Int(dataSize)))
    try data.write(to: url)
}

private func writeTinyJPEG(_ url: URL) throws {
    let width = 32
    let height = 32
    guard let ctx = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    ) else {
        throw MessagingMediaAIError.pipeline("jpeg fixture failed")
    }
    ctx.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    guard let filled = ctx.makeImage() else {
        throw MessagingMediaAIError.pipeline("jpeg fixture failed")
    }
    let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, filled, nil)
    guard CGImageDestinationFinalize(dest) else {
        throw MessagingMediaAIError.pipeline("jpeg fixture write failed")
    }
}

private func execSQL(_ url: URL, _ sql: String) throws {
    var db: OpaquePointer?
    guard sqlite3_open(url.path, &db) == SQLITE_OK, let db else {
        throw MessagingSQLiteError.openFailed("test db")
    }
    defer { sqlite3_close(db) }
    var err: UnsafeMutablePointer<CChar>?
    let rc = sqlite3_exec(db, sql, nil, nil, &err)
    if rc != SQLITE_OK {
        let message = err.map { String(cString: $0) } ?? "exec failed"
        sqlite3_free(err)
        throw MessagingSQLiteError.queryFailed(message)
    }
}
