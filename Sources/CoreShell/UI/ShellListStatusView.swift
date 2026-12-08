import UIKit

public enum ShellListStatus: Equatable, Sendable {
    case idle
    case loading(message: String? = ShellL10n.string(for: .loading))
    case loaded
    case empty(title: String = ShellL10n.string(for: .empty), subtitle: String? = nil, actionTitle: String? = nil)
    case error(message: String, retryTitle: String = ShellL10n.string(for: .retry))
}

/// 默认列表状态浮层：支持 loading / empty / error 三态呈现，自动根据 hasExistingItems 决定是否遮罩
@MainActor
public final class ShellDefaultStatusView: UIView {
    private let stack = ShellStack(axis: .vertical, spacing: ShellMetrics.sm, alignment: .center)
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let titleLabel = ShellLabel(style: .title2, color: .textPrimary)
    private let subtitleLabel = ShellLabel(style: .body, color: .textSecondary)
    private let actionButton = ShellButton(ShellL10n.string(for: .retry), variant: .secondary)

    public var onAction: (@MainActor () -> Void)?
    public private(set) var lastRenderedStatus: ShellListStatus = .idle

    public override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        setupUI()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupUI() {
        spinner.hidesWhenStopped = true

        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 0

        subtitleLabel.textAlignment = .center
        subtitleLabel.numberOfLines = 0

        actionButton.onTap { [weak self] in
            self?.onAction?()
        }

        stack.add([spinner, titleLabel, subtitleLabel, actionButton])
        addSubview(stack)
        stack.shell.centerInSuperview()
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: ShellMetrics.xl),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -ShellMetrics.xl)
        ])
    }

    public func render(status: ShellListStatus, hasExistingItems: Bool) {
        lastRenderedStatus = status
        switch status {
        case .idle, .loaded:
            isHidden = true
            spinner.stopAnimating()

        case let .loading(message):
            isHidden = hasExistingItems
            if !hasExistingItems {
                spinner.startAnimating()
                titleLabel.text = message
                titleLabel.isHidden = message.nonEmptyOrEmpty.isEmpty
                subtitleLabel.isHidden = true
                actionButton.isHidden = true
            } else {
                spinner.stopAnimating()
            }

        case let .empty(title, subtitle, actionTitle):
            isHidden = hasExistingItems
            spinner.stopAnimating()
            titleLabel.text = title
            titleLabel.isHidden = false
            subtitleLabel.text = subtitle
            subtitleLabel.isHidden = subtitle.nonEmptyOrEmpty.isEmpty
            if let actionTitle, !actionTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                actionButton.setTitle(actionTitle, for: .normal)
                actionButton.isHidden = false
            } else {
                actionButton.isHidden = true
            }

        case let .error(message, retryTitle):
            isHidden = hasExistingItems
            spinner.stopAnimating()
            titleLabel.text = "加载失败"
            titleLabel.isHidden = false
            subtitleLabel.text = message
            subtitleLabel.isHidden = false
            actionButton.setTitle(retryTitle, for: .normal)
            actionButton.isHidden = false
        }
    }
}
