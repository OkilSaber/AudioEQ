// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "AudioEQ",
    platforms: [.macOS(.v15)],
    targets: [
        .target(name: "AudioEQCore", swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "AudioEQ", dependencies: ["AudioEQCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "AudioEQCoreTests", dependencies: ["AudioEQCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
