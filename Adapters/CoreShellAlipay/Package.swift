// swift-tools-version: 6.0
import Darwin
import PackageDescription

let localXCFramework = "\(Context.packageDirectory)/Vendor/AlipaySDK.xcframework"
let env = Context.environment

var targets: [Target] = []
var adapterDependencies: [Target.Dependency] = [
    .product(name: "CoreShell", package: "CoreShell")
]

// CoreShell 统一锁定官方 AlipaySDK 版本 15.8.17（详见 Adapters/sdk-versions.json）
if let remoteURL = env["CORESHELL_ALIPAY_XCFRAMEWORK_URL"],
   let remoteChecksum = env["CORESHELL_ALIPAY_XCFRAMEWORK_CHECKSUM"],
   !remoteURL.isEmpty, !remoteChecksum.isEmpty {
    targets.append(.binaryTarget(name: "AlipaySDK", url: remoteURL, checksum: remoteChecksum))
    adapterDependencies.append("AlipaySDK")
} else if access(localXCFramework, F_OK) == 0 {
    targets.append(.binaryTarget(name: "AlipaySDK", path: "Vendor/AlipaySDK.xcframework"))
    adapterDependencies.append("AlipaySDK")
}

targets.append(
    .target(
        name: "CoreShellAlipay",
        dependencies: adapterDependencies,
        path: "Sources/CoreShellAlipay",
        swiftSettings: [
            .enableUpcomingFeature("StrictConcurrency")
        ]
    )
)

let package = Package(
    name: "CoreShellAlipay",
    platforms: [
        .iOS(.v15)
    ],
    products: [
        .library(
            name: "CoreShellAlipay",
            targets: ["CoreShellAlipay"]
        )
    ],
    dependencies: [
        .package(path: "../..")
    ],
    targets: targets
)
