import CoreShell
import UIKit

@main
final class ZhuiShuAppDelegate: ShellAppDelegate {
    override func configureShell() -> ShellConfig {
        let env: ShellEnvironment
        #if DEBUG
        env = .dev
        #else
        env = .production
        #endif
        return ShellConfig(
            appName: ZhuiShuConstants.App.name,
            environment: env,
            baseURL: ZhuiShuConstants.App.apiBaseURL,
            theme: .brand(primary: ZhuiShuPalette.brandRed),
            logLevel: env == .production ? .info : .debug,
            responseDecoder: RawJSONDecoder(),
            privacyConsentRequired: false
        )
    }

    override func registerModules(in registry: ShellModuleRegistry) {
        ZSSDKBootstrap.registerAllAdapters()
        registry.register(ZhuiShuModule())
    }

    override func rootViewController() -> UIViewController {
        ZhuiShuTabBarController()
    }
}

struct ZhuiShuModule: ShellModule {
    func registerServices(in container: ShellContainer) {
        container.register(ZSShelfRepository.self, scope: .singleton) { ZSShelfRepository.shared }
    }

    func launchTasks() -> [any ShellLaunchTask] {
        [ZhuiShuCheckInLaunchTask()]
    }

    @MainActor
    func registerRoutes(to router: any ShellRouterProtocol) {
        router.register(pattern: ZhuiShuConstants.Routes.search) { _ in
            ZSSearchViewController()
        }
        router.register(pattern: ZhuiShuConstants.Routes.sources) { _ in
            ZSSourcesViewController()
        }
    }
}

struct ZhuiShuCheckInLaunchTask: ShellLaunchTask {
    static let identifier = ZhuiShuConstants.App.dailyCheckInTaskID
    let phase: ShellLaunchPhase = .preConsentDeferred
    let priority: Int = 100

    func execute(context: ShellLaunchContext) async throws {
        await MainActor.run {
            ZSSDKBootstrap.activateAfterPrivacyAgreed(config: context.config)
        }
        let checkedIn = ZSShelfRepository.shared.performDailyCheckInIfNeeded()
        await MainActor.run {
            ShellAnalytics.track("daily_checkin", properties: ["checked_in": checkedIn])
        }
        Shell.log.info(
            checkedIn ? "追书神器启动完成，今日自动签到成功" : "追书神器启动完成，今日已签到",
            category: ZhuiShuConstants.App.logCategory
        )

        #if DEBUG
        await MainActor.run {
            let baseURL = ZhuiShuConstants.App.apiBaseURL
            let selector = ShellNodeSelector(nodes: [
                ShellEndpointNode(id: ZhuiShuConstants.App.nodeMainID, baseURL: baseURL, healthPath: ZhuiShuConstants.App.healthPath),
                ShellEndpointNode(id: ZhuiShuConstants.App.nodeBackupID, baseURL: ZhuiShuConstants.App.backupBaseURL, healthPath: ZhuiShuConstants.App.healthPath)
            ])
            ShellDebugHub.shared.configure(nodeSelector: selector, fallbackBaseURL: baseURL)
            ShellDebugHub.shared.registerAction(
                id: ZhuiShuConstants.App.debugSeedActionID,
                title: "重置示例书架",
                subtitle: "恢复全部精选示例书目"
            ) {
                for book in ZSCatalogSeedService.defaultBooks() {
                    ZSShelfRepository.shared.addToShelf(book)
                }
                Shell.hud.toast("已导入精选示例书目", style: .success)
            }
        }
        #endif
    }
}

/// 追书神器 5 Tab 主框架（书架 / 书城 / 社区 / 发现 / 我的）
@MainActor
public final class ZhuiShuTabBarController: UITabBarController {
    public override func viewDidLoad() {
        super.viewDidLoad()
        setupTabs()
        tabBar.tintColor = ZhuiShuPalette.brandRed
        tabBar.unselectedItemTintColor = ZhuiShuPalette.tabInactive
    }

    private func setupTabs() {
        let shelfNav = UINavigationController(rootViewController: ZSBookshelfViewController())
        shelfNav.tabBarItem = UITabBarItem(title: "书架", image: UIImage(systemName: ZhuiShuConstants.Icons.shelf), selectedImage: UIImage(systemName: ZhuiShuConstants.Icons.shelfSelected))

        let storeNav = UINavigationController(rootViewController: ZSBookStoreViewController())
        storeNav.tabBarItem = UITabBarItem(title: "书城", image: UIImage(systemName: ZhuiShuConstants.Icons.store), selectedImage: UIImage(systemName: ZhuiShuConstants.Icons.storeSelected))

        let communityNav = UINavigationController(rootViewController: ZSCommunityViewController())
        communityNav.tabBarItem = UITabBarItem(title: "社区", image: UIImage(systemName: ZhuiShuConstants.Icons.community), selectedImage: UIImage(systemName: ZhuiShuConstants.Icons.communitySelected))

        let discoverNav = UINavigationController(rootViewController: ZSDiscoverViewController())
        discoverNav.tabBarItem = UITabBarItem(title: "发现", image: UIImage(systemName: ZhuiShuConstants.Icons.discover), selectedImage: UIImage(systemName: ZhuiShuConstants.Icons.discoverSelected))

        let mineNav = UINavigationController(rootViewController: ZSMineViewController())
        mineNav.tabBarItem = UITabBarItem(title: "我的", image: UIImage(systemName: ZhuiShuConstants.Icons.mine), selectedImage: UIImage(systemName: ZhuiShuConstants.Icons.mineSelected))

        viewControllers = [shelfNav, storeNav, communityNav, discoverNav, mineNav]
    }
}
