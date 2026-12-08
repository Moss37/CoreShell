// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CoreShellJPush",
    platforms: [
        .iOS(.v15)
    ],
    products: [
        .library(
            name: "CoreShellJPush",
            targets: ["CoreShellJPush"]
        )
    ],
    dependencies: [
        .package(path: "../.."),
        // CoreShell 统一锁定官方极光 JCore / JPush SPM 版本（详见 Adapters/sdk-versions.json）
        .package(url: "https://github.com/jpush/jcore-sdk.git", exact: "5.6.0"),
        .package(url: "https://github.com/jpush/jpush-sdk.git", exact: "6.3.0")
    ],
    targets: [
        .target(
            name: "CoreShellJPush",
            dependencies: [
                .product(name: "CoreShell", package: "CoreShell"),
                .product(name: "JCore", package: "jcore-sdk"),
                .product(name: "JPush", package: "jpush-sdk")
            ],
            path: "Sources/CoreShellJPush",
            swiftSettings: [
                .enableUpcomingFeature("StrictConcurrency")
            ]
        )
    ]
)
