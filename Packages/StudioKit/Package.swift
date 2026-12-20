// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "StudioKit",
    platforms: [.macOS(.v15)],
    products: [.library(name: "StudioKit", targets: ["StudioKit"])],
    dependencies: [],
    targets: [
        .target(name: "StudioKit", dependencies: []),
        .testTarget(name: "StudioKitTests", dependencies: ["StudioKit"]),
    ],
    swiftLanguageModes: [.v6]
)
