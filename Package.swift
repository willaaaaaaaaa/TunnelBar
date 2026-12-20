// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TunnelBar",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "TunnelBar",
            path: "Sources/TunnelBar",
            resources: [.process("Resources")]
        ),
        .testTarget(
            name: "TunnelBarTests",
            dependencies: ["TunnelBar"],
            path: "Tests/TunnelBarTests"
        ),
    ]
)
