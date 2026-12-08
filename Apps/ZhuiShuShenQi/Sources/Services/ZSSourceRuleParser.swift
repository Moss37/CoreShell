import CoreShell
import Foundation

/// 书源解析验证结果
public struct ZSSourceVerifyStep: Equatable, Sendable {
    public let fieldName: String
    public let ruleExpression: String
    public let matchedValue: String?
    public let passed: Bool
}

/// 兼容原项目 `addSource.md` 规则格式的纯 Swift 书源解析与验证引擎（支持 `@selector@index@attr` 与正文清洗）
public enum ZSSourceRuleParser {
    /// 验证书源规则对示例 HTML 片段的匹配结果（逐条报告）
    public static func verify(rule: ZSBookSourceRule, sampleHTML: String) -> [ZSSourceVerifyStep] {
        let checks: [(String, String)] = [
            ("bookName", rule.bookNameRule),
            ("bookAuthor", rule.bookAuthorRule),
            ("bookUrl", rule.bookUrlRule),
            ("bookLastChapter", rule.bookLastChapterRule),
            ("content", rule.contentRule)
        ]

        return checks.map { name, expr in
            let extracted = extract(expression: expr, from: sampleHTML, baseHost: rule.host)
            let finalValue: String?
            if name == "content", let raw = extracted {
                finalValue = cleanContent(raw, removePattern: rule.contentRemove, replacePattern: rule.contentReplace)
            } else {
                finalValue = extracted
            }
            let ok = !(finalValue.orEmpty.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            return ZSSourceVerifyStep(
                fieldName: name,
                ruleExpression: expr,
                matchedValue: finalValue,
                passed: ok
            )
        }
    }

    /// 解析 `@selector@index@attr` 规则并从 HTML 提取文本或链接
    public static func extract(expression: String, from html: String, baseHost: String) -> String? {
        let trimmed = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let segments = trimmed.split(separator: "@", omittingEmptySubsequences: false).map(String.init)
        let selector: String
        let index: Int
        let attr: String

        if segments.count >= 4 {
            selector = segments[1].trimmingCharacters(in: .whitespaces)
            index = Int(segments[2].trimmingCharacters(in: .whitespaces)).orZero
            attr = segments[3].trimmingCharacters(in: .whitespaces)
        } else {
            selector = trimmed
            index = 0
            attr = ""
        }

        let matches = matchElements(selector: selector, in: html)
        guard index >= 0, index < matches.count else { return nil }
        let elementHTML = matches[index]

        if attr.hasPrefix("abs:href") || attr == "href" {
            guard let rawHref = extractAttribute("href", from: elementHTML) else { return nil }
            return resolveAbsoluteURL(rawHref, host: baseHost)
        }
        if attr.hasPrefix("abs:src") || attr == "src" {
            guard let rawSrc = extractAttribute("src", from: elementHTML) else { return nil }
            return resolveAbsoluteURL(rawSrc, host: baseHost)
        }

        return stripHTMLTags(from: elementHTML)
    }

    /// 正文清洗（支持 contentRemove 正则剔除与 contentReplace 替换）
    public static func cleanContent(_ raw: String, removePattern: String, replacePattern: String) -> String {
        var text = raw
        if !removePattern.isEmpty {
            let parts = removePattern.split(separator: "|").map(String.init)
            for item in parts where !item.isEmpty {
                text = text.replacingOccurrences(of: item, with: "")
            }
        }
        if !replacePattern.isEmpty {
            let pairs = replacePattern.components(separatedBy: "->")
            if pairs.count == 2 {
                text = text.replacingOccurrences(of: pairs[0], with: pairs[1])
            }
        }
        return text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 将本地 TXT 全文按中文章节标题正则自动切分为章节列表
    public static func splitLocalTXTChapters(fullText: String, bookID: String) -> [ZSChapter] {
        let normalized = fullText.replacingOccurrences(of: "\r\n", with: "\n")
        let pattern = "(?m)^[ \\t]*(第[零一二三四五六七八九十百千万0-9]+[章节回卷集部篇][^\\n]{0,40})$"
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return [ZSChapter(id: "\(bookID)-ch-0", index: 0, title: "正文", content: normalized)]
        }

        let nsText = normalized as NSString
        let matches = regex.matches(in: normalized, range: NSRange(location: 0, length: nsText.length))
        guard !matches.isEmpty else {
            return [ZSChapter(id: "\(bookID)-ch-0", index: 0, title: "全文", content: normalized)]
        }

        var chapters: [ZSChapter] = []
        for (idx, match) in matches.enumerated() {
            let title = nsText.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            let contentStart = match.range.location + match.range.length
            let contentEnd = (idx + 1 < matches.count) ? matches[idx + 1].range.location : nsText.length
            let length = max(0, contentEnd - contentStart)
            let body = nsText.substring(with: NSRange(location: contentStart, length: length))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            chapters.append(
                ZSChapter(
                    id: "\(bookID)-ch-\(idx)",
                    index: idx,
                    title: title,
                    content: body.isEmpty ? "（本章节暂无正文内容）" : body
                )
            )
        }
        return chapters
    }

    // MARK: - 轻量选择器匹配辅助

    private static func matchElements(selector: String, in html: String) -> [String] {
        let tokens = selector.split(separator: " ").map(String.init)
        guard let lastToken = tokens.last, !lastToken.isEmpty else {
            return [html]
        }

        var scope = html
        if tokens.count > 1 {
            for parentToken in tokens.dropLast() {
                if let narrowed = findTagBlocks(matching: parentToken, in: scope).first {
                    scope = narrowed
                }
            }
        }
        return findTagBlocks(matching: lastToken, in: scope)
    }

    private static func findTagBlocks(matching token: String, in html: String) -> [String] {
        let pattern: String
        if token.hasPrefix(".") {
            let className = NSRegularExpression.escapedPattern(for: String(token.dropFirst()))
            pattern = "<([a-zA-Z0-9]+)[^>]*class=[\"'][^\"']*\\b\(className)\\b[^\"']*[\"'][^>]*>[\\s\\S]*?</\\1>"
        } else if token.contains("#") {
            let comps = token.split(separator: "#").map(String.init)
            let tag = comps.count == 2 && !comps[0].isEmpty ? NSRegularExpression.escapedPattern(for: comps[0]) : "[a-zA-Z0-9]+"
            let idVal = NSRegularExpression.escapedPattern(for: comps.last.orEmpty)
            pattern = "<(\(tag))[^>]*id=[\"']\(idVal)[\"'][^>]*>[\\s\\S]*?</\\1>"
        } else {
            let tag = NSRegularExpression.escapedPattern(for: token)
            pattern = "<(\(tag))\\b[^>]*>[\\s\\S]*?</\\1>"
        }

        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return []
        }
        let nsHTML = html as NSString
        return regex.matches(in: html, range: NSRange(location: 0, length: nsHTML.length))
            .map { nsHTML.substring(with: $0.range) }
    }

    private static func extractAttribute(_ attrName: String, from elementHTML: String) -> String? {
        let pattern = "\(attrName)=[\"']([^\"']+)[\"']"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let ns = elementHTML as NSString
        guard let match = regex.firstMatch(in: elementHTML, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges > 1 else { return nil }
        return ns.substring(with: match.range(at: 1))
    }

    private static func resolveAbsoluteURL(_ raw: String, host: String) -> String {
        if raw.hasPrefix("http://") || raw.hasPrefix("https://") {
            return raw
        }
        guard let base = URL(string: host),
              let resolved = URL(string: raw, relativeTo: base) else {
            return raw
        }
        return resolved.absoluteString
    }

    private static func stripHTMLTags(from html: String) -> String {
        let withNewlines = html
            .replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: .regularExpression)
            .replacingOccurrences(of: "</p>", with: "\n\n", options: .caseInsensitive)
        let stripped = withNewlines.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        return stripped
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
