import CoreShell
import Foundation
#if canImport(SensorsAnalyticsSDK)
import SensorsAnalyticsSDK
#endif

/// 神策数据官方 SPM Adapter（锁定 `sa-sdk-ios-spm` 5.0.12）：
/// - 严格遵循两阶段隐私合规：`init` 仅保存配置，直到 `ShellServices.shared.activateAfterPrivacyAgreed()` 才调用 `SensorsAnalyticsSDK.start`
@MainActor
public final class SensorsAnalyticsAdapter: ShellAnalyticsProvider {
    public let identifier: String
    public let serverURL: String
    public let enableLog: Bool
    public let enableAutoTrack: Bool

    public init(
        identifier: String = "coreshell.adapter.sensors",
        serverURL: String,
        enableLog: Bool = false,
        enableAutoTrack: Bool = false
    ) {
        self.identifier = identifier
        self.serverURL = serverURL
        self.enableLog = enableLog
        self.enableAutoTrack = enableAutoTrack
    }

    public func activate(config: ShellConfig) {
        #if canImport(SensorsAnalyticsSDK)
        let options = SAConfigOptions(serverURL: serverURL, launchOptions: nil)
        options.enableLog = enableLog || (config.environment != .production)
        if enableAutoTrack {
            options.autoTrackEventType = [.eventTypeAppStart, .eventTypeAppEnd, .eventTypeAppViewScreen]
        }
        SensorsAnalyticsSDK.start(configOptions: options)
        #else
        Shell.log.warning("SensorsAnalyticsSDK module not linked; adapter running in no-op mode.", category: "Services")
        #endif
    }

    public func track(event: String, properties: [String: any Sendable]) {
        #if canImport(SensorsAnalyticsSDK)
        SensorsAnalyticsSDK.sharedInstance()?.track(event, withProperties: properties)
        #endif
    }

    public func trackPageView(pageName: String, properties: [String: any Sendable]) {
        #if canImport(SensorsAnalyticsSDK)
        var merged: [String: Any] = properties
        merged["$screen_name"] = pageName
        SensorsAnalyticsSDK.sharedInstance()?.track("$AppViewScreen", withProperties: merged)
        #endif
    }

    public func identify(userId: String?, traits: [String: any Sendable]) {
        #if canImport(SensorsAnalyticsSDK)
        if let userId, !userId.isEmpty {
            SensorsAnalyticsSDK.sharedInstance()?.login(userId)
            if !traits.isEmpty {
                SensorsAnalyticsSDK.sharedInstance()?.set(traits)
            }
        } else {
            SensorsAnalyticsSDK.sharedInstance()?.logout()
        }
        #endif
    }

    public func recordError(_ error: Error, context: [String: String]) {
        #if canImport(SensorsAnalyticsSDK)
        var props: [String: Any] = context
        props["error_description"] = error.localizedDescription
        SensorsAnalyticsSDK.sharedInstance()?.track("coreshell_non_fatal_error", withProperties: props)
        #endif
    }
}
