import CoreShell
import UIKit
import XCTest

final class ShellTableComponentsTests: XCTestCase {
    @MainActor
    func testStaticTableViewSectionsSelectionToggleAndEmptyState() {
        let staticTable = ShellStaticTableView(style: .insetGrouped)
        var tapped = false
        var deleted = false
        var toggleValue = false

        staticTable.render(sections: [
            ShellTableSection(headerTitle: "常规设置", footerTitle: "底部说明", rows: [
                ShellTableRow(title: "账号安全", subtitle: "已绑定手机", systemImage: "lock", accessory: .disclosure) {
                    tapped = true
                },
                ShellTableRow(title: "夜间模式", accessory: .toggle(isOn: false) { newVal in
                    toggleValue = newVal
                }),
                ShellTableRow(title: "字体", accessory: .value("宋体", showDisclosure: true)),
                ShellTableRow(title: "可删除项", accessory: .checkmark(isSelected: true), onDelete: {
                    deleted = true
                })
            ])
        ])

        XCTAssertEqual(staticTable.numberOfSections(in: staticTable.tableView), 1)
        XCTAssertEqual(staticTable.tableView(staticTable.tableView, numberOfRowsInSection: 0), 4)
        XCTAssertEqual(staticTable.tableView(staticTable.tableView, titleForHeaderInSection: 0), "常规设置")
        XCTAssertEqual(staticTable.tableView(staticTable.tableView, titleForFooterInSection: 0), "底部说明")

        // 触发点击回调
        staticTable.tableView(staticTable.tableView, didSelectRowAt: IndexPath(row: 0, section: 0))
        XCTAssertTrue(tapped)

        // 触发 UISwitch 回调（挂载到窗口后触发 valueChanged）
        let switchCell = staticTable.tableView(staticTable.tableView, cellForRowAt: IndexPath(row: 1, section: 0))
        let toggle = switchCell.accessoryView as? UISwitch
        XCTAssertNotNil(toggle)
        if let toggle {
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
            window.addSubview(switchCell)
            toggle.isOn = true
            for target in toggle.allTargets {
                for actionName in toggle.actions(forTarget: target, forControlEvent: .valueChanged).or([]) {
                    _ = (target as NSObject).perform(Selector(actionName), with: toggle)
                }
            }
        }
        XCTAssertTrue(toggleValue)

        // 触发左滑删除回调
        XCTAssertTrue(staticTable.tableView(staticTable.tableView, canEditRowAt: IndexPath(row: 3, section: 0)))
        staticTable.tableView(staticTable.tableView, commit: .delete, forRowAt: IndexPath(row: 3, section: 0))
        XCTAssertTrue(deleted)

        // 空态验证
        staticTable.render(sections: [], emptyTitle: "暂无配置项")
        XCTAssertFalse(staticTable.statusView.isHidden)
    }

    @MainActor
    func testShellTableListAndSegmentedContainer() {
        var selectedItem: String?
        var deletedItem: String?

        let list = ShellTableList<String>(style: .plain) { cell, item, _ in
            var cfg = cell.defaultContentConfiguration()
            cfg.text = item
            cell.contentConfiguration = cfg
        }
        .onSelectRow { item, _ in selectedItem = item }
        .onDeleteRow { item, _ in deletedItem = item }
        .onPullToRefresh {}

        list.render(items: ["诡秘之主", "夜的命名术"])
        XCTAssertEqual(list.tableView(list.tableView, numberOfRowsInSection: 0), 2)
        XCTAssertTrue(list.statusView.isHidden)

        list.tableView(list.tableView, didSelectRowAt: IndexPath(row: 1, section: 0))
        XCTAssertEqual(selectedItem, "夜的命名术")

        list.tableView(list.tableView, commit: .delete, forRowAt: IndexPath(row: 0, section: 0))
        XCTAssertEqual(deletedItem, "诡秘之主")

        list.render(items: [], emptyTitle: "暂无书籍")
        XCTAssertFalse(list.statusView.isHidden)

        // ShellSegmentedContainerView 分栏切换测试
        var currentTab = 0
        let container = ShellSegmentedContainerView(segments: ["男生", "女生"], contentView: list)
        container.onSegmentChanged = { idx in currentTab = idx }
        container.selectSegment(at: 1)
        XCTAssertEqual(container.selectedSegmentIndex, 1)
        XCTAssertEqual(currentTab, 1)

        // ShellTableCell 泛型宿主测试
        let customCell = ShellTableCell<UILabel>(style: .default, reuseIdentifier: "CustomLabelCell")
        customCell.content.text = "CoreShell"
        XCTAssertEqual(customCell.content.text, "CoreShell")
    }
}
