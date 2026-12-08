import CoreShell
import Foundation

// MARK: - 1. Controllable TestClock (Deterministic Time & Zero-Sleep Testing)

/// 可控虚拟时钟：测试可精确推进时间轴并按 `deadline` 顺序唤醒挂起的 `sleep` 任务，彻底消除真实 `Task.sleep` 竞态与耗时
public final class TestClock: ShellClock, @unchecked Sendable {
    private struct Sleeper {
        let id: UUID
        let deadline: Date
        let sequence: UInt64
        let continuation: CheckedContinuation<Void, Error>
    }

    private let lock = NSLock()
    private var currentNow: Date
    private var nextSequence: UInt64 = 0
    private var sleepers: [Sleeper] = []
    private var sleeperWaiters: [(requiredCount: Int, continuation: CheckedContinuation<Void, Never>)] = []

    public init(initialDate: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
        self.currentNow = initialDate
    }

    public var now: Date {
        lock.withLock { currentNow }
    }

    public var pendingSleeperCount: Int {
        lock.withLock { sleepers.count }
    }

    /// 推进虚拟时间并按到期先后顺序唤醒所有已到达 deadline 的挂起任务
    public func advance(by seconds: TimeInterval) {
        guard seconds > 0 else { return }
        let dueContinuations: [CheckedContinuation<Void, Error>] = lock.withLock {
            currentNow = currentNow.addingTimeInterval(seconds)
            let due = sleepers
                .filter { $0.deadline <= currentNow }
                .sorted { lhs, rhs in
                    if lhs.deadline != rhs.deadline { return lhs.deadline < rhs.deadline }
                    return lhs.sequence < rhs.sequence
                }
            let dueIDs = Set(due.map(\.id))
            sleepers.removeAll { dueIDs.contains($0.id) }
            return due.map(\.continuation)
        }
        for continuation in dueContinuations {
            continuation.resume()
        }
    }

    public func setNow(_ date: Date) {
        let delta = date.timeIntervalSince(now)
        if delta > 0 {
            advance(by: delta)
        } else {
            lock.withLock { currentNow = date }
        }
    }

    /// 确定性等待指定数量的后台任务进入 `clock.sleep(...)` 挂起点（事件驱动唤醒，无轮询 `sleep`）
    public func waitForSleepers(atLeast count: Int) async {
        guard count > 0 else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let satisfiedImmediately: Bool = lock.withLock {
                if sleepers.count >= count {
                    return true
                }
                sleeperWaiters.append((requiredCount: count, continuation: continuation))
                return false
            }
            if satisfiedImmediately {
                continuation.resume()
            }
        }
    }

    public func sleep(seconds: TimeInterval) async throws {
        try Task.checkCancellation()
        guard seconds > 0 else { return }

        let sleeperID = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let readyWaiters: [CheckedContinuation<Void, Never>] = lock.withLock {
                    if Task.isCancelled {
                        continuation.resume(throwing: CancellationError())
                        return []
                    }
                    nextSequence &+= 1
                    let deadline = currentNow.addingTimeInterval(seconds)
                    sleepers.append(
                        Sleeper(
                            id: sleeperID,
                            deadline: deadline,
                            sequence: nextSequence,
                            continuation: continuation
                        )
                    )
                    let currentCount = sleepers.count
                    let satisfied = sleeperWaiters.filter { currentCount >= $0.requiredCount }
                    sleeperWaiters.removeAll { currentCount >= $0.requiredCount }
                    return satisfied.map(\.continuation)
                }
                for waiter in readyWaiters {
                    waiter.resume()
                }
            }
        } onCancel: {
            let cancelledContinuation: CheckedContinuation<Void, Error>? = self.lock.withLock {
                guard let idx = self.sleepers.firstIndex(where: { $0.id == sleeperID }) else {
                    return nil
                }
                return self.sleepers.remove(at: idx).continuation
            }
            cancelledContinuation?.resume(throwing: CancellationError())
        }
    }
}

// MARK: - 2. ControllableTransferDriver (Step-by-Step Manual Transfer Control)

/// 可手动精确控制进度推进、分块写盘、完成与失败注入的传输驱动（用于测试暂停观察、取消保旧、重试与并发槽位调度）
public actor ControllableTransferDriver: ShellTransferDriver {
    public enum PresetOutcome: Sendable {
        case succeed(Data)
        case fail(ShellError, dirtyBytes: Data? = nil)
    }

    private struct ActiveHandle {
        let id: UUID
        let sourceURL: URL
        let stagingFileURL: URL
        var writtenBytes: Int64
        let continuation: AsyncThrowingStream<ShellTransferProgress, Error>.Continuation
    }

    private var activeHandles: [URL: [ActiveHandle]] = [:]
    private var presetQueues: [URL: [PresetOutcome]] = [:]
    private var attemptCounts: [URL: Int] = [:]
    private var startWaiters: [URL: [CheckedContinuation<Void, Never>]] = [:]

    public init() {}

    /// 预设某个 URL 后续每次下载尝试的结果队列（例如第 1 次失败、第 2 次成功）
    public func enqueuePreset(_ outcome: PresetOutcome, for sourceURL: URL) {
        presetQueues[sourceURL, default: []].append(outcome)
    }

    public func attemptCount(for sourceURL: URL) -> Int {
        attemptCounts[sourceURL] ?? 0
    }

    public func activeCount(for sourceURL: URL) -> Int {
        activeHandles[sourceURL]?.count ?? 0
    }

    public var totalActiveCount: Int {
        activeHandles.values.reduce(0) { $0 + $1.count }
    }

    /// 确定性等待某个 URL 的下载尝试真正启动并挂起在驱动中
    public func waitForStart(of sourceURL: URL) async {
        if !(activeHandles[sourceURL] ?? []).isEmpty {
            return
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            startWaiters[sourceURL, default: []].append(continuation)
        }
    }

    /// 向活跃传输的临时 `.part` 文件真实追加数据块并推送进度
    public func emitProgress(
        for sourceURL: URL,
        chunk: Data = Data(),
        bytesTransferred: Int64? = nil,
        totalBytes: Int64
    ) throws {
        guard var list = activeHandles[sourceURL], !list.isEmpty else { return }
        var handle = list[0]
        if !chunk.isEmpty {
            try Self.appendBytes(chunk, to: handle.stagingFileURL)
            handle.writtenBytes += Int64(chunk.count)
        }
        let reported = bytesTransferred ?? handle.writtenBytes
        handle.writtenBytes = reported
        list[0] = handle
        activeHandles[sourceURL] = list
        handle.continuation.yield(ShellTransferProgress(bytesTransferred: reported, totalBytes: totalBytes))
    }

    /// 手动完成指定 URL 的当前活跃传输（写入完整数据到 `stagingFileURL` 并正常结束流）
    public func complete(for sourceURL: URL, data: Data) throws {
        guard var list = activeHandles[sourceURL], !list.isEmpty else { return }
        let handle = list.removeFirst()
        activeHandles[sourceURL] = list.isEmpty ? nil : list

        try Self.writeFullBytes(data, to: handle.stagingFileURL)
        let size = Int64(data.count)
        handle.continuation.yield(ShellTransferProgress(bytesTransferred: size, totalBytes: size))
        handle.continuation.finish()
    }

    /// 手动令指定 URL 的当前活跃传输失败（可选先向 `stagingFileURL` 写入脏数据以验证服务清理机制）
    public func fail(for sourceURL: URL, error: ShellError, dirtyStagingBytes: Data? = nil) {
        guard var list = activeHandles[sourceURL], !list.isEmpty else { return }
        let handle = list.removeFirst()
        activeHandles[sourceURL] = list.isEmpty ? nil : list

        if let dirtyStagingBytes {
            try? Self.writeFullBytes(dirtyStagingBytes, to: handle.stagingFileURL)
        }
        handle.continuation.finish(throwing: error)
    }

    public nonisolated func download(
        from sourceURL: URL,
        to stagingFileURL: URL
    ) -> AsyncThrowingStream<ShellTransferProgress, Error> {
        AsyncThrowingStream(bufferingPolicy: .bufferingNewest(16)) { continuation in
            let handleID = UUID()
            Task {
                await self.registerDownload(
                    id: handleID,
                    sourceURL: sourceURL,
                    stagingFileURL: stagingFileURL,
                    continuation: continuation
                )
            }
            continuation.onTermination = { _ in
                Task {
                    await self.unregisterHandle(id: handleID, sourceURL: sourceURL)
                }
            }
        }
    }

    private func registerDownload(
        id: UUID,
        sourceURL: URL,
        stagingFileURL: URL,
        continuation: AsyncThrowingStream<ShellTransferProgress, Error>.Continuation
    ) {
        attemptCounts[sourceURL, default: 0] += 1

        if var queue = presetQueues[sourceURL], !queue.isEmpty {
            let next = queue.removeFirst()
            presetQueues[sourceURL] = queue.isEmpty ? nil : queue
            switch next {
            case let .succeed(data):
                do {
                    try Self.writeFullBytes(data, to: stagingFileURL)
                    let size = Int64(data.count)
                    continuation.yield(ShellTransferProgress(bytesTransferred: size, totalBytes: size))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: ShellError.from(error))
                }
            case let .fail(error, dirtyBytes):
                if let dirtyBytes {
                    try? Self.writeFullBytes(dirtyBytes, to: stagingFileURL)
                }
                continuation.finish(throwing: error)
            }
            return
        }

        let handle = ActiveHandle(
            id: id,
            sourceURL: sourceURL,
            stagingFileURL: stagingFileURL,
            writtenBytes: 0,
            continuation: continuation
        )
        activeHandles[sourceURL, default: []].append(handle)

        if let waiters = startWaiters.removeValue(forKey: sourceURL) {
            for waiter in waiters {
                waiter.resume()
            }
        }
    }

    private func unregisterHandle(id: UUID, sourceURL: URL) {
        guard var list = activeHandles[sourceURL] else { return }
        list.removeAll { $0.id == id }
        activeHandles[sourceURL] = list.isEmpty ? nil : list
    }

    private static func writeFullBytes(_ data: Data, to fileURL: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: fileURL, options: .atomic)
    }

    private static func appendBytes(_ chunk: Data, to fileURL: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !fm.fileExists(atPath: fileURL.path) {
            fm.createFile(atPath: fileURL.path, contents: nil)
        }
        let fh = try FileHandle(forWritingTo: fileURL)
        defer { try? fh.close() }
        try fh.seekToEnd()
        try fh.write(contentsOf: chunk)
    }
}

// MARK: - 3. TemporaryStorageSandbox (Isolated Disk Sandbox for Deterministic Tests)

/// 独立临时存储沙盒：为每个测试用例分配互不干扰的缓存目录、传输临时目录与目标文件目录，并在销毁时自动清理
public final class TemporaryStorageSandbox: @unchecked Sendable {
    public let rootURL: URL
    public let cacheRootURL: URL
    public let transfersStagingURL: URL
    public let downloadsURL: URL

    public init(prefix: String = "CoreShellSandbox") {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        self.rootURL = root
        self.cacheRootURL = root.appendingPathComponent("Caches", isDirectory: true)
        self.transfersStagingURL = root.appendingPathComponent("TransfersStaging", isDirectory: true)
        self.downloadsURL = root.appendingPathComponent("Downloads", isDirectory: true)

        let fm = FileManager.default
        try? fm.createDirectory(at: cacheRootURL, withIntermediateDirectories: true)
        try? fm.createDirectory(at: transfersStagingURL, withIntermediateDirectories: true)
        try? fm.createDirectory(at: downloadsURL, withIntermediateDirectories: true)
    }

    deinit {
        cleanup()
    }

    public func fileURL(_ relativePath: String) -> URL {
        downloadsURL.appendingPathComponent(relativePath)
    }

    public func stagingFileCount() -> Int {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: transfersStagingURL,
            includingPropertiesForKeys: nil
        )) ?? []
        return files.count
    }

    public func makeDiskCache(
        name: String = "TestCache",
        maxBytes: Int = 10 * 1024 * 1024,
        maxMemoryBytes: Int = 2 * 1024 * 1024,
        clock: any ShellClock = SystemShellClock()
    ) -> ShellDiskCache {
        ShellDiskCache(
            directoryName: name,
            maxBytes: maxBytes,
            maxMemoryBytes: maxMemoryBytes,
            baseDirectory: cacheRootURL,
            clock: clock
        )
    }

    public func makeImagePipeline(
        memoryCostLimitBytes: Int = 8 * 1024 * 1024,
        clock: any ShellClock = SystemShellClock()
    ) -> ShellImagePipeline {
        ShellImagePipeline(
            diskCache: makeDiskCache(name: "ImagePipelineCache", clock: clock),
            memoryCostLimitBytes: memoryCostLimitBytes
        )
    }

    public func makeTransferService(
        driver: any ShellTransferDriver,
        maxConcurrentTransfers: Int = 3,
        session: ShellSession? = nil,
        clock: any ShellClock = SystemShellClock()
    ) -> DefaultShellTransferService {
        let isolatedSession = session ?? ShellSession(
            keychain: InMemoryKeychainStorage(),
            userCache: makeDiskCache(name: "SessionUserCache", clock: clock)
        )
        return DefaultShellTransferService(
            driver: driver,
            stagingDirectory: transfersStagingURL,
            maxConcurrentTransfers: maxConcurrentTransfers,
            session: isolatedSession,
            clock: clock
        )
    }

    public func makeRuntime(
        clock: any ShellClock = SystemShellClock(),
        network: (any ShellNetworkClient)? = nil,
        images: ShellImagePipeline? = nil,
        transferDriver: (any ShellTransferDriver)? = nil,
        maxConcurrentTransfers: Int = 3
    ) -> ShellRuntime {
        let kv = InMemoryKVStorage()
        let keychain = InMemoryKeychainStorage()
        let diskCache = makeDiskCache(name: "RuntimeCache", clock: clock)
        let userCache = makeDiskCache(name: "RuntimeUserCache", clock: clock)
        let isolatedSession = ShellSession(keychain: keychain, userCache: userCache)
        let isolatedImages = images ?? ShellImagePipeline(diskCache: diskCache)
        let transfers: (any ShellTransferService)? = transferDriver.map {
            DefaultShellTransferService(
                driver: $0,
                stagingDirectory: transfersStagingURL,
                maxConcurrentTransfers: maxConcurrentTransfers,
                session: isolatedSession,
                clock: clock
            )
        }
        return ShellRuntime(
            clock: clock,
            cacheDirectoryURL: cacheRootURL,
            kvStorage: kv,
            keychain: keychain,
            cache: diskCache,
            session: isolatedSession,
            hud: SpyHUD(),
            network: network ?? MockNetworkClient(),
            images: isolatedImages,
            transfers: transfers
        )
    }

    public func cleanup() {
        try? FileManager.default.removeItem(at: rootURL)
    }
}
