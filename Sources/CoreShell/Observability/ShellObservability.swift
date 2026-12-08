import Foundation
import OSLog
import UIKit

public enum ShellLogLevel: Int, Comparable, Sendable {
    case debug = 0
    case info = 1
    case warning = 2
    case error = 3
    case none = 4

    public static func < (lhs: ShellLogLevel, rhs: ShellLogLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

public enum ShellMetricEvent: Sendable {
    case launchTaskCompleted(identifier: String, durationMs: Double, succeeded: Bool)
    case networkRequestCompleted(path: String, statusCode: Int?, durationMs: Double, succeeded: Bool)
    case routeOpened(path: String)
}

public protocol ShellTelemetryDelegate: AnyObject, Sendable {
    func didRecordMetric(_ event: ShellMetricEvent)
}

public protocol ShellLoggerProtocol: Sendable {
    func log(_ level: ShellLogLevel, category: String, message: String, isSensitive: Bool)
}

public final class DefaultShellLogger: ShellLoggerProtocol, @unchecked Sendable {
    private let subsystem: String
    private let lock = NSLock()
    private var _minLevel: ShellLogLevel
    private var _telemetryDelegate: (any ShellTelemetryDelegate)?

    public init(subsystem: String = "com.enterprise.coreshell", minLevel: ShellLogLevel = .info) {
        self.subsystem = subsystem
        self._minLevel = minLevel
    }

    public var minLevel: ShellLogLevel {
        get { lock.withLock { _minLevel } }
        set { lock.withLock { _minLevel = newValue } }
    }

    public var telemetryDelegate: (any ShellTelemetryDelegate)? {
        get { lock.withLock { _telemetryDelegate } }
        set { lock.withLock { _telemetryDelegate = newValue } }
    }

    public func log(_ level: ShellLogLevel, category: String = "General", message: String, isSensitive: Bool = false) {
        guard level >= minLevel, level != .none else { return }
        Task {
            await ShellPersistentLogStore.shared.append(
                level: level,
                category: category,
                message: message,
                isSensitive: isSensitive
            )
            #if DEBUG
            await ShellDebugLogStore.shared.append(
                level: level,
                category: category,
                message: message,
                isSensitive: isSensitive
            )
            #endif
        }
        let logger = Logger(subsystem: subsystem, category: category)
        switch level {
        case .debug:
            if isSensitive {
                logger.debug("\(message, privacy: .private)")
            } else {
                logger.debug("\(message, privacy: .public)")
            }
        case .info:
            if isSensitive {
                logger.info("\(message, privacy: .private)")
            } else {
                logger.info("\(message, privacy: .public)")
            }
        case .warning:
            if isSensitive {
                logger.warning("\(message, privacy: .private)")
            } else {
                logger.warning("\(message, privacy: .public)")
            }
        case .error:
            if isSensitive {
                logger.error("\(message, privacy: .private)")
            } else {
                logger.error("\(message, privacy: .public)")
            }
        case .none:
            break
        }
    }

    public func record(_ event: ShellMetricEvent) {
        #if DEBUG
        if case let .launchTaskCompleted(identifier, durationMs, succeeded) = event {
            Task {
                await ShellPerformanceStore.shared.recordLaunchTask(
                    identifier: identifier,
                    durationMs: durationMs,
                    succeeded: succeeded
                )
            }
        }
        #endif
        let delegate = lock.withLock { _telemetryDelegate }
        delegate?.didRecordMetric(event)
    }
}

public extension ShellLoggerProtocol {
    func debug(_ message: String, category: String = "General", isSensitive: Bool = false) {
        log(.debug, category: category, message: message, isSensitive: isSensitive)
    }

    func info(_ message: String, category: String = "General", isSensitive: Bool = false) {
        log(.info, category: category, message: message, isSensitive: isSensitive)
    }

    func warning(_ message: String, category: String = "General", isSensitive: Bool = false) {
        log(.warning, category: category, message: message, isSensitive: isSensitive)
    }

    func error(_ message: String, category: String = "General", isSensitive: Bool = false) {
        log(.error, category: category, message: message, isSensitive: isSensitive)
    }
}

/// 研发期调试面板（生产环境硬锁闭）
@MainActor
public final class ShellDebugPanel {
    public static let shared = ShellDebugPanel()
    private var isEnabled = false
    private var networkLogs: [String] = []

    private init() {}

    public func configure(for environment: ShellEnvironment) {
        isEnabled = (environment != .production)
    }

    public func appendNetworkLog(_ entry: String) {
        guard isEnabled else { return }
        networkLogs.append(entry)
        if networkLogs.count > 100 {
            networkLogs.removeFirst(networkLogs.count - 100)
        }
    }

    public func recentNetworkLogs() -> [String] {
        guard isEnabled else { return [] }
        return networkLogs
    }

    public func present(from presenter: UIViewController? = nil) {
        guard isEnabled else { return }
        #if DEBUG
        if ShellDebugHub.shared.present(from: presenter, animated: true) {
            return
        }
        #endif
        let target = presenter.orOptional(UIApplication.shellTopViewController)
        let summary = networkLogs.suffix(10).joined(separator: "\n\n")
        let alert = UIAlertController(
            title: "CoreShell Debug Panel",
            message: summary.isEmpty ? "暂无网络抓包记录" : summary,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "清理磁盘缓存", style: .default) { _ in
            Task { await Shell.cache.clearAll() }
        })
        alert.addAction(UIAlertAction(title: "清空日志", style: .destructive) { [weak self] _ in
            self?.networkLogs.removeAll()
        })
        alert.addAction(UIAlertAction(title: "关闭", style: .cancel))
        target?.present(alert, animated: true)
    }
}
