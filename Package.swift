// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AiNews",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "AiNewsCore", targets: ["AiNewsCore"]),
        .executable(name: "ainews", targets: ["ainews"]),
        .executable(name: "AiNewsBar", targets: ["AiNewsBar"]),
    ],
    targets: [
        .target(name: "AiNewsCore"),
        .executableTarget(name: "ainews", dependencies: ["AiNewsCore"]),
        // The menu bar app. SwiftUI, no bundle: see "UI design" in CLAUDE.md.
        .executableTarget(name: "AiNewsBar", dependencies: ["AiNewsCore"]),
        .testTarget(
            name: "AiNewsBarTests",
            dependencies: ["AiNewsBar", "AiNewsCore"],
            swiftSettings: [.unsafeFlags([
                "-plugin-path", "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing",
            ])]
        ),
        // Install, update and the CLI's commands; `ainews` is an executable target.
        .testTarget(
            name: "ainewsTests",
            dependencies: ["ainews", "AiNewsCore"],
            swiftSettings: [.unsafeFlags([
                "-plugin-path", "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing",
            ])]
        ),
        .testTarget(
            name: "AiNewsCoreTests",
            dependencies: ["AiNewsCore"],
            // The tests read their fixtures from the source tree by #filePath, not as resources.
            exclude: ["Fixtures"],
            // Command Line Tools ship the Swift Testing macro plugin outside the default
            // plugin path; without this `swift test` cannot expand @Test and #expect.
            swiftSettings: [.unsafeFlags([
                "-plugin-path", "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing",
            ])]
        ),
    ]
)
