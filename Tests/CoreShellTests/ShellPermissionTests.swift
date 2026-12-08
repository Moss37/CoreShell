import CoreShell
import UIKit
import XCTest

private struct MockCustomPermissionHandler: ShellCustomPermissionHandler {
    let identifier: String
    let displayName: String
    let statusToReturn: ShellPermissionStatus

    func currentStatus() async -> ShellPermissionStatus { statusToReturn }
    func requestPermission() async -> ShellPermissionStatus { .authorized }
}

final class ShellPermissionTests: XCTestCase {
    func testPermissionKindMetadataAndInfoPlistKeys() {
        XCTAssertEqual(ShellPermissionKind.allCases.count, 20)
        XCTAssertEqual(ShellPermissionKind.localNetwork.requiredInfoPlistKey, "NSLocalNetworkUsageDescription")
        XCTAssertEqual(ShellPermissionKind.localNetwork.displayName, "局域网访问")

        for kind in ShellPermissionKind.allCases {
            XCTAssertFalse(kind.displayName.isEmpty)
            XCTAssertFalse(kind.systemImageName.isEmpty)
            if kind == .notifications {
                XCTAssertNil(kind.requiredInfoPlistKey)
                XCTAssertTrue(kind.hasInfoPlistUsageDescription())
            } else {
                XCTAssertNotNil(kind.requiredInfoPlistKey)
                XCTAssertTrue(kind.requiredInfoPlistKey?.hasPrefix("NS") == true)
            }
        }
    }

    func testPermissionStatusSemantics() {
        XCTAssertTrue(ShellPermissionStatus.authorized.isGranted)
        XCTAssertTrue(ShellPermissionStatus.limited.isGranted)
        XCTAssertFalse(ShellPermissionStatus.denied.isGranted)
        XCTAssertFalse(ShellPermissionStatus.notDetermined.isGranted)
        XCTAssertFalse(ShellPermissionStatus.unavailable.isGranted)

        XCTAssertTrue(ShellPermissionStatus.notDetermined.canRequestDirectly)
        XCTAssertFalse(ShellPermissionStatus.denied.canRequestDirectly)

        XCTAssertTrue(ShellPermissionStatus.denied.needsSettingsRedirect)
        XCTAssertTrue(ShellPermissionStatus.restricted.needsSettingsRedirect)
        XCTAssertFalse(ShellPermissionStatus.authorized.needsSettingsRedirect)
    }

    func testBatchStatusQueryAndNotificationDetails() async {
        let kinds: [ShellPermissionKind] = [
            .camera,
            .microphone,
            .photoLibrary,
            .photoLibraryAddOnly,
            .locationWhenInUse,
            .contacts,
            .calendar,
            .calendarWriteOnly,
            .reminders,
            .speechRecognition,
            .mediaLibrary,
            .motion,
            .siri,
            .focusStatus,
            .tracking,
            .bluetooth,
            .localNetwork,
            .biometrics
        ]
        let results = await ShellPermission.statuses(for: kinds)
        XCTAssertEqual(results.count, kinds.count)

        let notiDetails = await ShellPermission.notificationDetails()
        XCTAssertNotNil(notiDetails.status)
    }

    @MainActor
    func testCustomPromptConfigCustomHandlerAndCenterVC() async {
        defer {
            ShellPermission.promptConfigProvider = nil
            ShellPermission.presenter = DefaultShellPermissionPresenter()
            ShellPermission.unregisterCustomHandler(identifier: "health.steps")
        }

        // 1) 自定义扩展权限注册与查询
        let mock = MockCustomPermissionHandler(identifier: "health.steps", displayName: "健康步数", statusToReturn: .notDetermined)
        ShellPermission.registerCustomHandler(mock)
        let customBefore = await ShellPermission.customStatus(identifier: "health.steps")
        XCTAssertEqual(customBefore, .notDetermined)
        let customAfter = await ShellPermission.requestCustom(identifier: "health.steps")
        XCTAssertEqual(customAfter, .authorized)

        // 2) 自定义文案解析优先级
        ShellPermission.promptConfigProvider = { kind in
            guard kind == .camera else { return nil }
            return ShellPermissionPromptConfig(
                rationale: ShellPermissionPromptCopy(
                    title: "扫码找书需要相机",
                    message: "仅用于扫描书籍条形码，不会上传照片",
                    confirmTitle: "允许使用",
                    cancelTitle: "先不用"
                ),
                deniedGuide: ShellPermissionPromptCopy(
                    title: "相机未开启",
                    message: "请在系统设置中打开追书神器的相机开关",
                    confirmTitle: "去开启",
                    cancelTitle: "稍后"
                )
            )
        }

        let rationale = ShellPermission.resolvedRationaleCopy(for: .camera)
        XCTAssertEqual(rationale?.title, "扫码找书需要相机")
        let overrideRationale = ShellPermission.resolvedRationaleCopy(for: .camera, title: "临时标题", message: "临时说明")
        XCTAssertEqual(overrideRationale?.title, "临时标题")

        // 3) 定位精度查询 + 状态监听 + 权限管理中心加载
        _ = ShellPermission.locationAccuracyStatus()
        let obs = ShellPermission.observeStatusChanges(for: [.camera]) { _, _, _ in }
        obs.cancel()

        let centerVC = ShellPermissionCenterViewController(items: [
            ShellPermissionCenterItem(kind: .camera, purposeDescription: "用于扫码搜书"),
            ShellPermissionCenterItem(kind: .photoLibrary, purposeDescription: "用于上传封面")
        ])
        centerVC.loadViewIfNeeded()
        XCTAssertEqual(centerVC.title, "系统权限管理")
    }
}
