import Foundation

// MARK: - Collection / Sequence / Array

public extension Collection {
    /// 安全下标访问，越界返回 nil 而不崩溃
    subscript(safe index: Index) -> Element? {
        indices.contains(index) ? self[index] : nil
    }

    /// 语义化非空判断
    var isNotEmpty: Bool {
        !isEmpty
    }
}

public extension Array {
    /// 按指定批大小切分为二维数组（常用于分页请求或批量入库）
    func chunked(into size: Int) -> [[Element]] {
        guard size > 0, !isEmpty else { return [] }
        return stride(from: 0, to: count, by: size).map { start in
            Array(self[start..<Swift.min(start + size, count)])
        }
    }
}

public extension Sequence where Element: Hashable {
    /// 保持原有顺序去重
    func uniqued() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}

public extension Sequence {
    /// 按指定属性键保持原有顺序去重
    func uniqued<Key: Hashable>(by keyExtractor: (Element) -> Key) -> [Element] {
        var seen = Set<Key>()
        return filter { seen.insert(keyExtractor($0)).inserted }
    }
}

// MARK: - Comparable & Numeric

public extension Comparable {
    /// 将数值钳制在指定闭区间内
    func clamped(to limits: ClosedRange<Self>) -> Self {
        Swift.min(Swift.max(self, limits.lowerBound), limits.upperBound)
    }
}

public extension Int64 {
    /// 字节数格式化为易读大小（如 "1.2 MB"）
    var shellFormattedByteSize: String {
        ByteCountFormatter.string(fromByteCount: self, countStyle: .file)
    }
}

public extension Int {
    /// 常见中文数量简写（如 12800 -> "1.3万"，150000000 -> "1.5亿"）
    var shellCompactChineseCount: String {
        let absVal = abs(self)
        let sign = self < 0 ? "-" : ""
        if absVal >= 100_000_000 {
            return String(format: "%@%.1f亿", sign, Double(absVal) / 100_000_000.0)
        }
        if absVal >= 10_000 {
            return String(format: "%@%.1f万", sign, Double(absVal) / 10_000.0)
        }
        return "\(self)"
    }
}

// MARK: - String (.shell 命名空间)

public struct ShellStringProxy: Sendable {
    private let value: String

    internal init(_ value: String) {
        self.value = value
    }

    /// 去除首尾空白与换行
    public var trimmed: String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 去除首尾空白后是否为空
    public var isBlank: Bool {
        trimmed.isEmpty
    }

    /// 去除首尾空白后若非空则返回自身，否则返回 nil
    public var nonEmpty: String? {
        let t = trimmed
        return t.isEmpty ? nil : t
    }

    /// URL Query 安全的百分号编码
    public var urlEncoded: String {
        value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed).or(value)
    }

    /// URL 百分号解码
    public var urlDecoded: String {
        value.removingPercentEncoding.or(value)
    }

    /// 转换为 URL（自动处理已 trim 的字符串）
    public var toURL: URL? {
        guard let clean = nonEmpty else { return nil }
        return URL(string: clean)
    }

    /// 手机号脱敏（13800138000 -> 138****8000）
    public var maskedPhone: String {
        let clean = trimmed
        guard clean.count >= 7 else { return clean }
        let prefix = clean.prefix(3)
        let suffix = clean.suffix(4)
        return "\(prefix)****\(suffix)"
    }

    /// 邮箱脱敏（alice@example.com -> a***@example.com）
    public var maskedEmail: String {
        let clean = trimmed
        guard let atIdx = clean.firstIndex(of: "@") else { return clean }
        let name = clean[..<atIdx]
        let domain = clean[atIdx...]
        guard let first = name.first else { return clean }
        return "\(first)***\(domain)"
    }

    /// 按最大字符数截断并附加省略符
    public func truncated(to maxLength: Int, trailing: String = "…") -> String {
        guard maxLength > 0, value.count > maxLength else { return value }
        return String(value.prefix(maxLength)) + trailing
    }

    /// 正则匹配判断
    public func matches(regex pattern: String) -> Bool {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return false }
        let range = NSRange(value.startIndex..., in: value)
        return regex.firstMatch(in: value, range: range) != nil
    }

    /// 正则替换
    public func replacing(regex pattern: String, with replacement: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return value }
        let range = NSRange(value.startIndex..., in: value)
        return regex.stringByReplacingMatches(in: value, range: range, withTemplate: replacement)
    }

    /// Base64 编码
    public var base64Encoded: String {
        Data(value.utf8).base64EncodedString()
    }

    /// Base64 解码为 UTF-8 字符串
    public var base64Decoded: String? {
        guard let data = Data(base64Encoded: value) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

public extension String {
    var shell: ShellStringProxy { ShellStringProxy(self) }
}

// MARK: - Data (.shell 命名空间)

public struct ShellDataProxy: Sendable {
    private let data: Data

    internal init(_ data: Data) {
        self.data = data
    }

    /// 转为小写十六进制字符串
    public var hexString: String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    /// 按 UTF-8 解码为字符串
    public var utf8String: String? {
        String(data: data, encoding: .utf8)
    }

    /// 将 JSON Data 格式化为带缩进的可读字符串
    public var prettyPrintedJSON: String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data),
              let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) else {
            return nil
        }
        return String(data: pretty, encoding: .utf8)
    }

    /// 快捷解码为 Decodable 模型
    public func decoded<T: Decodable>(_ type: T.Type, decoder: JSONDecoder = JSONDecoder()) throws -> T {
        try decoder.decode(type, from: data)
    }
}

public extension Data {
    var shell: ShellDataProxy { ShellDataProxy(self) }
}

// MARK: - Date (.shell 命名空间)

public struct ShellDateProxy: Sendable {
    private let date: Date

    internal init(_ date: Date) {
        self.date = date
    }

    /// 毫秒级 Unix 时间戳
    public var unixMilliseconds: Int64 {
        Int64((date.timeIntervalSince1970 * 1000.0).rounded())
    }

    /// 按指定格式转为字符串（默认 POSIX Locale 避免 12/24 小时制差异）
    public func formatted(
        _ format: String = "yyyy-MM-dd HH:mm:ss",
        localeIdentifier: String = ShellConstants.Storage.posixLocaleID
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: localeIdentifier)
        formatter.dateFormat = format
        return formatter.string(from: date)
    }

    /// 中文相对时间描述（刚刚 / X分钟前 / X小时前 / 昨天 / X天前 / yyyy-MM-dd）
    public func relativeTimeString(relativeTo now: Date = Date()) -> String {
        let delta = now.timeIntervalSince(date)
        if delta < 60 { return "刚刚" }
        if delta < 3600 { return "\(Int(delta / 60))分钟前" }
        if delta < 86400 { return "\(Int(delta / 3600))小时前" }
        let days = Int(delta / 86400)
        if days == 1 { return "昨天" }
        if days < 7 { return "\(days)天前" }
        return formatted(ShellConstants.Storage.logDayFormat)
    }

    public var isToday: Bool {
        Calendar.current.isDateInToday(date)
    }

    public var isYesterday: Bool {
        Calendar.current.isDateInYesterday(date)
    }

    public var startOfDay: Date {
        Calendar.current.startOfDay(for: date)
    }

    public var endOfDay: Date {
        let start = startOfDay
        return Calendar.current.date(byAdding: DateComponents(day: 1, second: -1), to: start).or(date)
    }
}

public extension Date {
    var shell: ShellDateProxy { ShellDateProxy(self) }
}

// MARK: - URL (.shell 命名空间)

public struct ShellURLProxy: Sendable {
    private let url: URL

    internal init(_ url: URL) {
        self.url = url
    }

    /// 解析 URL Query 参数为字典
    public var queryParameters: [String: String] {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = components.queryItems else {
            return [:]
        }
        var result: [String: String] = [:]
        for item in items {
            result[item.name] = item.value.orEmpty
        }
        return result
    }

    /// 合并并追加 Query 参数（同名参数自动覆盖，按 key 排序输出保证幂等）
    public func appendingQueryItems(_ params: [String: String]) -> URL {
        guard !params.isEmpty,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url
        }
        var merged = queryParameters
        for (key, value) in params {
            merged[key] = value
        }
        components.queryItems = merged.keys.sorted().map { URLQueryItem(name: $0, value: merged[$0]) }
        return components.url.or(url)
    }
}

public extension URL {
    var shell: ShellURLProxy { ShellURLProxy(self) }
}
