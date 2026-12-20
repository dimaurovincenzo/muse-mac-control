// swift-tools-version: 6.0
import Foundation
import PackageDescription

// Swift 6 drops `-load-resolved-plugin` for TestingMacros when a test target
// sees AppKit through the Testing cross-import overlay. Point the frontend at
// the same toolchain plugin `xcrun --find swift` belongs to. The path is
// resolved here and is never written into sources.
let testingMacrosSettings: [SwiftSetting] = {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
    process.arguments = ["--find", "swift"]
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return [] }
    process.waitUntilExit()
    let swiftPath = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    guard !swiftPath.isEmpty else { return [] }
    let plugin = URL(fileURLWithPath: swiftPath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("lib/swift/host/plugins/testing/libTestingMacros.dylib")
        .path
    guard FileManager.default.fileExists(atPath: plugin) else { return [] }
    return [.unsafeFlags(["-load-plugin-library", plugin])]
}()

let package = Package(
    name: "MuseMacControl",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(name: "MuseProtocol", targets: ["MuseProtocol"]),
        .library(name: "MuseMacControlPlatform", targets: ["MuseMacControlPlatform"]),
        .library(name: "MuseMacControlCore", targets: ["MuseMacControlCore"]),
        .executable(name: "MuseMacControl", targets: ["MuseMacControlApp"]),
    ],
    dependencies: [
        .package(url: "https://github.com/Swiftgram/TDLibKit", exact: "1.5.2-tdlib-1.8.71-96f502d3"),
    ],
    targets: [
        .target(name: "MuseProtocol"),
        .target(
            name: "MuseMacControlPlatform",
            dependencies: ["MuseProtocol"]
        ),
        .target(
            name: "MuseMacControlCore",
            dependencies: [
                "MuseProtocol",
                "MuseMacControlPlatform",
                .product(name: "TDLibKit", package: "TDLibKit"),
            ],
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedLibrary("c++"),
                .linkedLibrary("z"),
            ]
        ),
        .executableTarget(
            name: "MuseMacControlApp",
            dependencies: ["MuseMacControlCore", "MuseProtocol"]
        ),
        .testTarget(
            name: "MuseProtocolTests",
            dependencies: ["MuseProtocol", "MuseMacControlCore", "MuseMacControlPlatform"],
            swiftSettings: testingMacrosSettings,
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .testTarget(
            name: "MuseMacControlPlatformTests",
            dependencies: ["MuseMacControlPlatform", "MuseProtocol", "MuseMacControlCore"],
            swiftSettings: testingMacrosSettings
        ),
    ]
)
