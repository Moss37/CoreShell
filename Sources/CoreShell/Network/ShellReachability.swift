import Foundation
import Network

public enum ShellNetworkInterface: String, Equatable, Sendable {
    case wifi
    case cellular
    case wired
    case other
}

public enum ShellNetworkStatus: Equatable, Sendable {
    case satisfied(interface: ShellNetworkInterface)
    case unsatisfied
    case requiresConnection

    public var isReachable: Bool {
        if case .satisfied = self { return true }
        return false
    }
}

/// 基于 Apple Network.framework (NWPathMonitor) 的网络连通性监测器
public final class ShellReachability: @unchecked Sendable {
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "com.enterprise.coreshell.reachability")
    private let lock = NSLock()
    private var _currentStatus: ShellNetworkStatus = .satisfied(interface: .other)
    private var continuations: [UUID: AsyncStream<ShellNetworkStatus>.Continuation] = [:]
    private var isStarted = false

    public init() {}

    deinit {
        stop()
    }

    public var currentStatus: ShellNetworkStatus {
        lock.withLock { _currentStatus }
    }

    public var isReachable: Bool {
        currentStatus.isReachable
    }

    public func start() {
        let shouldStart = lock.withLock { () -> Bool in
            guard !isStarted else { return false }
            isStarted = true
            return true
        }
        guard shouldStart else { return }

        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let status = Self.mapPath(path)
            let targets = self.lock.withLock { () -> [AsyncStream<ShellNetworkStatus>.Continuation] in
                self._currentStatus = status
                return Array(self.continuations.values)
            }
            for continuation in targets {
                continuation.yield(status)
            }
        }
        monitor.start(queue: queue)
    }

    public func stop() {
        let shouldStop = lock.withLock { () -> Bool in
            guard isStarted else { return false }
            isStarted = false
            return true
        }
        if shouldStop {
            monitor.cancel()
        }
    }

    public func statusStream() -> AsyncStream<ShellNetworkStatus> {
        start()
        let id = UUID()
        return AsyncStream { continuation in
            let initial = lock.withLock { () -> ShellNetworkStatus in
                continuations[id] = continuation
                return _currentStatus
            }
            continuation.yield(initial)

            continuation.onTermination = { [weak self] _ in
                _ = self?.lock.withLock {
                    self?.continuations.removeValue(forKey: id)
                }
            }
        }
    }

    private static func mapPath(_ path: NWPath) -> ShellNetworkStatus {
        switch path.status {
        case .satisfied:
            if path.usesInterfaceType(.wifi) { return .satisfied(interface: .wifi) }
            if path.usesInterfaceType(.cellular) { return .satisfied(interface: .cellular) }
            if path.usesInterfaceType(.wiredEthernet) { return .satisfied(interface: .wired) }
            return .satisfied(interface: .other)
        case .requiresConnection:
            return .requiresConnection
        case .unsatisfied:
            return .unsatisfied
        @unknown default:
            return .unsatisfied
        }
    }
}
