import CoreShell
import CoreShellConsumerKit
import UIKit

@main
final class ShowcaseAppDelegate: ShellAppDelegate {
    override func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        ShellNotificationHub.shared.installIfNeeded()
        #if DEBUG
        ShellDebugHub.shared.configure(
            nodeSelector: nil,
            fallbackBaseURL: URL(string: "https://api.coreshell.dev")!
        )
        #endif
        return super.application(application, didFinishLaunchingWithOptions: launchOptions)
    }

    override func configureShell() -> ShellConfig {
        ShellConfig(
            appName: "CoreShell Showcase",
            environment: .dev,
            baseURL: URL(string: "https://api.coreshell.dev")!,
            theme: .brand(primary: UIColor.systemIndigo),
            logLevel: .debug,
            privacyConsentRequired: true
        )
    }

    override func registerModules(in registry: ShellModuleRegistry) {
        registry.register(ShowcaseModule())
    }

    override func rootViewController() -> UIViewController {
        ShowcaseTabBarController()
    }
}

struct ShowcaseModule: ShellModule {
    func launchTasks() -> [any ShellLaunchTask] {
        [ShowcaseWarmupTask()]
    }

    @MainActor
    func registerRoutes(to router: any ShellRouterProtocol) {
        router.register(pattern: "/showcase/detail/:id") { ctx in
            let id = ctx.pathParameters["id"] ?? "unknown"
            return ShowcaseRouteDetailViewController(itemID: id)
        }
        router.register(pattern: "/showcase/settings/notifications") { _ in
            ShowcaseNotificationSettingsViewController()
        }
        router.register(pattern: "/showcase/enterprise") { _ in
            ShowcaseEnterpriseLabViewController()
        }
        router.register(pattern: "/showcase/consumer-kit") { _ in
            ShowcaseConsumerKitViewController()
        }
    }
}

struct ShowcaseWarmupTask: ShellLaunchTask {
    static let identifier = "coreshell.showcase.warmup"
    let phase: ShellLaunchPhase = .preConsentDeferred
    let priority: Int = 50

    func execute(context: ShellLaunchContext) async throws {
        Shell.log.info("CoreShell Showcase 启动完成", category: "Showcase")
    }
}

/// CoreShell 全功能演示主框架（5 Tab：首页组件 / 分页查询 / 聊天媒体 / 架构存储 / 企业底座）
@MainActor
public final class ShowcaseTabBarController: UITabBarController {
    public override func viewDidLoad() {
        super.viewDidLoad()
        let home = UINavigationController(rootViewController: ShowcaseHomeViewController())
        home.tabBarItem = UITabBarItem(title: "组件", image: UIImage(systemName: "square.grid.2x2"), selectedImage: UIImage(systemName: "square.grid.2x2.fill"))

        let paged = UINavigationController(rootViewController: ShowcasePagedListViewController())
        paged.tabBarItem = UITabBarItem(title: "分页", image: UIImage(systemName: "list.bullet.rectangle"), selectedImage: UIImage(systemName: "list.bullet.rectangle.fill"))

        let chatMedia = UINavigationController(rootViewController: ShowcaseChatAndMediaViewController())
        chatMedia.tabBarItem = UITabBarItem(title: "聊天媒体", image: UIImage(systemName: "bubble.left.and.bubble.right"), selectedImage: UIImage(systemName: "bubble.left.and.bubble.right.fill"))

        let infra = UINavigationController(rootViewController: ShowcaseInfraViewController())
        infra.tabBarItem = UITabBarItem(title: "架构存储", image: UIImage(systemName: "cpu"), selectedImage: UIImage(systemName: "cpu.fill"))

        let enterprise = UINavigationController(rootViewController: ShowcaseEnterpriseLabViewController())
        enterprise.tabBarItem = UITabBarItem(title: "企业底座", image: UIImage(systemName: "building.2"), selectedImage: UIImage(systemName: "building.2.fill"))

        viewControllers = [home, paged, chatMedia, infra, enterprise]
        tabBar.tintColor = ShellColor.brandPrimary.uiColor
    }
}

/// 深链路由演示详情页
@MainActor
public final class ShowcaseRouteDetailViewController: UIViewController {
    private let itemID: String

    public init(itemID: String) {
        self.itemID = itemID
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "路由详情"
        view.backgroundColor = ShellColor.bgCanvas.uiColor
        let label = ShellLabel(style: .title2, color: .textPrimary)
        label.text = "ShellRouter 命中参数 id = \(itemID)"
        label.textAlignment = .center
        label.numberOfLines = 0
        view.addSubview(label)
        label.shell.centerInSuperview()
    }
}
