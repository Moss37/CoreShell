// swift-tools-version: 6.0
import Darwin
import PackageDescription

let localXCFramework = "\(Context.packageDirectory)/Vendor/JVerification.xcframework"
let env = Context.environment

var targets: [Target] = []
var adapterDependencies: [Target.Dependency] = [
    .product(name: "CoreShell", package: "CoreShell")
]

// CoreShell 统一锁定运营商一键登录 SDK 版本 3.2.0（详见 Adapters/sdk-versions.json）
if let remoteURL = env["CORESHELL_ONECLICK_XCFRAMEWORK_URL"],
   let remoteChecksum = env["CORESHELL_ONECLICK_XCFRAMEWORK_CHECKSUM"],
   !remoteURL.isEmpty, !remoteChecksum.isEmpty {
    targets.append(.binaryTarget(name: "JVerification", url: remoteURL, checksum: remoteChecksum))
    adapterDependencies.append("JVerification")
} else if access(localXCFramework, F_OK) == 0 {
    targets.append(.binaryTarget(name: "JVerification", path: "Vendor/JVerification.xcframework"))
    adapterDependencies.append("JVerification")
}

targets.append(
    .target(
        name: "CoreShellOneClickAuth",
        dependencies: adapterDependencies,
        path: "Sources/CoreShellOneClickAuth",
        swiftSettings: [
            .enableUpcomingFeature("StrictConcurrency")
        ]
    )
)

let package = Package(
    name: "CoreShellOneClickAuth",
    platforms: [
        .iOS(.v15)
    ],
    products: [
        .library(
            name: "CoreShellOneClickAuth",
            targets: ["CoreShellOneClickAuth"]
        )
    ],
    dependencies: [
        .package(path: "../..")
    ],
    targets: targets
)
