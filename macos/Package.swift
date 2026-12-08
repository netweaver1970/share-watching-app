// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "ShareWatching",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "ShareWatchingCore", targets: ["ShareWatchingCore"]),
        .executable(name: "ShareWatching", targets: ["ShareWatching"]),
    ],
    targets: [
        .target(name: "ShareWatchingCore"),
        .executableTarget(name: "ShareWatching", dependencies: ["ShareWatchingCore"]),
        .testTarget(name: "ShareWatchingCoreTests", dependencies: ["ShareWatchingCore"]),
    ]
)
