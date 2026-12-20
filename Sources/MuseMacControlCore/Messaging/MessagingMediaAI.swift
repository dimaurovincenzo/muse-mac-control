import AVFoundation
import Foundation
import ImageIO
import MuseProtocol
import PDFKit
import UniformTypeIdentifiers
import os

public enum MessagingMediaAIError: Error, Equatable, CustomStringConvertible {
    case missingTool(String)
    case missingCredentials
    case invalidArgument(String)
    case pipeline(String)
    case unknownJob

    public var description: String {
        switch self {
        case .missingTool(let name):
            return "\(name) is not installed"
        case .missingCredentials:
            return "Muse credentials are unavailable"
        case .invalidArgument(let message):
            return message
        case .pipeline(let message):
            return message
        case .unknownJob:
            return "unknown job"
        }
    }
}

public struct MessagingMediaJob: Sendable, Equatable {
    public var id: String
    public var status: String
    public var account: String
    public var chatID: String
    public var order: String
    public var done: Int
    public var total: Int
    public var error: String?
    public var results: [[String: String]]
}

/// Native Media AI: PDFKit, AVFoundation, ImageIO, plus an optional ffmpeg fallback.
public final class MessagingMediaAI: @unchecked Sendable {
    public static let shared = MessagingMediaAI()

    public static let transcribeInstruction =
        "Transcribe exactly what is said in this voice message, word for word. Reply only with the transcript."
    public static let describeInstruction =
        "Describe this image in detail: what is visible, people, objects, setting, and any visible text. Reply only with the description."
    public static let pdfSummaryInstruction =
        "Summarize the following document text in 5-8 lines. Include names, figures, dates, and deadlines. Reply only with the summary.\n\n"
    public static let maxVoiceBytes = 2 * 1024 * 1024
    public static let maxImageBytes = 2 * 1024 * 1024
    public static let pdfTextLimit = 12_000

    private let jobs = OSAllocatedUnfairLock(initialState: [String: JobBox]())

    public init() {}

    public static func extractPDFText(path: String) throws -> String {
        try requirePath(path)
        guard let document = PDFDocument(url: URL(fileURLWithPath: path)) else {
            throw MessagingMediaAIError.pipeline("pdf open failed")
        }
        var parts: [String] = []
        for index in 0..<document.pageCount {
            if let page = document.page(at: index)?.string, !page.isEmpty {
                parts.append(page)
            }
        }
        return parts.joined(separator: "\n")
    }

    public static func probeDuration(path: String) throws -> Double {
        try requirePath(path)
        let asset = AVURLAsset(url: URL(fileURLWithPath: path))
        let seconds = asset.duration.seconds
        if seconds.isFinite, seconds > 0 { return seconds }
        if findExecutable("ffprobe") != nil {
            let raw = try runTool(
                ["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", path],
                capture: true
            )
            if let value = Double(raw.trimmingCharacters(in: .whitespacesAndNewlines)), value > 0 {
                return value
            }
        }
        throw MessagingMediaAIError.pipeline("audio duration unavailable")
    }

    public static func convertToWAV(src: String, dst: String) throws {
        try requirePath(src)
        try requirePath(dst)
        do {
            try convertAudio(src: src, dst: dst, sampleRate: 16_000, channels: 1, format: .wav)
        } catch {
            try fallbackFFmpeg(
                ["ffmpeg", "-y", "-v", "error", "-i", src, "-ar", "16000", "-ac", "1", "-c:a", "pcm_s16le", dst],
                original: error
            )
        }
    }

    public static func convertToJPEG(src: String, dst: String, maxDim: Int = 1920) throws {
        try requirePath(src)
        try requirePath(dst)
        guard maxDim > 0 else {
            throw MessagingMediaAIError.invalidArgument("invalid jpeg conversion parameters")
        }
        let url = URL(fileURLWithPath: src) as CFURL
        guard let source = CGImageSourceCreateWithURL(url, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            try fallbackFFmpeg(
                ["ffmpeg", "-y", "-v", "error", "-i", src, "-vf", "scale='min(\(maxDim),iw)':-2", "-q:v", "4", dst],
                original: MessagingMediaAIError.pipeline("image decode failed")
            )
            return
        }
        let width = image.width
        let height = image.height
        let scale = min(1.0, Double(maxDim) / Double(max(width, height)))
        let outW = max(1, Int((Double(width) * scale).rounded()))
        let outH = max(1, Int((Double(height) * scale).rounded()))
        guard let colorSpace = image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: nil,
                width: outW,
                height: outH,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              ) else {
            throw MessagingMediaAIError.pipeline("jpeg context failed")
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: outW, height: outH))
        guard let scaled = ctx.makeImage() else {
            throw MessagingMediaAIError.pipeline("jpeg scale failed")
        }
        let destURL = URL(fileURLWithPath: dst) as CFURL
        guard let dest = CGImageDestinationCreateWithURL(destURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw MessagingMediaAIError.pipeline("jpeg write failed")
        }
        CGImageDestinationAddImage(dest, scaled, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw MessagingMediaAIError.pipeline("jpeg finalize failed")
        }
    }

    public static func convertToOggOpus(src: String, dst: String) throws {
        try requirePath(src)
        try requirePath(dst)
        let data = try Data(contentsOf: URL(fileURLWithPath: src))
        if OggOpusMuxer.looksLikeOggOpus(data) {
            try data.write(to: URL(fileURLWithPath: dst), options: .atomic)
            return
        }
        try fallbackFFmpeg(
            ["ffmpeg", "-y", "-v", "error", "-i", src, "-c:a", "libopus", "-b:a", "32k", dst],
            original: MessagingMediaAIError.pipeline("ogg opus conversion needs an existing Opus stream or optional ffmpeg")
        )
    }

    public func startChatJob(
        account: MessagingAccount,
        chatID: String,
        limit: Int,
        order: String,
        chatSession: LinkSession?
    ) throws -> String {
        guard !chatID.isEmpty else { throw MessagingMediaAIError.invalidArgument("chat_id is required") }
        let lim = clamp(limit, 5, 1, 20)
        let ord = order == "oldest" ? "oldest" : "newest"
        let store = try MessagingSQLiteStore.open(account: account)
        let ids = try store.pendingMedia(chatID: chatID, limit: lim, order: ord)
        let jobID = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12))
        let box = JobBox(
            job: MessagingMediaJob(
                id: jobID, status: "running", account: account.id, chatID: chatID,
                order: ord, done: 0, total: ids.count, error: nil, results: []
            )
        )
        jobs.withLock { $0[jobID] = box }
        Task.detached { [weak self] in
            await self?.runJob(box: box, account: account, chatID: chatID, ids: ids, chatSession: chatSession)
        }
        return jobID
    }

    public func jobStatus(_ jobID: String) throws -> MessagingMediaJob {
        try jobs.withLock { table in
            guard let box = table[jobID] else { throw MessagingMediaAIError.unknownJob }
            return box.job
        }
    }

    public func processOne(
        account: MessagingAccount,
        chatID: String,
        msgID: String,
        chatSession: LinkSession?
    ) async -> [String: String] {
        do {
            let text = try await processMessage(account: account, chatID: chatID, msgID: msgID, chatSession: chatSession)
            return ["msg_id": msgID, "status": "done", "ai_text": text]
        } catch {
            return ["msg_id": msgID, "status": "error", "error": String(describing: error).prefix(500).description]
        }
    }

    public func synthesizeVoice(text: String, chatSession: LinkSession?) async throws -> URL {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw MessagingMediaAIError.invalidArgument("text is required") }
        guard let session = chatSession else { throw MessagingMediaAIError.missingCredentials }
        let spoken = try await session.sendChat(message: trimmed, outputModality: "voice")
        let reply = chatReplyText(spoken.response)
        if reply.isEmpty {
            throw MessagingMediaAIError.pipeline("tts_unavailable: Muse voice output is not available on this session")
        }
        throw MessagingMediaAIError.pipeline("tts_unavailable: Muse voice output is not available on this session")
    }

    private func runJob(
        box: JobBox,
        account: MessagingAccount,
        chatID: String,
        ids: [String],
        chatSession: LinkSession?
    ) async {
        for id in ids {
            let result = await processOne(account: account, chatID: chatID, msgID: id, chatSession: chatSession)
            jobs.withLock { _ in
                box.job.results.append(result)
                box.job.done = box.job.results.count
            }
        }
        jobs.withLock { _ in
            box.job.status = "done"
        }
    }

    private func processMessage(
        account: MessagingAccount,
        chatID: String,
        msgID: String,
        chatSession: LinkSession?
    ) async throws -> String {
        let dir = try MessagingStoreFiles.accountDir(id: account.id)
        var mediaPath: String?
        var kind = "document"
        if account.platform == .whatsapp {
            let store = try MessagingSQLiteStore.open(account: account)
            guard let row = try store.mediaFile(msgID: msgID) else {
                throw MessagingMediaAIError.pipeline("media not found")
            }
            mediaPath = row["path"] as? String
            kind = (row["kind"] as? String) ?? "document"
        } else {
            mediaPath = try NativeTelegramManager.shared.downloadMediaSync(
                account: account, chatID: chatID, msgID: msgID
            )
            let store = try MessagingSQLiteStore.open(account: account)
            if let row = try store.message(chatID: chatID, msgID: msgID), let media = row["media"] as? String {
                kind = kindFromPlaceholder(media) ?? "document"
            }
        }
        guard let mediaPath, FileManager.default.fileExists(atPath: mediaPath) else {
            throw MessagingMediaAIError.pipeline("media file is missing")
        }
        let work = dir.appendingPathComponent("tmp", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        switch kind {
        case "voice", "audio":
            let wav = work.appendingPathComponent("voice-\(UUID().uuidString).wav")
            try Self.convertToWAV(src: mediaPath, dst: wav.path)
            defer { try? FileManager.default.removeItem(at: wav) }
            return try await askMuse(session: chatSession, message: Self.transcribeInstruction, image: nil)
        case "image", "photo":
            let jpeg = work.appendingPathComponent("img-\(UUID().uuidString).jpg")
            try Self.convertToJPEG(src: mediaPath, dst: jpeg.path)
            defer { try? FileManager.default.removeItem(at: jpeg) }
            let data = try Data(contentsOf: jpeg)
            return try await askMuse(session: chatSession, message: Self.describeInstruction, image: (data, "image/jpeg", jpeg.lastPathComponent))
        default:
            if mediaPath.lowercased().hasSuffix(".pdf") {
                let text = try Self.extractPDFText(path: mediaPath)
                let snippet = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.pdfTextLimit))
                if snippet.count >= 20 {
                    return try await askMuse(session: chatSession, message: Self.pdfSummaryInstruction + snippet, image: nil)
                }
            }
            throw MessagingMediaAIError.pipeline("unsupported document")
        }
    }

    private func askMuse(session: LinkSession?, message: String, image: (Data, String, String)?) async throws -> String {
        guard let session else { throw MessagingMediaAIError.missingCredentials }
        let result: ChatSendResult
        if let image {
            result = try await session.sendImage(imageBytes: image.0, mimeType: image.1, message: message, filename: image.2)
        } else {
            result = try await session.sendChat(message: message)
        }
        let text = chatReplyText(result.response)
        guard !text.isEmpty else { throw MessagingMediaAIError.pipeline("empty Muse reply") }
        return text
    }

    private final class JobBox: @unchecked Sendable {
        var job: MessagingMediaJob
        init(job: MessagingMediaJob) { self.job = job }
    }
}

private enum NativeAudioFormat {
    case wav
}

private func convertAudio(src: String, dst: String, sampleRate: Double, channels: AVAudioChannelCount, format: NativeAudioFormat) throws {
    let input = try AVAudioFile(forReading: URL(fileURLWithPath: src))
    let settings: [String: Any]
    switch format {
    case .wav:
        settings = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: Int(channels),
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
    }
    let output = try AVAudioFile(forWriting: URL(fileURLWithPath: dst), settings: settings)
    let outputFormat = output.processingFormat
    guard let converter = AVAudioConverter(from: input.processingFormat, to: outputFormat) else {
        throw MessagingMediaAIError.pipeline("audio converter unavailable")
    }
    let frameCount = AVAudioFrameCount(input.length)
    guard let inBuffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: max(frameCount, 1)) else {
        throw MessagingMediaAIError.pipeline("audio buffer failed")
    }
    try input.read(into: inBuffer)
    let ratio = outputFormat.sampleRate / input.processingFormat.sampleRate
    let outCapacity = AVAudioFrameCount(Double(inBuffer.frameLength) * ratio) + 32
    guard let outBuffer = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: max(outCapacity, 1)) else {
        throw MessagingMediaAIError.pipeline("audio output buffer failed")
    }
    var consumed = false
    var error: NSError?
    let status = converter.convert(to: outBuffer, error: &error) { _, outStatus in
        if consumed {
            outStatus.pointee = .endOfStream
            return nil
        }
        consumed = true
        outStatus.pointee = .haveData
        return inBuffer
    }
    if let error { throw error }
    guard status != .error else {
        throw MessagingMediaAIError.pipeline("audio conversion failed")
    }
    try output.write(from: outBuffer)
}

private func fallbackFFmpeg(_ argv: [String], original: Error) throws {
    guard findExecutable("ffmpeg") != nil else { throw original }
    try runTool(argv)
}

func kindFromPlaceholder(_ media: String) -> String? {
    let key = media.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        .split(separator: ":").first?
        .trimmingCharacters(in: .whitespaces)
        .lowercased() ?? ""
    switch key {
    case "photo": return "image"
    case "voice": return "voice"
    case "document": return "document"
    case "video": return "video"
    case "sticker": return "sticker"
    default: return key.isEmpty ? nil : key
    }
}

func chatReplyText(_ value: JSONValue) -> String {
    if let text = value.string { return text.trimmingCharacters(in: .whitespacesAndNewlines) }
    if let object = value.object {
        for key in ["reply", "text", "message", "content"] {
            if let text = object[key]?.string, !text.isEmpty { return text }
        }
    }
    return ""
}

func requirePath(_ path: String) throws {
    guard !path.isEmpty, !path.contains("\0") else {
        throw MessagingMediaAIError.invalidArgument("path is required")
    }
}

@discardableResult
func runTool(_ argv: [String], capture: Bool = false, timeout: TimeInterval = 120) throws -> String {
    guard let exe = argv.first else { throw MessagingMediaAIError.invalidArgument("empty command") }
    let resolved = findExecutable(exe) ?? exe
    let process = Process()
    process.executableURL = URL(fileURLWithPath: resolved)
    process.arguments = Array(argv.dropFirst())
    let out = Pipe()
    let err = Pipe()
    process.standardOutput = capture ? out : FileHandle.nullDevice
    process.standardError = err
    try process.run()
    let deadline = Date().addingTimeInterval(timeout)
    while process.isRunning, Date() < deadline {
        Thread.sleep(forTimeInterval: 0.05)
    }
    if process.isRunning {
        process.terminate()
        throw MessagingMediaAIError.pipeline("\(exe) timed out")
    }
    let stdout = capture ? String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) : ""
    if process.terminationStatus != 0 {
        let stderr = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        throw MessagingMediaAIError.pipeline("\(exe) failed: \(stderr.suffix(300))")
    }
    return stdout
}
