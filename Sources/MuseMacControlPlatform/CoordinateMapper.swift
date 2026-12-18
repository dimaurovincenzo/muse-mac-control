import CoreGraphics
import Foundation

/// One display in Quartz global points (top-left origin, y down).
public struct DisplayGeometry: Sendable, Equatable {
    public var id: UInt32
    public var quartzFrame: CGRect
    public var scale: CGFloat

    public init(id: UInt32, quartzFrame: CGRect, scale: CGFloat) {
        self.id = id
        self.quartzFrame = quartzFrame
        self.scale = scale
    }
}

/// A captured bitmap and the Quartz rect it covers.
public struct ImageMapping: Sendable, Equatable {
    public var logicalBounds: CGRect
    public var imageWidth: Int
    public var imageHeight: Int

    public init(logicalBounds: CGRect, imageWidth: Int, imageHeight: Int) {
        self.logicalBounds = logicalBounds
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
    }
}

/// Coordinate space of a ScreenCaptureKit frame relative to Quartz global points.
public enum CaptureContentSpace: Sendable, Equatable {
    /// Origin at the top-left of the content, y down. Matches `CGDisplayBounds`.
    case quartzTopLeft
    /// Origin at the bottom-left of the content, y up. Matches AppKit.
    case appKitBottomLeft
}

/// Quartz top-left, AppKit bottom-left, and image pixels.
///
/// Quartz global points share an origin with the top-left of the primary display and increase y downward.
/// AppKit points share an origin with the bottom-left of that same primary display and increase y upward.
/// `primaryHeight` is the primary display's height in points. Displays may sit at negative Quartz origins.
/// Image pixels are relative to `ImageMapping.logicalBounds` (the Quartz rect of that capture).
/// `scale` on `DisplayGeometry` is that display's pixels per point and is independent of a later downscale.
public enum CoordinateMapper {
    public static func primaryHeight(displays: [DisplayGeometry]) -> CGFloat {
        if let primary = displays.first(where: { $0.quartzFrame.minX == 0 && $0.quartzFrame.minY == 0 }) {
            return primary.quartzFrame.height
        }
        return displays.first?.quartzFrame.height ?? 0
    }

    public static func appKitPoint(fromQuartz point: CGPoint, primaryHeight: CGFloat) -> CGPoint {
        CGPoint(x: point.x, y: primaryHeight - point.y)
    }

    public static func quartzPoint(fromAppKit point: CGPoint, primaryHeight: CGFloat) -> CGPoint {
        CGPoint(x: point.x, y: primaryHeight - point.y)
    }

    public static func appKitRect(fromQuartz rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(
            x: rect.origin.x,
            y: primaryHeight - rect.origin.y - rect.height,
            width: rect.width,
            height: rect.height
        )
    }

    public static func quartzRect(fromAppKit rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        appKitRect(fromQuartz: rect, primaryHeight: primaryHeight)
    }

    public static func imagePoint(fromQuartz point: CGPoint, mapping: ImageMapping) -> CGPoint {
        let width = mapping.logicalBounds.width
        let height = mapping.logicalBounds.height
        guard width > 0, height > 0, mapping.imageWidth > 0, mapping.imageHeight > 0 else {
            return mapping.logicalBounds.origin
        }
        let scaleX = CGFloat(mapping.imageWidth) / width
        let scaleY = CGFloat(mapping.imageHeight) / height
        return CGPoint(
            x: (point.x - mapping.logicalBounds.minX) * scaleX,
            y: (point.y - mapping.logicalBounds.minY) * scaleY
        )
    }

    public static func quartzPoint(fromImage point: CGPoint, mapping: ImageMapping) -> CGPoint {
        let width = mapping.logicalBounds.width
        let height = mapping.logicalBounds.height
        guard width > 0, height > 0, mapping.imageWidth > 0, mapping.imageHeight > 0 else {
            return mapping.logicalBounds.origin
        }
        let scaleX = width / CGFloat(mapping.imageWidth)
        let scaleY = height / CGFloat(mapping.imageHeight)
        return CGPoint(
            x: mapping.logicalBounds.minX + point.x * scaleX,
            y: mapping.logicalBounds.minY + point.y * scaleY
        )
    }

    public static func appKitPoint(fromImage point: CGPoint, mapping: ImageMapping, primaryHeight: CGFloat) -> CGPoint {
        appKitPoint(fromQuartz: quartzPoint(fromImage: point, mapping: mapping), primaryHeight: primaryHeight)
    }

    public static func imagePoint(fromAppKit point: CGPoint, mapping: ImageMapping, primaryHeight: CGFloat) -> CGPoint {
        imagePoint(fromQuartz: quartzPoint(fromAppKit: point, primaryHeight: primaryHeight), mapping: mapping)
    }

    /// Backing pixels of one display. Origin is the top-left of that display.
    public static func displayPixel(fromQuartz point: CGPoint, display: DisplayGeometry) -> CGPoint {
        let scale = display.scale > 0 ? display.scale : 1
        return CGPoint(
            x: (point.x - display.quartzFrame.minX) * scale,
            y: (point.y - display.quartzFrame.minY) * scale
        )
    }

    public static func quartzPoint(fromDisplayPixel point: CGPoint, display: DisplayGeometry) -> CGPoint {
        let scale = display.scale > 0 ? display.scale : 1
        return CGPoint(
            x: display.quartzFrame.minX + point.x / scale,
            y: display.quartzFrame.minY + point.y / scale
        )
    }

    public static func contentSpace(
        reportedFrame: CGRect,
        quartzFrame: CGRect,
        primaryHeight: CGFloat
    ) -> CaptureContentSpace {
        if framesMatch(reportedFrame, quartzFrame) {
            return .quartzTopLeft
        }
        let appKit = appKitRect(fromQuartz: quartzFrame, primaryHeight: primaryHeight)
        if framesMatch(reportedFrame, appKit) {
            return .appKitBottomLeft
        }
        return .quartzTopLeft
    }

    /// `global` and `contentQuartz` are Quartz top-left rects. The result is local to the content.
    public static func localSourceRect(
        global: CGRect,
        contentQuartz: CGRect,
        space: CaptureContentSpace
    ) -> CGRect {
        let shifted = CGRect(
            x: global.minX - contentQuartz.minX,
            y: global.minY - contentQuartz.minY,
            width: global.width,
            height: global.height
        )
        switch space {
        case .quartzTopLeft:
            return shifted
        case .appKitBottomLeft:
            return CGRect(
                x: shifted.minX,
                y: contentQuartz.height - shifted.minY - shifted.height,
                width: shifted.width,
                height: shifted.height
            )
        }
    }

    private static func framesMatch(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        abs(lhs.minX - rhs.minX) < 0.5
            && abs(lhs.minY - rhs.minY) < 0.5
            && abs(lhs.width - rhs.width) < 0.5
            && abs(lhs.height - rhs.height) < 0.5
    }
}
