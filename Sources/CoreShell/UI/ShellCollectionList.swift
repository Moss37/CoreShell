import UIKit

public enum ShellListState: Equatable, Sendable {
    case idle
    case loading
    case loaded
    case empty(title: String = ShellL10n.string(for: .empty), subtitle: String? = nil)
    case error(message: String)
}

/// 列表底部分页条状态（独立于主列表状态，确保前序页可读且支持精准“重试本页”）
public enum ShellListFooterState: Equatable, Sendable {
    case hidden
    case loading
    case failed(message: String)
}

/// 内部标记：由 `ShellCollectionList.makeVerticalListLayout` 创建的带原生分页 Footer 槽位的 CompositionalLayout
private final class ShellVerticalListLayout: UICollectionViewCompositionalLayout {}

/// 承载分页加载 UI 的原生 Section Footer Supplementary View：
/// 每个复用实例内部拥有独立的 `ShellRefreshFooter` 渲染子视图（支持通过 `provider` 创建宿主自定义子类），彻底杜绝复用丢失与估算高度漂移
@MainActor
private final class ShellCollectionFooterSupplementaryView: UICollectionReusableView {
    private(set) var renderedFooter: ShellRefreshFooter = ShellCollectionFooterSupplementaryView.makeDefaultFooter()
    private var rendererVersion: UInt64 = 0
    private var heightConstraint: NSLayoutConstraint?

    private static func makeDefaultFooter() -> ShellRefreshFooter {
        let footer = ShellRefreshFooter()
        footer.isEmbeddedInSupplementaryView = true
        footer.minimumRefreshingDuration = 0
        footer.translatesAutoresizingMaskIntoConstraints = false
        return footer
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        let hc = heightAnchor.constraint(equalToConstant: ShellRefreshFooter.defaultHeight)
        hc.priority = UILayoutPriority(999)
        hc.isActive = true
        heightConstraint = hc
        install(renderedFooter)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func install(_ footer: ShellRefreshFooter) {
        footer.isEmbeddedInSupplementaryView = true
        footer.minimumRefreshingDuration = 0
        footer.translatesAutoresizingMaskIntoConstraints = false
        addSubview(footer)
        NSLayoutConstraint.activate([
            footer.topAnchor.constraint(equalTo: topAnchor),
            footer.leadingAnchor.constraint(equalTo: leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    func sync(
        from source: ShellRefreshFooter?,
        visible: Bool,
        provider: (@MainActor () -> ShellRefreshFooter)?,
        version: UInt64
    ) {
        if rendererVersion != version {
            rendererVersion = version
            renderedFooter.removeFromSuperview()
            renderedFooter = provider?() ?? Self.makeDefaultFooter()
            install(renderedFooter)
        }

        let effectiveHeight = (visible && source != nil) ? max(renderedFooter.footerHeight, source?.footerHeight ?? ShellRefreshFooter.defaultHeight) : 0
        if let heightConstraint, abs(heightConstraint.constant - effectiveHeight) > 0.5 {
            heightConstraint.constant = effectiveHeight
        }
        renderedFooter.isHidden = !visible
        guard let source, visible else { return }

        renderedFooter.syncConfiguration(from: source)

        switch source.state {
        case .idle:
            renderedFooter.resetNoMoreData()
        case .refreshing:
            if renderedFooter.state == .noMoreData {
                renderedFooter.resetNoMoreData()
            }
            renderedFooter.beginRefreshing(triggerCallback: false)
        case .noMoreData:
            renderedFooter.endRefreshingWithNoMoreData(animated: false)
        case let .failed(message):
            renderedFooter.endRefreshingWithError(message, animated: false)
        }
    }
}

private struct WeakSupplementaryFooterBox {
    weak var view: ShellCollectionFooterSupplementaryView?
}

/// 通用泛型 Cell 宿主：将任意业务 UIView 贴满 UICollectionViewCell.contentView
@MainActor
public final class ShellCollectionCell<Content: UIView>: UICollectionViewCell {
    public let content: Content

    public override init(frame: CGRect) {
        self.content = Content()
        super.init(frame: frame)
        content.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: contentView.topAnchor),
            content.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            content.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

/// 泛型列表组件：内置 Cell 复用、分层状态机（首屏/刷新/下一页）、下拉刷新、触底分页防重入及统一代际校验
@MainActor
public final class ShellCollectionList<Item, CellContent: UIView>: UIView,
    UICollectionViewDataSource,
    UICollectionViewDelegate
{
    public typealias ConfigureCell = @MainActor (_ view: CellContent, _ item: Item, _ indexPath: IndexPath) -> Void
    public typealias SelectItem = @MainActor (_ item: Item, _ indexPath: IndexPath) -> Void
    public typealias RefreshAction = @MainActor () -> Void
    public typealias LoadMoreAction = @MainActor () -> Void
    public typealias GenerationLoadMoreAction = @MainActor (_ generation: UInt64) -> Void

    public let collectionView: UICollectionView

    public private(set) var currentItems: [Item] = []
    public private(set) var currentState: ShellListState = .idle
    public private(set) var footerState: ShellListFooterState = .hidden
    public private(set) var refreshErrorMessage: String?
    public private(set) var isLoadingMorePage = false
    public private(set) var hasMore = true
    public private(set) var currentGeneration: UInt64 = 0

    /// 供测试与宿主观测分层错误/状态视图可见性
    public var isStatusOverlayHidden: Bool { statusStack.isHidden }
    public var isRefreshErrorBannerHidden: Bool { refreshErrorBanner.isHidden }
    public var isLoadMoreFooterHidden: Bool { footerState == .hidden }

    private let prefetchOffsetFromEnd: Int
    private let configureCell: ConfigureCell
    private var onSelect: SelectItem?
    private var onRefresh: RefreshAction?
    private var onLoadMore: GenerationLoadMoreAction?
    private var onRetryLoadMore: LoadMoreAction?
    private var activeBindingID: UInt64 = 0
    private var unbindPreviousQuery: (@MainActor () -> Void)?
    private var emptyTitleOverride: String?
    private var emptySubtitleOverride: String?

    private let rootStack = UIStackView()
    public private(set) var refreshHeader: ShellRefreshHeader?
    public private(set) var refreshFooter: ShellRefreshFooter?
    private let usesNativeSupplementaryFooter: Bool
    private var footerRendererProvider: (@MainActor () -> ShellRefreshFooter)?
    private var footerRendererVersion: UInt64 = 0
    private var mountedSupplementaryFooters: [WeakSupplementaryFooterBox] = []
    private var wasRefreshingOrInitialLoad = false

    /// 当前在屏幕上实际渲染的 Footer 视图（原生 Supplementary 模式下返回可见复用视图内的实例）
    public var visibleRefreshFooterView: ShellRefreshFooter? {
        if usesNativeSupplementaryFooter {
            if let visible = collectionView.visibleSupplementaryViews(ofKind: UICollectionView.elementKindSectionFooter)
                .compactMap({ $0 as? ShellCollectionFooterSupplementaryView })
                .first {
                return visible.renderedFooter
            }
            return mountedSupplementaryFooters.compactMap(\.view).last?.renderedFooter
        }
        return refreshFooter
    }
    private let loadingIndicator = UIActivityIndicatorView(style: .medium)
    private let statusStack = ShellStack(axis: .vertical, spacing: ShellMetrics.sm, alignment: .center)
    private let statusLabel = ShellLabel(style: .body, color: .textSecondary)
    private let retryButton = ShellButton(ShellL10n.string(for: .retry), variant: .secondary)

    // 已有内容时刷新失败的顶部轻提示条
    private let refreshErrorBanner = UIView()
    private let refreshErrorLabel = ShellLabel(style: .caption, color: .statusError)
    private let refreshErrorRetryButton = ShellButton(ShellL10n.string(for: .retry), variant: .ghost)

    private let cellReuseID = "ShellCollectionCellReuseID"
    private let footerReuseID = "ShellCollectionFooterReuseID"

    /// 便捷自撑高垂直列表布局工厂（支持多行 UILabel / UIStackView 自动算高，内置原生分页 Footer 槽位）
    public static func makeVerticalListLayout(
        estimatedHeight: CGFloat = 80,
        spacing: CGFloat = ShellMetrics.md,
        insets: NSDirectionalEdgeInsets = NSDirectionalEdgeInsets(
            top: ShellMetrics.md,
            leading: ShellMetrics.lg,
            bottom: ShellMetrics.sm,
            trailing: ShellMetrics.lg
        )
    ) -> UICollectionViewCompositionalLayout {
        let itemSize = NSCollectionLayoutSize(
            widthDimension: .fractionalWidth(1.0),
            heightDimension: .estimated(estimatedHeight)
        )
        let item = NSCollectionLayoutItem(layoutSize: itemSize)
        let group = NSCollectionLayoutGroup.vertical(layoutSize: itemSize, subitems: [item])
        let section = NSCollectionLayoutSection(group: group)
        section.interGroupSpacing = spacing
        section.contentInsets = insets

        let footerSize = NSCollectionLayoutSize(
            widthDimension: .fractionalWidth(1.0),
            heightDimension: .estimated(ShellRefreshFooter.defaultHeight)
        )
        let footerItem = NSCollectionLayoutBoundarySupplementaryItem(
            layoutSize: footerSize,
            elementKind: UICollectionView.elementKindSectionFooter,
            alignment: .bottom
        )
        section.boundarySupplementaryItems = [footerItem]

        return ShellVerticalListLayout(section: section)
    }

    public init(
        layout: UICollectionViewLayout = ShellCollectionList.makeVerticalListLayout(),
        prefetchOffsetFromEnd: Int = 3,
        configureCell: @escaping ConfigureCell
    ) {
        self.collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        self.usesNativeSupplementaryFooter = layout is ShellVerticalListLayout
        self.prefetchOffsetFromEnd = max(0, prefetchOffsetFromEnd)
        self.configureCell = configureCell
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        setupLayoutHierarchy()
        setupStatusOverlay()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - 链式配置与回调注册

    @discardableResult
    public func onSelect(_ handler: @escaping SelectItem) -> Self {
        self.onSelect = handler
        return self
    }

    @discardableResult
    public func emptyPlaceholder(title: String, subtitle: String? = nil) -> Self {
        self.emptyTitleOverride = title
        self.emptySubtitleOverride = subtitle
        return self
    }

    @discardableResult
    public func enablePullToRefresh(_ handler: @escaping RefreshAction) -> Self {
        self.onRefresh = handler
        if let existing = refreshHeader {
            existing.onRefresh = { [weak self] in self?.handleRefresh() }
        } else {
            let header = ShellRefreshHeader { [weak self] in
                self?.handleRefresh()
            }
            refreshHeader = header
            collectionView.shellRefreshHeader = header
        }
        return self
    }

    /// 替换为自定义 `ShellRefreshHeader`（支持任意继承子类、序列帧或自定义视图），自动接管刷新回调
    @discardableResult
    public func setRefreshHeader(_ header: ShellRefreshHeader) -> Self {
        header.onRefresh = { [weak self] in self?.handleRefresh() }
        refreshHeader = header
        collectionView.shellRefreshHeader = header
        return self
    }

    /// 替换为自定义 `ShellRefreshFooter` 实例（非原生 Supplementary 布局下直接挂载；原生布局下同步配置）
    @discardableResult
    public func setRefreshFooter(_ footer: ShellRefreshFooter) -> Self {
        footer.onLoadMore = { [weak self] in self?.triggerLoadMoreIfNeeded() }
        footer.onRetry = { [weak self] in self?.handleRetryLoadMore() }
        footer.isEmbeddedInSupplementaryView = usesNativeSupplementaryFooter
        footer.onVisibilityOrStateChange = { [weak self] in
            self?.syncMountedSupplementaryFooters()
        }
        refreshFooter = footer
        if !usesNativeSupplementaryFooter {
            collectionView.shellRefreshFooter = footer
        } else {
            footerRendererProvider = nil
            footerRendererVersion &+= 1
        }
        syncRefreshFooter()
        return self
    }

    /// 替换为自定义 `ShellRefreshFooter` 子类工厂（推荐在 `ShellCollectionList` 中使用，完美支持继承重写 + 零漂移原生渲染）
    @discardableResult
    public func setRefreshFooterProvider(_ provider: (@MainActor () -> ShellRefreshFooter)?) -> Self {
        footerRendererProvider = provider
        footerRendererVersion &+= 1
        let template = provider?() ?? ShellRefreshFooter()
        template.onLoadMore = { [weak self] in self?.triggerLoadMoreIfNeeded() }
        template.onRetry = { [weak self] in self?.handleRetryLoadMore() }
        template.isEmbeddedInSupplementaryView = usesNativeSupplementaryFooter
        template.onVisibilityOrStateChange = { [weak self] in
            self?.syncMountedSupplementaryFooters()
        }
        refreshFooter = template
        if !usesNativeSupplementaryFooter {
            collectionView.shellRefreshFooter = template
        }
        syncRefreshFooter()
        if usesNativeSupplementaryFooter {
            collectionView.collectionViewLayout.invalidateLayout()
        }
        return self
    }

    @discardableResult
    public func enablePagination(_ handler: @escaping LoadMoreAction) -> Self {
        self.onLoadMore = { _ in handler() }
        ensureRefreshFooterMounted()
        return self
    }

    /// 带代际令牌的分页回调，配合 `append` / `failLoadMore` / `finishLoadMore` 统一丢弃过期分页结果
    @discardableResult
    public func enablePaginationWithGeneration(_ handler: @escaping GenerationLoadMoreAction) -> Self {
        self.onLoadMore = handler
        ensureRefreshFooterMounted()
        return self
    }

    /// 底部“重试本页”按钮回调（未配置时回退调用当前代际的 `onLoadMore`）
    @discardableResult
    public func onRetryLoadMore(_ handler: @escaping LoadMoreAction) -> Self {
        self.onRetryLoadMore = handler
        ensureRefreshFooterMounted()
        return self
    }

    /// 将列表直接绑定至 `ShellPagedQuery`，自动接管刷新、分页、状态呈现与底部“重试本页”；
    /// 重复绑定新查询时会自动解除旧查询回调并递增独立绑定标识，彻底隔离旧查询的晚到更新
    @discardableResult
    public func bind<Query: Equatable & Sendable, Cursor: Equatable & Sendable>(
        query: ShellPagedQuery<Query, Item, Cursor>
    ) -> Self where Item: Sendable {
        unbindPreviousQuery?()
        unbindPreviousQuery = nil

        activeBindingID &+= 1
        let bindingID = activeBindingID

        enablePullToRefresh { [weak self, weak query] in
            guard let self, self.activeBindingID == bindingID else { return }
            query?.refresh()
        }
        enablePaginationWithGeneration { [weak self, weak query] _ in
            guard let self, self.activeBindingID == bindingID else { return }
            query?.loadMore()
        }
        onRetryLoadMore { [weak self, weak query] in
            guard let self, self.activeBindingID == bindingID else { return }
            query?.retryLastFailure()
        }
        query.onStateChange = { [weak self] snapshot in
            guard let self, self.activeBindingID == bindingID else { return }
            self.apply(snapshot, forceFullReload: false)
        }
        unbindPreviousQuery = { [weak query] in
            query?.onStateChange = nil
        }
        apply(query.snapshot, forceFullReload: true)
        return self
    }

    // MARK: - 直接呈现 ShellPagedQuery 快照

    public func apply<Query: Equatable & Sendable, Cursor: Equatable & Sendable>(
        _ snapshot: ShellPagedQuerySnapshot<Query, Item, Cursor>,
        forceFullReload: Bool = false
    ) where Item: Sendable {
        let sameGeneration = !forceFullReload && (snapshot.generation == currentGeneration)
        let previousCount = currentItems.count
        let onlyPaginationStatusChanged = sameGeneration
            && (snapshot.items.count == previousCount)
            && !wasRefreshingOrInitialLoad
            && !snapshot.isRefreshing
            && !snapshot.isLoadingInitial

        currentGeneration = snapshot.generation
        currentItems = snapshot.items
        hasMore = snapshot.hasMore
        isLoadingMorePage = snapshot.isLoadingMore
        wasRefreshingOrInitialLoad = snapshot.isRefreshing || snapshot.isLoadingInitial

        // 仅在数据实际变动时 reloadData；进入/退出 loadMore 状态时原地切换 Footer 菊花与文案，避免重建视图丢失动画
        if !onlyPaginationStatusChanged {
            collectionView.reloadData()
        }
        refreshFooter?.updatePositionAndVisibility()

        if !snapshot.isRefreshing {
            refreshHeader?.endRefreshing()
        }

        // 1. 顶部刷新失败轻提示
        if let failure = snapshot.lastFailure, case .refresh = failure.operation, !snapshot.items.isEmpty {
            setRefreshError(failure.message)
        } else {
            setRefreshError(nil)
        }

        // 2. 底部下一页加载/失败条
        if snapshot.isLoadingMore {
            setFooterState(.loading)
        } else if let failure = snapshot.lastFailure, case .loadMore = failure.operation, !snapshot.items.isEmpty {
            setFooterState(.failed(message: failure.message))
        } else {
            setFooterState(.hidden)
        }

        // 3. 主列表状态机（仅在无内容时展示居中整页状态）
        if snapshot.isLoadingInitial {
            setState(.loading)
        } else if let failure = snapshot.lastFailure, snapshot.items.isEmpty {
            setState(.error(message: failure.message))
        } else if snapshot.isEmpty {
            setState(.empty(
                title: emptyTitleOverride ?? ShellL10n.string(for: .empty),
                subtitle: emptySubtitleOverride
            ))
        } else if snapshot.query == nil && snapshot.items.isEmpty {
            setState(.idle)
        } else {
            setState(.loaded)
        }
    }

    // MARK: - 传统命令式数据与状态更新（完全向后兼容 + 统一代际校验）

    public func setState(_ newState: ShellListState) {
        self.currentState = newState
        switch newState {
        case .loading:
            setRefreshError(nil)
            statusStack.isHidden = !currentItems.isEmpty
            if currentItems.isEmpty {
                loadingIndicator.startAnimating()
                statusLabel.text = ShellL10n.string(for: .loading)
                retryButton.isHidden = true
            }
        case .idle, .loaded:
            loadingIndicator.stopAnimating()
            statusStack.isHidden = true
        case let .empty(title, subtitle):
            loadingIndicator.stopAnimating()
            setRefreshError(nil)
            setFooterState(.hidden)
            statusStack.isHidden = false
            statusLabel.text = subtitle.map { "\(title)\n\($0)" }.or(title)
            retryButton.isHidden = true
        case let .error(message):
            loadingIndicator.stopAnimating()
            if currentItems.isEmpty {
                // 首次加载失败：整页居中提示 + 重试按钮
                setRefreshError(nil)
                statusStack.isHidden = false
                statusLabel.text = message
                retryButton.isHidden = false
            } else {
                // 已有内容时刷新失败：保留内容并展示顶部轻提示 + 重试按钮
                statusStack.isHidden = true
                setRefreshError(message)
            }
        }
    }

    public func reload(items newItems: [Item], hasMore: Bool = true) {
        currentGeneration &+= 1
        self.currentItems = newItems
        self.hasMore = hasMore
        self.isLoadingMorePage = false
        setRefreshError(nil)
        setFooterState(.hidden)
        refreshHeader?.endRefreshing()
        collectionView.reloadData()

        if newItems.isEmpty {
            setState(.empty(
                title: emptyTitleOverride ?? ShellL10n.string(for: .empty),
                subtitle: emptySubtitleOverride
            ))
        } else {
            setState(.loaded)
        }
    }

    @discardableResult
    public func append(items moreItems: [Item], hasMore: Bool, generation: UInt64? = nil) -> Bool {
        guard validateGeneration(generation) else { return false }

        self.isLoadingMorePage = false
        self.hasMore = hasMore
        refreshHeader?.endRefreshing()

        if !moreItems.isEmpty {
            currentItems.append(contentsOf: moreItems)
            collectionView.reloadData()
            setState(.loaded)
        }
        setFooterState(.hidden)
        refreshFooter?.updatePositionAndVisibility()
        return true
    }

    /// 下一页加载失败（与 `append` / `finishLoadMore` 共享同一代际校验，旧回调不会覆盖新列表）
    @discardableResult
    public func failLoadMore(message: String, generation: UInt64? = nil) -> Bool {
        guard validateGeneration(generation) else { return false }

        self.isLoadingMorePage = false
        refreshHeader?.endRefreshing()
        if currentItems.isEmpty {
            setState(.error(message: message))
        } else {
            setFooterState(.failed(message: message))
        }
        return true
    }

    /// 结束分页加载（必须通过与 `append` 相同的代际校验，防止过期分页把新列表的 `hasMore` 改为 `false`）
    @discardableResult
    public func finishLoadMore(hasMore: Bool, generation: UInt64? = nil) -> Bool {
        guard validateGeneration(generation) else { return false }

        self.isLoadingMorePage = false
        self.hasMore = hasMore
        setFooterState(.hidden)
        refreshHeader?.endRefreshing()
        return true
    }

    /// 主动触发底部“重试本页”（等价于用户点击底部重试按钮）
    public func triggerRetryLoadMore() {
        handleRetryLoadMore()
    }

    /// 主动触发首屏或顶部刷新失败重试（等价于用户点击重试按钮）
    public func triggerRetryRefresh() {
        handleRetry()
    }

    // MARK: - 内部校验与状态条更新

    private func validateGeneration(_ generation: UInt64?) -> Bool {
        if let generation, generation != currentGeneration {
            return false
        }
        return true
    }

    private func setRefreshError(_ message: String?) {
        refreshErrorMessage = message
        refreshErrorLabel.text = message
        refreshErrorBanner.isHidden = (message == nil)
    }

    private func setFooterState(_ state: ShellListFooterState) {
        footerState = state
        syncRefreshFooter()
    }

    private func ensureRefreshFooterMounted() {
        if let existing = refreshFooter {
            existing.onLoadMore = { [weak self] in self?.triggerLoadMoreIfNeeded() }
            existing.onRetry = { [weak self] in self?.handleRetryLoadMore() }
        } else {
            let footer = ShellRefreshFooter { [weak self] in
                self?.triggerLoadMoreIfNeeded()
            }
            footer.onRetry = { [weak self] in
                self?.handleRetryLoadMore()
            }
            footer.isEmbeddedInSupplementaryView = usesNativeSupplementaryFooter
            footer.onVisibilityOrStateChange = { [weak self] in
                self?.syncMountedSupplementaryFooters()
            }
            refreshFooter = footer
            if !usesNativeSupplementaryFooter {
                collectionView.shellRefreshFooter = footer
            }
        }
        syncRefreshFooter()
    }

    private func syncRefreshFooter() {
        guard let footer = refreshFooter else { return }
        let shouldShow = !currentItems.isEmpty
        if !shouldShow {
            footer.setManuallyHidden(true)
            syncMountedSupplementaryFooters()
            return
        }
        footer.setManuallyHidden(false)
        switch footerState {
        case .loading:
            if footer.state == .noMoreData {
                footer.resetNoMoreData()
            }
            footer.beginRefreshing(triggerCallback: false)
        case let .failed(message):
            footer.endRefreshingWithError(message, animated: false)
        case .hidden:
            if hasMore {
                if footer.state == .noMoreData {
                    footer.resetNoMoreData()
                } else {
                    footer.endRefreshing(animated: false)
                }
            } else {
                footer.endRefreshingWithNoMoreData(animated: false)
            }
        }
        syncMountedSupplementaryFooters()
    }

    private func syncMountedSupplementaryFooters() {
        guard usesNativeSupplementaryFooter else { return }
        let visible = (refreshFooter != nil) && !currentItems.isEmpty
        mountedSupplementaryFooters.removeAll { $0.view == nil }
        for box in mountedSupplementaryFooters {
            box.view?.sync(
                from: refreshFooter,
                visible: visible,
                provider: footerRendererProvider,
                version: footerRendererVersion
            )
        }
    }

    private func triggerLoadMoreIfNeeded() {
        guard hasMore, !isLoadingMorePage, !currentItems.isEmpty else {
            syncRefreshFooter()
            return
        }
        if case .failed = footerState { return }
        isLoadingMorePage = true
        setFooterState(.loading)
        onLoadMore?(currentGeneration)
    }

    // MARK: - 内部搭建

    private func setupLayoutHierarchy() {
        rootStack.axis = .vertical
        rootStack.spacing = 0
        rootStack.alignment = .fill
        rootStack.distribution = .fill
        rootStack.translatesAutoresizingMaskIntoConstraints = false

        setupRefreshErrorBanner()
        setupCollectionView()

        rootStack.addArrangedSubview(refreshErrorBanner)
        rootStack.addArrangedSubview(collectionView)

        addSubview(rootStack)
        rootStack.shell.pinEdges(to: self)
    }

    private func setupRefreshErrorBanner() {
        refreshErrorBanner.isHidden = true
        refreshErrorBanner.backgroundColor = ShellColor.statusError.uiColor.withAlphaComponent(0.1)
        refreshErrorBanner.translatesAutoresizingMaskIntoConstraints = false

        refreshErrorLabel.numberOfLines = 2
        refreshErrorRetryButton.onTap { [weak self] in
            self?.handleRetry()
        }

        let row = ShellStack(axis: .horizontal, spacing: ShellMetrics.sm, alignment: .center)
        row.add([refreshErrorLabel, refreshErrorRetryButton])
        refreshErrorBanner.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: refreshErrorBanner.topAnchor, constant: ShellMetrics.sm),
            row.leadingAnchor.constraint(equalTo: refreshErrorBanner.leadingAnchor, constant: ShellMetrics.lg),
            row.trailingAnchor.constraint(equalTo: refreshErrorBanner.trailingAnchor, constant: -ShellMetrics.lg),
            row.bottomAnchor.constraint(equalTo: refreshErrorBanner.bottomAnchor, constant: -ShellMetrics.sm)
        ])
    }

    private func setupCollectionView() {
        collectionView.backgroundColor = .clear
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.register(ShellCollectionCell<CellContent>.self, forCellWithReuseIdentifier: cellReuseID)
        collectionView.register(
            ShellCollectionFooterSupplementaryView.self,
            forSupplementaryViewOfKind: UICollectionView.elementKindSectionFooter,
            withReuseIdentifier: footerReuseID
        )
    }

    private func setupStatusOverlay() {
        statusStack.isHidden = true
        statusLabel.numberOfLines = 0
        statusLabel.textAlignment = .center

        retryButton.isHidden = true
        retryButton.onTap { [weak self] in
            self?.handleRetry()
        }

        statusStack.add([loadingIndicator, statusLabel, retryButton])
        addSubview(statusStack)
        statusStack.shell.centerInSuperview()
        NSLayoutConstraint.activate([
            statusStack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: ShellMetrics.xl),
            statusStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -ShellMetrics.xl)
        ])
    }

    @objc private func handleRefresh() {
        currentGeneration &+= 1
        isLoadingMorePage = false
        setRefreshError(nil)
        setFooterState(.hidden)
        onRefresh?()
    }

    private func handleRetry() {
        setRefreshError(nil)
        if currentItems.isEmpty {
            setState(.loading)
        }
        onRefresh?()
    }

    private func handleRetryLoadMore() {
        guard !isLoadingMorePage else { return }
        if let onRetryLoadMore {
            isLoadingMorePage = true
            setFooterState(.loading)
            onRetryLoadMore()
        } else if let onLoadMore {
            isLoadingMorePage = true
            setFooterState(.loading)
            onLoadMore(currentGeneration)
        }
    }

    // MARK: - UICollectionViewDataSource & Delegate

    public func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        currentItems.count
    }

    public func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        guard let cell = collectionView.dequeueReusableCell(
            withReuseIdentifier: cellReuseID,
            for: indexPath
        ) as? ShellCollectionCell<CellContent> else {
            return UICollectionViewCell()
        }
        configureCell(cell.content, currentItems[indexPath.item], indexPath)
        return cell
    }

    public func collectionView(
        _ collectionView: UICollectionView,
        viewForSupplementaryElementOfKind kind: String,
        at indexPath: IndexPath
    ) -> UICollectionReusableView {
        guard kind == UICollectionView.elementKindSectionFooter,
              let view = collectionView.dequeueReusableSupplementaryView(
                  ofKind: kind,
                  withReuseIdentifier: footerReuseID,
                  for: indexPath
              ) as? ShellCollectionFooterSupplementaryView else {
            return UICollectionReusableView()
        }
        if !mountedSupplementaryFooters.contains(where: { $0.view === view }) {
            mountedSupplementaryFooters.append(WeakSupplementaryFooterBox(view: view))
        }
        let visible = (refreshFooter != nil) && !currentItems.isEmpty
        view.sync(
            from: refreshFooter,
            visible: visible,
            provider: footerRendererProvider,
            version: footerRendererVersion
        )
        return view
    }

    public func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard indexPath.item < currentItems.count else { return }
        onSelect?(currentItems[indexPath.item], indexPath)
    }

    public func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        if !usesNativeSupplementaryFooter && indexPath.item == currentItems.count - 1 {
            refreshFooter?.updateFrameToContentBottom(knownLastCellMaxY: cell.frame.maxY)
        }
        guard hasMore, !isLoadingMorePage, !currentItems.isEmpty else { return }
        if case .failed = footerState { return }

        // 无窗口环境（如单元测试直接调用 delegate）保持同步按 prefetchOffsetFromEnd 触发
        if collectionView.window == nil {
            let triggerIndex = max(0, currentItems.count - 1 - prefetchOffsetFromEnd)
            if indexPath.item >= triggerIndex {
                triggerLoadMoreIfNeeded()
            }
            return
        }

        // 真实窗口环境：仅在显式配置了提前预取（prefetchOffsetFromEnd > 0）且用户已主动滚动时才提前预取；
        // prefetchOffsetFromEnd == 0（MJRefresh 模式）统一交由滚动露出 Footer 时触发，确保用户清晰看到底部加载过程
        if prefetchOffsetFromEnd > 0,
           collectionView.isDragging || collectionView.isDecelerating {
            let triggerIndex = max(0, currentItems.count - 1 - prefetchOffsetFromEnd)
            if indexPath.item >= triggerIndex {
                triggerLoadMoreIfNeeded()
            }
        }
    }

    public func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard usesNativeSupplementaryFooter else { return }
        guard hasMore, !isLoadingMorePage, !currentItems.isEmpty else { return }
        if case .failed = footerState { return }
        guard let footer = refreshFooter, footer.isAutomaticallyRefresh else { return }

        let visibleHeight = scrollView.bounds.height
        let insetTop = scrollView.adjustedContentInset.top
        let insetBottom = scrollView.adjustedContentInset.bottom
        let contentHeight = scrollView.contentSize.height
        guard visibleHeight > 0, contentHeight > 0 else { return }

        // 内容超过一屏：当用户向下滚动使底部 Footer 露出至少一半高度（肉眼清晰可见）时自动触发加载
        let scrollableRange = contentHeight + insetTop + insetBottom - visibleHeight
        if scrollableRange > 0 {
            let triggerRatio = min(1, max(0.2, footer.triggerAutomaticallyRefreshPercent * 0.6))
            let thresholdY = contentHeight + insetBottom - visibleHeight - footer.footerHeight * (1 - triggerRatio)
            if scrollView.contentOffset.y >= thresholdY && scrollView.contentOffset.y > -insetTop + 4 {
                triggerLoadMoreIfNeeded()
            }
        }
    }

    public func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        guard usesNativeSupplementaryFooter else { return }
        guard hasMore, !isLoadingMorePage, !currentItems.isEmpty else { return }
        if case .failed = footerState { return }

        // 内容不足一屏时：用户主动上拉松手即可触发下一页加载
        let insetTop = scrollView.adjustedContentInset.top
        if scrollView.contentOffset.y > -insetTop + 20 {
            triggerLoadMoreIfNeeded()
        }
    }
}
