import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum ImageFormat: String, Sendable, Equatable {
    case jpeg
    case png
    case webp

    public var mimeType: String {
        switch self {
        case .jpeg: "image/jpeg"
        case .png: "image/png"
        case .webp: "image/webp"
        }
    }

    public static func parse(_ name: String) -> ImageFormat? {
        switch name.lowercased() {
        case "jpeg", "jpg":
            return .jpeg
        case "png":
            return .png
        case "webp":
            return .webp
        default:
            return nil
        }
    }

    var utType: UTType {
        switch self {
        case .jpeg: .jpeg
        case .png: .png
        case .webp: .webP
        }
    }
}

public struct EncodedImage: Sendable, Equatable {
    public var data: Data
    public var mimeType: String
    public var width: Int
    public var height: Int

    public init(data: Data, mimeType: String, width: Int, height: Int) {
        self.data = data
        self.mimeType = mimeType
        self.width = width
        self.height = height
    }
}

public enum ImageEncodeError: Error, Equatable, Sendable {
    case unsupportedFormat(String)
    case encodeFailed
}

/// Shrinks a bitmap until the encoded bytes fit the outbound image budget.
public enum ImageBudgetEncoder {
    /// 170 KiB. Keeps base64 plus the JSON result under the 256 KiB link-control cap.
    public static let maxBinaryBytes = 174_080

    public static func supports(_ format: ImageFormat) -> Bool {
        switch format {
        case .jpeg, .png:
            return true
        case .webp:
            return webpSupported
        }
    }

    public static func encode(
        image: CGImage,
        format: ImageFormat,
        quality: Double,
        maxPixelWidth: Int?,
        maxPixelHeight: Int?,
        byteBudget: Int = maxBinaryBytes
    ) throws -> EncodedImage {
        if format == .webp, !webpSupported {
            throw ImageEncodeError.unsupportedFormat("webp")
        }
        guard image.width > 0, image.height > 0 else {
            throw ImageEncodeError.encodeFailed
        }
        let fittedSize = fittedPixelSize(
            width: image.width,
            height: image.height,
            maxWidth: maxPixelWidth,
            maxHeight: maxPixelHeight
        )
        let fitted: CGImage
        if fittedSize.width == image.width, fittedSize.height == image.height {
            fitted = image
        } else if let scaled = resize(image, width: fittedSize.width, height: fittedSize.height) {
            fitted = scaled
        } else {
            throw ImageEncodeError.encodeFailed
        }

        let lossy = format != .png
        let start = min(1, max(0.05, quality))
        var current = fitted
        // ponytail: quality ladder, then uniform downscale. A content-aware quantizer would be the upgrade.
        for _ in 0..<14 {
            let ladder = lossy ? qualityLadder(start: start) : [1.0]
            var encodedAtSize: Data?
            for step in ladder {
                guard let data = encodeOnce(current, format: format, quality: step) else {
                    if format == .webp {
                        throw ImageEncodeError.unsupportedFormat("webp")
                    }
                    throw ImageEncodeError.encodeFailed
                }
                encodedAtSize = data
                if data.count <= byteBudget {
                    return EncodedImage(
                        data: data,
                        mimeType: format.mimeType,
                        width: current.width,
                        height: current.height
                    )
                }
            }
            guard let data = encodedAtSize, data.count > byteBudget else {
                throw ImageEncodeError.encodeFailed
            }
            let ratio = Double(byteBudget) / Double(data.count)
            let factor = min(0.85, max(0.3, sqrt(ratio) * 0.9))
            let nextW = max(1, Int((Double(current.width) * factor).rounded(.down)))
            let nextH = max(1, Int((Double(current.height) * factor).rounded(.down)))
            if nextW >= current.width, nextH >= current.height {
                break
            }
            guard let scaled = resize(current, width: nextW, height: nextH) else {
                throw ImageEncodeError.encodeFailed
            }
            current = scaled
        }
        throw ImageEncodeError.encodeFailed
    }

    static func qualityLadder(start: Double) -> [Double] {
        let steps = [start, 0.72, 0.55, 0.4, 0.28, 0.18, 0.1, 0.06]
        var seen = Set<Int>()
        var ladder: [Double] = []
        for step in steps where step <= start + 0.000_1 {
            let key = Int((step * 1000).rounded())
            if seen.insert(key).inserted {
                ladder.append(min(step, start))
            }
        }
        return ladder.isEmpty ? [start] : ladder
    }

    static func fittedPixelSize(width: Int, height: Int, maxWidth: Int?, maxHeight: Int?) -> (width: Int, height: Int) {
        var scale = 1.0
        if let maxWidth, width > maxWidth, maxWidth > 0 {
            scale = min(scale, Double(maxWidth) / Double(width))
        }
        if let maxHeight, height > maxHeight, maxHeight > 0 {
            scale = min(scale, Double(maxHeight) / Double(height))
        }
        return (
            max(1, Int((Double(width) * scale).rounded(.down))),
            max(1, Int((Double(height) * scale).rounded(.down)))
        )
    }
}

private let webpSupported: Bool = {
    guard let image = solidImage(width: 2, height: 2, red: 20, green: 40, blue: 60) else {
        return false
    }
    return encodeOnce(image, format: .webp, quality: 0.8) != nil
}()

private func encodeOnce(_ image: CGImage, format: ImageFormat, quality: Double) -> Data? {
    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(
        data,
        format.utType.identifier as CFString,
        1,
        nil
    ) else {
        return nil
    }
    let properties = [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
    CGImageDestinationAddImage(destination, image, properties)
    guard CGImageDestinationFinalize(destination), data.length > 0 else {
        return nil
    }
    return data as Data
}

private func resize(_ image: CGImage, width: Int, height: Int) -> CGImage? {
    let width = max(1, width)
    let height = max(1, height)
    guard let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        return nil
    }
    context.interpolationQuality = .medium
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    return context.makeImage()
}

private func solidImage(width: Int, height: Int, red: UInt8, green: UInt8, blue: UInt8) -> CGImage? {
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    for index in stride(from: 0, to: pixels.count, by: 4) {
        pixels[index] = red
        pixels[index + 1] = green
        pixels[index + 2] = blue
        pixels[index + 3] = 255
    }
    return imageFromRGBA(pixels, width: width, height: height)
}

func imageFromRGBA(_ pixels: [UInt8], width: Int, height: Int) -> CGImage? {
    let expected = width * height * 4
    guard pixels.count >= expected else { return nil }
    let data = Data(pixels.prefix(expected)) as CFData
    guard let provider = CGDataProvider(data: data) else { return nil }
    return CGImage(
        width: width,
        height: height,
        bitsPerComponent: 8,
        bitsPerPixel: 32,
        bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider,
        decode: nil,
        shouldInterpolate: false,
        intent: .defaultIntent
    )
}
