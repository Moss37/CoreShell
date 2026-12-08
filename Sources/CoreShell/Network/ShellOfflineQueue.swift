import Foundation

/// 持久化离线写操作任务（Outbox 模式）
public struct ShellOfflineTask: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let idempotencyKey: String
    public let method: String
    public let path: String
    public let headers: [String: String]
    public let body: Data?
    public let createdAt: Date
    public var attemptCount: Int
    public let maxAttempts: Int

    public init(
        id: String = UUID().uuidString,
        idempotencyKey: String = UUID().uuidString,
        method: String = "POST",
        path: String,
        headers: [String: String] = [:],
        body: Data? = nil,
        createdAt: Date = Date(),
        attemptCount: Int = 0,
        maxAttempts: Int = 5
    ) {
        self.id = id
        self.idempotencyKey = idempotencyKey
        self.method = method
        self.path = path
        self.headers = headers
        self.body = body
        self.createdAt = createdAt
        self.attemptCount = attemptCount
        self.maxAttempts = max(1, maxAttempts)
    }
}

/// 离线写操作队列（Outbox）：
/// 弱网/断网时持久化写请求到本地 ShellKVStorage，网络恢复后按入队顺序与幂等键自动补偿重发，超限进入死信回调
public actor ShellOfflineQueue {
    public static let defaultStorageKey = "coreshell.network.offline_outbox"

    public typealias Executor = @Sendable (ShellOfflineTask) async throws -> Void
    public typealias DeadLetterHandler = @Sendable (ShellOfflineTask, Error) -> Void

    private let storage: any ShellKVStorage
    private let storageKey: String
    private var tasks: [ShellOfflineTask]
    private var executor: Executor?
    private var deadLetterHandler: DeadLetterHandler?
    private var isDraining = false

    public init(
        storage: any ShellKVStorage = Shell.kvStorage,
        storageKey: String = ShellOfflineQueue.defaultStorageKey
    ) {
        self.storage = storage
        self.storageKey = storageKey
        self.tasks = storage.get([ShellOfflineTask].self, forKey: storageKey) ?? []
    }

    public func configure(
        executor: @escaping Executor,
        deadLetterHandler: DeadLetterHandler? = nil
    ) {
        self.executor = executor
        self.deadLetterHandler = deadLetterHandler
    }

    public func pendingTasks() -> [ShellOfflineTask] {
        tasks
    }

    /// 入队离线写操作（自动按 idempotencyKey 去重并持久化）
    @discardableResult
    public func enqueue(_ task: ShellOfflineTask) -> Bool {
        guard !tasks.contains(where: { $0.idempotencyKey == task.idempotencyKey }) else {
            return false
        }
        tasks.append(task)
        persist()
        return true
    }

    /// 按 FIFO 顺序补偿执行所有待发送任务；返回本次成功出队的任务数
    @discardableResult
    public func drain() async -> Int {
        guard !isDraining, let executor else { return 0 }
        isDraining = true
        defer { isDraining = false }

        var succeededCount = 0
        var remaining: [ShellOfflineTask] = []

        for var task in tasks {
            do {
                try await executor(task)
                succeededCount += 1
            } catch {
                task.attemptCount += 1
                if task.attemptCount >= task.maxAttempts {
                    deadLetterHandler?(task, error)
                } else {
                    remaining.append(task)
                }
            }
        }

        tasks = remaining
        persist()
        return succeededCount
    }

    public func clearAll() {
        tasks.removeAll()
        storage.remove(forKey: storageKey)
    }

    private func persist() {
        storage.set(tasks, forKey: storageKey)
    }
}
