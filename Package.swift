// swift-tools-version: 5.10

import PackageDescription

let package = Package(
    name: "Orc",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "Orc", targets: ["Orc"])
    ],
    targets: [
        .executableTarget(
            name: "Orc",
            path: "Sources/Orc"
        ),
        .testTarget(
            name: "OrcTests",
            dependencies: ["Orc"],
            path: "Tests/OrcTests"
        )
    ]
)
