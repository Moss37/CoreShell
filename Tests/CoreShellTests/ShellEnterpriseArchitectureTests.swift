import CoreShell
import CryptoKit
import Foundation
import UIKit
import XCTest

private final class MockCrashProvider: ShellCrashProvider, @unchecked Sendable {
    let identifier = "mock.crash"
    private(set) var isActivated = false
    private(set) var userID: String?
    private(set) var tags: [String: String] = [:]
    private(set) var breadcrumbs: [ShellCrashBreadcrumb] = []
    private(set) var recordedErrors: [String] = []

    func activate(config: ShellConfig) { isActivated = true }
    func setUserID(_ userID: String?) { self.userID = userID }
    func setCustomTag(_ value: String, forKey key: String) { tags[key] = value }
    func addBreadcrumb(_ breadcrumb: ShellCrashBreadcrumb) { breadcrumbs.append(breadcrumb) }
    func recordNonFatalError(_ error: Error, context: [String: String]) { recordedErrors.append(error.localizedDescription) }
}

private struct FixedClock: ShellClock {
    let current: Date
    var now: Date { current }
    func sleep(seconds: TimeInterval) async throws {}
}

private struct RejectAllVerifier: ShellRemoteConfigVerifier {
    func verify(snapshot: ShellRemoteConfigSnapshot) -> Bool { false }
}

final class ShellEnterpriseArchitectureTests: XCTestCase {

    // MARK: - P0.1: Production Crash & FOOM Diagnostics

    @MainActor
    func testCrashProviderRespectsPrivacyGateAndFOOMDetectsCrash() {
        let services = ShellServices(configProvider: {
            ShellConfig(appName: "Test", environment: .dev, baseURL: URL(string: "https://api.test.dev")!)
        })
        let crashProvider = MockCrashProvider()
        ShellCrash.register(crashProvider, in: services)
        ShellCrash.clearBreadcrumbs()

        // 隐私同意前不转发给三方，但本地面包屑保留
        ShellCrash.addBreadcrumb(category: "Nav", message: "Opened Home", in: services)
        XCTAssertEqual(ShellCrash.recentBreadcrumbs().count, 1)
        XCTAssertTrue(crashProvider.breadcrumbs.isEmpty)

        // 隐私同意后放行
        services.activateAfterPrivacyAgreed()
        ShellCrash.setUserID("u_1001", in: services)
        ShellCrash.setCustomTag("vip", forKey: "tier", in: services)
        ShellCrash.addBreadcrumb(category: "API", message: "GET /orders", in: services)
        ShellCrash.recordNonFatalError(ShellError.timeout, in: services)

        XCTAssertEqual(crashProvider.userID, "u_1001")
        XCTAssertEqual(crashProvider.tags["tier"], "vip")
        XCTAssertEqual(crashProvider.breadcrumbs.count, 1)
        XCTAssertEqual(crashProvider.recordedErrors.count, 1)

        // FOOM 启发式检测：上次前台异常终止且版本未变 => 识别为疑似 FOOM
        let suite = "coreshell.test.foom.\(UUID().uuidString)"
        let kv = UserDefaultsKVStorage(suiteName: suite)
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }

        let detector = ShellFOOMDetector(storage: kv)
        XCTAssertNil(detector.evaluatePreviousSessionAndMarkLaunch(appVersion: "1.0.0", osVersion: "18.0"))
        detector.markMemoryWarningReceived()
        // 模拟未调用 markCleanTermination / markDidEnterBackground 即重启
        let report = detector.evaluatePreviousSessionAndMarkLaunch(appVersion: "1.0.0", osVersion: "18.0")
        XCTAssertEqual(report?.kind, .foregroundOOM)
        XCTAssertEqual(report?.metadata["memoryWarningCount"], "1")

        // 正常退后台后重启不误报 FOOM
        detector.markDidEnterBackground()
        XCTAssertNil(detector.evaluatePreviousSessionAndMarkLaunch(appVersion: "1.0.0", osVersion: "18.0"))
    }

    // MARK: - P0.2: Feature Flags & Remote Config

    func testFeatureFlagPriorityRolloutStagingAndVerification() {
        let suite = "coreshell.test.flags.\(UUID().uuidString)"
        let kv = UserDefaultsKVStorage(suiteName: suite)
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }

        let service = ShellFeatureFlagService(storage: kv, bucketIdentifier: "user_42")
        service.registerDefaults([
            "new_checkout": .bool(false),
            "banner_title": .string("Default")
        ])
        XCTAssertFalse(service.bool(forKey: "new_checkout"))

        let snapshot = ShellRemoteConfigSnapshot(
            version: 2,
            rules: [
                ShellFeatureFlagRule(key: "new_checkout", value: .bool(true), rolloutPercentage: 100, experimentID: "exp_1", variant: "B", activationMode: .immediate),
                ShellFeatureFlagRule(key: "banner_title", value: .string("NextLaunchTitle"), rolloutPercentage: 100, activationMode: .nextLaunch)
            ]
        )
        XCTAssertTrue(service.applyRemoteSnapshot(snapshot))
        XCTAssertTrue(service.bool(forKey: "new_checkout"))
        // nextLaunch 规则尚未激活
        XCTAssertEqual(service.string(forKey: "banner_title"), "Default")

        // 模拟下次冷启动激活
        service.activateStagedRulesOnLaunch()
        XCTAssertEqual(service.string(forKey: "banner_title"), "NextLaunchTitle")

        // DEBUG 本地覆写优先级最高
        service.setDebugOverride(.bool(false), forKey: "new_checkout")
        XCTAssertFalse(service.bool(forKey: "new_checkout"))
        service.clearDebugOverrides()
        XCTAssertTrue(service.bool(forKey: "new_checkout"))

        // 签名校验失败拒绝写入
        let strictService = ShellFeatureFlagService(storage: kv, verifier: RejectAllVerifier())
        XCTAssertFalse(strictService.applyRemoteSnapshot(snapshot))
    }

    // MARK: - P0.3: Security Guard & SPKI Pin Matching

    @MainActor
    func testSPKIPinMatchingAndSecurityOverlay() {
        let wildcardPin = ShellSPKIPin(hostPattern: "*.coreshell.dev", sha256Base64Hashes: ["abc=="])
        XCTAssertTrue(wildcardPin.matches(host: "api.coreshell.dev"))
        XCTAssertFalse(wildcardPin.matches(host: "coreshell.dev"))
        XCTAssertFalse(wildcardPin.matches(host: "evil.com"))

        let hash = ShellSPKITrustEvaluator.sha256Base64(for: Data("pubkey".utf8))
        XCTAssertFalse(hash.isEmpty)

        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 568))
        ShellSecurityGuard.shared.showPrivacyOverlay(style: .blur, in: window)
        XCTAssertNotNil(window.viewWithTag(0x5348_5052))
        ShellSecurityGuard.shared.hidePrivacyOverlay()
        XCTAssertNil(window.viewWithTag(0x5348_5052))

        let protected = ShellScreenProtectedContainerView(frame: CGRect(x: 0, y: 0, width: 200, height: 50))
        let secretLabel = UILabel()
        protected.addProtectedSubview(secretLabel)
        XCTAssertNotNil(secretLabel.superview)
    }

    // MARK: - P0.4: App Update Policy & Version Migrator

    @MainActor
    func testAppUpdateCoordinatorAndVersionMigrator() async throws {
        let suite = "coreshell.test.update.\(UUID().uuidString)"
        let kv = UserDefaultsKVStorage(suiteName: suite)
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }

        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let coordinator = ShellAppUpdateCoordinator(storage: kv, clock: FixedClock(current: now))
        let storeURL = URL(string: "https://apps.apple.com/app/id123")!

        let forceDecision = coordinator.evaluate(
            policy: .force(minimumVersion: ShellSemanticVersion(major: 2, minor: 0, patch: 0), title: "强更", message: "请升级", storeURL: storeURL),
            currentVersion: ShellSemanticVersion(major: 1, minor: 9, patch: 0)
        )
        XCTAssertEqual(forceDecision, .showForceUpdate(title: "强更", message: "请升级", storeURL: storeURL))

        let optionalPolicy = ShellAppUpdatePolicy.optional(
            latestVersion: ShellSemanticVersion(major: 2, minor: 1, patch: 0),
            title: "新版本",
            message: "推荐更新",
            storeURL: storeURL,
            remindIntervalDays: 3
        )
        XCTAssertEqual(
            coordinator.evaluate(policy: optionalPolicy, currentVersion: ShellSemanticVersion(major: 2, minor: 0, patch: 0)),
            .showOptionalUpdate(title: "新版本", message: "推荐更新", storeURL: storeURL)
        )
        // 3 天冷却期内不再重复弹窗
        XCTAssertEqual(
            coordinator.evaluate(policy: optionalPolicy, currentVersion: ShellSemanticVersion(major: 2, minor: 0, patch: 0)),
            .none
        )

        let migrator = ShellAppVersionMigrator(storage: kv)
        let ran = try await migrator.runMigrations(
            currentVersion: ShellSemanticVersion(major: 2, minor: 0, patch: 0),
            steps: [
                ShellVersionMigrationStep(targetVersion: ShellSemanticVersion(major: 1, minor: 5, patch: 0)) {},
                ShellVersionMigrationStep(targetVersion: ShellSemanticVersion(major: 2, minor: 0, patch: 0)) {},
                ShellVersionMigrationStep(targetVersion: ShellSemanticVersion(major: 2, minor: 1, patch: 0)) {}
            ]
        )
        XCTAssertEqual(ran.map(\.description), ["1.5.0", "2.0.0"])
        // 再次运行不重复执行
        let ranAgain = try await migrator.runMigrations(
            currentVersion: ShellSemanticVersion(major: 2, minor: 0, patch: 0),
            steps: [ShellVersionMigrationStep(targetVersion: ShellSemanticVersion(major: 2, minor: 0, patch: 0)) {}]
        )
        XCTAssertTrue(ranAgain.isEmpty)
    }

    // MARK: - P1.1: Embedded SQLite3 Database + Migrations + FTS5

    func testSQLiteDatabaseMigrationsTransactionsAndFTS5() async throws {
        let db = try ShellDatabase(path: ":memory:")
        let version = try await db.migrate([
            ShellDatabaseMigration(version: 1, statements: [
                "CREATE TABLE notes (id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT NOT NULL, body TEXT NOT NULL);"
            ])
        ])
        XCTAssertEqual(version, 1)

        try await db.execute(
            "INSERT INTO notes (title, body) VALUES (?, ?);",
            bindings: [.text("CoreShell"), .text("Enterprise UIKit SDK")]
        )
        let rows = try await db.query("SELECT title, body FROM notes WHERE title = ?;", bindings: [.text("CoreShell")])
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.string("body"), "Enterprise UIKit SDK")

        try await db.createFTS5Table(name: "notes_fts", columns: ["title", "body"])
        try await db.execute("INSERT INTO notes_fts (title, body) VALUES (?, ?);", bindings: [.text("Architecture"), .text("SQLite FTS5 Search Engine")])
        let hits = try await db.searchFTS5(table: "notes_fts", query: "FTS5")
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits.first?.string("title"), "Architecture")
    }

    // MARK: - P1.2: SSE Parser & Offline Outbox Queue

    func testSSEParserAndOfflineQueueDrainAndDeadLetter() async {
        var parser = ShellSSEParser()
        let first = parser.feed("id: 1\nevent: token\ndata: Hello ")
        XCTAssertTrue(first.isEmpty)
        let second = parser.feed("World\ndata: line2\n\n")
        XCTAssertEqual(second.count, 1)
        XCTAssertEqual(second.first?.id, "1")
        XCTAssertEqual(second.first?.event, "token")
        XCTAssertEqual(second.first?.data, "Hello World\nline2")

        let suite = "coreshell.test.outbox.\(UUID().uuidString)"
        let kv = UserDefaultsKVStorage(suiteName: suite)
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }

        let queue = ShellOfflineQueue(storage: kv)
        let t1 = ShellOfflineTask(idempotencyKey: "k1", path: "/v1/submit", maxAttempts: 2)
        let t2 = ShellOfflineTask(idempotencyKey: "k2", path: "/v1/fail", maxAttempts: 1)
        let added1 = await queue.enqueue(t1)
        let dup1 = await queue.enqueue(t1)
        _ = await queue.enqueue(t2)
        XCTAssertTrue(added1)
        XCTAssertFalse(dup1)

        actor DeadLetterBox {
            var keys: [String] = []
            func append(_ key: String) { keys.append(key) }
        }
        let deadBox = DeadLetterBox()
        await queue.configure(
            executor: { task in
                if task.idempotencyKey == "k2" { throw ShellError.timeout }
            },
            deadLetterHandler: { task, _ in
                Task { await deadBox.append(task.idempotencyKey) }
            }
        )

        let drained = await queue.drain()
        XCTAssertEqual(drained, 1)
        let pending = await queue.pendingTasks()
        XCTAssertTrue(pending.isEmpty)
    }

    // MARK: - P1.3 & P1.4: Multi-Tenant Isolation & Runtime Localization

    @MainActor
    func testMultiTenantIsolationAndRuntimeLocalization() {
        let suite = "coreshell.test.tenant.\(UUID().uuidString)"
        let kv = UserDefaultsKVStorage(suiteName: suite)
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }

        let manager = ShellTenantManager(storage: kv, eventBus: ShellEventBus())
        let tenantA = ShellTenantDescriptor(tenantID: "orgA", userID: "u1", displayName: "企业 A")
        let tenantB = ShellTenantDescriptor(tenantID: "orgB", userID: "u2", displayName: "企业 B")

        manager.switchTo(tenantA)
        let kvA = manager.kvStorage(for: tenantA)
        kvA.set("secretA", forKey: "draft")

        manager.switchTo(tenantB)
        let kvB = manager.kvStorage(for: tenantB)
        kvB.set("secretB", forKey: "draft")

        // 切换后两个租户数据互不污染且原数据保留
        XCTAssertEqual(kvA.get(String.self, forKey: "draft"), "secretA")
        XCTAssertEqual(kvB.get(String.self, forKey: "draft"), "secretB")
        XCTAssertNotEqual(manager.databasePath(for: tenantA), manager.databasePath(for: tenantB))

        // 运行时语言热切换与 RTL 判定
        let l10n = ShellLocalizationManager(storage: kv, eventBus: ShellEventBus())
        l10n.registerStringPack(["welcome": "Hello %@"], for: .en)
        l10n.registerStringPack(["welcome": "مرحبا %@"], for: .ar)
        l10n.setLanguage(.en)
        XCTAssertFalse(l10n.isRightToLeft)
        XCTAssertEqual(l10n.localized("welcome", arguments: ["CoreShell"]), "Hello CoreShell")
        l10n.setLanguage(.ar)
        XCTAssertTrue(l10n.isRightToLeft)
        l10n.setLanguage(.zhHans)
    }

    // MARK: - P2: Hybrid Security, Offline Package, Accessibility Audit & Deferred DeepLink

    @MainActor
    func testHybridSecurityOfflinePackageAccessibilityAndDeferredDeepLink() throws {
        // 1) JSBridge 方法级权限策略
        let policy = ShellJSBridgePermissionPolicy(rules: [
            ShellJSBridgePermissionRule(hostPattern: "*.company.com", allowedActions: ["getToken", "share"]),
            ShellJSBridgePermissionRule(hostPattern: "promo.partner.com", allowedActions: ["share"])
        ])
        XCTAssertTrue(policy.isActionAllowed("getToken", forHost: "app.company.com"))
        XCTAssertFalse(policy.isActionAllowed("getToken", forHost: "promo.partner.com"))
        XCTAssertTrue(policy.isActionAllowed("share", forHost: "promo.partner.com"))

        // 2) H5 离线包与 SHA-256 校验 + 路径穿越拦截
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("coreshell_offline_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let htmlData = Data("<h1>Offline OK</h1>".utf8)
        let indexFile = tmpDir.appendingPathComponent("index.html")
        try htmlData.write(to: indexFile)
        let checksum = SHA256.hash(data: htmlData).map { String(format: "%02x", $0) }.joined()

        let pkgMgr = ShellWebOfflinePackageManager()
        pkgMgr.registerPackage(
            packageID: "mall",
            rootDirectory: tmpDir,
            manifest: ShellWebOfflineManifest(packageID: "mall", version: "1.0.0", fileChecksums: ["index.html": checksum])
        )
        let resolved = pkgMgr.resolveResource(for: URL(string: "coreshell-offline://mall/index.html")!)
        XCTAssertEqual(resolved?.data, htmlData)
        XCTAssertEqual(resolved?.mimeType, "text/html; charset=utf-8")
        // 路径穿越应返回 nil
        XCTAssertNil(pkgMgr.resolveResource(for: URL(string: "coreshell-offline://mall/../secret.txt")!))

        // 3) 无障碍巡检器
        let container = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 200))
        let tinyButton = UIButton(frame: CGRect(x: 0, y: 0, width: 20, height: 20))
        container.addSubview(tinyButton)
        let issues = ShellAccessibilityAuditor.audit(rootView: container)
        XCTAssertTrue(issues.contains { $0.kind == .missingLabel })
        XCTAssertTrue(issues.contains { $0.kind == .insufficientTouchTarget })

        // 4) 延迟深链归因解析与消费
        let suite = "coreshell.test.deeplink.\(UUID().uuidString)"
        let kv = UserDefaultsKVStorage(suiteName: suite)
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }

        let dlManager = ShellDeferredDeepLinkManager(storage: kv)
        let captured = dlManager.capture(url: URL(string: "coreshell:///promo/99?utm_source=wechat&invite_code=VIP888")!)
        XCTAssertEqual(captured.attribution.source, "wechat")
        XCTAssertEqual(captured.attribution.inviteCode, "VIP888")
        XCTAssertNotNil(dlManager.pendingRecord())

        let router = DefaultShellRouter()
        var openedID: String?
        router.register(pattern: "/promo/:id") { req in
            openedID = req.pathParameters["id"]
            return UIViewController()
        }
        let consumed = dlManager.consumeIfReady(via: router)
        XCTAssertEqual(consumed?.attribution.inviteCode, "VIP888")
        XCTAssertEqual(openedID, "99")
        XCTAssertNil(dlManager.pendingRecord())
    }
}
