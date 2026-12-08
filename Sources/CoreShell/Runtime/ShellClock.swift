import Foundation

/// 统一时钟抽象：生产环境使用系统时钟，测试环境可注入 `TestClock` 精确控制 TTL、退避重试与超时调度而无需真实 `sleep`
public protocol ShellClock: Sendable {
    var now: Date { get }
    func sleep(seconds: TimeInterval) async throws
}

public struct SystemShellClock: ShellClock {
    public init() {}

    public var now: Date {
        Date()
    }

    public func sleep(seconds: TimeInterval) async throws {
        try Task.checkCancellation()
        guard seconds > 0 else { return }
        let nanoseconds = UInt64(seconds * 1_000_000_000)
        try await Task.sleep(nanoseconds: nanoseconds)
    }
}
