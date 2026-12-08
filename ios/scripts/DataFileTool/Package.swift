// swift-tools-version:6.0
// A test tool for the iOS app's sync round trip: makes a data file from demo data and shows
// what a data file holds. Test data only; the passphrase comes from SW_TEST_PASSPHRASE.
import PackageDescription

let package = Package(
    name: "DataFileTool",
    platforms: [.macOS(.v14)],
    dependencies: [.package(name: "ShareWatching", path: "../../../macos")],
    targets: [
        .executableTarget(name: "datafile-tool", dependencies: [.product(name: "ShareWatchingCore", package: "ShareWatching")]),
    ]
)
