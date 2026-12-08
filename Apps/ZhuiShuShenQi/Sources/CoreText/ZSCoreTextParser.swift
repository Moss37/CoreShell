import CoreText
import Foundation
import UIKit

/// 安全的 CTRunDelegate 尺寸载体（由 dealloc 回调精确释放，杜绝内存泄漏与悬空指针）
private final class ZSRunDelegateMetrics {
    let width: CGFloat
    let height: CGFloat

    init(width: CGFloat, height: CGFloat) {
        self.width = width
        self.height = height
    }
}

/// 追书富文本解析与 CoreText 排版引擎（完全重写，零第三方依赖、UTF-16 范围精确对齐）
/// 支持：
/// 1) `{{type:book,id:...,title:...,author:...,cover:...}}`
/// 2) `{{type:image,url:...,size:w-h}}`（通过 CTRunDelegate 精确占位并回填 UIKit 坐标）
/// 3) `[[post:id 标题]]` / `[[booklist:id 标题]]`
/// 4) `《书名》` 独立书名高亮识别
/// 5) 纯小说文本高效单页排版
public enum ZSCoreTextParser {
    private static let markupRegex: NSRegularExpression? = {
        let pattern = "(\\{\\{.*?\\}\\})|(\\[\\[.*?\\]\\])|(《[^《》\\n]{1,32}》)"
        return try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators])
    }()

    /// 纯小说文本排版（供阅读器逐页渲染使用，避免多余正则开销）
    public static func buildPlainTextLayout(
        text: String,
        maxWidth: CGFloat,
        maxHeight: CGFloat = .greatestFiniteMagnitude,
        style: ZSCoreTextStyle,
        textColor: UIColor? = nil
    ) -> ZSCoreTextLayout {
        let attributed = NSAttributedString(
            string: text,
            attributes: style.makeBaseAttributes(textColor: textColor)
        )
        return buildLayout(
            attributedText: attributed,
            maxWidth: maxWidth,
            maxHeight: maxHeight,
            books: [],
            links: [],
            images: []
        )
    }

    /// 追书富文本标记解析 + CoreText 排版
    public static func parseAndBuildLayout(
        markup: String,
        maxWidth: CGFloat,
        maxHeight: CGFloat = .greatestFiniteMagnitude,
        style: ZSCoreTextStyle = ZSCoreTextStyle(),
        textColor: UIColor? = nil,
        accentColor: UIColor? = nil
    ) -> ZSCoreTextLayout {
        let baseAttrs = style.makeBaseAttributes(textColor: textColor)
        let accentAttrs = style.makeAccentAttributes(accentColor: accentColor)

        let nsMarkup = markup as NSString
        let fullRange = NSRange(location: 0, length: nsMarkup.length)
        let matches = (markupRegex?.matches(in: markup, options: [], range: fullRange)).or([])

        let result = NSMutableAttributedString()
        var books: [ZSCoreTextBookToken] = []
        var links: [ZSCoreTextLinkToken] = []
        var images: [ZSCoreTextImageToken] = []

        var cursor = 0
        for match in matches {
            let matchRange = match.range
            if matchRange.location > cursor {
                let plainSegment = nsMarkup.substring(with: NSRange(location: cursor, length: matchRange.location - cursor))
                result.append(NSAttributedString(string: plainSegment, attributes: baseAttrs))
            }

            let tokenText = nsMarkup.substring(with: matchRange)
            if tokenText.hasPrefix("{{") && tokenText.hasSuffix("}}") {
                let fields = parseCurlyKeyValues(tokenText)
                let kind = fields["type"].orEmpty.lowercased()
                if kind == "book" {
                    let title = fields["title"].or("未知书籍")
                    let display = "《\(title)》"
                    let tokenRange = NSRange(location: result.length, length: (display as NSString).length)
                    books.append(
                        ZSCoreTextBookToken(
                            bookID: fields["id"].orEmpty,
                            title: title,
                            author: fields["author"].orEmpty,
                            coverURL: fields["cover"].orEmpty.shell.urlDecoded,
                            range: tokenRange
                        )
                    )
                    result.append(NSAttributedString(string: display, attributes: accentAttrs))
                } else if kind == "image" {
                    let rawSize = parseImageSize(fields["size"].orEmpty, maxWidth: maxWidth)
                    let placeholder = makeImagePlaceholder(size: rawSize)
                    let tokenRange = NSRange(location: result.length, length: placeholder.length)
                    let token = ZSCoreTextImageToken(
                        urlString: fields["url"].orEmpty.shell.urlDecoded,
                        displaySize: rawSize,
                        range: tokenRange
                    )
                    images.append(token)
                    result.append(placeholder)
                } else {
                    result.append(NSAttributedString(string: tokenText, attributes: baseAttrs))
                }
            } else if tokenText.hasPrefix("[[") && tokenText.hasSuffix("]]") {
                if let link = parseBracketLink(tokenText, insertionLocation: result.length) {
                    links.append(link)
                    result.append(NSAttributedString(string: link.title, attributes: accentAttrs))
                } else {
                    result.append(NSAttributedString(string: tokenText, attributes: baseAttrs))
                }
            } else if tokenText.hasPrefix("《") && tokenText.hasSuffix("》") {
                let title = String(tokenText.dropFirst().dropLast())
                let tokenRange = NSRange(location: result.length, length: (tokenText as NSString).length)
                books.append(ZSCoreTextBookToken(bookID: "", title: title, range: tokenRange))
                result.append(NSAttributedString(string: tokenText, attributes: accentAttrs))
            }

            cursor = matchRange.location + matchRange.length
        }

        if cursor < nsMarkup.length {
            let tail = nsMarkup.substring(from: cursor)
            result.append(NSAttributedString(string: tail, attributes: baseAttrs))
        }

        return buildLayout(
            attributedText: result,
            maxWidth: maxWidth,
            maxHeight: maxHeight,
            books: books,
            links: links,
            images: images
        )
    }

    /// 根据已构建的 NSAttributedString 生成不可变 CoreText 排版结果，并预计算所有行与图片的 UIKit 坐标
    public static func buildLayout(
        attributedText: NSAttributedString,
        maxWidth: CGFloat,
        maxHeight: CGFloat = .greatestFiniteMagnitude,
        books: [ZSCoreTextBookToken],
        links: [ZSCoreTextLinkToken],
        images: [ZSCoreTextImageToken]
    ) -> ZSCoreTextLayout {
        let safeWidth = max(20, maxWidth)
        let framesetter = CTFramesetterCreateWithAttributedString(attributedText as CFAttributedString)
        let suggested = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter,
            CFRange(location: 0, length: 0),
            nil,
            CGSize(width: safeWidth, height: maxHeight),
            nil
        )
        let finalHeight = max(1, ceil(suggested.height))
        let contentSize = CGSize(width: safeWidth, height: finalHeight)
        let path = CGPath(rect: CGRect(origin: .zero, size: contentSize), transform: nil)
        let ctFrame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)

        let rawLines = (CTFrameGetLines(ctFrame) as? [CTLine]).or([])
        var origins = [CGPoint](repeating: .zero, count: rawLines.count)
        CTFrameGetLineOrigins(ctFrame, CFRange(location: 0, length: 0), &origins)

        var lineMetrics: [ZSCoreTextLineMetrics] = []
        lineMetrics.reserveCapacity(rawLines.count)

        var resolvedImages = images
        var nextImageIdx = 0

        for idx in 0..<rawLines.count {
            let line = rawLines[idx]
            let origin = origins[idx]
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            let lineWidth = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
            let cfRange = CTLineGetStringRange(line)
            let nsRange = NSRange(location: max(0, cfRange.location), length: max(0, cfRange.length))

            let uiKitY = finalHeight - origin.y - ascent
            let uiKitRect = CGRect(x: origin.x, y: uiKitY, width: lineWidth, height: ascent + descent)

            lineMetrics.append(
                ZSCoreTextLineMetrics(
                    line: line,
                    coreTextOrigin: origin,
                    uiKitFrame: uiKitRect,
                    stringRange: nsRange,
                    ascent: ascent,
                    descent: descent
                )
            )

            // 定位本行中所有 CTRunDelegate 图片占位符，精确换算为 UIKit 坐标
            if nextImageIdx < resolvedImages.count,
               let runs = CTLineGetGlyphRuns(line) as? [CTRun] {
                for run in runs where nextImageIdx < resolvedImages.count {
                    let runAttrs = CTRunGetAttributes(run) as NSDictionary
                    guard runAttrs[kCTRunDelegateAttributeName] != nil else { continue }
                    var runAscent: CGFloat = 0
                    var runDescent: CGFloat = 0
                    let runWidth = CGFloat(CTRunGetTypographicBounds(run, CFRange(location: 0, length: 0), &runAscent, &runDescent, nil))
                    let runX = origin.x + CTLineGetOffsetForStringIndex(line, CTRunGetStringRange(run).location, nil)
                    let imgUIKitY = finalHeight - (origin.y + runAscent)
                    resolvedImages[nextImageIdx].uiKitFrame = CGRect(
                        x: runX,
                        y: imgUIKitY,
                        width: runWidth,
                        height: runAscent + runDescent
                    )
                    nextImageIdx += 1
                }
            }
        }

        return ZSCoreTextLayout(
            attributedText: attributedText,
            ctFrame: ctFrame,
            contentSize: contentSize,
            lines: lineMetrics,
            books: books,
            links: links,
            images: resolvedImages
        )
    }

    // MARK: - Private Helpers

    private static func makeImagePlaceholder(size: CGSize) -> NSAttributedString {
        let metrics = ZSRunDelegateMetrics(width: size.width, height: size.height)
        var callbacks = CTRunDelegateCallbacks(
            version: kCTRunDelegateVersion1,
            dealloc: { pointer in
                Unmanaged<ZSRunDelegateMetrics>.fromOpaque(pointer).release()
            },
            getAscent: { pointer in
                Unmanaged<ZSRunDelegateMetrics>.fromOpaque(pointer).takeUnretainedValue().height
            },
            getDescent: { _ in 0 },
            getWidth: { pointer in
                Unmanaged<ZSRunDelegateMetrics>.fromOpaque(pointer).takeUnretainedValue().width
            }
        )
        let refCon = Unmanaged.passRetained(metrics).toOpaque()
        guard let delegate = CTRunDelegateCreate(&callbacks, refCon) else {
            Unmanaged<ZSRunDelegateMetrics>.fromOpaque(refCon).release()
            return NSAttributedString(string: "")
        }
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTRunDelegateAttributeName as String): delegate
        ]
        // U+FFFC (Object Replacement Character)
        return NSAttributedString(string: "\u{FFFC}", attributes: attrs)
    }

    private static func parseCurlyKeyValues(_ raw: String) -> [String: String] {
        let inner = String(raw.dropFirst(2).dropLast(2))
        var dict: [String: String] = [:]
        for pair in inner.split(separator: ",") {
            if let colon = pair.firstIndex(of: ":") {
                let key = String(pair[..<colon]).shell.trimmed
                let value = String(pair[pair.index(after: colon)...]).shell.trimmed
                if !key.isEmpty {
                    dict[key] = value
                }
            }
        }
        return dict
    }

    private static func parseImageSize(_ raw: String, maxWidth: CGFloat) -> CGSize {
        let parts = raw.split(separator: "-").compactMap { Double($0) }
        var width: CGFloat = parts.count == 2 ? CGFloat(parts[0]) : min(240, maxWidth)
        var height: CGFloat = parts.count == 2 ? CGFloat(parts[1]) : 160
        if width <= 0 { width = min(240, maxWidth) }
        if height <= 0 { height = 160 }
        if width > maxWidth && maxWidth > 0 {
            height = (height / width) * maxWidth
            width = maxWidth
        }
        return CGSize(width: width.rounded(), height: height.rounded())
    }

    private static func parseBracketLink(_ raw: String, insertionLocation: Int) -> ZSCoreTextLinkToken? {
        let inner = String(raw.dropFirst(2).dropLast(2)).shell.trimmed
        guard !inner.isEmpty else { return nil }
        let parts = inner.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard let head = parts.first else { return nil }
        let title = parts.count > 1 ? String(parts[1]).shell.trimmed : String(head)
        let headStr = String(head)

        let kind: ZSCoreTextLinkToken.TargetKind
        let targetID: String
        if headStr.hasPrefix("post:") {
            kind = .post
            targetID = String(headStr.dropFirst(5))
        } else if headStr.hasPrefix("booklist:") {
            kind = .booklist
            targetID = String(headStr.dropFirst(9))
        } else {
            kind = .url
            targetID = headStr
        }
        let range = NSRange(location: insertionLocation, length: (title as NSString).length)
        return ZSCoreTextLinkToken(kind: kind, targetID: targetID, title: title, range: range)
    }
}
