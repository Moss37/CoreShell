import CoreShell
import UIKit

/// 首次安装引导与阅读性别偏好页（复刻原项目 ZSIntroducePage，选完自动推荐对应好书入书架）
@MainActor
public final class ZSOnboardingViewController: UIViewController {
    private let repository: ZSShelfRepository
    private let onCompleted: @MainActor () -> Void

    public init(repository: ZSShelfRepository = .shared, onCompleted: @escaping @MainActor () -> Void) {
        self.repository = repository
        self.onCompleted = onCompleted
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ShellColor.bgCanvas.uiColor

        let titleLabel = UILabel()
        titleLabel.text = "欢迎来到追书神器"
        titleLabel.font = .systemFont(ofSize: 26, weight: .bold)
        titleLabel.textAlignment = .center

        let subtitleLabel = UILabel()
        subtitleLabel.text = "选择你的阅读偏好，我们将为你精选首批书架好书"
        subtitleLabel.font = .systemFont(ofSize: 14)
        subtitleLabel.textColor = .secondaryLabel
        subtitleLabel.textAlignment = .center
        subtitleLabel.numberOfLines = 0

        var maleCfg = UIButton.Configuration.filled()
        maleCfg.title = "男生频道（玄幻 / 都市 / 仙侠）"
        maleCfg.baseBackgroundColor = UIColor(red: 0.11, green: 0.21, blue: 0.34, alpha: 1)
        let maleBtn = UIButton(configuration: maleCfg, primaryAction: UIAction { [weak self] _ in
            self?.finish(with: .male)
        })

        var femaleCfg = UIButton.Configuration.filled()
        femaleCfg.title = "女生频道（古言 / 现言 / 悬疑）"
        femaleCfg.baseBackgroundColor = ZhuiShuPalette.brandRed
        let femaleBtn = UIButton(configuration: femaleCfg, primaryAction: UIAction { [weak self] _ in
            self?.finish(with: .female)
        })

        let stack = ShellStack(axis: .vertical, spacing: ShellMetrics.lg)
            .add([titleLabel, subtitleLabel, maleBtn, femaleBtn])
        view.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 28),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -28)
        ])
    }

    private func finish(with gender: ZSGenderPreference) {
        repository.completeOnboarding(gender: gender)
        dismiss(animated: true) { [onCompleted] in
            Shell.hud.toast("已为你配置\(gender.displayName)推荐书架", style: .success)
            onCompleted()
        }
    }
}
