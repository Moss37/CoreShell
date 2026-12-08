import CoreShell
import UIKit

@main
final class AppDelegate: ShellAppDelegate {
    override func configureShell() -> ShellConfig {
        ShellConfig(
            appName: "__APP_NAME__",
            environment: .dev,
            baseURL: URL(string: "https://api.example.com")!,
            theme: .defaultBrand(),
            privacyConsentRequired: true
        )
    }

    override func registerModules(in registry: ShellModuleRegistry) {
        registry.register(HomeModule())
    }

    override func rootViewController() -> UIViewController {
        ShellNavigationController(rootViewController: HomeViewController())
    }
}
