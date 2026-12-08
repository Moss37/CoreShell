import CoreText
import Foundation
import UIKit

/// 单页排版结果
public struct ShellTextPage: Equatable, Sendable {
    public let pageIndex: Int
    public let range: NSRange
    public let text: String

    public init(pageIndex: Int, range: NSRange, text: String) {
        self.pageIndex = pageIndex
        self.range = range
        self.text = text
    }
}

/// 通用文本排版配置（字体、行距、段距、首行缩进、颜色）
public struct ShellTextTypography: Sendable {
    public var fontSize: CGFloat
    public var lineSpacing: CGFloat
    public var paragraphSpacing: CGFloat
    public var firstLineHeadIndent: CGFloat
    public var fontName: String?

    public init(
        fontSize: CGFloat = 18,
        lineSpacing: CGFloat = 8,
        paragraphSpacing: CGFloat = 12,
        firstLineHeadIndent: CGFloat = 0,
        fontName: String? = nil
    ) {
        self.fontSize = max(10, min(40, fontSize))
        self.lineSpacing = max(0, lineSpacing)
        self.paragraphSpacing = max(0, paragraphSpacing)
        self.firstLineHeadIndent = max(0, firstLineHeadIndent)
        self.fontName = fontName
    }

    public func makeAttributes(textColor: UIColor) -> [NSAttributedString.Key: Any] {
        let font: UIFont
        if let fontName, let custom = UIFont(name: fontName, size: fontSize) {
            font = custom
        } else {
            font = UIFont.systemFont(ofSize: fontSize, weight: .regular)
        }

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = lineSpacing
        paragraph.paragraphSpacing = paragraphSpacing
        paragraph.firstLineHeadIndent = firstLineHeadIndent
        paragraph.alignment = .justified
        paragraph.lineBreakMode = .byCharWrapping

        return [
            .font: font,
            .foregroundColor: textColor,
            .paragraphStyle: paragraph
        ]
    }
}

/// 通用 CoreText 长文本精确分页引擎（适用于电子书阅读器、长文档、协议预览等场景）
public enum ShellTextPaginator {
    /// 将长文本按指定渲染区域尺寸和排版配置切分为多页
    public static func paginate(
        text: String,
        containerSize: CGSize,
        typography: ShellTextTypography = ShellTextTypography(),
        textColor: UIColor = .label
    ) -> [ShellTextPage] {
        guard containerSize.width > 16, containerSize.height > 16 else {
            return text.isEmpty ? [] : [ShellTextPage(pageIndex: 0, range: NSRange(location: 0, length: (text as NSString).length), text: text)]
        }

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let attributed = NSAttributedString(
            string: trimmed,
            attributes: typography.makeAttributes(textColor: textColor)
        )
        let nsText = trimmed as NSString
        let totalLength = nsText.length
        let framesetter = CTFramesetterCreateWithAttributedString(attributed as CFAttributedString)
        let path = CGPath(rect: CGRect(origin: .zero, size: containerSize), transform: nil)

        var pages: [ShellTextPage] = []
        var currentOffset = 0
        var pageIndex = 0

        while currentOffset < totalLength {
            let frame = CTFramesetterCreateFrame(
                framesetter,
                CFRange(location: currentOffset, length: 0),
                path,
                nil
            )
            let visibleRange = CTFrameGetVisibleStringRange(frame)
            let stepLength = visibleRange.length > 0 ? visibleRange.length : min(1, totalLength - currentOffset)
            let nsRange = NSRange(location: currentOffset, length: stepLength)
            let pageText = nsText.substring(with: nsRange)

            pages.append(ShellTextPage(pageIndex: pageIndex, range: nsRange, text: pageText))
            currentOffset += stepLength
            pageIndex += 1
        }

        return pages
    }
}
