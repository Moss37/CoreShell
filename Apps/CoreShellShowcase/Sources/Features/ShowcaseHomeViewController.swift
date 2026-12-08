import CoreShell
import UIKit

/// Tab 1：首页组件与设计系统演示
/// 完整演示：ShellBannerView、ShellShortcutGrid(内置 ShellBadge)、ShellSectionHeader、ShellListRow(默认/开关/勾选/自定义尾部插槽)、ShellThemeManager、ShellHUD、ShellRouter
@MainActor
public final class ShowcaseHomeViewController: UIViewController {
    public let scrollStack = ShellScrollStack(spacing: ShellMetrics.md)
    public let bannerView = ShellBannerView()
    public let shortcutGrid = ShellShortcutGrid()
    public private(set) var sectionHeader: ShellSectionHeader!
    public private(set) var themeToggleRow: ShellListRow!
    public private(set) var consumerKitRow: ShellListRow!
    public private(set) var notificationRow: ShellListRow!
    public private(set) var expiringMessageRow: ShellListRow!
    public private(set) var unreadMessageRow: ShellListRow!
    public private(set) var checkmarkRow: ShellListRow!

    private var isCheckSelected = true
    private var notificationPermissionObservation: ShellPermissionObservation?

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "CoreShell 组件总览"
        view.backgroundColor = ShellColor.bgCanvas.uiColor

        view.addSubview(scrollStack)
        scrollStack.shell.pinEdges(to: view.safeAreaLayoutGuide)

        setupBannerAndShortcuts()
        setupRowsShowcase()
        observeNotificationPermissionStatus()
    }

    public override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshNotificationStatus()
    }

    private func setupBannerAndShortcuts() {
        bannerView.setItems([
            ShellHomeItem(id: "b1", title: "CoreShell 纯 UIKit 底座", artwork: .symbol("sparkles")),
            ShellHomeItem(id: "b2", title: "零三方依赖 · Swift 6 并发安全", artwork: .symbol("shield.checkerboard"))
        ])
        scrollStack.add(bannerView)

        shortcutGrid.setItems([
            ShellHomeItem(id: "toast", title: "轻提示", artwork: .symbol("bell.badge.fill"), badge: "热"),
            ShellHomeItem(id: "route", title: "路由跳转", artwork: .symbol("arrow.triangle.branch"), badge: "新"),
            ShellHomeItem(id: "theme", title: "切换品牌色", artwork: .symbol("paintpalette.fill")),
            ShellHomeItem(id: "debug", title: "调试面板", artwork: .symbol("wrench.and.screwdriver.fill"), badge: "Dev")
        ])
        shortcutGrid.onSelect = { [weak self] item in
            self?.handleShortcut(item.id)
        }
        scrollStack.add(shortcutGrid)
    }

    private func setupRowsShowcase() {
        sectionHeader = ShellSectionHeader(
            title: "列表行与角标组件",
            subtitle: "同一 ShellListRow 覆盖默认、开关、勾选与局部自定义插槽",
            actionTitle: "演示 Toast"
        ) {
            Shell.hud.toast("区块标题尾部按钮已触发", style: .info)
        }
        scrollStack.add(sectionHeader)

        // 0) C 端通用组件全家桶入口
        consumerKitRow = ShellListRow(
            title: "C 端组件全家桶（36 项）",
            subtitle: "弹窗频控、大图/评论、SKU、验证码、扫码、搜索、SWR 秒开",
            leading: .symbol("sparkles.rectangle.stack.fill"),
            accessory: .disclosure
        ) { [weak self] in
            self?.openConsumerKit()
        }

        // 1) 默认接入：通知设置（展示系统权限状态并进入通知设置页）
        notificationRow = ShellListRow(
            title: "通知设置",
            subtitle: "管理系统通知权限、应用内消息偏好与免打扰",
            leading: .symbol("bell.badge"),
            accessory: .disclosure
        ) { [weak self] in
            self?.openNotificationSettings()
        }

        // 2) 设置开关行
        themeToggleRow = ShellListRow(
            title: "暖橙品牌主题",
            subtitle: "开关切换仅触发一次回调，与整行点击隔离",
            leading: .symbol("paintbrush.fill"),
            accessory: .toggle(isOn: false) { isOn in
                let color: UIColor = isOn ? .systemOrange : .systemIndigo
                ShellThemeManager.shared.apply(.brand(primary: color))
                Shell.hud.toast(isOn ? "已切换暖橙主题" : "已恢复靛蓝主题", style: .success)
            }
        )

        // 3) 带状态标签的消息行（局部插槽替换尾部为 ShellBadge）
        let expiringBadge = ShellBadge(
            content: .text("即将过期"),
            style: ShellBadge.Style(backgroundColor: ShellColor.statusWarning.uiColor)
        )
        expiringMessageRow = ShellListRow(
            title: "权益到期提醒",
            subtitle: "局部替换尾部视图为状态标签，无需继承",
            leading: .symbol("crown.fill", tintColor: ShellColor.statusWarning.uiColor),
            accessory: .custom(expiringBadge)
        ) {
            Shell.hud.toast("打开权益续费页", style: .info)
        }

        // 4) 带封顶计数角标的消息行（视觉 99+，VoiceOver 朗读 128条消息）
        let unreadBadge = ShellBadge(content: .count(128, max: 99))
        unreadMessageRow = ShellListRow(
            title: "未读消息中心",
            subtitle: "视觉显示 99+，VoiceOver 朗读不截断实际数量",
            leading: .symbol("envelope.badge.fill"),
            accessory: .custom(unreadBadge)
        ) {
            Shell.hud.toast("查看 128 条未读消息", style: .info)
        }

        // 5) 勾选行
        checkmarkRow = ShellListRow(
            title: "简体中文（点击切换勾选）",
            leading: .symbol("globe"),
            accessory: .checkmark(isSelected: isCheckSelected),
            showsDivider: false
        ) { [weak self] in
            guard let self else { return }
            self.isCheckSelected.toggle()
            self.checkmarkRow.setAccessory(.checkmark(isSelected: self.isCheckSelected))
        }

        let rowsContainer = ShellStack(axis: .vertical, spacing: 0)
        rowsContainer.add([consumerKitRow, notificationRow, themeToggleRow, expiringMessageRow, unreadMessageRow, checkmarkRow])
        scrollStack.add(rowsContainer)
    }

    public func openConsumerKit() {
        let vc = ShowcaseConsumerKitViewController()
        if let navigationController {
            navigationController.pushViewController(vc, animated: true)
            return
        }
        present(UINavigationController(rootViewController: vc), animated: true)
    }

    public func openNotificationSettings() {
        let settingsVC = ShowcaseNotificationSettingsViewController()
        if let navigationController {
            navigationController.pushViewController(settingsVC, animated: true)
            return
        }
        if let url = URL(string: "coreshell:///showcase/settings/notifications"),
           Shell.router.open(url: url, style: .push) {
            return
        }
        present(UINavigationController(rootViewController: settingsVC), animated: true)
    }

    public func refreshNotificationStatus() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let status = await ShellPermission.status(for: .notifications)
            let statusText: String
            switch status {
            case .authorized, .limited:
                statusText = "已开启"
            case .notDetermined:
                statusText = "未设置"
            case .denied, .restricted:
                statusText = "已关闭"
            case .unavailable:
                statusText = "不可用"
            }
            self.notificationRow.valueLabel.text = statusText
            self.notificationRow.valueLabel.isHidden = false
        }
    }

    private func observeNotificationPermissionStatus() {
        notificationPermissionObservation = ShellPermission.observeStatusChanges(for: [.notifications]) { [weak self] _, _, _ in
            self?.refreshNotificationStatus()
        }
    }

    public func openDebugPanel(animated: Bool = true) {
        #if DEBUG
        if ShellDebugHub.shared.present(from: self, animated: animated) {
            return
        }
        #endif
        ShellDebugPanel.shared.present(from: self)
        if presentedViewController == nil {
            Shell.hud.toast("当前环境未开启调试面板", style: .warning)
        }
    }

    private func handleShortcut(_ id: String) {
        switch id {
        case "toast":
            Shell.hud.toast("CoreShell HUD Toast 演示成功", style: .success)
        case "route":
            if let url = URL(string: "coreshell:///showcase/detail/42") {
                _ = Shell.router.open(url: url, style: .push)
            }
        case "theme":
            let next = !(themeToggleRow.toggleControl?.isOn ?? false)
            themeToggleRow.setToggleOn(next, animated: true, notify: true)
        case "debug":
            openDebugPanel()
        default:
            break
        }
    }
}
