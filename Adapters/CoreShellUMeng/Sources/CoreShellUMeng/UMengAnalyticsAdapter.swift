import CoreShell
import Foundation
#if canImport(UMCommon)
import UMCommon
#endif

/// 友盟官方 SPM Adapter（锁定 `umcommon-ios-spm` 7.7.0）：
/// - 仅在隐私同意后的 `activate(config:)` 中调用 `UMConfigure.initWithAppkey`
@MainActor
public final class UMengAnalyticsAdapter: ShellAnalyticsProvider {
    public let identifier: String
    public let appKey: String
    public let channel: String

    public init(
        identifier: String = "coreshell.adapter.umeng",
        appKey: String,
        channel: String = "App Store"
    ) {
        self.identifier = identifier
        self.appKey = appKey
        self.channel = channel
    }

    public func activate(config: ShellConfig) {
        #if canImport(UMCommon)
        UMConfigure.setLogEnabled(config.environment != .production)
        UMConfigure.initWithAppkey(appKey, channel: channel)
        #else
        Shell.log.warning("UMCommon module not linked; adapter running in no-op mode.", category: "Services")
        #endif
    }

    public func track(event: String, properties: [String: any Sendable]) {
        #if canImport(UMCommon)
        MobClick.event(event, attributes: properties)
        #endif
    }

    public func trackPageView(pageName: String, properties: [String: any Sendable]) {
        #if canImport(UMCommon)
        MobClick.beginLogPageView(pageName)
        #endif
    }

    public func identify(userId: String?, traits: [String: any Sendable]) {
        #if canImport(UMCommon)
        if let userId, !userId.isEmpty {
            MobClick.profileSignIn(withPUID: userId)
        } else {
            MobClick.profileSignOff()
        }
        #endif
    }

    public func recordError(_ error: Error, context: [String: String]) {
        #if canImport(UMCommon)
        var attrs: [String: Any] = context
        attrs["error_description"] = error.localizedDescription
        MobClick.event("coreshell_non_fatal_error", attributes: attrs)
        #endif
    }
}
