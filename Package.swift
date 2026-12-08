// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CoreShell",
    defaultLocalization: "zh-Hans",
    platforms: [
        .iOS(.v15)
    ],
    products: [
        .library(
            name: "CoreShell",
            targets: ["CoreShell"]
        ),
        .library(
            name: "CoreShellConsumerKit",
            targets: ["CoreShellConsumerKit"]
        ),
        .library(
            name: "CoreShellTesting",
            targets: ["CoreShellTesting"]
        )
    ],
    targets: [
        .target(
            name: "CoreShell",
            path: "Sources/CoreShell",
            resources: [
                .copy("Resources/PrivacyInfo.xcprivacy"),
                .process("Resources/Localizable.xcstrings")
            ],
            swiftSettings: [
                .enableUpcomingFeature("StrictConcurrency")
            ],
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .target(
            name: "CoreShellConsumerKit",
            dependencies: ["CoreShell"],
            path: "Sources/CoreShellConsumerKit",
            swiftSettings: [
                .enableUpcomingFeature("StrictConcurrency")
            ]
        ),
        .target(
            name: "CoreShellTesting",
            dependencies: ["CoreShell"],
            path: "Sources/CoreShellTesting",
            swiftSettings: [
                .enableUpcomingFeature("StrictConcurrency")
            ]
        ),
        .testTarget(
            name: "CoreShellTests",
            dependencies: ["CoreShell", "CoreShellTesting"],
            path: "Tests/CoreShellTests",
            swiftSettings: [
                .enableUpcomingFeature("StrictConcurrency")
            ]
        ),
        .testTarget(
            name: "CoreShellConsumerKitTests",
            dependencies: ["CoreShell", "CoreShellConsumerKit", "CoreShellTesting"],
            path: "Tests/CoreShellConsumerKitTests",
            swiftSettings: [
                .enableUpcomingFeature("StrictConcurrency")
            ]
        )
    ]
)
