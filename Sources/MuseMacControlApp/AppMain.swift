import AppKit
import Foundation
import MuseMacControlCore
import MuseProtocol

@main
@MainActor
enum MuseMacControlMain {
    static func main() {
        let args = CommandLine.arguments.dropFirst()
        if args.contains("--version") {
            print(museMacControlVersion)
            return
        }
        if args.contains("--health") {
            let text = (try? JSONValue.object(deviceHealth()).jsonText(pretty: true)) ?? "{}"
            print(text)
            return
        }
        if args.contains("--headless") {
            print("MuseMacControl \(museMacControlVersion) headless")
            dispatchMain()
        }

        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.title = "Muse"
        let menu = NSMenu()

        let health = NSMenuItem(title: "Health", action: #selector(showHealth), keyEquivalent: "")
        health.target = self
        let version = NSMenuItem(title: "Version \(museMacControlVersion)", action: nil, keyEquivalent: "")
        let quit = NSMenuItem(title: "Quit MuseMacControl", action: #selector(quit), keyEquivalent: "q")
        quit.target = self

        menu.addItem(health)
        menu.addItem(version)
        menu.addItem(.separator())
        menu.addItem(quit)
        item.menu = menu
        statusItem = item
    }

    @objc private func showHealth() {
        let text = (try? JSONValue.object(deviceHealth()).jsonText(pretty: true)) ?? "{}"
        let alert = NSAlert()
        alert.messageText = "Device health"
        alert.informativeText = text
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    func applicationWillTerminate(_ notification: Notification) {
        closeAllTerminalSessions()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
