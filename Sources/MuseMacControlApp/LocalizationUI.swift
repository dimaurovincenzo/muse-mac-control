import AppKit
import SwiftUI
import MuseMacControlCore

@MainActor
final class LocalizationController: ObservableObject {
    static let shared = LocalizationController()

    @Published private(set) var language: AppLanguage
    @Published private(set) var resolved: ResolvedLanguage
    private var observer: NSObjectProtocol?

    private init() {
        language = AppLocalization.shared.language
        resolved = AppLocalization.shared.resolvedLanguage()
        observer = NotificationCenter.default.addObserver(
            forName: AppLocalization.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.reload()
            }
        }
    }

    func set(_ language: AppLanguage) {
        AppLocalization.shared.setLanguage(language)
        reload()
    }

    func t(_ key: LocalizationKey) -> String {
        AppLocalization.shared.string(key)
    }

    func format(_ key: LocalizationKey, _ arguments: CVarArg...) -> String {
        String(format: t(key), arguments: arguments)
    }

    private func reload() {
        language = AppLocalization.shared.language
        resolved = AppLocalization.shared.resolvedLanguage()
    }
}

enum AppIconLoader {
    @MainActor
    static func image() -> NSImage? {
        if let bundled = Bundle.main.image(forResource: "AppIcon") {
            return bundled
        }
        if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let image = NSImage(contentsOf: url) {
            return image
        }
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("assets/AppIcon.icns")
        if FileManager.default.fileExists(atPath: cwd.path), let image = NSImage(contentsOf: cwd) {
            return image
        }
        let appIcon = NSApplication.shared.applicationIconImage
        if let appIcon, appIcon.size.width >= 16, appIcon.size.height >= 16,
           Bundle.main.bundleIdentifier != nil {
            return appIcon
        }
        return nil
    }
}

struct AppIconView: View {
    var size: CGFloat
    var fallbackSymbol: String = "laptopcomputer"

    var body: some View {
        if let image = AppIconLoader.image() {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
        } else {
            Image(systemName: fallbackSymbol)
                .font(.system(size: size * 0.72))
                .foregroundStyle(Color.accentColor)
                .frame(width: size, height: size)
        }
    }
}

struct LanguagePicker: View {
    @ObservedObject var localization = LocalizationController.shared

    var body: some View {
        Picker(localization.t(.language), selection: Binding(
            get: { localization.language },
            set: { localization.set($0) }
        )) {
            Text(localization.t(.languageAuto)).tag(AppLanguage.system)
            Text("EN").tag(AppLanguage.english)
            Text("IT").tag(AppLanguage.italian)
        }
        .pickerStyle(.segmented)
        .frame(width: 148)
        .labelsHidden()
        .accessibilityLabel(localization.t(.language))
    }
}
