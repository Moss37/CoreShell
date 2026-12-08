import CoreShell
import CoreShellTesting
import Foundation
import UIKit
import XCTest

final class CoreShellTests: XCTestCase {

    // MARK: - 1. Runtime: DAG Launch Task & Privacy Consent Gate

    func testLaunchSchedulerDAGOrderingAndPrivacyGate() async throws {
        let storage = InMemoryKVStorage()
        let scheduler = ShellLaunchScheduler(kvStorage: storage)
        let log = ExecutionRecorder()

        struct TaskA: ShellLaunchTask {
            static let identifier = "task.a"
            let phase: ShellLaunchPhase = .preConsentCritical
            let log: ExecutionRecorder
            func execute(context: ShellLaunchContext) async throws {
                await log.append(Self.identifier)
            }
        }

        struct TaskB: ShellLaunchTask {
            static let identifier = "task.b"
            let phase: ShellLaunchPhase = .preConsentCritical
            var dependencies: [String] { ["task.a"] }
            let log: ExecutionRecorder
            func execute(context: ShellLaunchContext) async throws {
                await log.append(Self.identifier)
            }
        }

        struct AnalyticsTask: ShellLaunchTask {
            static let identifier = "task.analytics"
            let phase: ShellLaunchPhase = .postConsent
            let log: ExecutionRecorder
            func execute(context: ShellLaunchContext) async throws {
                await log.append(Self.identifier)
            }
        }

        await scheduler.register(TaskB(log: log))
        await scheduler.register(TaskA(log: log))
        await scheduler.register(AnalyticsTask(log: log))

        let config = ShellConfig(
            appName: "TestApp",
            environment: .dev,
            baseURL: URL(string: "https://api.example.com")!,
            privacyConsentRequired: true
        )
        let context = ShellLaunchContext(config: config, container: ShellContainer())

        try await scheduler.run(phase: .preConsentCritical, context: context)
        try await scheduler.run(phase: .postConsent, context: context)

        let beforeConsent = await log.events()
        XCTAssertEqual(beforeConsent, ["task.a", "task.b"], "postConsent task must not execute before consent")

        try await scheduler.grantPrivacyConsent(context: context)
        let afterConsent = await log.events()
        XCTAssertEqual(afterConsent, ["task.a", "task.b", "task.analytics"])
    }

    func testLaunchSchedulerDetectsCyclicDependency() async {
        let scheduler = ShellLaunchScheduler(kvStorage: InMemoryKVStorage())

        struct CycleA: ShellLaunchTask {
            static let identifier = "cycle.a"
            let phase: ShellLaunchPhase = .preConsentCritical
            var dependencies: [String] { ["cycle.b"] }
            func execute(context: ShellLaunchContext) async throws {}
        }

        struct CycleB: ShellLaunchTask {
            static let identifier = "cycle.b"
            let phase: ShellLaunchPhase = .preConsentCritical
            var dependencies: [String] { ["cycle.a"] }
            func execute(context: ShellLaunchContext) async throws {}
        }

        await scheduler.register(CycleA())
        await scheduler.register(CycleB())

        do {
            _ = try await scheduler.resolveExecutionOrder(for: .preConsentCritical)
            XCTFail("Expected cyclicDependency error")
        } catch let error as ShellLaunchSchedulerError {
            XCTAssertEqual(error, .cyclicDependency(["cycle.a", "cycle.b"]))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    // MARK: - 2. Container DI

    func testShellContainerSingletonAndTransientScopes() {
        final class CounterBox: @unchecked Sendable {
            let id = UUID()
        }
        let container = ShellContainer()
        container.register(CounterBox.self, scope: .singleton) { CounterBox() }

        let first = container.resolve(CounterBox.self)
        let second = container.resolve(CounterBox.self)
        XCTAssertNotNil(first)
        XCTAssertEqual(first?.id, second?.id)

        container.register(CounterBox.self, scope: .transient) { CounterBox() }
        let third = container.resolve(CounterBox.self)
        let fourth = container.resolve(CounterBox.self)
        XCTAssertNotEqual(third?.id, fourth?.id)
    }

    // MARK: - 3. Network: Actor Single-Flight 401 Token Refresh

    func testTokenRefreshCoordinatorSingleFlightUnderConcurrency() async throws {
        let provider = CountingTokenProvider()
        let coordinator = TokenRefreshCoordinator(provider: provider)

        async let t1 = coordinator.refreshIfNeeded(expiredToken: "old-token")
        async let t2 = coordinator.refreshIfNeeded(expiredToken: "old-token")
        async let t3 = coordinator.refreshIfNeeded(expiredToken: "old-token")

        let results = try await [t1, t2, t3]
        XCTAssertEqual(results, ["new-token", "new-token", "new-token"])

        let refreshCalls = await provider.refreshCallCount()
        XCTAssertEqual(refreshCalls, 1, "Concurrent 401s must coalesce into a single refresh call")
    }

    // MARK: - 4. Router: Pattern Matching, Auth Guard & Resume

    @MainActor
    func testRouterPatternMatchingAndAuthGuardResume() {
        var presentedTitles: [String] = []
        let router = DefaultShellRouter { vc, _ in
            presentedTitles.append(vc.title ?? "")
        }

        router.register(pattern: "/login") { _ in
            let vc = UIViewController()
            vc.title = "Login"
            return vc
        }
        router.register(pattern: "/user/:id") { request in
            let vc = UIViewController()
            vc.title = "User-\(request.pathParameters["id"] ?? "")-\(request.queryParameters["source"] ?? "")"
            return vc
        }

        final class AuthGuard: ShellRouteInterceptor, @unchecked Sendable {
            let priority = 100
            var isLoggedIn = false
            @MainActor func intercept(_ request: ShellRouteRequest) -> ShellRouteDecision {
                if request.path.hasPrefix("/user"), !isLoggedIn {
                    return .redirect(ShellRouteRequest(path: "/login", style: .present), resumeOriginalOnSuccess: true)
                }
                return .proceed(request)
            }
        }

        let guardInterceptor = AuthGuard()
        router.addInterceptor(guardInterceptor)

        let opened = router.open(path: "/user/42", params: ["source": "push"], style: .push)
        XCTAssertTrue(opened)
        XCTAssertEqual(presentedTitles, ["Login"])

        guardInterceptor.isLoggedIn = true
        router.resumePendingRouteIfNeeded()
        XCTAssertEqual(presentedTitles, ["Login", "User-42-push"])
    }

    // MARK: - 5. Storage: Disk Cache TTL, LRU & Backup Exclusion

    func testDiskCacheTTLAndLRUEvictionAndBackupExclusion() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let cache = ShellDiskCache(directoryName: "TestCache", maxBytes: 10, baseDirectory: tempDir)

        let excluded = await cache.isExcludedFromBackup()
        XCTAssertTrue(excluded)

        await cache.set(Data(repeating: 1, count: 6), forKey: "k1")
        try await Task.sleep(nanoseconds: 20_000_000)
        await cache.set(Data(repeating: 2, count: 6), forKey: "k2")

        let k1AfterLRU = await cache.data(forKey: "k1")
        let k2AfterLRU = await cache.data(forKey: "k2")
        XCTAssertNil(k1AfterLRU, "Oldest key should be evicted by LRU when exceeding maxBytes")
        XCTAssertEqual(k2AfterLRU?.count, 6)

        await cache.set(Data([9, 9]), forKey: "shortLived", ttl: 0.05)
        try await Task.sleep(nanoseconds: 80_000_000)
        let expired = await cache.data(forKey: "shortLived")
        XCTAssertNil(expired)
    }

    // MARK: - 6. UI: ShellViewController Managed Task & Mock Injection

    @MainActor
    func testShellViewControllerBindDataWithMocks() async {
        struct Profile: Codable, Sendable { let nickname: String }
        enum API: ShellEndpoint {
            case profile
            var path: String { "/v1/profile" }
            var method: ShellHTTPMethod { .get }
        }

        @MainActor
        final class TestProfileVC: ShellViewController {
            let network: any ShellNetworkClient
            var renderedName = ""

            init(network: any ShellNetworkClient) {
                self.network = network
                super.init(nibName: nil, bundle: nil)
            }

            @available(*, unavailable)
            required init?(coder: NSCoder) { fatalError() }

            override func bindData() {
                showState(.loading())
                launchTask(key: "load") { [weak self] in
                    guard let self else { return }
                    if let profile: Profile = try? await self.network.request(API.profile) {
                        self.renderedName = profile.nickname
                        self.showState(.content)
                    }
                }
            }
        }

        let mockNetwork = MockNetworkClient()
        mockNetwork.stub(API.profile, response: Profile(nickname: "Alice"))

        let vc = TestProfileVC(network: mockNetwork)
        vc.loadViewIfNeeded()
        await vc.waitForTasks()

        XCTAssertEqual(vc.renderedName, "Alice")
        XCTAssertEqual(mockNetwork.recordedPaths, ["/v1/profile"])
    }

    // MARK: - 7. Storage Migrator, Transfer Progress, Live Theme & Optional DSL

    func testStorageMigratorRunsIncrementallyAndIsIdempotent() throws {
        let storage = InMemoryKVStorage()
        storage.set("legacy_name", forKey: "old.name")
        let migrator = ShellStorageMigrator(storage: storage)

        let migrations: [ShellStorageMigration] = [
            ShellStorageMigration(targetVersion: 2) { store in
                let current = store.get(String.self, forKey: "user.name").orEmpty
                store.set("\(current)_v2", forKey: "user.name")
            },
            ShellStorageMigration(targetVersion: 1) { store in
                if let old = store.get(String.self, forKey: "old.name") {
                    store.set(old, forKey: "user.name")
                    store.remove(forKey: "old.name")
                }
            }
        ]

        let v1 = try migrator.run(migrations)
        XCTAssertEqual(v1, 2)
        XCTAssertEqual(storage.get(String.self, forKey: "user.name"), "legacy_name_v2")
        XCTAssertNil(storage.get(String.self, forKey: "old.name"))

        // 幂等性校验：重复执行不会再次追加 "_v2"
        let v2 = try migrator.run(migrations)
        XCTAssertEqual(v2, 2)
        XCTAssertEqual(storage.get(String.self, forKey: "user.name"), "legacy_name_v2")
    }

    @MainActor
    func testLiveThemeHotSwappingTriggersApplyTheme() async {
        @MainActor
        final class ThemeObserverVC: ShellViewController {
            var appliedColors: [UIColor] = []
            override func applyTheme(_ theme: ShellTheme) {
                super.applyTheme(theme)
                appliedColors.append(theme.brandPrimary)
            }
        }

        let vc = ThemeObserverVC()
        vc.loadViewIfNeeded()
        let initialCount = vc.appliedColors.count

        let redTheme = ShellTheme.brand(primary: .systemRed)
        ShellThemeManager.shared.apply(redTheme)
        try? await Task.sleep(nanoseconds: 30_000_000)

        XCTAssertEqual(vc.appliedColors.count, initialCount + 1)
        XCTAssertEqual(vc.appliedColors.last, .systemRed)
        ShellThemeManager.shared.apply(.defaultBrand())
    }

    func testTransferProgressAndOptionalDotSyntax() {
        let p = ShellTransferProgress(bytesTransferred: 50, totalBytes: 200)
        XCTAssertEqual(p.fractionCompleted, 0.25, accuracy: 0.001)
        XCTAssertEqual(ShellTransferProgress(bytesTransferred: 10, totalBytes: 0).fractionCompleted, 0)

        let optStr: String? = "   "
        let optNum: Int? = nil
        let optBool: Bool? = nil
        let optArr: [Int]? = nil

        XCTAssertEqual(optStr.nonEmpty(or: "fallback"), "fallback")
        XCTAssertEqual(optNum.orZero, 0)
        XCTAssertFalse(optBool.orFalse)
        XCTAssertTrue(optBool.orTrue)
        XCTAssertEqual(optArr.orEmpty, [])
    }
}

// MARK: - Test Helpers

private actor ExecutionRecorder {
    private var items: [String] = []
    func append(_ id: String) { items.append(id) }
    func events() -> [String] { items }
}

private actor CountingTokenProvider: ShellTokenProvider {
    private var token = "old-token"
    private var calls = 0

    func currentAccessToken() async -> String? { token }

    func refreshAccessToken() async throws -> String {
        calls += 1
        try await Task.sleep(nanoseconds: 50_000_000)
        token = "new-token"
        return token
    }

    func didFailToRefreshSession() async {}

    func refreshCallCount() -> Int { calls }
}
