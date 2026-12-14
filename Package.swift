// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "KotoVN",
    platforms: [
        .macOS(.v14),
        .iOS(.v17)
    ],
    products: [
        .library(
            name: "KotoVNKit",
            targets: ["KotoVNKit"]
        )
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0")
    ],
    targets: [
        .target(
            name: "KotoVNKit",
            dependencies: [
                .product(name: "GRDB", package: "GRDB.swift")
            ],
            path: "KotoVN",
            exclude: [
                "Info.plist",
                "KotoVN.entitlements",
                "Resources/Assets.xcassets"
            ],
            resources: [
                .process("Resources")
            ]
        ),
        .testTarget(
            name: "KotoVNTests",
            dependencies: ["KotoVNKit"],
            path: "Tests/KotoVNTests"
        )
    ]
)
