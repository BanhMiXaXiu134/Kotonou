// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Kotonou",
    platforms: [
        .macOS(.v14),
        .iOS(.v17)
    ],
    products: [
        .library(
            name: "KotonouKit",
            targets: ["KotonouKit"]
        )
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0")
    ],
    targets: [
        .target(
            name: "KotonouKit",
            dependencies: [
                .product(name: "GRDB", package: "GRDB.swift")
            ],
            path: "Kotonou",
            exclude: [
                "Info.plist",
                "Kotonou.entitlements",
                "Resources/Assets.xcassets"
            ],
            resources: [
                .process("Resources")
            ]
        ),
        .testTarget(
            name: "KotonouTests",
            dependencies: ["KotonouKit"],
            path: "Tests/KotonouTests"
        )
    ]
)
