#if DEBUG
import CoreShell
import UIKit
import XCTest

final class ShellFLEXDebuggerTests: XCTestCase {
    @MainActor
    func testFLEXExplorerSelectMoveAndOverlappingViews() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let container = UIView(frame: CGRect(x: 20, y: 100, width: 300, height: 200))
        let label = UILabel(frame: CGRect(x: 16, y: 24, width: 180, height: 30))
        label.text = "Hello FLEX"
        label.accessibilityIdentifier = "flex.test.label"
        container.addSubview(label)
        window.addSubview(container)

        let debugger = ShellViewDebugger()
        debugger.showFLEXExplorer(in: window)
        XCTAssertTrue(debugger.isFLEXExplorerVisible)

        let overlay = window.subviews.compactMap { $0 as? ShellFLEXExplorerOverlay }.first
        XCTAssertNotNil(overlay)

        // 测试同一点重叠视图收集（应依次包含 container -> label）
        let hitPoint = CGPoint(x: 50, y: 135)
        let matches = overlay?.collectViews(at: hitPoint, in: window) ?? []
        XCTAssertTrue(matches.contains(where: { $0 === container }))
        XCTAssertTrue(matches.contains(where: { $0 === label }))

        // 测试选中与模式切换（select -> move -> passthrough）
        overlay?.select(view: label, overlappingViews: matches)
        XCTAssertTrue(overlay?.selectedView === label)
        overlay?.setMode(.move)
        XCTAssertEqual(overlay?.mode, .move)
        overlay?.setMode(.passthrough)
        XCTAssertEqual(overlay?.mode, .passthrough)

        debugger.hideFLEXExplorer()
        XCTAssertFalse(debugger.isFLEXExplorerVisible)
    }

    @MainActor
    func testFLEXHierarchyAndObjectExplorerControllers() {
        let root = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        let button = UIButton(frame: CGRect(x: 10, y: 20, width: 100, height: 44))
        button.setTitle("Inspect Me", for: .normal)
        root.addSubview(button)
        button.widthAnchor.constraint(equalToConstant: 100).isActive = true

        var pickedView: UIView?
        let hierarchyVC = ShellFLEXHierarchyViewController(rootView: root, overlappingViews: [root, button], selectedView: button) { v in
            pickedView = v
        }
        hierarchyVC.loadViewIfNeeded()
        XCTAssertGreaterThanOrEqual(hierarchyVC.tableView(UITableView(), numberOfRowsInSection: 0), 2)

        let explorerVC = ShellFLEXObjectExplorerViewController(object: button)
        explorerVC.loadViewIfNeeded()
        XCTAssertEqual(explorerVC.title, "UIButton")
        XCTAssertNil(pickedView)
    }
}
#endif
