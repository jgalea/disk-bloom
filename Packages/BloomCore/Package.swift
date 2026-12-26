// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "BloomCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "BloomCore", targets: ["BloomCore"]),
        .executable(name: "bloom-report", targets: ["bloom-report"]),
    ],
    targets: [
        .target(
            name: "BloomCore",
            swiftSettings: [.enableExperimentalFeature("StrictConcurrency")]
        ),
        .executableTarget(name: "bloom-report", dependencies: ["BloomCore"]),
        .testTarget(name: "BloomCoreTests", dependencies: ["BloomCore"])
    ]
)
