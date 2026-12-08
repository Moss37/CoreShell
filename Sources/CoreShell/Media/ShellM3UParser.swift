import Foundation

/// M3U 频道目录解析错误（明确区分 HTML 错误页、HLS 分片清单与合法空目录）
public enum ShellM3UParseError: Error, Equatable, Sendable {
    /// 输入内容为服务器返回的 HTML 页面（如 404/502/登录拦截页），而非 M3U 清单
    case htmlResponseDetected
    /// 输入内容为 HLS 媒体分片清单（含 `#EXT-X-TARGETDURATION` 等分片标记），不应解析为频道目录
    case hlsMediaPlaylistNotDirectory
}

/// 解析出的单个 M3U 频道条目
public struct ShellM3UChannel: Equatable, Codable, Sendable {
    public let name: String
    public let group: String?
    public let logoURL: URL?
    public let mediaURL: URL
    public let tvgID: String?
    public let attributes: [String: String]

    public init(
        name: String,
        group: String? = nil,
        logoURL: URL? = nil,
        mediaURL: URL,
        tvgID: String? = nil,
        attributes: [String: String] = [:]
    ) {
        self.name = name
        self.group = group
        self.logoURL = logoURL
        self.mediaURL = mediaURL
        self.tvgID = tvgID
        self.attributes = attributes
    }
}

/// 纯函数 M3U 频道目录解析器（不执行文件读取与网络请求，可直接用于后台任务）
public enum ShellM3UParser {
    private static let hlsMediaPlaylistTags: [String] = [
        "#EXT-X-TARGETDURATION",
        "#EXT-X-MEDIA-SEQUENCE",
        "#EXT-X-ENDLIST",
        "#EXT-X-PLAYLIST-TYPE",
        "#EXT-X-BYTERANGE",
        "#EXT-X-DISCONTINUITY",
        "#EXT-X-MAP"
    ]

    /// 解析 M3U 清单文本并保持原顺序输出频道列表；合法空目录返回 `[]`
    public static func parse(_ text: String, baseURL: URL? = nil) throws -> [ShellM3UChannel] {
        // 剥离 UTF-8 BOM
        let cleaned = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        let trimmedAll = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAll.isEmpty else {
            return []
        }

        // 1. 识别 HTML 错误页
        if looksLikeHTML(trimmedAll) {
            throw ShellM3UParseError.htmlResponseDetected
        }

        let lines = cleaned
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")

        // 2. 识别 HLS 媒体分片清单（防止把 .ts/.m4s 视频分片当成频道）
        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            let upper = line.uppercased()
            if hlsMediaPlaylistTags.contains(where: { upper.hasPrefix($0) }) {
                throw ShellM3UParseError.hlsMediaPlaylistNotDirectory
            }
        }

        // 3. 顺序解析 #EXTINF 与媒体地址
        var channels: [ShellM3UChannel] = []
        var pendingName: String?
        var pendingAttributes: [String: String] = [:]
        var pendingGroupOverride: String?

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }

            let upper = line.uppercased()
            if upper.hasPrefix("#EXTM3U") {
                continue
            }
            if upper.hasPrefix("#EXTINF:") {
                let parsed = parseExtInfLine(line)
                pendingName = parsed.name
                pendingAttributes = parsed.attributes
                pendingGroupOverride = nil
                continue
            }
            if upper.hasPrefix("#EXTGRP:") {
                let grp = String(line.dropFirst("#EXTGRP:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !grp.isEmpty {
                    pendingGroupOverride = grp
                }
                continue
            }
            if line.hasPrefix("#") {
                continue
            }

            // 非注释行视为媒体地址
            guard let resolvedURL = resolveMediaURL(line, baseURL: baseURL) else {
                pendingName = nil
                pendingAttributes = [:]
                pendingGroupOverride = nil
                continue
            }

            let rawGroup = pendingGroupOverride ?? pendingAttributes["group-title"]
            let group = rawGroup?.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalizedGroup = (group?.isEmpty == false) ? group : nil

            let logoRaw = pendingAttributes["tvg-logo"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            let logoURL: URL? = (logoRaw?.isEmpty == false) ? resolveMediaURL(logoRaw!, baseURL: baseURL) : nil

            let tvgIDRaw = pendingAttributes["tvg-id"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            let tvgID = (tvgIDRaw?.isEmpty == false) ? tvgIDRaw : nil

            let fallbackName = resolvedURL.lastPathComponent.isEmpty ? resolvedURL.absoluteString : resolvedURL.lastPathComponent
            let finalName = (pendingName?.isEmpty == false) ? pendingName! : fallbackName

            channels.append(
                ShellM3UChannel(
                    name: finalName,
                    group: normalizedGroup,
                    logoURL: logoURL,
                    mediaURL: resolvedURL,
                    tvgID: tvgID,
                    attributes: pendingAttributes
                )
            )

            pendingName = nil
            pendingAttributes = [:]
            pendingGroupOverride = nil
        }

        return channels
    }

    private static func looksLikeHTML(_ trimmed: String) -> Bool {
        let prefix = String(trimmed.prefix(256)).lowercased()
        return prefix.hasPrefix("<!doctype html")
            || prefix.hasPrefix("<html")
            || prefix.hasPrefix("<head")
            || prefix.hasPrefix("<body")
            || prefix.contains("<html")
            || (prefix.contains("<body") && prefix.contains("</body>"))
    }

    private static func resolveMediaURL(_ raw: String, baseURL: URL?) -> URL? {
        if let direct = URL(string: raw), direct.scheme != nil {
            return direct
        }
        if let baseURL, let relative = URL(string: raw, relativeTo: baseURL)?.absoluteURL {
            return relative
        }
        return nil
    }

    private static func parseExtInfLine(_ line: String) -> (name: String?, attributes: [String: String]) {
        // 找到属性区之外的最后一个未在引号内的逗号，逗号后为频道名
        var inQuotes = false
        var splitIndex: String.Index?
        var idx = line.startIndex
        while idx < line.endIndex {
            let ch = line[idx]
            if ch == "\"" {
                inQuotes.toggle()
            } else if ch == "," && !inQuotes {
                splitIndex = idx
            }
            idx = line.index(after: idx)
        }

        let headerPart: Substring
        let name: String?
        if let splitIndex {
            headerPart = line[..<splitIndex]
            let afterComma = line[line.index(after: splitIndex)...]
            let trimmedName = afterComma.trimmingCharacters(in: .whitespacesAndNewlines)
            name = trimmedName.isEmpty ? nil : trimmedName
        } else {
            headerPart = Substring(line)
            name = nil
        }

        // 解析 key="value" 属性对
        var attributes: [String: String] = [:]
        let headerString = String(headerPart)
        if let regex = try? NSRegularExpression(pattern: #"([A-Za-z0-9_-]+)\s*=\s*"([^"]*)""#) {
            let nsRange = NSRange(headerString.startIndex..<headerString.endIndex, in: headerString)
            for match in regex.matches(in: headerString, range: nsRange) {
                if let keyRange = Range(match.range(at: 1), in: headerString),
                   let valueRange = Range(match.range(at: 2), in: headerString) {
                    let key = headerString[keyRange].lowercased()
                    let value = String(headerString[valueRange])
                    attributes[key] = value
                }
            }
        }

        return (name, attributes)
    }
}
