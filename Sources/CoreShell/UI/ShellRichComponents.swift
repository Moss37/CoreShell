import UIKit

// `ShellBadgeTone` 与升级后的 `ShellBadge` 统一定义于 `ShellContentComponents.swift`，完全向后兼容原有 API。

// MARK: - ShellAvatarView (圆形头像 + 首字母 Monogram 自动兜底)

@MainActor
public final class ShellAvatarView: UIView {
    private let imageView = ShellImageView(contentMode: .scaleAspectFill)
    private let initialsLabel = ShellLabel(style: .title2, color: .textOnBrand)
    private let diameter: CGFloat

    public init(diameter: CGFloat = 44) {
        self.diameter = diameter
        super.init(frame: .zero)

        backgroundColor = ShellColor.brandPrimary.uiColor
        layer.cornerRadius = diameter / 2
        clipsToBounds = true

        initialsLabel.textAlignment = .center
        addSubview(initialsLabel)
        addSubview(imageView)

        initialsLabel.shell.pinEdges(to: self)
        imageView.shell.pinEdges(to: self)
        shell.size(width: diameter, height: diameter)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Unsupported") }

    public func configure(url: URL?, displayName: String) {
        initialsLabel.text = Self.extractInitials(from: displayName)
        if let url {
            imageView.isHidden = false
            imageView.setImage(url: url)
        } else {
            imageView.image = nil
            imageView.isHidden = true
        }
    }

    public static func extractInitials(from name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "?" }
        let parts = trimmed.split(separator: " ")
        if parts.count >= 2, let first = parts.first?.first, let last = parts.last?.first {
            return "\(first)\(last)".uppercased()
        }
        return String(trimmed.prefix(1)).uppercased()
    }
}

// MARK: - ShellSkeletonView (纯 CAGradientLayer 骨架屏微光动画，零第三方依赖)

@MainActor
public final class ShellSkeletonView: UIView {
    private let gradientLayer = CAGradientLayer()
    private static let animationKey = "coreshell.skeleton.shimmer"

    public init(cornerRadius: CGFloat = ShellMetrics.radiusSm) {
        super.init(frame: .zero)
        layer.cornerRadius = cornerRadius
        clipsToBounds = true
        backgroundColor = ShellColor.divider.uiColor

        let base = UIColor.systemGray5.cgColor
        let highlight = UIColor.systemGray4.cgColor
        gradientLayer.colors = [base, highlight, base]
        gradientLayer.locations = [0, 0.5, 1]
        gradientLayer.startPoint = CGPoint(x: 0, y: 0.5)
        gradientLayer.endPoint = CGPoint(x: 1, y: 0.5)
        layer.addSublayer(gradientLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Unsupported") }

    public override func layoutSubviews() {
        super.layoutSubviews()
        gradientLayer.frame = bounds
    }

    public func startAnimating() {
        guard gradientLayer.animation(forKey: Self.animationKey) == nil else { return }
        let animation = CABasicAnimation(keyPath: "locations")
        animation.fromValue = [-1.0, -0.5, 0.0]
        animation.toValue = [1.0, 1.5, 2.0]
        animation.duration = 1.25
        animation.repeatCount = .infinity
        gradientLayer.add(animation, forKey: Self.animationKey)
    }

    public func stopAnimating() {
        gradientLayer.removeAnimation(forKey: Self.animationKey)
    }
}

// MARK: - ShellEmptyStateView (可复用的独立空态/异常占位组件)

@MainActor
public final class ShellEmptyStateView: UIView {
    private let stackView = UIStackView()
    private let iconView = UIImageView()
    private let titleLabel = ShellLabel(style: .title2, color: .textPrimary)
    private let subtitleLabel = ShellLabel(style: .body, color: .textSecondary)
    private let actionButton: ShellButton

    public init(
        symbolName: String = "tray",
        title: String,
        subtitle: String? = nil,
        actionTitle: String? = nil,
        onAction: (@MainActor () -> Void)? = nil
    ) {
        self.actionButton = ShellButton(actionTitle.orEmpty, variant: .primary)
        super.init(frame: .zero)

        iconView.image = UIImage(systemName: symbolName)
        iconView.tintColor = ShellColor.textSecondary.uiColor
        iconView.contentMode = .scaleAspectFit
        iconView.shell.size(width: 44, height: 44)

        titleLabel.text = title
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 0

        subtitleLabel.text = subtitle
        subtitleLabel.textAlignment = .center
        subtitleLabel.numberOfLines = 0
        subtitleLabel.isHidden = subtitle.nonEmptyOrEmpty.isEmpty

        actionButton.isHidden = actionTitle.nonEmptyOrEmpty.isEmpty
        if let onAction {
            actionButton.onTap(onAction)
        }

        stackView.axis = .vertical
        stackView.alignment = .center
        stackView.spacing = ShellMetrics.md
        stackView.addArrangedSubview(iconView)
        stackView.addArrangedSubview(titleLabel)
        stackView.addArrangedSubview(subtitleLabel)
        stackView.addArrangedSubview(actionButton)

        addSubview(stackView)
        stackView.shell.centerInSuperview()
        NSLayoutConstraint.activate([
            stackView.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: ShellMetrics.xl),
            stackView.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -ShellMetrics.xl)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Unsupported") }
}
