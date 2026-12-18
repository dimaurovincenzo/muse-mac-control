import Foundation

public enum FramingError: Error, Equatable {
    case payloadTooLarge(bytes: Int, chunks: Int)
    case invalidTotalChunks(UInt32)
    case chunkIndexOutOfRange(UInt32, total: UInt32)
    case chunkPayloadTooLarge(Int)
    case tooManyPendingAssemblies
    case inconsistentTotalChunks(expected: UInt32, got: UInt32)
    case duplicateChunk(UInt32)
    case assemblyByteBudgetExceeded
    case poisoned
}

func checkedAssemblyTotal(current: Int, adding: Int) throws -> Int {
    let (total, overflow) = current.addingReportingOverflow(adding)
    if overflow || total > MuseLimits.maxAssemblyBytes {
        throw FramingError.assemblyByteBudgetExceeded
    }
    return total
}

public func noiseChunkCount(payloadBytes: Int) throws -> Int {
    let total = payloadBytes == 0 ? 1 : (payloadBytes + MuseLimits.maxChunkPayload - 1) / MuseLimits.maxChunkPayload
    if total > MuseLimits.maxTotalChunks {
        throw FramingError.payloadTooLarge(bytes: payloadBytes, chunks: total)
    }
    return total
}

public func encodeNoiseFrames(_ data: Data, chunkID: Int64? = nil) throws -> [Data] {
    let selected = chunkID ?? Int64(bitPattern: UInt64.random(in: UInt64.min...UInt64.max))
    let total = try noiseChunkCount(payloadBytes: data.count)
    if data.isEmpty {
        return [
            try encodeNoiseFrame(
                NoiseTransportFrame(chunkID: selected, chunkIndex: 0, totalChunks: 1, payload: Data())
            ),
        ]
    }
    var frames: [Data] = []
    frames.reserveCapacity(total)
    for index in 0..<total {
        let start = index * MuseLimits.maxChunkPayload
        let end = min(start + MuseLimits.maxChunkPayload, data.count)
        frames.append(
            try encodeNoiseFrame(
                NoiseTransportFrame(
                    chunkID: selected,
                    chunkIndex: UInt32(index),
                    totalChunks: UInt32(total),
                    payload: data.subdata(in: start..<end)
                )
            )
        )
    }
    return frames
}

private struct Assembly {
    var chunks: [UInt32: Data] = [:]
    var total: UInt32
    var totalBytes = 0
    var createdAt: Date
}

public final class NoiseFrameDecoder: @unchecked Sendable {
    private var pending: [Int64: Assembly] = [:]
    private var poisoned = false
    private let now: @Sendable () -> Date

    public init(now: @escaping @Sendable () -> Date = { Date() }) {
        self.now = now
    }

    public func decode(_ frameBytes: Data) throws -> Data? {
        if poisoned { throw FramingError.poisoned }
        do {
            return try decodeLive(frameBytes)
        } catch {
            poisoned = true
            throw error
        }
    }

    private func decodeLive(_ frameBytes: Data) throws -> Data? {
        let frame = try decodeNoiseFrame(frameBytes)
        guard frame.totalChunks >= 1, frame.totalChunks <= UInt32(MuseLimits.maxTotalChunks) else {
            throw FramingError.invalidTotalChunks(frame.totalChunks)
        }
        guard frame.chunkIndex < frame.totalChunks else {
            throw FramingError.chunkIndexOutOfRange(frame.chunkIndex, total: frame.totalChunks)
        }
        guard frame.payload.count <= MuseLimits.maxChunkPayload else {
            throw FramingError.chunkPayloadTooLarge(frame.payload.count)
        }

        evictExpired()
        if pending[frame.chunkID] == nil {
            if pending.count >= MuseLimits.maxPendingAssemblies {
                throw FramingError.tooManyPendingAssemblies
            }
            let stamp = now()
            pending[frame.chunkID] = Assembly(total: frame.totalChunks, createdAt: stamp)
        }
        guard var assembly = pending[frame.chunkID] else {
            throw FramingError.poisoned
        }
        guard assembly.total == frame.totalChunks else {
            pending[frame.chunkID] = nil
            throw FramingError.inconsistentTotalChunks(expected: assembly.total, got: frame.totalChunks)
        }
        if assembly.chunks[frame.chunkIndex] != nil {
            pending[frame.chunkID] = nil
            throw FramingError.duplicateChunk(frame.chunkIndex)
        }
        assembly.totalBytes = try checkedAssemblyTotal(current: assembly.totalBytes, adding: frame.payload.count)
        assembly.chunks[frame.chunkIndex] = frame.payload
        if assembly.chunks.count < Int(assembly.total) {
            pending[frame.chunkID] = assembly
            return nil
        }
        pending[frame.chunkID] = nil
        if assembly.total == 1 { return assembly.chunks[0] ?? Data() }
        var joined = Data()
        for index in 0..<assembly.total {
            guard let chunk = assembly.chunks[index] else { throw FramingError.chunkIndexOutOfRange(index, total: assembly.total) }
            joined.append(chunk)
        }
        return joined
    }

    private func evictExpired() {
        let stamp = now()
        let expired = pending.filter { stamp.timeIntervalSince($0.value.createdAt) > MuseLimits.assemblyTTL }.map(\.key)
        for id in expired { pending[id] = nil }
    }
}
