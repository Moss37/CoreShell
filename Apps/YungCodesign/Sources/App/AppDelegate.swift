import CoreShell
import UIKit

@main
final class AppDelegate: ShellAppDelegate {
    override func configureShell() -> ShellConfig {
        ShellConfig(
            appName: CodesignConstants.App.name,
            environment: .dev,
            baseURL: URL(string: CodesignConstants.App.giteeBaseURLString)!,
            theme: .brand(primary: UIColor(red: 0.14, green: 0.40, blue: 0.84, alpha: 1.0)),
            responseDecoder: RawJSONDecoder(),
            privacyConsentRequired: false
        )
    }

    override func registerModules(in registry: ShellModuleRegistry) {
        registry.register(YungCodesignModule())
    }

    override func rootViewController() -> UIViewController {
        MainTabBarController()
    }
}

// MARK: - CoreShell Module Registration

struct YungCodesignModule: ShellModule {
    func registerServices(in container: ShellContainer) {
        let paths = WorkspacePaths()
        let certService = CertificateService(paths: paths)
        let appService = ApplicationService(paths: paths)
        let codesignService = CodesignService(paths: paths, appService: appService, certService: certService)
        let httpServer = LocalHTTPServer(port: CodesignConstants.Server.defaultPort, documentRoot: paths.rootURL)
        let trollStoreService = TrollStoreService(workspacePaths: paths, localServerPort: CodesignConstants.Server.defaultPort)

        container.register(WorkspacePaths.self, scope: .singleton) { paths }
        container.register(CertificateService.self, scope: .singleton) { certService }
        container.register(ApplicationService.self, scope: .singleton) { appService }
        container.register(CodesignService.self, scope: .singleton) { codesignService }
        container.register(LocalHTTPServer.self, scope: .singleton) { httpServer }
        container.register(TrollStoreService.self, scope: .singleton) { trollStoreService }
    }

    func launchTasks() -> [any ShellLaunchTask] {
        [
            WorkspaceBootstrapTask(),
            LocalHTTPServerLaunchTask()
        ]
    }

    @MainActor
    func registerRoutes(to router: any ShellRouterProtocol) {
        router.register(pattern: CodesignRoute.pathPattern) { request in
            guard let appID = request.queryParameters[CodesignRoute.appIDParamKey] else { return nil }
            return CodeSignViewController(appID: appID)
        }
        router.register(pattern: CertificateManageRoute.pathPattern) { _ in
            CertificateManageViewController()
        }
        router.register(pattern: FileBrowserRoute.pathPattern) { request in
            let path = request.queryParameters[FileBrowserRoute.pathParamKey].or(NSHomeDirectory())
            return FileBrowserViewController(directoryPath: path)
        }
        router.register(pattern: FilePreviewRoute.pathPattern) { request in
            guard let filePath = request.queryParameters[FilePreviewRoute.filePathParamKey] else { return nil }
            return FilePreviewViewController(filePath: filePath)
        }
        router.register(pattern: TrollStoreManageRoute.pathPattern) { _ in
            TrollStoreManageViewController()
        }
    }
}

private struct WorkspaceBootstrapTask: ShellLaunchTask {
    static let identifier = CodesignConstants.LaunchTask.workspaceBootstrap
    let phase: ShellLaunchPhase = .preConsentCritical

    func execute(context: ShellLaunchContext) async throws {
        context.container.resolve(WorkspacePaths.self)?.ensureDirectoriesExist()
        await context.container.resolve(CertificateService.self)?.reloadAll()
        await context.container.resolve(ApplicationService.self)?.reloadAll()
    }
}

private struct LocalHTTPServerLaunchTask: ShellLaunchTask {
    static let identifier = CodesignConstants.LaunchTask.localHTTPServer
    let phase: ShellLaunchPhase = .preConsentDeferred
    var dependencies: [String] { [WorkspaceBootstrapTask.identifier] }

    func execute(context: ShellLaunchContext) async throws {
        context.container.resolve(LocalHTTPServer.self)?.start()
    }
}

// MARK: - 5-Tab Main Container

@MainActor
final class MainTabBarController: UITabBarController {
    override func viewDidLoad() {
        super.viewDidLoad()
        setupTabs()
        setupAppearance()
    }

    private func setupTabs() {
        let appService = Shell.container.resolve(ApplicationService.self)
            .or(ApplicationService(paths: WorkspacePaths()))
        let downloadService = DownloadService(appService: appService)
        Shell.container.register(DownloadService.self, scope: .singleton) { downloadService }

        let tabs: [(UIViewController, String, String)] = [
            (FileViewController(), "File", "folder"),
            (ApplicationContainerViewController(), "Application", "app.badge"),
            (AppStoreViewController(downloadService: downloadService), "AppStore", "bag"),
            (DownloadViewController(downloadService: downloadService), "Download", "arrow.down.circle"),
            (SettingViewController(), "Setting", "gearshape")
        ]

        viewControllers = tabs.map { vc, title, symbol in
            let nav = ShellNavigationController(rootViewController: vc)
            nav.tabBarItem = UITabBarItem(
                title: title,
                image: UIImage(systemName: symbol),
                selectedImage: UIImage(systemName: "\(symbol).fill").orOptional(UIImage(systemName: symbol))
            )
            return nav
        }
    }

    private func setupAppearance() {
        let appearance = UITabBarAppearance()
        appearance.configureWithDefaultBackground()
        tabBar.standardAppearance = appearance
        tabBar.scrollEdgeAppearance = appearance
        tabBar.tintColor = ShellColor.brandPrimary.uiColor
    }
}
