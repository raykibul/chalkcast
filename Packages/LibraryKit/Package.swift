// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LibraryKit",
    platforms: [.macOS(.v15)],
    products: [.library(name: "LibraryKit", targets: ["LibraryKit"])],
    dependencies: [],
    targets: [
        .target(name: "LibraryKit", dependencies: []),
        .testTarget(name: "LibraryKitTests", dependencies: ["LibraryKit"]),
    ],
    swiftLanguageModes: [.v6]
)
