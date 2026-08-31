// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RoamPair",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "RoamPairCore", targets: ["RoamPairCore"]),
        .executable(name: "roampair-mac", targets: ["RoamPairMac"]),
    ],
    targets: [
        .target(
            name: "RoamPairCore",
            path: "shared/Sources/RoamPairCore"
        ),
        .target(
            name: "UTunShim",
            path: "macos/Sources/UTunShim",
            publicHeadersPath: "include"
        ),
        .executableTarget(
            name: "RoamPairMac",
            dependencies: ["RoamPairCore", "UTunShim"],
            path: "macos/Sources/RoamPairMac"
        ),
        .testTarget(
            name: "RoamPairCoreTests",
            dependencies: ["RoamPairCore"],
            path: "shared/Tests/RoamPairCoreTests"
        ),
    ]
)
