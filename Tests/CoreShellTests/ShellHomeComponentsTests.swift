import CoreShell
import UIKit
import XCTest

@MainActor
final class ShellHomeComponentsTests: XCTestCase {
    private let entries = ["a", "b", "c", "d", "e"].map { ShellHomeItem(id: $0, title: $0.uppercased()) }

    func testBannerSelectionSurvivesReorderAndResize() {
        let banner = ShellBannerView()
        banner.frame = CGRect(x: 0, y: 0, width: 240, height: 160)
        banner.setItems(entries)
        banner.layoutIfNeeded()
        var pages: [Int] = []
        banner.onPageChange = { pages.append($0) }
        banner.selectPage(2, animated: false)
        banner.selectPage(99)
        XCTAssertEqual(pages, [2])
        banner.setItems([entries[2], entries[0]])
        banner.frame.size.width = 320
        banner.layoutIfNeeded()
        XCTAssertEqual(banner.currentIndex, 0)
        let scroll = banner.subviews.compactMap { $0 as? UIScrollView }.first
        XCTAssertEqual(scroll?.contentOffset.x, 0)
        XCTAssertEqual(scroll?.contentSize.width, 640)
        var tapped: String?
        banner.onSelect = { tapped = $0.id }
        scroll?.subviews.compactMap { $0 as? UIButton }.first?.sendActions(for: .touchUpInside)
        XCTAssertEqual(tapped, "c")
        banner.setItems([])
        XCTAssertEqual(banner.intrinsicContentSize.height, 0)
    }

    func testGridCustomContentSelectionAndPartialRowWidth() throws {
        var config = ShellShortcutGrid.Configuration()
        config.columns = 3
        let grid = ShellShortcutGrid(configuration: config) { item in
            let label = UILabel()
            label.text = "Custom " + item.title
            return label
        }
        grid.setItems(entries)
        let size = grid.systemLayoutSizeFitting(CGSize(width: 300, height: 0),
                                                withHorizontalFittingPriority: .required,
                                                verticalFittingPriority: .fittingSizeLevel)
        XCTAssertGreaterThanOrEqual(size.height, 100)
        grid.frame = CGRect(origin: .zero, size: size)
        grid.layoutIfNeeded()
        let rows = try XCTUnwrap(grid.subviews.first as? UIStackView).arrangedSubviews.compactMap { $0 as? UIStackView }
        XCTAssertEqual(rows.count, 2)
        let first = try XCTUnwrap(rows.first?.arrangedSubviews.first as? UIButton)
        let last = try XCTUnwrap(rows.last?.arrangedSubviews[1] as? UIButton)
        XCTAssertEqual(first.bounds.width, last.bounds.width, accuracy: 1)
        var tapped: String?
        grid.onSelect = { tapped = $0.id }
        last.sendActions(for: .touchUpInside)
        XCTAssertEqual(tapped, "e")
        grid.setItems([])
        XCTAssertEqual(grid.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).height, 0)
    }
}
