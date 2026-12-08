import UIKit

/// 声明式静态表格行右侧附件样式（覆盖设置页、菜单页、单选页与开关项）
public enum ShellTableRowAccessory: Sendable {
    case none
    case disclosure
    case checkmark(isSelected: Bool)
    case value(String, showDisclosure: Bool = true)
    case toggle(isOn: Bool, onChange: @MainActor @Sendable (Bool) -> Void)
}

/// 声明式静态表格行模型
public struct ShellTableRow: Sendable {
    public let id: String
    public let title: String
    public let subtitle: String?
    public let systemImage: String?
    public let iconTintColorHex: String?
    public let isDestructive: Bool
    public let accessory: ShellTableRowAccessory
    public let onSelect: (@MainActor @Sendable () -> Void)?
    public let onDelete: (@MainActor @Sendable () -> Void)?

    public init(
        id: String = UUID().uuidString,
        title: String,
        subtitle: String? = nil,
        systemImage: String? = nil,
        iconTintColorHex: String? = nil,
        isDestructive: Bool = false,
        accessory: ShellTableRowAccessory = .disclosure,
        onSelect: (@MainActor @Sendable () -> Void)? = nil,
        onDelete: (@MainActor @Sendable () -> Void)? = nil
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.iconTintColorHex = iconTintColorHex
        self.isDestructive = isDestructive
        self.accessory = accessory
        self.onSelect = onSelect
        self.onDelete = onDelete
    }
}

/// 声明式静态表格分组模型
public struct ShellTableSection: Sendable {
    public let headerTitle: String?
    public let footerTitle: String?
    public let rows: [ShellTableRow]

    public init(
        headerTitle: String? = nil,
        footerTitle: String? = nil,
        rows: [ShellTableRow]
    ) {
        self.headerTitle = headerTitle
        self.footerTitle = footerTitle
        self.rows = rows
    }
}

/// 声明式分组菜单 / 设置 / 单选表格组件（零 UITableViewDataSource/Delegate 样板代码）
/// 适用于个人中心、设置页、发现入口页、单选配置页、账户钱包页等高频场景。
@MainActor
public final class ShellStaticTableView: UIView, UITableViewDataSource, UITableViewDelegate {
    public let tableView: UITableView
    public let statusView = ShellDefaultStatusView()
    public var defaultIconTintColor: UIColor = ShellColor.brandPrimary.uiColor

    public private(set) var sections: [ShellTableSection] = []
    private var toggleHandlers: [ObjectIdentifier: @MainActor (Bool) -> Void] = [:]
    private let reuseID = "ShellStaticTableCell"

    public init(style: UITableView.Style = .insetGrouped) {
        self.tableView = UITableView(frame: .zero, style: style)
        super.init(frame: .zero)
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

    /// 一次性更新全部分组数据并刷新视图
    public func render(sections newSections: [ShellTableSection], emptyTitle: String? = nil) {
        sections = newSections
        toggleHandlers.removeAll()
        tableView.reloadData()

        let hasRows = newSections.contains { !$0.rows.isEmpty }
        if !hasRows, let emptyTitle {
            statusView.render(status: .empty(title: emptyTitle), hasExistingItems: false)
        } else {
            statusView.render(status: .loaded, hasExistingItems: hasRows)
        }
    }

    // MARK: - UITableViewDataSource

    public func numberOfSections(in tableView: UITableView) -> Int {
        sections.count
    }

    public func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        sections[safe: section]?.headerTitle
    }

    public func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        sections[safe: section]?.footerTitle
    }

    public func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        (sections[safe: section]?.rows.count).orZero
    }

    public func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: reuseID, for: indexPath)
        guard let row = sections[safe: indexPath.section]?.rows[safe: indexPath.row] else {
            return cell
        }

        cell.accessoryView = nil
        var config: UIListContentConfiguration
        switch row.accessory {
        case let .value(val, showDisclosure):
            config = UIListContentConfiguration.valueCell()
            config.secondaryText = val
            cell.accessoryType = showDisclosure ? .disclosureIndicator : .none
        case .disclosure:
            config = cell.defaultContentConfiguration()
            config.secondaryText = row.subtitle
            cell.accessoryType = .disclosureIndicator
        case let .checkmark(isSelected):
            config = cell.defaultContentConfiguration()
            config.secondaryText = row.subtitle
            cell.accessoryType = isSelected ? .checkmark : .none
        case let .toggle(isOn, onChange):
            config = cell.defaultContentConfiguration()
            config.secondaryText = row.subtitle
            cell.accessoryType = .none
            let toggle = UISwitch()
            toggle.isOn = isOn
            toggle.onTintColor = defaultIconTintColor
            toggle.addTarget(self, action: #selector(handleSwitchChanged(_:)), for: .valueChanged)
            toggleHandlers[ObjectIdentifier(toggle)] = onChange
            cell.accessoryView = toggle
        case .none:
            config = cell.defaultContentConfiguration()
            config.secondaryText = row.subtitle
            cell.accessoryType = .none
        }

        config.text = row.title
        if row.isDestructive {
            config.textProperties.color = .systemRed
        }
        config.secondaryTextProperties.numberOfLines = 2
        if let systemImage = row.systemImage {
            config.image = UIImage(systemName: systemImage)
            if let hex = row.iconTintColorHex {
                config.imageProperties.tintColor = UIColor(shellHex: hex)
            } else {
                config.imageProperties.tintColor = row.isDestructive ? .systemRed : defaultIconTintColor
            }
        }
        cell.contentConfiguration = config
        cell.selectionStyle = (row.onSelect != nil) ? .default : .none
        return cell
    }

    @objc private func handleSwitchChanged(_ sender: UISwitch) {
        toggleHandlers[ObjectIdentifier(sender)]?(sender.isOn)
    }

    // MARK: - UITableViewDelegate

    public func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        sections[safe: indexPath.section]?.rows[safe: indexPath.row]?.onSelect?()
    }

    public func tableView(_ tableView: UITableView, canEditRowAt indexPath: IndexPath) -> Bool {
        sections[safe: indexPath.section]?.rows[safe: indexPath.row]?.onDelete != nil
    }

    public func tableView(
        _ tableView: UITableView,
        commit editingStyle: UITableViewCell.EditingStyle,
        forRowAt indexPath: IndexPath
    ) {
        guard editingStyle == .delete else { return }
        sections[safe: indexPath.section]?.rows[safe: indexPath.row]?.onDelete?()
    }
}
