import CoreShell
import Foundation

/// 追书神器 REST API 端点集合（完整对标原项目 ZSAPI，遵循 CoreShell.ShellEndpoint）
public enum ZSEndpoint: ShellEndpoint {
    case genderRecommend(gender: String)
    case shelfUpdate(bookIDs: [String])
    case hotWords
    case autoComplete(query: String)
    case searchBook(query: String, start: Int, limit: Int)
    case ranking
    case rankDetail(rankID: String)
    case categories
    case categoryBooks(gender: String, type: String, major: String, start: Int, limit: Int)
    case themeTopics(sort: String, start: Int)
    case bookDetail(bookID: String)
    case bookSources(bookID: String)
    case chapters(sourceID: String)
    case communityHot(start: Int, limit: Int)

    public var path: String {
        switch self {
        case .genderRecommend: return "/book/recommend"
        case .shelfUpdate: return "/book"
        case .hotWords: return "/book/search-hotwords"
        case .autoComplete: return "/book/auto-complete"
        case .searchBook: return "/book/fuzzy-search"
        case .ranking: return "/ranking/gender"
        case let .rankDetail(id): return "/ranking/\(id)"
        case .categories: return "/cats/lv2/statistics"
        case .categoryBooks: return "/book/by-categories"
        case .themeTopics: return "/book-list"
        case let .bookDetail(id): return "/book/\(id)"
        case .bookSources: return "/atoc"
        case let .chapters(id): return "/atoc/\(id)"
        case .communityHot: return "/post/by-block"
        }
    }

    public var method: ShellHTTPMethod { .get }

    public var query: [String: String] {
        switch self {
        case let .genderRecommend(gender):
            return ["gender": gender]
        case let .shelfUpdate(ids):
            return ["view": "updated", "id": ids.joined(separator: ",")]
        case let .autoComplete(q):
            return ["query": q]
        case let .searchBook(q, start, limit):
            return ["query": q, "start": "\(start)", "limit": "\(limit)"]
        case let .categoryBooks(gender, type, major, start, limit):
            return ["gender": gender, "type": type, "major": major, "start": "\(start)", "limit": "\(limit)"]
        case let .themeTopics(sort, start):
            return ["sort": sort, "start": "\(start)", "limit": "20"]
        case let .bookSources(bookID):
            return ["view": "summary", "book": bookID]
        case .chapters:
            return ["view": "chapters"]
        case let .communityHot(start, limit):
            return ["block": "ramble", "start": "\(start)", "limit": "\(limit)"]
        default:
            return [:]
        }
    }
}

/// 书源在线抓取与联想搜索服务（支持真实网络抓取 + 离线优雅降级）
public actor ZSApiService {
    public static let shared = ZSApiService()

    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    /// 联想搜索建议（优先本地书库即时匹配，兼容离线与弱网）
    public func autoComplete(query: String) async -> [String] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let lower = trimmed.lowercased()
        let bookMatches = ZSCatalogSeedService.defaultBooks()
            .filter { $0.title.lowercased().contains(lower) || $0.author.lowercased().contains(lower) }
            .map(\.title)
        let hotMatches = ZSCatalogSeedService.hotSearchWords
            .filter { $0.lowercased().contains(lower) }

        var merged: [String] = []
        for item in bookMatches + hotMatches where !merged.contains(item) {
            merged.append(item)
        }
        return Array(merged.prefix(ZhuiShuConstants.Limits.maxAutoCompleteCount))
    }

    /// 对指定自定义书源发起真实网络搜索并按 `ShellTextEncoding`（UTF-8/GBK）解码解析
    public func fetchHTML(from url: URL, encoding: ShellTextEncoding, timeout: TimeInterval = 8.0) async throws -> String {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.setValue(ZhuiShuConstants.App.mobileUserAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<400).contains(http.statusCode) else {
            throw ShellError.server(statusCode: ((response as? HTTPURLResponse)?.statusCode).or(-1))
        }
        guard let html = ShellTextEncoding.decode(data, preferred: encoding) else {
            throw ShellError.decoding(underlying: "无法按 \(encoding.rawValue) 解码网页")
        }
        return html
    }
}
