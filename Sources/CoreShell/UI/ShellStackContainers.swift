import UIKit

public enum ShellAxis: Sendable {
    case vertical
    case horizontal

    internal var uiAxis: NSLayoutConstraint.Axis {
        switch self {
        case .vertical: return .vertical
        case .horizontal: return .horizontal
        }
    }
}

// MARK: - ShellDivider (一等公民分隔线组件)

public enum ShellDividerOrientation: Sendable {
    /// `thickness == nil` 时自动使用当前屏幕物理 1px
    case horizontal(thickness: CGFloat? = nil, leading: CGFloat = 0, trailing: CGFloat = 0)
    case vertical(thickness: CGFloat? = nil, top: CGFloat = 0, bottom: CGFloat = 0)
}

@MainActor
public final class ShellDivider: UIView {
    private let lineView = UIView()
    private let orientation: ShellDividerOrientation

    public init(
        orientation: ShellDividerOrientation = .horizontal(),
        color: UIColor? = nil
    ) {
        self.orientation = orientation
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isUserInteractionEnabled = false

        lineView.backgroundColor = color.or(ShellColor.divider.uiColor)
        lineView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(lineView)

        let hairline = 1.0 / max(traitCollection.displayScale, 2.0)

        switch orientation {
        case let .horizontal(thickness, leading, trailing):
            let resolved = thickness.or(hairline)
            let heightConstraint = heightAnchor.constraint(equalToConstant: resolved)
            heightConstraint.priority = UILayoutPriority(999)
            heightConstraint.isActive = true
            setContentHuggingPriority(.required, for: .vertical)
            setContentCompressionResistancePriority(.required, for: .vertical)
            setContentHuggingPriority(.defaultLow, for: .horizontal)
            setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            NSLayoutConstraint.activate([
                lineView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: leading),
                lineView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -trailing),
                lineView.topAnchor.constraint(equalTo: topAnchor),
                lineView.bottomAnchor.constraint(equalTo: bottomAnchor)
            ])

        case let .vertical(thickness, top, bottom):
            let resolved = thickness.or(hairline)
            let widthConstraint = widthAnchor.constraint(equalToConstant: resolved)
            widthConstraint.priority = UILayoutPriority(999)
            widthConstraint.isActive = true
            setContentHuggingPriority(.required, for: .horizontal)
            setContentCompressionResistancePriority(.required, for: .horizontal)
            setContentHuggingPriority(.defaultLow, for: .vertical)
            setContentCompressionResistancePriority(.defaultLow, for: .vertical)
            NSLayoutConstraint.activate([
                lineView.topAnchor.constraint(equalTo: topAnchor, constant: top),
                lineView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -bottom),
                lineView.leadingAnchor.constraint(equalTo: leadingAnchor),
                lineView.trailingAnchor.constraint(equalTo: trailingAnchor)
            ])
        }
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

// MARK: - ShellStack (通用线性容器：内置分隔线联动、自定义间距与防抖显隐动画)

@MainActor
open class ShellStack: UIView {
    private let stackView = UIStackView()
    private var trailingDividers: [ObjectIdentifier: ShellDivider] = [:]
    private var targetHiddenStates: [ObjectIdentifier: Bool] = [:]

    public var arrangedSubviews: [UIView] {
        stackView.arrangedSubviews
    }

    public init(
        axis: ShellAxis = .vertical,
        spacing: CGFloat = ShellMetrics.md,
        alignment: UIStackView.Alignment = .fill,
        distribution: UIStackView.Distribution = .fill,
        insets: UIEdgeInsets = .zero
    ) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        stackView.axis = axis.uiAxis
        stackView.spacing = spacing
        stackView.alignment = alignment
        stackView.distribution = distribution
        stackView.translatesAutoresizingMaskIntoConstraints = false

        addSubview(stackView)
        NSLayoutConstraint.activate([
            stackView.topAnchor.constraint(equalTo: topAnchor, constant: insets.top),
            stackView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: insets.left),
            stackView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -insets.right),
            stackView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -insets.bottom)
        ])
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @discardableResult
    public func add(_ views: [UIView]) -> Self {
        for view in views {
            view.translatesAutoresizingMaskIntoConstraints = false
            stackView.addArrangedSubview(view)
        }
        return self
    }

    @discardableResult
    public func add(_ view: UIView) -> Self {
        add([view])
    }

    /// 添加行项目，并可选择在其后自动附加一条联动分隔线
    @discardableResult
    public func addRow(
        _ view: UIView,
        withDivider: Bool = false,
        dividerOrientation: ShellDividerOrientation = .horizontal(leading: ShellMetrics.lg, trailing: ShellMetrics.lg),
        dividerColor: UIColor? = nil
    ) -> Self {
        view.translatesAutoresizingMaskIntoConstraints = false
        stackView.addArrangedSubview(view)

        if withDivider {
            let divider = ShellDivider(orientation: dividerOrientation, color: dividerColor)
            divider.isHidden = view.isHidden
            stackView.addArrangedSubview(divider)
            trailingDividers[ObjectIdentifier(view)] = divider
        }
        return self
    }

    /// 覆盖某个子视图之后的自定义间距（封装 UIStackView.setCustomSpacing）
    @discardableResult
    public func setSpacing(_ spacing: CGFloat, after view: UIView) -> Self {
        guard view.superview === stackView else { return self }
        let anchorView = (trailingDividers[ObjectIdentifier(view)] as UIView?).or(view)
        stackView.setCustomSpacing(spacing, after: anchorView)
        return self
    }

    public func customSpacing(after view: UIView) -> CGFloat {
        let anchorView = (trailingDividers[ObjectIdentifier(view)] as UIView?).or(view)
        return stackView.customSpacing(after: anchorView)
    }

    @discardableResult
    public func addSpacer(_ length: CGFloat) -> Self {
        let spacer = UIView()
        spacer.isUserInteractionEnabled = false
        spacer.translatesAutoresizingMaskIntoConstraints = false
        let constraint = stackView.axis == .vertical
            ? spacer.heightAnchor.constraint(equalToConstant: length)
            : spacer.widthAnchor.constraint(equalToConstant: length)
        constraint.priority = UILayoutPriority(999)
        constraint.isActive = true
        stackView.addArrangedSubview(spacer)
        return self
    }

    @discardableResult
    public func spacing(_ value: CGFloat) -> Self {
        stackView.spacing = value
        return self
    }

    @discardableResult
    public func alignment(_ value: UIStackView.Alignment) -> Self {
        stackView.alignment = value
        return self
    }

    @discardableResult
    public func distribution(_ value: UIStackView.Distribution) -> Self {
        stackView.distribution = value
        return self
    }

    /// 动态控制子视图显隐（自动联动关联分隔线、向上定位宿主容器同步刷新并防高频连点错乱）
    public func setArrangedView(
        _ view: UIView,
        hidden: Bool,
        animated: Bool = true,
        duration: TimeInterval = 0.24
    ) {
        guard view.superview === stackView else { return }
        let id = ObjectIdentifier(view)
        targetHiddenStates[id] = hidden
        let linkedDivider = trailingDividers[id]
        let anchorRoot = stackView.shellLayoutRoot()

        guard animated else {
            view.alpha = 1
            linkedDivider?.alpha = 1
            view.isHidden = hidden
            linkedDivider?.isHidden = hidden
            anchorRoot.layoutIfNeeded()
            return
        }

        if !hidden {
            view.alpha = 0
            linkedDivider?.alpha = 0
            view.isHidden = false
            linkedDivider?.isHidden = false
            UIView.animate(
                withDuration: duration,
                delay: 0,
                usingSpringWithDamping: 0.9,
                initialSpringVelocity: 0,
                options: [.curveEaseInOut, .allowUserInteraction, .beginFromCurrentState]
            ) {
                view.alpha = 1
                linkedDivider?.alpha = 1
                anchorRoot.layoutIfNeeded()
            }
        } else {
            UIView.animate(
                withDuration: duration * 0.8,
                delay: 0,
                options: [.curveEaseInOut, .allowUserInteraction, .beginFromCurrentState]
            ) {
                view.alpha = 0
                linkedDivider?.alpha = 0
                view.isHidden = true
                linkedDivider?.isHidden = true
                anchorRoot.layoutIfNeeded()
            } completion: { [weak self] _ in
                guard let self, self.targetHiddenStates[id] == true else { return }
                view.alpha = 1
                linkedDivider?.alpha = 1
            }
        }
    }

    public func setView(_ view: UIView, hidden: Bool, animated: Bool = true, duration: TimeInterval = 0.24) {
        setArrangedView(view, hidden: hidden, animated: animated, duration: duration)
    }

    public func removeArranged(_ view: UIView) {
        let id = ObjectIdentifier(view)
        targetHiddenStates.removeValue(forKey: id)
        if let divider = trailingDividers.removeValue(forKey: id) {
            stackView.removeArrangedSubview(divider)
            divider.removeFromSuperview()
        }
        stackView.removeArrangedSubview(view)
        view.removeFromSuperview()
    }

    public func removeAllArranged() {
        trailingDividers.removeAll()
        targetHiddenStates.removeAll()
        for view in stackView.arrangedSubviews {
            stackView.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
    }
}

/// 语义别名：兼容 `ShellStackContainer` 命名习惯
public typealias ShellStackContainer = ShellStack

// MARK: - ShellScrollStack (宽度锁定的可滚动垂直容器)

@MainActor
open class ShellScrollStack: UIView {
    public let scrollView = UIScrollView()
    public let contentStack: ShellStack

    public var arrangedSubviews: [UIView] {
        contentStack.arrangedSubviews
    }

    public init(
        spacing: CGFloat = ShellMetrics.lg,
        insets: UIEdgeInsets = UIEdgeInsets(
            top: ShellMetrics.lg,
            left: ShellMetrics.lg,
            bottom: ShellMetrics.xl,
            right: ShellMetrics.lg
        )
    ) {
        self.contentStack = ShellStack(axis: .vertical, spacing: spacing, insets: insets)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        scrollView.alwaysBounceVertical = true
        scrollView.keyboardDismissMode = .interactive
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)
        scrollView.addSubview(contentStack)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),

            contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            contentStack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            contentStack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            // 锁定宽度与可视区域一致，彻底避免横向误滚动或约束歧义
            contentStack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor)
        ])
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @discardableResult
    public func add(_ views: [UIView]) -> Self {
        contentStack.add(views)
        return self
    }

    @discardableResult
    public func add(_ view: UIView) -> Self {
        contentStack.add(view)
        return self
    }

    @discardableResult
    public func addRow(
        _ view: UIView,
        withDivider: Bool = false,
        dividerOrientation: ShellDividerOrientation = .horizontal(leading: ShellMetrics.lg, trailing: ShellMetrics.lg),
        dividerColor: UIColor? = nil
    ) -> Self {
        contentStack.addRow(view, withDivider: withDivider, dividerOrientation: dividerOrientation, dividerColor: dividerColor)
        return self
    }

    @discardableResult
    public func setSpacing(_ spacing: CGFloat, after view: UIView) -> Self {
        contentStack.setSpacing(spacing, after: view)
        return self
    }

    public func setArrangedView(_ view: UIView, hidden: Bool, animated: Bool = true, duration: TimeInterval = 0.24) {
        contentStack.setArrangedView(view, hidden: hidden, animated: animated, duration: duration)
    }

    public func removeArranged(_ view: UIView) {
        contentStack.removeArranged(view)
    }
}

// MARK: - ShellSection (带分组标题与可选底部说明的分块容器)

@MainActor
open class ShellSection: UIView {
    private let outerStack = ShellStack(axis: .vertical, spacing: ShellMetrics.sm)
    private let headerLabel = ShellLabel(style: .caption, color: .textSecondary)
    public let contentStack: ShellStack
    private let footerLabel = ShellLabel(style: .caption, color: .textSecondary)

    public init(
        title: String? = nil,
        footer: String? = nil,
        spacing: CGFloat = ShellMetrics.md
    ) {
        self.contentStack = ShellStack(axis: .vertical, spacing: spacing)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        headerLabel.numberOfLines = 0
        footerLabel.numberOfLines = 0

        addSubview(outerStack)
        outerStack.shell.pinEdges(to: self)
        outerStack.add([headerLabel, contentStack, footerLabel])

        setTitle(title)
        setFooter(footer)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @discardableResult
    public func setTitle(_ text: String?) -> Self {
        headerLabel.text = text
        headerLabel.isHidden = text.nonEmptyOrEmpty.isEmpty
        return self
    }

    @discardableResult
    public func setFooter(_ text: String?) -> Self {
        footerLabel.text = text
        footerLabel.isHidden = text.nonEmptyOrEmpty.isEmpty
        return self
    }

    @discardableResult
    public func add(_ views: [UIView]) -> Self {
        contentStack.add(views)
        return self
    }
}

// MARK: - 便捷安全区锚定与原生 UIStackView 安全显隐扩展

public extension UIView {
    @MainActor
    func pinToSafeArea(_ container: UIView, inset: CGFloat = 0) {
        shell.pinEdges(to: container.safeAreaLayoutGuide, inset: inset)
    }
}

public extension UIStackView {
    /// 安全切换 arrangedSubview 显隐，自动寻址至外层宿主（含跨 UIScrollView）同步刷新，减少闪烁与约束冲突
    @MainActor
    func setArrangedSubview(
        _ subview: UIView,
        hidden: Bool,
        animated: Bool = true,
        duration: TimeInterval = 0.24
    ) {
        guard subview.superview === self else { return }
        let anchorRoot = shellLayoutRoot()

        if !animated {
            subview.alpha = 1
            subview.isHidden = hidden
            anchorRoot.layoutIfNeeded()
            return
        }

        if !hidden {
            subview.alpha = 0
            subview.isHidden = false
            UIView.animate(
                withDuration: duration,
                delay: 0,
                usingSpringWithDamping: 0.9,
                initialSpringVelocity: 0,
                options: [.curveEaseInOut, .allowUserInteraction, .beginFromCurrentState]
            ) {
                subview.alpha = 1
                anchorRoot.layoutIfNeeded()
            }
        } else {
            UIView.animate(
                withDuration: duration * 0.8,
                delay: 0,
                options: [.curveEaseInOut, .allowUserInteraction, .beginFromCurrentState]
            ) {
                subview.alpha = 0
                subview.isHidden = true
                anchorRoot.layoutIfNeeded()
            } completion: { _ in
                subview.alpha = 1
            }
        }
    }

    @MainActor
    internal func shellLayoutRoot() -> UIView {
        var current: UIView = self
        while let next = current.superview {
            current = next
            if current is UIScrollView, let aboveScroll = current.superview {
                return aboveScroll
            }
        }
        return current
    }
}
