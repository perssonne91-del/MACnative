// swift-tools-version:5.7
import PackageDescription

let package = Package(
    name: "MACnative",
    platforms: [
        .macOS(.v12)
    ],
    products: [
        .executable(name: "MACnative", targets: ["MACnativeApp"]),
        .executable(name: "macnative", targets: ["macnative"]),
        .library(name: "MACnativeCore", targets: ["MACnativeCore"])
    ],
    targets: [
        .target(
            name: "MACnativeCore",
            path: "Sources/MACnativeCore"
        ),
        .executableTarget(
            name: "MACnativeApp",
            dependencies: ["MACnativeCore"],
            path: "Sources/MACnativeApp"
        ),
        .executableTarget(
            name: "macnative",
            dependencies: ["MACnativeCore"],
            path: "Sources/macnative"
        )
    ]
)
