import Foundation

public extension Optional where Wrapped == Any {
    /// 安全提取任意可选值为非空字符串（兼容 String / NSNumber / CustomStringConvertible，自动过滤纯空白）
    var stringValue: String? {
        switch self {
        case let str as String:
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        case let num as NSNumber:
            return num.stringValue
        case let convertible as CustomStringConvertible:
            let desc = convertible.description.trimmingCharacters(in: .whitespacesAndNewlines)
            return desc.isEmpty ? nil : desc
        default:
            return nil
        }
    }

    func stringValue(default fallback: String) -> String {
        stringValue.or(fallback)
    }
}

public struct ShellBundleProxy: Sendable {
    private let bundle: Bundle

    internal init(bundle: Bundle) {
        self.bundle = bundle
    }

    public func string(forInfoKey key: String, default fallback: String = "") -> String {
        bundle.object(forInfoDictionaryKey: key).stringValue(default: fallback)
    }

    public func shortVersion(default fallback: String = "1.0.0") -> String {
        string(forInfoKey: "CFBundleShortVersionString", default: fallback)
    }

    public func buildVersion(default fallback: String = "1") -> String {
        string(forInfoKey: "CFBundleVersion", default: fallback)
    }

    public func displayName(default fallback: String = "") -> String {
        let fallbackName = string(forInfoKey: "CFBundleName", default: fallback)
        return string(forInfoKey: "CFBundleDisplayName", default: fallbackName)
    }
}

public extension Bundle {
    /// 统一获取 CoreShell 资源 Bundle（自动兼容 SPM `Bundle.module` 与二进制 `CoreShell.xcframework`）
    static var coreShell: Bundle {
        #if SWIFT_PACKAGE
        return Bundle.module
        #else
        return Bundle(for: ShellRuntime.self)
        #endif
    }

    var shell: ShellBundleProxy {
        ShellBundleProxy(bundle: self)
    }
}
