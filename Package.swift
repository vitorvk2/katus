// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Katus",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "katus", targets: ["katus"]),
        .library(name: "KatusCore", targets: ["KatusCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0"),
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.5.0"),
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.11.2"),
    ],
    targets: [
        .target(
            name: "KatusCore",
            dependencies: [
                .product(name: "GRDB", package: "GRDB.swift"),
                .product(name: "SwiftTerm", package: "SwiftTerm"),
            ],
            resources: [.copy("Telegram/Scripts")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "katus",
            dependencies: [
                "KatusCore",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "KatusCoreTests",
            dependencies: ["KatusCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
