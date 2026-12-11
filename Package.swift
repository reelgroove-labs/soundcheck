// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Soundcheck",
    platforms: [
        .macOS(.v14)
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.0")
    ],
    targets: [
        // Everything lives here so it can be reached from tests; the
        // executable below is just the @main entry point.
        .target(
            name: "SoundcheckCore",
            path: "Sources/SoundcheckCore"
        ),
        .executableTarget(
            name: "Soundcheck",
            dependencies: ["SoundcheckCore", .product(name: "Sparkle", package: "Sparkle")],
            path: "Sources/Soundcheck"
        ),
        .testTarget(
            name: "SoundcheckCoreTests",
            dependencies: ["SoundcheckCore"],
            path: "Tests/SoundcheckCoreTests"
        )
    ]
)
