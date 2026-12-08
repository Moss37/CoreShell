import CoreShell
import UIKit
import XCTest

final class ShellExtensionsTests: XCTestCase {
    func testCollectionAndNumericExtensions() {
        let numbers = [10, 20, 30]
        XCTAssertEqual(numbers[safe: 1], 20)
        XCTAssertNil(numbers[safe: 5])
        XCTAssertTrue(numbers.isNotEmpty)
        XCTAssertFalse([Int]().isNotEmpty)

        XCTAssertEqual([1, 2, 3, 4, 5].chunked(into: 2), [[1, 2], [3, 4], [5]])
        XCTAssertEqual([1, 2, 2, 3, 1, 4].uniqued(), [1, 2, 3, 4])

        struct Item { let id: Int; let name: String }
        let items = [Item(id: 1, name: "a"), Item(id: 2, name: "b"), Item(id: 1, name: "c")]
        XCTAssertEqual(items.uniqued(by: \.id).map(\.name), ["a", "b"])

        XCTAssertEqual(15.clamped(to: 0...10), 10)
        XCTAssertEqual((-3).clamped(to: 0...10), 0)
        XCTAssertEqual(5.clamped(to: 0...10), 5)

        XCTAssertEqual(12_800.shellCompactChineseCount, "1.3万")
        XCTAssertEqual(150_000_000.shellCompactChineseCount, "1.5亿")
        XCTAssertEqual(999.shellCompactChineseCount, "999")
        XCTAssertFalse(Int64(1_048_576).shellFormattedByteSize.isEmpty)
    }

    func testStringDataDateAndURLExtensions() throws {
        XCTAssertEqual("  hello \n ".shell.trimmed, "hello")
        XCTAssertTrue("   \n".shell.isBlank)
        XCTAssertNil("   ".shell.nonEmpty)
        XCTAssertEqual("13800138000".shell.maskedPhone, "138****8000")
        XCTAssertEqual("alice@example.com".shell.maskedEmail, "a***@example.com")
        XCTAssertEqual("CoreShellFramework".shell.truncated(to: 9), "CoreShell…")
        XCTAssertTrue("13800138000".shell.matches(regex: "^1[3-9]\\d{9}$"))
        XCTAssertEqual("a1b2c3".shell.replacing(regex: "\\d+", with: "#"), "a#b#c#")

        let encoded = "CoreShell 扩展".shell.base64Encoded
        XCTAssertEqual(encoded.shell.base64Decoded, "CoreShell 扩展")

        let sampleData = Data([0x0A, 0xFF, 0x10])
        XCTAssertEqual(sampleData.shell.hexString, "0aff10")

        let jsonData = Data("{\"a\":1}".utf8)
        XCTAssertNotNil(jsonData.shell.prettyPrintedJSON)
        struct Payload: Decodable { let a: Int }
        XCTAssertEqual(try jsonData.shell.decoded(Payload.self).a, 1)

        let now = Date()
        XCTAssertEqual(now.addingTimeInterval(-30).shell.relativeTimeString(relativeTo: now), "刚刚")
        XCTAssertEqual(now.addingTimeInterval(-300).shell.relativeTimeString(relativeTo: now), "5分钟前")
        XCTAssertEqual(now.addingTimeInterval(-7200).shell.relativeTimeString(relativeTo: now), "2小时前")
        XCTAssertTrue(now.shell.isToday)
        XCTAssertGreaterThan(now.shell.unixMilliseconds, 0)

        let baseURL = URL(string: "https://example.com/search?page=1")!
        let updatedURL = baseURL.shell.appendingQueryItems(["q": "swift", "page": "2"])
        XCTAssertEqual(updatedURL.shell.queryParameters["page"], "2")
        XCTAssertEqual(updatedURL.shell.queryParameters["q"], "swift")
    }

    @MainActor
    func testUIKitExtensions() {
        let red = UIColor(shellHex: "#A70B0B")
        XCTAssertEqual(red.shellHexString(), "#A70B0B")
        let shortHex = UIColor(shellHex: "F00")
        XCTAssertEqual(shortHex.shellHexString(), "#FF0000")

        let img = red.shellImage(size: CGSize(width: 40, height: 20))
        let resized = img.shell.resized(to: CGSize(width: 10, height: 10))
        XCTAssertEqual(resized.size, CGSize(width: 10, height: 10))
        let scaled = img.shell.scaledToFit(maxDimension: 20)
        XCTAssertEqual(scaled.size, CGSize(width: 20, height: 10))
        XCTAssertNotNil(img.shell.compressedJPEGData(maxBytes: 10_000))

        let parentVC = UIViewController()
        let childVC = UIViewController()
        let container = UIView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        parentVC.view.addSubview(container)
        parentVC.shell.embed(childVC, in: container)
        XCTAssertEqual(parentVC.children.count, 1)
        XCTAssertTrue(childVC.view.shellFindViewController() === childVC)
        childVC.shell.removeFromParentController()
        XCTAssertTrue(parentVC.children.isEmpty)

        container.shellRoundCorners([.topLeft, .topRight], radius: 8)
        container.shellApplyBorder(color: red, width: 1)
        container.shellApplyShadow()
        XCTAssertEqual(container.layer.cornerRadius, 8)
        XCTAssertEqual(container.shellSnapshotImage().size, CGSize(width: 100, height: 100))

        let tableView = UITableView()
        tableView.shellRegister(UITableViewCell.self)
        let cell = tableView.shellDequeue(UITableViewCell.self, for: IndexPath(row: 0, section: 0))
        XCTAssertNotNil(cell)
    }
}
