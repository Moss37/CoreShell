import Foundation
import UIKit

/// CoreShell 四级生命周期作用域契约
/// - `app`: 全局基础配置、公共缓存、公共服务（随进程存活）
/// - `session`: Token、用户缓存、用户数据仓库、会话内请求（随登录/注销重置）
/// - `scene`: 窗口、导航栈、HUD、待处理深链（随多窗口 Scene 隔离）
/// - `page`: 单页数据加载任务、分页状态、页面订阅（随 ViewController 销毁释放）
public enum ShellScope: String, CaseIterable, Sendable {
    case app
    case session
    case scene
    case page
}

/// Scene 级 UI 上下文（支持多窗口显式指定承载窗口与导航栈，单窗口场景可由框架自动回退到 KeyWindow）
@MainActor
public final class ShellSceneContext {
    public weak var window: UIWindow?
    public weak var rootNavigationController: UINavigationController?
    public let hud: any ShellHUDProtocol

    public init(
        window: UIWindow? = nil,
        rootNavigationController: UINavigationController? = nil,
        hud: any ShellHUDProtocol = DefaultShellHUD()
    ) {
        self.window = window
        self.rootNavigationController = rootNavigationController
        self.hud = hud
    }
}

/// 可实例化的 CoreShell 运行时环境容器（作为网络客户端、缓存目录、会话、时钟与文件传输服务的统一依赖入口，支持多环境、多账号与测试隔离）
public final class ShellRuntime: @unchecked Sendable {
    private let lock = NSLock()

    private var _config: ShellConfig?
    private var _container: ShellContainer
    private var _logger: DefaultShellLogger
    private var _clock: any ShellClock
    private var _cacheDirectoryURL: URL
    private var _kvStorage: any ShellKVStorage
    private var _keychain: any ShellKeychainStorage
    private var _cache: ShellDiskCache
    private var _session: ShellSession
    private var _router: any ShellRouterProtocol
    private var _hud: any ShellHUDProtocol
    private var _events: ShellEventBus
    private var _reachability: ShellReachability
    private var _network: any ShellNetworkClient
    private var _images: ShellImagePipeline
    private var _hasCustomImages: Bool
    private var _transfers: any ShellTransferService
    private var _hasCustomTransfers: Bool
    private var _services: ShellServices
    private var _launchScheduler: ShellLaunchScheduler
    private var _featureFlags: ShellFeatureFlagService
    private var _tenants: ShellTenantManager
    private var _localization: ShellLocalizationManager
    private var _deferredDeepLink: ShellDeferredDeepLinkManager
    private var _offlineQueue: ShellOfflineQueue
    private var _foomDetector: ShellFOOMDetector

    public init(
        config: ShellConfig? = nil,
        container: ShellContainer = ShellContainer(),
        logger: DefaultShellLogger = DefaultShellLogger(),
        clock: any ShellClock = SystemShellClock(),
        cacheDirectoryURL: URL? = nil,
        kvStorage: any ShellKVStorage = UserDefaultsKVStorage(),
        keychain: any ShellKeychainStorage = SystemKeychainStorage(),
        cache: ShellDiskCache? = nil,
        session: ShellSession = .shared,
        router: any ShellRouterProtocol = DefaultShellRouter(),
        hud: any ShellHUDProtocol = DefaultShellHUD(),
        events: ShellEventBus = ShellEventBus(),
        reachability: ShellReachability = ShellReachability(),
        network: (any ShellNetworkClient)? = nil,
        images: ShellImagePipeline? = nil,
        transfers: (any ShellTransferService)? = nil,
        services: ShellServices? = nil
    ) {
        if let config {
            logger.minLevel = config.logLevel
        }
        let defaultCachesRoot = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let resolvedRoot = cacheDirectoryURL.or(defaultCachesRoot)
        let resolvedCache = cache.or(
            ShellDiskCache(
                directoryName: "CoreShellCache",
                baseDirectory: resolvedRoot,
                clock: clock
            )
        )
        let resolvedNetwork: any ShellNetworkClient = network.or(
            DefaultShellNetworkClient(
                baseURL: (config?.baseURL).or(URL(string: "https://localhost")!),
                responseDecoder: (config?.responseDecoder).or(StandardEnvelopeDecoder()),
                logger: logger
            )
        )
        let resolvedImages = images.or(ShellImagePipeline(diskCache: resolvedCache))
        let resolvedTransfers: any ShellTransferService = transfers.or(
            Self.makeDefaultTransferService(
                network: resolvedNetwork,
                cacheDirectoryURL: resolvedRoot,
                session: session,
                clock: clock,
                logger: logger
            )
        )

        self._config = config
        self._container = container
        self._logger = logger
        self._clock = clock
        self._cacheDirectoryURL = resolvedRoot
        self._kvStorage = kvStorage
        self._keychain = keychain
        self._cache = resolvedCache
        self._session = session
        self._router = router
        self._hud = hud
        self._events = events
        self._reachability = reachability
        self._network = resolvedNetwork
        self._images = resolvedImages
        self._hasCustomImages = (images != nil)
        self._transfers = resolvedTransfers
        self._hasCustomTransfers = (transfers != nil)
        self._services = services ?? ShellServices(configProvider: { nil })
        self._launchScheduler = ShellLaunchScheduler(kvStorage: kvStorage, logger: logger, clock: clock)
        self._featureFlags = ShellFeatureFlagService(storage: kvStorage)
        self._tenants = ShellTenantManager(storage: kvStorage, baseDirectory: resolvedRoot, eventBus: events)
        self._localization = ShellLocalizationManager(storage: kvStorage, eventBus: events)
        self._deferredDeepLink = ShellDeferredDeepLinkManager(storage: kvStorage, clock: clock)
        self._offlineQueue = ShellOfflineQueue(storage: kvStorage)
        self._foomDetector = ShellFOOMDetector(storage: kvStorage, clock: clock)

        if services == nil {
            self._services = ShellServices(configProvider: { [weak self] in self?.config })
        }
    }

    public var config: ShellConfig? { lock.withLock { _config } }
    public var container: ShellContainer { lock.withLock { _container } }
    public var log: DefaultShellLogger { lock.withLock { _logger } }
    public var clock: any ShellClock { lock.withLock { _clock } }
    public var cacheDirectoryURL: URL { lock.withLock { _cacheDirectoryURL } }
    public var kvStorage: any ShellKVStorage { lock.withLock { _kvStorage } }
    public var keychain: any ShellKeychainStorage { lock.withLock { _keychain } }
    public var cache: ShellDiskCache { lock.withLock { _cache } }
    public var session: ShellSession { lock.withLock { _session } }
    public var router: any ShellRouterProtocol { lock.withLock { _router } }
    public var hud: any ShellHUDProtocol { lock.withLock { _hud } }
    public var events: ShellEventBus { lock.withLock { _events } }
    public var reachability: ShellReachability { lock.withLock { _reachability } }
    public var network: any ShellNetworkClient { lock.withLock { _network } }
    public var images: ShellImagePipeline { lock.withLock { _images } }
    public var transfers: any ShellTransferService { lock.withLock { _transfers } }
    public var services: ShellServices { lock.withLock { _services } }
    public var launchScheduler: ShellLaunchScheduler { lock.withLock { _launchScheduler } }
    public var featureFlags: ShellFeatureFlagService { lock.withLock { _featureFlags } }
    public var tenants: ShellTenantManager { lock.withLock { _tenants } }
    public var localization: ShellLocalizationManager { lock.withLock { _localization } }
    public var deferredDeepLink: ShellDeferredDeepLinkManager { lock.withLock { _deferredDeepLink } }
    public var offlineQueue: ShellOfflineQueue { lock.withLock { _offlineQueue } }
    public var foomDetector: ShellFOOMDetector { lock.withLock { _foomDetector } }

    @MainActor
    public func bootstrap(with config: ShellConfig) {
        lock.withLock {
            _config = config
            _logger.minLevel = config.logLevel
            let freshNetwork = DefaultShellNetworkClient(
                baseURL: config.baseURL,
                responseDecoder: config.responseDecoder,
                logger: _logger
            )
            _network = freshNetwork
            if !_hasCustomTransfers {
                _transfers = Self.makeDefaultTransferService(
                    network: freshNetwork,
                    cacheDirectoryURL: _cacheDirectoryURL,
                    session: _session,
                    clock: _clock,
                    logger: _logger
                )
            }
            _launchScheduler = ShellLaunchScheduler(kvStorage: _kvStorage, logger: _logger, clock: _clock)
        }
        ShellThemeManager.shared.apply(config.theme)
        ShellDebugPanel.shared.configure(for: config.environment)
    }

    public func override(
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
        lock.withLock {
            if let clock {
                _clock = clock
            }
            if let session {
                _session = session
            }
            if let network {
                _network = network
            }
            if let router { _router = router }
            if let hud { _hud = hud }
            if let kvStorage {
                _kvStorage = kvStorage
            }
            if kvStorage != nil || clock != nil {
                _launchScheduler = ShellLaunchScheduler(kvStorage: _kvStorage, logger: _logger, clock: _clock)
            }
            if let keychain { _keychain = keychain }
            if let cache {
                _cache = cache
                if images == nil, !_hasCustomImages {
                    _images = ShellImagePipeline(diskCache: cache)
                }
            }
            if let images {
                _images = images
                _hasCustomImages = true
            }
            if let services {
                _services = services
            }
            if let transfers {
                _transfers = transfers
                _hasCustomTransfers = true
            } else if network != nil || clock != nil || session != nil {
                if !_hasCustomTransfers {
                    _transfers = Self.makeDefaultTransferService(
                        network: _network,
                        cacheDirectoryURL: _cacheDirectoryURL,
                        session: _session,
                        clock: _clock,
                        logger: _logger
                    )
                }
            }
        }
    }

    public func resetOverrides() {
        lock.withLock {
            let activeConfig = _config
            let freshLogger = DefaultShellLogger()
            if let activeConfig {
                freshLogger.minLevel = activeConfig.logLevel
            }
            let freshClock = SystemShellClock()
            let defaultCachesRoot = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            let freshKV = UserDefaultsKVStorage()
            let freshNetwork = DefaultShellNetworkClient(
                baseURL: (activeConfig?.baseURL).or(URL(string: "https://localhost")!),
                responseDecoder: (activeConfig?.responseDecoder).or(StandardEnvelopeDecoder()),
                logger: freshLogger
            )

            let freshCache = ShellDiskCache(baseDirectory: defaultCachesRoot, clock: freshClock)
            _container = ShellContainer()
            _logger = freshLogger
            _clock = freshClock
            _cacheDirectoryURL = defaultCachesRoot
            _kvStorage = freshKV
            _keychain = SystemKeychainStorage()
            _cache = freshCache
            _session = .shared
            _router = DefaultShellRouter()
            _hud = DefaultShellHUD()
            _events = ShellEventBus()
            _network = freshNetwork
            _images = ShellImagePipeline(diskCache: freshCache)
            _hasCustomImages = false
            _transfers = Self.makeDefaultTransferService(
                network: freshNetwork,
                cacheDirectoryURL: defaultCachesRoot,
                session: .shared,
                clock: freshClock,
                logger: freshLogger
            )
            _hasCustomTransfers = false
            _services = ShellServices(configProvider: { [weak self] in self?.config })
            _launchScheduler = ShellLaunchScheduler(kvStorage: freshKV, logger: freshLogger, clock: freshClock)
        }
    }

    private static func makeDefaultTransferService(
        network: any ShellNetworkClient,
        cacheDirectoryURL: URL,
        session: ShellSession,
        clock: any ShellClock,
        logger: DefaultShellLogger
    ) -> DefaultShellTransferService {
        let driver: any ShellTransferDriver
        if let defaultClient = network as? DefaultShellNetworkClient {
            driver = defaultClient.transferDriver
        } else {
            driver = URLSessionShellTransferDriver()
        }
        let stagingDir = cacheDirectoryURL.appendingPathComponent("CoreShellTransfersStaging", isDirectory: true)
        return DefaultShellTransferService(
            driver: driver,
            stagingDirectory: stagingDir,
            session: session,
            clock: clock,
            logger: logger
        )
    }
}
