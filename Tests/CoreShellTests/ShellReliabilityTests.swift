@testable import CoreShell
import Foundation
import UIKit
import XCTest

// MARK: - Helpers for Reliability Regression Tests

private final class AtomicCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func increment() -> Int {
        lock.withLock {
            value += 1
            return value
        }
    }

    var current: Int { lock.withLock { value } }
}

private struct SlowCriticalTask: ShellLaunchTask {
    static var identifier: String { "reliability.slow_critical" }
    let phase: ShellLaunchPhase = .preConsentCritical
    let counter: AtomicCounter
    let shouldFail: @Sendable () -> Bool

    func execute(context: ShellLaunchContext) async throws {
        _ = counter.increment()
        try await Task.sleep(nanoseconds: 60_000_000)
        if shouldFail() {
            throw NSError(domain: "TestLaunch", code: 500, userInfo: [NSLocalizedDescriptionKey: "Critical init failed"])
        }
    }
}

private struct BadPhaseDepTask: ShellLaunchTask {
    static var identifier: String { "reliability.bad_phase_dep" }
    let phase: ShellLaunchPhase = .preConsentCritical
    let dependencies: [String] = ["reliability.late_task"]
    func execute(context: ShellLaunchContext) async throws {}
}

private struct LatePostConsentTask: ShellLaunchTask {
    static var identifier: String { "reliability.late_task" }
    let phase: ShellLaunchPhase = .postConsent
    func execute(context: ShellLaunchContext) async throws {}
}

private struct DeferredDependsOnCriticalTask: ShellLaunchTask {
    static var identifier: String { "reliability.deferred_child" }
    let phase: ShellLaunchPhase = .preConsentDeferred
    let dependencies: [String] = ["reliability.slow_critical"]
    func execute(context: ShellLaunchContext) async throws {}
}

private final class DownloadMockURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var statusCode: Int = 200
    nonisolated(unsafe) static var bodyData: Data = Data()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: Self.statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Length": "\(Self.bodyData.count)"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.bodyData)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class ShellReliabilityTests: XCTestCase {
    // MARK: - P1 #2: DAG 跨阶段依赖校验 + 重复 ID 拒绝 + 并发单飞去重

    func testLaunchSchedulerCrossPhaseValidationDuplicateRejectionAndSingleFlight() async throws {
        let suite = "ReliabilityLaunch-\(UUID().uuidString)"
        let kv = UserDefaultsKVStorage(suiteName: suite)
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

        let scheduler = ShellLaunchScheduler(kvStorage: kv)
        let config = ShellConfig(appName: "Test", environment: .dev, baseURL: URL(string: "https://example.com")!)
        let ctx = ShellLaunchContext(config: config, container: ShellContainer())

        // 1) 重复 identifier 拒绝
        let counter = AtomicCounter()
        let task1 = SlowCriticalTask(counter: counter, shouldFail: { false })
        try await scheduler.registerStrict(task1)
        do {
            try await scheduler.registerStrict(task1)
            XCTFail("Expected duplicateIdentifier error")
        } catch let err as ShellLaunchSchedulerError {
            XCTAssertEqual(err, .duplicateIdentifier(SlowCriticalTask.identifier))
        }

        // 2) 跨阶段依赖未满足时禁止执行后阶段任务
        await scheduler.register(DeferredDependsOnCriticalTask())
        do {
            try await scheduler.run(phase: .preConsentDeferred, context: ctx)
            XCTFail("Expected unsatisfiedCrossPhaseDependency")
        } catch let err as ShellLaunchSchedulerError {
            XCTAssertEqual(err, .unsatisfiedCrossPhaseDependency(task: DeferredDependsOnCriticalTask.identifier, dependency: SlowCriticalTask.identifier))
        }

        // 3) 并发多次触发同一阶段，单飞去重确保任务严格只执行 1 次
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<5 {
                group.addTask {
                    try await scheduler.run(phase: .preConsentCritical, context: ctx)
                }
            }
            try await group.waitForAll()
        }
        XCTAssertEqual(counter.current, 1)

        // 4) 禁止早阶段依赖晚阶段（preConsentCritical -> postConsent）
        let scheduler2 = ShellLaunchScheduler(kvStorage: kv)
        await scheduler2.register(LatePostConsentTask())
        await scheduler2.register(BadPhaseDepTask())
        do {
            _ = try await scheduler2.resolveExecutionOrder(for: .preConsentCritical)
            XCTFail("Expected invalidPhaseDependency")
        } catch let err as ShellLaunchSchedulerError {
            XCTAssertEqual(
                err,
                .invalidPhaseDependency(
                    task: BadPhaseDepTask.identifier,
                    taskPhase: .preConsentCritical,
                    dependency: LatePostConsentTask.identifier,
                    dependencyPhase: .postConsent
                )
            )
        }
    }

    // MARK: - P1 #3: 磁盘缓存重启重建后保留 TTL / LRU 容量与清理孤立文件

    func testDiskCachePersistsTTLAndLRUAcrossInstancesAndCleansOrphans() async throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("ShellCachePersist-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let cacheDir = tmpDir.appendingPathComponent("TestCache", isDirectory: true)
        let orphanFile = cacheDir.appendingPathComponent("orphan_untracked_blob")

        // 先在独立作用域内写入并释放 cache1，模拟 App 进程退出
        do {
            let cache1 = ShellDiskCache(directoryName: "TestCache", maxBytes: 100, maxMemoryBytes: 50, baseDirectory: tmpDir)
            await cache1.set(Data(repeating: 0xAA, count: 40), forKey: "expired_key", ttl: 0.05)
            await cache1.set(Data(repeating: 0xBB, count: 40), forKey: "valid_key", ttl: 300)

            // 制造一个未登记在索引中的孤立磁盘文件
            try Data("orphan".utf8).write(to: orphanFile)
            XCTAssertTrue(FileManager.default.fileExists(atPath: orphanFile.path))
        }

        try await Task.sleep(nanoseconds: 120_000_000)

        // 模拟 App 重启：重建全新的 ShellDiskCache 实例（触发磁盘索引恢复与孤立文件清理）
        let cache2 = ShellDiskCache(directoryName: "TestCache", maxBytes: 100, maxMemoryBytes: 50, baseDirectory: tmpDir)

        // 过期项在重建后不可读，孤立文件已被清理，有效项仍可读且容量统计准确
        let expired = await cache2.data(forKey: "expired_key")
        let valid = await cache2.data(forKey: "valid_key")
        let totalBytes = await cache2.totalBytes()

        XCTAssertNil(expired)
        XCTAssertEqual(valid?.count, 40)
        XCTAssertEqual(totalBytes, 40)
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphanFile.path))
    }

    // MARK: - P1 #4: 路由续跳必须重新经过后续拦截器 + 重定向环检测

    @MainActor
    func testRouterResumeReRunsDownstreamInterceptorsAndDetectsCycles() {
        var isLoggedIn = false
        let isAdmin = false
        var presentedPaths: [String] = []

        final class AuthInterceptor: ShellRouteInterceptor, @unchecked Sendable {
            let priority = 100
            let checkLogin: () -> Bool
            init(checkLogin: @escaping () -> Bool) { self.checkLogin = checkLogin }
            @MainActor func intercept(_ request: ShellRouteRequest) -> ShellRouteDecision {
                if request.path == "/admin" && !checkLogin() {
                    return .redirect(ShellRouteRequest(path: "/login"), resumeOriginalOnSuccess: true)
                }
                return .proceed(request)
            }
        }

        final class AdminRoleInterceptor: ShellRouteInterceptor, @unchecked Sendable {
            let priority = 50
            let checkAdmin: () -> Bool
            init(checkAdmin: @escaping () -> Bool) { self.checkAdmin = checkAdmin }
            @MainActor func intercept(_ request: ShellRouteRequest) -> ShellRouteDecision {
                if request.path == "/admin" && !checkAdmin() {
                    return .reject(reason: "Admin role required")
                }
                return .proceed(request)
            }
        }

        let router = DefaultShellRouter { vc, _ in
            presentedPaths.append(vc.title.orEmpty)
        }
        router.register(pattern: "/login") { _ in let vc = UIViewController(); vc.title = "login"; return vc }
        router.register(pattern: "/admin") { _ in let vc = UIViewController(); vc.title = "admin"; return vc }
        router.addInterceptor(AuthInterceptor { isLoggedIn })
        router.addInterceptor(AdminRoleInterceptor { isAdmin })

        // 未登录访问 /admin -> 重定向到 /login
        XCTAssertTrue(router.open(path: "/admin"))
        XCTAssertEqual(presentedPaths, ["login"])

        // 登录成功后续跳 /admin -> 必须重新经过 AdminRoleInterceptor 被拒绝，绝不能绕过
        isLoggedIn = true
        router.resumePendingRouteIfNeeded()
        XCTAssertEqual(presentedPaths, ["login"])

        // 重定向环检测：/loopA -> /loopB -> /loopA 应安全终止返回 false
        final class LoopInterceptor: ShellRouteInterceptor {
            let priority = 10
            @MainActor func intercept(_ request: ShellRouteRequest) -> ShellRouteDecision {
                if request.path == "/loopA" { return .redirect(ShellRouteRequest(path: "/loopB"), resumeOriginalOnSuccess: false) }
                if request.path == "/loopB" { return .redirect(ShellRouteRequest(path: "/loopA"), resumeOriginalOnSuccess: false) }
                return .proceed(request)
            }
        }
        let loopRouter = DefaultShellRouter { _, _ in }
        loopRouter.addInterceptor(LoopInterceptor())
        XCTAssertFalse(loopRouter.open(path: "/loopA"))
    }

    // MARK: - P1 #5: 页面同 key 替换任务，旧任务延迟结束不能误删新任务记录

    @MainActor
    func testPageManagedTaskReplacementDoesNotDeleteNewerTask() async {
        let vc = ShellViewController()

        vc.launchTask(key: "feed") {
            // 即使被取消也模拟一小段收尾清理
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        vc.launchTask(key: "feed") {
            try? await Task.sleep(nanoseconds: 150_000_000)
        }

        // 等待旧任务彻底结束，新任务仍在运行中，托管记录必须仍在
        try? await Task.sleep(nanoseconds: 60_000_000)
        XCTAssertTrue(vc.hasActiveTask(key: "feed"))

        await vc.waitForTasks()
        XCTAssertFalse(vc.hasActiveTask(key: "feed"))
    }

    // MARK: - P1 #6: 流式分块下载校验 HTTP 2xx，失败不落盘且清理临时文件

    func testStreamingDownloadChecksHTTPStatusAndWritesAtomically() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DownloadMockURLProtocol.self]
        let session = URLSession(configuration: config)
        let client = DefaultShellNetworkClient(baseURL: URL(string: "https://example.com")!, session: session)

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("ShellDownloadTest-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let dest = tmpDir.appendingPathComponent("sample.bin")

        // 1) 404 响应必须抛错且不能写入目标文件或残留 .part 文件
        DownloadMockURLProtocol.statusCode = 404
        DownloadMockURLProtocol.bodyData = Data("Not Found".utf8)
        do {
            for try await _ in client.download(from: URL(string: "https://example.com/missing")!, to: dest) {}
            XCTFail("Expected 404 error")
        } catch let err as ShellError {
            XCTAssertEqual(err, .server(statusCode: 404))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: dest.path))

        // 2) 200 大块数据分块流式写入并原子替换目标文件
        let payload = Data(repeating: 0x5A, count: 140_000)
        DownloadMockURLProtocol.statusCode = 200
        DownloadMockURLProtocol.bodyData = payload
        var lastProgress: ShellTransferProgress?
        for try await progress in client.download(from: URL(string: "https://example.com/ok")!, to: dest) {
            lastProgress = progress
        }
        XCTAssertEqual(lastProgress?.bytesTransferred, Int64(payload.count))
        XCTAssertEqual(try Data(contentsOf: dest), payload)
    }

    // MARK: - P1 #7: KV 并发读写一致性

    func testKVStorageConcurrentReadWriteConsistency() async {
        let suite = "ReliabilityKV-\(UUID().uuidString)"
        let kv = UserDefaultsKVStorage(suiteName: suite)
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

        await withTaskGroup(of: Void.self) { group in
            for i in 0..<50 {
                group.addTask {
                    kv.set(i, forKey: "counter")
                    _ = kv.get(Int.self, forKey: "counter")
                }
            }
        }
        kv.set(999, forKey: "counter")
        XCTAssertEqual(kv.get(Int.self, forKey: "counter"), 999)
    }

    // MARK: - P2 #1 & P2 #2: Container 单飞 singleton / 循环依赖检测 / 冻结 & Shell.resetOverrides

    func testContainerSingleFlightCycleDetectionAndFreeze() async {
        final class ExpensiveService: @unchecked Sendable {
            let id = UUID()
        }
        final class CycleA: @unchecked Sendable {}
        final class CycleB: @unchecked Sendable {}

        let container = ShellContainer()
        let factoryCalls = AtomicCounter()
        container.register(ExpensiveService.self, scope: .singleton) {
            _ = factoryCalls.increment()
            Thread.sleep(forTimeInterval: 0.03)
            return ExpensiveService()
        }

        // 20 个并发 resolve，factory 必须严格只执行 1 次且返回同一实例
        let resolvedIDs = await withTaskGroup(of: UUID?.self, returning: [UUID].self) { group in
            for _ in 0..<20 {
                group.addTask {
                    container.resolve(ExpensiveService.self)?.id
                }
            }
            var ids: [UUID] = []
            for await id in group {
                if let id { ids.append(id) }
            }
            return ids
        }
        XCTAssertEqual(factoryCalls.current, 1)
        XCTAssertEqual(Set(resolvedIDs).count, 1)

        // 循环依赖 A -> B -> A 安全返回 nil 不崩栈
        container.register(CycleA.self) {
            _ = container.resolve(CycleB.self)
            return CycleA()
        }
        container.register(CycleB.self) {
            _ = container.resolve(CycleA.self)
            return CycleB()
        }
        _ = container.resolve(CycleA.self)

        // 冻结容器后忽略后续注册
        container.freeze()
        XCTAssertTrue(container.isContainerFrozen())
        XCTAssertFalse(container.register(String.self) { "blocked" })
    }

    // MARK: - 架构收敛验收：ShellRuntime 隔离 / ShellImagePipeline 尺寸化缓存与后台降采样 / ShellTypedEndpoint & 204

    func testShellRuntimeIsolationImagePipelineAndTyped204Endpoint() async throws {
        // 1) 两个独立的 ShellRuntime 实例状态完全隔离
        let suiteA = "RuntimeA-\(UUID().uuidString)"
        let suiteB = "RuntimeB-\(UUID().uuidString)"
        defer {
            UserDefaults.standard.removePersistentDomain(forName: suiteA)
            UserDefaults.standard.removePersistentDomain(forName: suiteB)
        }
        let runtimeA = ShellRuntime(kvStorage: UserDefaultsKVStorage(suiteName: suiteA))
        let runtimeB = ShellRuntime(kvStorage: UserDefaultsKVStorage(suiteName: suiteB))
        runtimeA.kvStorage.set("env-A", forKey: "runtime.tag")
        runtimeB.kvStorage.set("env-B", forKey: "runtime.tag")
        XCTAssertEqual(runtimeA.kvStorage.get(String.self, forKey: "runtime.tag"), "env-A")
        XCTAssertEqual(runtimeB.kvStorage.get(String.self, forKey: "runtime.tag"), "env-B")
        XCTAssertEqual(ShellScope.allCases.count, 4)

        // 2) ShellImagePipeline 尺寸化缓存键与后台 ImageIO 降采样
        let sampleURL = URL(string: "https://example.com/cover.png")!
        let smallKey = ShellImagePipeline.memoryCacheKey(for: sampleURL, maxPixelSize: 60)
        let largeKey = ShellImagePipeline.memoryCacheKey(for: sampleURL, maxPixelSize: 300)
        XCTAssertNotEqual(smallKey, largeKey)

        let pngData = await MainActor.run {
            UIColor.systemRed.shellImage(size: CGSize(width: 200, height: 200)).pngData()
        }!
        let downsampled = await ShellImagePipeline.downsampleInBackground(data: pngData, maxPixelSize: 64)
        XCTAssertNotNil(downsampled)
        XCTAssertLessThanOrEqual(max(downsampled?.size.width ?? 0, downsampled?.size.height ?? 0), 65)

        // 3) ShellTypedEndpoint + HTTP 204 ShellEmptyResponse 解码
        struct DeletePingEndpoint: ShellTypedEndpoint {
            typealias Response = ShellEmptyResponse
            let path = "/v1/ping/delete"
            let method: ShellHTTPMethod = .delete
        }
        let decoder = StandardEnvelopeDecoder()
        let http204 = HTTPURLResponse(url: sampleURL, statusCode: 204, httpVersion: "HTTP/1.1", headerFields: nil)!
        let empty = try decoder.decode(DeletePingEndpoint.Response.self, from: Data(), response: http204)
        XCTAssertEqual(empty, ShellEmptyResponse())
    }

    // MARK: - 复评 5 项 P1 专项动态回归测试

    @MainActor
    func testAppDelegateIdempotentRootInstallAndIncomingURLBarrier() async {
        defer { Shell.resetOverrides() }

        // 场景 A：无关键启动任务时，rootViewController() 严格只构造 1 次，且冷启动深链不被覆盖
        final class NoCriticalDelegate: ShellAppDelegate {
            var rootBuildCount = 0
            override func configureShell() -> ShellConfig {
                ShellConfig(appName: "NoCrit", environment: .dev, baseURL: URL(string: "https://example.com")!)
            }
            override func rootViewController() -> UIViewController {
                rootBuildCount += 1
                let vc = UIViewController()
                vc.title = "Home-\(rootBuildCount)"
                return UINavigationController(rootViewController: vc)
            }
        }

        var openedPathsA: [String] = []
        let routerA = DefaultShellRouter { vc, _ in openedPathsA.append(vc.title.orEmpty) }
        routerA.register(pattern: "/promo") { _ in let vc = UIViewController(); vc.title = "promo"; return vc }
        Shell.override(router: routerA)

        let delegateA = NoCriticalDelegate()
        _ = delegateA.application(UIApplication.shared, didFinishLaunchingWithOptions: nil)
        let windowA = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 568))
        delegateA.attachWindow(windowA, initialURL: URL(string: "coreshell://promo")!)
        await delegateA.executeLaunchPipeline()

        XCTAssertEqual(delegateA.rootBuildCount, 1)
        XCTAssertEqual(openedPathsA, ["promo"])

        // 场景 B：关键任务运行期间收到 openURLContexts / userActivity 深链，必须暂存至 .ready 后再消费
        final class WithCriticalDelegate: ShellAppDelegate {
            var rootBuildCount = 0
            let counter = AtomicCounter()
            override func configureShell() -> ShellConfig {
                ShellConfig(appName: "WithCrit", environment: .dev, baseURL: URL(string: "https://example.com")!)
            }
            override func registerModules(in registry: ShellModuleRegistry) {
                struct M: ShellModule {
                    let counter: AtomicCounter
                    func launchTasks() -> [any ShellLaunchTask] {
                        [SlowCriticalTask(counter: counter, shouldFail: { counter.current == 1 })]
                    }
                }
                registry.register(M(counter: counter))
            }
            override func rootViewController() -> UIViewController {
                rootBuildCount += 1
                return UINavigationController(rootViewController: UIViewController())
            }
        }

        let routerB = DefaultShellRouter()
        routerB.register(pattern: "/detail") { _ in
            let detail = UIViewController()
            detail.title = "detail"
            return detail
        }
        Shell.override(router: routerB)

        let delegateB = WithCriticalDelegate()
        _ = delegateB.application(UIApplication.shared, didFinishLaunchingWithOptions: nil)
        let source = UIWindow(frame: UIScreen.main.bounds)
        let other = UIWindow(frame: UIScreen.main.bounds)
        delegateB.attachWindow(source, initialURL: nil)
        delegateB.attachWindow(other, initialURL: nil)
        delegateB.handleIncomingURL(URL(string: "coreshell://detail")!, in: source)
        await delegateB.executeLaunchPipeline()
        guard case .failed = delegateB.launchState else {
            return XCTFail("A failing critical task must block both windows")
        }
        XCTAssertEqual(delegateB.rootBuildCount, 0)
        XCTAssertEqual(delegateB.counter.current, 1)
        await delegateB.executeLaunchPipeline()
        XCTAssertEqual(delegateB.launchState, .ready)
        XCTAssertEqual(delegateB.rootBuildCount, 2)
        let sourceStack = (source.rootViewController as? UINavigationController)?.viewControllers
        XCTAssertEqual(sourceStack?.count, 2)
        XCTAssertEqual(sourceStack?.last?.title, "detail")
        XCTAssertEqual((other.rootViewController as? UINavigationController)?.viewControllers.count, 1)
    }

    func testOverlappingCrossPhaseRunCommitsTerminalStateBeforeWaiterResumes() async throws {
        let suite = "CrossPhaseOverlap-\(UUID().uuidString)"
        let kv = UserDefaultsKVStorage(suiteName: suite)
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

        let scheduler = ShellLaunchScheduler(kvStorage: kv)
        let config = ShellConfig(appName: "Overlap", environment: .dev, baseURL: URL(string: "https://example.com")!)
        let ctx = ShellLaunchContext(config: config, container: ShellContainer())
        let counter = AtomicCounter()

        await scheduler.register(SlowCriticalTask(counter: counter, shouldFail: { false }))
        await scheduler.register(DeferredDependsOnCriticalTask())

        // 并发启动 critical 与 deferred（deferred 依赖 critical），确保 deferred 等待完成后立即可见 .succeeded
        let criticalTask = Task {
            try await scheduler.run(phase: .preConsentCritical, context: ctx)
        }
        try await Task.sleep(nanoseconds: 15_000_000)
        let deferredTask = Task {
            try await scheduler.run(phase: .preConsentDeferred, context: ctx)
        }

        try await criticalTask.value
        try await deferredTask.value

        let executed = await scheduler.executedTaskIdentifiers()
        XCTAssertTrue(executed.contains(SlowCriticalTask.identifier))
        XCTAssertTrue(executed.contains(DeferredDependsOnCriticalTask.identifier))
        XCTAssertEqual(counter.current, 1)
    }

    func testContainerCrossThreadMutualCycleDoesNotDeadlock() {
        final class CrossA: @unchecked Sendable {}
        final class CrossB: @unchecked Sendable {}

        let container = ShellContainer()
        container.register(CrossA.self, scope: .singleton) {
            Thread.sleep(forTimeInterval: 0.02)
            _ = container.resolve(CrossB.self)
            return CrossA()
        }
        container.register(CrossB.self, scope: .singleton) {
            Thread.sleep(forTimeInterval: 0.02)
            _ = container.resolve(CrossA.self)
            return CrossB()
        }

        let expA = expectation(description: "Thread A resolved without deadlock")
        let expB = expectation(description: "Thread B resolved without deadlock")

        DispatchQueue.global(qos: .userInitiated).async {
            _ = container.resolve(CrossA.self)
            expA.fulfill()
        }
        DispatchQueue.global(qos: .userInitiated).async {
            _ = container.resolve(CrossB.self)
            expB.fulfill()
        }

        wait(for: [expA, expB], timeout: 2.0)
    }

    func testSameDirectoryUsesStrictestBudgetInEitherOrder() async {
        for strictFirst in [true, false] {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: dir) }
            let first = ShellDiskCache(maxBytes: strictFirst ? 2 : 20, maxMemoryBytes: strictFirst ? 0 : 20, baseDirectory: dir)
            await first.set(Data(repeating: 1, count: 4), forKey: "large")
            let second = ShellDiskCache(maxBytes: strictFirst ? 20 : 2, maxMemoryBytes: strictFirst ? 20 : 0, baseDirectory: dir)
            let large = await first.data(forKey: "large")
            XCTAssertNil(large)
            await second.set(Data([1]), forKey: "small")
            let memory = await first.totalMemoryBytes()
            let disk = await second.totalBytes()
            XCTAssertEqual(memory, 0)
            XCTAssertEqual(disk, 1)
        }
    }

    func testTwoLiveDiskCacheInstancesOnSameDirectoryDoNotClobberIndex() async {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("SharedDirCache-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        // 两个同时存活的 ShellDiskCache 实例指向同一目录，交错写入不同 key
        do {
            let cacheA = ShellDiskCache(directoryName: "Shared", maxBytes: 1024, baseDirectory: tmpDir)
            let cacheB = ShellDiskCache(directoryName: "Shared", maxBytes: 1024, baseDirectory: tmpDir)

            await cacheA.set(Data("value-from-A".utf8), forKey: "keyA", ttl: 300)
            await cacheB.set(Data("value-from-B".utf8), forKey: "keyB", ttl: 300)

            let readBFromA = await cacheA.data(forKey: "keyB")
            XCTAssertEqual(readBFromA, Data("value-from-B".utf8))
        }

        // 第三个全新实例重开同一目录，两个 key 均应完好保留，绝不被误删为孤立文件
        let cacheC = ShellDiskCache(directoryName: "Shared", maxBytes: 1024, baseDirectory: tmpDir)
        let dataA = await cacheC.data(forKey: "keyA")
        let dataB = await cacheC.data(forKey: "keyB")
        XCTAssertEqual(dataA, Data("value-from-A".utf8))
        XCTAssertEqual(dataB, Data("value-from-B".utf8))
    }

    // MARK: - 补丁版 4 项回归验证

    @MainActor
    func testDuplicateLaunchTaskIdentifierBlocksCriticalBarrierAndCannotBeSkipped() async {
        defer { Shell.resetOverrides() }

        struct DeferredShadowTask: ShellLaunchTask {
            static var identifier: String { "patch.shared.auth_bootstrap" }
            let phase: ShellLaunchPhase = .postConsent
            func execute(context: ShellLaunchContext) async throws {}
        }

        struct CriticalTargetTask: ShellLaunchTask {
            static var identifier: String { "patch.shared.auth_bootstrap" }
            let phase: ShellLaunchPhase = .preConsentCritical
            let counter: AtomicCounter
            func execute(context: ShellLaunchContext) async throws {
                _ = counter.increment()
            }
        }

        // 1) 直接通过 ShellLaunchScheduler.register 非严格注册重复 ID，运行关键阶段必须抛错阻断
        let kv = UserDefaultsKVStorage(suiteName: "DupBlock-\(UUID().uuidString)")
        let scheduler = ShellLaunchScheduler(kvStorage: kv)
        let criticalCounter = AtomicCounter()
        let firstRegistered = await scheduler.register(DeferredShadowTask())
        let secondRegistered = await scheduler.register(CriticalTargetTask(counter: criticalCounter))
        XCTAssertTrue(firstRegistered)
        XCTAssertFalse(secondRegistered)

        let config = ShellConfig(appName: "DupTest", environment: .dev, baseURL: URL(string: "https://example.com")!)
        let ctx = ShellLaunchContext(config: config, container: ShellContainer())
        do {
            try await scheduler.run(phase: .preConsentCritical, context: ctx)
            XCTFail("Expected duplicateIdentifier to block critical phase")
        } catch let err as ShellLaunchSchedulerError {
            XCTAssertEqual(err, .duplicateIdentifier("patch.shared.auth_bootstrap"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        // 2) 通过 ShellAppDelegate 组装模块时存在重复任务标识，必须阻断首屏挂载且重试亦不能绕过
        final class DuplicateModuleDelegate: ShellAppDelegate {
            var rootBuildCount = 0
            let counter = AtomicCounter()
            override func configureShell() -> ShellConfig {
                ShellConfig(appName: "DupApp", environment: .dev, baseURL: URL(string: "https://example.com")!)
            }
            override func registerModules(in registry: ShellModuleRegistry) {
                struct ModuleA: ShellModule {
                    func launchTasks() -> [any ShellLaunchTask] { [DeferredShadowTask()] }
                }
                struct ModuleB: ShellModule {
                    let counter: AtomicCounter
                    func launchTasks() -> [any ShellLaunchTask] { [CriticalTargetTask(counter: counter)] }
                }
                registry.register(ModuleA())
                registry.register(ModuleB(counter: counter))
            }
            override func rootViewController() -> UIViewController {
                rootBuildCount += 1
                return UINavigationController(rootViewController: UIViewController())
            }
        }

        let delegate = DuplicateModuleDelegate()
        _ = delegate.application(UIApplication.shared, didFinishLaunchingWithOptions: nil)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 568))
        delegate.attachWindow(window, initialURL: nil)
        await delegate.executeLaunchPipeline()

        guard case let .failed(reason) = delegate.launchState else {
            return XCTFail("Expected launchState to be .failed when duplicate task identifier exists")
        }
        XCTAssertTrue(reason.contains("patch.shared.auth_bootstrap"))
        XCTAssertEqual(delegate.rootBuildCount, 0)

        // 重试同样必须保持失败阻断，不能放行首屏
        await delegate.executeLaunchPipeline()
        guard case .failed = delegate.launchState else {
            return XCTFail("Retry must not bypass duplicate task identifier conflict")
        }
        XCTAssertEqual(delegate.rootBuildCount, 0)
    }

    func testOverBudgetDiskCacheWriteReturnsFalseAndPreservesExistingData() async {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("OverBudgetCache-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let cache = ShellDiskCache(
            directoryName: "BudgetTest",
            maxBytes: 100,
            maxMemoryBytes: 100,
            baseDirectory: tmpDir
        )

        let originalTarget = Data("target-original-payload-40-bytes-1234567".utf8) // 40B
        let siblingPayload = Data("sibling-payload-30-bytes-12345".utf8)         // 30B
        let oversizedPayload = Data(repeating: 0xEE, count: 150)                 // 150B > 100B

        let savedTarget = await cache.set(originalTarget, forKey: "target", ttl: 300)
        let savedSibling = await cache.set(siblingPayload, forKey: "sibling", ttl: 300)
        XCTAssertTrue(savedTarget)
        XCTAssertTrue(savedSibling)

        // 超预算写入必须返回 false，且不破坏同 key 与其他 key 在内存及磁盘上的旧数据
        let savedOversized = await cache.set(oversizedPayload, forKey: "target", ttl: 300)
        XCTAssertFalse(savedOversized)

        let memTarget = await cache.data(forKey: "target")
        let memSibling = await cache.data(forKey: "sibling")
        XCTAssertEqual(memTarget, originalTarget)
        XCTAssertEqual(memSibling, siblingPayload)

        await cache.clearMemory()
        let diskTarget = await cache.data(forKey: "target")
        let diskSibling = await cache.data(forKey: "sibling")
        let totalDisk = await cache.totalBytes()
        XCTAssertEqual(diskTarget, originalTarget)
        XCTAssertEqual(diskSibling, siblingPayload)
        XCTAssertEqual(totalDisk, originalTarget.count + siblingPayload.count)

        // 零预算缓存写入同样返回 false
        let zeroCache = ShellDiskCache(directoryName: "ZeroBudget", maxBytes: 0, maxMemoryBytes: 0, baseDirectory: tmpDir)
        let savedToZero = await zeroCache.set(Data([0x01]), forKey: "any")
        XCTAssertFalse(savedToZero)
    }

    @MainActor
    func testFailedLoginRedirectRestoresPreviousPendingResumeState() {
        var isLoggedIn = false
        var loginTargetPath = "/login"
        var openedTitles: [String] = []

        final class DynamicAuthInterceptor: ShellRouteInterceptor, @unchecked Sendable {
            let priority = 100
            let isAuthenticated: () -> Bool
            let loginPath: () -> String

            init(isAuthenticated: @escaping () -> Bool, loginPath: @escaping () -> String) {
                self.isAuthenticated = isAuthenticated
                self.loginPath = loginPath
            }

            @MainActor
            func intercept(_ request: ShellRouteRequest) -> ShellRouteDecision {
                if (request.path == "/orders" || request.path == "/vault" || request.path == "/doc"), !isAuthenticated() {
                    return .redirect(ShellRouteRequest(path: loginPath()), resumeOriginalOnSuccess: true)
                }
                return .proceed(request)
            }
        }

        let router = DefaultShellRouter { vc, _ in
            openedTitles.append(vc.title.orEmpty)
        }
        router.register(pattern: "/login") { _ in let vc = UIViewController(); vc.title = "login"; return vc }
        router.register(pattern: "/orders") { _ in let vc = UIViewController(); vc.title = "orders"; return vc }
        router.register(pattern: "/vault") { _ in let vc = UIViewController(); vc.title = "vault"; return vc }
        router.register(pattern: "/doc") { _ in let vc = UIViewController(); vc.title = "doc"; return vc }
        router.addInterceptor(DynamicAuthInterceptor(isAuthenticated: { isLoggedIn }, loginPath: { loginTargetPath }))

        // 1) 无既有待续跳状态时，登录重定向目标缺失（返回 false）不得残留脏 pending
        loginTargetPath = "/missing-login"
        XCTAssertFalse(router.open(path: "/vault"))
        isLoggedIn = true
        router.resumePendingRouteIfNeeded()
        XCTAssertTrue(openedTitles.isEmpty)

        // 2) 已有合法待续跳状态（/orders -> /login 成功）后，新请求重定向失败必须保留原有 /orders
        isLoggedIn = false
        loginTargetPath = "/login"
        XCTAssertTrue(router.open(path: "/orders"))
        XCTAssertEqual(openedTitles, ["login"])

        loginTargetPath = "/missing-login"
        XCTAssertFalse(router.open(path: "/vault"))

        isLoggedIn = true
        router.resumePendingRouteIfNeeded()
        XCTAssertEqual(openedTitles, ["login", "orders"])

        // 3) 窗口级待续跳状态在失败重定向（含跨调用无 window 失败重定向）后同样完整保留
        openedTitles.removeAll()
        isLoggedIn = false
        loginTargetPath = "/login"
        let windowA = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 568))

        XCTAssertTrue(router.open(url: URL(string: "coreshell://doc")!, style: .push, in: windowA))
        XCTAssertEqual(openedTitles, ["login"])

        loginTargetPath = "/missing-login"
        XCTAssertFalse(router.open(url: URL(string: "coreshell://vault")!, style: .push, in: windowA))
        XCTAssertFalse(router.open(path: "/orders"))

        isLoggedIn = true
        router.resumePendingRouteIfNeeded()
        XCTAssertEqual(openedTitles, ["login", "doc"])
    }

    func testScaffoldingTemplateRegistersRoutesSynchronously() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let scaffoldHomeURL = repoRoot.appendingPathComponent("Scaffolding/Sources/HomeViewController.swift")
        let source = try String(contentsOf: scaffoldHomeURL, encoding: .utf8)

        XCTAssertTrue(source.contains("router.register(pattern: HomeRoute.pathPattern)"))
        XCTAssertFalse(source.contains("Task { @MainActor in"), "Scaffolding HomeModule must register routes synchronously")
    }
}
