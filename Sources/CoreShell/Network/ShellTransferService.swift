import Foundation

// MARK: - Transfer Identifier, Integrity & Models

public struct ShellTransferID: RawRepresentable, Hashable, Codable, CustomStringConvertible, ExpressibleByStringLiteral, Sendable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(_ value: String = UUID().uuidString) {
        self.rawValue = value
    }

    public init(stringLiteral value: String) {
        self.rawValue = value
    }

    public var description: String { rawValue }
}

/// 传输文件提交前完整性校验规则：
/// 在将 staging 临时文件原子替换到 `destinationURL` 前校验字节长度与 SHA-256 摘要；校验失败时保留既有目标文件完好无损
public struct ShellTransferIntegrity: Equatable, Sendable {
    public let expectedBytes: Int64?
    public let expectedSHA256Hex: String?

    public init(
        expectedBytes: Int64? = nil,
        expectedSHA256Hex: String? = nil
    ) {
        self.expectedBytes = expectedBytes
        let normalizedHash = expectedSHA256Hex?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        self.expectedSHA256Hex = (normalizedHash?.isEmpty == true) ? nil : normalizedHash
    }
}

public struct ShellTransferRequest: Equatable, Sendable {
    public let id: ShellTransferID?
    public let sourceURL: URL
    public let destinationURL: URL
    public let displayName: String?
    public let deduplicationKey: String?
    public let retryPolicy: ShellRetryPolicy
    public let bindToCurrentSession: Bool
    public let integrity: ShellTransferIntegrity?
    public let beforeCommitValidator: (@Sendable (URL) async throws -> Void)?
    private let validatorIdentity: UUID?

    public init(
        id: ShellTransferID? = nil,
        sourceURL: URL,
        destinationURL: URL,
        displayName: String? = nil,
        deduplicationKey: String? = nil,
        retryPolicy: ShellRetryPolicy = .none,
        bindToCurrentSession: Bool = false,
        integrity: ShellTransferIntegrity? = nil,
        beforeCommitValidator: (@Sendable (URL) async throws -> Void)? = nil
    ) {
        self.init(
            id: id,
            sourceURL: sourceURL,
            destinationURL: destinationURL,
            displayName: displayName,
            deduplicationKey: deduplicationKey,
            retryPolicy: retryPolicy,
            bindToCurrentSession: bindToCurrentSession,
            integrity: integrity,
            beforeCommitValidator: beforeCommitValidator,
            validatorIdentity: beforeCommitValidator != nil ? UUID() : nil
        )
    }

    internal init(
        id: ShellTransferID?,
        sourceURL: URL,
        destinationURL: URL,
        displayName: String?,
        deduplicationKey: String?,
        retryPolicy: ShellRetryPolicy,
        bindToCurrentSession: Bool,
        integrity: ShellTransferIntegrity?,
        beforeCommitValidator: (@Sendable (URL) async throws -> Void)?,
        validatorIdentity: UUID?
    ) {
        self.id = id
        self.sourceURL = sourceURL
        self.destinationURL = destinationURL
        self.displayName = displayName
        self.deduplicationKey = deduplicationKey
        self.retryPolicy = retryPolicy
        self.bindToCurrentSession = bindToCurrentSession
        self.integrity = integrity
        self.beforeCommitValidator = beforeCommitValidator
        self.validatorIdentity = validatorIdentity
    }

    public static func == (lhs: ShellTransferRequest, rhs: ShellTransferRequest) -> Bool {
        lhs.id == rhs.id &&
        lhs.sourceURL == rhs.sourceURL &&
        lhs.destinationURL == rhs.destinationURL &&
        lhs.displayName == rhs.displayName &&
        lhs.deduplicationKey == rhs.deduplicationKey &&
        lhs.retryPolicy == rhs.retryPolicy &&
        lhs.bindToCurrentSession == rhs.bindToCurrentSession &&
        lhs.integrity == rhs.integrity &&
        lhs.validatorIdentity == rhs.validatorIdentity
    }
}

public enum ShellTransferState: Equatable, Sendable {
    case queued
    case running(ShellTransferProgress)
    case succeeded(destinationURL: URL, totalBytes: Int64)
    case failed(ShellError)
    case cancelled

    public var isActive: Bool {
        switch self {
        case .queued, .running:
            return true
        case .succeeded, .failed, .cancelled:
            return false
        }
    }

    public var isTerminal: Bool {
        !isActive
    }

    public var progress: ShellTransferProgress? {
        switch self {
        case let .running(progress):
            return progress
        case let .succeeded(_, totalBytes):
            return ShellTransferProgress(bytesTransferred: totalBytes, totalBytes: totalBytes)
        case .queued, .failed, .cancelled:
            return nil
        }
    }
}

public struct ShellTransferSnapshot: Identifiable, Equatable, Sendable {
    public let id: ShellTransferID
    public let sourceURL: URL
    public let destinationURL: URL
    public let displayName: String
    public let deduplicationKey: String?
    public let state: ShellTransferState
    public let attemptCount: Int
    public let createdAt: Date
    public let updatedAt: Date

    public init(
        id: ShellTransferID,
        sourceURL: URL,
        destinationURL: URL,
        displayName: String,
        deduplicationKey: String?,
        state: ShellTransferState,
        attemptCount: Int,
        createdAt: Date,
        updatedAt: Date
    ) {
        self.id = id
        self.sourceURL = sourceURL
        self.destinationURL = destinationURL
        self.displayName = displayName
        self.deduplicationKey = deduplicationKey
        self.state = state
        self.attemptCount = attemptCount
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

// MARK: - Pluggable Streaming Transfer Driver

public protocol ShellTransferDriver: Sendable {
    /// 将 `sourceURL` 流式分块写入服务指定的独立临时文件 `stagingFileURL`，并按块上报进度。
    /// 提交前完整性验证、原子替换目标文件与异常临时文件清理由 `ShellTransferService` 统一托管。
    func download(
        from sourceURL: URL,
        to stagingFileURL: URL
    ) -> AsyncThrowingStream<ShellTransferProgress, Error>
}

/// 基于 `URLSession.bytes(from:)` 的 64KB 内存有界流式分块落盘驱动
public struct URLSessionShellTransferDriver: ShellTransferDriver {
    private let session: URLSession
    private let chunkThreshold: Int

    public init(session: URLSession = .shared, chunkThreshold: Int = 65_536) {
        self.session = session
        self.chunkThreshold = max(4_096, chunkThreshold)
    }

    public func download(
        from sourceURL: URL,
        to stagingFileURL: URL
    ) -> AsyncThrowingStream<ShellTransferProgress, Error> {
        let session = self.session
        let threshold = self.chunkThreshold

        return AsyncThrowingStream(bufferingPolicy: .bufferingNewest(8)) { continuation in
            let task = Task {
                let fm = FileManager.default
                let parentDir = stagingFileURL.deletingLastPathComponent()
                var fileHandle: FileHandle?

                let closeHandle: () -> Void = {
                    try? fileHandle?.close()
                    fileHandle = nil
                }

                do {
                    let (asyncBytes, response) = try await session.bytes(from: sourceURL)
                    if let httpResponse = response as? HTTPURLResponse,
                       !(200..<300).contains(httpResponse.statusCode) {
                        throw ShellError.server(statusCode: httpResponse.statusCode)
                    }

                    try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
                    if fm.fileExists(atPath: stagingFileURL.path) {
                        try? fm.removeItem(at: stagingFileURL)
                    }
                    fm.createFile(atPath: stagingFileURL.path, contents: nil)
                    let handle = try FileHandle(forWritingTo: stagingFileURL)
                    fileHandle = handle

                    let totalBytes = response.expectedContentLength
                    var chunk = Data()
                    chunk.reserveCapacity(threshold)
                    var received: Int64 = 0

                    continuation.yield(ShellTransferProgress(bytesTransferred: 0, totalBytes: totalBytes))

                    for try await byte in asyncBytes {
                        try Task.checkCancellation()
                        chunk.append(byte)
                        received += 1
                        if chunk.count >= threshold {
                            try handle.write(contentsOf: chunk)
                            chunk.removeAll(keepingCapacity: true)
                            continuation.yield(ShellTransferProgress(bytesTransferred: received, totalBytes: totalBytes))
                        }
                    }

                    try Task.checkCancellation()
                    if !chunk.isEmpty {
                        try handle.write(contentsOf: chunk)
                        chunk.removeAll(keepingCapacity: false)
                    }
                    try handle.close()
                    fileHandle = nil

                    continuation.yield(
                        ShellTransferProgress(
                            bytesTransferred: received,
                            totalBytes: max(totalBytes, received)
                        )
                    )
                    continuation.finish()
                } catch {
                    closeHandle()
                    if fm.fileExists(atPath: stagingFileURL.path) {
                        try? fm.removeItem(at: stagingFileURL)
                    }
                    continuation.finish(throwing: ShellError.from(error))
                }
            }

            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }
}

// MARK: - Staging Directory Ownership Coordinator

/// 跨服务实例的暂存目录所有权协调器：
/// 确保多个共享同一 `stagingDirectory` 的 `DefaultShellTransferService` / `ShellRuntime` 实例只清理可确认归属且已废弃的 `.part` 文件，
/// 绝不误删其他存活服务实例正在写入的活跃临时文件或外部非受管文件。
private final class ShellStagingOwnershipRegistry: @unchecked Sendable {
    static let shared = ShellStagingOwnershipRegistry()
    static let managedPrefix = ".coreshell-transfer."
    static let legacySuffix = ".coreshell.part"
    static let managedSuffix = ".part"

    private let lock = NSLock()
    private var aliveInstancesByDir: [String: Set<UUID>] = [:]
    private var activeFilesByDir: [String: Set<String>] = [:]

    func registerInstance(_ instanceID: UUID, directoryURL: URL) {
        let dirKey = directoryURL.standardizedFileURL.path
        lock.withLock {
            aliveInstancesByDir[dirKey, default: []].insert(instanceID)
        }
    }

    func unregisterInstance(_ instanceID: UUID, directoryURL: URL) {
        let dirKey = directoryURL.standardizedFileURL.path
        lock.withLock {
            aliveInstancesByDir[dirKey]?.remove(instanceID)
            if aliveInstancesByDir[dirKey]?.isEmpty == true {
                aliveInstancesByDir.removeValue(forKey: dirKey)
            }
        }
    }

    func claimFile(fileName: String, directoryURL: URL) {
        let dirKey = directoryURL.standardizedFileURL.path
        lock.withLock {
            activeFilesByDir[dirKey, default: []].insert(fileName)
        }
    }

    func releaseFile(fileName: String, directoryURL: URL) {
        let dirKey = directoryURL.standardizedFileURL.path
        lock.withLock {
            activeFilesByDir[dirKey]?.remove(fileName)
            if activeFilesByDir[dirKey]?.isEmpty == true {
                activeFilesByDir.removeValue(forKey: dirKey)
            }
        }
    }

    func makeStagingFileName(ownerID: UUID, transferID: ShellTransferID, token: UUID) -> String {
        let sanitized = transferID.rawValue.replacingOccurrences(
            of: "[^A-Za-z0-9_-]",
            with: "_",
            options: .regularExpression
        )
        let prefix = String(sanitized.prefix(24))
        return "\(Self.managedPrefix)\(ownerID.uuidString).\(prefix)-\(token.uuidString)\(Self.managedSuffix)"
    }

    /// 判断目录中的某个文件名是否确认属于传输服务受管且已经废弃（无存活所有者且非活跃）
    func canPurgeFile(
        fileName: String,
        directoryURL: URL,
        callerInstanceID: UUID,
        callerActiveFileNames: Set<String>
    ) -> Bool {
        if callerActiveFileNames.contains(fileName) {
            return false
        }
        let dirKey = directoryURL.standardizedFileURL.path
        let snapshot: (aliveOwners: Set<UUID>, activeFiles: Set<String>) = lock.withLock {
            (aliveInstancesByDir[dirKey] ?? [], activeFilesByDir[dirKey] ?? [])
        }
        if snapshot.activeFiles.contains(fileName) {
            return false
        }

        // 1. 新版带明确实例所有权前缀的受管暂存文件：.coreshell-transfer.<OwnerUUID>.<task>-<token>.part
        if fileName.hasPrefix(Self.managedPrefix), fileName.hasSuffix(Self.managedSuffix) {
            let remainder = fileName.dropFirst(Self.managedPrefix.count)
            guard let dotIndex = remainder.firstIndex(of: ".") else {
                return false
            }
            let ownerString = String(remainder[..<dotIndex])
            guard let ownerUUID = UUID(uuidString: ownerString) else {
                return false
            }
            if ownerUUID == callerInstanceID {
                // 归属当前调用实例自身，且已不在 callerActiveFileNames 中，确认已废弃
                return true
            }
            // 归属其他实例：仅当该所有者实例在当前进程中已不存在（如上次进程崩溃残留或实例已释放）时才允许回收
            return !snapshot.aliveOwners.contains(ownerUUID)
        }

        // 2. 兼容历史无所有者前缀的旧版 `.*.coreshell.part`：仅在当前目录没有任何其他存活实例时才允许回收
        if fileName.hasPrefix("."), fileName.hasSuffix(Self.legacySuffix) {
            let otherAliveOwners = snapshot.aliveOwners.subtracting([callerInstanceID])
            return otherAliveOwners.isEmpty
        }

        // 3. 其他非传输服务受管文件：一律保留不触碰
        return false
    }
}

// MARK: - Foreground Transfer Service Protocol & Actor Implementation

public protocol ShellTransferService: Sendable {
    @discardableResult
    func enqueue(_ request: ShellTransferRequest) async -> ShellTransferSnapshot

    func task(id: ShellTransferID) async -> ShellTransferSnapshot?
    func allTasks() async -> [ShellTransferSnapshot]

    func updates(for id: ShellTransferID) async -> AsyncStream<ShellTransferSnapshot>
    func updates() async -> AsyncStream<ShellTransferSnapshot>

    @discardableResult
    func cancel(id: ShellTransferID) async -> ShellTransferSnapshot?

    @discardableResult
    func retry(id: ShellTransferID) async -> ShellTransferSnapshot?

    func removeRecord(id: ShellTransferID) async
    func purgeOrphanStagingFiles() async
}

/// 统一前台文件传输服务：
/// - 传输任务归属于服务生命周期，页面销毁仅断开订阅而不中断下载
/// - 入队当刻绑定会话代际（`bindToCurrentSession`），跨会话排队任务出队前直接拦截取消，绝不跨会话启动
/// - 目录级实例所有权协调，共享暂存目录下多实例并发查询与清理绝不误删活跃 `.part` 文件
/// - 提交前支持字节长度、流式 SHA-256 摘要与自定义校验，校验失败或取消绝不损坏已有目标文件
public actor DefaultShellTransferService: ShellTransferService {
    private struct ManagedRecord {
        var request: ShellTransferRequest
        var snapshot: ShellTransferSnapshot
        var boundGeneration: UInt64?
    }

    private struct ActiveAttempt {
        let token: UUID
        let stagingFileURL: URL
        let worker: Task<Void, Never>
    }

    public let maxConcurrentTransfers: Int
    public nonisolated let stagingDirectoryURL: URL

    private nonisolated let instanceID = UUID()
    private let driver: any ShellTransferDriver
    private let session: ShellSession
    private let clock: any ShellClock
    private let logger: DefaultShellLogger
    private let fileManager = FileManager.default

    private var records: [ShellTransferID: ManagedRecord] = [:]
    private var orderedIDs: [ShellTransferID] = []
    private var pendingQueue: [ShellTransferID] = []
    private var activeAttempts: [ShellTransferID: ActiveAttempt] = [:]
    private var hasCleanedInitialOrphans = false

    private var taskContinuations: [ShellTransferID: [UUID: AsyncStream<ShellTransferSnapshot>.Continuation]] = [:]
    private var globalContinuations: [UUID: AsyncStream<ShellTransferSnapshot>.Continuation] = [:]

    public init(
        driver: any ShellTransferDriver = URLSessionShellTransferDriver(),
        stagingDirectory: URL? = nil,
        maxConcurrentTransfers: Int = 3,
        session: ShellSession = .shared,
        clock: any ShellClock = SystemShellClock(),
        logger: DefaultShellLogger = DefaultShellLogger()
    ) {
        let fm = FileManager.default
        let resolvedStaging = stagingDirectory.or(
            fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("CoreShellTransfersStaging", isDirectory: true)
        )
        try? fm.createDirectory(at: resolvedStaging, withIntermediateDirectories: true)
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        var mutableStaging = resolvedStaging
        try? mutableStaging.setResourceValues(resourceValues)

        self.driver = driver
        self.stagingDirectoryURL = resolvedStaging
        self.maxConcurrentTransfers = max(1, maxConcurrentTransfers)
        self.session = session
        self.clock = clock
        self.logger = logger

        ShellStagingOwnershipRegistry.shared.registerInstance(instanceID, directoryURL: resolvedStaging)
    }

    deinit {
        ShellStagingOwnershipRegistry.shared.unregisterInstance(instanceID, directoryURL: stagingDirectoryURL)
    }

    @discardableResult
    public func enqueue(_ request: ShellTransferRequest) async -> ShellTransferSnapshot {
        ensureInitialOrphanCleanup()
        cancelExpiredQueuedRecordsIfNeeded()
        let canonicalDestPath = request.destinationURL.standardizedFileURL.path

        // 1. 显式指定 ID：活跃则直接幂等返回，终态则原地重置入队
        if let explicitID = request.id, let existing = records[explicitID] {
            if existing.snapshot.state.isActive {
                return existing.snapshot
            }
            return requeueExisting(id: explicitID, updatedRequest: request)
        }

        // 2. 按去重键查找：活跃则复用，失败/已取消则原地复用同一任务 ID 重新入队
        if let dedupKey = request.deduplicationKey, !dedupKey.isEmpty {
            if let matchedID = orderedIDs.first(where: { records[$0]?.request.deduplicationKey == dedupKey }),
               let existing = records[matchedID] {
                if existing.snapshot.state.isActive {
                    return existing.snapshot
                }
                if case .failed = existing.snapshot.state {
                    return requeueExisting(id: matchedID, updatedRequest: request)
                }
                if case .cancelled = existing.snapshot.state {
                    return requeueExisting(id: matchedID, updatedRequest: request)
                }
            }
        }

        // 3. 同一目标文件路径已有活跃下载任务时，直接复用现有活跃任务，防止并发写同一目标路径
        if let activeSameDestID = orderedIDs.first(where: { id in
            guard let rec = records[id], rec.snapshot.state.isActive else { return false }
            return rec.request.destinationURL.standardizedFileURL.path == canonicalDestPath
        }), let existing = records[activeSameDestID] {
            return existing.snapshot
        }

        let resolvedID = request.id.or(ShellTransferID())
        let now = clock.now
        let resolvedName = Self.resolveDisplayName(for: request)
        let capturedGeneration: UInt64? = request.bindToCurrentSession ? session.activeGeneration() : nil
        let snapshot = ShellTransferSnapshot(
            id: resolvedID,
            sourceURL: request.sourceURL,
            destinationURL: request.destinationURL,
            displayName: resolvedName,
            deduplicationKey: request.deduplicationKey,
            state: .queued,
            attemptCount: 0,
            createdAt: now,
            updatedAt: now
        )
        records[resolvedID] = ManagedRecord(
            request: request,
            snapshot: snapshot,
            boundGeneration: capturedGeneration
        )
        orderedIDs.removeAll { $0 == resolvedID }
        orderedIDs.insert(resolvedID, at: 0)
        enqueuePending(id: resolvedID)
        broadcast(snapshot)
        scheduleNextIfNeeded()
        return records[resolvedID]?.snapshot ?? snapshot
    }

    public func task(id: ShellTransferID) async -> ShellTransferSnapshot? {
        ensureInitialOrphanCleanup()
        cancelExpiredQueuedRecordsIfNeeded()
        return records[id]?.snapshot
    }

    public func allTasks() async -> [ShellTransferSnapshot] {
        ensureInitialOrphanCleanup()
        cancelExpiredQueuedRecordsIfNeeded()
        return orderedIDs.compactMap { records[$0]?.snapshot }
    }

    public func updates(for id: ShellTransferID) async -> AsyncStream<ShellTransferSnapshot> {
        ensureInitialOrphanCleanup()
        cancelExpiredQueuedRecordsIfNeeded()
        let subscriberID = UUID()
        let initialSnapshot = records[id]?.snapshot

        return AsyncStream(bufferingPolicy: .bufferingNewest(16)) { continuation in
            if let initialSnapshot {
                continuation.yield(initialSnapshot)
            }
            taskContinuations[id, default: [:]][subscriberID] = continuation
            continuation.onTermination = { [weak self] _ in
                Task {
                    await self?.removeTaskSubscriber(id: id, subscriberID: subscriberID)
                }
            }
        }
    }

    public func updates() async -> AsyncStream<ShellTransferSnapshot> {
        ensureInitialOrphanCleanup()
        cancelExpiredQueuedRecordsIfNeeded()
        let subscriberID = UUID()

        return AsyncStream(bufferingPolicy: .bufferingNewest(64)) { continuation in
            globalContinuations[subscriberID] = continuation
            continuation.onTermination = { [weak self] _ in
                Task {
                    await self?.removeGlobalSubscriber(subscriberID: subscriberID)
                }
            }
        }
    }

    @discardableResult
    public func cancel(id: ShellTransferID) async -> ShellTransferSnapshot? {
        ensureInitialOrphanCleanup()
        guard var record = records[id] else { return nil }

        pendingQueue.removeAll { $0 == id }

        if let active = activeAttempts.removeValue(forKey: id) {
            active.worker.cancel()
            cleanupStagingFile(at: active.stagingFileURL)
        }

        guard record.snapshot.state.isActive else {
            return record.snapshot
        }

        transitionToCancelled(id: id, record: &record)
        scheduleNextIfNeeded()
        return record.snapshot
    }

    @discardableResult
    public func retry(id: ShellTransferID) async -> ShellTransferSnapshot? {
        ensureInitialOrphanCleanup()
        cancelExpiredQueuedRecordsIfNeeded()
        guard let existing = records[id] else { return nil }
        if existing.snapshot.state.isActive {
            return existing.snapshot
        }
        switch existing.snapshot.state {
        case .failed, .cancelled:
            return requeueExisting(id: id, updatedRequest: existing.request)
        case .succeeded, .queued, .running:
            return existing.snapshot
        }
    }

    public func removeRecord(id: ShellTransferID) async {
        ensureInitialOrphanCleanup()
        _ = await cancel(id: id)
        records.removeValue(forKey: id)
        orderedIDs.removeAll { $0 == id }
        if let subscribers = taskContinuations.removeValue(forKey: id) {
            for continuation in subscribers.values {
                continuation.finish()
            }
        }
    }

    public func purgeOrphanStagingFiles() async {
        hasCleanedInitialOrphans = true
        cleanupOrphanStagingFilesSync()
    }

    // MARK: - Internal Scheduling, Ownership Cleanup & Pre-Commit Integrity Verification

    private func ensureInitialOrphanCleanup() {
        guard !hasCleanedInitialOrphans else { return }
        hasCleanedInitialOrphans = true
        cleanupOrphanStagingFilesSync()
    }

    private func cleanupOrphanStagingFilesSync() {
        let localActiveNames = Set(activeAttempts.values.map { $0.stagingFileURL.lastPathComponent })
        guard let files = try? fileManager.contentsOfDirectory(
            at: stagingDirectoryURL,
            includingPropertiesForKeys: nil
        ) else {
            return
        }
        for file in files {
            let name = file.lastPathComponent
            if ShellStagingOwnershipRegistry.shared.canPurgeFile(
                fileName: name,
                directoryURL: stagingDirectoryURL,
                callerInstanceID: instanceID,
                callerActiveFileNames: localActiveNames
            ) {
                try? fileManager.removeItem(at: file)
            }
        }
    }

    /// 主动清理等待队列中入队会话已失效的任务（无需等到并发槽位释放即可呈现 `.cancelled`，出队时同样有二次拦截）
    private func cancelExpiredQueuedRecordsIfNeeded() {
        guard !pendingQueue.isEmpty else { return }
        var remainingQueue: [ShellTransferID] = []
        remainingQueue.reserveCapacity(pendingQueue.count)

        for queuedID in pendingQueue {
            guard var record = records[queuedID], record.snapshot.state == .queued else {
                continue
            }
            if let boundGen = record.boundGeneration, !session.isGenerationValid(boundGen) {
                transitionToCancelled(id: queuedID, record: &record)
            } else {
                remainingQueue.append(queuedID)
            }
        }
        pendingQueue = remainingQueue
    }

    private func requeueExisting(
        id: ShellTransferID,
        updatedRequest: ShellTransferRequest
    ) -> ShellTransferSnapshot {
        guard var record = records[id] else {
            fatalError("Expected transfer record for \(id)")
        }
        if let stale = activeAttempts.removeValue(forKey: id) {
            stale.worker.cancel()
            cleanupStagingFile(at: stale.stagingFileURL)
        }
        let resolvedValidator = updatedRequest.beforeCommitValidator ?? record.request.beforeCommitValidator
        let resolvedRequest = ShellTransferRequest(
            id: id,
            sourceURL: updatedRequest.sourceURL,
            destinationURL: updatedRequest.destinationURL,
            displayName: updatedRequest.displayName ?? record.request.displayName,
            deduplicationKey: updatedRequest.deduplicationKey ?? record.request.deduplicationKey,
            retryPolicy: updatedRequest.retryPolicy,
            bindToCurrentSession: updatedRequest.bindToCurrentSession,
            integrity: updatedRequest.integrity ?? record.request.integrity,
            beforeCommitValidator: resolvedValidator
        )
        let capturedGeneration: UInt64? = resolvedRequest.bindToCurrentSession ? session.activeGeneration() : nil
        record.request = resolvedRequest
        record.boundGeneration = capturedGeneration
        record.snapshot = ShellTransferSnapshot(
            id: id,
            sourceURL: resolvedRequest.sourceURL,
            destinationURL: resolvedRequest.destinationURL,
            displayName: Self.resolveDisplayName(for: resolvedRequest),
            deduplicationKey: resolvedRequest.deduplicationKey,
            state: .queued,
            attemptCount: record.snapshot.attemptCount,
            createdAt: record.snapshot.createdAt,
            updatedAt: clock.now
        )
        records[id] = record
        enqueuePending(id: id)
        broadcast(record.snapshot)
        scheduleNextIfNeeded()
        return records[id]?.snapshot ?? record.snapshot
    }

    private func enqueuePending(id: ShellTransferID) {
        if !pendingQueue.contains(id) {
            pendingQueue.append(id)
        }
    }

    private func scheduleNextIfNeeded() {
        cancelExpiredQueuedRecordsIfNeeded()

        while activeAttempts.count < maxConcurrentTransfers, !pendingQueue.isEmpty {
            let nextID = pendingQueue.removeFirst()
            guard var record = records[nextID], record.snapshot.state == .queued else {
                continue
            }

            // 出队启动前硬校验入队时捕获的会话代际：若会话已切换/注销，直接进入 .cancelled，0 次驱动调用、0 个文件创建
            let boundGeneration = record.boundGeneration
            if let boundGeneration, !session.isGenerationValid(boundGeneration) {
                transitionToCancelled(id: nextID, record: &record)
                continue
            }

            let attemptToken = UUID()
            let nextAttemptNumber = record.snapshot.attemptCount + 1
            let stagingFileURL = claimStagingFileURL(for: nextID, token: attemptToken)
            let initialProgress = ShellTransferProgress(bytesTransferred: 0, totalBytes: -1)

            record.snapshot = ShellTransferSnapshot(
                id: nextID,
                sourceURL: record.request.sourceURL,
                destinationURL: record.request.destinationURL,
                displayName: record.snapshot.displayName,
                deduplicationKey: record.request.deduplicationKey,
                state: .running(initialProgress),
                attemptCount: nextAttemptNumber,
                createdAt: record.snapshot.createdAt,
                updatedAt: clock.now
            )
            records[nextID] = record
            broadcast(record.snapshot)

            let requestCopy = record.request
            let driverCopy = driver
            let clockCopy = clock

            let worker = Task<Void, Never> { [weak self] in
                guard let self else { return }
                await self.executeTransferWorker(
                    id: nextID,
                    token: attemptToken,
                    request: requestCopy,
                    stagingFileURL: stagingFileURL,
                    driver: driverCopy,
                    clock: clockCopy,
                    boundGeneration: boundGeneration
                )
            }

            activeAttempts[nextID] = ActiveAttempt(
                token: attemptToken,
                stagingFileURL: stagingFileURL,
                worker: worker
            )

            if let boundGeneration {
                session.track(task: worker, for: boundGeneration)
            }
        }
    }

    private func executeTransferWorker(
        id: ShellTransferID,
        token: UUID,
        request: ShellTransferRequest,
        stagingFileURL: URL,
        driver: any ShellTransferDriver,
        clock: any ShellClock,
        boundGeneration: UInt64?
    ) async {
        do {
            let finalBytes = try await ShellRetryExecutor.run(
                policy: request.retryPolicy,
                clock: clock
            ) { [weak self] in
                try Task.checkCancellation()
                if let boundGeneration, let self, !(await self.isSessionGenerationStillValid(boundGeneration)) {
                    throw ShellError.cancelled
                }
                if let self {
                    await self.resetStagingFileBeforeRetryAttempt(at: stagingFileURL)
                }

                var latestProgress = ShellTransferProgress(bytesTransferred: 0, totalBytes: -1)
                for try await progress in driver.download(from: request.sourceURL, to: stagingFileURL) {
                    try Task.checkCancellation()
                    if let boundGeneration, let self, !(await self.isSessionGenerationStillValid(boundGeneration)) {
                        throw ShellError.cancelled
                    }
                    latestProgress = progress
                    await self?.recordRunningProgress(id: id, token: token, progress: progress)
                }
                try Task.checkCancellation()
                return latestProgress.bytesTransferred
            }

            // 提交前对独立 staging 临时文件执行完整性校验（字节长度、流式 SHA-256、自定义校验器）；失败抛错不触碰目标旧文件
            let verifiedBytes = try await Self.verifyStagingIntegrity(
                at: stagingFileURL,
                reportedBytes: finalBytes,
                request: request
            )

            await commitSucceededAttempt(
                id: id,
                token: token,
                stagingFileURL: stagingFileURL,
                verifiedBytes: verifiedBytes,
                boundGeneration: boundGeneration
            )
        } catch {
            let normalized = ShellError.from(error)
            await commitFailedOrCancelledAttempt(
                id: id,
                token: token,
                stagingFileURL: stagingFileURL,
                error: normalized
            )
        }
    }

    private static func verifyStagingIntegrity(
        at stagingFileURL: URL,
        reportedBytes: Int64,
        request: ShellTransferRequest
    ) async throws -> Int64 {
        try Task.checkCancellation()
        let fm = FileManager.default
        guard fm.fileExists(atPath: stagingFileURL.path) else {
            throw ShellError.integrityCheckFailed(reason: "Staging file missing before commit")
        }

        let actualBytes = (try? fm.attributesOfItem(atPath: stagingFileURL.path)[.size] as? NSNumber)?.int64Value ?? reportedBytes

        if let integrity = request.integrity {
            if let expectedBytes = integrity.expectedBytes, actualBytes != expectedBytes {
                throw ShellError.integrityCheckFailed(
                    reason: "Expected \(expectedBytes) bytes, got \(actualBytes) bytes"
                )
            }
            if let expectedSHA256 = integrity.expectedSHA256Hex {
                let actualSHA256 = try ShellCrypto.sha256Hex(ofFileAt: stagingFileURL)
                if actualSHA256 != expectedSHA256 {
                    throw ShellError.integrityCheckFailed(
                        reason: "SHA-256 mismatch (expected \(expectedSHA256), got \(actualSHA256))"
                    )
                }
            }
        }

        if let validator = request.beforeCommitValidator {
            try Task.checkCancellation()
            do {
                try await validator(stagingFileURL)
            } catch let shellErr as ShellError {
                throw shellErr
            } catch is CancellationError {
                throw ShellError.cancelled
            } catch {
                throw ShellError.integrityCheckFailed(reason: error.localizedDescription)
            }
        }

        try Task.checkCancellation()
        return max(reportedBytes, actualBytes)
    }

    private func isSessionGenerationStillValid(_ generation: UInt64) -> Bool {
        session.isGenerationValid(generation)
    }

    private func resetStagingFileBeforeRetryAttempt(at stagingFileURL: URL) {
        if fileManager.fileExists(atPath: stagingFileURL.path) {
            try? fileManager.removeItem(at: stagingFileURL)
        }
    }

    private func recordRunningProgress(
        id: ShellTransferID,
        token: UUID,
        progress: ShellTransferProgress
    ) {
        guard activeAttempts[id]?.token == token, var record = records[id] else { return }
        guard case .running = record.snapshot.state else { return }

        record.snapshot = ShellTransferSnapshot(
            id: record.snapshot.id,
            sourceURL: record.snapshot.sourceURL,
            destinationURL: record.snapshot.destinationURL,
            displayName: record.snapshot.displayName,
            deduplicationKey: record.snapshot.deduplicationKey,
            state: .running(progress),
            attemptCount: record.snapshot.attemptCount,
            createdAt: record.snapshot.createdAt,
            updatedAt: clock.now
        )
        records[id] = record
        broadcast(record.snapshot)
    }

    private func commitSucceededAttempt(
        id: ShellTransferID,
        token: UUID,
        stagingFileURL: URL,
        verifiedBytes: Int64,
        boundGeneration: UInt64?
    ) {
        defer {
            ShellStagingOwnershipRegistry.shared.releaseFile(
                fileName: stagingFileURL.lastPathComponent,
                directoryURL: stagingDirectoryURL
            )
        }

        // 若在最后时刻已被取消或已被新重试替换，决不覆盖目标文件，直接清理本次 staging 临时文件
        guard activeAttempts[id]?.token == token, var record = records[id] else {
            cleanupStagingFile(at: stagingFileURL)
            return
        }
        activeAttempts.removeValue(forKey: id)

        if let boundGeneration, !session.isGenerationValid(boundGeneration) {
            cleanupStagingFile(at: stagingFileURL)
            transitionToCancelled(id: id, record: &record)
            scheduleNextIfNeeded()
            return
        }

        let destinationURL = record.request.destinationURL
        do {
            let destinationDir = destinationURL.deletingLastPathComponent()
            try fileManager.createDirectory(at: destinationDir, withIntermediateDirectories: true)

            if fileManager.fileExists(atPath: destinationURL.path) {
                _ = try fileManager.replaceItemAt(destinationURL, withItemAt: stagingFileURL)
            } else {
                try fileManager.moveItem(at: stagingFileURL, to: destinationURL)
            }

            let actualSize = (try? fileManager.attributesOfItem(atPath: destinationURL.path)[.size] as? NSNumber)?.int64Value
            let resolvedBytes = max(verifiedBytes, actualSize.orZero)

            record.snapshot = ShellTransferSnapshot(
                id: record.snapshot.id,
                sourceURL: record.snapshot.sourceURL,
                destinationURL: destinationURL,
                displayName: record.snapshot.displayName,
                deduplicationKey: record.snapshot.deduplicationKey,
                state: .succeeded(destinationURL: destinationURL, totalBytes: resolvedBytes),
                attemptCount: record.snapshot.attemptCount,
                createdAt: record.snapshot.createdAt,
                updatedAt: clock.now
            )
            records[id] = record
            broadcast(record.snapshot)
        } catch {
            cleanupStagingFile(at: stagingFileURL)
            let shellErr = ShellError.from(error)
            logger.error("Transfer commit failed for '\(id)': \(shellErr.localizedDescription)", category: "Transfer")
            record.snapshot = ShellTransferSnapshot(
                id: record.snapshot.id,
                sourceURL: record.snapshot.sourceURL,
                destinationURL: destinationURL,
                displayName: record.snapshot.displayName,
                deduplicationKey: record.snapshot.deduplicationKey,
                state: .failed(shellErr),
                attemptCount: record.snapshot.attemptCount,
                createdAt: record.snapshot.createdAt,
                updatedAt: clock.now
            )
            records[id] = record
            broadcast(record.snapshot)
        }

        scheduleNextIfNeeded()
    }

    private func commitFailedOrCancelledAttempt(
        id: ShellTransferID,
        token: UUID,
        stagingFileURL: URL,
        error: ShellError
    ) {
        cleanupStagingFile(at: stagingFileURL)
        guard activeAttempts[id]?.token == token, var record = records[id] else {
            return
        }
        activeAttempts.removeValue(forKey: id)

        if error == .cancelled {
            transitionToCancelled(id: id, record: &record)
        } else {
            logger.error("Transfer '\(id)' failed: \(error.localizedDescription)", category: "Transfer")
            record.snapshot = ShellTransferSnapshot(
                id: record.snapshot.id,
                sourceURL: record.snapshot.sourceURL,
                destinationURL: record.snapshot.destinationURL,
                displayName: record.snapshot.displayName,
                deduplicationKey: record.snapshot.deduplicationKey,
                state: .failed(error),
                attemptCount: record.snapshot.attemptCount,
                createdAt: record.snapshot.createdAt,
                updatedAt: clock.now
            )
            records[id] = record
            broadcast(record.snapshot)
        }

        scheduleNextIfNeeded()
    }

    private func transitionToCancelled(id: ShellTransferID, record: inout ManagedRecord) {
        record.snapshot = ShellTransferSnapshot(
            id: record.snapshot.id,
            sourceURL: record.snapshot.sourceURL,
            destinationURL: record.snapshot.destinationURL,
            displayName: record.snapshot.displayName,
            deduplicationKey: record.snapshot.deduplicationKey,
            state: .cancelled,
            attemptCount: record.snapshot.attemptCount,
            createdAt: record.snapshot.createdAt,
            updatedAt: clock.now
        )
        records[id] = record
        broadcast(record.snapshot)
    }

    private func claimStagingFileURL(for id: ShellTransferID, token: UUID) -> URL {
        let fileName = ShellStagingOwnershipRegistry.shared.makeStagingFileName(
            ownerID: instanceID,
            transferID: id,
            token: token
        )
        ShellStagingOwnershipRegistry.shared.claimFile(
            fileName: fileName,
            directoryURL: stagingDirectoryURL
        )
        return stagingDirectoryURL.appendingPathComponent(fileName)
    }

    private func cleanupStagingFile(at url: URL) {
        ShellStagingOwnershipRegistry.shared.releaseFile(
            fileName: url.lastPathComponent,
            directoryURL: stagingDirectoryURL
        )
        if fileManager.fileExists(atPath: url.path) {
            try? fileManager.removeItem(at: url)
        }
    }

    private func broadcast(_ snapshot: ShellTransferSnapshot) {
        if let subscribers = taskContinuations[snapshot.id] {
            for continuation in subscribers.values {
                continuation.yield(snapshot)
            }
        }
        for continuation in globalContinuations.values {
            continuation.yield(snapshot)
        }
    }

    private func removeTaskSubscriber(id: ShellTransferID, subscriberID: UUID) {
        taskContinuations[id]?.removeValue(forKey: subscriberID)
        if taskContinuations[id]?.isEmpty == true {
            taskContinuations.removeValue(forKey: id)
        }
    }

    private func removeGlobalSubscriber(subscriberID: UUID) {
        globalContinuations.removeValue(forKey: subscriberID)
    }

    private static func resolveDisplayName(for request: ShellTransferRequest) -> String {
        if let explicit = request.displayName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !explicit.isEmpty {
            return explicit
        }
        let destLast = request.destinationURL.lastPathComponent
        if !destLast.isEmpty {
            return destLast
        }
        let sourceLast = request.sourceURL.lastPathComponent
        return sourceLast.isEmpty ? "Transfer" : sourceLast
    }
}
