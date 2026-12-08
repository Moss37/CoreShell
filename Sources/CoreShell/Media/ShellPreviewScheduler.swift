import CoreGraphics
import CryptoKit
import Foundation

/// 可等待、可显式取消的预览取帧任务句柄
public final class ShellPreviewTask: Sendable {
    private let task: Task<ShellVideoFrameResult, Error>
    private let cancelAction: @Sendable () -> Void

    internal init(
        task: Task<ShellVideoFrameResult, Error>,
        cancelAction: @escaping @Sendable () -> Void
    ) {
        self.task = task
        self.cancelAction = cancelAction
    }

    /// 等待当前调用方的取帧结果（若当前调用方取消则抛出 `ShellMediaInspectionError.cancelled`）
    public var value: ShellVideoFrameResult {
        get async throws {
            try await task.value
        }
    }

    /// 显式取消当前调用方的等待：
    /// - 若有其他调用方合并等待同一请求，仅解除自己等待；
    /// - 若为最后一个调用方，立即中断底层读流并释放并发槽位。
    public func cancel() {
        cancelAction()
        task.cancel()
    }
}

/// 预览取帧任务调度器（零 UI 依赖，后台安全）：
/// - 限制最大并发数，FIFO 排队，分别统计 `queueWaitDuration` 与 `extractionDuration`
/// - 自动合并相同在途请求；仅在最后一个调用方取消时才中断底层读流并释放执行名额
/// - 支持点播（含资源版本、时间点与目标尺寸）与直播（独立短 TTL）分层缓存
public actor ShellPreviewScheduler {
    private struct Waiter {
        let id: UUID
        let enqueuedAt: Date
        let continuation: CheckedContinuation<ShellVideoFrameResult, Error>
    }

    private final class InFlightJob {
        let key: String
        let request: ShellVideoFrameRequest
        let includeMediaInfo: Bool
        var waiters: [UUID: Waiter] = [:]
        var isRunning = false
        var startedAt: Date?
        var executionTask: Task<Void, Never>?

        init(key: String, request: ShellVideoFrameRequest, includeMediaInfo: Bool) {
            self.key = key
            self.request = request
            self.includeMediaInfo = includeMediaInfo
        }
    }

    private struct CachedFrameEnvelope: Codable {
        let imageData: Data
        let width: Double
        let height: Double
        let mediaInfo: ShellMediaInfo?
    }

    public let maxConcurrentTasks: Int
    private let backend: any ShellMediaInspectionBackend
    private let cache: ShellDiskCache?
    private let vodCacheTTL: TimeInterval?
    private let liveCacheTTL: TimeInterval
    private let clock: any ShellClock

    private var activeCount = 0
    private var inFlightByKey: [String: InFlightJob] = [:]
    private var queuedKeys: [String] = []

    public init(
        maxConcurrentTasks: Int = 3,
        backend: any ShellMediaInspectionBackend = AVFoundationMediaInspectionBackend(),
        cache: ShellDiskCache? = nil,
        vodCacheTTL: TimeInterval? = 24 * 3600,
        liveCacheTTL: TimeInterval = 30,
        clock: any ShellClock = SystemShellClock()
    ) {
        self.maxConcurrentTasks = max(1, maxConcurrentTasks)
        self.backend = backend
        self.cache = cache
        self.vodCacheTTL = vodCacheTTL
        self.liveCacheTTL = max(1, liveCacheTTL)
        self.clock = clock
    }

    /// 供诊断或测试观测当前活跃执行数与排队数
    public func metrics() -> (active: Int, queued: Int) {
        (activeCount, queuedKeys.count)
    }

    /// 计算规范化缓存/合并键（点播包含资源版本、时间点、目标尺寸；直播包含尺寸与直播标识）
    public nonisolated static func cacheKey(for request: ShellVideoFrameRequest) -> String {
        let strategyToken: String
        switch request.strategy {
        case .firstDecodableFrame:
            strategyToken = "first"
        case let .atTime(seconds):
            strategyToken = String(format: "t%.3f", max(0, seconds))
        }
        let sizeToken: String
        if let size = request.targetSize, size.width > 0, size.height > 0 {
            sizeToken = "\(Int(size.width.rounded()))x\(Int(size.height.rounded()))"
        } else {
            sizeToken = "orig"
        }
        let raw: String
        if request.isLiveStream {
            raw = "live|\(request.mediaURL.absoluteString)|\(strategyToken)|\(sizeToken)"
        } else {
            let ver = request.resourceVersion ?? "v0"
            raw = "vod|\(request.mediaURL.absoluteString)|\(ver)|\(strategyToken)|\(sizeToken)"
        }
        let digest = SHA256.hash(data: Data(raw.utf8))
        return "preview." + digest.map { String(format: "%02x", $0) }.joined()
    }

    /// 提交预览取帧请求，返回可等待、可取消的 `ShellPreviewTask`
    public func submit(
        _ request: ShellVideoFrameRequest,
        includeMediaInfo: Bool = false
    ) -> ShellPreviewTask {
        let key = Self.cacheKey(for: request)
        let waiterID = UUID()

        let task = Task<ShellVideoFrameResult, Error> {
            try await withTaskCancellationHandler {
                try await self.executeOrJoin(
                    key: key,
                    waiterID: waiterID,
                    request: request,
                    includeMediaInfo: includeMediaInfo
                )
            } onCancel: {
                Task { await self.cancelWaiter(key: key, waiterID: waiterID) }
            }
        }

        return ShellPreviewTask(task: task) {
            Task { await self.cancelWaiter(key: key, waiterID: waiterID) }
        }
    }

    // MARK: - 内部调度、合并与取消释放

    private func executeOrJoin(
        key: String,
        waiterID: UUID,
        request: ShellVideoFrameRequest,
        includeMediaInfo: Bool
    ) async throws -> ShellVideoFrameResult {
        try Task.checkCancellation()

        // 1. 先检查缓存命中
        if let cache, let cached = await loadCached(key: key, from: cache) {
            if !includeMediaInfo || cached.mediaInfo != nil {
                return cached
            }
        }

        try Task.checkCancellation()
        let enqueuedAt = clock.now

        return try await withCheckedThrowingContinuation { continuation in
            if Task.isCancelled {
                continuation.resume(throwing: ShellMediaInspectionError.cancelled)
                return
            }

            let waiter = Waiter(id: waiterID, enqueuedAt: enqueuedAt, continuation: continuation)
            if let existingJob = inFlightByKey[key] {
                existingJob.waiters[waiterID] = waiter
                return
            }

            let job = InFlightJob(key: key, request: request, includeMediaInfo: includeMediaInfo)
            job.waiters[waiterID] = waiter
            inFlightByKey[key] = job
            queuedKeys.append(key)
            drainQueueIfPossible()
        }
    }

    private func drainQueueIfPossible() {
        while activeCount < maxConcurrentTasks && !queuedKeys.isEmpty {
            let nextKey = queuedKeys.removeFirst()
            guard let job = inFlightByKey[nextKey], !job.waiters.isEmpty, !job.isRunning else {
                continue
            }
            start(job: job)
        }
    }

    private func start(job: InFlightJob) {
        job.isRunning = true
        job.startedAt = clock.now
        activeCount += 1

        let backend = self.backend
        let request = job.request
        let includeMediaInfo = job.includeMediaInfo
        let key = job.key

        job.executionTask = Task {
            do {
                let rawResult = try await backend.extractFrame(
                    request: request,
                    includeMediaInfo: includeMediaInfo
                )
                await self.finishJob(key: key, outcome: .success(rawResult))
            } catch is CancellationError {
                await self.finishJob(key: key, outcome: .failure(ShellMediaInspectionError.cancelled))
            } catch {
                await self.finishJob(key: key, outcome: .failure(error))
            }
        }
    }

    private func finishJob(key: String, outcome: Result<ShellVideoFrameResult, Error>) async {
        guard let job = inFlightByKey.removeValue(forKey: key) else {
            return
        }
        if job.isRunning {
            activeCount = max(0, activeCount - 1)
            job.isRunning = false
        }
        job.executionTask = nil

        let startedAt = job.startedAt ?? clock.now
        let waiters = Array(job.waiters.values)
        job.waiters.removeAll()

        // 先尝试释放槽位给后续任务，避免缓存落盘阻塞队列
        drainQueueIfPossible()

        switch outcome {
        case let .success(result):
            if let cache {
                await saveCached(result, key: key, request: job.request, to: cache)
            }
            for waiter in waiters {
                let queueWait = max(0, startedAt.timeIntervalSince(waiter.enqueuedAt))
                waiter.continuation.resume(returning: result.withQueueWaitDuration(queueWait))
            }
        case let .failure(error):
            for waiter in waiters {
                waiter.continuation.resume(throwing: error)
            }
        }
    }

    private func cancelWaiter(key: String, waiterID: UUID) {
        guard let job = inFlightByKey[key],
              let removed = job.waiters.removeValue(forKey: waiterID) else {
            return
        }

        // 只解除当前调用方的等待
        removed.continuation.resume(throwing: ShellMediaInspectionError.cancelled)

        // 仅当最后一个调用方也取消时，才真正中断底层读流并立即释放并发名额
        guard job.waiters.isEmpty else { return }

        inFlightByKey.removeValue(forKey: key)
        if let queuedIdx = queuedKeys.firstIndex(of: key) {
            queuedKeys.remove(at: queuedIdx)
        }
        if job.isRunning {
            job.isRunning = false
            activeCount = max(0, activeCount - 1)
            job.executionTask?.cancel()
            job.executionTask = nil
            drainQueueIfPossible()
        }
    }

    private func loadCached(key: String, from cache: ShellDiskCache) async -> ShellVideoFrameResult? {
        guard let raw = await cache.data(forKey: key),
              let envelope = try? JSONDecoder().decode(CachedFrameEnvelope.self, from: raw) else {
            return nil
        }
        return ShellVideoFrameResult(
            imageData: envelope.imageData,
            pixelSize: CGSize(width: envelope.width, height: envelope.height),
            queueWaitDuration: 0,
            extractionDuration: 0,
            mediaInfo: envelope.mediaInfo
        )
    }

    private func saveCached(
        _ result: ShellVideoFrameResult,
        key: String,
        request: ShellVideoFrameRequest,
        to cache: ShellDiskCache
    ) async {
        let envelope = CachedFrameEnvelope(
            imageData: result.imageData,
            width: result.pixelSize.width,
            height: result.pixelSize.height,
            mediaInfo: result.mediaInfo
        )
        guard let encoded = try? JSONEncoder().encode(envelope) else { return }
        let ttl: TimeInterval? = request.isLiveStream ? liveCacheTTL : vodCacheTTL
        _ = await cache.set(encoded, forKey: key, ttl: ttl)
    }
}
