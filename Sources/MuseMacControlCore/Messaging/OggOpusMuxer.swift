import Foundation

public enum OggOpusMuxerError: Error, Equatable, CustomStringConvertible {
    case emptyPackets
    case invalidPacket

    public var description: String {
        switch self {
        case .emptyPackets:
            return "ogg opus muxer needs at least one packet"
        case .invalidPacket:
            return "ogg opus packet is empty"
        }
    }
}

/// Pure-Swift Ogg container writer for Opus voice notes (RFC 7845).
public enum OggOpusMuxer {
    public static let defaultSampleRate: UInt32 = 48_000
    public static let defaultPreSkip: UInt16 = 312
    public static let granulePerPacket: Int64 = 960

    public static func mux(
        packets: [Data],
        sampleRate: UInt32 = defaultSampleRate,
        channels: UInt8 = 1,
        preSkip: UInt16 = defaultPreSkip,
        serial: UInt32 = 0x4D55_5345
    ) throws -> Data {
        guard !packets.isEmpty else { throw OggOpusMuxerError.emptyPackets }
        for packet in packets where packet.isEmpty {
            throw OggOpusMuxerError.invalidPacket
        }
        var pages: [Data] = []
        var sequence: UInt32 = 0
        pages.append(page(
            packets: [opusHead(sampleRate: sampleRate, channels: channels, preSkip: preSkip)],
            granule: 0,
            serial: serial,
            sequence: sequence,
            headerType: 0x02
        ))
        sequence += 1
        pages.append(page(
            packets: [opusTags()],
            granule: 0,
            serial: serial,
            sequence: sequence,
            headerType: 0x00
        ))
        sequence += 1
        var granule: Int64 = 0
        for (index, packet) in packets.enumerated() {
            granule += granulePerPacket
            let last = index == packets.count - 1
            pages.append(page(
                packets: [packet],
                granule: granule,
                serial: serial,
                sequence: sequence,
                headerType: last ? 0x04 : 0x00
            ))
            sequence += 1
        }
        var out = Data()
        for page in pages { out.append(page) }
        return out
    }

    public static func looksLikeOggOpus(_ data: Data) -> Bool {
        data.count >= 36 && data.starts(with: Data("OggS".utf8)) && data.dropFirst(28).starts(with: Data("OpusHead".utf8))
    }

    static func opusHead(sampleRate: UInt32, channels: UInt8, preSkip: UInt16) -> Data {
        var data = Data("OpusHead".utf8)
        data.append(1)
        data.append(channels)
        data.append(contentsOf: le16(preSkip))
        data.append(contentsOf: le32(sampleRate))
        data.append(contentsOf: le16(0))
        data.append(0)
        return data
    }

    static func opusTags() -> Data {
        let vendor = Data("MuseMacControl".utf8)
        var data = Data("OpusTags".utf8)
        data.append(contentsOf: le32(UInt32(vendor.count)))
        data.append(vendor)
        data.append(contentsOf: le32(0))
        return data
    }

    static func page(
        packets: [Data],
        granule: Int64,
        serial: UInt32,
        sequence: UInt32,
        headerType: UInt8
    ) -> Data {
        var segments: [UInt8] = []
        var body = Data()
        for packet in packets {
            var remaining = packet.count
            var offset = 0
            while remaining >= 255 {
                segments.append(255)
                body.append(packet.subdata(in: offset..<(offset + 255)))
                offset += 255
                remaining -= 255
            }
            segments.append(UInt8(remaining))
            if remaining > 0 {
                body.append(packet.subdata(in: offset..<packet.count))
            }
        }
        var header = Data()
        header.append(contentsOf: Data("OggS".utf8))
        header.append(0)
        header.append(headerType)
        header.append(contentsOf: le64(UInt64(bitPattern: granule)))
        header.append(contentsOf: le32(serial))
        header.append(contentsOf: le32(sequence))
        header.append(contentsOf: [0, 0, 0, 0])
        header.append(UInt8(segments.count))
        header.append(contentsOf: segments)
        var page = header
        page.append(body)
        let crc = oggCRC(page)
        page.replaceSubrange(22..<26, with: le32(crc))
        return page
    }

    static func oggCRC(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0
        for byte in data {
            crc = (crc << 8) ^ crcTable[Int(((crc >> 24) & 0xFF) ^ UInt32(byte))]
        }
        return crc
    }

    private static let crcTable: [UInt32] = {
        (0..<256).map { index in
            var value = UInt32(index) << 24
            for _ in 0..<8 {
                if value & 0x8000_0000 != 0 {
                    value = (value << 1) ^ 0x04C1_1DB7
                } else {
                    value <<= 1
                }
            }
            return value
        }
    }()

    private static func le16(_ value: UInt16) -> [UInt8] {
        [UInt8(value & 0xFF), UInt8(value >> 8)]
    }

    private static func le32(_ value: UInt32) -> [UInt8] {
        [
            UInt8(value & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 24) & 0xFF),
        ]
    }

    private static func le64(_ value: UInt64) -> [UInt8] {
        (0..<8).map { UInt8((value >> (8 * $0)) & 0xFF) }
    }
}
