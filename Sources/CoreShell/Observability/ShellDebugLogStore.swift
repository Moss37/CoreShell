#if DEBUG
import Foundation

/// 调试期内存日志条目（敏感日志自动脱敏）
public struct ShellDebugLogRecord: Equatable, Sendable {
    public let timestamp: Date
    public let level: ShellLogLevel
    public let category: String
    public let message: String
    public let isSensitive: Bool

    public init(
        timestamp: Date = Date(),
        level: ShellLogLevel,
        category: String,
        message: String,
        isSensitive: Bool = false
    ) {
        self.timestamp = timestamp
        self.level = level
        self.category = category
        self.message = isSensitive ? "[REDACTED]" : message
        self.isSensitive = isSensitive
    }

    public var levelTag: String {
        switch level {
        case .debug: return "DEBUG"
        case .info: return "INFO"
        case .warning: return "WARN"
        case .error: return "ERROR"
        case .none: return "NONE"
        }
    }
}

/// 线程安全的调试期实时日志流存储（默认保留最近 200 条，自动脱敏）
public actor ShellDebugLogStore {
    public static let shared = ShellDebugLogStore()

    private var records: [ShellDebugLogRecord] = []
    private let maxCount: Int

    public init(maxCount: Int = 200) {
        self.maxCount = max(1, maxCount)
    }

    public func append(
        level: ShellLogLevel,
        category: String,
        message: String,
        isSensitive: Bool = false,
        timestamp: Date = Date()
    ) {
        guard level != .none else { return }
        let record = ShellDebugLogRecord(
            timestamp: timestamp,
            level: level,
            category: category,
            message: message,
            isSensitive: isSensitive
        )
        records.insert(record, at: 0)
        if records.count > maxCount {
            records.removeLast(records.count - maxCount)
        }
    }

    public func query(
        minLevel: ShellLogLevel = .debug,
        keyword: String? = nil,
        limit: Int = 200
    ) -> [ShellDebugLogRecord] {
        let trimmed = (keyword?.trimmingCharacters(in: .whitespacesAndNewlines)).orEmpty.lowercased()
        let filtered = records.filter { record in
            guard record.level >= minLevel else { return false }
            if trimmed.isEmpty { return true }
            return record.message.lowercased().contains(trimmed)
                || record.category.lowercased().contains(trimmed)
                || record.levelTag.lowercased().contains(trimmed)
        }
        return Array(filtered.prefix(max(1, limit)))
    }

    public func clear() {
        records.removeAll()
    }

    public func exportText(minLevel: ShellLogLevel = .debug, keyword: String? = nil) -> String {
        let items = query(minLevel: minLevel, keyword: keyword)
        guard !items.isEmpty else { return "暂无匹配日志" }
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return items.map { item in
            "[\(formatter.string(from: item.timestamp))] [\(item.levelTag)] [\(item.category)] \(item.message)"
        }.joined(separator: "\n")
    }
}
#endif
