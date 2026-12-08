import UIKit

/// 权限管理中心单项配置（供宿主 App 快速配置「系统权限管理」设置页）
public struct ShellPermissionCenterItem: Sendable {
    public let kind: ShellPermissionKind
    public let purposeDescription: String

    public init(kind: ShellPermissionKind, purposeDescription: String) {
        self.kind = kind
        self.purposeDescription = purposeDescription
    }
}

/// 开箱即用的「系统权限管理中心」页面（基于 ShellStaticTableView）
/// - 自动查询全部配置权限状态并在从系统设置返回前台时自动刷新
/// - 点击「未询问」项直接走 `ShellPermission.ensure` 申请；点击「部分授权」相册弹出系统二次选图；点击「已拒绝/已授权」可一键前往系统设置
@MainActor
public final class ShellPermissionCenterViewController: UIViewController {
    private let items: [ShellPermissionCenterItem]
    private let staticTable = ShellStaticTableView(style: .insetGrouped)
    private var statusMap: [ShellPermissionKind: ShellPermissionStatus] = [:]
    private var observation: ShellPermissionObservation?

    public init(
        title: String = "系统权限管理",
        items: [ShellPermissionCenterItem]
    ) {
        self.items = items
        super.init(nibName: nil, bundle: nil)
        self.title = title
        self.hidesBottomBarWhenPushed = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ShellColor.bgCanvas.uiColor

        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "系统设置",
            style: .plain,
            target: self,
            action: #selector(didTapOpenSystemSettings)
        )

        view.addSubview(staticTable)
        staticTable.shell.pinEdges(to: view)

        observation = ShellPermission.observeStatusChanges(for: items.map(\.kind)) { [weak self] _, _, _ in
            self?.refreshStatuses()
        }
    }

    public override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshStatuses()
    }

    @objc private func didTapOpenSystemSettings() {
        ShellPermission.openAppSettings()
    }

    public func refreshStatuses() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.statusMap = await ShellPermission.statuses(for: self.items.map(\.kind))
            self.renderTable()
        }
    }

    private func renderTable() {
        let rows = items.map { item -> ShellTableRow in
            let current = statusMap[item.kind].or(.notDetermined)
            return ShellTableRow(
                title: item.kind.displayName,
                subtitle: item.purposeDescription,
                systemImage: item.kind.systemImageName,
                accessory: .value(current.displayName, showDisclosure: true)
            ) { [weak self] in
                self?.handleTap(item: item, currentStatus: current)
            }
        }
        staticTable.render(
            sections: [
                ShellTableSection(
                    headerTitle: "已声明的系统权限",
                    footerTitle: "权限开启后若需关闭，请点击右上角「系统设置」进行管理。",
                    rows: rows
                )
            ],
            emptyTitle: "暂无可管理的权限项"
        )
    }

    private func handleTap(item: ShellPermissionCenterItem, currentStatus: ShellPermissionStatus) {
        if item.kind == .photoLibrary && currentStatus == .limited {
            ShellPermission.presentLimitedLibraryPicker(from: self)
            return
        }
        if currentStatus.canRequestDirectly {
            Task { @MainActor [weak self] in
                guard let self else { return }
                _ = await ShellPermission.ensure(
                    item.kind,
                    rationaleMessage: item.purposeDescription,
                    from: self
                )
                self.refreshStatuses()
            }
            return
        }
        ShellPermission.openAppSettings()
    }
}
