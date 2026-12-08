import Foundation
import UIKit

/// 可实例化的第三方能力服务总线（挂载于 `ShellRuntime.services`，支持两阶段隐私门禁、幂等激活与生命周期回调自动转发）
public final class ShellServices: @unchecked Sendable {
    /// 指向当前活跃 `Shell.runtime.services` 的便捷门面
    public static var shared: ShellServices { Shell.runtime.services }

    private let configProvider: @Sendable () -> ShellConfig?

    // 以下所有可变状态均严格仅在 @MainActor 上读写
    @MainActor private var plugins: [any ShellServicePlugin] = []
    @MainActor private var activatedPluginIDs: Set<ObjectIdentifier> = []
    @MainActor private var _isPrivacyAgreed = false
    @MainActor private var pendingDeviceToken: Data?

    @MainActor internal var payProviders: [ShellPayChannel: any ShellPayProvider] = [:]
    @MainActor internal var authProviders: [ShellAuthChannel: any ShellAuthProvider] = [:]
    @MainActor internal var analyticsProviders: [any ShellAnalyticsProvider] = []
    @MainActor internal var shareProviders: [any ShellShareProvider] = []
    @MainActor internal var pushProviders: [any ShellPushProvider] = []
    @MainActor internal var crashProviders: [any ShellCrashProvider] = []

    public init(configProvider: @escaping @Sendable () -> ShellConfig? = { Shell.config }) {
        self.configProvider = configProvider
    }

    @MainActor
    public var isPrivacyAgreed: Bool {
        _isPrivacyAgreed
    }

    @MainActor
    public var registeredPluginIdentifiers: [String] {
        plugins.map(\.identifier)
    }

    @MainActor
    public func isPluginActivated(_ plugin: any ShellServicePlugin) -> Bool {
        activatedPluginIDs.contains(ObjectIdentifier(plugin))
    }

    /// 注册任意遵循 `ShellServicePlugin` 的适配器（重复注册按 `identifier` 覆盖旧实例）
    @MainActor
    public func register(plugin: any ShellServicePlugin) {
        plugins.removeAll { existing in
            if existing.identifier == plugin.identifier {
                activatedPluginIDs.remove(ObjectIdentifier(existing))
                return true
            }
            return false
        }
        plugins.append(plugin)

        if _isPrivacyAgreed, let config = configProvider() {
            activatePluginIfNeeded(plugin, config: config)
        }
    }

    /// 用户点击同意《隐私政策》后调用，幂等激活所有已注册的三方 SDK，并补发隐私同意前暂存的 APNs DeviceToken
    @MainActor
    public func activateAfterPrivacyAgreed(config overrideConfig: ShellConfig? = nil) {
        guard let config = overrideConfig ?? configProvider() else {
            Shell.log.warning("activateAfterPrivacyAgreed() ignored because ShellConfig is unavailable.", category: "Services")
            return
        }
        _isPrivacyAgreed = true
        for plugin in plugins {
            activatePluginIfNeeded(plugin, config: config)
        }
    }

    /// 重置全部已注册插件与激活状态（常用于测试或运行时重置）
    @MainActor
    public func reset() {
        plugins.removeAll()
        activatedPluginIDs.removeAll()
        payProviders.removeAll()
        authProviders.removeAll()
        analyticsProviders.removeAll()
        shareProviders.removeAll()
        pushProviders.removeAll()
        crashProviders.removeAll()
        pendingDeviceToken = nil
        _isPrivacyAgreed = false
    }

    // MARK: - 供内部 ShellSceneDelegate / ShellAppDelegate 自动转发

    @MainActor
    @discardableResult
    public func dispatchOpenURL(_ url: URL) -> Bool {
        for plugin in plugins where plugin.handleOpenURL(url) {
            return true
        }
        return false
    }

    @MainActor
    @discardableResult
    public func dispatchUniversalLink(_ userActivity: NSUserActivity) -> Bool {
        for plugin in plugins where plugin.handleUniversalLink(userActivity) {
            return true
        }
        return false
    }

    @MainActor
    public func dispatchDeviceToken(_ token: Data) {
        pendingDeviceToken = token
        guard _isPrivacyAgreed else { return }
        for plugin in plugins where activatedPluginIDs.contains(ObjectIdentifier(plugin)) {
            plugin.didRegisterRemoteNotifications(deviceToken: token)
        }
    }

    @MainActor
    private func activatePluginIfNeeded(_ plugin: any ShellServicePlugin, config: ShellConfig) {
        let oid = ObjectIdentifier(plugin)
        guard activatedPluginIDs.insert(oid).inserted else { return }
        plugin.activate(config: config)
        if let pendingDeviceToken {
            plugin.didRegisterRemoteNotifications(deviceToken: pendingDeviceToken)
        }
    }
}
