// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OpenMotraKit",
    platforms: [
        .iOS(.v17),
        .watchOS(.v10),
        .macOS(.v14),
    ],
    products: [
        .library(name: "WearableBridge", targets: ["WearableBridge"]),
        .library(name: "OpenKineticCore", targets: ["OpenKineticCore"]),
        .library(name: "OpenMotraDomain", targets: ["OpenMotraDomain"]),
    ],
    targets: [
        .target(
            name: "WearableBridge",
            dependencies: []
        ),
        .target(
            name: "OpenKineticCore",
            dependencies: ["WearableBridge"]
        ),
        .target(
            name: "OpenMotraDomain",
            dependencies: ["WearableBridge", "OpenKineticCore"],
            resources: [
                .process("Resources")
            ]
        ),
        .testTarget(
            name: "OpenMotraKitTests",
            dependencies: ["WearableBridge", "OpenKineticCore", "OpenMotraDomain"]
        ),
    ]
)
