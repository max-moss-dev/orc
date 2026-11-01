// swift-tools-version: 5.9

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
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.6.0"),
        .package(url: "https://github.com/migueldeicaza/SwiftTerm", exact: "1.20.0")
    ],
    targets: [
        .executableTarget(
            name: "Orc",
            dependencies: [.product(name: "Sparkle", package: "Sparkle"), .product(name: "SwiftTerm", package: "SwiftTerm")],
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
