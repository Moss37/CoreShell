import UIKit

public struct ShellListSection<SectionID: Hashable & Sendable, Item: Sendable>: Sendable {
    public let id: SectionID
    public let title: String?
    public let subtitle: String?
    public var items: [Item]

    public init(
        id: SectionID,
        title: String? = nil,
        subtitle: String? = nil,
        items: [Item]
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.items = items
    }
}

/// 通用头/尾视图宿主：将任意业务 UIView 贴满 UICollectionReusableView
@MainActor
public final class ShellSupplementaryView<Content: UIView>: UICollectionReusableView {
    public let content: Content

    public override init(frame: CGRect) {
        self.content = Content()
        super.init(frame: frame)
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: topAnchor),
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

/// 便捷别名：仅有 Cell，无 Section Header / Footer 的列表
public typealias ShellPlainList<
    SectionID: Hashable & Sendable,
    Item: Sendable,
    CellContent: UIView
> = ShellSectionedCollectionList<SectionID, Item, CellContent, UIView, UIView>

/// 便捷别名：带有 Section Header，无 Footer 的列表
public typealias ShellHeaderList<
    SectionID: Hashable & Sendable,
    Item: Sendable,
    CellContent: UIView,
    HeaderContent: UIView
> = ShellSectionedCollectionList<SectionID, Item, CellContent, HeaderContent, UIView>

/// 便捷别名：完整支持 Section Header 与 Footer 的列表
public typealias ShellSectionedList<
    SectionID: Hashable & Sendable,
    Item: Sendable,
    CellContent: UIView,
    HeaderContent: UIView,
    FooterContent: UIView
> = ShellSectionedCollectionList<SectionID, Item, CellContent, HeaderContent, FooterContent>

/// 便捷别名：仅需自定义 Header 时省略 Footer 泛型参数
public typealias ShellHeaderCollectionList<
    SectionID: Hashable & Sendable,
    Item: Sendable,
    CellContent: UIView,
    HeaderContent: UIView
> = ShellSectionedCollectionList<SectionID, Item, CellContent, HeaderContent, UIView>

/// 便捷别名：无自定义头尾视图的多分组列表
public typealias ShellGroupedCollectionList<
    SectionID: Hashable & Sendable,
    Item: Sendable,
    CellContent: UIView
> = ShellSectionedCollectionList<SectionID, Item, CellContent, UIView, UIView>

/// 多分组泛型列表组件：支持自定义 Section Header / Footer、下拉刷新、跨 Section 触底分页与代际令牌防过期覆盖
@MainActor
public final class ShellSectionedCollectionList<
    SectionID: Hashable & Sendable,
    Item: Sendable,
    CellContent: UIView,
    HeaderContent: UIView,
    FooterContent: UIView
>: UIView, UICollectionViewDataSource, UICollectionViewDelegate {

    public typealias SectionModel = ShellListSection<SectionID, Item>
    public typealias ConfigureCell = @MainActor (_ view: CellContent, _ item: Item, _ indexPath: IndexPath) -> Void
    public typealias ConfigureHeader = @MainActor (_ view: HeaderContent, _ section: SectionModel, _ sectionIndex: Int) -> Void
    public typealias ConfigureFooter = @MainActor (_ view: FooterContent, _ section: SectionModel, _ sectionIndex: Int) -> Void
    public typealias SelectItem = @MainActor (_ item: Item, _ indexPath: IndexPath) -> Void
    public typealias RefreshAction = @MainActor () -> Void
    public typealias LoadMoreAction = @MainActor () -> Void
    public typealias GenerationLoadMoreAction = @MainActor (_ generation: UInt64) -> Void

    public var view: UIView { self }
    public let collectionView: UICollectionView

    public private(set) var currentSections: [SectionModel] = []
    public private(set) var currentState: ShellListState = .idle
    public private(set) var currentStatus: ShellListStatus = .idle
    public private(set) var isLoadingMorePage = false
    public private(set) var hasMore = true
    public private(set) var currentGeneration: UInt64 = 0

    private let prefetchOffsetFromEnd: Int
    private let configureCell: ConfigureCell
    private let configureHeader: ConfigureHeader?
    private let configureFooter: ConfigureFooter?
    private var onSelect: SelectItem?
    private var onRefresh: RefreshAction?
    private var onLoadMore: GenerationLoadMoreAction?
    private var onStatusActionHandler: (@MainActor () -> Void)?

    public private(set) var refreshHeader: ShellRefreshHeader?
    public let statusView = ShellDefaultStatusView()

    private let cellReuseID = "ShellSectionedCellID"
    private let headerReuseID = "ShellSectionedHeaderID"
    private let footerReuseID = "ShellSectionedFooterID"

    /// 便捷多分组 CompositionalLayout 工厂（支持自撑高 Cell/Header/Footer 与可选吸顶 Header）
    public static func makeSectionedLayout(
        hasHeader: Bool = false,
        hasFooter: Bool = false,
        pinHeader: Bool = false,
        estimatedItemHeight: CGFloat = 56,
        estimatedHeaderHeight: CGFloat = 36,
        estimatedFooterHeight: CGFloat = 28,
        spacing: CGFloat = ShellMetrics.sm,
        insets: NSDirectionalEdgeInsets = NSDirectionalEdgeInsets(
            top: ShellMetrics.sm,
            leading: ShellMetrics.lg,
            bottom: ShellMetrics.md,
            trailing: ShellMetrics.lg
        )
    ) -> UICollectionViewCompositionalLayout {
        UICollectionViewCompositionalLayout { _, _ in
            let itemSize = NSCollectionLayoutSize(
                widthDimension: .fractionalWidth(1.0),
                heightDimension: .estimated(estimatedItemHeight)
            )
            let item = NSCollectionLayoutItem(layoutSize: itemSize)
            let group = NSCollectionLayoutGroup.vertical(layoutSize: itemSize, subitems: [item])

            let section = NSCollectionLayoutSection(group: group)
            section.interGroupSpacing = spacing
            section.contentInsets = insets

            var boundaryItems: [NSCollectionLayoutBoundarySupplementaryItem] = []
            if hasHeader {
                let headerSize = NSCollectionLayoutSize(
                    widthDimension: .fractionalWidth(1.0),
                    heightDimension: .estimated(estimatedHeaderHeight)
                )
                let header = NSCollectionLayoutBoundarySupplementaryItem(
                    layoutSize: headerSize,
                    elementKind: UICollectionView.elementKindSectionHeader,
                    alignment: .top
                )
                header.pinToVisibleBounds = pinHeader
                boundaryItems.append(header)
            }
            if hasFooter {
                let footerSize = NSCollectionLayoutSize(
                    widthDimension: .fractionalWidth(1.0),
                    heightDimension: .estimated(estimatedFooterHeight)
                )
                let footer = NSCollectionLayoutBoundarySupplementaryItem(
                    layoutSize: footerSize,
                    elementKind: UICollectionView.elementKindSectionFooter,
                    alignment: .bottom
                )
                boundaryItems.append(footer)
            }
            section.boundarySupplementaryItems = boundaryItems
            return section
        }
    }

    public init(
        layout: UICollectionViewLayout? = nil,
        prefetchOffsetFromEnd: Int = 3,
        configureCell: @escaping ConfigureCell,
        configureHeader: ConfigureHeader? = nil,
        configureFooter: ConfigureFooter? = nil
    ) {
        let resolvedLayout = layout.or(
            Self.makeSectionedLayout(
                hasHeader: configureHeader != nil,
                hasFooter: configureFooter != nil
            )
        )
        self.collectionView = UICollectionView(frame: .zero, collectionViewLayout: resolvedLayout)
        self.prefetchOffsetFromEnd = max(0, prefetchOffsetFromEnd)
        self.configureCell = configureCell
        self.configureHeader = configureHeader
        self.configureFooter = configureFooter
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        setupCollectionView()
        setupStatusOverlay()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - 链式配置

    @discardableResult
    public func onSelect(_ handler: @escaping SelectItem) -> Self {
        self.onSelect = handler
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

    /// 替换为自定义 `ShellRefreshHeader`（支持任意继承子类、序列帧或自定义视图）
    @discardableResult
    public func setRefreshHeader(_ header: ShellRefreshHeader) -> Self {
        header.onRefresh = { [weak self] in self?.handleRefresh() }
        refreshHeader = header
        collectionView.shellRefreshHeader = header
        return self
    }

    @discardableResult
    public func enablePagination(_ handler: @escaping LoadMoreAction) -> Self {
        self.onLoadMore = { _ in handler() }
        return self
    }

    @discardableResult
    public func enablePaginationWithGeneration(_ handler: @escaping GenerationLoadMoreAction) -> Self {
        self.onLoadMore = handler
        return self
    }

    @discardableResult
    public func onStatusAction(_ handler: @escaping @MainActor () -> Void) -> Self {
        self.onStatusActionHandler = handler
        return self
    }

    // MARK: - 状态与数据驱动

    public func setStatus(_ newStatus: ShellListStatus) {
        self.currentStatus = newStatus
        let hasItems = currentSections.contains { !$0.items.isEmpty }
        statusView.render(status: newStatus, hasExistingItems: hasItems)
        if case let .error(message, _) = newStatus, hasItems {
            Shell.hud.toast(message, style: .error)
        }
    }

    public func setState(_ newState: ShellListState) {
        self.currentState = newState
        switch newState {
        case .idle: setStatus(.idle)
        case .loading: setStatus(.loading())
        case .loaded: setStatus(.loaded)
        case let .empty(title, subtitle): setStatus(.empty(title: title, subtitle: subtitle))
        case let .error(message): setStatus(.error(message: message))
        }
    }

    private func syncStatusAfterDataChange() {
        let hasItems = currentSections.contains { !$0.items.isEmpty }
        currentState = hasItems ? .loaded : .empty()
        setStatus(hasItems ? .loaded : .empty())
    }

    public func reload(sections newSections: [SectionModel], hasMore: Bool = true) {
        currentGeneration &+= 1
        self.currentSections = newSections
        self.hasMore = hasMore
        self.isLoadingMorePage = false
        refreshHeader?.endRefreshing()
        collectionView.reloadData()
        syncStatusAfterDataChange()
    }

    @discardableResult
    public func appendItems(
        _ newItems: [Item],
        toSectionAt sectionIndex: Int,
        hasMore: Bool,
        generation: UInt64? = nil
    ) -> Bool {
        if let generation, generation != currentGeneration {
            return false
        }
        self.isLoadingMorePage = false
        self.hasMore = hasMore
        refreshHeader?.endRefreshing()

        guard currentSections.indices.contains(sectionIndex), !newItems.isEmpty else { return true }
        let startItemIndex = currentSections[sectionIndex].items.count
        currentSections[sectionIndex].items.append(contentsOf: newItems)

        if collectionView.window != nil,
           sectionIndex < collectionView.numberOfSections,
           collectionView.numberOfItems(inSection: sectionIndex) == startItemIndex {
            let indexPaths = (startItemIndex..<currentSections[sectionIndex].items.count).map {
                IndexPath(item: $0, section: sectionIndex)
            }
            collectionView.insertItems(at: indexPaths)
        } else {
            collectionView.reloadData()
        }
        setState(.loaded)
        return true
    }

    @discardableResult
    public func appendSections(
        _ newSections: [SectionModel],
        hasMore: Bool,
        generation: UInt64? = nil
    ) -> Bool {
        if let generation, generation != currentGeneration {
            return false
        }
        self.isLoadingMorePage = false
        self.hasMore = hasMore
        refreshHeader?.endRefreshing()

        guard !newSections.isEmpty else { return true }
        let startSectionIndex = currentSections.count
        currentSections.append(contentsOf: newSections)

        if collectionView.window != nil, collectionView.numberOfSections == startSectionIndex {
            let indexSet = IndexSet(integersIn: startSectionIndex..<currentSections.count)
            collectionView.insertSections(indexSet)
        } else {
            collectionView.reloadData()
        }
        setState(.loaded)
        return true
    }

    // MARK: - 内部搭建

    private func setupCollectionView() {
        collectionView.backgroundColor = .clear
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.register(ShellCollectionCell<CellContent>.self, forCellWithReuseIdentifier: cellReuseID)

        if configureHeader != nil {
            collectionView.register(
                ShellSupplementaryView<HeaderContent>.self,
                forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader,
                withReuseIdentifier: headerReuseID
            )
        }

        if configureFooter != nil {
            collectionView.register(
                ShellSupplementaryView<FooterContent>.self,
                forSupplementaryViewOfKind: UICollectionView.elementKindSectionFooter,
                withReuseIdentifier: footerReuseID
            )
        }

        addSubview(collectionView)
        collectionView.shell.pinEdges(to: self)
    }

    private func setupStatusOverlay() {
        statusView.isHidden = true
        statusView.onAction = { [weak self] in
            guard let self else { return }
            if let custom = self.onStatusActionHandler {
                custom()
            } else {
                self.setStatus(.loading())
                self.onRefresh?()
            }
        }
        // 挂载到 backgroundView，既能响应状态按钮点击，又不会吞掉下拉刷新手势
        collectionView.backgroundView = statusView
    }

    @objc private func handleRefresh() {
        currentGeneration &+= 1
        isLoadingMorePage = false
        onRefresh?()
    }

    private func handleRetry() {
        setState(.loading)
        onRefresh?()
    }

    // MARK: - UICollectionViewDataSource & Delegate

    public func numberOfSections(in collectionView: UICollectionView) -> Int {
        currentSections.count
    }

    public func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        guard currentSections.indices.contains(section) else { return 0 }
        return currentSections[section].items.count
    }

    public func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        guard currentSections.indices.contains(indexPath.section),
              currentSections[indexPath.section].items.indices.contains(indexPath.item),
              let cell = collectionView.dequeueReusableCell(
                  withReuseIdentifier: cellReuseID,
                  for: indexPath
              ) as? ShellCollectionCell<CellContent> else {
            return UICollectionViewCell()
        }
        configureCell(cell.content, currentSections[indexPath.section].items[indexPath.item], indexPath)
        return cell
    }

    public func collectionView(
        _ collectionView: UICollectionView,
        viewForSupplementaryElementOfKind kind: String,
        at indexPath: IndexPath
    ) -> UICollectionReusableView {
        guard currentSections.indices.contains(indexPath.section) else {
            return UICollectionReusableView()
        }
        let section = currentSections[indexPath.section]
        if kind == UICollectionView.elementKindSectionHeader,
           let configureHeader,
           let view = collectionView.dequeueReusableSupplementaryView(
               ofKind: kind,
               withReuseIdentifier: headerReuseID,
               for: indexPath
           ) as? ShellSupplementaryView<HeaderContent> {
            configureHeader(view.content, section, indexPath.section)
            return view
        }

        if kind == UICollectionView.elementKindSectionFooter,
           let configureFooter,
           let view = collectionView.dequeueReusableSupplementaryView(
               ofKind: kind,
               withReuseIdentifier: footerReuseID,
               for: indexPath
           ) as? ShellSupplementaryView<FooterContent> {
            configureFooter(view.content, section, indexPath.section)
            return view
        }

        return UICollectionReusableView()
    }

    public func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard currentSections.indices.contains(indexPath.section),
              currentSections[indexPath.section].items.indices.contains(indexPath.item) else { return }
        onSelect?(currentSections[indexPath.section].items[indexPath.item], indexPath)
    }

    public func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        guard hasMore, !isLoadingMorePage,
              let lastSection = currentSections.last,
              !lastSection.items.isEmpty else { return }
        let lastSectionIndex = currentSections.count - 1
        guard indexPath.section == lastSectionIndex else { return }

        let triggerIndex = max(0, lastSection.items.count - 1 - prefetchOffsetFromEnd)
        if indexPath.item >= triggerIndex {
            isLoadingMorePage = true
            onLoadMore?(currentGeneration)
        }
    }
}

// MARK: - 便捷初始化扩展与常用布局工厂

public extension ShellSectionedCollectionList where HeaderContent == UIView, FooterContent == UIView {
    /// 最简初始化：仅配置 Cell 渲染，不注册 Header / Footer
    convenience init(
        layout: UICollectionViewLayout? = nil,
        prefetchOffsetFromEnd: Int = 3,
        configureCell: @escaping ConfigureCell
    ) {
        self.init(
            layout: layout,
            prefetchOffsetFromEnd: prefetchOffsetFromEnd,
            configureCell: configureCell,
            configureHeader: nil,
            configureFooter: nil
        )
    }
}

public extension ShellSectionedCollectionList where FooterContent == UIView {
    /// 仅配置 Cell 与 Section Header 的便捷初始化
    convenience init(
        layout: UICollectionViewLayout? = nil,
        prefetchOffsetFromEnd: Int = 3,
        configureCell: @escaping ConfigureCell,
        configureHeader: @escaping ConfigureHeader
    ) {
        self.init(
            layout: layout,
            prefetchOffsetFromEnd: prefetchOffsetFromEnd,
            configureCell: configureCell,
            configureHeader: configureHeader,
            configureFooter: nil
        )
    }
}

public extension UICollectionViewLayout {
    /// 常用单列分组列表默认布局，减少业务侧重复写 CompositionalLayout 样板
    @MainActor
    static func shellInsetGroupedLayout(
        estimatedRowHeight: CGFloat = 52,
        estimatedHeaderHeight: CGFloat = 34,
        hasHeader: Bool = false,
        hasFooter: Bool = false
    ) -> UICollectionViewLayout {
        UICollectionViewCompositionalLayout { _, _ in
            let itemSize = NSCollectionLayoutSize(
                widthDimension: .fractionalWidth(1.0),
                heightDimension: .estimated(estimatedRowHeight)
            )
            let item = NSCollectionLayoutItem(layoutSize: itemSize)
            let group = NSCollectionLayoutGroup.vertical(layoutSize: itemSize, subitems: [item])

            let section = NSCollectionLayoutSection(group: group)
            section.interGroupSpacing = ShellMetrics.sm
            section.contentInsets = NSDirectionalEdgeInsets(
                top: 6,
                leading: ShellMetrics.lg,
                bottom: 10,
                trailing: ShellMetrics.lg
            )

            var supplements: [NSCollectionLayoutBoundarySupplementaryItem] = []
            if hasHeader {
                let headerSize = NSCollectionLayoutSize(
                    widthDimension: .fractionalWidth(1.0),
                    heightDimension: .estimated(estimatedHeaderHeight)
                )
                supplements.append(
                    NSCollectionLayoutBoundarySupplementaryItem(
                        layoutSize: headerSize,
                        elementKind: UICollectionView.elementKindSectionHeader,
                        alignment: .top
                    )
                )
            }
            if hasFooter {
                let footerSize = NSCollectionLayoutSize(
                    widthDimension: .fractionalWidth(1.0),
                    heightDimension: .estimated(28)
                )
                supplements.append(
                    NSCollectionLayoutBoundarySupplementaryItem(
                        layoutSize: footerSize,
                        elementKind: UICollectionView.elementKindSectionFooter,
                        alignment: .bottom
                    )
                )
            }
            section.boundarySupplementaryItems = supplements
            return section
        }
    }
}
