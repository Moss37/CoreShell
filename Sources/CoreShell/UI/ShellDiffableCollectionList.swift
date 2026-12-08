import UIKit

public struct ShellSectionModel<SectionID: Hashable & Sendable, Item: Hashable & Sendable>: Sendable {
    public let id: SectionID
    public let title: String?
    public let subtitle: String?
    public var items: [Item]

    public init(
        id: SectionID,
        title: String? = nil,
        subtitle: String? = nil,
        items: [Item] = []
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.items = items
    }
}

/// 便捷别名：仅需自定义 Header 的多分组增量列表
public typealias ShellDiffableHeaderList<
    SectionID: Hashable & Sendable,
    Item: Hashable & Sendable,
    CellContent: UIView,
    HeaderContent: UIView
> = ShellDiffableCollectionList<SectionID, Item, CellContent, HeaderContent, UIView>

/// 便捷别名：无头尾视图的多分组增量列表
public typealias ShellDiffablePlainList<
    SectionID: Hashable & Sendable,
    Item: Hashable & Sendable,
    CellContent: UIView
> = ShellDiffableCollectionList<SectionID, Item, CellContent, UIView, UIView>

/// 基于 UICollectionViewDiffableDataSource 的多分组增量刷新列表组件
/// 支持按唯一标识局部增/删/更新（reconfigureItems）、自动去重防崩溃、Header/Footer 与跨 Section 触底分页
@MainActor
public final class ShellDiffableCollectionList<
    SectionID: Hashable & Sendable,
    Item: Hashable & Sendable,
    CellContent: UIView,
    HeaderContent: UIView,
    FooterContent: UIView
>: UIView, UICollectionViewDelegate {

    public typealias SectionType = ShellSectionModel<SectionID, Item>
    public typealias DataSource = UICollectionViewDiffableDataSource<SectionID, Item>
    public typealias Snapshot = NSDiffableDataSourceSnapshot<SectionID, Item>

    public typealias ConfigureCell = @MainActor (_ view: CellContent, _ item: Item, _ indexPath: IndexPath) -> Void
    public typealias ConfigureHeader = @MainActor (_ view: HeaderContent, _ section: SectionType, _ sectionIndex: Int) -> Void
    public typealias ConfigureFooter = @MainActor (_ view: FooterContent, _ section: SectionType, _ sectionIndex: Int) -> Void
    public typealias SelectItem = @MainActor (_ item: Item, _ indexPath: IndexPath) -> Void

    public var view: UIView { self }
    public let collectionView: UICollectionView

    public private(set) var currentSections: [SectionType] = []
    public private(set) var currentState: ShellListState = .idle
    public private(set) var currentStatus: ShellListStatus = .idle
    public private(set) var isLoadingMorePage = false
    public private(set) var hasMore = true
    public private(set) var currentGeneration: UInt64 = 0

    private var dataSource: DataSource!
    private let prefetchOffsetFromEnd: Int
    private let configureCell: ConfigureCell
    private let configureHeader: ConfigureHeader?
    private let configureFooter: ConfigureFooter?

    private var onSelect: SelectItem?
    private var onRefresh: (@MainActor () -> Void)?
    private var onLoadMore: (@MainActor (_ generation: UInt64) -> Void)?
    private var onStatusActionHandler: (@MainActor () -> Void)?

    public private(set) var refreshHeader: ShellRefreshHeader?
    public let statusView = ShellDefaultStatusView()
    private let cellReuseID = "ShellDiffCellID"
    private let headerReuseID = "ShellDiffHeaderID"
    private let footerReuseID = "ShellDiffFooterID"

    public init(
        layout: UICollectionViewLayout? = nil,
        prefetchOffsetFromEnd: Int = 3,
        configureCell: @escaping ConfigureCell,
        configureHeader: ConfigureHeader? = nil,
        configureFooter: ConfigureFooter? = nil
    ) {
        let resolvedLayout = layout.or(
            ShellSectionedCollectionList<SectionID, Item, CellContent, HeaderContent, FooterContent>.makeSectionedLayout(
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

        setupViews()
        setupDataSource()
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
    public func enablePullToRefresh(_ handler: @escaping @MainActor () -> Void) -> Self {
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
    public func enablePagination(_ handler: @escaping @MainActor () -> Void) -> Self {
        self.onLoadMore = { _ in handler() }
        return self
    }

    @discardableResult
    public func enablePaginationWithGeneration(_ handler: @escaping @MainActor (_ generation: UInt64) -> Void) -> Self {
        self.onLoadMore = handler
        return self
    }

    @discardableResult
    public func onStatusAction(_ handler: @escaping @MainActor () -> Void) -> Self {
        self.onStatusActionHandler = handler
        return self
    }

    public func setStatus(_ newStatus: ShellListStatus) {
        self.currentStatus = newStatus
        let hasItems = currentSections.contains { !$0.items.isEmpty }
        statusView.render(status: newStatus, hasExistingItems: hasItems)
        if case let .error(message, _) = newStatus, hasItems {
            Shell.hud.toast(message, style: .error)
        }
    }

    private func syncStatusAfterDataChange() {
        let hasItems = currentSections.contains { !$0.items.isEmpty }
        currentState = hasItems ? .loaded : .empty()
        setStatus(hasItems ? .loaded : .empty())
    }

    // MARK: - 增量与全量数据更新（内置去重，杜绝重复 ID 触发 DiffableDataSource 崩溃）

    public var currentSnapshot: Snapshot {
        dataSource.snapshot()
    }

    public func reload(sections newSections: [SectionType], hasMore: Bool = true, animated: Bool = true) {
        currentGeneration &+= 1
        self.hasMore = hasMore
        self.isLoadingMorePage = false
        refreshHeader?.endRefreshing()

        var seenSections = Set<SectionID>()
        var seenItems = Set<Item>()
        var sanitizedSections: [SectionType] = []
        var snapshot = Snapshot()

        for section in newSections {
            guard seenSections.insert(section.id).inserted else { continue }
            let uniqueItems = section.items.filter { seenItems.insert($0).inserted }
            var copy = section
            copy.items = uniqueItems
            sanitizedSections.append(copy)

            snapshot.appendSections([copy.id])
            if !uniqueItems.isEmpty {
                snapshot.appendItems(uniqueItems, toSection: copy.id)
            }
        }

        self.currentSections = sanitizedSections
        dataSource.apply(snapshot, animatingDifferences: animated)
        syncStatusAfterDataChange()
    }

    @discardableResult
    public func append(
        items newItems: [Item],
        toSection sectionID: SectionID,
        hasMore: Bool,
        animated: Bool = true,
        generation: UInt64? = nil
    ) -> Bool {
        if let generation, generation != currentGeneration {
            return false
        }
        self.isLoadingMorePage = false
        self.hasMore = hasMore
        refreshHeader?.endRefreshing()

        guard !newItems.isEmpty,
              let idx = currentSections.firstIndex(where: { $0.id == sectionID }) else {
            return true
        }

        var snapshot = dataSource.snapshot()
        var existing = Set(snapshot.itemIdentifiers)
        let uniqueNew = newItems.filter { existing.insert($0).inserted }
        guard !uniqueNew.isEmpty else { return true }

        currentSections[idx].items.append(contentsOf: uniqueNew)
        if !snapshot.sectionIdentifiers.contains(sectionID) {
            snapshot.appendSections([sectionID])
        }
        snapshot.appendItems(uniqueNew, toSection: sectionID)
        currentState = .loaded
        dataSource.apply(snapshot, animatingDifferences: animated)
        return true
    }

    /// 局部原位重绘指定条目（不销毁重建 Cell）
    public func reconfigure(items targetItems: [Item], animated: Bool = true) {
        guard !targetItems.isEmpty else { return }
        var snapshot = dataSource.snapshot()
        let existing = Set(snapshot.itemIdentifiers)
        let valid = targetItems.filter { existing.contains($0) }
        guard !valid.isEmpty else { return }

        snapshot.reconfigureItems(valid)
        dataSource.apply(snapshot, animatingDifferences: animated)
    }

    /// 按唯一标识增量删除条目
    public func delete(items targetItems: [Item], animated: Bool = true) {
        guard !targetItems.isEmpty else { return }
        let targetSet = Set(targetItems)

        for i in currentSections.indices {
            currentSections[i].items.removeAll { targetSet.contains($0) }
        }

        var snapshot = dataSource.snapshot()
        let existing = Set(snapshot.itemIdentifiers)
        let toDelete = targetItems.filter { existing.contains($0) }
        guard !toDelete.isEmpty else { return }

        snapshot.deleteItems(toDelete)
        dataSource.apply(snapshot, animatingDifferences: animated)
        syncStatusAfterDataChange()
    }

    // MARK: - 内部初始化

    private func setupViews() {
        backgroundColor = .clear
        collectionView.backgroundColor = .clear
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
        collectionView.backgroundView = statusView
    }

    private func setupDataSource() {
        dataSource = DataSource(collectionView: collectionView) { [weak self] cv, indexPath, item in
            guard let self,
                  let cell = cv.dequeueReusableCell(
                      withReuseIdentifier: self.cellReuseID,
                      for: indexPath
                  ) as? ShellCollectionCell<CellContent> else {
                return UICollectionViewCell()
            }
            self.configureCell(cell.content, item, indexPath)
            return cell
        }

        dataSource.supplementaryViewProvider = { [weak self] cv, kind, indexPath in
            guard let self, self.currentSections.indices.contains(indexPath.section) else { return nil }
            let sectionModel = self.currentSections[indexPath.section]

            if kind == UICollectionView.elementKindSectionHeader,
               let configureHeader = self.configureHeader,
               let header = cv.dequeueReusableSupplementaryView(
                   ofKind: kind,
                   withReuseIdentifier: self.headerReuseID,
                   for: indexPath
               ) as? ShellSupplementaryView<HeaderContent> {
                configureHeader(header.content, sectionModel, indexPath.section)
                return header
            }

            if kind == UICollectionView.elementKindSectionFooter,
               let configureFooter = self.configureFooter,
               let footer = cv.dequeueReusableSupplementaryView(
                   ofKind: kind,
                   withReuseIdentifier: self.footerReuseID,
                   for: indexPath
               ) as? ShellSupplementaryView<FooterContent> {
                configureFooter(footer.content, sectionModel, indexPath.section)
                return footer
            }

            return nil
        }
    }

    @objc private func handleRefresh() {
        currentGeneration &+= 1
        isLoadingMorePage = false
        onRefresh?()
    }

    // MARK: - UICollectionViewDelegate

    public func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let item = dataSource.itemIdentifier(for: indexPath) else { return }
        onSelect?(item, indexPath)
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

public extension ShellDiffableCollectionList where HeaderContent == UIView, FooterContent == UIView {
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

public extension ShellDiffableCollectionList where FooterContent == UIView {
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
