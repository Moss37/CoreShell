import CoreShell
import UIKit

struct HomeRoute: ShellRoute {
    static var pathPattern: String { "/home" }
}

struct HomeModule: ShellModule {
    @MainActor
    func registerRoutes(to router: any ShellRouterProtocol) {
        router.register(pattern: HomeRoute.pathPattern) { _ in
            HomeViewController()
        }
    }
}

@MainActor
final class HomeViewController: ShellViewController {
    private let card = ShellCard()
    private let titleLabel = ShellLabel(style: .title1, color: .textPrimary)
    private let subtitleLabel = ShellLabel(style: .body, color: .textSecondary)
    private let actionButton = ShellButton("触发 Toast 反馈", variant: .primary)

    override func setupUI() {
        title = "首页"
        titleLabel.text = "欢迎使用 CoreShell"
        subtitleLabel.text = "当前页面已自动接入 Theme、安全区、状态机与生命周期托管。"
        subtitleLabel.numberOfLines = 0

        view.addSubview(card)
        card.addArrangedSubviews([titleLabel, subtitleLabel, actionButton])

        actionButton.onTap {
            Shell.hud.toast("CoreShell 接入成功", style: .success)
        }
    }

    override func setupConstraints() {
        card.shell.pinTopAndHorizontal(to: view.safeAreaLayoutGuide, inset: ShellMetrics.lg)
    }
}
