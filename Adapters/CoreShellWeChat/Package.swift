// swift-tools-version: 6.0
import Darwin
import PackageDescription

let localXCFramework = "\(Context.packageDirectory)/Vendor/WechatOpenSDK.xcframework"
let env = Context.environment

var targets: [Target] = []
var adapterDependencies: [Target.Dependency] = [
    .product(name: "CoreShell", package: "CoreShell")
]

// CoreShell 统一锁定官方 WechatOpenSDK 版本 2.1.0（详见 Adapters/sdk-versions.json）
if let remoteURL = env["CORESHELL_WECHAT_XCFRAMEWORK_URL"],
   let remoteChecksum = env["CORESHELL_WECHAT_XCFRAMEWORK_CHECKSUM"],
   !remoteURL.isEmpty, !remoteChecksum.isEmpty {
    targets.append(.binaryTarget(name: "WechatOpenSDK", url: remoteURL, checksum: remoteChecksum))
    adapterDependencies.append("WechatOpenSDK")
} else if access(localXCFramework, F_OK) == 0 {
    targets.append(.binaryTarget(name: "WechatOpenSDK", path: "Vendor/WechatOpenSDK.xcframework"))
    adapterDependencies.append("WechatOpenSDK")
}

targets.append(
    .target(
        name: "CoreShellWeChat",
        dependencies: adapterDependencies,
        path: "Sources/CoreShellWeChat",
        swiftSettings: [
            .enableUpcomingFeature("StrictConcurrency")
        ]
    )
)

let package = Package(
    name: "CoreShellWeChat",
    platforms: [
        .iOS(.v15)
    ],
    products: [
        .library(
            name: "CoreShellWeChat",
            targets: ["CoreShellWeChat"]
        )
    ],
    dependencies: [
        .package(path: "../..")
    ],
    targets: targets
)
