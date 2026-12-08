import UIKit

// MARK: - 1. ShellBadge（小红点 / 计数 / 短文案标记）

public enum ShellBadgeTone: Sendable {
    case brand
    case success
    case warning
    case error
    case neutral
}

/// 通用角标与状态标记组件：
/// - 支持小红点、计数（零值自动隐藏、可配封顶如 `99+`）和短文案
/// - 封顶展示时 `accessibilityLabel` 仍保留不截断的实际数量
/// - 100% 兼容旧版 `init(text:tone:)` / `setText(_:)` / `setCount(_:maxDisplay:)` / `setTone(_:)`
@MainActor
public final class ShellBadge: UIView {
    public enum Content: Equatable, Sendable {
        case hidden
        case dot
        case count(Int, max: Int = 99, hideWhenZero: Bool = true)
        case text(String)
    }

    @MainActor
    public struct Style: Sendable {
        public var backgroundColor: UIColor
        public var textColor: UIColor
        public var dotSize: CGFloat
        public var minHeight: CGFloat
        public var horizontalPadding: CGFloat

        public init(
            backgroundColor: UIColor = ShellColor.statusError.uiColor,
            textColor: UIColor = .white,
            dotSize: CGFloat = 8,
            minHeight: CGFloat = 18,
            horizontalPadding: CGFloat = 5
        ) {
            self.backgroundColor = backgroundColor
            self.textColor = textColor
            self.dotSize = max(4, dotSize)
            self.minHeight = max(14, minHeight)
            self.horizontalPadding = max(2, horizontalPadding)
        }

        public static var `default`: Style { Style() }
    }

    public enum Position: Sendable {
        case topTrailing(offset: CGPoint = CGPoint(x: 4, y: -4))
        case topLeading(offset: CGPoint = CGPoint(x: -4, y: -4))
    }

    public private(set) var content: Content = .hidden
    public private(set) var style: Style
    /// 可选自定义朗读文案；未设置时计数模式自动朗读真实未截断数量
    public var accessibilityFormat: ((Int) -> String)? {
        didSet { applyContent() }
    }

    public var displayedText: String? {
        label.isHidden ? nil : label.text
    }

    private let label = UILabel()
    private var widthConstraint: NSLayoutConstraint!
    private var heightConstraint: NSLayoutConstraint!
    private var leadingConstraint: NSLayoutConstraint!
    private var trailingConstraint: NSLayoutConstraint!

    public init(content: Content = .hidden, style: Style = .default) {
        self.style = style
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isUserInteractionEnabled = false
        isAccessibilityElement = true
        clipsToBounds = true

        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = UIFontMetrics(forTextStyle: .caption2).scaledFont(for: .systemFont(ofSize: 11, weight: .semibold))
        label.adjustsFontForContentSizeCategory = true
        label.textAlignment = .center
        label.numberOfLines = 1
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        label.setContentHuggingPriority(.required, for: .horizontal)
        addSubview(label)

        leadingConstraint = label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: style.horizontalPadding)
        trailingConstraint = label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -style.horizontalPadding)
        widthConstraint = widthAnchor.constraint(greaterThanOrEqualToConstant: style.minHeight)
        heightConstraint = heightAnchor.constraint(greaterThanOrEqualToConstant: style.minHeight)

        NSLayoutConstraint.activate([
            leadingConstraint,
            trailingConstraint,
            label.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            widthConstraint,
            heightConstraint
        ])

        setContentCompressionResistancePriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .horizontal)

        applyStyle()
        setContent(content)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 兼容旧版初始化入口
    public convenience init(text: String, tone: ShellBadgeTone = .brand) {
        self.init(content: text.isEmpty ? .hidden : .text(text))
        setTone(tone)
    }

    public func setText(_ text: String) {
        setContent(text.isEmpty ? .hidden : .text(text))
    }

    public func setCount(_ count: Int, maxDisplay: Int = 99) {
        setContent(.count(count, max: maxDisplay, hideWhenZero: true))
    }

    public func setTone(_ tone: ShellBadgeTone) {
        var next = style
        switch tone {
        case .brand:
            next.backgroundColor = ShellColor.brandPrimary.uiColor
            next.textColor = ShellColor.textOnBrand.uiColor
        case .success:
            next.backgroundColor = ShellColor.statusSuccess.uiColor
            next.textColor = .white
        case .warning:
            next.backgroundColor = ShellColor.statusWarning.uiColor
            next.textColor = .white
        case .error:
            next.backgroundColor = ShellColor.statusError.uiColor
            next.textColor = .white
        case .neutral:
            next.backgroundColor = ShellColor.divider.uiColor
            next.textColor = ShellColor.textPrimary.uiColor
        }
        applyStyle(next)
    }

    public func setContent(_ newContent: Content) {
        self.content = newContent
        applyContent()
    }

    public func applyStyle(_ newStyle: Style) {
        self.style = newStyle
        applyStyle()
        applyContent()
    }

    /// 便捷附着到宿主视图（如图标右上角），不影响宿主触控事件
    @discardableResult
    public func attach(to host: UIView, position: Position = .topTrailing()) -> Self {
        removeFromSuperview()
        host.addSubview(self)
        switch position {
        case let .topTrailing(offset):
            NSLayoutConstraint.activate([
                centerXAnchor.constraint(equalTo: host.trailingAnchor, constant: offset.x),
                centerYAnchor.constraint(equalTo: host.topAnchor, constant: offset.y)
            ])
        case let .topLeading(offset):
            NSLayoutConstraint.activate([
                centerXAnchor.constraint(equalTo: host.leadingAnchor, constant: offset.x),
                centerYAnchor.constraint(equalTo: host.topAnchor, constant: offset.y)
            ])
        }
        return self
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
    }

    private func applyStyle() {
        backgroundColor = style.backgroundColor
        label.textColor = style.textColor
    }

    private func applyContent() {
        switch content {
        case .hidden:
            isHidden = true
            isAccessibilityElement = false
            label.isHidden = true
            label.text = nil
            accessibilityLabel = nil

        case .dot:
            isHidden = false
            isAccessibilityElement = true
            label.isHidden = true
            label.text = nil
            leadingConstraint.constant = 0
            trailingConstraint.constant = 0
            widthConstraint.constant = style.dotSize
            heightConstraint.constant = style.dotSize
            accessibilityLabel = "有新消息"

        case let .count(rawCount, maxValue, hideWhenZero):
            let clampedCount = max(0, rawCount)
            if clampedCount == 0 && hideWhenZero {
                isHidden = true
                isAccessibilityElement = false
                label.isHidden = true
                label.text = nil
                accessibilityLabel = nil
                return
            }
            let cap = max(1, maxValue)
            isHidden = false
            isAccessibilityElement = true
            label.isHidden = false
            label.text = clampedCount > cap ? "\(cap)+" : "\(clampedCount)"
            leadingConstraint.constant = style.horizontalPadding
            trailingConstraint.constant = -style.horizontalPadding
            widthConstraint.constant = style.minHeight
            heightConstraint.constant = style.minHeight
            // 封顶显示 "99+" 时，VoiceOver 仍朗读真实未截断数量
            accessibilityLabel = accessibilityFormat?(clampedCount) ?? "\(clampedCount)条消息"

        case let .text(raw):
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                isHidden = true
                isAccessibilityElement = false
                label.isHidden = true
                label.text = nil
                accessibilityLabel = nil
                return
            }
            isHidden = false
            isAccessibilityElement = true
            label.isHidden = false
            label.text = trimmed
            leadingConstraint.constant = style.horizontalPadding
            trailingConstraint.constant = -style.horizontalPadding
            widthConstraint.constant = style.minHeight
            heightConstraint.constant = style.minHeight
            accessibilityLabel = trimmed
        }
        invalidateIntrinsicContentSize()
        setNeedsLayout()
    }
}

// MARK: - 2. ShellSectionHeader（区块标题）

/// 通用区块标题组件：
/// - 支持标题、可选副标题、可选“更多”按钮或任意自定义尾部视图插槽
/// - 标题长文案换行或大字体缩放时，尾部按钮始终保持不被压缩且 >= 44pt 可点击热区
@MainActor
public final class ShellSectionHeader: UIView, ShellThemeUpdatable {
    public let titleLabel = ShellLabel(style: .title2, color: .textPrimary)
    public let subtitleLabel = ShellLabel(style: .caption, color: .textSecondary)
    public let actionButton = UIButton(type: .system)

    public var contentInsets: NSDirectionalEdgeInsets {
        didSet { rootStack.directionalLayoutMargins = contentInsets }
    }

    public var titleSubtitleSpacing: CGFloat {
        didSet { textStack.spacing = max(0, titleSubtitleSpacing) }
    }

    private let rootStack = UIStackView()
    private let textStack = UIStackView()
    private let trailingContainer = UIView()
    private var customTrailingView: UIView?
    private var onAction: (@MainActor () -> Void)?

    public init(
        title: String,
        subtitle: String? = nil,
        actionTitle: String? = nil,
        contentInsets: NSDirectionalEdgeInsets = NSDirectionalEdgeInsets(
            top: ShellMetrics.md,
            leading: ShellMetrics.lg,
            bottom: ShellMetrics.sm,
            trailing: ShellMetrics.lg
        ),
        titleSubtitleSpacing: CGFloat = 2,
        onAction: (@MainActor () -> Void)? = nil
    ) {
        self.contentInsets = contentInsets
        self.titleSubtitleSpacing = max(0, titleSubtitleSpacing)
        self.onAction = onAction
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        setupLayout()
        configure(title: title, subtitle: subtitle, actionTitle: actionTitle, onAction: onAction)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public func configure(
        title: String,
        subtitle: String? = nil,
        actionTitle: String? = nil,
        onAction: (@MainActor () -> Void)? = nil
    ) {
        titleLabel.text = title
        let trimmedSub = subtitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        subtitleLabel.text = trimmedSub
        subtitleLabel.isHidden = (trimmedSub == nil || trimmedSub?.isEmpty == true)
        setAction(title: actionTitle, handler: onAction)
    }

    public func setAction(title: String?, handler: (@MainActor () -> Void)?) {
        self.onAction = handler
        guard customTrailingView == nil else { return }
        let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasAction = (trimmed != nil && !(trimmed?.isEmpty ?? true))
        actionButton.setTitle(trimmed, for: .normal)
        actionButton.isHidden = !hasAction
        trailingContainer.isHidden = !hasAction
    }

    /// 局部替换尾部操作视图（传 `nil` 恢复默认按钮插槽）
    public func setTrailingView(_ view: UIView?) {
        customTrailingView?.removeFromSuperview()
        customTrailingView = view
        if let view {
            actionButton.isHidden = true
            trailingContainer.isHidden = false
            view.translatesAutoresizingMaskIntoConstraints = false
            view.setContentCompressionResistancePriority(.required, for: .horizontal)
            view.setContentHuggingPriority(.required, for: .horizontal)
            trailingContainer.addSubview(view)
            NSLayoutConstraint.activate([
                view.topAnchor.constraint(greaterThanOrEqualTo: trailingContainer.topAnchor),
                view.bottomAnchor.constraint(lessThanOrEqualTo: trailingContainer.bottomAnchor),
                view.centerYAnchor.constraint(equalTo: trailingContainer.centerYAnchor),
                view.leadingAnchor.constraint(equalTo: trailingContainer.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: trailingContainer.trailingAnchor)
            ])
        } else {
            let hasDefaultTitle = !(actionButton.title(for: .normal)?.isEmpty ?? true)
            actionButton.isHidden = !hasDefaultTitle
            trailingContainer.isHidden = !hasDefaultTitle
        }
    }

    /// 供测试或宿主主动触发尾部操作
    public func triggerAction() {
        guard !actionButton.isHidden else { return }
        onAction?()
    }

    private func setupLayout() {
        titleLabel.numberOfLines = 0
        titleLabel.accessibilityTraits.insert(.header)
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        subtitleLabel.numberOfLines = 0
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        subtitleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        textStack.axis = .vertical
        textStack.spacing = titleSubtitleSpacing
        textStack.alignment = .fill
        textStack.addArrangedSubview(titleLabel)
        textStack.addArrangedSubview(subtitleLabel)
        textStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textStack.setContentHuggingPriority(.defaultLow, for: .horizontal)

        actionButton.titleLabel?.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: 14, weight: .medium))
        actionButton.titleLabel?.adjustsFontForContentSizeCategory = true
        actionButton.setTitleColor(ShellColor.brandPrimary.uiColor, for: .normal)
        actionButton.contentHorizontalAlignment = .trailing
        actionButton.translatesAutoresizingMaskIntoConstraints = false
        actionButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        actionButton.setContentHuggingPriority(.required, for: .horizontal)
        actionButton.addTarget(self, action: #selector(handleActionTap), for: .touchUpInside)

        trailingContainer.translatesAutoresizingMaskIntoConstraints = false
        trailingContainer.setContentCompressionResistancePriority(.required, for: .horizontal)
        trailingContainer.setContentHuggingPriority(.required, for: .horizontal)
        trailingContainer.addSubview(actionButton)
        NSLayoutConstraint.activate([
            actionButton.topAnchor.constraint(equalTo: trailingContainer.topAnchor),
            actionButton.bottomAnchor.constraint(equalTo: trailingContainer.bottomAnchor),
            actionButton.leadingAnchor.constraint(equalTo: trailingContainer.leadingAnchor),
            actionButton.trailingAnchor.constraint(equalTo: trailingContainer.trailingAnchor),
            actionButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            actionButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 44)
        ])

        rootStack.axis = .horizontal
        rootStack.alignment = .center
        rootStack.spacing = ShellMetrics.md
        rootStack.isLayoutMarginsRelativeArrangement = true
        rootStack.insetsLayoutMarginsFromSafeArea = false
        rootStack.directionalLayoutMargins = contentInsets
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        rootStack.addArrangedSubview(textStack)
        rootStack.addArrangedSubview(trailingContainer)

        addSubview(rootStack)
        NSLayoutConstraint.activate([
            rootStack.topAnchor.constraint(equalTo: topAnchor),
            rootStack.leadingAnchor.constraint(equalTo: leadingAnchor),
            rootStack.trailingAnchor.constraint(equalTo: trailingAnchor),
            rootStack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    public func applyShellTheme(_ theme: ShellTheme) {
        actionButton.setTitleColor(theme.brandPrimary, for: .normal)
    }

    @objc private func handleActionTap() {
        onAction?()
    }
}

// MARK: - 3. ShellListRow（通用列表行）

/// 通用列表行组件：
/// - 默认只需传内容与动作；支持图标/头像、标题、副标题、尾部值
/// - 内置无附件、箭头、开关、勾选四种常见尾部样式，同时开放前导与尾部视图局部插槽
/// - 严格契约：整行点击与开关/尾部控件互不误触，一次操作只触发一次业务事件；支持完整 VoiceOver 状态朗读
@MainActor
public final class ShellListRow: UIView, UIGestureRecognizerDelegate, ShellThemeUpdatable {
    public enum Leading {
        case none
        case symbol(String, tintColor: UIColor? = nil, size: CGFloat = 22)
        case avatar(UIImage?, size: CGFloat = 36, cornerRadius: CGFloat? = nil)
        case custom(UIView)
    }

    public enum Accessory {
        case none
        case disclosure
        case toggle(isOn: Bool, onChange: @MainActor (Bool) -> Void)
        case checkmark(isSelected: Bool)
        case custom(UIView)
    }

    public let titleLabel = ShellLabel(style: .body, color: .textPrimary)
    public let subtitleLabel = ShellLabel(style: .caption, color: .textSecondary)
    public let valueLabel = ShellLabel(style: .body, color: .textSecondary)
    public private(set) var toggleControl: UISwitch?

    public var contentInsets: NSDirectionalEdgeInsets {
        didSet { rootStack.directionalLayoutMargins = contentInsets }
    }

    public var showsDivider: Bool {
        didSet { dividerView.isHidden = !showsDivider }
    }

    private let rootStack = UIStackView()
    private let leadingContainer = UIView()
    private let textStack = UIStackView()
    private let trailingContainer = UIView()
    private let dividerView = UIView()

    private var onTapHandler: (@MainActor () -> Void)?
    private var onToggleHandler: (@MainActor (Bool) -> Void)?
    private var isCheckmarkSelected = false
    private var customTrailingView: UIView?
    private lazy var tapGesture: UITapGestureRecognizer = {
        let gesture = UITapGestureRecognizer(target: self, action: #selector(handleRowTap))
        gesture.delegate = self
        return gesture
    }()

    public init(
        title: String,
        subtitle: String? = nil,
        value: String? = nil,
        leading: Leading = .none,
        accessory: Accessory = .none,
        showsDivider: Bool = true,
        contentInsets: NSDirectionalEdgeInsets = NSDirectionalEdgeInsets(
            top: ShellMetrics.md,
            leading: ShellMetrics.lg,
            bottom: ShellMetrics.md,
            trailing: ShellMetrics.lg
        ),
        onTap: (@MainActor () -> Void)? = nil
    ) {
        self.showsDivider = showsDivider
        self.contentInsets = contentInsets
        self.onTapHandler = onTap
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = ShellColor.bgSurface.uiColor

        setupLayout()
        configure(
            title: title,
            subtitle: subtitle,
            value: value,
            leading: leading,
            accessory: accessory,
            onTap: onTap
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public func configure(
        title: String,
        subtitle: String? = nil,
        value: String? = nil,
        leading: Leading = .none,
        accessory: Accessory = .none,
        onTap: (@MainActor () -> Void)? = nil
    ) {
        self.onTapHandler = onTap
        titleLabel.text = title

        let trimmedSubtitle = subtitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        subtitleLabel.text = trimmedSubtitle
        subtitleLabel.isHidden = (trimmedSubtitle == nil || trimmedSubtitle?.isEmpty == true)

        let trimmedValue = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        valueLabel.text = trimmedValue
        valueLabel.isHidden = (trimmedValue == nil || trimmedValue?.isEmpty == true)

        setLeading(leading)
        setAccessory(accessory)
        tapGesture.isEnabled = (onTap != nil)
        updateAccessibility()
    }

    private var usesDefaultLeadingTint = false
    private weak var leadingSymbolImageView: UIImageView?
    private weak var checkmarkImageView: UIImageView?

    /// 局部替换前导区域（图标、头像或任意自定义视图）
    public func setLeading(_ leading: Leading) {
        leadingContainer.subviews.forEach { $0.removeFromSuperview() }
        leadingSymbolImageView = nil
        usesDefaultLeadingTint = false
        switch leading {
        case .none:
            leadingContainer.isHidden = true
        case let .symbol(name, tintColor, size):
            leadingContainer.isHidden = false
            let imageView = UIImageView(image: UIImage(systemName: name))
            usesDefaultLeadingTint = (tintColor == nil)
            imageView.tintColor = tintColor ?? ShellColor.brandPrimary.uiColor
            leadingSymbolImageView = imageView
            imageView.contentMode = .scaleAspectFit
            imageView.translatesAutoresizingMaskIntoConstraints = false
            leadingContainer.addSubview(imageView)
            NSLayoutConstraint.activate([
                imageView.widthAnchor.constraint(equalToConstant: max(14, size)),
                imageView.heightAnchor.constraint(equalToConstant: max(14, size)),
                imageView.topAnchor.constraint(greaterThanOrEqualTo: leadingContainer.topAnchor),
                imageView.bottomAnchor.constraint(lessThanOrEqualTo: leadingContainer.bottomAnchor),
                imageView.centerYAnchor.constraint(equalTo: leadingContainer.centerYAnchor),
                imageView.leadingAnchor.constraint(equalTo: leadingContainer.leadingAnchor),
                imageView.trailingAnchor.constraint(equalTo: leadingContainer.trailingAnchor)
            ])
        case let .avatar(image, size, cornerRadius):
            leadingContainer.isHidden = false
            let clamped = max(20, size)
            let imageView = UIImageView(image: image ?? UIImage(systemName: "person.crop.circle.fill"))
            imageView.tintColor = ShellColor.textSecondary.uiColor
            imageView.contentMode = .scaleAspectFill
            imageView.clipsToBounds = true
            imageView.layer.cornerRadius = cornerRadius ?? (clamped / 2)
            imageView.translatesAutoresizingMaskIntoConstraints = false
            leadingContainer.addSubview(imageView)
            NSLayoutConstraint.activate([
                imageView.widthAnchor.constraint(equalToConstant: clamped),
                imageView.heightAnchor.constraint(equalToConstant: clamped),
                imageView.topAnchor.constraint(greaterThanOrEqualTo: leadingContainer.topAnchor),
                imageView.bottomAnchor.constraint(lessThanOrEqualTo: leadingContainer.bottomAnchor),
                imageView.centerYAnchor.constraint(equalTo: leadingContainer.centerYAnchor),
                imageView.leadingAnchor.constraint(equalTo: leadingContainer.leadingAnchor),
                imageView.trailingAnchor.constraint(equalTo: leadingContainer.trailingAnchor)
            ])
        case let .custom(view):
            leadingContainer.isHidden = false
            view.translatesAutoresizingMaskIntoConstraints = false
            leadingContainer.addSubview(view)
            NSLayoutConstraint.activate([
                view.topAnchor.constraint(greaterThanOrEqualTo: leadingContainer.topAnchor),
                view.bottomAnchor.constraint(lessThanOrEqualTo: leadingContainer.bottomAnchor),
                view.centerYAnchor.constraint(equalTo: leadingContainer.centerYAnchor),
                view.leadingAnchor.constraint(equalTo: leadingContainer.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: leadingContainer.trailingAnchor)
            ])
        }
    }

    /// 局部替换尾部附件（箭头、开关、勾选或任意自定义视图插槽）
    public func setAccessory(_ accessory: Accessory) {
        trailingContainer.subviews.forEach { $0.removeFromSuperview() }
        toggleControl = nil
        onToggleHandler = nil
        isCheckmarkSelected = false
        customTrailingView = nil

        switch accessory {
        case .none:
            trailingContainer.isHidden = true

        case .disclosure:
            trailingContainer.isHidden = false
            let chevron = UIImageView(image: UIImage(systemName: "chevron.right"))
            chevron.tintColor = ShellColor.textSecondary.uiColor
            chevron.contentMode = .scaleAspectFit
            chevron.translatesAutoresizingMaskIntoConstraints = false
            trailingContainer.addSubview(chevron)
            NSLayoutConstraint.activate([
                chevron.widthAnchor.constraint(equalToConstant: 12),
                chevron.heightAnchor.constraint(equalToConstant: 16),
                chevron.topAnchor.constraint(greaterThanOrEqualTo: trailingContainer.topAnchor),
                chevron.bottomAnchor.constraint(lessThanOrEqualTo: trailingContainer.bottomAnchor),
                chevron.centerYAnchor.constraint(equalTo: trailingContainer.centerYAnchor),
                chevron.leadingAnchor.constraint(equalTo: trailingContainer.leadingAnchor),
                chevron.trailingAnchor.constraint(equalTo: trailingContainer.trailingAnchor)
            ])

        case let .toggle(isOn, onChange):
            trailingContainer.isHidden = false
            let toggle = UISwitch()
            toggle.isOn = isOn
            toggle.onTintColor = ShellColor.brandPrimary.uiColor
            toggle.translatesAutoresizingMaskIntoConstraints = false
            toggle.addTarget(self, action: #selector(handleToggleValueChanged(_:)), for: .valueChanged)
            toggleControl = toggle
            onToggleHandler = onChange
            trailingContainer.addSubview(toggle)
            NSLayoutConstraint.activate([
                toggle.topAnchor.constraint(greaterThanOrEqualTo: trailingContainer.topAnchor),
                toggle.bottomAnchor.constraint(lessThanOrEqualTo: trailingContainer.bottomAnchor),
                toggle.centerYAnchor.constraint(equalTo: trailingContainer.centerYAnchor),
                toggle.leadingAnchor.constraint(equalTo: trailingContainer.leadingAnchor),
                toggle.trailingAnchor.constraint(equalTo: trailingContainer.trailingAnchor)
            ])

        case let .checkmark(isSelected):
            isCheckmarkSelected = isSelected
            checkmarkImageView = nil
            trailingContainer.isHidden = !isSelected
            if isSelected {
                let check = UIImageView(image: UIImage(systemName: "checkmark"))
                check.tintColor = ShellColor.brandPrimary.uiColor
                checkmarkImageView = check
                check.contentMode = .scaleAspectFit
                check.translatesAutoresizingMaskIntoConstraints = false
                trailingContainer.addSubview(check)
                NSLayoutConstraint.activate([
                    check.widthAnchor.constraint(equalToConstant: 18),
                    check.heightAnchor.constraint(equalToConstant: 18),
                    check.topAnchor.constraint(greaterThanOrEqualTo: trailingContainer.topAnchor),
                    check.bottomAnchor.constraint(lessThanOrEqualTo: trailingContainer.bottomAnchor),
                    check.centerYAnchor.constraint(equalTo: trailingContainer.centerYAnchor),
                    check.leadingAnchor.constraint(equalTo: trailingContainer.leadingAnchor),
                    check.trailingAnchor.constraint(equalTo: trailingContainer.trailingAnchor)
                ])
            }

        case let .custom(view):
            customTrailingView = view
            trailingContainer.isHidden = false
            view.translatesAutoresizingMaskIntoConstraints = false
            view.setContentCompressionResistancePriority(.required, for: .horizontal)
            view.setContentHuggingPriority(.required, for: .horizontal)
            trailingContainer.addSubview(view)
            NSLayoutConstraint.activate([
                view.topAnchor.constraint(greaterThanOrEqualTo: trailingContainer.topAnchor),
                view.bottomAnchor.constraint(lessThanOrEqualTo: trailingContainer.bottomAnchor),
                view.centerYAnchor.constraint(equalTo: trailingContainer.centerYAnchor),
                view.leadingAnchor.constraint(equalTo: trailingContainer.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: trailingContainer.trailingAnchor)
            ])
        }
        updateAccessibility()
    }

    /// 供测试或外部调用触发整行点击（与开关事件严格隔离）
    public func triggerRowTap() {
        onTapHandler?()
    }

    /// 供测试或外部代码更新开关并触发一次业务回调（不触发整行点击）
    public func setToggleOn(_ isOn: Bool, animated: Bool = false, notify: Bool = true) {
        guard let toggleControl else { return }
        toggleControl.setOn(isOn, animated: animated)
        updateAccessibility()
        if notify {
            onToggleHandler?(isOn)
        }
    }

    // MARK: - UIGestureRecognizerDelegate（防止开关或尾部按钮误触发整行点击）

    public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        var current: UIView? = touch.view
        while let view = current, view !== self {
            if view is UIControl {
                return false
            }
            current = view.superview
        }
        return true
    }

    // MARK: - 内部搭建与 VoiceOver 聚合

    private func setupLayout() {
        addGestureRecognizer(tapGesture)
        heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true

        titleLabel.numberOfLines = 0
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        subtitleLabel.numberOfLines = 0
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        subtitleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        textStack.axis = .vertical
        textStack.spacing = 3
        textStack.alignment = .fill
        textStack.addArrangedSubview(titleLabel)
        textStack.addArrangedSubview(subtitleLabel)
        textStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textStack.setContentHuggingPriority(.defaultLow, for: .horizontal)

        valueLabel.numberOfLines = 1
        valueLabel.textAlignment = .right
        valueLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        valueLabel.setContentHuggingPriority(.required, for: .horizontal)

        leadingContainer.translatesAutoresizingMaskIntoConstraints = false
        leadingContainer.setContentCompressionResistancePriority(.required, for: .horizontal)
        leadingContainer.setContentHuggingPriority(.required, for: .horizontal)

        trailingContainer.translatesAutoresizingMaskIntoConstraints = false
        trailingContainer.setContentCompressionResistancePriority(.required, for: .horizontal)
        trailingContainer.setContentHuggingPriority(.required, for: .horizontal)

        rootStack.axis = .horizontal
        rootStack.alignment = .center
        rootStack.spacing = ShellMetrics.md
        rootStack.isLayoutMarginsRelativeArrangement = true
        rootStack.insetsLayoutMarginsFromSafeArea = false
        rootStack.directionalLayoutMargins = contentInsets
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        rootStack.addArrangedSubview(leadingContainer)
        rootStack.addArrangedSubview(textStack)
        rootStack.addArrangedSubview(valueLabel)
        rootStack.addArrangedSubview(trailingContainer)

        dividerView.backgroundColor = ShellColor.divider.uiColor
        dividerView.isHidden = !showsDivider
        dividerView.translatesAutoresizingMaskIntoConstraints = false

        addSubview(rootStack)
        addSubview(dividerView)
        NSLayoutConstraint.activate([
            rootStack.topAnchor.constraint(equalTo: topAnchor),
            rootStack.leadingAnchor.constraint(equalTo: leadingAnchor),
            rootStack.trailingAnchor.constraint(equalTo: trailingAnchor),
            rootStack.bottomAnchor.constraint(equalTo: bottomAnchor),

            dividerView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: ShellMetrics.lg),
            dividerView.trailingAnchor.constraint(equalTo: trailingAnchor),
            dividerView.bottomAnchor.constraint(equalTo: bottomAnchor),
            dividerView.heightAnchor.constraint(equalToConstant: 0.5)
        ])
    }

    private func updateAccessibility() {
        var parts: [String] = []
        if let title = titleLabel.text, !title.isEmpty {
            parts.append(title)
        }
        if !subtitleLabel.isHidden, let subtitle = subtitleLabel.text, !subtitle.isEmpty {
            parts.append(subtitle)
        }
        if !valueLabel.isHidden, let value = valueLabel.text, !value.isEmpty {
            parts.append(value)
        }
        if let badge = customTrailingView as? ShellBadge, let badgeLabel = badge.accessibilityLabel, !badgeLabel.isEmpty {
            parts.append(badgeLabel)
        }

        let summary = parts.joined(separator: "，")
        let hasInteractiveTrailing = (toggleControl != nil) || (customTrailingView is UIControl)

        if let toggle = toggleControl {
            // 开关行保留开关本身可聚焦，并同步条目完整语义与当前状态
            isAccessibilityElement = false
            accessibilityLabel = summary
            accessibilityValue = toggle.isOn ? "已开启" : "已关闭"
            toggle.accessibilityLabel = summary
            toggle.accessibilityValue = toggle.isOn ? "已开启" : "已关闭"
        } else if hasInteractiveTrailing {
            isAccessibilityElement = false
            accessibilityLabel = summary
            accessibilityValue = nil
        } else {
            isAccessibilityElement = true
            accessibilityLabel = summary
            accessibilityValue = isCheckmarkSelected ? "已选中" : nil
            var traits: UIAccessibilityTraits = []
            if onTapHandler != nil {
                traits.insert(.button)
            }
            if isCheckmarkSelected {
                traits.insert(.selected)
            }
            accessibilityTraits = traits
        }
    }

    @objc private func handleRowTap() {
        onTapHandler?()
    }

    public func applyShellTheme(_ theme: ShellTheme) {
        if usesDefaultLeadingTint {
            leadingSymbolImageView?.tintColor = theme.brandPrimary
        }
        toggleControl?.onTintColor = theme.brandPrimary
        checkmarkImageView?.tintColor = theme.brandPrimary
    }

    @objc private func handleToggleValueChanged(_ sender: UISwitch) {
        updateAccessibility()
        onToggleHandler?(sender.isOn)
    }
}
