@testable import CoreShell
import UIKit
import XCTest

final class ShellContentComponentsTests: XCTestCase {

    // MARK: - 1. ShellBadge

    @MainActor
    func testShellBadgeZeroHiddenCapDisplayAndUnclippedVoiceOverLabel() {
        let badge = ShellBadge(content: .count(0))
        XCTAssertTrue(badge.isHidden)
        XCTAssertFalse(badge.isAccessibilityElement)

        // 零值不隐藏模式
        badge.setContent(.count(0, max: 99, hideWhenZero: false))
        XCTAssertFalse(badge.isHidden)
        XCTAssertEqual(badge.displayedText, "0")
        XCTAssertEqual(badge.accessibilityLabel, "0条消息")

        // 封顶 99+ 展示，但 VoiceOver 仍朗读真实未截断数量 128
        badge.setContent(.count(128, max: 99))
        XCTAssertFalse(badge.isHidden)
        XCTAssertEqual(badge.displayedText, "99+")
        XCTAssertEqual(badge.accessibilityLabel, "128条消息")

        // 自定义朗读格式
        badge.accessibilityFormat = { "未读 \($0) 封" }
        XCTAssertEqual(badge.accessibilityLabel, "未读 128 封")

        // 小红点与短文案
        badge.setContent(.dot)
        XCTAssertFalse(badge.isHidden)
        XCTAssertNil(badge.displayedText)
        XCTAssertEqual(badge.accessibilityLabel, "有新消息")

        badge.setContent(.text("即将过期"))
        XCTAssertFalse(badge.isHidden)
        XCTAssertEqual(badge.displayedText, "即将过期")
        XCTAssertEqual(badge.accessibilityLabel, "即将过期")

        badge.setContent(.text("   "))
        XCTAssertTrue(badge.isHidden)
    }

    // MARK: - 2. ShellSectionHeader

    @MainActor
    func testShellSectionHeaderLongTitleSmallWidthDoesNotOverlapActionButtonAndSupportsCustomTrailing() {
        var actionCount = 0
        let header = ShellSectionHeader(
            title: "这是一段非常非常长的推荐区块标题在小屏和大字体下必须自动换行且不得挤压右侧更多按钮",
            subtitle: "副标题说明同样支持多行换行展示",
            actionTitle: "更多"
        ) {
            actionCount += 1
        }

        let host = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 200))
        host.addSubview(header)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: host.topAnchor),
            header.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: host.trailingAnchor)
        ])
        host.layoutIfNeeded()

        let titleFrame = header.titleLabel.convert(header.titleLabel.bounds, to: header)
        let buttonFrame = header.actionButton.convert(header.actionButton.bounds, to: header)
        XCTAssertLessThanOrEqual(titleFrame.maxX, buttonFrame.minX + 0.5)
        XCTAssertGreaterThanOrEqual(buttonFrame.height, 44)
        XCTAssertGreaterThanOrEqual(buttonFrame.width, 44)
        XCTAssertTrue(header.titleLabel.accessibilityTraits.contains(.header))

        header.triggerAction()
        XCTAssertEqual(actionCount, 1)

        // 局部替换尾部视图
        let customBadge = ShellBadge(content: .text("已筛选"))
        header.setTrailingView(customBadge)
        XCTAssertTrue(header.actionButton.isHidden)
        XCTAssertFalse(customBadge.isHidden)
    }

    // MARK: - 3. ShellListRow

    @MainActor
    func testShellListRowToggleAndRowTapIsolationSingleEventAndVoiceOverState() {
        // A) 设置开关行：开关回调与整行点击严格隔离，且 VoiceOver 朗读开启/关闭状态
        var rowTapCount = 0
        var toggleEvents: [Bool] = []
        let toggleRow = ShellListRow(
            title: "夜间自动切换超长标题测试在小屏下必须换行不与开关重叠",
            subtitle: "跟随系统外观设置",
            leading: .symbol("moon.stars.fill"),
            accessory: .toggle(isOn: true) { isOn in
                toggleEvents.append(isOn)
            },
            onTap: {
                rowTapCount += 1
            }
        )

        let host = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 300))
        host.addSubview(toggleRow)
        NSLayoutConstraint.activate([
            toggleRow.topAnchor.constraint(equalTo: host.topAnchor),
            toggleRow.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            toggleRow.trailingAnchor.constraint(equalTo: host.trailingAnchor)
        ])
        host.layoutIfNeeded()

        guard let toggle = toggleRow.toggleControl else {
            return XCTFail("Expected UISwitch in toggle row")
        }
        let titleFrame = toggleRow.titleLabel.convert(toggleRow.titleLabel.bounds, to: toggleRow)
        let toggleFrame = toggle.convert(toggle.bounds, to: toggleRow)
        XCTAssertLessThanOrEqual(titleFrame.maxX, toggleFrame.minX + 0.5)
        XCTAssertGreaterThanOrEqual(toggleRow.bounds.height, 48)

        // 初始 VoiceOver 状态
        XCTAssertEqual(toggle.accessibilityValue, "已开启")
        XCTAssertTrue((toggle.accessibilityLabel ?? "").contains("夜间自动切换"))

        // 切换开关：只触发一次 toggleEvents，绝不触发 rowTapCount
        toggleRow.setToggleOn(false, notify: true)
        XCTAssertEqual(toggleEvents, [false])
        XCTAssertEqual(rowTapCount, 0)
        XCTAssertEqual(toggle.accessibilityValue, "已关闭")

        // 点击整行：只触发一次 rowTapCount，绝不误触 toggleEvents
        toggleRow.triggerRowTap()
        XCTAssertEqual(rowTapCount, 1)
        XCTAssertEqual(toggleEvents, [false])

        // B) 同一列表行局部替换为带封顶计数 ShellBadge 的消息行：聚合未截断朗读文案
        var messageTapCount = 0
        let unreadBadge = ShellBadge(content: .count(128, max: 99))
        let messageRow = ShellListRow(
            title: "会员到期提醒",
            subtitle: "续费享 8 折",
            leading: .symbol("crown.fill"),
            accessory: .custom(unreadBadge),
            onTap: {
                messageTapCount += 1
            }
        )
        XCTAssertTrue(messageRow.isAccessibilityElement)
        XCTAssertTrue(messageRow.accessibilityTraits.contains(.button))
        XCTAssertEqual(messageRow.accessibilityLabel, "会员到期提醒，续费享 8 折，128条消息")
        messageRow.triggerRowTap()
        XCTAssertEqual(messageTapCount, 1)

        // C) 勾选行：VoiceOver 带有 .selected 与 “已选中”
        let checkRow = ShellListRow(title: "简体中文", accessory: .checkmark(isSelected: true))
        XCTAssertTrue(checkRow.accessibilityTraits.contains(.selected))
        XCTAssertEqual(checkRow.accessibilityValue, "已选中")
    }

    // MARK: - 4. ShellShortcutGrid 兼容交付（内部角标已升级为 ShellBadge）

    @MainActor
    func testShortcutGridBackwardCompatibleBadgeUsesShellBadge() {
        let grid = ShellShortcutGrid()
        grid.setItems([
            ShellHomeItem(id: "rank", title: "排行榜", artwork: .symbol("chart.bar.fill"), badge: "热"),
            ShellHomeItem(id: "audio", title: "听书", artwork: .symbol("headphones"))
        ])

        func findBadges(in view: UIView) -> [ShellBadge] {
            var found: [ShellBadge] = []
            if let badge = view as? ShellBadge {
                found.append(badge)
            }
            for subview in view.subviews {
                found.append(contentsOf: findBadges(in: subview))
            }
            return found
        }

        let badges = findBadges(in: grid)
        XCTAssertEqual(badges.count, 1)
        XCTAssertEqual(badges.first?.displayedText, "热")
    }
}
