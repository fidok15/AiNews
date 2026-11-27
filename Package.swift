// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AiNews",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "AiNewsCore", targets: ["AiNewsCore"]),
        .executable(name: "ainews", targets: ["ainews"]),
    ],
    targets: [
        .target(name: "AiNewsCore"),
        .executableTarget(name: "ainews", dependencies: ["AiNewsCore"]),
        .testTarget(
            name: "AiNewsCoreTests",
            dependencies: ["AiNewsCore"],
            // Command Line Tools ship the Swift Testing macro plugin outside the default
            // plugin path; without this `swift test` cannot expand @Test and #expect.
            swiftSettings: [.unsafeFlags([
                "-plugin-path", "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing",
            ])]
        ),
    ]
)
