import Foundation
import UIKit

/// 单次健康检查 / 连通性探测结果
public struct ShellPingResult: Equatable, Sendable {
    public let isReachable: Bool
    public let statusCode: Int?
    public let latencyMs: Double?
    public let errorMessage: String?
    public let timestamp: Date

    public init(
        isReachable: Bool,
        statusCode: Int? = nil,
        latencyMs: Double? = nil,
        errorMessage: String? = nil,
        timestamp: Date = Date()
    ) {
        self.isReachable = isReachable
        self.statusCode = statusCode
        self.latencyMs = latencyMs
        self.errorMessage = errorMessage
        self.timestamp = timestamp
    }
}

/// 轻量网络连通性探测协议
public protocol ShellPingService: Sendable {
    func pingOnce(url: URL, method: ShellHTTPMethod, timeout: TimeInterval) async -> ShellPingResult
}

public extension ShellPingService {
    func pingOnce(
        url: URL,
        method: ShellHTTPMethod = .head,
        timeout: TimeInterval = 4.0
    ) async -> ShellPingResult {
        await pingOnce(url: url, method: method, timeout: timeout)
    }
}

/// 基于独立 ephemeral URLSession 的轻量 HTTP 探测服务
/// - 关闭 `waitsForConnectivity` 并禁用本地缓存，弱网/断网时快速返回失败结果
/// - 支持单次探测 `pingOnce`、链式回调 `onReachabilityChange`/`onSampleResult` 以及周期监控 `startMonitoring`/`stopMonitoring`
/// - 自动监听前后台切换（进后台暂停轮询，回前台立即补测并恢复），且保证单轮探测完成后再等待下一周期、绝不并发重叠
public final class ShellHTTPPingService: ShellPingService, @unchecked Sendable {
    private let session: URLSession
    private let stateLock = NSLock()

    private var pollingTask: Task<Void, Never>?
    private var isMonitoringEnabled = false
    private var isSuspendedByBackground = false

    private var targetURL: URL?
    private var targetMethod: ShellHTTPMethod = .head
    private var targetTimeout: TimeInterval = 4.0
    private var intervalSeconds: TimeInterval = 10.0

    private var lastReachableState: Bool?
    private var onReachabilityChangeHandler: (@MainActor @Sendable (Bool, ShellPingResult) -> Void)?
    private var onSampleResultHandler: (@MainActor @Sendable (ShellPingResult) -> Void)?

    private var backgroundObserver: NSObjectProtocol?
    private var foregroundObserver: NSObjectProtocol?

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.waitsForConnectivity = false
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            config.urlCache = nil
            self.session = URLSession(configuration: config)
        }
        registerLifecycleObservers()
    }

    deinit {
        stopMonitoring()
        if let backgroundObserver {
            NotificationCenter.default.removeObserver(backgroundObserver)
        }
        if let foregroundObserver {
            NotificationCenter.default.removeObserver(foregroundObserver)
        }
    }

    // MARK: - 回调注册

    /// 仅在可达状态（true <-> false）发生变化时在主线程回调
    @discardableResult
    public func onReachabilityChange(
        _ handler: @escaping @MainActor @Sendable (_ isReachable: Bool, _ latestResult: ShellPingResult) -> Void
    ) -> Self {
        stateLock.withLock {
            self.onReachabilityChangeHandler = handler
        }
        return self
    }

    /// 每次探测完成都会在主线程回调（适合调试面板或延迟趋势观察）
    @discardableResult
    public func onSampleResult(
        _ handler: @escaping @MainActor @Sendable (ShellPingResult) -> Void
    ) -> Self {
        stateLock.withLock {
            self.onSampleResultHandler = handler
        }
        return self
    }

    // MARK: - 单次探测

    public func pingOnce(
        url: URL,
        method: ShellHTTPMethod = .head,
        timeout: TimeInterval = 4.0
    ) async -> ShellPingResult {
        var request = URLRequest(
            url: url,
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: max(0.5, timeout)
        )
        request.httpMethod = method.rawValue

        let start = CFAbsoluteTimeGetCurrent()
        do {
            let (_, response) = try await session.data(for: request)
            let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0

            guard let http = response as? HTTPURLResponse else {
                return ShellPingResult(
                    isReachable: false,
                    latencyMs: elapsedMs,
                    errorMessage: "非 HTTP 响应"
                )
            }

            let ok = (200..<400).contains(http.statusCode)
            return ShellPingResult(
                isReachable: ok,
                statusCode: http.statusCode,
                latencyMs: elapsedMs,
                errorMessage: ok ? nil : "服务返回状态码 \(http.statusCode)"
            )
        } catch {
            let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
            return ShellPingResult(
                isReachable: false,
                latencyMs: elapsedMs,
                errorMessage: error.localizedDescription
            )
        }
    }

    // MARK: - 周期性探测控制

    public func startMonitoring(
        url: URL,
        method: ShellHTTPMethod = .head,
        interval: TimeInterval = 10.0,
        timeout: TimeInterval = 4.0,
        immediateFirstPing: Bool = true
    ) {
        let shouldPauseNow: Bool = stateLock.withLock {
            targetURL = url
            targetMethod = method
            intervalSeconds = max(0.05, interval)
            targetTimeout = max(0.5, timeout)
            isMonitoringEnabled = true
            lastReachableState = nil
            return isSuspendedByBackground
        }

        cancelPollingTask()
        guard !shouldPauseNow else { return }

        startPollingLoop(immediateFirstPing: immediateFirstPing)
    }

    public func stopMonitoring() {
        stateLock.withLock {
            isMonitoringEnabled = false
        }
        cancelPollingTask()
    }

    // MARK: - 内部轮询与生命周期联动

    private func registerLifecycleObservers() {
        let center = NotificationCenter.default

        backgroundObserver = center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.handleDidEnterBackground()
        }

        foregroundObserver = center.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.handleWillEnterForeground()
        }
    }

    private func handleDidEnterBackground() {
        stateLock.withLock {
            isSuspendedByBackground = true
        }
        cancelPollingTask()
    }

    private func handleWillEnterForeground() {
        let enabled: Bool = stateLock.withLock {
            isSuspendedByBackground = false
            return isMonitoringEnabled
        }

        guard enabled else { return }
        cancelPollingTask()
        startPollingLoop(immediateFirstPing: true)
    }

    private func cancelPollingTask() {
        let taskToCancel: Task<Void, Never>? = stateLock.withLock {
            let existing = pollingTask
            pollingTask = nil
            return existing
        }
        taskToCancel?.cancel()
    }

    private func startPollingLoop(immediateFirstPing: Bool) {
        let task = Task { [weak self] in
            guard let self else { return }

            if !immediateFirstPing {
                let waitNs = self.currentIntervalNanoseconds()
                do {
                    try await Task.sleep(nanoseconds: waitNs)
                } catch {
                    return
                }
            }

            while !Task.isCancelled {
                guard self.canRunLoopIteration() else { break }

                let (url, method, timeout) = self.currentTargetConfig()
                if let url {
                    let result = await self.pingOnce(url: url, method: method, timeout: timeout)
                    guard !Task.isCancelled, self.canRunLoopIteration() else { break }
                    self.dispatchResult(result)
                }

                let waitNs = self.currentIntervalNanoseconds()
                do {
                    try await Task.sleep(nanoseconds: waitNs)
                } catch {
                    break
                }
            }
        }
        stateLock.withLock {
            pollingTask = task
        }
    }

    private func canRunLoopIteration() -> Bool {
        stateLock.withLock {
            isMonitoringEnabled && !isSuspendedByBackground
        }
    }

    private func currentTargetConfig() -> (URL?, ShellHTTPMethod, TimeInterval) {
        stateLock.withLock {
            (targetURL, targetMethod, targetTimeout)
        }
    }

    private func currentIntervalNanoseconds() -> UInt64 {
        let sec = stateLock.withLock { intervalSeconds }
        return UInt64(sec * 1_000_000_000)
    }

    private func dispatchResult(_ result: ShellPingResult) {
        let (stateChanged, reachabilityHandler, sampleHandler): (
            Bool,
            (@MainActor @Sendable (Bool, ShellPingResult) -> Void)?,
            (@MainActor @Sendable (ShellPingResult) -> Void)?
        ) = stateLock.withLock {
            let previous = lastReachableState
            let current = result.isReachable
            let changed = (previous != current)
            if changed {
                lastReachableState = current
            }
            return (changed, onReachabilityChangeHandler, onSampleResultHandler)
        }

        Task { @MainActor in
            sampleHandler?(result)
            if stateChanged {
                reachabilityHandler?(result.isReachable, result)
            }
        }
    }
}

/// 周期性健康检查监控器：
/// - 支持定时探测并仅在可达性变化或每次探测时回调
/// - 退入后台自动暂停，回到前台自动恢复，节省电量与流量
@MainActor
public final class ShellPingMonitor {
    public let url: URL
    public let method: ShellHTTPMethod
    public let interval: TimeInterval
    public let timeout: TimeInterval

    private let service: any ShellPingService
    private nonisolated(unsafe) var pollingTask: Task<Void, Never>?
    private nonisolated(unsafe) var backgroundObserver: NSObjectProtocol?
    private nonisolated(unsafe) var foregroundObserver: NSObjectProtocol?
    private var isStarted = false
    private var isPausedForBackground = false

    public private(set) var lastResult: ShellPingResult?
    public var onResult: (@MainActor (ShellPingResult) -> Void)?
    public var onReachabilityChange: (@MainActor (Bool, ShellPingResult) -> Void)?

    public init(
        url: URL,
        method: ShellHTTPMethod = .head,
        interval: TimeInterval = 15.0,
        timeout: TimeInterval = 4.0,
        service: any ShellPingService = ShellHTTPPingService()
    ) {
        self.url = url
        self.method = method
        self.interval = max(1.0, interval)
        self.timeout = max(0.5, timeout)
        self.service = service
        installLifecycleObservers()
    }

    deinit {
        pollingTask?.cancel()
        if let backgroundObserver {
            NotificationCenter.default.removeObserver(backgroundObserver)
        }
        if let foregroundObserver {
            NotificationCenter.default.removeObserver(foregroundObserver)
        }
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true
        isPausedForBackground = false
        startPollingLoop()
    }

    public func stop() {
        isStarted = false
        isPausedForBackground = false
        pollingTask?.cancel()
        pollingTask = nil
    }

    private func installLifecycleObservers() {
        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isStarted else { return }
                self.isPausedForBackground = true
                self.pollingTask?.cancel()
                self.pollingTask = nil
            }
        }

        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isStarted, self.isPausedForBackground else { return }
                self.isPausedForBackground = false
                self.startPollingLoop()
            }
        }
    }

    private func startPollingLoop() {
        pollingTask?.cancel()
        let service = self.service
        let url = self.url
        let method = self.method
        let timeout = self.timeout
        let intervalNs = UInt64(self.interval * 1_000_000_000)

        pollingTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                let result = await service.pingOnce(url: url, method: method, timeout: timeout)
                guard let self, !Task.isCancelled else { break }

                let previousReachable = self.lastResult?.isReachable
                self.lastResult = result
                self.onResult?(result)
                if previousReachable != result.isReachable {
                    self.onReachabilityChange?(result.isReachable, result)
                }

                try? await Task.sleep(nanoseconds: intervalNs)
            }
        }
    }
}
