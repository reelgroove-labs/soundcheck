// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "AnoukTLH",
    platforms: [
        .macOS(.v14)
    ],
    targets: [
        // Everything lives here so it can be reached from tests; the
        // executable below is just the @main entry point.
        .target(
            name: "AnoukTLHCore",
            path: "Sources/AnoukTLHCore"
        ),
        .executableTarget(
            name: "AnoukTLH",
            dependencies: ["AnoukTLHCore"],
            path: "Sources/AnoukTLH"
        ),
        .testTarget(
            name: "AnoukTLHCoreTests",
            dependencies: ["AnoukTLHCore"],
            path: "Tests/AnoukTLHCoreTests"
        )
    ]
)
