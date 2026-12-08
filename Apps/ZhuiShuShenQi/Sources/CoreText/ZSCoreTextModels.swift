import CoreText
import Foundation
import UIKit

/// 富文本排版样式配置（替代原版单例 CTSettings，纯值类型、线程安全）
public struct ZSCoreTextStyle: Sendable {
    public var fontSize: CGFloat
    public var fontName: String?
    public var lineSpacing: CGFloat
    public var paragraphSpacing: CGFloat
    public var firstLineHeadIndent: CGFloat
    public var alignment: NSTextAlignment
    public var textColorHex: String
    public var accentColorHex: String

    public init(
        fontSize: CGFloat = ZhuiShuConstants.Reader.defaultFontSize,
        fontName: String? = nil,
        lineSpacing: CGFloat = ZhuiShuConstants.Reader.defaultLineSpacing,
        paragraphSpacing: CGFloat = 10,
        firstLineHeadIndent: CGFloat = 0,
        alignment: NSTextAlignment = .justified,
        textColorHex: String = "#222222",
        accentColorHex: String = "#D96B27"
    ) {
        self.fontSize = fontSize.clamped(to: 10...40)
        self.fontName = fontName
        self.lineSpacing = max(0, lineSpacing)
        self.paragraphSpacing = max(0, paragraphSpacing)
        self.firstLineHeadIndent = max(0, firstLineHeadIndent)
        self.alignment = alignment
        self.textColorHex = textColorHex
        self.accentColorHex = accentColorHex
    }

    public func makeBaseAttributes(textColor: UIColor? = nil) -> [NSAttributedString.Key: Any] {
        let font: UIFont
        if let fontName, let custom = UIFont(name: fontName, size: fontSize) {
            font = custom
        } else {
            font = .systemFont(ofSize: fontSize, weight: .regular)
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = lineSpacing
        paragraph.paragraphSpacing = paragraphSpacing
        paragraph.firstLineHeadIndent = firstLineHeadIndent
        paragraph.alignment = alignment
        paragraph.lineBreakMode = .byCharWrapping

        let resolvedColor = textColor.or(UIColor(shellHex: textColorHex))
        return [
            .font: font,
            .foregroundColor: resolvedColor,
            .paragraphStyle: paragraph
        ]
    }

    public func makeAccentAttributes(accentColor: UIColor? = nil) -> [NSAttributedString.Key: Any] {
        var attrs = makeBaseAttributes(textColor: accentColor.or(UIColor(shellHex: accentColorHex)))
        attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
        return attrs
    }
}

/// 富文本内嵌书籍引用标记（支持 `{{type:book,...}}` 与 `《书名》`）
public struct ZSCoreTextBookToken: Equatable, Sendable {
    public let bookID: String
    public let title: String
    public let author: String
    public let coverURL: String
    public let range: NSRange

    public init(bookID: String, title: String, author: String = "", coverURL: String = "", range: NSRange) {
        self.bookID = bookID
        self.title = title
        self.author = author
        self.coverURL = coverURL
        self.range = range
    }
}

/// 富文本内嵌链接标记（支持 `[[post:id 标题]]` / `[[booklist:id 标题]]` / 普通链接）
public struct ZSCoreTextLinkToken: Equatable, Sendable {
    public enum TargetKind: String, Sendable {
        case post
        case booklist
        case url
    }

    public let kind: TargetKind
    public let targetID: String
    public let title: String
    public let range: NSRange

    public init(kind: TargetKind, targetID: String, title: String, range: NSRange) {
        self.kind = kind
        self.targetID = targetID
        self.title = title
        self.range = range
    }
}

/// 富文本内嵌图片标记（支持 `{{type:image,url:...,size:w-h}}`）
public struct ZSCoreTextImageToken: Equatable, Sendable {
    public let id: String
    public let urlString: String
    public let displaySize: CGSize
    public let range: NSRange
    public var uiKitFrame: CGRect

    public init(
        id: String = UUID().uuidString,
        urlString: String,
        displaySize: CGSize,
        range: NSRange,
        uiKitFrame: CGRect = .zero
    ) {
        self.id = id
        self.urlString = urlString
        self.displaySize = displaySize
        self.range = range
        self.uiKitFrame = uiKitFrame
    }
}

/// 划线高亮区间
public struct ZSCoreTextHighlight: Equatable, Sendable {
    public let range: NSRange
    public let colorHex: String

    public init(range: NSRange, colorHex: String = "#FFE082") {
        self.range = range
        self.colorHex = colorHex
    }
}

/// 预计算的每行几何信息（构建布局时计算一次，命中测试与选区计算均为 O(L)）
public struct ZSCoreTextLineMetrics {
    public let line: CTLine
    public let coreTextOrigin: CGPoint
    public let uiKitFrame: CGRect
    public let stringRange: NSRange
    public let ascent: CGFloat
    public let descent: CGFloat
}

/// 点击命中结果
public enum ZSCoreTextHitTarget: Equatable, Sendable {
    case book(ZSCoreTextBookToken)
    case link(ZSCoreTextLinkToken)
    case image(ZSCoreTextImageToken)
}

/// 不可变 CoreText 排版结果（持有 CTFrame、预计算行几何信息及全部可交互元素）
public final class ZSCoreTextLayout {
    public let attributedText: NSAttributedString
    public let ctFrame: CTFrame
    public let contentSize: CGSize
    public let lines: [ZSCoreTextLineMetrics]
    public let books: [ZSCoreTextBookToken]
    public let links: [ZSCoreTextLinkToken]
    public let images: [ZSCoreTextImageToken]

    public init(
        attributedText: NSAttributedString,
        ctFrame: CTFrame,
        contentSize: CGSize,
        lines: [ZSCoreTextLineMetrics],
        books: [ZSCoreTextBookToken],
        links: [ZSCoreTextLinkToken],
        images: [ZSCoreTextImageToken]
    ) {
        self.attributedText = attributedText
        self.ctFrame = ctFrame
        self.contentSize = contentSize
        self.lines = lines
        self.books = books
        self.links = links
        self.images = images
    }

    /// O(L) 精确坐标反查 UTF-16 字符索引（替代原版 O(N³) 嵌套循环）
    public func characterIndex(at uiKitPoint: CGPoint) -> Int? {
        guard !lines.isEmpty else { return nil }
        for metrics in lines {
            let expandedY = metrics.uiKitFrame.insetBy(dx: -4, dy: -4)
            guard uiKitPoint.y >= expandedY.minY && uiKitPoint.y <= expandedY.maxY else { continue }
            let localX = max(0, uiKitPoint.x - metrics.coreTextOrigin.x)
            let idx = CTLineGetStringIndexForPosition(metrics.line, CGPoint(x: localX, y: 0))
            if idx != kCFNotFound {
                let maxValid = max(0, attributedText.length - 1)
                return min(idx, maxValid)
            }
        }
        // 拖动手柄越过首行或末行时平滑吸附到首字符/尾字符
        if let first = lines.first, uiKitPoint.y < first.uiKitFrame.minY {
            return first.stringRange.location
        }
        if let last = lines.last, uiKitPoint.y > last.uiKitFrame.maxY {
            return max(0, last.stringRange.location + last.stringRange.length - 1)
        }
        return nil
    }

    /// 计算任意 UTF-16 文本范围在 UIKit 坐标系下的逐行高亮矩形（修复原版多行选区错位问题）
    public func selectionRects(for targetRange: NSRange) -> [CGRect] {
        guard targetRange.location != NSNotFound, targetRange.length > 0 else { return [] }
        var result: [CGRect] = []
        result.reserveCapacity(4)

        for metrics in lines {
            let intersection = NSIntersectionRange(metrics.stringRange, targetRange)
            guard intersection.length > 0 else { continue }

            let startX = CTLineGetOffsetForStringIndex(metrics.line, intersection.location, nil)
            let endX = CTLineGetOffsetForStringIndex(metrics.line, intersection.location + intersection.length, nil)
            let width = max(2, endX - startX)
            let rect = CGRect(
                x: metrics.coreTextOrigin.x + startX,
                y: metrics.uiKitFrame.origin.y,
                width: width,
                height: metrics.uiKitFrame.height
            )
            result.append(rect)
        }
        return result
    }

    /// 精确命中测试：优先检测内嵌图片，再检测书籍与链接标记
    public func interactiveElement(at uiKitPoint: CGPoint) -> ZSCoreTextHitTarget? {
        for image in images where image.uiKitFrame.contains(uiKitPoint) {
            return .image(image)
        }
        guard let charIndex = characterIndex(at: uiKitPoint) else { return nil }
        for book in books where NSLocationInRange(charIndex, book.range) {
            return .book(book)
        }
        for link in links where NSLocationInRange(charIndex, link.range) {
            return .link(link)
        }
        return nil
    }

    /// 根据选中范围提取纯文本
    public func substring(for range: NSRange) -> String {
        guard range.location != NSNotFound, range.length > 0 else { return "" }
        let safeRange = NSIntersectionRange(range, NSRange(location: 0, length: attributedText.length))
        guard safeRange.length > 0 else { return "" }
        return (attributedText.string as NSString).substring(with: safeRange)
    }

    /// 获取长按点所在的自然词/短语范围（避免仅选中单字）
    public func wordRange(around charIndex: Int) -> NSRange {
        let total = attributedText.length
        guard total > 0 else { return NSRange(location: 0, length: 0) }
        let safeIdx = charIndex.clamped(to: 0...(total - 1))
        let length = min(4, total - safeIdx)
        return NSRange(location: safeIdx, length: max(1, length))
    }

    /// 顺序获取下一段非空文本（供听书逐段高亮朗读使用）
    public func nextNonEmptyParagraph(after current: String) -> String {
        let paragraphs = attributedText.string
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter(\.isNotEmpty)
        guard !paragraphs.isEmpty else { return "" }
        let trimmedCurrent = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedCurrent.isEmpty { return paragraphs[0] }
        if let idx = paragraphs.firstIndex(where: { $0.contains(trimmedCurrent) }), idx + 1 < paragraphs.count {
            return paragraphs[idx + 1]
        }
        return ""
    }
}
