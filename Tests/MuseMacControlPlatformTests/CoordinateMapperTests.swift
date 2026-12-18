import CoreGraphics
import Testing
@testable import MuseMacControlPlatform

struct CoordinateMapperTests {
    private let primary = DisplayGeometry(id: 1, quartzFrame: CGRect(x: 0, y: 0, width: 1440, height: 900), scale: 2)
    private let left = DisplayGeometry(id: 2, quartzFrame: CGRect(x: -1920, y: 0, width: 1920, height: 1080), scale: 1)
    private let above = DisplayGeometry(id: 3, quartzFrame: CGRect(x: 0, y: -1080, width: 1920, height: 1080), scale: 2)

    private var displays: [DisplayGeometry] { [primary, left, above] }
    private var primaryHeight: CGFloat { CoordinateMapper.primaryHeight(displays: displays) }

    @Test func primaryHeightUsesTheDisplayAtTheQuartzOrigin() {
        #expect(primaryHeight == 900)
    }

    @Test func quartzAndAppKitRoundTripAcrossDisplays() {
        let samples = [
            CGPoint(x: 10, y: 20),
            CGPoint(x: -100, y: 10),
            CGPoint(x: 10, y: -20),
            CGPoint(x: -1910, y: 1070),
        ]
        for point in samples {
            let appKit = CoordinateMapper.appKitPoint(fromQuartz: point, primaryHeight: primaryHeight)
            let back = CoordinateMapper.quartzPoint(fromAppKit: appKit, primaryHeight: primaryHeight)
            expectPoint(back, point)
        }
        let leftRect = left.quartzFrame
        let appKitRect = CoordinateMapper.appKitRect(fromQuartz: leftRect, primaryHeight: primaryHeight)
        #expect(appKitRect.minY == CGFloat(900 - 1080))
        let quartzRect = CoordinateMapper.quartzRect(fromAppKit: appKitRect, primaryHeight: primaryHeight)
        expectRect(quartzRect, leftRect)
        let abovePoint = CGPoint(x: 10, y: -20)
        let aboveAppKit = CoordinateMapper.appKitPoint(fromQuartz: abovePoint, primaryHeight: primaryHeight)
        #expect(aboveAppKit.y == 920)
    }

    @Test func imagePixelsRoundTripWithRetinaAndNegativeOrigins() {
        let retina = ImageMapping(logicalBounds: primary.quartzFrame, imageWidth: 2880, imageHeight: 1800)
        let downscaled = ImageMapping(logicalBounds: primary.quartzFrame, imageWidth: 720, imageHeight: 450)
        let external = ImageMapping(logicalBounds: left.quartzFrame, imageWidth: 1920, imageHeight: 1080)
        let mappings = [retina, downscaled, external]
        let points = [
            CGPoint(x: 10, y: 20),
            CGPoint(x: 1440, y: 900),
            CGPoint(x: -1910, y: 5),
            CGPoint(x: -1920, y: 0),
        ]
        for mapping in mappings {
            for point in points where mapping.logicalBounds.contains(point) || mapping.logicalBounds.origin == point {
                let pixel = CoordinateMapper.imagePoint(fromQuartz: point, mapping: mapping)
                let back = CoordinateMapper.quartzPoint(fromImage: pixel, mapping: mapping)
                expectPoint(back, point)
                let appKit = CoordinateMapper.appKitPoint(fromImage: pixel, mapping: mapping, primaryHeight: primaryHeight)
                let pixelAgain = CoordinateMapper.imagePoint(fromAppKit: appKit, mapping: mapping, primaryHeight: primaryHeight)
                expectPoint(pixelAgain, pixel)
            }
        }
        let retinaPixel = CoordinateMapper.imagePoint(fromQuartz: CGPoint(x: 10, y: 20), mapping: retina)
        expectPoint(retinaPixel, CGPoint(x: 20, y: 40))
        let downscaledPixel = CoordinateMapper.imagePoint(fromQuartz: CGPoint(x: 10, y: 20), mapping: downscaled)
        expectPoint(downscaledPixel, CGPoint(x: 5, y: 10))
        let externalPixel = CoordinateMapper.imagePoint(fromQuartz: CGPoint(x: -1910, y: 5), mapping: external)
        expectPoint(externalPixel, CGPoint(x: 10, y: 5))
    }

    @Test func displayPixelsUseEachDisplaysScale() {
        let retinaPoint = CGPoint(x: 10, y: 20)
        let retinaPixel = CoordinateMapper.displayPixel(fromQuartz: retinaPoint, display: primary)
        expectPoint(retinaPixel, CGPoint(x: 20, y: 40))
        expectPoint(CoordinateMapper.quartzPoint(fromDisplayPixel: retinaPixel, display: primary), retinaPoint)

        let leftPoint = CGPoint(x: -1910, y: 5)
        let leftPixel = CoordinateMapper.displayPixel(fromQuartz: leftPoint, display: left)
        expectPoint(leftPixel, CGPoint(x: 10, y: 5))
        expectPoint(CoordinateMapper.quartzPoint(fromDisplayPixel: leftPixel, display: left), leftPoint)

        let hidpiLeft = DisplayGeometry(id: 4, quartzFrame: left.quartzFrame, scale: 2)
        let hidpiPixel = CoordinateMapper.displayPixel(fromQuartz: leftPoint, display: hidpiLeft)
        expectPoint(hidpiPixel, CGPoint(x: 20, y: 10))
        expectPoint(CoordinateMapper.quartzPoint(fromDisplayPixel: hidpiPixel, display: hidpiLeft), leftPoint)
    }

    @Test func sourceRectFollowsQuartzOrAppKitContentSpace() {
        let content = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
        let crop = CGRect(x: -1900, y: 10, width: 100, height: 50)
        let quartzSpace = CoordinateMapper.contentSpace(
            reportedFrame: content,
            quartzFrame: content,
            primaryHeight: primaryHeight
        )
        #expect(quartzSpace == .quartzTopLeft)
        let quartzLocal = CoordinateMapper.localSourceRect(global: crop, contentQuartz: content, space: quartzSpace)
        expectRect(quartzLocal, CGRect(x: 20, y: 10, width: 100, height: 50))

        let appKitFrame = CoordinateMapper.appKitRect(fromQuartz: content, primaryHeight: primaryHeight)
        let appKitSpace = CoordinateMapper.contentSpace(
            reportedFrame: appKitFrame,
            quartzFrame: content,
            primaryHeight: primaryHeight
        )
        #expect(appKitSpace == .appKitBottomLeft)
        let appKitLocal = CoordinateMapper.localSourceRect(global: crop, contentQuartz: content, space: appKitSpace)
        expectRect(appKitLocal, CGRect(x: 20, y: 1020, width: 100, height: 50))
    }
}

private func expectPoint(_ actual: CGPoint, _ expected: CGPoint, sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(abs(actual.x - expected.x) < 0.001, sourceLocation: sourceLocation)
    #expect(abs(actual.y - expected.y) < 0.001, sourceLocation: sourceLocation)
}

private func expectRect(_ actual: CGRect, _ expected: CGRect, sourceLocation: SourceLocation = #_sourceLocation) {
    expectPoint(actual.origin, expected.origin, sourceLocation: sourceLocation)
    #expect(abs(actual.width - expected.width) < 0.001, sourceLocation: sourceLocation)
    #expect(abs(actual.height - expected.height) < 0.001, sourceLocation: sourceLocation)
}
