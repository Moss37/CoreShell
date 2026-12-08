import Foundation

/// 批量任务进度快照
public struct ShellBatchProgress: Equatable, Sendable {
    public let completed: Int
    public let failed: Int
    public let total: Int

    public var fractionCompleted: Double {
        guard total > 0 else { return 1.0 }
        return min(1.0, Double(completed + failed) / Double(total))
    }

    public init(completed: Int, failed: Int, total: Int) {
        self.completed = completed
        self.failed = failed
        self.total = total
    }
}

/// 通用可控并发度的批量异步执行/下载调度器（支持结构化取消与实时进度回调）
public actor ShellBatchDownloader {
    public let maxConcurrentTasks: Int

    public init(maxConcurrentTasks: Int = 3) {
        self.maxConcurrentTasks = max(1, maxConcurrentTasks)
    }

    @discardableResult
    public func run<Item: Sendable>(
        items: [Item],
        onProgress: (@Sendable (ShellBatchProgress) -> Void)? = nil,
        work: @escaping @Sendable (Item) async throws -> Void
    ) async -> ShellBatchProgress {
        let total = items.count
        guard total > 0 else {
            let done = ShellBatchProgress(completed: 0, failed: 0, total: 0)
            onProgress?(done)
            return done
        }

        var completed = 0
        var failed = 0
        let concurrency = min(maxConcurrentTasks, total)

        await withTaskGroup(of: Bool.self) { group in
            var nextIndex = 0

            for _ in 0..<concurrency {
                let item = items[nextIndex]
                nextIndex += 1
                group.addTask {
                    do {
                        try Task.checkCancellation()
                        try await work(item)
                        return true
                    } catch {
                        return false
                    }
                }
            }

            for await succeeded in group {
                if succeeded {
                    completed += 1
                } else {
                    failed += 1
                }
                onProgress?(ShellBatchProgress(completed: completed, failed: failed, total: total))

                if nextIndex < total, !Task.isCancelled {
                    let item = items[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        do {
                            try Task.checkCancellation()
                            try await work(item)
                            return true
                        } catch {
                            return false
                        }
                    }
                }
            }
        }

        return ShellBatchProgress(completed: completed, failed: failed, total: total)
    }
}
