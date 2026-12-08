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
    public private(set) var notificationRow: ShellListRow!
    public private(set) var expiringMessageRow: ShellListRow!
    public private(set) var unreadMessageRow: ShellListRow!
    public private(set) var checkmarkRow: ShellListRow!

    private var isCheckSelected = true

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "CoreShell 组件总览"
        view.backgroundColor = ShellColor.bgCanvas.uiColor

        view.addSubview(scrollStack)
        scrollStack.shell.pinEdges(to: view.safeAreaLayoutGuide)

        setupBannerAndShortcuts()
        setupRowsShowcase()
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

        // 1) 默认接入：通知设置
        notificationRow = ShellListRow(
            title: "通知设置",
            subtitle: "默认样式：仅填内容、图标与点击回调",
            leading: .symbol("bell.badge"),
            accessory: .disclosure
        ) {
            Shell.hud.toast("进入通知设置", style: .info)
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
        rowsContainer.add([notificationRow, themeToggleRow, expiringMessageRow, unreadMessageRow, checkmarkRow])
        scrollStack.add(rowsContainer)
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
            Shell.hud.toast("调试面板可在摇一摇或 ShellDebugHub 中唤起", style: .info)
        default:
            break
        }
    }
}
