#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
XCFRAMEWORK_PATH="${1:-${ROOT_DIR}/CoreShell-Release/SDK/CoreShell.xcframework}"
HOST_DIR="${ROOT_DIR}/.build/xcframework-smoke-host"

if [[ ! -d "${XCFRAMEWORK_PATH}" ]]; then
  echo "ERROR: XCFramework not found at ${XCFRAMEWORK_PATH}. Run ./Scripts/build-xcframework.sh first."
  exit 1
fi

SIM_ID="${SIMULATOR_ID:-}"
if [[ -z "${SIM_ID}" ]]; then
  SIM_ID="$(xcrun simctl list devices available | grep " (Booted)" | head -n 1 | sed -E 's/.*\(([0-9A-F-]+)\) \(Booted\).*/\1/' || true)"
fi
if [[ -z "${SIM_ID}" ]]; then
  SIM_ID="$(xcrun simctl list devices available | grep "iPhone" | head -n 1 | sed -E 's/.*\(([0-9A-F-]+)\).*/\1/')"
fi

echo "==> 1. Preparing isolated binary-only host project at ${HOST_DIR}..."
rm -rf "${HOST_DIR}"
mkdir -p "${HOST_DIR}/Sources" "${HOST_DIR}/Tests"

cat > "${HOST_DIR}/project.yml" <<EOF
name: CoreShellBinarySmokeHost
options:
  bundleIdPrefix: com.enterprise.smoke
  deploymentTarget:
    iOS: "15.0"
settings:
  base:
    SWIFT_VERSION: "6.0"

targets:
  CoreShellBinarySmokeHost:
    type: application
    platform: iOS
    sources:
      - path: Sources
    dependencies:
      - framework: ${XCFRAMEWORK_PATH}
        embed: true
    settings:
      base:
        PRODUCT_BUNDLE_IDENTIFIER: com.enterprise.smoke.binaryhost
        GENERATE_INFOPLIST_FILE: YES
        INFOPLIST_KEY_UIApplicationSupportsIndirectInputEvents: YES
        INFOPLIST_KEY_UILaunchScreen_Generation: YES
        INFOPLIST_KEY_UIApplicationSceneManifest_Generation: YES

  CoreShellBinarySmokeHostTests:
    type: bundle.unit-test
    platform: iOS
    sources:
      - path: Tests
    dependencies:
      - target: CoreShellBinarySmokeHost
      - framework: ${XCFRAMEWORK_PATH}
    settings:
      base:
        PRODUCT_BUNDLE_IDENTIFIER: com.enterprise.smoke.binaryhost.tests
        GENERATE_INFOPLIST_FILE: YES
EOF

cat > "${HOST_DIR}/Sources/SmokeAppDelegate.swift" <<'EOF'
import CoreShell
import UIKit

struct SmokeHomeRoute: ShellRoute {
    static var pathPattern: String { "/smoke/home" }
}

struct SmokeBootstrapTask: ShellLaunchTask {
    static var identifier: String { "smoke.critical.bootstrap" }
    let phase: ShellLaunchPhase = .preConsentCritical

    func execute(context: ShellLaunchContext) async throws {
        context.container.register(String.self, scope: .singleton) { "binary-sdk-ready" }
    }
}

struct SmokeModule: ShellModule {
    func launchTasks() -> [any ShellLaunchTask] {
        [SmokeBootstrapTask()]
    }

    @MainActor
    func registerRoutes(to router: any ShellRouterProtocol) {
        router.register(pattern: SmokeHomeRoute.pathPattern) { _ in
            let vc = ShellViewController()
            vc.title = "BinaryHostReady"
            return vc
        }
    }
}

@main
final class SmokeAppDelegate: ShellAppDelegate {
    override func configureShell() -> ShellConfig {
        ShellConfig(
            appName: "BinarySmokeHost",
            environment: .production,
            baseURL: URL(string: "https://api.example.com")!,
            theme: .defaultBrand(),
            privacyConsentRequired: false
        )
    }

    override func registerModules(in registry: ShellModuleRegistry) {
        registry.register(SmokeModule())
    }

    override func rootViewController() -> UIViewController {
        let root = ShellViewController()
        root.title = "SmokeRoot"
        return ShellNavigationController(rootViewController: root)
    }
}
EOF

cat > "${HOST_DIR}/Tests/BinarySDKAcceptanceTests.swift" <<'EOF'
import CoreShell
import UIKit
import XCTest
@testable import CoreShellBinarySmokeHost

final class BinarySDKAcceptanceTests: XCTestCase {
    @MainActor
    func testBinaryXCFrameworkImportLinkResourceLoadingAndLaunch() async throws {
        // 1. 验证二进制框架 Bundle 资源（PrivacyInfo.xcprivacy）已随动态库打包并可在运行时读取解析
        let frameworkBundle = Bundle.coreShell
        let privacyURL = frameworkBundle.url(forResource: "PrivacyInfo", withExtension: "xcprivacy")
        XCTAssertNotNil(privacyURL, "PrivacyInfo.xcprivacy must be embedded inside CoreShell.framework bundle")
        if let privacyURL {
            let rawData = try Data(contentsOf: privacyURL)
            let plist = try PropertyListSerialization.propertyList(from: rawData, format: nil) as? [String: Any]
            XCTAssertNotNil(plist?["NSPrivacyAccessedAPITypes"])
        }

        // 2. 验证宿主 App 启动屏障、容器解析与同步路由跳转在纯二进制依赖下完整工作
        guard let appDelegate = UIApplication.shared.delegate as? SmokeAppDelegate else {
            return XCTFail("Expected SmokeAppDelegate as host application delegate")
        }
        await appDelegate.executeLaunchPipeline()
        XCTAssertEqual(appDelegate.launchState, .ready)
        XCTAssertEqual(Shell.container.resolve(String.self), "binary-sdk-ready")

        var routedTitle: String?
        let isolatedRouter = DefaultShellRouter { vc, _ in
            routedTitle = vc.title
        }
        SmokeModule().registerRoutes(to: isolatedRouter)
        XCTAssertTrue(isolatedRouter.open(SmokeHomeRoute()))
        XCTAssertEqual(routedTitle, "BinaryHostReady")

        // 3. 验证磁盘缓存读写、超预算保护与统一文件传输服务在二进制 ABI 下正常工作
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("BinaryHostCache-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let cache = ShellDiskCache(directoryName: "Smoke", maxBytes: 64, maxMemoryBytes: 64, baseDirectory: tempDir)
        let ok = await cache.set(Data("binary-ok".utf8), forKey: "k1")
        let rejected = await cache.set(Data(repeating: 0xFF, count: 128), forKey: "k1")
        let readBack = await cache.data(forKey: "k1")
        XCTAssertTrue(ok)
        XCTAssertFalse(rejected)
        XCTAssertEqual(readBack, Data("binary-ok".utf8))

        let initialTransfers = await Shell.transfers.allTasks()
        XCTAssertTrue(initialTransfers.isEmpty)

        // 4. 验证流式文件 SHA-256 与完整性规则模型在二进制 ABI 下可正常调用
        let sampleFile = tempDir.appendingPathComponent("integrity.bin")
        let payload = Data("binary-host-sha256-verify".utf8)
        try payload.write(to: sampleFile, options: .atomic)
        let fileHash = try ShellCrypto.sha256Hex(ofFileAt: sampleFile)
        let integrity = ShellTransferIntegrity(expectedBytes: Int64(payload.count), expectedSHA256Hex: fileHash)
        XCTAssertEqual(integrity.expectedSHA256Hex, ShellCrypto.sha256Hex(payload))

        // 5. 验证图像处理与二维码生成/识别在二进制 XCFramework ABI 下正常工作
        let qrData = try await ShellBarcodeProcessor.generateQRCodePNGData(
            payload: "https://binary.example.com/smoke.ipa",
            sizePixels: 256
        )
        let detected = try await ShellBarcodeProcessor.detectQRCodes(in: qrData)
        XCTAssertEqual(detected, ["https://binary.example.com/smoke.ipa"])
        if let transform = ShellImageTransform(width: 64, height: 64, resize: .fit, cornerRadius: 12) {
            let processed = try await Shell.images.processImage(data: qrData, cacheKey: "smoke-qr", transform: transform)
            XCTAssertEqual(processed.cgImage?.width, 64)
        }

        // 6. 验证 CoreShellServices 协议 SPI、两阶段隐私门禁与自定义 Adapter 在纯二进制 XCFramework 下无缝工作
        @MainActor
        final class BinarySmokePayAdapter: ShellPayProvider {
            let identifier = "smoke.custom.pay"
            let channel: ShellPayChannel = .custom("smoke_pay")
            let isInstalled = true
            var activated = false
            func activate(config: ShellConfig) { activated = true }
            func pay(order: ShellPayOrder) async -> ShellPayResult { .success(transactionId: "bin_tx_01") }
        }
        let isolatedRuntime = ShellRuntime(config: Shell.config)
        let payAdapter = BinarySmokePayAdapter()
        ShellPay.register(payAdapter, in: isolatedRuntime.services)
        XCTAssertFalse(payAdapter.activated)
        isolatedRuntime.services.activateAfterPrivacyAgreed()
        XCTAssertTrue(payAdapter.activated)
        let payResult = await ShellPay.pay(ShellPayOrder(channel: .custom("smoke_pay"), payload: [:]), in: isolatedRuntime.services)
        XCTAssertEqual(payResult, .success(transactionId: "bin_tx_01"))
    }
}
EOF

echo "==> 2. Generating Xcode project for binary host..."
xcodegen generate --spec "${HOST_DIR}/project.yml" --project "${HOST_DIR}"

echo "==> 3. Building & running binary-only host XCTest on Simulator (${SIM_ID})..."
xcodebuild test \
  -project "${HOST_DIR}/CoreShellBinarySmokeHost.xcodeproj" \
  -scheme CoreShellBinarySmokeHost \
  -destination "platform=iOS Simulator,id=${SIM_ID}" \
  CODE_SIGNING_ALLOWED=NO

echo "==> ✓ Binary XCFramework host acceptance PASSED!"
