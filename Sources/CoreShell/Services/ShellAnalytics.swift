import Foundation

/// 数据采集与异常监控提供者协议（支持多通道广播，如神策 + 友盟 + Bugly/自研日志并存）
@MainActor
public protocol ShellAnalyticsProvider: ShellServicePlugin {
    func track(event: String, properties: [String: any Sendable])
    func trackPageView(pageName: String, properties: [String: any Sendable])
    func identify(userId: String?, traits: [String: any Sendable])
    func recordError(_ error: Error, context: [String: String])
}

public extension ShellAnalyticsProvider {
    func trackPageView(pageName: String, properties: [String: any Sendable]) {}
    func identify(userId: String?, traits: [String: any Sendable]) {}
    func recordError(_ error: Error, context: [String: String]) {}
}

/// 多通道广播埋点门面（隐私同意前严格不向三方采集器派发任何事件）
@MainActor
public enum ShellAnalytics {
    public static func register(_ provider: any ShellAnalyticsProvider, in services: ShellServices = .shared) {
        services.analyticsProviders.removeAll { $0.identifier == provider.identifier }
        services.analyticsProviders.append(provider)
        services.register(plugin: provider)
    }

    public static func track(
        _ event: String,
        properties: [String: any Sendable] = [:],
        in services: ShellServices = .shared
    ) {
        guard services.isPrivacyAgreed else { return }
        for provider in services.analyticsProviders where services.isPluginActivated(provider) {
            provider.track(event: event, properties: properties)
        }
    }

    public static func trackPage(
        _ pageName: String,
        properties: [String: any Sendable] = [:],
        in services: ShellServices = .shared
    ) {
        guard services.isPrivacyAgreed else { return }
        for provider in services.analyticsProviders where services.isPluginActivated(provider) {
            provider.trackPageView(pageName: pageName, properties: properties)
        }
    }

    public static func identify(
        userId: String?,
        traits: [String: any Sendable] = [:],
        in services: ShellServices = .shared
    ) {
        guard services.isPrivacyAgreed else { return }
        for provider in services.analyticsProviders where services.isPluginActivated(provider) {
            provider.identify(userId: userId, traits: traits)
        }
    }

    public static func recordError(
        _ error: Error,
        context: [String: String] = [:],
        in services: ShellServices = .shared
    ) {
        guard services.isPrivacyAgreed else { return }
        for provider in services.analyticsProviders where services.isPluginActivated(provider) {
            provider.recordError(error, context: context)
        }
    }
}
