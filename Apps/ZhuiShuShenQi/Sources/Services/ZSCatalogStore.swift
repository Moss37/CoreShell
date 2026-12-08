import CoreShell
import Foundation

/// 章节目录缓存策略：明确区分“该刷新了（软过期）”和“数据已不可用（硬过期）”
public struct ZSCatalogCachePolicy: Equatable, Sendable {
    /// 数据格式版本（结构升级时递增，自动隔离旧格式缓存）
    public let schemaVersion: Int
    /// 超过该时长视为“需要后台刷新”，但缓存仍立即可读
    public let softRefreshInterval: TimeInterval
    /// 超过该时长才视为“数据已不可用”；为 `nil` 表示离线永久可读
    public let hardExpirationInterval: TimeInterval?

    public init(
        schemaVersion: Int = 1,
        softRefreshInterval: TimeInterval = 15 * 60,
        hardExpirationInterval: TimeInterval? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.softRefreshInterval = max(0, softRefreshInterval)
        self.hardExpirationInterval = hardExpirationInterval
    }

    public static let `default` = ZSCatalogCachePolicy()
}

/// 持久化到磁盘缓存的章节目录信封
public struct ZSCatalogCacheRecord: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let bookID: String
    public let sourceID: String
    public let updatedAt: Date
    public let chapters: [ZSChapter]

    public init(
        schemaVersion: Int,
        bookID: String,
        sourceID: String,
        updatedAt: Date,
        chapters: [ZSChapter]
    ) {
        self.schemaVersion = schemaVersion
        self.bookID = bookID
        self.sourceID = sourceID
        self.updatedAt = updatedAt
        self.chapters = chapters
    }
}

/// 磁盘缓存读取结果
public struct ZSCatalogCacheLookup: Equatable, Sendable {
    public let record: ZSCatalogCacheRecord
    public let needsRefresh: Bool

    public init(record: ZSCatalogCacheRecord, needsRefresh: Bool) {
        self.record = record
        self.needsRefresh = needsRefresh
    }
}

/// 远端章节目录拉取抽象（生产可对接书源/REST API，测试可注入可控断网或乱序实现）
public protocol ZSCatalogRemoteFetcher: Sendable {
    func fetchChapters(bookID: String, sourceID: String) async throws -> [ZSChapter]
}

/// 默认章节目录拉取实现（优先匹配书架/种子书籍章节，供离线演示与默认体验使用）
public struct ZSDefaultCatalogRemoteFetcher: ZSCatalogRemoteFetcher {
    private let fallbackChapters: [ZSChapter]

    public init(fallbackChapters: [ZSChapter] = []) {
        self.fallbackChapters = fallbackChapters
    }

    public func fetchChapters(bookID: String, sourceID: String) async throws -> [ZSChapter] {
        if !fallbackChapters.isEmpty {
            return fallbackChapters
        }
        if let book = ZSCatalogSeedService.bookByID(bookID) {
            return book.chapters
        }
        return []
    }
}

/// 基于 `ShellDiskCache` 与 `ShellClock` 的章节目录持久化仓库
public final class ZSCatalogStore: Sendable {
    public let cache: ShellDiskCache
    public let clock: any ShellClock
    public let policy: ZSCatalogCachePolicy

    public init(
        cache: ShellDiskCache = Shell.cache,
        clock: any ShellClock = Shell.runtime.clock,
        policy: ZSCatalogCachePolicy = .default
    ) {
        self.cache = cache
        self.clock = clock
        self.policy = policy
    }

    public func cacheKey(bookID: String, sourceID: String) -> String {
        "zs.catalog.v\(policy.schemaVersion).\(bookID).\(sourceID)"
    }

    public func loadCached(bookID: String, sourceID: String) async -> ZSCatalogCacheLookup? {
        let key = cacheKey(bookID: bookID, sourceID: sourceID)
        guard let data = await cache.data(forKey: key),
              let record = try? JSONDecoder().decode(ZSCatalogCacheRecord.self, from: data),
              record.schemaVersion == policy.schemaVersion,
              record.bookID == bookID,
              record.sourceID == sourceID else {
            return nil
        }

        let age = max(0, clock.now.timeIntervalSince(record.updatedAt))
        if let hard = policy.hardExpirationInterval, age > hard {
            await cache.remove(forKey: key)
            return nil
        }
        let needsRefresh = age >= policy.softRefreshInterval
        return ZSCatalogCacheLookup(record: record, needsRefresh: needsRefresh)
    }

    @discardableResult
    public func save(chapters: [ZSChapter], bookID: String, sourceID: String) async -> ZSCatalogCacheRecord {
        let record = ZSCatalogCacheRecord(
            schemaVersion: policy.schemaVersion,
            bookID: bookID,
            sourceID: sourceID,
            updatedAt: clock.now,
            chapters: chapters
        )
        if let encoded = try? JSONEncoder().encode(record) {
            _ = await cache.set(
                encoded,
                forKey: cacheKey(bookID: bookID, sourceID: sourceID),
                ttl: policy.hardExpirationInterval
            )
        }
        return record
    }
}

/// 章节目录页面状态快照
public struct ZSCatalogSnapshot: Equatable, Sendable {
    public let bookID: String
    public let sourceID: String
    public let chapters: [ZSChapter]
    public let updatedAt: Date?
    public let isLoadingInitial: Bool
    public let isRefreshing: Bool
    public let isShowingCachedData: Bool
    public let errorMessage: String?

    public init(
        bookID: String = "",
        sourceID: String = "",
        chapters: [ZSChapter] = [],
        updatedAt: Date? = nil,
        isLoadingInitial: Bool = false,
        isRefreshing: Bool = false,
        isShowingCachedData: Bool = false,
        errorMessage: String? = nil
    ) {
        self.bookID = bookID
        self.sourceID = sourceID
        self.chapters = chapters
        self.updatedAt = updatedAt
        self.isLoadingInitial = isLoadingInitial
        self.isRefreshing = isRefreshing
        self.isShowingCachedData = isShowingCachedData
        self.errorMessage = errorMessage
    }
}

/// 章节目录控制器：先读上次成功缓存立即可选章，再按策略后台刷新；切换书源时严格隔离旧书源晚到响应
@MainActor
public final class ZSCatalogController {
    public private(set) var snapshot: ZSCatalogSnapshot {
        didSet { onStateChange?(snapshot) }
    }

    public var onStateChange: (@MainActor (ZSCatalogSnapshot) -> Void)?

    private let store: ZSCatalogStore
    private let remoteFetcher: any ZSCatalogRemoteFetcher
    private var currentRequestID: UInt64 = 0
    private var activeTask: Task<Void, Never>?

    public init(
        store: ZSCatalogStore = ZSCatalogStore(),
        remoteFetcher: any ZSCatalogRemoteFetcher = ZSDefaultCatalogRemoteFetcher()
    ) {
        self.store = store
        self.remoteFetcher = remoteFetcher
        self.snapshot = ZSCatalogSnapshot()
    }

    deinit {
        activeTask?.cancel()
    }

    /// 打开指定书籍与书源的目录：先展示缓存（若有），再视新鲜度或强制标志刷新远端
    @discardableResult
    public func open(
        bookID: String,
        sourceID: String,
        forceRefresh: Bool = false
    ) -> Task<Void, Never> {
        activeTask?.cancel()
        currentRequestID &+= 1
        let requestID = currentRequestID

        let sameTarget = (snapshot.bookID == bookID && snapshot.sourceID == sourceID)
        let retainedChapters = sameTarget ? snapshot.chapters : []
        let retainedUpdatedAt = sameTarget ? snapshot.updatedAt : nil

        snapshot = ZSCatalogSnapshot(
            bookID: bookID,
            sourceID: sourceID,
            chapters: retainedChapters,
            updatedAt: retainedUpdatedAt,
            isLoadingInitial: retainedChapters.isEmpty,
            isRefreshing: !retainedChapters.isEmpty,
            isShowingCachedData: sameTarget && snapshot.isShowingCachedData,
            errorMessage: nil
        )

        let store = self.store
        let fetcher = self.remoteFetcher
        let task = Task { @MainActor [weak self] in
            // 1. 先尝试从磁盘恢复该 (bookID, sourceID, schemaVersion) 的上次成功目录
            let cached = await store.loadCached(bookID: bookID, sourceID: sourceID)
            guard let self, self.isCurrent(requestID: requestID, bookID: bookID, sourceID: sourceID) else {
                return
            }

            if let cached {
                let shouldRefresh = forceRefresh || cached.needsRefresh
                self.snapshot = ZSCatalogSnapshot(
                    bookID: bookID,
                    sourceID: sourceID,
                    chapters: cached.record.chapters,
                    updatedAt: cached.record.updatedAt,
                    isLoadingInitial: false,
                    isRefreshing: shouldRefresh,
                    isShowingCachedData: true,
                    errorMessage: nil
                )
                guard shouldRefresh else {
                    self.activeTask = nil
                    return
                }
            } else {
                self.snapshot = ZSCatalogSnapshot(
                    bookID: bookID,
                    sourceID: sourceID,
                    chapters: [],
                    updatedAt: nil,
                    isLoadingInitial: true,
                    isRefreshing: false,
                    isShowingCachedData: false,
                    errorMessage: nil
                )
            }

            // 2. 向远端刷新最新目录
            do {
                let remoteChapters = try await fetcher.fetchChapters(bookID: bookID, sourceID: sourceID)
                guard self.isCurrent(requestID: requestID, bookID: bookID, sourceID: sourceID) else {
                    return
                }
                let saved = await store.save(chapters: remoteChapters, bookID: bookID, sourceID: sourceID)
                guard self.isCurrent(requestID: requestID, bookID: bookID, sourceID: sourceID) else {
                    return
                }
                self.activeTask = nil
                self.snapshot = ZSCatalogSnapshot(
                    bookID: bookID,
                    sourceID: sourceID,
                    chapters: saved.chapters,
                    updatedAt: saved.updatedAt,
                    isLoadingInitial: false,
                    isRefreshing: false,
                    isShowingCachedData: false,
                    errorMessage: nil
                )
            } catch is CancellationError {
                guard self.isCurrent(requestID: requestID, bookID: bookID, sourceID: sourceID) else {
                    return
                }
                self.activeTask = nil
                self.snapshot = ZSCatalogSnapshot(
                    bookID: bookID,
                    sourceID: sourceID,
                    chapters: self.snapshot.chapters,
                    updatedAt: self.snapshot.updatedAt,
                    isLoadingInitial: false,
                    isRefreshing: false,
                    isShowingCachedData: self.snapshot.isShowingCachedData,
                    errorMessage: self.snapshot.errorMessage
                )
            } catch {
                guard self.isCurrent(requestID: requestID, bookID: bookID, sourceID: sourceID) else {
                    return
                }
                self.activeTask = nil
                // 有缓存时保留目录可读 + 刷新失败轻提示；无缓存时展示首屏可重试错误
                self.snapshot = ZSCatalogSnapshot(
                    bookID: bookID,
                    sourceID: sourceID,
                    chapters: self.snapshot.chapters,
                    updatedAt: self.snapshot.updatedAt,
                    isLoadingInitial: false,
                    isRefreshing: false,
                    isShowingCachedData: self.snapshot.isShowingCachedData,
                    errorMessage: error.localizedDescription
                )
            }
        }
        activeTask = task
        return task
    }

    /// 切换书源：立即作废旧书源的在途请求，加载新书源目录（先读新书源缓存再刷新）
    @discardableResult
    public func switchSource(to newSourceID: String, forceRefresh: Bool = false) -> Task<Void, Never>? {
        guard !snapshot.bookID.isEmpty else { return nil }
        return open(bookID: snapshot.bookID, sourceID: newSourceID, forceRefresh: forceRefresh)
    }

    /// 失败重试或主动下拉刷新
    @discardableResult
    public func retry() -> Task<Void, Never>? {
        guard !snapshot.bookID.isEmpty else { return nil }
        return open(bookID: snapshot.bookID, sourceID: snapshot.sourceID, forceRefresh: true)
    }

    private func isCurrent(requestID: UInt64, bookID: String, sourceID: String) -> Bool {
        requestID == currentRequestID
            && snapshot.bookID == bookID
            && snapshot.sourceID == sourceID
    }
}
