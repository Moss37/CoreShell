import UIKit

public protocol ShellModule: Sendable {
    @MainActor func registerRoutes(to router: any ShellRouterProtocol)
    func launchTasks() -> [any ShellLaunchTask]
    func registerServices(in container: ShellContainer)
}

public extension ShellModule {
    @MainActor func registerRoutes(to router: any ShellRouterProtocol) {}
    func launchTasks() -> [any ShellLaunchTask] { [] }
    func registerServices(in container: ShellContainer) {}
}

public final class ShellModuleRegistry: @unchecked Sendable {
    private var modules: [any ShellModule] = []

    public init() {}

    public func register(_ module: any ShellModule) {
        modules.append(module)
    }

    internal var registeredModules: [any ShellModule] { modules }
}

/// 启动屏障状态机：保证关键启动阶段（preConsentCritical）完成后才挂载业务根页面
public enum ShellLaunchState: Equatable, Sendable {
    case idle
    case runningCritical
    case ready
    case failed(String)
}

/// 业务 App 唯一需要继承的入口代理基类（内置首屏关键任务屏障、失败重试与零 SceneDelegate 样板）
@MainActor
open class ShellAppDelegate: UIResponder, UIApplicationDelegate {
    private var currentConfig: ShellConfig?
    private var currentContext: ShellLaunchContext?
    private var pendingLaunchURLs: [URL] = []
    private var launchAttempt: Task<Void, Never>?
    private var attachedWindows: [WeakWindowBox] = []
    public private(set) var launchState: ShellLaunchState = .idle
    internal static weak var activeAppDelegate: ShellAppDelegate?

    private final class WeakWindowBox {
        weak var window: UIWindow?
        var hasInstalledBusinessRoot = false
        var pendingURLs: [URL] = []
        init(_ window: UIWindow) { self.window = window }
    }

    open func configureShell() -> ShellConfig {
        fatalError("Subclasses of ShellAppDelegate must override configureShell()")
    }

    open func registerModules(in registry: ShellModuleRegistry) {}

    open func rootViewController() -> UIViewController {
        ShellNavigationController(rootViewController: ShellViewController())
    }

    /// 关键启动任务（preConsentCritical）执行期间展示的占位页（子类可覆写为自定义品牌启动页）
    open func launchPlaceholderViewController() -> UIViewController {
        let vc = ShellViewController()
        vc.showState(.loading(message: "正在初始化..."))
        return vc
    }

    /// 关键启动任务失败时展示的阻断重试页（子类可覆写自定义降级或重试 UI）
    open func launchFailureViewController(error: Error, retry: @escaping @MainActor () -> Void) -> UIViewController {
        let vc = ShellViewController()
        vc.showState(.error(ShellError.from(error), retry: retry))
        return vc
    }

    open func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        ShellAppDelegate.activeAppDelegate = self

        let config = configureShell()
        self.currentConfig = config
        Shell.bootstrap(with: config)

        let registry = ShellModuleRegistry()
        registerModules(in: registry)

        let scheduler = Shell.launchScheduler
        let router = Shell.router
        let container = Shell.container

        for module in registry.registeredModules {
            module.registerServices(in: container)
            module.registerRoutes(to: router)
        }

        let allTasks = registry.registeredModules.flatMap { $0.launchTasks() }
        let launchContext = ShellLaunchContext(config: config, container: container)
        self.currentContext = launchContext

        var seenTaskIDs = Set<String>()
        var hasDuplicateTaskIDs = false
        for task in allTasks {
            let id = type(of: task).identifier
            if !seenTaskIDs.insert(id).inserted {
                hasDuplicateTaskIDs = true
            }
        }

        let hasCriticalTasks = allTasks.contains { $0.phase == .preConsentCritical }
        if !hasCriticalTasks && !hasDuplicateTaskIDs {
            launchState = .ready
        } else {
            launchState = .runningCritical
        }

        launchAttempt = Task { @MainActor [weak self] in
            for task in allTasks {
                _ = await scheduler.register(task)
            }
            await self?.runLaunchPhases()
            self?.launchAttempt = nil
        }

        return true
    }

    /// 执行关键阶段屏障；关键阶段成功后再幂等挂载业务根页面并推进后续阶段，失败则按窗口分别展示重试阻断页
    @MainActor
    public func executeLaunchPipeline() async {
        if let launchAttempt {
            await launchAttempt.value
            return
        }
        guard case .failed = launchState else { return }
        let retry = Task { @MainActor in
            await runLaunchPhases()
            launchAttempt = nil
        }
        launchAttempt = retry
        await retry.value
    }

    private func runLaunchPhases() async {
        guard let config = currentConfig, let launchContext = currentContext else { return }
        let scheduler = Shell.launchScheduler

        if launchState != .ready {
            launchState = .runningCritical
            updateAttachedWindows { [weak self] in
                (self?.launchPlaceholderViewController()).or(ShellViewController())
            }
        }

        do {
            try await scheduler.run(phase: .preConsentCritical, context: launchContext)
            launchState = .ready
            installRootOnAttachedWindowsIfNeeded()
            flushPendingLaunchURLs()
        } catch {
            launchState = .failed(error.localizedDescription)
            Shell.log.error("Critical launch barrier failed: \(error.localizedDescription)", category: "Runtime")
            updateAttachedWindows { [weak self] in
                guard let self else { return ShellViewController() }
                return self.launchFailureViewController(error: error) { [weak self] in
                    Task { @MainActor [weak self] in
                        await self?.executeLaunchPipeline()
                    }
                }
            }
            return
        }

        do {
            try await scheduler.run(phase: .preConsentDeferred, context: launchContext)
            let hasConsent = await scheduler.hasPrivacyConsent()
            if !config.privacyConsentRequired || hasConsent {
                Shell.services.activateAfterPrivacyAgreed(config: config)
                try await scheduler.run(phase: .postConsent, context: launchContext)
            }
        } catch {
            Shell.log.error("Deferred/postConsent launch phase failed: \(error.localizedDescription)", category: "Runtime")
        }
    }

    /// 统一深链入口（覆盖 willConnectTo / openURLContexts / continue userActivity）：未就绪时统一入队，就绪且根页面已挂载后才消费
    @MainActor
    public func handleIncomingURL(_ url: URL) {
        if launchState == .ready && attachedWindows.contains(where: { $0.window != nil && $0.hasInstalledBusinessRoot }) {
            Shell.router.open(url: url, style: .push)
        } else {
            pendingLaunchURLs.append(url)
        }
    }

    public func handleIncomingURL(_ url: URL, in window: UIWindow) {
        guard let box = attachedWindows.first(where: { $0.window === window }) else { return }
        box.pendingURLs.append(url)
        flushURLs(for: box)
    }

    private func flushURLs(for box: WeakWindowBox) {
        guard launchState == .ready, box.hasInstalledBusinessRoot, let window = box.window else { return }
        let urls = box.pendingURLs
        box.pendingURLs.removeAll()
        for url in urls {
            Shell.router.open(url: url, style: .push, in: window)
        }
    }

    internal func attachWindow(_ window: UIWindow, initialURL: URL?) {
        attachedWindows.removeAll { $0.window == nil }
        let box = WeakWindowBox(window)
        attachedWindows.append(box)
        if let initialURL {
            box.pendingURLs.append(initialURL)
        }

        switch launchState {
        case .ready:
            installRootIfNeeded(on: box)
            window.makeKeyAndVisible()
            flushPendingLaunchURLs()
        case .idle, .runningCritical:
            window.rootViewController = launchPlaceholderViewController()
            window.makeKeyAndVisible()
        case let .failed(msg):
            let err = NSError(domain: "CoreShell.Launch", code: -1, userInfo: [NSLocalizedDescriptionKey: msg])
            window.rootViewController = launchFailureViewController(error: err) { [weak self] in
                Task { @MainActor [weak self] in
                    await self?.executeLaunchPipeline()
                }
            }
            window.makeKeyAndVisible()
        }
    }

    private func installRootIfNeeded(on box: WeakWindowBox) {
        guard let window = box.window, !box.hasInstalledBusinessRoot else { return }
        box.hasInstalledBusinessRoot = true
        window.rootViewController = rootViewController()
    }

    private func installRootOnAttachedWindowsIfNeeded() {
        attachedWindows.removeAll { $0.window == nil }
        for box in attachedWindows {
            installRootIfNeeded(on: box)
        }
    }

    private func updateAttachedWindows(using factory: @MainActor () -> UIViewController) {
        attachedWindows.removeAll { $0.window == nil }
        for box in attachedWindows {
            box.hasInstalledBusinessRoot = false
            box.window?.rootViewController = factory()
        }
    }

    private func flushPendingLaunchURLs() {
        for box in attachedWindows { flushURLs(for: box) }
        guard launchState == .ready,
              attachedWindows.contains(where: { $0.window != nil && $0.hasInstalledBusinessRoot }),
              !pendingLaunchURLs.isEmpty else {
            return
        }
        let urls = pendingLaunchURLs
        pendingLaunchURLs.removeAll()
        for url in urls {
            Shell.router.open(url: url, style: .push)
        }
    }

    open func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        Shell.services.dispatchDeviceToken(deviceToken)
    }

    open func application(
        _ application: UIApplication,
        didFailToRegisterForRemoteNotificationsWithError error: Error
    ) {
        Shell.log.warning("APNs registration failed: \(error.localizedDescription)", category: "Services")
    }

    open func application(
        _ app: UIApplication,
        open url: URL,
        options: [UIApplication.OpenURLOptionsKey: Any] = [:]
    ) -> Bool {
        if Shell.services.dispatchOpenURL(url) {
            return true
        }
        handleIncomingURL(url)
        return true
    }

    open func application(
        _ application: UIApplication,
        continue userActivity: NSUserActivity,
        restorationHandler: @escaping ([any UIUserActivityRestoring]?) -> Void
    ) -> Bool {
        if Shell.services.dispatchUniversalLink(userActivity) {
            return true
        }
        if userActivity.activityType == NSUserActivityTypeBrowsingWeb, let url = userActivity.webpageURL {
            handleIncomingURL(url)
            return true
        }
        return false
    }

    open func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let config = UISceneConfiguration(name: "CoreShellDefaultScene", sessionRole: connectingSceneSession.role)
        config.delegateClass = ShellSceneDelegate.self
        return config
    }
}

/// 底座内部全自动托管的 UISceneDelegate，100% 合规且对业务透明
@MainActor
public final class ShellSceneDelegate: UIResponder, UIWindowSceneDelegate {
    public var window: UIWindow?

    public func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: windowScene)
        self.window = window

        let initialURL: URL?
        if let url = connectionOptions.urlContexts.first?.url {
            initialURL = Shell.services.dispatchOpenURL(url) ? nil : url
        } else if let activity = connectionOptions.userActivities.first {
            if Shell.services.dispatchUniversalLink(activity) {
                initialURL = nil
            } else if activity.activityType == NSUserActivityTypeBrowsingWeb {
                initialURL = activity.webpageURL
            } else {
                initialURL = nil
            }
        } else {
            initialURL = nil
        }

        if let appDelegate = ShellAppDelegate.activeAppDelegate {
            appDelegate.attachWindow(window, initialURL: initialURL)
        } else {
            window.rootViewController = ShellNavigationController(rootViewController: ShellViewController())
            window.makeKeyAndVisible()
            if let initialURL {
                Shell.router.open(url: initialURL, style: .push)
            }
        }
    }

    public func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        guard let url = URLContexts.first?.url else { return }
        if Shell.services.dispatchOpenURL(url) {
            return
        }
        if let appDelegate = ShellAppDelegate.activeAppDelegate {
            if let window { appDelegate.handleIncomingURL(url, in: window) }
        } else {
            Shell.router.open(url: url, style: .push)
        }
    }

    public func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
        if Shell.services.dispatchUniversalLink(userActivity) {
            return
        }
        guard userActivity.activityType == NSUserActivityTypeBrowsingWeb, let url = userActivity.webpageURL else { return }
        if let appDelegate = ShellAppDelegate.activeAppDelegate {
            if let window { appDelegate.handleIncomingURL(url, in: window) }
        } else {
            Shell.router.open(url: url, style: .push)
        }
    }
}
