// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CaptureKit",
    platforms: [.macOS(.v15)],
    products: [.library(name: "CaptureKit", targets: ["CaptureKit"])],
    dependencies: [],
    targets: [
        .target(name: "CaptureKit", dependencies: []),
        // Records synthetic input in a process of its own: for the crash test and for soak runs.
        .executableTarget(name: "CaptureKitProbe", dependencies: ["CaptureKit"]),
        .testTarget(name: "CaptureKitTests", dependencies: ["CaptureKit", "CaptureKitProbe"]),
    ],
    swiftLanguageModes: [.v6]
)
