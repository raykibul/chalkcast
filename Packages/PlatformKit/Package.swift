// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PlatformKit",
    platforms: [.macOS(.v15)],
    products: [.library(name: "PlatformKit", targets: ["PlatformKit"])],
    dependencies: [
        .package(url: "https://github.com/sindresorhus/KeyboardShortcuts", from: "2.4.0")
    ],
    targets: [
        .target(name: "PlatformKit", dependencies: ["KeyboardShortcuts"]),
        .testTarget(name: "PlatformKitTests", dependencies: ["PlatformKit"]),
    ],
    swiftLanguageModes: [.v6]
)
