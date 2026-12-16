// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AnnotationRender",
    platforms: [.macOS(.v15)],
    products: [.library(name: "AnnotationRender", targets: ["AnnotationRender"])],
    dependencies: [
        .package(path: "../AnnotationKit")
    ],
    targets: [
        .target(name: "AnnotationRender", dependencies: ["AnnotationKit"]),
        .testTarget(name: "AnnotationRenderTests", dependencies: ["AnnotationRender"], exclude: ["References"]),
    ],
    swiftLanguageModes: [.v6]
)
