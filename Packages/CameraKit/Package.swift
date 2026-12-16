// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CameraKit",
    platforms: [.macOS(.v15)],
    products: [.library(name: "CameraKit", targets: ["CameraKit"])],
    dependencies: [],
    targets: [
        .target(name: "CameraKit", dependencies: []),
        .testTarget(name: "CameraKitTests", dependencies: ["CameraKit"]),
    ],
    swiftLanguageModes: [.v6]
)
