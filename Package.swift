// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "adrelease",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "AdReleaseKit", targets: ["AdReleaseKit"]),
        .executable(name: "adrelease", targets: ["adrelease"])
    ],
    dependencies: [
        // Isolated to the executable target only — the engine stays dependency-free.
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.5.0")
    ],
    targets: [
        // Pure engine: no git, no Process, no Foundation, no external package deps. Read-only is structural.
        .target(name: "AdReleaseKit"),
        // I/O layer: the only place `swift package dump-package` is shelled out. Imports Foundation.
        .target(name: "AdReleaseLive", dependencies: ["AdReleaseKit"]),
        .executableTarget(
            name: "adrelease",
            dependencies: [
                "AdReleaseKit",
                "AdReleaseLive",
                .product(name: "ArgumentParser", package: "swift-argument-parser")
            ]
        ),
        .testTarget(
            name: "AdReleaseKitTests",
            dependencies: ["AdReleaseKit", "AdReleaseLive"]
        )
    ]
)
