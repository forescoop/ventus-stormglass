// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "VentusStormglass",
    platforms: [
        .iOS(.v26),
        .macOS(.v26),
        .tvOS(.v26),
        .visionOS(.v26),
        .watchOS(.v26)
    ],
    products: [
        .library(name: "VentusStormglass", targets: ["VentusStormglass"]),
    ],
    dependencies: [
        .package(url: "https://github.com/forescoop/ventus-core.git", branch: "dev"),
    ],
    targets: [
        .target(
            name: "VentusStormglass",
            dependencies: [.product(name: "Ventus", package: "ventus-core")],
            path: "Sources/VentusStormglass"),
        .testTarget(
            name: "VentusStormglassTests",
            dependencies: ["VentusStormglass", .product(name: "Ventus", package: "ventus-core")],
            path: "Tests/VentusStormglassTests"),
    ]
)
