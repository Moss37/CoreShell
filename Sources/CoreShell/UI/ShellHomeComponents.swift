import UIKit

/// Stable IDs let callers update content without losing the selected banner.
public struct ShellHomeItem: Identifiable {
    public enum Artwork {
        case image(UIImage)
        case remote(URL, placeholder: UIImage? = nil)
        case symbol(String)
    }

    public let id: String
    public var title: String
    public var artwork: Artwork?
    public var badge: String?
    public var accessibilityLabel: String?

    public init(id: String, title: String, artwork: Artwork? = nil, badge: String? = nil,
                accessibilityLabel: String? = nil) {
        self.id = id
        self.title = title
        self.artwork = artwork
        self.badge = badge
        self.accessibilityLabel = accessibilityLabel
    }
}

@MainActor
private final class HomeArtworkView: UIView, ShellThemeUpdatable {
    private let imageView: ShellImageView
    private var url: URL?
    private var placeholder: UIImage?
    private var loadedSize: CGSize = .zero

    init(_ artwork: ShellHomeItem.Artwork?, mode: UIView.ContentMode, pipeline: ShellImagePipeline) {
        imageView = ShellImageView(contentMode: mode, pipeline: pipeline)
        super.init(frame: .zero)
        imageView.backgroundColor = .clear
        imageView.tintColor = ShellColor.brandPrimary.uiColor
        switch artwork {
        case let .image(image): imageView.image = image
        case let .symbol(name): imageView.image = UIImage(systemName: name)
        case let .remote(source, preview):
            url = source
            placeholder = preview
            imageView.image = preview
        case nil: break
        }
        addSubview(imageView)
    }

    required init?(coder: NSCoder) { fatalError("Unsupported") }

    func applyShellTheme(_ theme: ShellTheme) {
        imageView.tintColor = theme.brandPrimary
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        imageView.frame = bounds
        guard let url, bounds.width > 0, bounds.height > 0, bounds.size != loadedSize else { return }
        loadedSize = bounds.size
        imageView.setImage(url: url, placeholder: imageView.image ?? placeholder)
    }
}

/// The entire tile is one accessible button. A content builder supplies its visual appearance.
@MainActor
private final class HomeTile: UIButton {
    init(item: ShellHomeItem, content: UIView, action: @escaping @MainActor () -> Void) {
        super.init(frame: .zero)
        accessibilityLabel = item.accessibilityLabel ?? [item.title, item.badge].compactMap { $0 }.joined(separator: "，")
        accessibilityIdentifier = item.id
        content.isUserInteractionEnabled = false
        content.accessibilityElementsHidden = true
        addSubview(content)
        content.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: topAnchor), content.bottomAnchor.constraint(equalTo: bottomAnchor),
            content.leadingAnchor.constraint(equalTo: leadingAnchor), content.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
        addAction(UIAction { _ in action() }, for: .touchUpInside)
    }

    required init?(coder: NSCoder) { fatalError("Unsupported") }
}

/// Paged promotional banners. Supply a width; height defaults to 160 points.
@MainActor
public final class ShellBannerView: UIView, UIScrollViewDelegate {
    public struct Configuration {
        public var height: CGFloat = 160
        public var cornerRadius: CGFloat = 12
        public var showsPageIndicator = true
        /// Set to nil for manual paging. Auto-advance wraps from the last page to the first.
        public var autoAdvanceInterval: TimeInterval? = nil
        public init() {}
    }

    public private(set) var currentIndex = 0
    public private(set) var items: [ShellHomeItem] = []
    public var onSelect: ((ShellHomeItem) -> Void)?
    public var onPageChange: ((Int) -> Void)?
    /// Hosts can pause while a page is covered or a list cell is offscreen.
    public var isAutoAdvancePaused = false {
        didSet { restartTimer() }
    }
    private let settings: Configuration
    private let pipeline: ShellImagePipeline
    private let builder: ((ShellHomeItem) -> UIView)?
    private let scroll = UIScrollView()
    private let indicator = UIPageControl()
    private var tiles: [UIView] = []
    private var timer: Timer?
    private var previousWidth: CGFloat = 0

    public init(configuration: Configuration = .init(), pipeline: ShellImagePipeline = .shared,
                content: ((ShellHomeItem) -> UIView)? = nil) {
        settings = configuration
        self.pipeline = pipeline
        builder = content
        super.init(frame: .zero)
        clipsToBounds = true
        layer.cornerRadius = configuration.cornerRadius
        scroll.isPagingEnabled = true
        scroll.showsHorizontalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.delegate = self
        addSubview(scroll)
        addSubview(indicator)
        indicator.addTarget(self, action: #selector(indicatorChanged), for: .valueChanged)
        for name in [UIScene.didActivateNotification, UIScene.willDeactivateNotification,
                     UIAccessibility.reduceMotionStatusDidChangeNotification, UIAccessibility.voiceOverStatusDidChangeNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(environmentChanged(_:)), name: name, object: nil)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Unsupported") }

    public override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: items.isEmpty ? 0 : max(1, settings.height))
    }

    public func setItems(_ newItems: [ShellHomeItem]) {
        let oldID = items.indices.contains(currentIndex) ? items[currentIndex].id : nil
        stopTimer()
        scroll.setContentOffset(scroll.contentOffset, animated: false)
        tiles.forEach { $0.removeFromSuperview() }
        items = newItems
        currentIndex = newItems.firstIndex { $0.id == oldID } ?? 0
        tiles = items.map { item in
            let tile = HomeTile(item: item, content: builder?(item) ?? defaultContent(item)) { [weak self] in
                self?.onSelect?(item)
            }
            scroll.addSubview(tile)
            return tile
        }
        indicator.numberOfPages = items.count
        indicator.currentPage = currentIndex
        indicator.isHidden = !settings.showsPageIndicator || items.count < 2
        scroll.isScrollEnabled = items.count > 1
        previousWidth = 0
        invalidateIntrinsicContentSize()
        setNeedsLayout()
        restartTimer()
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        scroll.frame = bounds
        for (index, tile) in tiles.enumerated() {
            tile.frame = CGRect(x: CGFloat(index) * bounds.width, y: 0, width: bounds.width, height: bounds.height)
        }
        scroll.contentSize = CGSize(width: CGFloat(items.count) * bounds.width, height: bounds.height)
        if previousWidth != bounds.width {
            previousWidth = bounds.width
            scroll.setContentOffset(CGPoint(x: CGFloat(currentIndex) * bounds.width, y: 0), animated: false)
        }
        indicator.frame = CGRect(x: 0, y: max(0, bounds.height - 32), width: bounds.width, height: 32)
    }

    public func selectPage(_ index: Int, animated: Bool = true) {
        guard items.indices.contains(index) else { return }
        updatePage(index)
        scroll.setContentOffset(CGPoint(x: CGFloat(index) * bounds.width, y: 0),
                                animated: animated && !UIAccessibility.isReduceMotionEnabled)
        restartTimer()
    }

    private func updatePage(_ index: Int) {
        guard currentIndex != index else { return }
        currentIndex = index
        indicator.currentPage = index
        onPageChange?(index)
    }

    private func settle() {
        if bounds.width > 0, !items.isEmpty {
            updatePage(min(items.count - 1, max(0, Int((scroll.contentOffset.x / bounds.width).rounded()))))
        }
        restartTimer()
    }

    public func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { stopTimer() }
    public func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { settle() }
    public func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { settle() }
    }
    public override var isHidden: Bool {
        didSet { restartTimer() }
    }
    public override func didMoveToWindow() { super.didMoveToWindow(); restartTimer() }
    @objc private func indicatorChanged() { selectPage(indicator.currentPage) }

    @objc private func environmentChanged(_ notification: Notification) {
        if let scene = notification.object as? UIScene, scene !== window?.windowScene { return }
        if notification.name == UIScene.willDeactivateNotification { stopTimer() } else { restartTimer() }
    }

    private func stopTimer() { timer?.invalidate(); timer = nil }
    private func restartTimer() {
        stopTimer()
        guard let interval = settings.autoAdvanceInterval, interval.isFinite, interval > 0,
              items.count > 1, window?.windowScene?.activationState == .foregroundActive,
              !isAutoAdvancePaused, !isHidden, !scroll.isDragging, !scroll.isDecelerating,
              !UIAccessibility.isReduceMotionEnabled, !UIAccessibility.isVoiceOverRunning else { return }
        timer = Timer.scheduledTimer(timeInterval: max(1, interval), target: self,
                                     selector: #selector(advance), userInfo: nil, repeats: false)
    }

    @objc private func advance() {
        guard items.count > 1 else { return }
        selectPage((currentIndex + 1) % items.count, animated: currentIndex + 1 < items.count)
    }

    private func defaultContent(_ item: ShellHomeItem) -> UIView {
        let image = HomeArtworkView(item.artwork, mode: .scaleAspectFill, pipeline: pipeline)
        image.backgroundColor = ShellColor.bgSurface.uiColor
        let label = ShellLabel(style: .title2)
        label.text = item.title
        label.textColor = .white
        label.backgroundColor = UIColor.black.withAlphaComponent(0.65)
        label.numberOfLines = 2
        image.addSubview(label)
        label.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: image.leadingAnchor, constant: 12),
            label.trailingAnchor.constraint(lessThanOrEqualTo: image.trailingAnchor, constant: -12),
            label.bottomAnchor.constraint(equalTo: image.bottomAnchor, constant: settings.showsPageIndicator ? -32 : -12)
        ])
        return image
    }
}

/// A self-sizing shortcut grid. The last row preserves the same column widths as full rows.
@MainActor
public final class ShellShortcutGrid: UIView {
    public struct Configuration {
        /// Number of columns (1...12).
        public var columns = 4
        public var columnSpacing: CGFloat = 8
        public var rowSpacing: CGFloat = 12
        public var iconSize: CGFloat = 32
        public var contentInsets: NSDirectionalEdgeInsets = .zero
        public init() {}
    }

    public var onSelect: ((ShellHomeItem) -> Void)?
    public private(set) var items: [ShellHomeItem] = []
    private let rows = UIStackView()
    private let settings: Configuration
    private let pipeline: ShellImagePipeline
    private let builder: ((ShellHomeItem) -> UIView)?
    private var emptyHeight: NSLayoutConstraint!

    public init(configuration: Configuration = .init(), pipeline: ShellImagePipeline = .shared,
                content: ((ShellHomeItem) -> UIView)? = nil) {
        settings = configuration
        self.pipeline = pipeline
        builder = content
        super.init(frame: .zero)
        rows.axis = .vertical
        rows.spacing = max(0, configuration.rowSpacing)
        rows.isLayoutMarginsRelativeArrangement = true
        rows.insetsLayoutMarginsFromSafeArea = false
        rows.directionalLayoutMargins = .zero
        addSubview(rows)
        rows.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            rows.leadingAnchor.constraint(equalTo: leadingAnchor), rows.trailingAnchor.constraint(equalTo: trailingAnchor),
            rows.topAnchor.constraint(equalTo: topAnchor), rows.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        emptyHeight = heightAnchor.constraint(equalToConstant: 0)
        emptyHeight.priority = .defaultHigh
        emptyHeight.isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Unsupported") }

    public func setItems(_ newItems: [ShellHomeItem]) {
        rows.arrangedSubviews.forEach { $0.removeFromSuperview() }
        items = newItems
        emptyHeight.isActive = items.isEmpty
        rows.directionalLayoutMargins = items.isEmpty ? .zero : settings.contentInsets
        let columns = min(12, max(1, settings.columns))
        for start in stride(from: 0, to: items.count, by: columns) {
            let row = UIStackView()
            row.axis = .horizontal
            row.distribution = .fillEqually
            row.spacing = max(0, settings.columnSpacing)
            for column in 0..<columns {
                guard column < items.count - start else {
                    row.addArrangedSubview(UIView())
                    continue
                }
                let item = items[start + column]
                let tile = HomeTile(item: item, content: builder?(item) ?? defaultContent(item)) { [weak self] in
                    self?.onSelect?(item)
                }
                tile.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
                row.addArrangedSubview(tile)
            }
            rows.addArrangedSubview(row)
        }
    }

    private func defaultContent(_ item: ShellHomeItem) -> UIView {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 4
        let icon = HomeArtworkView(item.artwork, mode: .scaleAspectFit, pipeline: pipeline)
        let iconSize = max(1, settings.iconSize)
        icon.widthAnchor.constraint(equalToConstant: iconSize).isActive = true
        icon.heightAnchor.constraint(equalToConstant: iconSize).isActive = true
        stack.addArrangedSubview(icon)
        let title = ShellLabel(style: .caption)
        title.text = item.title
        title.textAlignment = .center
        title.numberOfLines = 2
        stack.addArrangedSubview(title)
        if let text = item.badge, !text.isEmpty {
            let badge = ShellBadge(content: .text(text))
            badge.attach(to: icon, position: .topTrailing(offset: CGPoint(x: 4, y: -2)))
        }
        return stack
    }
}
