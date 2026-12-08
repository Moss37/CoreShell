import Foundation

/// 纯 Swift Concurrency 主线程防抖器（适用于搜索输入联想等场景，零 Combine/RxSwift 依赖）
@MainActor
public final class ShellDebouncer {
    private let delay: TimeInterval
    private var pendingTask: Task<Void, Never>?

    public init(delay: TimeInterval = 0.3) {
        self.delay = max(0, delay)
    }

    deinit {
        pendingTask?.cancel()
    }

    public func schedule(_ action: @escaping @MainActor () -> Void) {
        pendingTask?.cancel()
        let delayNs = UInt64(delay * 1_000_000_000)
        pendingTask = Task { @MainActor in
            if delayNs > 0 {
                try? await Task.sleep(nanoseconds: delayNs)
            }
            guard !Task.isCancelled else { return }
            action()
        }
    }

    public func cancel() {
        pendingTask?.cancel()
        pendingTask = nil
    }
}

/// 纯 Swift 主线程节流器（适用于防连击、滚动上报等高频事件）
@MainActor
public final class ShellThrottler {
    private let interval: TimeInterval
    private var lastExecutionDate: Date = .distantPast

    public init(interval: TimeInterval = 0.5) {
        self.interval = max(0, interval)
    }

    @discardableResult
    public func run(_ action: @MainActor () -> Void) -> Bool {
        let now = Date()
        guard now.timeIntervalSince(lastExecutionDate) >= interval else {
            return false
        }
        lastExecutionDate = now
        action()
        return true
    }

    public func reset() {
        lastExecutionDate = .distantPast
    }
}
