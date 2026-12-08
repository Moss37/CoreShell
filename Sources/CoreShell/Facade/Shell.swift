import Foundation

/// CoreShell 统一便捷门面（底层委托给可实例化的 `ShellRuntime`，业务既可直接使用 `Shell.xxx`，也可注入独立 `ShellRuntime` 实现多环境/测试隔离）
public enum Shell {
    private final class RuntimeBox: @unchecked Sendable {
        let lock = NSLock()
        var runtime = ShellRuntime()
    }

    private static let box = RuntimeBox()

    /// 当前活跃运行时实例（支持在测试或特殊宿主场景替换为独立 `ShellRuntime`）
    public static var runtime: ShellRuntime {
        get { box.lock.withLock { box.runtime } }
        set { box.lock.withLock { box.runtime = newValue } }
    }

    public static var container: ShellContainer { runtime.container }
    public static var log: DefaultShellLogger { runtime.log }
    public static var clock: any ShellClock { runtime.clock }
    public static var cacheDirectoryURL: URL { runtime.cacheDirectoryURL }
    public static var logStore: ShellPersistentLogStore { ShellPersistentLogStore.shared }
    public static var logUploader: ShellLogUploader { ShellLogUploader.shared }
    public static var kvStorage: any ShellKVStorage { runtime.kvStorage }
    public static var keychain: any ShellKeychainStorage { runtime.keychain }
    public static var cache: ShellDiskCache { runtime.cache }
    public static var router: any ShellRouterProtocol { runtime.router }
    public static var hud: any ShellHUDProtocol { runtime.hud }
    public static var events: ShellEventBus { runtime.events }
    public static var reachability: ShellReachability { runtime.reachability }
    public static var network: any ShellNetworkClient { runtime.network }
    public static var images: ShellImagePipeline { runtime.images }
    public static var transfers: any ShellTransferService { runtime.transfers }
    public static var services: ShellServices { runtime.services }
    public static var ping: any ShellPingService { ShellHTTPPingService() }
    public static var launchScheduler: ShellLaunchScheduler { runtime.launchScheduler }
    public static var session: ShellSession { runtime.session }
    public static var config: ShellConfig? { runtime.config }
    public static var featureFlags: ShellFeatureFlagService { runtime.featureFlags }
    public static var tenants: ShellTenantManager { runtime.tenants }
    public static var l10n: ShellLocalizationManager { runtime.localization }
    public static var deferredDeepLink: ShellDeferredDeepLinkManager { runtime.deferredDeepLink }
    public static var offlineQueue: ShellOfflineQueue { runtime.offlineQueue }
    public static var foomDetector: ShellFOOMDetector { runtime.foomDetector }
    public static var diagnostics: ShellMetricKitCollector { ShellMetricKitCollector.shared }
    @MainActor public static var security: ShellSecurityGuard { ShellSecurityGuard.shared }
    @MainActor public static var adaptiveRouter: ShellAdaptiveRouter { ShellAdaptiveRouter.shared }

    @MainActor
    internal static func bootstrap(with config: ShellConfig) {
        runtime.bootstrap(with: config)
    }

    /// 单元测试覆盖入口
    public static func override(
        network: (any ShellNetworkClient)? = nil,
        router: (any ShellRouterProtocol)? = nil,
        hud: (any ShellHUDProtocol)? = nil,
        kvStorage: (any ShellKVStorage)? = nil,
        keychain: (any ShellKeychainStorage)? = nil,
        cache: ShellDiskCache? = nil,
        clock: (any ShellClock)? = nil,
        session: ShellSession? = nil,
        images: ShellImagePipeline? = nil,
        transfers: (any ShellTransferService)? = nil,
        services: ShellServices? = nil
    ) {
        runtime.override(
            network: network,
            router: router,
            hud: hud,
            kvStorage: kvStorage,
            keychain: keychain,
            cache: cache,
            clock: clock,
            session: session,
            images: images,
            transfers: transfers,
            services: services
        )
    }

    /// 完整重置全部覆盖与共享状态
    public static func resetOverrides() {
        runtime.resetOverrides()
    }
}
