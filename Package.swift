// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MuseMacControl",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(name: "MuseProtocol", targets: ["MuseProtocol"]),
        .library(name: "MuseMacControlCore", targets: ["MuseMacControlCore"]),
        .executable(name: "MuseMacControl", targets: ["MuseMacControlApp"]),
    ],
    targets: [
        .target(name: "MuseProtocol"),
        .target(
            name: "MuseMacControlCore",
            dependencies: ["MuseProtocol"]
        ),
        .executableTarget(
            name: "MuseMacControlApp",
            dependencies: ["MuseMacControlCore", "MuseProtocol"]
        ),
        .testTarget(
            name: "MuseProtocolTests",
            dependencies: ["MuseProtocol", "MuseMacControlCore"]
        ),
    ]
)
