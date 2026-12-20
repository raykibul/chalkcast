// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AppShell",
    platforms: [.macOS(.v15)],
    products: [.library(name: "AppShell", targets: ["AppShell"])],
    dependencies: [
        .package(path: "../PlatformKit"),
        .package(path: "../AnnotationKit"),
        .package(path: "../AnnotationRender"),
        .package(path: "../CaptureKit"),
        .package(path: "../CameraKit"),
        .package(path: "../LibraryKit"),
        .package(path: "../StudioKit"),
    ],
    targets: [
        .target(
            name: "AppShell",
            dependencies: [
                "PlatformKit", "AnnotationKit", "AnnotationRender", "CaptureKit", "CameraKit", "LibraryKit",
                "StudioKit",
            ]
        ),
        .testTarget(name: "AppShellTests", dependencies: ["AppShell"]),
    ],
    swiftLanguageModes: [.v6]
)
