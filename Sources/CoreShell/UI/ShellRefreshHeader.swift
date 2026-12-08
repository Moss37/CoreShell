import ObjectiveC
import UIKit

/// 下拉刷新状态（对标 MJRefreshState）
public enum ShellRefreshState: Equatable, Sendable {
    /// 普通闲置状态（下拉可以刷新）
    case idle
    /// 松开即可刷新状态（松开立即刷新）
    case pulling
    /// 正在刷新状态（正在刷新数据中...）
    case refreshing
}

/// 参考 MJRefresh (`MJRefreshHeader` / `MJRefreshNormalHeader` / `MJRefreshGifHeader`) 的纯 UIKit 可继承下拉刷新基类：
/// - **开箱即用**：默认自带经典左侧 180° 翻转箭头 / 旋转菊花 + 右侧状态文案与“最后更新时间”
/// - **轻量定制**：支持 `setTitle(_:for:)`、`setImages(_:duration:for:)`（序列帧/GIF 风格）、`setCustomContentView(_:)`、`lastUpdatedTimeFormatter` 与进度/状态闭包
/// - **完全自定义（继承重写）**：支持子类继承并重写 `prepare()`、`placeSubviews()`、`pullingPercentDidChange(_:)`、`stateDidChange(from:to:animated:)`、`scrollViewContentOffsetDidChange(_:)`
@MainActor
open class ShellRefreshHeader: UIView {
    public static let defaultHeight: CGFloat = 54

    public private(set) var state: ShellRefreshState = .idle
    public private(set) var pullingPercent: CGFloat = 0
    public var isRefreshing: Bool { state == .refreshing }
    public private(set) weak var scrollView: UIScrollView?

    /// 刷新头高度（默认 54pt，对标 MJRefreshHeaderHeight）
    public let headerHeight: CGFloat
    /// 拖拽时根据下拉比例自动渐变透明度（默认开启）
    public var isAutomaticallyChangeAlpha: Bool = true {
        didSet { updateAlphaIfNeeded() }
    }
    /// 是否隐藏状态文案（对标 stateLabel.hidden）
    public var isStateLabelHidden: Bool = false {
        didSet { stateLabel.isHidden = isStateLabelHidden }
    }
    /// 是否隐藏“最后更新时间”副标题（对标 lastUpdatedTimeLabel.hidden）
    public var isLastUpdatedTimeHidden: Bool = false {
        didSet { lastUpdatedLabel.isHidden = isLastUpdatedTimeHidden }
    }
    /// 是否在达到触发阈值时触发轻触觉反馈
    public var enablesHapticFeedback: Bool = true
    /// 刷新态最短停留时长（默认 0.45s），防止接口极快返回时悬停动画被立即打断而看不到刷新过程
    public var minimumRefreshingDuration: TimeInterval = 0.45
    /// 持久化上次刷新时间的 UserDefaults Key（不同列表可独立记录）
    public var lastUpdatedTimeKey: String {
        didSet { updateLastUpdatedLabel() }
    }
    /// 自定义“最后更新时间”格式化回调（对标 lastUpdatedTimeText）
    public var lastUpdatedTimeFormatter: ((Date?) -> String)? {
        didSet { updateLastUpdatedLabel() }
    }

    public var onRefresh: (@MainActor () -> Void)?
    public var onStateChange: (@MainActor (_ oldState: ShellRefreshState, _ newState: ShellRefreshState) -> Void)?
    public var onPullingPercentChange: (@MainActor (_ percent: CGFloat) -> Void)?

    public let stateLabel = UILabel()
    public let lastUpdatedLabel = UILabel()
    public let arrowImageView = UIImageView()
    public let activityIndicator = UIActivityIndicatorView(style: .medium)
    /// 序列帧动画视图（通过 `setImages(_:duration:for:)` 自动启用，对标 `MJRefreshGifHeader.gifView`）
    public let gifImageView = UIImageView()

    private let defaultContentRow = UIStackView()
    private weak var customContentView: UIView?
    private var stateTitles: [ShellRefreshState: String] = [
        .idle: "下拉可以刷新",
        .pulling: "松开立即刷新",
        .refreshing: "正在刷新数据中..."
    ]
    private var stateImages: [ShellRefreshState: [UIImage]] = [:]
    private var stateDurations: [ShellRefreshState: TimeInterval] = [:]

    private var contentOffsetObservation: NSKeyValueObservation?
    private var contentSizeObservation: NSKeyValueObservation?
    private var panStateObservation: NSKeyValueObservation?
    private var extraAppliedInsetTop: CGFloat = 0
    private var refreshSessionID: UInt64 = 0
    private var refreshingStartedAt: Date?
    private var pendingEndRefreshTask: Task<Void, Never>?
    private var isRestoringContentInset: Bool = false
    private let impactGenerator = UIImpactFeedbackGenerator(style: .light)

    public init(
        height: CGFloat = ShellRefreshHeader.defaultHeight,
        lastUpdatedTimeKey: String = "coreshell.refresh.last_updated",
        onRefresh: (@MainActor () -> Void)? = nil
    ) {
        self.headerHeight = max(44, height)
        self.lastUpdatedTimeKey = lastUpdatedTimeKey
        self.onRefresh = onRefresh
        super.init(frame: CGRect(x: 0, y: -max(44, height), width: 0, height: max(44, height)))
        prepare()
        stateDidChange(from: .idle, to: .idle, animated: false)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: - 公开自定义接口（对标 MJRefreshNormalHeader / MJRefreshGifHeader）

    public func setTitle(_ title: String, for state: ShellRefreshState) {
        stateTitles[state] = title
        if self.state == state {
            stateLabel.text = title
        }
    }

    /// 配置各状态序列帧图片（对标 `MJRefreshGifHeader.setImages(_:duration:for:)`）
    public func setImages(_ images: [UIImage], duration: TimeInterval? = nil, for state: ShellRefreshState) {
        guard !images.isEmpty else {
            stateImages.removeValue(forKey: state)
            stateDurations.removeValue(forKey: state)
            applyStateAppearance(from: self.state, to: self.state, animated: false)
            return
        }
        stateImages[state] = images
        stateDurations[state] = duration ?? (TimeInterval(images.count) * 0.1)
        applyStateAppearance(from: self.state, to: self.state, animated: false)
    }

    /// 零子类快速替换整个内容视图；传 `nil` 恢复默认 Normal 样式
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

    // MARK: - 子类重写钩子（对标 MJRefreshComponent / MJRefreshHeader）

    /// 初始化配置与子视图搭建。子类重写时：调用 `super.prepare()` 保留默认样式；不调用则获得完全空白画布
    open func prepare() {
        setupDefaultSubviews()
    }

    /// 子视图布局钩子（在 `layoutSubviews()` 中自动调用）
    open func placeSubviews() {}

    /// 状态切换钩子（默认更新自带箭头/菊花/序列帧与状态文案，并通知 `onStateChange`）
    open func stateDidChange(from oldState: ShellRefreshState, to newState: ShellRefreshState, animated: Bool) {
        applyStateAppearance(from: oldState, to: newState, animated: animated)
        onStateChange?(oldState, newState)
    }

    /// 下拉比例（`0.0...1.0+`）实时变化钩子（默认更新透明度、`.idle` 序列帧进度，并通知 `onPullingPercentChange`）
    open func pullingPercentDidChange(_ percent: CGFloat) {
        updateAlphaIfNeeded()
        if state == .idle, let images = stateImages[.idle], !images.isEmpty {
            gifImageView.stopAnimating()
            let clamped = min(1, max(0, percent))
            let index = min(images.count - 1, Int(clamped * CGFloat(images.count - 1)))
            gifImageView.image = images[index]
        }
        onPullingPercentChange?(percent)
    }

    /// `scrollView.contentOffset` 变化钩子（供子类监听）
    open func scrollViewContentOffsetDidChange(_ contentOffset: CGPoint) {}

    /// `scrollView.contentSize` 变化钩子（供子类监听）
    open func scrollViewContentSizeDidChange(_ contentSize: CGSize) {}

    open override func tintColorDidChange() {
        super.tintColorDidChange()
        arrowImageView.tintColor = tintColor
        activityIndicator.color = tintColor
    }

    open override func willMove(toSuperview newSuperview: UIView?) {
        super.willMove(toSuperview: newSuperview)
        detachObserversAndRestoreInset()

        guard let scrollView = newSuperview as? UIScrollView else {
            self.scrollView = nil
            return
        }

        self.scrollView = scrollView
        scrollView.alwaysBounceVertical = true
        frame = CGRect(x: 0, y: -headerHeight, width: scrollView.bounds.width, height: headerHeight)
        autoresizingMask = [.flexibleWidth]
        updateLastUpdatedLabel()
        attachObservers(to: scrollView)
    }

    open override func layoutSubviews() {
        super.layoutSubviews()
        if let scrollView {
            let targetWidth = scrollView.bounds.width
            if abs(frame.width - targetWidth) > 0.5 || abs(frame.origin.y + headerHeight) > 0.5 {
                frame = CGRect(x: 0, y: -headerHeight, width: targetWidth, height: headerHeight)
            }
        }
        placeSubviews()
    }

    // MARK: - 主动控制刷新（代码触发 / 结束刷新）

    public func beginRefreshing(animated: Bool = true) {
        guard state != .refreshing else { return }
        transition(to: .refreshing, animated: animated, triggerCallback: true)
    }

    public func endRefreshing(animated: Bool = true) {
        guard state != .idle else { return }

        guard state == .refreshing else {
            transition(to: .idle, animated: animated, triggerCallback: false)
            return
        }

        if animated, minimumRefreshingDuration > 0, let startedAt = refreshingStartedAt {
            let elapsed = Date().timeIntervalSince(startedAt)
            let remaining = minimumRefreshingDuration - elapsed
            if remaining > 0.01 {
                guard pendingEndRefreshTask == nil else { return }
                let sessionID = refreshSessionID
                pendingEndRefreshTask = Task { @MainActor [weak self] in
                    let nanoseconds = UInt64(max(0, remaining) * 1_000_000_000)
                    try? await Task.sleep(nanoseconds: nanoseconds)
                    guard !Task.isCancelled, let self else { return }
                    guard self.refreshSessionID == sessionID, self.state == .refreshing else { return }
                    self.finishEndingRefreshing(animated: true)
                }
                return
            }
        }

        finishEndingRefreshing(animated: animated)
    }

    private func finishEndingRefreshing(animated: Bool) {
        pendingEndRefreshTask?.cancel()
        pendingEndRefreshTask = nil
        refreshingStartedAt = nil
        UserDefaults.standard.set(Date(), forKey: lastUpdatedTimeKey)
        updateLastUpdatedLabel()
        transition(to: .idle, animated: animated, triggerCallback: false)
    }

    // MARK: - KVO 滚动监听（核心 MJRefresh 同步算法）

    private func attachObservers(to scrollView: UIScrollView) {
        contentOffsetObservation = scrollView.observe(\.contentOffset, options: [.new]) { [weak self] _, _ in
            Self.performOnMainSync {
                self?.handleScrollViewContentOffsetDidChange()
            }
        }
        contentSizeObservation = scrollView.observe(\.contentSize, options: [.new]) { [weak self] _, _ in
            Self.performOnMainSync {
                guard let self, let scrollView = self.scrollView else { return }
                self.setNeedsLayout()
                self.scrollViewContentSizeDidChange(scrollView.contentSize)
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
        pendingEndRefreshTask?.cancel()
        pendingEndRefreshTask = nil
        refreshingStartedAt = nil
        isRestoringContentInset = false

        contentOffsetObservation?.invalidate()
        contentOffsetObservation = nil
        contentSizeObservation?.invalidate()
        contentSizeObservation = nil
        panStateObservation?.invalidate()
        panStateObservation = nil

        if let scrollView, extraAppliedInsetTop > 0 {
            scrollView.contentInset.top = max(0, scrollView.contentInset.top - extraAppliedInsetTop)
            extraAppliedInsetTop = 0
        }
    }

    /// 供测试或 KVO 触发的滚动位置状态判定
    internal func handleScrollViewContentOffsetDidChange() {
        guard let scrollView else { return }
        scrollViewContentOffsetDidChange(scrollView.contentOffset)

        // 正在刷新或正在收起回弹时保持动画稳定，不反向干扰
        if state == .refreshing || isRestoringContentInset {
            return
        }

        let baseInsetTop = scrollView.adjustedContentInset.top - extraAppliedInsetTop
        let offsetY = scrollView.contentOffset.y
        let happenOffsetY = -baseInsetTop

        // 向上滚（未拉出顶部）直接归零
        guard offsetY <= happenOffsetY else {
            if pullingPercent != 0 {
                pullingPercent = 0
                pullingPercentDidChange(0)
            }
            return
        }

        let normalToPullingOffsetY = happenOffsetY - headerHeight
        let percent = max(0, (happenOffsetY - offsetY) / headerHeight)
        pullingPercent = percent

        if scrollView.isDragging {
            pullingPercentDidChange(percent)
            if state == .idle && offsetY < normalToPullingOffsetY {
                transition(to: .pulling, animated: true, triggerCallback: false)
            } else if state == .pulling && offsetY >= normalToPullingOffsetY {
                transition(to: .idle, animated: true, triggerCallback: false)
            }
        } else if state == .pulling {
            transition(to: .refreshing, animated: true, triggerCallback: true)
        } else {
            pullingPercentDidChange(percent)
        }
    }

    private func handlePanGestureStateDidChange() {
        guard let scrollView else { return }
        if scrollView.panGestureRecognizer.state == .ended && state == .pulling {
            transition(to: .refreshing, animated: true, triggerCallback: true)
        }
    }

    // MARK: - 状态切换与平滑 Inset 动画

    private func transition(to newState: ShellRefreshState, animated: Bool, triggerCallback: Bool) {
        let oldState = state
        guard oldState != newState else { return }
        state = newState

        switch newState {
        case .idle:
            if oldState == .refreshing {
                restoreContentInset(animated: animated)
            } else {
                stateDidChange(from: oldState, to: .idle, animated: animated)
            }

        case .pulling:
            stateDidChange(from: oldState, to: .pulling, animated: animated)
            if enablesHapticFeedback {
                impactGenerator.impactOccurred()
            }

        case .refreshing:
            pendingEndRefreshTask?.cancel()
            pendingEndRefreshTask = nil
            isRestoringContentInset = false
            refreshSessionID &+= 1
            refreshingStartedAt = Date()

            pullingPercent = 1.0
            alpha = 1.0
            pullingPercentDidChange(1.0)
            stateDidChange(from: oldState, to: .refreshing, animated: animated)
            applyRefreshingContentInset(animated: animated)
            if triggerCallback {
                onRefresh?()
            }
        }
    }

    private func applyRefreshingContentInset(animated: Bool) {
        guard let scrollView, extraAppliedInsetTop == 0 else { return }
        let baseInsetTop = scrollView.adjustedContentInset.top
        extraAppliedInsetTop = headerHeight
        let targetOffsetY = -(baseInsetTop + headerHeight)

        let updates = {
            scrollView.contentInset.top += self.headerHeight
            var offset = scrollView.contentOffset
            offset.y = targetOffsetY
            scrollView.setContentOffset(offset, animated: false)
        }

        if animated {
            UIView.animate(
                withDuration: 0.25,
                delay: 0,
                options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction],
                animations: updates
            )
        } else {
            updates()
        }
    }

    private func restoreContentInset(animated: Bool) {
        guard let scrollView, extraAppliedInsetTop > 0 else {
            stateDidChange(from: .refreshing, to: .idle, animated: false)
            pullingPercent = 0
            pullingPercentDidChange(0)
            return
        }
        let delta = extraAppliedInsetTop
        extraAppliedInsetTop = 0

        let updates = {
            scrollView.contentInset.top = max(0, scrollView.contentInset.top - delta)
            if self.isAutomaticallyChangeAlpha {
                self.alpha = 0
            }
        }
        let completion: (Bool) -> Void = { [weak self] _ in
            guard let self else { return }
            self.isRestoringContentInset = false
            guard self.state == .idle else { return }
            self.stateDidChange(from: .refreshing, to: .idle, animated: false)
            self.pullingPercent = 0
            self.pullingPercentDidChange(0)
        }

        if animated {
            isRestoringContentInset = true
            UIView.animate(
                withDuration: 0.35,
                delay: 0,
                options: [.curveEaseInOut, .beginFromCurrentState, .allowUserInteraction],
                animations: updates,
                completion: completion
            )
        } else {
            updates()
            completion(true)
        }
    }

    private func applyStateAppearance(from oldState: ShellRefreshState, to newState: ShellRefreshState, animated: Bool) {
        stateLabel.text = stateTitles[newState]

        let hasAnyGifImages = !stateImages.isEmpty
        if hasAnyGifImages {
            arrowImageView.isHidden = true
            activityIndicator.stopAnimating()
            activityIndicator.isHidden = true
            gifImageView.isHidden = false

            if let images = stateImages[newState], !images.isEmpty {
                if newState == .idle {
                    gifImageView.stopAnimating()
                    gifImageView.image = images.first
                } else if images.count == 1 {
                    gifImageView.stopAnimating()
                    gifImageView.image = images.first
                } else {
                    gifImageView.animationImages = images
                    gifImageView.animationDuration = stateDurations[newState] ?? (TimeInterval(images.count) * 0.1)
                    gifImageView.startAnimating()
                }
            } else {
                gifImageView.stopAnimating()
            }
            return
        }

        gifImageView.stopAnimating()
        gifImageView.isHidden = true

        switch newState {
        case .idle:
            activityIndicator.stopAnimating()
            activityIndicator.isHidden = true
            arrowImageView.isHidden = false
            let rotateDown = { self.arrowImageView.transform = .identity }
            if animated && oldState == .pulling {
                UIView.animate(withDuration: 0.25, animations: rotateDown)
            } else {
                rotateDown()
            }

        case .pulling:
            activityIndicator.stopAnimating()
            activityIndicator.isHidden = true
            arrowImageView.isHidden = false
            let rotateUp = { self.arrowImageView.transform = CGAffineTransform(rotationAngle: .pi) }
            if animated {
                UIView.animate(withDuration: 0.25, animations: rotateUp)
            } else {
                rotateUp()
            }

        case .refreshing:
            arrowImageView.isHidden = true
            arrowImageView.transform = .identity
            activityIndicator.isHidden = false
            activityIndicator.startAnimating()
        }
    }

    private func updateAlphaIfNeeded() {
        guard isAutomaticallyChangeAlpha else {
            alpha = 1.0
            return
        }
        if state == .refreshing {
            alpha = 1.0
        } else {
            alpha = min(1.0, max(0.0, pullingPercent))
        }
    }

    private func updateLastUpdatedLabel() {
        let date = UserDefaults.standard.object(forKey: lastUpdatedTimeKey) as? Date
        if let lastUpdatedTimeFormatter {
            lastUpdatedLabel.text = lastUpdatedTimeFormatter(date)
            return
        }
        guard let date else {
            lastUpdatedLabel.text = "最后更新：无记录"
            return
        }
        let calendar = Calendar.current
        let formatter = DateFormatter()
        if calendar.isDateInToday(date) {
            formatter.dateFormat = "HH:mm"
            lastUpdatedLabel.text = "最后更新：今天 \(formatter.string(from: date))"
        } else if calendar.isDate(date, equalTo: Date(), toGranularity: .year) {
            formatter.dateFormat = "MM-dd HH:mm"
            lastUpdatedLabel.text = "最后更新：\(formatter.string(from: date))"
        } else {
            formatter.dateFormat = "yyyy-MM-dd HH:mm"
            lastUpdatedLabel.text = "最后更新：\(formatter.string(from: date))"
        }
    }

    // MARK: - 默认子视图搭建（经典 MJRefreshNormalHeader 双列居中排版）

    private func setupDefaultSubviews() {
        backgroundColor = .clear
        tintColor = ShellColor.textSecondary.uiColor

        let symbolConfig = UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
        arrowImageView.image = UIImage(systemName: "arrow.down", withConfiguration: symbolConfig)
        arrowImageView.tintColor = tintColor
        arrowImageView.contentMode = .scaleAspectFit
        arrowImageView.translatesAutoresizingMaskIntoConstraints = false

        activityIndicator.color = tintColor
        activityIndicator.hidesWhenStopped = true
        activityIndicator.translatesAutoresizingMaskIntoConstraints = false

        gifImageView.contentMode = .scaleAspectFit
        gifImageView.isHidden = true
        gifImageView.translatesAutoresizingMaskIntoConstraints = false

        stateLabel.font = UIFont.systemFont(ofSize: 14, weight: .medium)
        stateLabel.textColor = ShellColor.textSecondary.uiColor
        stateLabel.textAlignment = .center
        stateLabel.isHidden = isStateLabelHidden

        lastUpdatedLabel.font = UIFont.systemFont(ofSize: 12, weight: .regular)
        lastUpdatedLabel.textColor = ShellColor.textSecondary.uiColor.withAlphaComponent(0.8)
        lastUpdatedLabel.textAlignment = .center
        lastUpdatedLabel.isHidden = isLastUpdatedTimeHidden

        let textStack = UIStackView(arrangedSubviews: [stateLabel, lastUpdatedLabel])
        textStack.axis = .vertical
        textStack.alignment = .center
        textStack.spacing = 2
        textStack.translatesAutoresizingMaskIntoConstraints = false

        let indicatorContainer = UIView()
        indicatorContainer.translatesAutoresizingMaskIntoConstraints = false
        indicatorContainer.addSubview(arrowImageView)
        indicatorContainer.addSubview(activityIndicator)
        indicatorContainer.addSubview(gifImageView)
        NSLayoutConstraint.activate([
            indicatorContainer.widthAnchor.constraint(equalToConstant: 24),
            indicatorContainer.heightAnchor.constraint(equalToConstant: 24),
            arrowImageView.centerXAnchor.constraint(equalTo: indicatorContainer.centerXAnchor),
            arrowImageView.centerYAnchor.constraint(equalTo: indicatorContainer.centerYAnchor),
            activityIndicator.centerXAnchor.constraint(equalTo: indicatorContainer.centerXAnchor),
            activityIndicator.centerYAnchor.constraint(equalTo: indicatorContainer.centerYAnchor),
            gifImageView.topAnchor.constraint(equalTo: indicatorContainer.topAnchor),
            gifImageView.leadingAnchor.constraint(equalTo: indicatorContainer.leadingAnchor),
            gifImageView.trailingAnchor.constraint(equalTo: indicatorContainer.trailingAnchor),
            gifImageView.bottomAnchor.constraint(equalTo: indicatorContainer.bottomAnchor)
        ])

        defaultContentRow.axis = .horizontal
        defaultContentRow.alignment = .center
        defaultContentRow.spacing = 10
        defaultContentRow.translatesAutoresizingMaskIntoConstraints = false
        defaultContentRow.addArrangedSubview(indicatorContainer)
        defaultContentRow.addArrangedSubview(textStack)

        addSubview(defaultContentRow)
        NSLayoutConstraint.activate([
            defaultContentRow.centerXAnchor.constraint(equalTo: centerXAnchor),
            defaultContentRow.centerYAnchor.constraint(equalTo: centerYAnchor),
            defaultContentRow.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 16),
            defaultContentRow.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16)
        ])
    }
}

// MARK: - UIScrollView 便捷挂载扩展（对标 scrollView.mj_header）

private nonisolated(unsafe) var shellRefreshHeaderAssocKey: UInt8 = 0

public extension UIScrollView {
    /// 挂载或替换 MJRefresh 风格的 `ShellRefreshHeader`（支持任意子类）
    @MainActor
    var shellRefreshHeader: ShellRefreshHeader? {
        get {
            objc_getAssociatedObject(self, &shellRefreshHeaderAssocKey) as? ShellRefreshHeader
        }
        set {
            if let existing = shellRefreshHeader, existing !== newValue {
                existing.removeFromSuperview()
            }
            objc_setAssociatedObject(self, &shellRefreshHeaderAssocKey, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            if let newValue {
                insertSubview(newValue, at: 0)
            }
        }
    }
}
