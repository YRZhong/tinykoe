// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "TinyKoeKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "TinyKoeKit", targets: ["TinyKoeKit"]),
    ],
    targets: [
        .target(
            name: "TinyKoeKit",
            linkerSettings: [.linkedLibrary("z")]
        ),
        .testTarget(
            name: "TinyKoeKitTests",
            dependencies: ["TinyKoeKit"]
        ),
    ]
)
