import AppKit
import SwiftUI
import MuseMacControlCore

enum PreviewMetrics {
    static let onboarding = CGSize(width: 920, height: 600)
    static let dashboard = CGSize(width: 860, height: 680)
    static let scale: CGFloat = 2
}

func previewPointSize(_ screen: PreviewScreen) -> CGSize {
    screen == .dashboard ? PreviewMetrics.dashboard : PreviewMetrics.onboarding
}

func previewTitle(_ screen: PreviewScreen) -> String {
    switch screen {
    case .dashboard: return AppLocalization.shared.string(.appName)
    default: return AppLocalization.shared.string(.setupWindowTitle)
    }
}

@MainActor
@ViewBuilder
func previewRoot(_ screen: PreviewScreen) -> some View {
    PreviewChrome(title: previewTitle(screen), size: previewPointSize(screen)) {
        switch screen {
        case .dashboard:
            ControlPanelView(dashboard: DashboardModel.preview())
        default:
            OnboardingView(model: OnboardingModel(preview: screen))
        }
    }
    .environment(\.colorScheme, .light)
}

enum PreviewRenderError: Error {
    case failed
}

@MainActor
func writePreviewPNG(screen: PreviewScreen, to path: String) throws {
    let size = previewPointSize(screen)
    let scale = PreviewMetrics.scale
    let host = NSHostingView(rootView: previewRoot(screen))
    host.frame = NSRect(origin: .zero, size: size)
    host.appearance = NSAppearance(named: .aqua)

    let window = NSWindow(
        contentRect: NSRect(origin: .zero, size: size),
        styleMask: [.borderless],
        backing: .buffered,
        defer: false
    )
    window.isReleasedWhenClosed = false
    window.isOpaque = true
    window.backgroundColor = .windowBackgroundColor
    window.appearance = NSAppearance(named: .aqua)
    window.contentView = host
    // Offscreen so the capture has a real AppKit layout pass and no window stays open.
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    window.orderFrontRegardless()
    host.layoutSubtreeIfNeeded()
    window.displayIfNeeded()

    let pixelsWide = Int((size.width * scale).rounded())
    let pixelsHigh = Int((size.height * scale).rounded())
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelsWide,
        pixelsHigh: pixelsHigh,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: pixelsWide * 4,
        bitsPerPixel: 32
    ) else {
        window.orderOut(nil)
        window.close()
        throw PreviewRenderError.failed
    }
    rep.size = size
    host.cacheDisplay(in: host.bounds, to: rep)
    window.orderOut(nil)
    window.close()
    guard let png = rep.representation(using: .png, properties: [:]) else {
        throw PreviewRenderError.failed
    }
    try png.write(to: URL(fileURLWithPath: path))
}

@MainActor
func previewWindow(screen: PreviewScreen) -> NSWindowController {
    switch screen {
    case .dashboard:
        return DashboardWindowController(model: DashboardModel.preview())
    default:
        return OnboardingWindowController(model: OnboardingModel(preview: screen))
    }
}
