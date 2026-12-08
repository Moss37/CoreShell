import CoreShell
import UIKit
import XCTest
@testable import ZhuiShuShenQi

final class ZSCoreTextTests: XCTestCase {
    func testMarkupParsingBooksLinksImagesAndHitTesting() {
        let markup = """
        强推 {{type:book,id:book-gmzz,title:诡秘之主,author:爱潜水的乌贼,cover:https%3A%2F%2Fexample.com%2F1.jpg}} 与《夜的命名术》！
        {{type:image,url:https%3A%2F%2Fexample.com%2Fbanner.png,size:600-300}}
        传送门：[[post:post-1 必看神作书单合集]]
        """

        let layout = ZSCoreTextParser.parseAndBuildLayout(
            markup: markup,
            maxWidth: 300,
            style: ZSCoreTextStyle(fontSize: 16, lineSpacing: 6)
        )

        // 1) 书籍、链接、图片标记全部精确解析
        XCTAssertEqual(layout.books.count, 2)
        XCTAssertEqual(layout.books[0].bookID, "book-gmzz")
        XCTAssertEqual(layout.books[0].title, "诡秘之主")
        XCTAssertEqual(layout.books[1].title, "夜的命名术")

        XCTAssertEqual(layout.links.count, 1)
        XCTAssertEqual(layout.links[0].kind, .post)
        XCTAssertEqual(layout.links[0].targetID, "post-1")
        XCTAssertEqual(layout.links[0].title, "必看神作书单合集")

        XCTAssertEqual(layout.images.count, 1)
        XCTAssertEqual(layout.images[0].urlString, "https://example.com/banner.png")
        // 图片宽度超出 maxWidth(300) 时按比例缩放为 300x150
        XCTAssertEqual(layout.images[0].displaySize, CGSize(width: 300, height: 150))
        XCTAssertGreaterThan(layout.images[0].uiKitFrame.width, 200)
        XCTAssertGreaterThan(layout.images[0].uiKitFrame.height, 100)

        // 2) 图片坐标命中测试（修复原版返回 nil 的缺陷）
        let imgCenter = CGPoint(x: layout.images[0].uiKitFrame.midX, y: layout.images[0].uiKitFrame.midY)
        if case let .image(hitImg)? = layout.interactiveElement(at: imgCenter) {
            XCTAssertEqual(hitImg.urlString, "https://example.com/banner.png")
        } else {
            XCTFail("Expected image hit at \(imgCenter)")
        }

        // 3) 书籍选区坐标反查命中测试
        let bookRects = layout.selectionRects(for: layout.books[0].range)
        XCTAssertFalse(bookRects.isEmpty)
        let bookPoint = CGPoint(x: bookRects[0].midX, y: bookRects[0].midY)
        if case let .book(hitBook)? = layout.interactiveElement(at: bookPoint) {
            XCTAssertEqual(hitBook.title, "诡秘之主")
        } else {
            XCTFail("Expected book hit at \(bookPoint)")
        }
    }

    func testMultiLineSelectionRectsAndNextParagraph() {
        let novelText = """
        第一段：蓝与紫的霓虹中，浓密的钢铁苍穹下，数据洪流的前端，是科技革命之后的世界，也是现实与虚幻的分界。

        第二段：钢铁与身体，过去与未来。这里，表世界与里世界并存，面前的一切，像是时间之墙近在眼前。
        """

        let layout = ZSCoreTextParser.buildPlainTextLayout(
            text: novelText,
            maxWidth: 180,
            style: ZSCoreTextStyle(fontSize: 16, lineSpacing: 8)
        )

        XCTAssertGreaterThanOrEqual(layout.lines.count, 4)

        // 跨行选区应生成多个不重叠行矩形
        let fullRange = NSRange(location: 0, length: min(45, layout.attributedText.length))
        let rects = layout.selectionRects(for: fullRange)
        XCTAssertGreaterThanOrEqual(rects.count, 2)
        XCTAssertTrue(rects.allSatisfy { $0.width > 0 && $0.height > 0 })

        // 顺序获取下一非空段落
        let p1 = layout.nextNonEmptyParagraph(after: "")
        XCTAssertTrue(p1.hasPrefix("第一段"))
        let p2 = layout.nextNonEmptyParagraph(after: p1)
        XCTAssertTrue(p2.hasPrefix("第二段"))
    }

    @MainActor
    func testDisplayViewRenderingSelectionAndHighlights() {
        let layout = ZSCoreTextParser.buildPlainTextLayout(
            text: "窗外细雨微凉，街角路灯在湿润的青石板上拉出长长的光影。",
            maxWidth: 240,
            style: ZSCoreTextStyle(fontSize: 18, lineSpacing: 8)
        )
        let view = ZSCoreTextDisplayView(frame: CGRect(origin: .zero, size: layout.contentSize))
        view.applyLayout(layout)
        XCTAssertEqual(view.intrinsicContentSize, layout.contentSize)

        view.selectRange(NSRange(location: 0, length: 6), showToolbar: true)
        XCTAssertTrue(view.isSelecting)
        XCTAssertEqual(layout.substring(for: view.selectedRange), "窗外细雨微凉")

        view.highlights = [ZSCoreTextHighlight(range: NSRange(location: 0, length: 6))]
        let snapshot = view.shellSnapshotImage()
        XCTAssertGreaterThan(snapshot.size.width, 0)
        XCTAssertGreaterThan(snapshot.size.height, 0)

        view.clearSelection()
        XCTAssertFalse(view.isSelecting)
    }
}
