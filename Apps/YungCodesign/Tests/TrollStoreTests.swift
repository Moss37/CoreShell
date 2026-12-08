import Foundation
import XCTest
@testable import YungCodesign

final class TrollStoreTests: XCTestCase {

    // MARK: - 1. CLI 参数顺序严格对齐 RootHelper/main.m & TSApplicationsManager.m

    func testCommandBuilderExactArgumentVectors() {
        XCTAssertEqual(
            TrollStoreCommandBuilder.installArguments(ipaPath: "/tmp/App.ipa", method: .custom, force: false),
            ["install", "custom", "/tmp/App.ipa"]
        )
        XCTAssertEqual(
            TrollStoreCommandBuilder.installArguments(ipaPath: "/tmp/App.tipa", method: .installd, force: true, skipUICache: true),
            ["install", "force", "installd", "skip-uicache", "/tmp/App.tipa"]
        )
        XCTAssertEqual(
            TrollStoreCommandBuilder.uninstallByBundleIDArguments(bundleID: "com.demo.app", method: .installd),
            ["uninstall", "installd", "com.demo.app"]
        )
        XCTAssertEqual(
            TrollStoreCommandBuilder.uninstallByPathArguments(appBundlePath: "/var/containers/Bundle/Application/UUID/Demo.app", method: .custom),
            ["uninstall-path", "custom", "/var/containers/Bundle/Application/UUID/Demo.app"]
        )
        XCTAssertEqual(
            TrollStoreCommandBuilder.modifyRegistrationArguments(appBundlePath: "/path/Demo.app", state: .system),
            ["modify-registration", "/path/Demo.app", "System"]
        )
    }

    // MARK: - 2. URL Scheme 规则对齐 TSSceneDelegate.m

    func testURLSchemeInstallAndEnableJIT() async throws {
        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let paths = WorkspacePaths(rootURL: tempRoot)
        let service = TrollStoreService(workspacePaths: paths, localServerPort: 13141)

        let ipaPath = paths.signedAppsURL.appendingPathComponent("Demo/Demo.tipa").path
        let schemeURL = try await service.makeURLSchemeInstallURL(forLocalPackagePath: ipaPath)
        let components = URLComponents(url: schemeURL, resolvingAgainstBaseURL: false)

        XCTAssertEqual(components?.scheme, "apple-magnifier")
        XCTAssertEqual(components?.host, "install")
        XCTAssertEqual(
            components?.queryItems?.first(where: { $0.name == "url" })?.value,
            "http://127.0.0.1:13141/Application/SignedApplication/Demo/Demo.tipa"
        )

        let jitURL = TrollStoreURLBuilder.enableJITURL(forBundleID: "com.demo.app")
        XCTAssertEqual(jitURL?.absoluteString, "apple-magnifier://enable-jit?bundle-id=com.demo.app")
    }

    // MARK: - 3. 容器扫描规则严格对齐 TSUtil.m（仅识别 _TrollStore 标记并排除 TrollStore.app 本体）

    func testScanInstalledAppsFollowsMarkerAndExclusionRules() async throws {
        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let fm = FileManager.default

        // 容器 A：合法的 TrollStore 应用（含 _TrollStore 标记）
        let containerA = tempRoot.appendingPathComponent("UUID-APP-A")
        let appA = containerA.appendingPathComponent("Demo.app")
        try fm.createDirectory(at: appA, withIntermediateDirectories: true)
        try Data().write(to: containerA.appendingPathComponent(TrollStoreConstants.activeMarker))
        let plistA: [String: Any] = [
            "CFBundleIdentifier": "com.demo.trollapp",
            "CFBundleDisplayName": "Demo TrollApp",
            "CFBundleShortVersionString": "3.1.0"
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plistA, format: .xml, options: 0)
        try plistData.write(to: appA.appendingPathComponent("Info.plist"))

        // 容器 B：普通 AppStore 应用（无 _TrollStore 标记 -> 必须忽略）
        let containerB = tempRoot.appendingPathComponent("UUID-APP-B")
        try fm.createDirectory(at: containerB.appendingPathComponent("Regular.app"), withIntermediateDirectories: true)

        // 容器 C：TrollStore.app 本体（虽有 _TrollStore 标记但必须排除）
        let containerC = tempRoot.appendingPathComponent("UUID-TROLLSTORE")
        try fm.createDirectory(at: containerC.appendingPathComponent("TrollStore.app"), withIntermediateDirectories: true)
        try Data().write(to: containerC.appendingPathComponent(TrollStoreConstants.activeMarker))

        let service = TrollStoreService(
            workspacePaths: WorkspacePaths(rootURL: tempRoot),
            bundleContainersRoot: tempRoot.path
        )
        let scanned = await service.scanInstalledApps()

        XCTAssertEqual(scanned.count, 1)
        XCTAssertEqual(scanned.first?.bundleID, "com.demo.trollapp")
        XCTAssertEqual(scanned.first?.displayName, "Demo TrollApp")
        XCTAssertEqual(scanned.first?.version, "3.1.0")
        XCTAssertEqual(scanned.first?.markerName, "_TrollStore")
    }

    // MARK: - 4. Direct RootHelper 安装/卸载 & 错误码（171 可强制重试、182/184 非致命告警）

    func testDirectHelperInstallUninstallAndErrorCodes() async throws {
        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let fm = FileManager.default
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)

        // 创建可执行占位 helper 文件
        let fakeHelper = tempRoot.appendingPathComponent("trollstorehelper")
        try Data("#!/bin/sh\n".utf8).write(to: fakeHelper)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeHelper.path)

        let spy = SpyTrollStoreExecutor()
        let service = TrollStoreService(
            workspacePaths: WorkspacePaths(rootURL: tempRoot),
            executor: spy,
            customHelperPath: fakeHelper.path
        )

        // 场景 1：正常安装 (exitCode 0)
        await spy.setNextExitCode(0)
        let outcome = try await service.installPackage(at: "/tmp/Test.ipa", method: .custom, force: false)
        XCTAssertEqual(outcome, .installedDirectly)
        let lastArgs = await spy.lastArguments()
        XCTAssertEqual(lastArgs, ["install", "custom", "/tmp/Test.ipa"])

        // 场景 2：171 冲突错误应标记 canRetryWithForce = true
        await spy.setNextExitCode(171)
        do {
            _ = try await service.installPackage(at: "/tmp/Test.ipa")
            XCTFail("Expected TrollStoreError 171")
        } catch let error as TrollStoreError {
            XCTAssertTrue(error.canRetryWithForce)
        }

        // 场景 3：182 开发者模式告警为非致命成功
        await spy.setNextExitCode(182)
        let warningOutcome = try await service.installPackage(at: "/tmp/Test.tipa")
        if case .installedWithWarning(let warn) = warningOutcome {
            XCTAssertTrue(warn.isNonFatalWarning)
        } else {
            XCTFail("Expected installedWithWarning for exit code 182")
        }

        // 场景 4：按 Bundle ID 卸载
        await spy.setNextExitCode(0)
        try await service.uninstallApp(bundleID: "com.demo.trollapp", method: .installd)
        let uninstallArgs = await spy.lastArguments()
        XCTAssertEqual(uninstallArgs, ["uninstall", "installd", "com.demo.trollapp"])
    }
}

private actor SpyTrollStoreExecutor: TrollStoreProcessExecutor {
    private var nextCode = 0
    private var recordedArgs: [String] = []

    func setNextExitCode(_ code: Int) { nextCode = code }
    func lastArguments() -> [String] { recordedArgs }

    func executeRootHelper(at helperPath: String, arguments: [String]) async -> TrollStoreExecutionResult {
        recordedArgs = arguments
        return TrollStoreExecutionResult(exitCode: nextCode)
    }
}
