import ObjectiveC
import UIKit

/// 上拉加载更多状态（对标 MJRefreshAutoNormalFooter，并扩展分页失败重试态）
public enum ShellRefreshFooterState: Equatable, Sendable {
    /// 普通闲置状态（点击或上拉加载更多）
    case idle
    /// 正在加载更多状态（正在加载更多的数据...）
    case refreshing
    /// 全部数据加载完毕（已经全部加载完毕）
    case noMoreData
    /// 本页加载失败（保留前序页内容并支持点击重试本页）
    case failed(message: String)
}

/// 参考 MJRefresh (`MJRefreshFooter` / `MJRefreshAutoNormalFooter` / `MJRefreshAutoGifFooter`) 的纯 UIKit 可继承上拉加载基类：
/// - **开箱即用**：默认自带菊花 + 状态文案 + 失败“重试本页”按钮，支持点击触发与触底自动触发
/// - **轻量定制**：支持 `setTitle(_:for:)`、`setImages(_:duration:for:)`（序列帧/GIF 风格）、`setCustomContentView(_:)`、`isStateLabelHidden` 与 `onStateChange`
/// - **完全自定义（继承重写）**：支持子类继承并重写 `prepare()`、`placeSubviews()`、`stateDidChange(from:to:)`、`scrollViewContentOffsetDidChange(_:)`
@MainActor
open class ShellRefreshFooter: UIView {
    public static let defaultHeight: CGFloat = 44

    public private(set) var state: ShellRefreshFooterState = .idle
    public var isRefreshing: Bool { state == .refreshing }
    public private(set) weak var scrollView: UIScrollView?

    /// 加载更多尾部高度（默认 44pt，对标 MJRefreshFooterHeight）
    public let footerHeight: CGFloat
    /// 是否在滚动到底部时自动触发加载（默认开启，对标 automaticallyRefresh）
    public var isAutomaticallyRefresh: Bool = true
    /// 当底部控件露出多少比例时自动触发加载（默认 1.0，范围 0...1）
    public var triggerAutomaticallyRefreshPercent: CGFloat = 1.0
    /// 列表内容为空（`contentSize.height <= 0`）时是否自动隐藏（默认开启）
    public var isAutomaticallyHidden: Bool = true {
        didSet { updatePositionAndVisibility() }
    }
    /// 是否隐藏默认状态文案
    public var isStateLabelHidden: Bool = false {
        didSet {
            stateLabel.isHidden = isStateLabelHidden
            onVisibilityOrStateChange?()
        }
    }
    /// 刷新态最短停留时长（默认 0.3s），避免极快回调时加载菊花一闪而过
    public var minimumRefreshingDuration: TimeInterval = 0.3

    public var onLoadMore: (@MainActor () -> Void)?
    public var onRetry: (@MainActor () -> Void)?
    public var onStateChange: (@MainActor (_ oldState: ShellRefreshFooterState, _ newState: ShellRefreshFooterState) -> Void)?

    public let stateLabel = UILabel()
    public let activityIndicator = UIActivityIndicatorView(style: .medium)
    public let retryButton = ShellButton("重试本页", variant: .secondary)
    /// 序列帧动画视图（通过 `setImages(_:duration:for:)` 自动启用，对标 `MJRefreshAutoGifFooter.gifView`）
    public let gifImageView = UIImageView()

    private let defaultContentRow = UIStackView()
    private weak var customContentView: UIView?

    internal private(set) var idleTitle: String = "点击或上拉加载更多"
    internal private(set) var refreshingTitle: String = "正在加载更多的数据..."
    internal private(set) var noMoreDataTitle: String = "已经全部加载完毕"

    private var idleImages: [UIImage] = []
    private var refreshingImages: [UIImage] = []
    private var refreshingImagesDuration: TimeInterval = 0.4

    private var contentSizeObservation: NSKeyValueObservation?
    private var contentOffsetObservation: NSKeyValueObservation?
    private var panStateObservation: NSKeyValueObservation?
    private var extraAppliedInsetBottom: CGFloat = 0
    private var loadSessionID: UInt64 = 0
    private var refreshingStartedAt: Date?
    private var pendingEndTask: Task<Void, Never>?
    private var isManuallyHidden: Bool = false
    /// 当被 `UICollectionView` 原生 Section Footer 托管时，由 Layout 原生负责位置与尺寸，不再接管 `frame` 与 `contentInset.bottom`
    internal var isEmbeddedInSupplementaryView: Bool = false
    internal var onVisibilityOrStateChange: (@MainActor () -> Void)?

    public init(
        height: CGFloat = ShellRefreshFooter.defaultHeight,
        onLoadMore: (@MainActor () -> Void)? = nil
    ) {
        self.footerHeight = max(36, height)
        self.onLoadMore = onLoadMore
        super.init(frame: CGRect(x: 0, y: 0, width: 0, height: max(36, height)))
        prepare()
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        addGestureRecognizer(tap)
        stateDidChange(from: .idle, to: .idle)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: - 公开自定义接口（对标 MJRefreshAutoNormalFooter / MJRefreshAutoGifFooter）

    public func setTitle(_ title: String, for state: ShellRefreshFooterState) {
        switch state {
        case .idle:
            idleTitle = title
        case .refreshing:
            refreshingTitle = title
        case .noMoreData:
            noMoreDataTitle = title
        case .failed:
            break
        }
        applyAppearance(for: self.state)
        onVisibilityOrStateChange?()
    }

    /// 配置序列帧图片（对标 `MJRefreshAutoGifFooter.setImages(_:duration:for:)`）
    public func setImages(_ images: [UIImage], duration: TimeInterval? = nil, for state: ShellRefreshFooterState) {
        switch state {
        case .idle:
            idleImages = images
        case .refreshing:
            refreshingImages = images
            refreshingImagesDuration = duration ?? (TimeInterval(max(1, images.count)) * 0.1)
        case .noMoreData, .failed:
            break
        }
        applyAppearance(for: self.state)
        onVisibilityOrStateChange?()
    }

    /// 零子类快速替换整个内容视图；传 `nil` 恢复默认样式
    public func setCustomContentView(_ view: UIView?) {
        customContentView?.removeFromSuperview()
        customContentView = view
        defaultContentRow.isHidden = (view != nil)
        guard let view else { return }
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: topAnchor),
            view.leadingAnchor.constraint(equalTo: leadingAnchor),
            view.trailingAnchor.constraint(equalTo: trailingAnchor),
            view.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    /// 供自定义子类或自定义按钮直接触发重试
    public func triggerRetry() {
        if let onRetry {
            beginRefreshing(triggerCallback: false)
            onRetry()
        } else {
            beginRefreshing(triggerCallback: true)
        }
    }

    /// 显式控制 Footer 隐藏（例如列表无数据或未开启分页时），同步回收底部 contentInset 增量
    public func setManuallyHidden(_ hidden: Bool) {
        guard isManuallyHidden != hidden else { return }
        isManuallyHidden = hidden
        if isEmbeddedInSupplementaryView {
            isHidden = hidden
            onVisibilityOrStateChange?()
            return
        }
        updatePositionAndVisibility()
    }

    // MARK: - 子类重写钩子（对标 MJRefreshComponent / MJRefreshFooter）

    /// 初始化配置与子视图搭建。子类重写时：调用 `super.prepare()` 保留默认样式；不调用则获得完全空白画布
    open func prepare() {
        setupDefaultSubviews()
    }

    /// 子视图布局钩子（在 `layoutSubviews()` 中自动调用）
    open func placeSubviews() {}

    /// 状态切换钩子（默认更新自带菊花/序列帧/文案/重试按钮，并通知 `onStateChange`）
    open func stateDidChange(from oldState: ShellRefreshFooterState, to newState: ShellRefreshFooterState) {
        applyAppearance(for: newState)
        onStateChange?(oldState, newState)
    }

    /// `scrollView.contentOffset` 变化钩子（供子类监听）
    open func scrollViewContentOffsetDidChange(_ contentOffset: CGPoint) {}

    /// `scrollView.contentSize` 变化钩子（供子类监听）
    open func scrollViewContentSizeDidChange(_ contentSize: CGSize) {}

    open override func tintColorDidChange() {
        super.tintColorDidChange()
        activityIndicator.color = tintColor
    }

    open override func willMove(toSuperview newSuperview: UIView?) {
        super.willMove(toSuperview: newSuperview)
        detachObserversAndRestoreInset()

        guard !isEmbeddedInSupplementaryView else {
            self.scrollView = nil
            return
        }

        guard let scrollView = newSuperview as? UIScrollView else {
            self.scrollView = nil
            return
        }

        self.scrollView = scrollView
        autoresizingMask = [.flexibleWidth]
        attachObservers(to: scrollView)
        updatePositionAndVisibility()
    }

    open override func layoutSubviews() {
        super.layoutSubviews()
        if !isEmbeddedInSupplementaryView {
            updateFrameToContentBottom()
        }
        placeSubviews()
    }

    // MARK: - 主动控制分页加载状态（对标 MJRefreshFooter）

    public func beginRefreshing(triggerCallback: Bool = true) {
        guard state != .refreshing, state != .noMoreData else { return }
        let oldState = state
        pendingEndTask?.cancel()
        pendingEndTask = nil
        loadSessionID &+= 1
        refreshingStartedAt = Date()
        state = .refreshing
        stateDidChange(from: oldState, to: .refreshing)
        updatePositionAndVisibility()
        if triggerCallback {
            onLoadMore?()
        }
    }

    public func endRefreshing(animated: Bool = true) {
        scheduleTransition(to: .idle, animated: animated)
    }

    public func endRefreshingWithNoMoreData(animated: Bool = true) {
        scheduleTransition(to: .noMoreData, animated: animated)
    }

    public func endRefreshingWithError(_ message: String, animated: Bool = true) {
        scheduleTransition(to: .failed(message: message), animated: animated)
    }

    public func resetNoMoreData() {
        let oldState = state
        pendingEndTask?.cancel()
        pendingEndTask = nil
        refreshingStartedAt = nil
        state = .idle
        stateDidChange(from: oldState, to: .idle)
        updatePositionAndVisibility()
    }

    internal func syncConfiguration(from source: ShellRefreshFooter) {
        isStateLabelHidden = source.isStateLabelHidden
        idleTitle = source.idleTitle
        refreshingTitle = source.refreshingTitle
        noMoreDataTitle = source.noMoreDataTitle
        idleImages = source.idleImages
        refreshingImages = source.refreshingImages
        refreshingImagesDuration = source.refreshingImagesDuration
        onLoadMore = source.onLoadMore
        onRetry = source.onRetry
        onStateChange = source.onStateChange
    }

    private func scheduleTransition(to targetState: ShellRefreshFooterState, animated: Bool) {
        if state == .refreshing, animated, minimumRefreshingDuration > 0, let startedAt = refreshingStartedAt {
            let elapsed = Date().timeIntervalSince(startedAt)
            let remaining = minimumRefreshingDuration - elapsed
            if remaining > 0.01 {
                pendingEndTask?.cancel()
                let sessionID = loadSessionID
                pendingEndTask = Task { @MainActor [weak self] in
                    let nanoseconds = UInt64(max(0, remaining) * 1_000_000_000)
                    try? await Task.sleep(nanoseconds: nanoseconds)
                    guard !Task.isCancelled, let self else { return }
                    guard self.loadSessionID == sessionID, self.state == .refreshing else { return }
                    self.applyImmediateState(targetState)
                }
                return
            }
        }
        applyImmediateState(targetState)
    }

    private func applyImmediateState(_ targetState: ShellRefreshFooterState) {
        let oldState = state
        pendingEndTask?.cancel()
        pendingEndTask = nil
        refreshingStartedAt = nil
        state = targetState
        stateDidChange(from: oldState, to: targetState)
        updatePositionAndVisibility()
    }

    // MARK: - KVO 同步监听（紧贴 contentSize.height + 自动触底加载）

    private func attachObservers(to scrollView: UIScrollView) {
        contentSizeObservation = scrollView.observe(\.contentSize, options: [.new]) { [weak self] _, _ in
            Self.performOnMainSync {
                guard let self, let scrollView = self.scrollView else { return }
                self.updatePositionAndVisibility()
                self.scrollViewContentSizeDidChange(scrollView.contentSize)
            }
        }
        contentOffsetObservation = scrollView.observe(\.contentOffset, options: [.new]) { [weak self] _, _ in
            Self.performOnMainSync {
                self?.handleScrollViewContentOffsetDidChange()
            }
        }
        panStateObservation = scrollView.panGestureRecognizer.observe(\.state, options: [.new]) { [weak self] _, _ in
            Self.performOnMainSync {
                self?.handlePanGestureStateDidChange()
            }
        }
    }

    private nonisolated static func performOnMainSync(_ work: @MainActor @escaping @Sendable () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated(work)
        } else {
            DispatchQueue.main.async {
                MainActor.assumeIsolated(work)
            }
        }
    }

    private func detachObserversAndRestoreInset() {
        pendingEndTask?.cancel()
        pendingEndTask = nil
        refreshingStartedAt = nil

        contentSizeObservation?.invalidate()
        contentSizeObservation = nil
        contentOffsetObservation?.invalidate()
        contentOffsetObservation = nil
        panStateObservation?.invalidate()
        panStateObservation = nil

        restoreBottomInsetIfNeeded()
    }

    internal func updatePositionAndVisibility() {
        if isEmbeddedInSupplementaryView {
            isHidden = isManuallyHidden
            onVisibilityOrStateChange?()
            return
        }
        guard let scrollView else { return }
        updateFrameToContentBottom()

        let hasContent = resolvedContentBottomY(for: scrollView) > 0.5
        let shouldHide = isManuallyHidden || (isAutomaticallyHidden && !hasContent)
        isHidden = shouldHide

        if shouldHide {
            restoreBottomInsetIfNeeded()
        } else {
            applyBottomInsetIfNeeded()
        }
    }

    internal func updateFrameToContentBottom(knownLastCellMaxY: CGFloat? = nil) {
        guard let scrollView else { return }
        let targetY = resolvedContentBottomY(for: scrollView, knownLastCellMaxY: knownLastCellMaxY)
        let targetWidth = scrollView.bounds.width
        if abs(frame.origin.y - targetY) > 0.5
            || abs(frame.width - targetWidth) > 0.5
            || abs(frame.height - footerHeight) > 0.5 {
            frame = CGRect(x: 0, y: targetY, width: targetWidth, height: footerHeight)
        }
    }

    /// 精确计算真实内容底边：规避 `UICollectionViewCompositionalLayout` 自撑高 `insertItems` 造成的 `contentSize.height` 估算虚高漂移
    private func resolvedContentBottomY(for scrollView: UIScrollView, knownLastCellMaxY: CGFloat? = nil) -> CGFloat {
        let reportedHeight = scrollView.contentSize.height
        guard let collectionView = scrollView as? UICollectionView else {
            return reportedHeight
        }

        if let knownLastCellMaxY, knownLastCellMaxY > 0 {
            let tightBottom = knownLastCellMaxY + 12
            if reportedHeight - tightBottom > 24 {
                return tightBottom
            }
            return max(tightBottom, reportedHeight)
        }

        let sections = collectionView.numberOfSections
        guard sections > 0 else { return 0 }

        var lastIndexPath: IndexPath?
        for section in stride(from: sections - 1, through: 0, by: -1) {
            let count = collectionView.numberOfItems(inSection: section)
            if count > 0 {
                lastIndexPath = IndexPath(item: count - 1, section: section)
                break
            }
        }
        guard let lastIndexPath else { return 0 }

        if let lastCell = collectionView.cellForItem(at: lastIndexPath) {
            let tightBottom = lastCell.frame.maxY + 12
            if reportedHeight - tightBottom > 24 {
                return tightBottom
            }
            return max(tightBottom, reportedHeight)
        }

        if let attrs = collectionView.layoutAttributesForItem(at: lastIndexPath), attrs.frame.maxY > 0 {
            let tightBottom = attrs.frame.maxY + 12
            if reportedHeight - tightBottom > 24 {
                return tightBottom
            }
        }

        return reportedHeight
    }

    private func applyBottomInsetIfNeeded() {
        guard let scrollView, extraAppliedInsetBottom == 0 else { return }
        extraAppliedInsetBottom = footerHeight
        scrollView.contentInset.bottom += footerHeight
    }

    private func restoreBottomInsetIfNeeded() {
        guard let scrollView, extraAppliedInsetBottom > 0 else { return }
        let delta = extraAppliedInsetBottom
        extraAppliedInsetBottom = 0
        scrollView.contentInset.bottom = max(0, scrollView.contentInset.bottom - delta)
    }

    internal func handleScrollViewContentOffsetDidChange() {
        guard let scrollView else { return }
        scrollViewContentOffsetDidChange(scrollView.contentOffset)
        updateFrameToContentBottom()

        guard !isHidden, isAutomaticallyRefresh, state == .idle else { return }
        let contentHeight = resolvedContentBottomY(for: scrollView)
        guard contentHeight > 0.5 else { return }

        // 仅在内容超过一屏且用户向下滚近底部时自动触发（与 MJRefreshAutoFooter 一致）
        let visibleHeight = scrollView.bounds.height
        let baseInsetTop = scrollView.adjustedContentInset.top
        let baseInsetBottom = max(0, scrollView.adjustedContentInset.bottom - extraAppliedInsetBottom)
        let contentBeyondScreen = contentHeight + baseInsetTop + baseInsetBottom - visibleHeight
        guard contentBeyondScreen > 0 else { return }

        let triggerOffset = footerHeight * min(1, max(0, triggerAutomaticallyRefreshPercent))
        let happenOffsetY = contentBeyondScreen - baseInsetTop + triggerOffset - footerHeight
        if scrollView.contentOffset.y >= happenOffsetY && scrollView.contentOffset.y > -baseInsetTop {
            beginRefreshing(triggerCallback: true)
        }
    }

    private func handlePanGestureStateDidChange() {
        guard let scrollView else { return }
        guard !isHidden, state == .idle else { return }
        guard scrollView.panGestureRecognizer.state == .ended else { return }
        guard scrollView.contentSize.height > 0.5 else { return }

        // 当内容不足一屏时，用户主动上拉松手即可触发加载更多
        let baseInsetTop = scrollView.adjustedContentInset.top
        if scrollView.contentOffset.y > -baseInsetTop + 20 {
            beginRefreshing(triggerCallback: true)
        }
    }

    // MARK: - 默认外观与交互搭建

    private func applyAppearance(for state: ShellRefreshFooterState) {
        let hasGif = !refreshingImages.isEmpty || !idleImages.isEmpty

        switch state {
        case .idle:
            activityIndicator.stopAnimating()
            activityIndicator.isHidden = true
            retryButton.isHidden = true
            stateLabel.textColor = ShellColor.textSecondary.uiColor
            stateLabel.text = idleTitle
            if hasGif, let first = idleImages.first ?? refreshingImages.first {
                gifImageView.stopAnimating()
                gifImageView.image = first
                gifImageView.isHidden = false
            } else {
                gifImageView.stopAnimating()
                gifImageView.isHidden = true
            }

        case .refreshing:
            retryButton.isHidden = true
            stateLabel.textColor = ShellColor.textSecondary.uiColor
            stateLabel.text = refreshingTitle
            if !refreshingImages.isEmpty {
                activityIndicator.stopAnimating()
                activityIndicator.isHidden = true
                gifImageView.isHidden = false
                if refreshingImages.count == 1 {
                    gifImageView.stopAnimating()
                    gifImageView.image = refreshingImages.first
                } else {
                    gifImageView.animationImages = refreshingImages
                    gifImageView.animationDuration = refreshingImagesDuration
                    gifImageView.startAnimating()
                }
            } else {
                gifImageView.stopAnimating()
                gifImageView.isHidden = true
                activityIndicator.isHidden = false
                activityIndicator.startAnimating()
            }

        case .noMoreData:
            activityIndicator.stopAnimating()
            activityIndicator.isHidden = true
            gifImageView.stopAnimating()
            gifImageView.isHidden = true
            retryButton.isHidden = true
            stateLabel.textColor = ShellColor.textSecondary.uiColor.withAlphaComponent(0.75)
            stateLabel.text = noMoreDataTitle

        case let .failed(message):
            activityIndicator.stopAnimating()
            activityIndicator.isHidden = true
            gifImageView.stopAnimating()
            gifImageView.isHidden = true
            retryButton.isHidden = false
            stateLabel.textColor = ShellColor.statusError.uiColor
            stateLabel.text = message
        }
    }

    @objc private func handleTap() {
        switch state {
        case .idle:
            beginRefreshing(triggerCallback: true)
        case .failed:
            triggerRetry()
        case .refreshing, .noMoreData:
            break
        }
    }

    private func setupDefaultSubviews() {
        backgroundColor = .clear
        tintColor = ShellColor.textSecondary.uiColor

        activityIndicator.color = tintColor
        activityIndicator.hidesWhenStopped = true

        gifImageView.contentMode = .scaleAspectFit
        gifImageView.isHidden = true
        gifImageView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            gifImageView.widthAnchor.constraint(equalToConstant: 20),
            gifImageView.heightAnchor.constraint(equalToConstant: 20)
        ])

        stateLabel.font = UIFont.systemFont(ofSize: 13, weight: .medium)
        stateLabel.textColor = ShellColor.textSecondary.uiColor
        stateLabel.textAlignment = .center
        stateLabel.numberOfLines = 1
        stateLabel.lineBreakMode = .byTruncatingTail
        stateLabel.isHidden = isStateLabelHidden

        retryButton.isHidden = true
        retryButton.onTap { [weak self] in
            self?.triggerRetry()
        }

        defaultContentRow.axis = .horizontal
        defaultContentRow.alignment = .center
        defaultContentRow.spacing = 8
        defaultContentRow.translatesAutoresizingMaskIntoConstraints = false
        defaultContentRow.addArrangedSubview(activityIndicator)
        defaultContentRow.addArrangedSubview(gifImageView)
        defaultContentRow.addArrangedSubview(stateLabel)
        defaultContentRow.addArrangedSubview(retryButton)

        addSubview(defaultContentRow)
        NSLayoutConstraint.activate([
            defaultContentRow.centerXAnchor.constraint(equalTo: centerXAnchor),
            defaultContentRow.centerYAnchor.constraint(equalTo: centerYAnchor),
            defaultContentRow.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 16),
            defaultContentRow.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16)
        ])
    }
}

// MARK: - UIScrollView 便捷挂载扩展（对标 scrollView.mj_footer）

private nonisolated(unsafe) var shellRefreshFooterAssocKey: UInt8 = 0

public extension UIScrollView {
    /// 挂载或替换 MJRefresh 风格的 `ShellRefreshFooter`（支持任意子类）
    @MainActor
    var shellRefreshFooter: ShellRefreshFooter? {
        get {
            objc_getAssociatedObject(self, &shellRefreshFooterAssocKey) as? ShellRefreshFooter
        }
        set {
            if let existing = shellRefreshFooter, existing !== newValue {
                existing.removeFromSuperview()
            }
            objc_setAssociatedObject(self, &shellRefreshFooterAssocKey, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            if let newValue {
                addSubview(newValue)
            }
        }
    }
}
