import CoreGraphics
import Foundation
import ScreenCaptureKit

public struct CaptureOptions: Sendable, Equatable {
    public var displayID: UInt32?
    public var windowID: UInt32?
    public var crop: CGRect?
    public var maxWidth: Int?
    public var maxHeight: Int?
    public var format: ImageFormat
    public var quality: Double
    /// Encoded binary cap. `screen.capture` keeps the 170 KiB `/link-control` budget.
    public var byteBudget: Int

    public init(
        displayID: UInt32? = nil,
        windowID: UInt32? = nil,
        crop: CGRect? = nil,
        maxWidth: Int? = nil,
        maxHeight: Int? = nil,
        format: ImageFormat = .jpeg,
        quality: Double = 0.8,
        byteBudget: Int = ImageBudgetEncoder.maxBinaryBytes
    ) {
        self.displayID = displayID
        self.windowID = windowID
        self.crop = crop
        self.maxWidth = maxWidth
        self.maxHeight = maxHeight
        self.format = format
        self.quality = quality
        self.byteBudget = byteBudget
    }
}

public struct CaptureImage: Sendable, Equatable {
    public var data: Data
    public var mimeType: String
    public var byteSize: Int
    public var imageWidth: Int
    public var imageHeight: Int
    public var logicalBounds: CGRect
    public var scaleFactor: Double
    public var imageToLogicalScale: Double
    public var displayID: UInt32?
    public var windowID: UInt32?

    public init(
        data: Data,
        mimeType: String,
        byteSize: Int,
        imageWidth: Int,
        imageHeight: Int,
        logicalBounds: CGRect,
        scaleFactor: Double,
        imageToLogicalScale: Double,
        displayID: UInt32?,
        windowID: UInt32?
    ) {
        self.data = data
        self.mimeType = mimeType
        self.byteSize = byteSize
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.logicalBounds = logicalBounds
        self.scaleFactor = scaleFactor
        self.imageToLogicalScale = imageToLogicalScale
        self.displayID = displayID
        self.windowID = windowID
    }
}

public enum ScreenCapture {
    public static func capture(_ options: CaptureOptions) async throws -> CaptureImage {
        guard ScreenRecordingPermission.isGranted() else {
            throw PlatformError.permissionDenied("screen_recording")
        }
        if options.windowID != nil, options.displayID != nil {
            throw PlatformError.invalidParams("set only one of display_id and window_id")
        }
        if let crop = options.crop, crop.width <= 0 || crop.height <= 0 {
            throw PlatformError.invalidParams("crop width and height must be positive")
        }
        let content = try await shareableContent()
        let grabbed = try await grab(content: content, options: options)
        let encoded: EncodedImage
        do {
            encoded = try ImageBudgetEncoder.encode(
                image: grabbed.image,
                format: options.format,
                quality: options.quality,
                maxPixelWidth: options.maxWidth,
                maxPixelHeight: options.maxHeight,
                byteBudget: options.byteBudget
            )
        } catch let error as ImageEncodeError {
            switch error {
            case .unsupportedFormat(let format):
                throw PlatformError.unsupportedFormat(format)
            case .encodeFailed:
                throw PlatformError.failed("could not encode the image")
            }
        }
        let logicalWidth = Double(grabbed.bounds.width)
        let scaleFactor = logicalWidth > 0 ? Double(grabbed.image.width) / logicalWidth : 1
        let imageScale = logicalWidth > 0 ? Double(encoded.width) / logicalWidth : scaleFactor
        return CaptureImage(
            data: encoded.data,
            mimeType: encoded.mimeType,
            byteSize: encoded.data.count,
            imageWidth: encoded.width,
            imageHeight: encoded.height,
            logicalBounds: grabbed.bounds,
            scaleFactor: scaleFactor,
            imageToLogicalScale: imageScale,
            displayID: grabbed.displayID,
            windowID: grabbed.windowID
        )
    }
}

private struct Grabbed {
    var image: CGImage
    var bounds: CGRect
    var displayID: UInt32?
    var windowID: UInt32?
}

private func shareableContent() async throws -> SCShareableContent {
    do {
        return try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
    } catch {
        throw PlatformError.failed(captureFailure(error))
    }
}

private func grab(content: SCShareableContent, options: CaptureOptions) async throws -> Grabbed {
    if let windowID = options.windowID {
        return try await grabWindow(content: content, windowID: windowID, crop: options.crop)
    }
    if let crop = options.crop {
        return try await grabCrop(content: content, crop: crop, displayID: options.displayID)
    }
    let displayID = options.displayID ?? CGMainDisplayID()
    guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
        throw PlatformError.notFound("display")
    }
    let bounds = CGDisplayBounds(displayID)
    let image = try await captureDisplay(display, localRect: nil, pixelSize: pixelSize(for: bounds, displayID: displayID))
    return Grabbed(image: image, bounds: bounds, displayID: displayID, windowID: nil)
}

private func grabWindow(content: SCShareableContent, windowID: UInt32, crop: CGRect?) async throws -> Grabbed {
    guard let window = content.windows.first(where: { $0.windowID == windowID }) else {
        throw PlatformError.notFound("window")
    }
    let quartz = WindowList.quartzBounds(windowID: windowID) ?? window.frame
    let primary = CGDisplayBounds(CGMainDisplayID()).height
    let space = CoordinateMapper.contentSpace(
        reportedFrame: window.frame,
        quartzFrame: quartz,
        primaryHeight: primary
    )
    let region: CGRect
    let local: CGRect?
    if let crop {
        let intersection = crop.intersection(quartz)
        guard !intersection.isNull, intersection.width >= 1, intersection.height >= 1 else {
            throw PlatformError.invalidParams("crop does not intersect the window")
        }
        region = intersection
        local = CoordinateMapper.localSourceRect(global: intersection, contentQuartz: quartz, space: space)
    } else {
        region = quartz
        local = nil
    }
    let center = CGPoint(x: region.midX, y: region.midY)
    let displayID = displayID(containing: center)
    let scale = displayID.map(backingScale) ?? 2
    let pixels = CGSize(
        width: max(1, (region.width * scale).rounded()),
        height: max(1, (region.height * scale).rounded())
    )
    let filter = SCContentFilter(desktopIndependentWindow: window)
    let image = try await capture(filter: filter, localRect: local, pixelSize: pixels, window: true)
    return Grabbed(image: image, bounds: region, displayID: displayID, windowID: windowID)
}

private func grabCrop(content: SCShareableContent, crop: CGRect, displayID: UInt32?) async throws -> Grabbed {
    let displays = content.displays.filter { display in
        if let displayID, display.displayID != displayID { return false }
        let frame = CGDisplayBounds(display.displayID)
        let intersection = crop.intersection(frame)
        return !intersection.isNull && intersection.width >= 1 && intersection.height >= 1
    }
    guard !displays.isEmpty else {
        if displayID != nil, content.displays.contains(where: { $0.displayID == displayID }) == false {
            throw PlatformError.notFound("display")
        }
        throw PlatformError.invalidParams("crop does not intersect a display")
    }
    if displays.count == 1, let display = displays.first {
        let frame = CGDisplayBounds(display.displayID)
        let intersection = crop.intersection(frame)
        let space = CoordinateMapper.contentSpace(
            reportedFrame: display.frame,
            quartzFrame: frame,
            primaryHeight: CGDisplayBounds(CGMainDisplayID()).height
        )
        let local = CoordinateMapper.localSourceRect(global: intersection, contentQuartz: frame, space: space)
        let image = try await captureDisplay(display, localRect: local, pixelSize: pixelSize(for: intersection, displayID: display.displayID))
        return Grabbed(image: image, bounds: intersection, displayID: display.displayID, windowID: nil)
    }
    return try await composite(displays: displays, crop: crop)
}

private func composite(displays: [SCDisplay], crop: CGRect) async throws -> Grabbed {
    let scale = displays.map { backingScale($0.displayID) }.max() ?? 1
    let pixelW = max(1, Int((crop.width * scale).rounded()))
    let pixelH = max(1, Int((crop.height * scale).rounded()))
    guard let context = CGContext(
        data: nil,
        width: pixelW,
        height: pixelH,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        throw PlatformError.failed("could not allocate the capture buffer")
    }
    context.setFillColor(CGColor(gray: 0, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: pixelW, height: pixelH))
    let primary = CGDisplayBounds(CGMainDisplayID()).height
    for display in displays {
        let frame = CGDisplayBounds(display.displayID)
        let intersection = crop.intersection(frame)
        guard !intersection.isNull, intersection.width >= 1, intersection.height >= 1 else { continue }
        let space = CoordinateMapper.contentSpace(reportedFrame: display.frame, quartzFrame: frame, primaryHeight: primary)
        let local = CoordinateMapper.localSourceRect(global: intersection, contentQuartz: frame, space: space)
        let slice = try await captureDisplay(
            display,
            localRect: local,
            pixelSize: pixelSize(for: intersection, displayID: display.displayID)
        )
        let destW = intersection.width * scale
        let destH = intersection.height * scale
        let destX = (intersection.minX - crop.minX) * scale
        let destYTop = (intersection.minY - crop.minY) * scale
        let destY = CGFloat(pixelH) - destYTop - destH
        context.draw(slice, in: CGRect(x: destX, y: destY, width: destW, height: destH))
    }
    guard let image = context.makeImage() else {
        throw PlatformError.failed("could not composite the capture")
    }
    return Grabbed(image: image, bounds: crop, displayID: nil, windowID: nil)
}

private func captureDisplay(_ display: SCDisplay, localRect: CGRect?, pixelSize: CGSize) async throws -> CGImage {
    let filter = SCContentFilter(display: display, excludingWindows: [])
    return try await capture(filter: filter, localRect: localRect, pixelSize: pixelSize, window: false)
}

private func capture(filter: SCContentFilter, localRect: CGRect?, pixelSize: CGSize, window: Bool) async throws -> CGImage {
    let config = SCStreamConfiguration()
    config.width = max(1, Int(pixelSize.width.rounded()))
    config.height = max(1, Int(pixelSize.height.rounded()))
    config.showsCursor = false
    config.shouldBeOpaque = true
    config.captureResolution = .best
    config.scalesToFit = true
    config.preservesAspectRatio = true
    if window {
        config.ignoreShadowsSingleWindow = true
        config.ignoreGlobalClipSingleWindow = true
    } else {
        config.ignoreShadowsDisplay = true
    }
    if let localRect {
        config.sourceRect = localRect
    }
    do {
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    } catch {
        throw PlatformError.failed(captureFailure(error))
    }
}

private func pixelSize(for rect: CGRect, displayID: CGDirectDisplayID) -> CGSize {
    let scale = backingScale(displayID)
    return CGSize(
        width: max(1, (rect.width * scale).rounded()),
        height: max(1, (rect.height * scale).rounded())
    )
}

private func backingScale(_ displayID: CGDirectDisplayID) -> CGFloat {
    let bounds = CGDisplayBounds(displayID)
    guard bounds.width > 1, let mode = CGDisplayCopyDisplayMode(displayID) else { return 1 }
    let scale = CGFloat(mode.pixelWidth) / bounds.width
    return scale.isFinite && scale > 0 ? scale : 1
}

private func displayID(containing point: CGPoint) -> CGDirectDisplayID? {
    var count: UInt32 = 0
    guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return nil }
    var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
    guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return nil }
    return ids.prefix(Int(count)).first { CGDisplayBounds($0).contains(point) }
}

private func captureFailure(_ error: Error) -> String {
    let ns = error as NSError
    if ns.domain.isEmpty {
        return "screen capture failed"
    }
    return "screen capture failed (\(ns.domain) \(ns.code))"
}
