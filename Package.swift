// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "VoltDashCore",
    platforms: [
        .iOS(.v17),
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "VoltDashCore",
            targets: ["VoltDashCore"]
        )
    ],
    targets: [
        .target(
            name: "VoltDashCore",
            path: "Sources/VoltDashCore",
            linkerSettings: [
                .linkedLibrary("z")
            ]
        ),
        .testTarget(
            name: "VoltDashCoreTests",
            dependencies: ["VoltDashCore"],
            path: "Tests/VoltDashCoreTests"
        )
    ]
)
