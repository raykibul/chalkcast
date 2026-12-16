// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PlatformKit",
    platforms: [.macOS(.v15)],
    products: [.library(name: "PlatformKit", targets: ["PlatformKit"])],
    dependencies: [],
    targets: [
        .target(name: "PlatformKit", dependencies: []),
        .testTarget(name: "PlatformKitTests", dependencies: ["PlatformKit"]),
    ],
    swiftLanguageModes: [.v6]
)
