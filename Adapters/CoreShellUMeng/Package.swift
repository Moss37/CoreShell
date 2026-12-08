// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CoreShellUMeng",
    platforms: [
        .iOS(.v15)
    ],
    products: [
        .library(
            name: "CoreShellUMeng",
            targets: ["CoreShellUMeng"]
        )
    ],
    dependencies: [
        .package(path: "../.."),
        // CoreShell 统一锁定官方友盟 UMCommon SPM 版本（详见 Adapters/sdk-versions.json）
        .package(url: "https://github.com/umeng/umcommon-ios-spm.git", exact: "7.7.0")
    ],
    targets: [
        .target(
            name: "CoreShellUMeng",
            dependencies: [
                .product(name: "CoreShell", package: "CoreShell"),
                .product(name: "UMCommon", package: "umcommon-ios-spm")
            ],
            path: "Sources/CoreShellUMeng",
            swiftSettings: [
                .enableUpcomingFeature("StrictConcurrency")
            ]
        )
    ]
)
