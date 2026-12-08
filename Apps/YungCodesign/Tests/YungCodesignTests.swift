import CoreShell
import CoreShellTesting
import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers
import XCTest
@testable import YungCodesign

final class YungCodesignTests: XCTestCase {

    func testMobileProvisionParserExtractsEmbeddedXMLPlist() {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Name</key>
            <string>Enterprise AdHoc Profile</string>
            <key>UUID</key>
            <string>11111111-2222-3333-4444-555555555555</string>
            <key>TeamName</key>
            <string>Enterprise Co.</string>
            <key>TeamIdentifier</key>
            <array>
                <string>65A5F4SR78</string>
            </array>
            <key>ProvisionsAllDevices</key>
            <true/>
        </dict>
        </plist>
        """
        // 模拟 CMS/PKCS#7 二进制头尾包裹
        var raw = Data([0x30, 0x82, 0x01, 0x00])
        raw.append(Data(xml.utf8))
        raw.append(Data([0xAA, 0xBB, 0xCC]))

        let profile = MobileProvisionParser.parse(data: raw)
        XCTAssertNotNil(profile)
        XCTAssertEqual(profile?.name, "Enterprise AdHoc Profile")
        XCTAssertEqual(profile?.primaryTeamID, "65A5F4SR78")
        XCTAssertEqual(profile?.provisionsAllDevices, true)
    }

    func testApplicationImportSignAndOTAManifestGeneration() async throws {
        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let paths = WorkspacePaths(rootURL: tempRoot)
        paths.ensureDirectoriesExist()

        let mockIPA = tempRoot.appendingPathComponent("SampleApp.ipa")
        try Data("FAKE-IPA-BYTES".utf8).write(to: mockIPA)

        let appService = ApplicationService(paths: paths)
        let certService = CertificateService(paths: paths, keychain: InMemoryKeychainStorage())
        let codesignService = CodesignService(
            paths: paths,
            appService: appService,
            certService: certService,
            network: MockNetworkClient()
        )

        let imported = try await appService.importIPA(from: mockIPA)
        let unsigned = await appService.unsignedApps
        XCTAssertEqual(unsigned.count, 1)
        XCTAssertEqual(imported.dirName, "SampleApp")

        let options = CodesignOptions(
            bundleName: "SampleApp Signed",
            bundleIdentifier: "com.enterprise.sample.resigned",
            bundleVersion: "2.1.0",
            outputFileName: "SampleApp_resigned",
            installAfterSign: true
        )
        let signed = try await codesignService.performSign(app: imported, options: options)
        XCTAssertTrue(signed.isResigned)
        XCTAssertEqual(signed.bundleIdentifier, "com.enterprise.sample.resigned")

        let manifest = try await codesignService.generateOTAManifest(for: signed, localPort: 13141)
        XCTAssertTrue(FileManager.default.fileExists(atPath: manifest.fileURL.path))
        let decodedData = Data(base64Encoded: manifest.base64)
        XCTAssertNotNil(decodedData)
        let plistString = String(data: decodedData ?? Data(), encoding: .utf8) ?? ""
        XCTAssertTrue(plistString.contains("com.enterprise.sample.resigned"))
        XCTAssertTrue(plistString.contains("http://127.0.0.1:13141/Application/SignedApplication/SampleApp/SampleApp_resigned.ipa"))

        try await appService.delete(signed)
        let remainingSigned = await appService.signedApps
        XCTAssertTrue(remainingSigned.isEmpty)
    }

    func testCertificatePasswordStoredInKeychain() async throws {
        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let keychain = InMemoryKeychainStorage()
        let service = CertificateService(paths: WorkspacePaths(rootURL: tempRoot), keychain: keychain)

        try await service.savePassword("secret-p12-pass", forCertificateFileName: "dev.p12")
        let readBack = await service.password(forCertificateFileName: "dev.p12")
        XCTAssertEqual(readBack, "secret-p12-pass")
    }

    @MainActor
    func testDownloadServiceAndViewControllerReentryCancelAndRetryViaShellTransferService() async throws {
        let sandbox = TemporaryStorageSandbox(prefix: "YungCodesignDownload")
        let clock = TestClock()
        let driver = ControllableTransferDriver()
        let transferService = sandbox.makeTransferService(driver: driver, clock: clock)

        let paths = WorkspacePaths(rootURL: sandbox.rootURL.appendingPathComponent("Workspace"))
        paths.ensureDirectoriesExist()
        let appService = ApplicationService(paths: paths)
        let spyHUD = SpyHUD()
        let downloadService = DownloadService(
            appService: appService,
            transferService: transferService,
            hud: spyHUD
        )

        // 1) 取消下载不得损坏工作区 Downloads 目录下已存在的同名旧 IPA
        let cancelURL = URL(string: "https://example.com/packages/ExistingTool.ipa")!
        let existingLocalPackage = paths.downloadsURL.appendingPathComponent("ExistingTool.ipa")
        let originalBytes = Data("ORIGINAL-EXISTING-TOOL-IPA".utf8)
        try originalBytes.write(to: existingLocalPackage, options: .atomic)

        let cancelTaskID = await downloadService.enqueueDownloadAndWait(name: "ExistingTool", url: cancelURL)
        await driver.waitForStart(of: cancelURL)
        try await driver.emitProgress(
            for: cancelURL,
            chunk: Data("PARTIAL-NEW-VERSION".utf8),
            bytesTransferred: 19,
            totalBytes: 200
        )
        await downloadService.cancelDownload(id: cancelTaskID)
        _ = try await waitForBusinessStatus(
            id: cancelTaskID,
            in: downloadService,
            description: "cancelled status"
        ) { $0 == .cancelled }
        XCTAssertEqual(try Data(contentsOf: existingLocalPackage), originalBytes)
        XCTAssertEqual(sandbox.stagingFileCount(), 0)

        // 2) 页面离开再返回仍能看到同一任务最新进度
        let appURL = URL(string: "https://example.com/packages/EnterpriseDemo.ipa")!
        let vcFirstVisit = DownloadViewController(downloadService: downloadService)
        _ = vcFirstVisit.view
        vcFirstVisit.startObservingTransfers()

        let taskID = await downloadService.enqueueDownloadAndWait(name: "EnterpriseDemo", url: appURL)
        let transferID = ShellTransferID(rawValue: taskID)
        await driver.waitForStart(of: appURL)
        try await driver.emitProgress(
            for: appURL,
            chunk: Data(repeating: 0x33, count: 30),
            bytesTransferred: 30,
            totalBytes: 100
        )

        try await waitForViewControllerRender(
            id: taskID,
            in: vcFirstVisit,
            service: downloadService,
            description: "first visit 30 bytes progress"
        ) { status in
            if case let .downloading(_, bytes, _) = status { return bytes == 30 }
            return false
        }

        // 用户离开下载页：停止页面订阅，底层传输继续推进到 80%
        vcFirstVisit.stopObservingTransfers()
        try await driver.emitProgress(
            for: appURL,
            chunk: Data(repeating: 0x44, count: 50),
            bytesTransferred: 80,
            totalBytes: 100
        )
        _ = try await waitForTransferSnapshot(
            id: transferID,
            in: transferService,
            description: "transfer 80 bytes while page away"
        ) { $0.state.progress?.bytesTransferred == 80 }

        // 用户重新进入下载页：立即观察到 80% 最新进度
        let vcReentered = DownloadViewController(downloadService: downloadService)
        _ = vcReentered.view
        vcReentered.startObservingTransfers()

        try await waitForViewControllerRender(
            id: taskID,
            in: vcReentered,
            service: downloadService,
            description: "re-entered page 80 bytes progress"
        ) { status in
            if case let .downloading(_, bytes, _) = status { return bytes == 80 }
            return false
        }

        // 3) 注入首次失败：先确定性等待传输层与业务层均落定为 .failed，再发起重试
        await driver.fail(for: appURL, error: .networkUnavailable)
        _ = try await waitForTransferSnapshot(
            id: transferID,
            in: transferService,
            description: "transfer failed(.networkUnavailable)"
        ) { snap in
            if case .failed(.networkUnavailable) = snap.state { return true }
            return false
        }
        _ = try await waitForBusinessStatus(
            id: taskID,
            in: downloadService,
            description: "business failed status"
        ) { status in
            if case .failed = status { return true }
            return false
        }

        // 4) 重试后依次确定性等待：传输层 .succeeded -> 业务层 .completed -> 页面渲染 .completed
        let finalIPABytes = Data("FINAL-ENTERPRISE-DEMO-IPA-PAYLOAD".utf8)
        await driver.enqueuePreset(.succeed(finalIPABytes), for: appURL)
        await downloadService.retryDownload(id: taskID)

        _ = try await waitForTransferSnapshot(
            id: transferID,
            in: transferService,
            description: "retried transfer succeeded"
        ) { snap in
            if case .succeeded = snap.state, snap.attemptCount == 2 { return true }
            return false
        }
        _ = try await waitForBusinessStatus(
            id: taskID,
            in: downloadService,
            description: "business import completed"
        ) { status in
            if case .completed = status { return true }
            return false
        }
        try await waitForViewControllerRender(
            id: taskID,
            in: vcReentered,
            service: downloadService,
            description: "VC rendered completed"
        ) { status in
            if case .completed = status { return true }
            return false
        }
        vcReentered.stopObservingTransfers()

        // 验证任务记录未重复、Downloads 目录下未产生重复文件、已导入未签名列表且严格只发 1 次成功通知
        let matchingItems = downloadService.tasks.filter { $0.sourceURL == appURL }
        XCTAssertEqual(matchingItems.count, 1)
        XCTAssertEqual(matchingItems.first?.id, taskID)

        let downloadedFiles = try FileManager.default.contentsOfDirectory(
            at: paths.downloadsURL,
            includingPropertiesForKeys: nil
        ).filter { $0.lastPathComponent.contains("EnterpriseDemo") }
        XCTAssertEqual(downloadedFiles.count, 1)
        XCTAssertEqual(try Data(contentsOf: downloadedFiles[0]), finalIPABytes)

        let unsignedApps = await appService.unsignedApps
        XCTAssertTrue(unsignedApps.contains(where: { $0.dirName == "EnterpriseDemo" }))
        let demoToasts = spyHUD.toasts.filter { $0.message.contains("EnterpriseDemo") }
        XCTAssertEqual(demoToasts.count, 1)
    }

    @MainActor
    func testIntegrityCheckPreservesOldFileAndImportFailureRetriesWithoutSecondNetworkRequest() async throws {
        let sandbox = TemporaryStorageSandbox(prefix: "YungCodesignIntegrityAndImportRetry")
        let driver = ControllableTransferDriver()
        let transferService = sandbox.makeTransferService(driver: driver)

        let paths = WorkspacePaths(rootURL: sandbox.rootURL.appendingPathComponent("Workspace"))
        paths.ensureDirectoriesExist()
        let appService = ApplicationService(paths: paths)
        let spyHUD = SpyHUD()

        final class FlakyImporterBox: @unchecked Sendable {
            private let lock = NSLock()
            private var calls = 0
            func nextCallIndex() -> Int {
                lock.withLock {
                    calls += 1
                    return calls
                }
            }
            var totalCalls: Int { lock.withLock { calls } }
        }

        let importerBox = FlakyImporterBox()
        let downloadService = DownloadService(
            appService: appService,
            transferService: transferService,
            hud: spyHUD,
            packageImporter: { packageURL in
                let call = importerBox.nextCallIndex()
                if call == 1 {
                    throw NSError(
                        domain: "YungCodesign.Import",
                        code: 500,
                        userInfo: [NSLocalizedDescriptionKey: "模拟首次解压导入空间不足"]
                    )
                }
                return try await appService.importIPA(from: packageURL)
            }
        )

        // 1) 完整性摘要校验失败时：Downloads 目录下已有旧文件必须完好无损，不触发导入
        let guardedURL = URL(string: "https://example.com/packages/GuardedApp.ipa")!
        let existingGuardedFile = paths.downloadsURL.appendingPathComponent("GuardedApp.ipa")
        let preservedBytes = Data("PRESERVED-GUARDED-APP-V1".utf8)
        try preservedBytes.write(to: existingGuardedFile, options: .atomic)

        let expectedValidPayload = Data("VALID-V2-IPA-CONTENT-FOR-IMPORT".utf8)
        let expectedSHA256 = ShellCrypto.sha256Hex(expectedValidPayload)

        await driver.enqueuePreset(.succeed(Data("CORRUPTED-TAMPERED-BYTES".utf8)), for: guardedURL)
        let guardedTaskID = await downloadService.enqueueDownloadAndWait(
            name: "GuardedApp",
            url: guardedURL,
            integrity: ShellTransferIntegrity(
                expectedBytes: Int64(expectedValidPayload.count),
                expectedSHA256Hex: expectedSHA256
            )
        )
        _ = try await waitForBusinessStatus(
            id: guardedTaskID,
            in: downloadService,
            description: "integrity check failure"
        ) { status in
            if case .failed = status { return true }
            return false
        }
        XCTAssertEqual(try Data(contentsOf: existingGuardedFile), preservedBytes)
        XCTAssertEqual(importerBox.totalCalls, 0)

        // 2) 下载与完整性校验通过，但首次导入失败 -> 状态落在 .importFailed
        let importRetryURL = URL(string: "https://example.com/packages/OfflineReadyApp.ipa")!
        await driver.enqueuePreset(.succeed(expectedValidPayload), for: importRetryURL)
        let importTaskID = await downloadService.enqueueDownloadAndWait(
            name: "OfflineReadyApp",
            url: importRetryURL,
            integrity: ShellTransferIntegrity(
                expectedBytes: Int64(expectedValidPayload.count),
                expectedSHA256Hex: expectedSHA256
            )
        )

        let importFailedStatus = try await waitForBusinessStatus(
            id: importTaskID,
            in: downloadService,
            description: "importFailed after first import error"
        ) { status in
            if case .importFailed = status { return true }
            return false
        }
        if case let .importFailed(localPath, message) = importFailedStatus {
            XCTAssertTrue(FileManager.default.fileExists(atPath: localPath))
            XCTAssertTrue(message.contains("空间不足"))
        }

        let networkAttemptsBeforeImportRetry = await driver.attemptCount(for: importRetryURL)
        XCTAssertEqual(networkAttemptsBeforeImportRetry, 1)
        XCTAssertEqual(spyHUD.toasts.count, 0)

        // 3) 点击重试（retryDownload 自动识别 .importFailed 仅重试导入）：0 次新网络请求，成功后仅弹 1 次通知
        await downloadService.retryDownload(id: importTaskID)
        _ = try await waitForBusinessStatus(
            id: importTaskID,
            in: downloadService,
            description: "completed after import-only retry"
        ) { status in
            if case .completed = status { return true }
            return false
        }

        // 重复刷新或再次调用 retryImport 均不得重复导入或重复发送成功通知
        await downloadService.refreshFromTransferService()
        await downloadService.retryImport(id: importTaskID)

        let networkAttemptsAfterImportRetry = await driver.attemptCount(for: importRetryURL)
        XCTAssertEqual(networkAttemptsAfterImportRetry, 1, "Import retry must NOT trigger a second network download")
        XCTAssertEqual(importerBox.totalCalls, 2)
        XCTAssertEqual(spyHUD.toasts.filter { $0.message.contains("OfflineReadyApp") }.count, 1)

        let unsignedApps = await appService.unsignedApps
        XCTAssertTrue(unsignedApps.contains(where: { $0.dirName == "OfflineReadyApp" }))
    }

    @MainActor
    func testCustomIconSanitizationOTAQRCodeWithLogoAndQRCodeDownloadEnqueue() async throws {
        let sandbox = TemporaryStorageSandbox(prefix: "YungCodesignImageAndQR")
        let driver = ControllableTransferDriver()
        let transferService = sandbox.makeTransferService(driver: driver)

        let paths = WorkspacePaths(rootURL: sandbox.rootURL.appendingPathComponent("Workspace"))
        paths.ensureDirectoriesExist()
        let appService = ApplicationService(paths: paths)
        let certService = CertificateService(paths: paths, keychain: InMemoryKeychainStorage())
        let codesignService = CodesignService(
            paths: paths,
            appService: appService,
            certService: certService,
            network: MockNetworkClient()
        )
        let downloadService = DownloadService(
            appService: appService,
            transferService: transferService,
            hud: SpyHUD()
        )

        // 1) 构造一张带 GPS 隐私坐标的非正方形宽幅图片作为重签名自定义图标
        let rawWideCG = try XCTUnwrap(
            UIColor(red: 0.12, green: 0.25, blue: 0.62, alpha: 1.0)
                .shellImage(size: CGSize(width: 320, height: 200))
                .cgImage
        )
        let iconWithGPS = NSMutableData()
        let iconDest = try XCTUnwrap(
            CGImageDestinationCreateWithData(iconWithGPS, UTType.jpeg.identifier as CFString, 1, nil)
        )
        let gpsProps: [CFString: Any] = [
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: 39.9042,
                kCGImagePropertyGPSLatitudeRef: "N"
            ]
        ]
        CGImageDestinationAddImage(iconDest, rawWideCG, gpsProps as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(iconDest))
        XCTAssertTrue(ShellImageProcessor.containsSensitiveMetadata(in: iconWithGPS as Data))

        // 导入待签名包并传入自定义图标 + 角标水印执行重签名
        let seedIPA = sandbox.fileURL("CustomIconTool.ipa")
        try Data("SEED-IPA-BYTES".utf8).write(to: seedIPA)
        let imported = try await appService.importIPA(from: seedIPA)

        let signed = try await codesignService.performSign(
            app: imported,
            options: CodesignOptions(
                bundleName: "Enterprise Guard",
                bundleIdentifier: "com.enterprise.guard.signed",
                bundleVersion: "3.0.0",
                outputFileName: "EnterpriseGuard_signed",
                customIconData: iconWithGPS as Data,
                iconWatermarkBadge: "ENT"
            )
        )

        // 验证签名包图标已裁剪为 180x180 正方形且 GPS 隐私元数据已被彻底剥离
        let signedIconPath = try XCTUnwrap(signed.iconPath)
        let savedIconData = try Data(contentsOf: URL(fileURLWithPath: signedIconPath))
        XCTAssertFalse(ShellImageProcessor.containsSensitiveMetadata(in: savedIconData))
        let savedIconImage = try XCTUnwrap(UIImage(data: savedIconData))
        XCTAssertEqual(savedIconImage.cgImage?.width, 180)
        XCTAssertEqual(savedIconImage.cgImage?.height, 180)

        // 2) 生成嵌入该自定义签名图标的 OTA 安装二维码，并验证可反向识别还原 itms-services 安装地址
        let otaQR = try await codesignService.generateOTAInstallQRCode(for: signed, localPort: 13141)
        let decodedOTAPayloads = try await ShellBarcodeProcessor.detectQRCodes(in: otaQR.qrPNGData)
        XCTAssertEqual(decodedOTAPayloads, [otaQR.installURL.absoluteString])
        XCTAssertTrue(otaQR.installURL.absoluteString.hasPrefix(CodesignConstants.Server.otaInstallSchemePrefix))

        // 3) 生成一张包含远程 IPA 直链的二维码图片，喂给 DownloadService 自动扫码入队并完成下载导入
        let remoteQRDownloadURL = URL(string: "https://example.com/packages/QRScannedPackage.ipa")!
        await driver.enqueuePreset(.succeed(Data("QR-SCANNED-IPA-BINARY".utf8)), for: remoteQRDownloadURL)
        let downloadQRPNG = try await ShellBarcodeProcessor.generateQRCodePNGData(
            payload: remoteQRDownloadURL.absoluteString,
            sizePixels: 320
        )

        let enqueuedIDs = try await downloadService.enqueueDownloadsFromQRCodeImage(downloadQRPNG)
        XCTAssertEqual(enqueuedIDs.count, 1)
        _ = try await waitForBusinessStatus(
            id: enqueuedIDs[0],
            in: downloadService,
            description: "QR-scanned download completed"
        ) { status in
            if case .completed = status { return true }
            return false
        }

        let unsignedApps = await appService.unsignedApps
        XCTAssertTrue(unsignedApps.contains(where: { $0.dirName == "QRScannedPackage" }))
    }

    // MARK: - Deterministic State Awaiting Helpers (With Explicit Stage Diagnosis on Timeout)

    @MainActor
    private func waitForTransferSnapshot(
        id: ShellTransferID,
        in service: any ShellTransferService,
        timeoutSeconds: TimeInterval = 3.0,
        description: String,
        predicate: @escaping @Sendable (ShellTransferSnapshot) -> Bool
    ) async throws -> ShellTransferSnapshot {
        let stream = await service.updates(for: id)
        let readerTask = Task<ShellTransferSnapshot?, Never> {
            for await snapshot in stream {
                if Task.isCancelled { return nil }
                if predicate(snapshot) { return snapshot }
            }
            return nil
        }
        let timeoutTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
            readerTask.cancel()
        }
        defer { timeoutTask.cancel() }

        if let matched = await readerTask.value {
            return matched
        }
        let latest = await service.task(id: id)
        throw NSError(
            domain: "TestWaitTimeout",
            code: -2,
            userInfo: [NSLocalizedDescriptionKey: "Timed out waiting for transfer [\(description)]; latest snapshot: \(String(describing: latest))"]
        )
    }

    @MainActor
    private func waitForBusinessStatus(
        id: String,
        in service: DownloadService,
        timeoutSeconds: TimeInterval = 3.0,
        description: String,
        predicate: @escaping @Sendable (DownloadTaskItem.Status) -> Bool
    ) async throws -> DownloadTaskItem.Status {
        if let current = service.tasks.first(where: { $0.id == id })?.status, predicate(current) {
            return current
        }
        let stream = service.updates(for: id)
        let readerTask = Task<DownloadTaskItem.Status?, Never> {
            for await item in stream {
                if Task.isCancelled { return nil }
                if predicate(item.status) { return item.status }
            }
            return nil
        }
        let timeoutTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
            readerTask.cancel()
        }
        defer { timeoutTask.cancel() }

        if let matched = await readerTask.value {
            return matched
        }
        let latest = service.tasks.first(where: { $0.id == id })?.status
        throw NSError(
            domain: "TestWaitTimeout",
            code: -2,
            userInfo: [NSLocalizedDescriptionKey: "Timed out waiting for business task [\(description)]; latest status: \(String(describing: latest))"]
        )
    }

    @MainActor
    private func waitForViewControllerRender(
        id: String,
        in viewController: DownloadViewController,
        service: DownloadService,
        timeoutSeconds: TimeInterval = 3.0,
        description: String,
        predicate: @escaping @MainActor (DownloadTaskItem.Status) -> Bool
    ) async throws {
        if let current = viewController.renderedItems.first(where: { $0.id == id })?.status, predicate(current) {
            return
        }
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        let stream = service.updates(for: id)
        for await _ in stream {
            // 让出主线程一个调度轮次供 viewController 订阅任务消费并渲染
            await Task.yield()
            if let current = viewController.renderedItems.first(where: { $0.id == id })?.status, predicate(current) {
                return
            }
            if Date() >= deadline {
                break
            }
        }
        if let current = viewController.renderedItems.first(where: { $0.id == id })?.status, predicate(current) {
            return
        }
        let latest = viewController.renderedItems.first(where: { $0.id == id })?.status
        XCTFail("Timed out waiting for VC render [\(description)]; latest rendered status: \(String(describing: latest))")
    }
}
