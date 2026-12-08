import Foundation

/// 崩溃与异常上下文面包屑
public struct ShellCrashBreadcrumb: Codable, Equatable, Sendable {
    public let timestamp: Date
    public let category: String
    public let message: String
    public let metadata: [String: String]

    public init(
        timestamp: Date = Date(),
        category: String,
        message: String,
        metadata: [String: String] = [:]
    ) {
        self.timestamp = timestamp
        self.category = category
        self.message = message
        self.metadata = metadata
    }
}

/// 崩溃监控三方适配器协议（按需在 Adapters/ 中对接 Sentry / Crashlytics / Bugly）
@MainActor
public protocol ShellCrashProvider: ShellServicePlugin {
    func setUserID(_ userID: String?)
    func setCustomTag(_ value: String, forKey key: String)
    func addBreadcrumb(_ breadcrumb: ShellCrashBreadcrumb)
    func recordNonFatalError(_ error: Error, context: [String: String])
}

/// 崩溃监控与面包屑统一门面（受 ShellServices 隐私合规门禁保护）
@MainActor
public enum ShellCrash {
    private static var breadcrumbs: [ShellCrashBreadcrumb] = []
    private static let maxBreadcrumbs = 100

    public static func register(_ provider: any ShellCrashProvider, in services: ShellServices = .shared) {
        services.crashProviders.removeAll { $0.identifier == provider.identifier }
        services.crashProviders.append(provider)
        services.register(plugin: provider)
    }

    public static func setUserID(_ userID: String?, in services: ShellServices = .shared) {
        guard services.isPrivacyAgreed else { return }
        for provider in services.crashProviders where services.isPluginActivated(provider) {
            provider.setUserID(userID)
        }
    }

    public static func setCustomTag(_ value: String, forKey key: String, in services: ShellServices = .shared) {
        guard services.isPrivacyAgreed else { return }
        for provider in services.crashProviders where services.isPluginActivated(provider) {
            provider.setCustomTag(value, forKey: key)
        }
    }

    public static func addBreadcrumb(
        category: String,
        message: String,
        metadata: [String: String] = [:],
        in services: ShellServices = .shared
    ) {
        let crumb = ShellCrashBreadcrumb(category: category, message: message, metadata: metadata)
        breadcrumbs.append(crumb)
        if breadcrumbs.count > maxBreadcrumbs {
            breadcrumbs.removeFirst(breadcrumbs.count - maxBreadcrumbs)
        }
        guard services.isPrivacyAgreed else { return }
        for provider in services.crashProviders where services.isPluginActivated(provider) {
            provider.addBreadcrumb(crumb)
        }
    }

    public static func recordNonFatalError(
        _ error: Error,
        context: [String: String] = [:],
        in services: ShellServices = .shared
    ) {
        Shell.log.error("Non-fatal error: \(error.localizedDescription)", category: "Crash")
        guard services.isPrivacyAgreed else { return }
        for provider in services.crashProviders where services.isPluginActivated(provider) {
            provider.recordNonFatalError(error, context: context)
        }
    }

    public static func recentBreadcrumbs() -> [ShellCrashBreadcrumb] {
        breadcrumbs
    }

    public static func clearBreadcrumbs() {
        breadcrumbs.removeAll()
    }
}
