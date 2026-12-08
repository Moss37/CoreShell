#if DEBUG
import UIKit

/// 仿 FLEX 交互式视图层级树节点
public struct ShellFLEXHierarchyNode {
    public weak var view: UIView?
    public let depth: Int
    public let title: String
    public let subtitle: String
    public let isHidden: Bool
    public let hasAmbiguousLayout: Bool
}

/// 仿 FLEX 交互式视图层级树控制器（支持全部窗口视图 / 当前点重叠视图切换、实时搜索、点击高亮定位与进入对象检查器）
@MainActor
public final class ShellFLEXHierarchyViewController: UIViewController, UISearchBarDelegate, UITableViewDataSource, UITableViewDelegate {
    private weak var rootView: UIView?
    private let overlappingViews: [UIView]
    private weak var initialSelectedView: UIView?
    private let onSelectView: @MainActor (UIView) -> Void

    private let searchBar = UISearchBar()
    private let tableView = UITableView(frame: .zero, style: .plain)
    private lazy var segmentedContainer = ShellSegmentedContainerView(
        segments: ["完整层级树", "当前点重叠 (\(overlappingViews.count))"],
        initialIndex: overlappingViews.isEmpty ? 0 : 1,
        contentView: tableView
    )

    private var allNodes: [ShellFLEXHierarchyNode] = []
    private var filteredNodes: [ShellFLEXHierarchyNode] = []

    private static let depthPalette: [UIColor] = [
        .systemBlue, .systemGreen, .systemOrange, .systemPurple, .systemPink, .systemTeal, .systemIndigo
    ]

    public init(
        rootView: UIView,
        overlappingViews: [UIView] = [],
        selectedView: UIView? = nil,
        onSelectView: @escaping @MainActor (UIView) -> Void
    ) {
        self.rootView = rootView
        self.overlappingViews = overlappingViews
        self.initialSelectedView = selectedView
        self.onSelectView = onSelectView
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "视图层级树 (FLEX)"
        view.backgroundColor = ShellColor.bgCanvas.uiColor

        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "关闭", style: .done, target: self, action: #selector(didTapClose))

        searchBar.placeholder = "搜索类名 / AccessibilityID / 文本..."
        searchBar.delegate = self
        searchBar.searchBarStyle = .minimal
        tableView.tableHeaderView = searchBar
        searchBar.sizeToFit()

        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "FLEXHierarchyCell")

        segmentedContainer.onSegmentChanged = { [weak self] _ in
            self?.rebuildNodes()
        }
        view.addSubview(segmentedContainer)
        segmentedContainer.shell.pinEdges(to: view)

        rebuildNodes()
    }

    @objc private func didTapClose() {
        dismiss(animated: true)
    }

    private func rebuildNodes() {
        allNodes = []
        if segmentedContainer.selectedSegmentIndex == 1 && !overlappingViews.isEmpty {
            for (idx, v) in overlappingViews.enumerated() {
                allNodes.append(makeNode(for: v, depth: idx))
            }
        } else if let rootView {
            collectNodes(from: rootView, depth: 0)
        }
        applyFilter(keyword: searchBar.text.orEmpty)
    }

    private func collectNodes(from view: UIView, depth: Int) {
        if view is ShellFLEXExplorerOverlay || view is ShellViewInspectorOverlay || view is ShellScreenRulerOverlay || view is ShellDebugFloatingButton {
            return
        }
        allNodes.append(makeNode(for: view, depth: depth))
        for subview in view.subviews {
            collectNodes(from: subview, depth: depth + 1)
        }
    }

    private func makeNode(for view: UIView, depth: Int) -> ShellFLEXHierarchyNode {
        let clsName = String(describing: type(of: view))
        let idSuffix = view.accessibilityIdentifier.map { " #\($0)" }.orEmpty
        let textPreview: String
        if let label = view as? UILabel, let t = label.text?.shell.nonEmpty {
            textPreview = " \"\(t.shell.truncated(to: 18))\""
        } else if let btn = view as? UIButton, let t = btn.currentTitle?.shell.nonEmpty {
            textPreview = " \"\(t.shell.truncated(to: 18))\""
        } else {
            textPreview = ""
        }
        let f = view.frame
        let flags = (view.isHidden ? " [隐藏]" : "") + (view.hasAmbiguousLayout ? " [⚠️歧义]" : "")
        let subtitle = String(format: "(%.0f, %.0f, %.0f×%.0f) α=%.2f%@", f.origin.x, f.origin.y, f.width, f.height, view.alpha, flags)
        return ShellFLEXHierarchyNode(
            view: view,
            depth: depth,
            title: "\(clsName)\(idSuffix)\(textPreview)",
            subtitle: subtitle,
            isHidden: view.isHidden,
            hasAmbiguousLayout: view.hasAmbiguousLayout
        )
    }

    private func applyFilter(keyword: String) {
        let trimmed = keyword.shell.trimmed.lowercased()
        if trimmed.isEmpty {
            filteredNodes = allNodes
        } else {
            filteredNodes = allNodes.filter {
                $0.title.lowercased().contains(trimmed) || $0.subtitle.lowercased().contains(trimmed)
            }
        }
        tableView.reloadData()
    }

    public func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
        applyFilter(keyword: searchText)
    }

    public func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
        searchBar.resignFirstResponder()
    }

    // MARK: - UITableViewDataSource & Delegate

    public func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        filteredNodes.count
    }

    public func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "FLEXHierarchyCell", for: indexPath)
        guard let node = filteredNodes[safe: indexPath.row] else { return cell }

        let indent = String(repeating: "  ", count: min(node.depth, 10))
        var config = cell.defaultContentConfiguration()
        config.text = "\(indent)▪ \(node.title)"
        config.textProperties.font = .monospacedSystemFont(ofSize: 12, weight: node.view === initialSelectedView ? .bold : .regular)
        config.textProperties.color = node.isHidden ? .tertiaryLabel : (node.hasAmbiguousLayout ? .systemRed : .label)
        config.secondaryText = "\(indent)  \(node.subtitle)"
        config.secondaryTextProperties.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        config.secondaryTextProperties.color = .secondaryLabel
        config.image = UIImage(systemName: "line.3.horizontal")
        config.imageProperties.tintColor = Self.depthPalette[node.depth % Self.depthPalette.count]
        cell.contentConfiguration = config
        cell.accessoryType = .detailDisclosureButton
        return cell
    }

    public func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard let target = filteredNodes[safe: indexPath.row]?.view else { return }
        onSelectView(target)
        dismiss(animated: true)
    }

    public func tableView(_ tableView: UITableView, accessoryButtonTappedForRowWith indexPath: IndexPath) {
        guard let target = filteredNodes[safe: indexPath.row]?.view else { return }
        let explorer = ShellFLEXObjectExplorerViewController(object: target) { [weak self] in
            self?.rebuildNodes()
        }
        navigationController?.pushViewController(explorer, animated: true)
    }
}
#endif
