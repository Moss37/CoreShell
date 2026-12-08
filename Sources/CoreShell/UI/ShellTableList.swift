import UIKit

/// 通用泛型 TableView Cell 宿主：将任意业务 UIView 贴满 UITableViewCell.contentView
@MainActor
public final class ShellTableCell<Content: UIView>: UITableViewCell {
    public let content: Content

    public override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        self.content = Content()
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        content.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(content)
        content.shell.pinEdges(to: contentView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// 通用数据驱动列表组件（基于 UITableView，内置下拉刷新、三态空/错浮层、左滑删除、批量编辑与零样板配置）
@MainActor
public final class ShellTableList<Item>: UIView, UITableViewDataSource, UITableViewDelegate {
    public typealias ConfigureRow = @MainActor (_ cell: UITableViewCell, _ item: Item, _ indexPath: IndexPath) -> Void
    public typealias SelectRow = @MainActor (_ item: Item, _ indexPath: IndexPath) -> Void
    public typealias SwipeActionsProvider = @MainActor (_ item: Item, _ indexPath: IndexPath) -> [UIContextualAction]

    public let tableView: UITableView
    public let statusView = ShellDefaultStatusView()
    public private(set) var items: [Item] = []

    private let configureRow: ConfigureRow
    private var onSelect: SelectRow?
    private var onDelete: SelectRow?
    private var trailingActionsProvider: SwipeActionsProvider?
    private var onRefresh: (@MainActor () -> Void)?
    public private(set) var refreshHeader: ShellRefreshHeader?
    private let reuseID = "ShellTableListCell"

    public init(
        style: UITableView.Style = .plain,
        rowHeight: CGFloat = UITableView.automaticDimension,
        configureRow: @escaping ConfigureRow
    ) {
        self.tableView = UITableView(frame: .zero, style: style)
        self.configureRow = configureRow
        super.init(frame: .zero)
        self.tableView.rowHeight = rowHeight
        setupUI()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setupUI() {
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: reuseID)
        addSubview(tableView)
        tableView.shell.pinEdges(to: self)

        statusView.isHidden = true
        addSubview(statusView)
        statusView.shell.pinEdges(to: self)
    }

    /// 渲染最新数据列表，并自动维护空态浮层与停止下拉刷新
    public func render(
        items newItems: [Item],
        emptyTitle: String = ShellL10n.string(for: .empty),
        emptySubtitle: String? = nil
    ) {
        items = newItems
        tableView.reloadData()
        if refreshHeader?.isRefreshing == true {
            refreshHeader?.endRefreshing()
        }
        if newItems.isEmpty {
            statusView.render(status: .empty(title: emptyTitle, subtitle: emptySubtitle), hasExistingItems: false)
        } else {
            statusView.render(status: .loaded, hasExistingItems: true)
        }
    }

    /// 渲染加载/错误状态浮层
    public func renderStatus(_ status: ShellListStatus, retryAction: (@MainActor () -> Void)? = nil) {
        if let retryAction {
            statusView.onAction = retryAction
        }
        statusView.render(status: status, hasExistingItems: !items.isEmpty)
        if refreshHeader?.isRefreshing == true {
            refreshHeader?.endRefreshing()
        }
    }

    @discardableResult
    public func onSelectRow(_ handler: @escaping SelectRow) -> Self {
        onSelect = handler
        return self
    }

    @discardableResult
    public func onDeleteRow(_ handler: @escaping SelectRow) -> Self {
        onDelete = handler
        return self
    }

    @discardableResult
    public func onTrailingSwipeActions(_ provider: @escaping SwipeActionsProvider) -> Self {
        trailingActionsProvider = provider
        return self
    }

    @discardableResult
    public func onPullToRefresh(_ handler: @escaping @MainActor () -> Void) -> Self {
        onRefresh = handler
        if let existing = refreshHeader {
            existing.onRefresh = { [weak self] in self?.handleRefresh() }
        } else {
            let header = ShellRefreshHeader { [weak self] in
                self?.handleRefresh()
            }
            refreshHeader = header
            tableView.shellRefreshHeader = header
        }
        return self
    }

    /// 替换为自定义 `ShellRefreshHeader`（支持任意继承子类、序列帧或自定义视图）
    @discardableResult
    public func setRefreshHeader(_ header: ShellRefreshHeader) -> Self {
        header.onRefresh = { [weak self] in self?.handleRefresh() }
        refreshHeader = header
        tableView.shellRefreshHeader = header
        return self
    }

    /// 开启/关闭多选批量编辑模式，返回当前选中的所有业务元素
    public func selectedItems() -> [Item] {
        guard let paths = tableView.indexPathsForSelectedRows else { return [] }
        return paths.compactMap { items[safe: $0.row] }
    }

    public func setBatchEditing(_ editing: Bool, animated: Bool = true) {
        tableView.allowsMultipleSelectionDuringEditing = true
        tableView.setEditing(editing, animated: animated)
    }

    @objc private func handleRefresh() {
        onRefresh?()
    }

    // MARK: - UITableViewDataSource & Delegate

    public func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        items.count
    }

    public func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: reuseID, for: indexPath)
        if let item = items[safe: indexPath.row] {
            configureRow(cell, item, indexPath)
        }
        return cell
    }

    public func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        if tableView.isEditing { return }
        tableView.deselectRow(at: indexPath, animated: true)
        if let item = items[safe: indexPath.row] {
            onSelect?(item, indexPath)
        }
    }

    public func tableView(_ tableView: UITableView, canEditRowAt indexPath: IndexPath) -> Bool {
        onDelete != nil || trailingActionsProvider != nil
    }

    public func tableView(
        _ tableView: UITableView,
        commit editingStyle: UITableViewCell.EditingStyle,
        forRowAt indexPath: IndexPath
    ) {
        guard editingStyle == .delete, let item = items[safe: indexPath.row] else { return }
        onDelete?(item, indexPath)
    }

    public func tableView(
        _ tableView: UITableView,
        trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath
    ) -> UISwipeActionsConfiguration? {
        guard let provider = trailingActionsProvider, let item = items[safe: indexPath.row] else {
            return nil
        }
        let actions = provider(item, indexPath)
        return actions.isEmpty ? nil : UISwipeActionsConfiguration(actions: actions)
    }
}

/// 顶部分栏切换 + 内容视图组合容器（消除书架/社区/听书/搜索/目录等页面重复手写 SegmentedControl + TableView 约束）
@MainActor
public final class ShellSegmentedContainerView: UIView {
    public let segmentedControl: UISegmentedControl
    public let contentView: UIView
    public var onSegmentChanged: (@MainActor (Int) -> Void)?

    public init(
        segments: [String],
        initialIndex: Int = 0,
        contentView: UIView,
        horizontalInset: CGFloat = 12,
        verticalSpacing: CGFloat = 8
    ) {
        self.segmentedControl = UISegmentedControl(items: segments)
        self.contentView = contentView
        super.init(frame: .zero)

        segmentedControl.selectedSegmentIndex = segments.isEmpty ? UISegmentedControl.noSegment : initialIndex.clamped(to: 0...(segments.count - 1))
        segmentedControl.addTarget(self, action: #selector(didChangeSegment), for: .valueChanged)
        segmentedControl.translatesAutoresizingMaskIntoConstraints = false
        contentView.translatesAutoresizingMaskIntoConstraints = false

        addSubview(segmentedControl)
        addSubview(contentView)

        NSLayoutConstraint.activate([
            segmentedControl.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: verticalSpacing),
            segmentedControl.leadingAnchor.constraint(equalTo: leadingAnchor, constant: horizontalInset),
            segmentedControl.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -horizontalInset),

            contentView.topAnchor.constraint(equalTo: segmentedControl.bottomAnchor, constant: verticalSpacing),
            contentView.leadingAnchor.constraint(equalTo: leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: trailingAnchor),
            contentView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public var selectedSegmentIndex: Int {
        get { segmentedControl.selectedSegmentIndex }
        set { segmentedControl.selectedSegmentIndex = newValue }
    }

    /// 程序化切换分栏并触发 onSegmentChanged 回调
    public func selectSegment(at index: Int) {
        guard index >= 0, index < segmentedControl.numberOfSegments else { return }
        segmentedControl.selectedSegmentIndex = index
        onSegmentChanged?(index)
    }

    @objc private func didChangeSegment() {
        onSegmentChanged?(segmentedControl.selectedSegmentIndex)
    }
}
