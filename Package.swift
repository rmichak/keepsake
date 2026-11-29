// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Keepsake",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "KeepsakeCore", targets: ["KeepsakeCore"]),
        .executable(name: "keepsake-cli", targets: ["keepsake-cli"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift", from: "7.12.0"),
    ],
    targets: [
        .target(
            name: "KeepsakeCore",
            dependencies: [.product(name: "GRDB", package: "GRDB.swift")],
            resources: [.copy("Resources/places.tsv")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "keepsake-cli",
            dependencies: ["KeepsakeCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "KeepsakeCoreTests",
            dependencies: ["KeepsakeCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
