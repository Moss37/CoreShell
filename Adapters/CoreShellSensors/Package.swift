// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CoreShellSensors",
    platforms: [
        .iOS(.v15)
    ],
    products: [
        .library(
            name: "CoreShellSensors",
            targets: ["CoreShellSensors"]
        )
    ],
    dependencies: [
        .package(path: "../.."),
        // CoreShell 统一锁定官方神策 SPM 版本（详见 Adapters/sdk-versions.json）
        .package(url: "https://github.com/sensorsdata/sa-sdk-ios-spm.git", exact: "5.0.12")
    ],
    targets: [
        .target(
            name: "CoreShellSensors",
            dependencies: [
                .product(name: "CoreShell", package: "CoreShell"),
                .product(name: "SensorsAnalyticsSDK", package: "sa-sdk-ios-spm")
            ],
            path: "Sources/CoreShellSensors",
            swiftSettings: [
                .enableUpcomingFeature("StrictConcurrency")
            ]
        )
    ]
)
