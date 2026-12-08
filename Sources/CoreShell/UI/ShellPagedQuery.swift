import Foundation

/// 分页查询单页返回结果
public struct ShellPageResult<Item: Sendable, Cursor: Equatable & Sendable>: Sendable {
    public let items: [Item]
    public let nextCursor: Cursor?

    public init(items: [Item], nextCursor: Cursor?) {
        self.items = items
        self.nextCursor = nextCursor
    }
}

/// 分页查询正在执行或最近一次失败的操作类型
public enum ShellPagedQueryOperation<Cursor: Equatable & Sendable>: Equatable, Sendable {
    case initialLoad
    case refresh
    case loadMore(cursor: Cursor)
}

/// 分页查询失败信息
public struct ShellPagedQueryFailure<Cursor: Equatable & Sendable>: Equatable, Sendable {
    public let operation: ShellPagedQueryOperation<Cursor>
    public let message: String

    public init(operation: ShellPagedQueryOperation<Cursor>, message: String) {
        self.operation = operation
        self.message = message
    }
}

/// `ShellPagedQuery` 对外暴露的不可变状态快照
public struct ShellPagedQuerySnapshot<
    Query: Equatable & Sendable,
    Item: Sendable,
    Cursor: Equatable & Sendable
>: Sendable {
    public let query: Query?
    public let items: [Item]
    public let nextCursor: Cursor?
    public let generation: UInt64
    public let activeOperation: ShellPagedQueryOperation<Cursor>?
    public let lastFailure: ShellPagedQueryFailure<Cursor>?

    public init(
        query: Query? = nil,
        items: [Item] = [],
        nextCursor: Cursor? = nil,
        generation: UInt64 = 0,
        activeOperation: ShellPagedQueryOperation<Cursor>? = nil,
        lastFailure: ShellPagedQueryFailure<Cursor>? = nil
    ) {
        self.query = query
        self.items = items
        self.nextCursor = nextCursor
        self.generation = generation
        self.activeOperation = activeOperation
        self.lastFailure = lastFailure
    }

    public var hasMore: Bool {
        nextCursor != nil
    }

    public var isLoadingInitial: Bool {
        if case .initialLoad = activeOperation { return true }
        return false
    }

    public var isRefreshing: Bool {
        if case .refresh = activeOperation { return true }
        return false
    }

    public var isLoadingMore: Bool {
        if case .loadMore = activeOperation { return true }
        return false
    }

    public var isEmpty: Bool {
        query != nil && items.isEmpty && activeOperation == nil && lastFailure == nil
    }
}

/// 可独立测试的分页查询控制器：
/// - 负责三件事：替换当前查询（`replace`）、刷新首批数据（`refresh`）、加载下一页（`loadMore`）
/// - 统一用 `generation` + `requestID` 隔离乱序与过期响应，并记录最近一次失败操作以支持精准重试
@MainActor
public final class ShellPagedQuery<
    Query: Equatable & Sendable,
    Item: Sendable,
    Cursor: Equatable & Sendable
> {
    public typealias Snapshot = ShellPagedQuerySnapshot<Query, Item, Cursor>
    public typealias Loader = @Sendable (_ query: Query, _ cursor: Cursor?) async throws -> ShellPageResult<Item, Cursor>

    public private(set) var snapshot: Snapshot {
        didSet {
            onStateChange?(snapshot)
        }
    }

    public var onStateChange: (@MainActor (Snapshot) -> Void)?

    private let loader: Loader
    private var currentRequestID: UInt64 = 0
    private var activeTask: Task<Void, Never>?

    public init(loader: @escaping Loader) {
        self.loader = loader
        self.snapshot = Snapshot()
    }

    deinit {
        activeTask?.cancel()
    }

    /// 替换当前查询条件并加载首批数据；立即作废所有在途请求
    @discardableResult
    public func replace(query: Query, clearExistingItems: Bool = true) -> Task<Void, Never> {
        activeTask?.cancel()
        let nextGeneration = snapshot.generation &+ 1
        let requestID = nextRequestID()
        let preservedItems = clearExistingItems ? [] : snapshot.items

        snapshot = Snapshot(
            query: query,
            items: preservedItems,
            nextCursor: nil,
            generation: nextGeneration,
            activeOperation: preservedItems.isEmpty ? .initialLoad : .refresh,
            lastFailure: nil
        )

        let operation: ShellPagedQueryOperation<Cursor> = preservedItems.isEmpty ? .initialLoad : .refresh
        return startRequest(
            query: query,
            cursor: nil,
            operation: operation,
            generation: nextGeneration,
            requestID: requestID
        )
    }

    /// 刷新当前查询的首批数据；保留已有条目以便刷新期间和刷新失败时页面仍可读
    @discardableResult
    public func refresh() -> Task<Void, Never>? {
        guard let query = snapshot.query else { return nil }
        activeTask?.cancel()
        let nextGeneration = snapshot.generation &+ 1
        let requestID = nextRequestID()
        let operation: ShellPagedQueryOperation<Cursor> = snapshot.items.isEmpty ? .initialLoad : .refresh

        snapshot = Snapshot(
            query: query,
            items: snapshot.items,
            nextCursor: snapshot.nextCursor,
            generation: nextGeneration,
            activeOperation: operation,
            lastFailure: nil
        )

        return startRequest(
            query: query,
            cursor: nil,
            operation: operation,
            generation: nextGeneration,
            requestID: requestID
        )
    }

    /// 加载下一页；若无更多数据或已有在途请求则忽略
    @discardableResult
    public func loadMore() -> Task<Void, Never>? {
        guard let query = snapshot.query,
              let cursor = snapshot.nextCursor,
              snapshot.activeOperation == nil else {
            return nil
        }

        let generation = snapshot.generation
        let requestID = nextRequestID()
        let operation: ShellPagedQueryOperation<Cursor> = .loadMore(cursor: cursor)

        snapshot = Snapshot(
            query: query,
            items: snapshot.items,
            nextCursor: cursor,
            generation: generation,
            activeOperation: operation,
            lastFailure: nil
        )

        return startRequest(
            query: query,
            cursor: cursor,
            operation: operation,
            generation: generation,
            requestID: requestID
        )
    }

    /// 重试最近一次失败的操作（第三页失败时仅重发第三页一次，不刷新前两页）
    @discardableResult
    public func retryLastFailure() -> Task<Void, Never>? {
        guard let failure = snapshot.lastFailure else { return nil }
        switch failure.operation {
        case .initialLoad, .refresh:
            return refresh()
        case .loadMore:
            return loadMore()
        }
    }

    /// 清空状态并取消在途请求
    public func reset() {
        activeTask?.cancel()
        activeTask = nil
        _ = nextRequestID()
        let nextGeneration = snapshot.generation &+ 1
        snapshot = Snapshot(generation: nextGeneration)
    }

    // MARK: - 内部调度与统一代际校验

    private func nextRequestID() -> UInt64 {
        currentRequestID &+= 1
        return currentRequestID
    }

    private func isCurrentRequest(requestID: UInt64, generation: UInt64) -> Bool {
        requestID == currentRequestID && generation == snapshot.generation
    }

    private func startRequest(
        query: Query,
        cursor: Cursor?,
        operation: ShellPagedQueryOperation<Cursor>,
        generation: UInt64,
        requestID: UInt64
    ) -> Task<Void, Never> {
        let loader = self.loader
        let task = Task { @MainActor [weak self] in
            do {
                let page = try await loader(query, cursor)
                guard let self else { return }
                if Task.isCancelled {
                    self.completeCancellation(generation: generation, requestID: requestID)
                    return
                }
                self.completeSuccess(
                    page: page,
                    operation: operation,
                    generation: generation,
                    requestID: requestID
                )
            } catch is CancellationError {
                self?.completeCancellation(generation: generation, requestID: requestID)
            } catch {
                guard let self else { return }
                if Task.isCancelled {
                    self.completeCancellation(generation: generation, requestID: requestID)
                    return
                }
                self.completeFailure(
                    message: error.localizedDescription,
                    operation: operation,
                    generation: generation,
                    requestID: requestID
                )
            }
        }
        activeTask = task
        return task
    }

    private func completeCancellation(generation: UInt64, requestID: UInt64) {
        guard isCurrentRequest(requestID: requestID, generation: generation) else { return }
        activeTask = nil

        snapshot = Snapshot(
            query: snapshot.query,
            items: snapshot.items,
            nextCursor: snapshot.nextCursor,
            generation: snapshot.generation,
            activeOperation: nil,
            lastFailure: snapshot.lastFailure
        )
    }

    private func completeSuccess(
        page: ShellPageResult<Item, Cursor>,
        operation: ShellPagedQueryOperation<Cursor>,
        generation: UInt64,
        requestID: UInt64
    ) {
        guard isCurrentRequest(requestID: requestID, generation: generation) else { return }
        activeTask = nil

        let updatedItems: [Item]
        let resolvedNextCursor: Cursor?
        switch operation {
        case .initialLoad, .refresh:
            updatedItems = page.items
            resolvedNextCursor = page.nextCursor
        case let .loadMore(requestedCursor):
            updatedItems = snapshot.items + page.items
            // 游标未前进时停止自动翻页，防止列表触底重复请求同一页
            resolvedNextCursor = (page.nextCursor == requestedCursor) ? nil : page.nextCursor
        }

        snapshot = Snapshot(
            query: snapshot.query,
            items: updatedItems,
            nextCursor: resolvedNextCursor,
            generation: snapshot.generation,
            activeOperation: nil,
            lastFailure: nil
        )
    }

    private func completeFailure(
        message: String,
        operation: ShellPagedQueryOperation<Cursor>,
        generation: UInt64,
        requestID: UInt64
    ) {
        guard isCurrentRequest(requestID: requestID, generation: generation) else { return }
        activeTask = nil

        snapshot = Snapshot(
            query: snapshot.query,
            items: snapshot.items,
            nextCursor: snapshot.nextCursor,
            generation: snapshot.generation,
            activeOperation: nil,
            lastFailure: ShellPagedQueryFailure(operation: operation, message: message)
        )
    }
}
