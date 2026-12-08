import ImageIO
import UIKit

// MARK: - ShellLabel

@MainActor
public final class ShellLabel: UILabel {
    public init(style: ShellFont = .body, color: ShellColor = .textPrimary) {
        super.init(frame: .zero)
        self.font = style.font()
        self.textColor = color.uiColor
        self.adjustsFontForContentSizeCategory = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Unsupported") }
}

// MARK: - ShellButton

public enum ShellButtonVariant: Sendable {
    case primary
    case secondary
    case ghost
    case danger
}

@MainActor
public final class ShellButton: UIButton, ShellThemeUpdatable {
    private let variant: ShellButtonVariant
    private var tapHandler: (@MainActor () -> Void)?
    private var lastTapDate: Date = .distantPast
    private let throttleInterval: TimeInterval
    private let indicator = UIActivityIndicatorView(style: .medium)
    private var storedTitle: String?

    public var isLoading: Bool = false {
        didSet { updateLoadingState() }
    }

    public init(
        _ title: String,
        variant: ShellButtonVariant = .primary,
        throttleInterval: TimeInterval = 0.5
    ) {
        self.variant = variant
        self.throttleInterval = throttleInterval
        self.storedTitle = title
        super.init(frame: .zero)

        setTitle(title, for: .normal)
        titleLabel?.font = ShellFont.title2.font()
        layer.cornerRadius = ShellMetrics.radiusMd
        var config = UIButton.Configuration.plain()
        config.contentInsets = NSDirectionalEdgeInsets(
            top: ShellMetrics.md,
            leading: ShellMetrics.lg,
            bottom: ShellMetrics.md,
            trailing: ShellMetrics.lg
        )
        config.title = title
        self.configuration = config
        applyVariant(variant)

        indicator.hidesWhenStopped = true
        addSubview(indicator)
        indicator.shell.centerInSuperview()

        addTarget(self, action: #selector(handleTouchUpInside), for: .touchUpInside)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Unsupported") }

    public func onTap(_ handler: @escaping @MainActor () -> Void) {
        self.tapHandler = handler
    }

    @objc private func handleTouchUpInside() {
        let now = Date()
        guard !isLoading, now.timeIntervalSince(lastTapDate) >= throttleInterval else { return }
        lastTapDate = now
        tapHandler?()
    }

    public func applyShellTheme(_ theme: ShellTheme) {
        applyVariant(variant)
    }

    private func applyVariant(_ variant: ShellButtonVariant) {
        var config = self.configuration ?? UIButton.Configuration.plain()
        switch variant {
        case .primary:
            backgroundColor = ShellColor.brandPrimary.uiColor
            config.baseForegroundColor = ShellColor.textOnBrand.uiColor
            setTitleColor(ShellColor.textOnBrand.uiColor, for: .normal)
            indicator.color = ShellColor.textOnBrand.uiColor
        case .secondary:
            backgroundColor = ShellColor.bgSurface.uiColor
            config.baseForegroundColor = ShellColor.brandPrimary.uiColor
            setTitleColor(ShellColor.brandPrimary.uiColor, for: .normal)
            layer.borderWidth = 1
            layer.borderColor = ShellColor.brandPrimary.uiColor.resolvedColor(with: traitCollection).cgColor
            indicator.color = ShellColor.brandPrimary.uiColor
        case .ghost:
            backgroundColor = .clear
            config.baseForegroundColor = ShellColor.brandPrimary.uiColor
            setTitleColor(ShellColor.brandPrimary.uiColor, for: .normal)
            indicator.color = ShellColor.brandPrimary.uiColor
        case .danger:
            backgroundColor = ShellColor.statusError.uiColor
            config.baseForegroundColor = .white
            setTitleColor(.white, for: .normal)
            indicator.color = .white
        }
        self.configuration = config
    }

    private func updateLoadingState() {
        isEnabled = !isLoading
        if isLoading {
            setTitle("", for: .normal)
            indicator.startAnimating()
        } else {
            setTitle(storedTitle, for: .normal)
            indicator.stopAnimating()
        }
    }
}

// MARK: - ShellCard (独立背景/阴影层 + 内嵌 ShellStack)

@MainActor
open class ShellCard: UIView {
    private let surfaceView = UIView()
    public let contentStack: ShellStack

    public init(
        spacing: CGFloat = ShellMetrics.md,
        insets: UIEdgeInsets = UIEdgeInsets(
            top: ShellMetrics.lg,
            left: ShellMetrics.lg,
            bottom: ShellMetrics.lg,
            right: ShellMetrics.lg
        ),
        cornerRadius: CGFloat = ShellMetrics.radiusMd,
        elevated: Bool = false
    ) {
        self.contentStack = ShellStack(axis: .vertical, spacing: spacing, insets: insets)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        surfaceView.backgroundColor = ShellColor.bgSurface.uiColor
        surfaceView.layer.cornerRadius = cornerRadius
        surfaceView.layer.borderWidth = 0.5
        surfaceView.layer.borderColor = ShellColor.divider.uiColor.cgColor
        surfaceView.clipsToBounds = true
        addSubview(surfaceView)
        surfaceView.shell.pinEdges(to: self)

        surfaceView.addSubview(contentStack)
        contentStack.shell.pinEdges(to: surfaceView)

        if elevated {
            layer.shadowColor = UIColor.black.cgColor
            layer.shadowOpacity = 0.08
            layer.shadowOffset = CGSize(width: 0, height: 2)
            layer.shadowRadius = 8
        }
    }

    public convenience init(spacing: CGFloat = ShellMetrics.md, padding: CGFloat) {
        self.init(
            spacing: spacing,
            insets: UIEdgeInsets(top: padding, left: padding, bottom: padding, right: padding)
        )
    }

    @available(*, unavailable)
    required public init?(coder: NSCoder) { fatalError("Unsupported") }

    @discardableResult
    public func add(_ views: [UIView]) -> Self {
        contentStack.add(views)
        return self
    }

    public func addArrangedSubviews(_ views: [UIView]) {
        contentStack.add(views)
    }

    public func setArrangedView(_ view: UIView, hidden: Bool, animated: Bool = true) {
        contentStack.setArrangedView(view, hidden: hidden, animated: animated)
    }

    public func removeArranged(_ view: UIView) {
        contentStack.removeArranged(view)
    }
}

// MARK: - ShellInput

@MainActor
public final class ShellInput: UIView {
    public let titleLabel = ShellLabel(style: .caption, color: .textSecondary)
    public let textField = UITextField()
    public let errorLabel = ShellLabel(style: .caption, color: .statusError)
    private var validator: ((String) -> String?)?

    public init(title: String = "", placeholder: String? = nil, isSecure: Bool = false) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        titleLabel.text = title
        titleLabel.isHidden = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        textField.placeholder = placeholder
        textField.font = ShellFont.body.font()
        textField.clearButtonMode = .whileEditing
        textField.borderStyle = .roundedRect
        textField.isSecureTextEntry = isSecure
        errorLabel.isHidden = true

        let stack = ShellStack(axis: .vertical, spacing: ShellMetrics.xs)
        stack.add([titleLabel, textField, errorLabel])
        addSubview(stack)
        stack.shell.pinEdges(to: self)

        textField.addTarget(self, action: #selector(textDidChange), for: .editingChanged)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Unsupported") }

    public func setValidator(_ validator: @escaping (String) -> String?) {
        self.validator = validator
    }

    @discardableResult
    public func validate() -> Bool {
        let message = validator?(textField.text.orEmpty)
        errorLabel.text = message
        errorLabel.isHidden = (message == nil)
        return message == nil
    }

    @objc private func textDidChange() {
        _ = validate()
    }
}

// MARK: - ShellImageView (零第三方依赖 + ImageIO 下采样防 OOM)

@MainActor
public final class ShellImageView: UIImageView {
    private var loadTask: Task<Void, Never>?
    private let pipeline: ShellImagePipeline

    public init(
        cornerRadius: CGFloat = 0,
        contentMode: UIView.ContentMode = .scaleAspectFill,
        pipeline: ShellImagePipeline? = nil
    ) {
        self.pipeline = pipeline.or(Shell.images)
        super.init(frame: .zero)
        self.contentMode = contentMode
        self.clipsToBounds = true
        self.layer.cornerRadius = cornerRadius
        self.backgroundColor = ShellColor.bgSurface.uiColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Unsupported") }

    deinit {
        loadTask?.cancel()
    }

    public func setImage(url: URL?, placeholder: UIImage? = nil) {
        setImage(url: url, placeholder: placeholder, transform: nil)
    }

    public func setImage(url: URL?, placeholder: UIImage? = nil, transform: ShellImageTransform?) {
        loadTask?.cancel()
        self.image = placeholder
        guard let url else { return }

        let targetDimension = max(bounds.width, bounds.height, 120) * (window?.screen.scale).or(2.0)
        let activePipeline = self.pipeline
        loadTask = Task { @MainActor [weak self] in
            let image: UIImage?
            if let transform {
                image = await activePipeline.loadImage(url: url, transform: transform)
            } else {
                image = await activePipeline.loadImage(url: url, maxPixelSize: targetDimension)
            }
            guard !Task.isCancelled, let image else { return }
            self?.image = image
        }
    }
}

// MARK: - ShellListView (CompositionalLayout + DiffableDataSource)

@MainActor
public final class ShellListView<Section: Hashable & Sendable, Item: Hashable & Sendable>: UIView {
    public let collectionView: UICollectionView
    private var diffableDataSource: UICollectionViewDiffableDataSource<Section, Item>!
    private var refreshHandler: (@MainActor () -> Void)?
    private lazy var refreshControl: UIRefreshControl = {
        let control = UIRefreshControl()
        control.addTarget(self, action: #selector(handlePullToRefresh), for: .valueChanged)
        return control
    }()

    public init(
        configuration: UICollectionLayoutListConfiguration = .init(appearance: .insetGrouped),
        cellProvider: @escaping @MainActor (UICollectionView, IndexPath, Item) -> UICollectionViewCell?
    ) {
        let layout = UICollectionViewCompositionalLayout.list(using: configuration)
        self.collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        super.init(frame: .zero)

        addSubview(collectionView)
        collectionView.shell.pinEdges(to: self)

        self.diffableDataSource = UICollectionViewDiffableDataSource<Section, Item>(
            collectionView: collectionView,
            cellProvider: cellProvider
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Unsupported") }

    public func setRefreshHandler(_ handler: (@MainActor () -> Void)?) {
        self.refreshHandler = handler
        collectionView.refreshControl = handler == nil ? nil : refreshControl
    }

    public func endRefreshing() {
        if refreshControl.isRefreshing {
            refreshControl.endRefreshing()
        }
    }

    @objc private func handlePullToRefresh() {
        refreshHandler?()
    }

    public func apply(sections: [(Section, [Item])], animatingDifferences: Bool = true) {
        var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
        for (section, items) in sections {
            snapshot.appendSections([section])
            snapshot.appendItems(items, toSection: section)
        }
        diffableDataSource.apply(snapshot, animatingDifferences: animatingDifferences)
    }
}
