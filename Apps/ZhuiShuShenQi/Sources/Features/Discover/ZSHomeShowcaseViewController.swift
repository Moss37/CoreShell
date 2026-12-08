import CoreShell
import UIKit

/// 第一批内容展示组件完整组合示例：
/// 演示如何用 `ShellBannerView` + `ShellShortcutGrid` + `ShellSectionHeader` + `ShellListRow` + `ShellBadge`
/// 搭出“轮播 → 快捷入口 → 推荐区 → 内容/消息/设置列表”，宿主只负责排列与业务回调。
@MainActor
public final class ZSHomeShowcaseViewController: UIViewController {
    public let scrollStack = ShellScrollStack(spacing: ShellMetrics.md)
    public let bannerView = ShellBannerView()
    public let shortcutGrid = ShellShortcutGrid()
    public private(set) var recommendHeader: ShellSectionHeader!
    public private(set) var notificationSettingRow: ShellListRow!
    public private(set) var nightToggleRow: ShellListRow!
    public private(set) var expiringMessageRow: ShellListRow!
    public private(set) var unreadMessageRow: ShellListRow!

    public var onSelectShortcut: (@MainActor (String) -> Void)?
    public var onTapMoreRecommend: (@MainActor () -> Void)?
    public var onToggleNightMode: (@MainActor (Bool) -> Void)?
    public var onTapMessageRow: (@MainActor (String) -> Void)?

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "精选首页示例"
        view.backgroundColor = ShellColor.bgCanvas.uiColor

        view.addSubview(scrollStack)
        scrollStack.shell.pinEdges(to: view.safeAreaLayoutGuide)

        setupBannerAndShortcuts()
        setupRecommendAndCustomizedRows()
    }

    private func setupBannerAndShortcuts() {
        bannerView.setItems([
            ShellHomeItem(id: "banner-1", title: "年度口碑神作榜", artwork: .symbol("sparkles")),
            ShellHomeItem(id: "banner-2", title: "新书限时免费读", artwork: .symbol("book.fill"))
        ])
        scrollStack.add(bannerView)

        // 现有金刚位 badge: String? 接口零改动，内部已统一由 ShellBadge 绘制
        shortcutGrid.setItems([
            ShellHomeItem(id: "rank", title: "排行榜", artwork: .symbol("chart.bar.fill"), badge: "热"),
            ShellHomeItem(id: "topic", title: "书单", artwork: .symbol("list.bullet.rectangle")),
            ShellHomeItem(id: "audio", title: "听书", artwork: .symbol("headphones"), badge: "新"),
            ShellHomeItem(id: "vip", title: "会员", artwork: .symbol("crown.fill"), badge: "8折")
        ])
        shortcutGrid.onSelect = { [weak self] item in
            self?.onSelectShortcut?(item.id)
        }
        scrollStack.add(shortcutGrid)
    }

    private func setupRecommendAndCustomizedRows() {
        recommendHeader = ShellSectionHeader(
            title: "为你推荐与消息中心",
            subtitle: "同一 ShellListRow 支持默认接入与局部定制",
            actionTitle: "更多"
        ) { [weak self] in
            self?.onTapMoreRecommend?()
        }
        scrollStack.add(recommendHeader)

        // 1) 默认接入：仅填标题、图标、箭头与点击回调
        notificationSettingRow = ShellListRow(
            title: "通知设置",
            leading: .symbol("bell.badge"),
            accessory: .disclosure
        ) { [weak self] in
            self?.onTapMessageRow?("notification_settings")
        }

        // 2) 同一列表行用于“设置开关”：无需继承或重写布局
        nightToggleRow = ShellListRow(
            title: "夜间自动切换",
            subtitle: "随系统外观自动切换深色阅读主题",
            leading: .symbol("moon.stars.fill"),
            accessory: .toggle(isOn: true) { [weak self] isOn in
                self?.onToggleNightMode?(isOn)
            }
        )

        // 3) 同一列表行用于“带状态标签的消息”：局部替换尾部插槽为 ShellBadge
        let expiringBadge = ShellBadge(
            content: .text("即将过期"),
            style: ShellBadge.Style(backgroundColor: ShellColor.statusWarning.uiColor)
        )
        expiringMessageRow = ShellListRow(
            title: "会员权益到期提醒",
            subtitle: "您的追书月卡将在 3 天后到期，续费享 8 折",
            leading: .symbol("crown.fill", tintColor: ShellColor.statusWarning.uiColor),
            accessory: .custom(expiringBadge)
        ) { [weak self] in
            self?.onTapMessageRow?("vip_expiring")
        }

        // 4) 带封顶计数的消息行：界面显示 99+，VoiceOver 朗读 128条消息
        let unreadBadge = ShellBadge(content: .count(128, max: 99))
        unreadMessageRow = ShellListRow(
            title: "书友互动通知",
            subtitle: "有新回复和点赞，点击查看详情",
            leading: .symbol("bubble.left.and.bubble.right.fill"),
            accessory: .custom(unreadBadge),
            showsDivider: false
        ) { [weak self] in
            self?.onTapMessageRow?("community_unread")
        }

        let listContainer = ShellStack(axis: .vertical, spacing: 0)
        listContainer.add([notificationSettingRow, nightToggleRow, expiringMessageRow, unreadMessageRow])
        scrollStack.add(listContainer)
    }
}
