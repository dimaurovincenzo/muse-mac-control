import CoreGraphics
import Foundation
import MuseProtocol
import Testing
@testable import MuseMacControlCore
@testable import MuseMacControlPlatform

struct ImageBudgetEncoderTests {
    @Test func highResolutionNoiseStaysWithinTheLinkBudget() throws {
        let image = try #require(noisyImage(width: 3456, height: 2234))
        let encoded = try ImageBudgetEncoder.encode(
            image: image,
            format: .jpeg,
            quality: 0.9,
            maxPixelWidth: nil,
            maxPixelHeight: nil
        )
        #expect(encoded.data.count <= ImageBudgetEncoder.maxBinaryBytes)
        #expect(encoded.data.count > 0)
        #expect(encoded.mimeType == "image/jpeg")
        #expect(encoded.width > 0)
        #expect(encoded.height > 0)
        #expect(encoded.width <= 3456)
        #expect(encoded.height <= 2234)

        let logicalWidth = 1728.0
        let logicalHeight = 1117.0
        let capture = CaptureImage(
            data: encoded.data,
            mimeType: encoded.mimeType,
            byteSize: encoded.data.count,
            imageWidth: encoded.width,
            imageHeight: encoded.height,
            logicalBounds: CGRect(x: 0, y: 0, width: logicalWidth, height: logicalHeight),
            scaleFactor: 2,
            imageToLogicalScale: Double(encoded.width) / logicalWidth,
            displayID: 1,
            windowID: nil
        )
        let json = try JSONValue.object(CommandResult.success(captureResultPayload(capture)).jsonObject()).jsonData()
        #expect(json.count < MuseLimits.linkControlMaxOutboundBytes)
    }

    @Test func tinyBudgetForcesAScaleDown() throws {
        let image = try #require(noisyImage(width: 640, height: 480))
        let encoded = try ImageBudgetEncoder.encode(
            image: image,
            format: .jpeg,
            quality: 0.95,
            maxPixelWidth: nil,
            maxPixelHeight: nil,
            byteBudget: 4_096
        )
        #expect(encoded.data.count <= 4_096)
        #expect(encoded.width < 640 || encoded.height < 480)
    }

    @Test func pngAndUnknownWebPAreExplicit() throws {
        let image = try #require(noisyImage(width: 80, height: 60))
        let png = try ImageBudgetEncoder.encode(
            image: image,
            format: .png,
            quality: 1,
            maxPixelWidth: nil,
            maxPixelHeight: nil
        )
        #expect(png.mimeType == "image/png")
        #expect(png.data.count <= ImageBudgetEncoder.maxBinaryBytes)
        if ImageBudgetEncoder.supports(.webp) {
            let webp = try ImageBudgetEncoder.encode(
                image: image,
                format: .webp,
                quality: 0.8,
                maxPixelWidth: nil,
                maxPixelHeight: nil
            )
            #expect(webp.mimeType == "image/webp")
        }
    }
}

private func noisyImage(width: Int, height: Int) -> CGImage? {
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    var state: UInt64 = 0x1234_5678_9ABC_DEF
    for index in stride(from: 0, to: pixels.count, by: 4) {
        state = state &* 6_364_136_223_846_793_005 &+ 1
        pixels[index] = UInt8(truncatingIfNeeded: state >> 33)
        pixels[index + 1] = UInt8(truncatingIfNeeded: state >> 17)
        pixels[index + 2] = UInt8(truncatingIfNeeded: state >> 9)
        pixels[index + 3] = 255
    }
    let data = Data(pixels) as CFData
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
