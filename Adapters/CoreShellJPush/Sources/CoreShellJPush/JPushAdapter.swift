import CoreShell
import Foundation
#if canImport(JPush)
import JPush
#endif

/// 极光推送官方 SPM Adapter（锁定 `jcore-sdk` 5.6.0 + `jpush-sdk` 6.3.0）：
/// - 仅在隐私同意后通过 `activate(config:)` 调用 `JPUSHService.setup`，并自动接收 `ShellAppDelegate` 转发的 APNs DeviceToken
@MainActor
public final class JPushAdapter: ShellPushProvider {
    public let identifier: String
    public let appKey: String
    public let channel: String
    private var aliasSequence: Int = 1

    public init(
        identifier: String = "coreshell.adapter.jpush",
        appKey: String,
        channel: String = "App Store"
    ) {
        self.identifier = identifier
        self.appKey = appKey
        self.channel = channel
    }

    public func activate(config: ShellConfig) {
        #if canImport(JPush)
        let isProduction = (config.environment == .production)
        if !isProduction {
            JPUSHService.setDebugMode()
        }
        JPUSHService.setup(
            withOption: nil,
            appKey: appKey,
            channel: channel,
            apsForProduction: isProduction
        )
        #else
        Shell.log.warning("JPush module not linked; adapter running in no-op mode.", category: "Services")
        #endif
    }

    public func didRegisterRemoteNotifications(deviceToken: Data) {
        #if canImport(JPush)
        JPUSHService.registerDeviceToken(deviceToken)
        #endif
    }

    public func bindAlias(_ alias: String) {
        #if canImport(JPush)
        aliasSequence &+= 1
        JPUSHService.setAlias(alias, completion: nil, seq: aliasSequence)
        #endif
    }

    public func unbindAlias() {
        #if canImport(JPush)
        aliasSequence &+= 1
        JPUSHService.deleteAlias(nil, seq: aliasSequence)
        #endif
    }

    public func setTags(_ tags: Set<String>) {
        #if canImport(JPush)
        aliasSequence &+= 1
        JPUSHService.setTags(tags, completion: nil, seq: aliasSequence)
        #endif
    }
}
