// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FloppifyCore",
    platforms: [.macOS(.v12)],
    products: [
        .library(name: "FloppifyCore", targets: ["FloppifyCore"]),
    ],
    targets: [
        .target(name: "FloppifyCore"),
        .testTarget(name: "FloppifyCoreTests", dependencies: ["FloppifyCore"]),
    ],
    swiftLanguageModes: [.v6]
)
