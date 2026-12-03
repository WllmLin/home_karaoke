// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "HomeKaraoke",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "HomeKaraoke", targets: ["HomeKaraoke"])
    ],
    targets: [
        .executableTarget(name: "HomeKaraoke"),
        .testTarget(name: "HomeKaraokeTests", dependencies: ["HomeKaraoke"])
    ]
)
