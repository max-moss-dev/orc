// swift-tools-version: 5.10

import PackageDescription

let package = Package(
    name: "Orc",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "Orc", targets: ["Orc"])
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.6.0")
    ],
    targets: [
        .executableTarget(
            name: "Orc",
            dependencies: [.product(name: "Sparkle", package: "Sparkle")],
            path: "Sources/Orc",
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])
            ]
        ),
        .testTarget(
            name: "OrcTests",
            dependencies: ["Orc"],
            path: "Tests/OrcTests"
        )
    ]
)
