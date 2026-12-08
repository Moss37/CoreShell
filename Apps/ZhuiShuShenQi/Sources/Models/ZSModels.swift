import CoreShell
import Foundation
import UIKit

/// 阅读性别偏好（首次安装引导页与书城/榜单筛选）
public enum ZSGenderPreference: String, CaseIterable, Codable, Sendable {
    case male
    case female

    public var displayName: String {
        switch self {
        case .male: return "男生频"
        case .female: return "女生频"
        }
    }
}

/// 阅读器翻页方式（仿真 / 左右平移 / 上下连续滚动 / 无动画）
public enum ZSReaderPageStyle: String, CaseIterable, Codable, Sendable {
    case pageCurl
    case scroll
    case verticalScroll
    case none

    public var displayName: String {
        switch self {
        case .pageCurl: return "仿真翻页"
        case .scroll: return "左右平移"
        case .verticalScroll: return "上下滚动"
        case .none: return "无动画"
        }
    }
}

/// 阅读器字体选择
public enum ZSReaderFontChoice: String, CaseIterable, Codable, Sendable {
    case system
    case pingFangLight
    case songti
    case kaiti

    public var displayName: String {
        switch self {
        case .system: return "系统默认"
        case .pingFangLight: return "苹方细体"
        case .songti: return "宋体"
        case .kaiti: return "楷体"
        }
    }

    public var fontName: String? {
        switch self {
        case .system: return nil
        case .pingFangLight: return "PingFangSC-Light"
        case .songti: return "Songti SC"
        case .kaiti: return "Kaiti SC"
        }
    }
}

/// 阅读器护眼主题（复刻原版 6 种经典主题）
public enum ZSReaderTheme: String, CaseIterable, Codable, Sendable {
    case parchment
    case eyeGreen
    case pinkSoft
    case coffee
    case crispWhite
    case night

    public var displayName: String {
        switch self {
        case .parchment: return "羊皮纸"
        case .eyeGreen: return "护眼绿"
        case .pinkSoft: return "粉黛柔光"
        case .coffee: return "咖啡护眼"
        case .crispWhite: return "纯净白"
        case .night: return "夜间"
        }
    }

    public var backgroundColor: UIColor {
        switch self {
        case .parchment: return UIColor(red: 0.96, green: 0.93, blue: 0.85, alpha: 1)
        case .eyeGreen: return UIColor(red: 0.81, green: 0.91, blue: 0.82, alpha: 1)
        case .pinkSoft: return UIColor(red: 0.98, green: 0.92, blue: 0.93, alpha: 1)
        case .coffee: return UIColor(red: 0.24, green: 0.19, blue: 0.15, alpha: 1)
        case .crispWhite: return UIColor.systemBackground
        case .night: return UIColor(red: 0.11, green: 0.12, blue: 0.13, alpha: 1)
        }
    }

    public var textColor: UIColor {
        switch self {
        case .parchment: return UIColor(red: 0.22, green: 0.18, blue: 0.13, alpha: 1)
        case .eyeGreen: return UIColor(red: 0.14, green: 0.23, blue: 0.16, alpha: 1)
        case .pinkSoft: return UIColor(red: 0.28, green: 0.17, blue: 0.19, alpha: 1)
        case .coffee: return UIColor(red: 0.86, green: 0.80, blue: 0.72, alpha: 1)
        case .crispWhite: return UIColor.label
        case .night: return UIColor(red: 0.72, green: 0.74, blue: 0.76, alpha: 1)
        }
    }
}

/// 阅读器偏好设置
public struct ZSReaderSettings: Codable, Equatable, Sendable {
    public var fontSize: CGFloat
    public var lineSpacing: CGFloat
    public var pageStyle: ZSReaderPageStyle
    public var theme: ZSReaderTheme
    public var fontChoice: ZSReaderFontChoice
    public var speechRate: Float
    public var autoTurnIntervalSeconds: Double
    public var chineseScript: ShellChineseScript
    public var keepScreenAwake: Bool
    public var voiceIdentifier: String?

    public init(
        fontSize: CGFloat = ZhuiShuConstants.Reader.defaultFontSize,
        lineSpacing: CGFloat = ZhuiShuConstants.Reader.defaultLineSpacing,
        pageStyle: ZSReaderPageStyle = .pageCurl,
        theme: ZSReaderTheme = .parchment,
        fontChoice: ZSReaderFontChoice = .system,
        speechRate: Float = ZhuiShuConstants.Reader.defaultSpeechRate,
        autoTurnIntervalSeconds: Double = ZhuiShuConstants.Reader.defaultAutoTurnSeconds,
        chineseScript: ShellChineseScript = .simplified,
        keepScreenAwake: Bool = true,
        voiceIdentifier: String? = nil
    ) {
        self.fontSize = fontSize
        self.lineSpacing = lineSpacing
        self.pageStyle = pageStyle
        self.theme = theme
        self.fontChoice = fontChoice
        self.speechRate = speechRate
        self.autoTurnIntervalSeconds = autoTurnIntervalSeconds
        self.chineseScript = chineseScript
        self.keepScreenAwake = keepScreenAwake
        self.voiceIdentifier = voiceIdentifier
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.fontSize = (try? c.decode(CGFloat.self, forKey: .fontSize)).or(ZhuiShuConstants.Reader.defaultFontSize)
        self.lineSpacing = (try? c.decode(CGFloat.self, forKey: .lineSpacing)).or(ZhuiShuConstants.Reader.defaultLineSpacing)
        self.pageStyle = (try? c.decode(ZSReaderPageStyle.self, forKey: .pageStyle)).or(.pageCurl)
        self.theme = (try? c.decode(ZSReaderTheme.self, forKey: .theme)).or(.parchment)
        self.fontChoice = (try? c.decode(ZSReaderFontChoice.self, forKey: .fontChoice)).or(.system)
        self.speechRate = (try? c.decode(Float.self, forKey: .speechRate)).or(ZhuiShuConstants.Reader.defaultSpeechRate)
        self.autoTurnIntervalSeconds = (try? c.decode(Double.self, forKey: .autoTurnIntervalSeconds)).or(ZhuiShuConstants.Reader.defaultAutoTurnSeconds)
        self.chineseScript = (try? c.decode(ShellChineseScript.self, forKey: .chineseScript)).or(.simplified)
        self.keepScreenAwake = (try? c.decode(Bool.self, forKey: .keepScreenAwake)).or(true)
        self.voiceIdentifier = try? c.decodeIfPresent(String.self, forKey: .voiceIdentifier)
    }
}

/// 书签模型
public struct ZSBookmark: Codable, Hashable, Sendable {
    public let id: String
    public let bookID: String
    public let chapterIndex: Int
    public let pageIndex: Int
    public let chapterTitle: String
    public let excerpt: String
    public let createdAt: Date

    public init(
        id: String = UUID().uuidString,
        bookID: String,
        chapterIndex: Int,
        pageIndex: Int,
        chapterTitle: String,
        excerpt: String,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.bookID = bookID
        self.chapterIndex = chapterIndex
        self.pageIndex = pageIndex
        self.chapterTitle = chapterTitle
        self.excerpt = excerpt
        self.createdAt = createdAt
    }
}

/// 章节模型
public struct ZSChapter: Codable, Hashable, Sendable {
    public let id: String
    public let index: Int
    public let title: String
    public let url: String?
    public var content: String?

    public init(id: String, index: Int, title: String, url: String? = nil, content: String? = nil) {
        self.id = id
        self.index = index
        self.title = title
        self.url = url
        self.content = content
    }
}

/// 书籍模型（支持在线书城书籍、自定义书源书籍与本地 TXT 书籍）
public struct ZSBook: Codable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let author: String
    public let category: String
    public let gender: ZSGenderPreference
    public let summary: String
    public let coverHexColor: String
    public var wordCountText: String
    public var ratingScore: Double
    public var followerCount: Int
    public var isCompleted: Bool
    public var latestChapterTitle: String
    public var updatedAt: Date
    public var lastReadAt: Date
    public var currentChapterIndex: Int
    public var currentPageIndex: Int
    public var isPinned: Bool
    public var isLocalBook: Bool
    public var sourceID: String?
    public var tags: [String]
    public var chapters: [ZSChapter]

    public init(
        id: String,
        title: String,
        author: String,
        category: String,
        gender: ZSGenderPreference = .male,
        summary: String,
        coverHexColor: String = "#A70B0B",
        wordCountText: String = "260万字",
        ratingScore: Double = 9.2,
        followerCount: Int = 128000,
        isCompleted: Bool = false,
        latestChapterTitle: String,
        updatedAt: Date = Date(),
        lastReadAt: Date = Date(),
        currentChapterIndex: Int = 0,
        currentPageIndex: Int = 0,
        isPinned: Bool = false,
        isLocalBook: Bool = false,
        sourceID: String? = nil,
        tags: [String] = [],
        chapters: [ZSChapter] = []
    ) {
        self.id = id
        self.title = title
        self.author = author
        self.category = category
        self.gender = gender
        self.summary = summary
        self.coverHexColor = coverHexColor
        self.wordCountText = wordCountText
        self.ratingScore = ratingScore
        self.followerCount = followerCount
        self.isCompleted = isCompleted
        self.latestChapterTitle = latestChapterTitle
        self.updatedAt = updatedAt
        self.lastReadAt = lastReadAt
        self.currentChapterIndex = currentChapterIndex
        self.currentPageIndex = currentPageIndex
        self.isPinned = isPinned
        self.isLocalBook = isLocalBook
        self.sourceID = sourceID
        self.tags = tags.isEmpty ? [category, gender.displayName, isCompleted ? "已完结" : "连载中"] : tags
        self.chapters = chapters
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.title = try c.decode(String.self, forKey: .title)
        self.author = try c.decode(String.self, forKey: .author)
        self.category = try c.decode(String.self, forKey: .category)
        self.gender = (try? c.decode(ZSGenderPreference.self, forKey: .gender)).or(.male)
        self.summary = (try? c.decode(String.self, forKey: .summary)).orEmpty
        self.coverHexColor = (try? c.decode(String.self, forKey: .coverHexColor)).or("#A70B0B")
        self.wordCountText = (try? c.decode(String.self, forKey: .wordCountText)).or("260万字")
        self.ratingScore = (try? c.decode(Double.self, forKey: .ratingScore)).or(9.0)
        self.followerCount = (try? c.decode(Int.self, forKey: .followerCount)).orZero
        self.isCompleted = (try? c.decode(Bool.self, forKey: .isCompleted)).orFalse
        self.latestChapterTitle = (try? c.decode(String.self, forKey: .latestChapterTitle)).orEmpty
        self.updatedAt = (try? c.decode(Date.self, forKey: .updatedAt)).or(Date())
        self.lastReadAt = (try? c.decode(Date.self, forKey: .lastReadAt)).or(Date())
        self.currentChapterIndex = (try? c.decode(Int.self, forKey: .currentChapterIndex)).orZero
        self.currentPageIndex = (try? c.decode(Int.self, forKey: .currentPageIndex)).orZero
        self.isPinned = (try? c.decode(Bool.self, forKey: .isPinned)).orFalse
        self.isLocalBook = (try? c.decode(Bool.self, forKey: .isLocalBook)).orFalse
        self.sourceID = try? c.decodeIfPresent(String.self, forKey: .sourceID)
        let decodedTags = (try? c.decode([String].self, forKey: .tags)).or([])
        self.tags = decodedTags.isEmpty ? [self.category, self.gender.displayName, self.isCompleted ? "已完结" : "连载中"] : decodedTags
        self.chapters = (try? c.decode([ZSChapter].self, forKey: .chapters)).or([])
    }
}

/// 自定义书源解析规则（完全兼容原项目 addSource.md 规则字段）
public struct ZSBookSourceRule: Codable, Hashable, Sendable {
    public let id: String
    public var name: String
    public var host: String
    public var searchUrl: String
    public var searchEncoding: ShellTextEncoding
    public var booksSelector: String
    public var bookNameRule: String
    public var bookAuthorRule: String
    public var bookUrlRule: String
    public var bookLastChapterRule: String
    public var chaptersSelector: String
    public var contentRule: String
    public var contentReplace: String
    public var contentRemove: String
    public var isEnabled: Bool

    public init(
        id: String = UUID().uuidString,
        name: String,
        host: String,
        searchUrl: String,
        searchEncoding: ShellTextEncoding = .utf8,
        booksSelector: String,
        bookNameRule: String,
        bookAuthorRule: String,
        bookUrlRule: String,
        bookLastChapterRule: String,
        chaptersSelector: String,
        contentRule: String,
        contentReplace: String = "",
        contentRemove: String = "",
        isEnabled: Bool = true
    ) {
        self.id = id
        self.name = name
        self.host = host
        self.searchUrl = searchUrl
        self.searchEncoding = searchEncoding
        self.booksSelector = booksSelector
        self.bookNameRule = bookNameRule
        self.bookAuthorRule = bookAuthorRule
        self.bookUrlRule = bookUrlRule
        self.bookLastChapterRule = bookLastChapterRule
        self.chaptersSelector = chaptersSelector
        self.contentRule = contentRule
        self.contentReplace = contentReplace
        self.contentRemove = contentRemove
        self.isEnabled = isEnabled
    }
}

/// 排行榜条目
public struct ZSRankingCategory: Hashable, Sendable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let gender: ZSGenderPreference
    public let bookIDs: [String]
}

/// 主题书单模型
public struct ZSThemeTopic: Hashable, Sendable {
    public let id: String
    public let title: String
    public let curator: String
    public let description: String
    public let collectorCount: Int
    public let tag: String
    public let bookIDs: [String]
}

/// 书籍评论
public struct ZSBookReview: Codable, Hashable, Sendable {
    public let id: String
    public let bookID: String
    public let author: String
    public let rating: Int
    public let content: String
    public var likeCount: Int
    public let createdAt: Date

    public init(
        id: String = UUID().uuidString,
        bookID: String,
        author: String,
        rating: Int = 5,
        content: String,
        likeCount: Int = 0,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.bookID = bookID
        self.author = author
        self.rating = max(1, min(5, rating))
        self.content = content
        self.likeCount = likeCount
        self.createdAt = createdAt
    }
}

/// 社区频道分类
public enum ZSCommunityChannel: String, CaseIterable, Codable, Sendable {
    case discussion
    case review
    case bookAid
    case following

    public var title: String {
        switch self {
        case .discussion: return "综合讨论"
        case .review: return "书评区"
        case .bookAid: return "书荒互助"
        case .following: return "关注动态"
        }
    }
}

/// 社区帖子评论
public struct ZSPostComment: Codable, Hashable, Sendable {
    public let id: String
    public let author: String
    public let content: String
    public let createdAt: Date

    public init(id: String = UUID().uuidString, author: String, content: String, createdAt: Date = Date()) {
        self.id = id
        self.author = author
        self.content = content
        self.createdAt = createdAt
    }
}

/// 社区帖子模型
public struct ZSCommunityPost: Codable, Hashable, Sendable {
    public let id: String
    public let author: String
    public let title: String
    public let body: String
    public let channel: ZSCommunityChannel
    public let tag: String
    public var likeCount: Int
    public var isLiked: Bool
    public var comments: [ZSPostComment]
    public let createdAt: Date

    public init(
        id: String = UUID().uuidString,
        author: String,
        title: String,
        body: String,
        channel: ZSCommunityChannel = .discussion,
        tag: String,
        likeCount: Int = 0,
        isLiked: Bool = false,
        comments: [ZSPostComment] = [],
        createdAt: Date = Date()
    ) {
        self.id = id
        self.author = author
        self.title = title
        self.body = body
        self.channel = channel
        self.tag = tag
        self.likeCount = likeCount
        self.isLiked = isLiked
        self.comments = comments
        self.createdAt = createdAt
    }
}

/// 系统与互动通知
public struct ZSNotificationItem: Codable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let detail: String
    public let isImportant: Bool
    public var isRead: Bool
    public let createdAt: Date

    public init(
        id: String = UUID().uuidString,
        title: String,
        detail: String,
        isImportant: Bool,
        isRead: Bool = false,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.detail = detail
        self.isImportant = isImportant
        self.isRead = isRead
        self.createdAt = createdAt
    }
}

/// 用户账号模型（支持手机验证码登录、金币/追书券、VIP与修改昵称）
public struct ZSUserAccount: Codable, Equatable, Sendable {
    public let userID: String
    public let mobile: String
    public var nickname: String
    public var goldenCoins: Int
    public var vouchers: Int
    public var isVIP: Bool
    public var consecutiveCheckInDays: Int
    public var totalReadingMinutes: Int

    public init(
        userID: String = UUID().uuidString,
        mobile: String,
        nickname: String,
        goldenCoins: Int = ZhuiShuConstants.Limits.defaultGoldenCoins,
        vouchers: Int = ZhuiShuConstants.Limits.defaultVouchers,
        isVIP: Bool = false,
        consecutiveCheckInDays: Int = 1,
        totalReadingMinutes: Int = 0
    ) {
        self.userID = userID
        self.mobile = mobile
        self.nickname = nickname
        self.goldenCoins = goldenCoins
        self.vouchers = vouchers
        self.isVIP = isVIP
        self.consecutiveCheckInDays = consecutiveCheckInDays
        self.totalReadingMinutes = totalReadingMinutes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.userID = (try? c.decode(String.self, forKey: .userID)).or(UUID().uuidString)
        self.mobile = (try? c.decode(String.self, forKey: .mobile)).orEmpty
        self.nickname = (try? c.decode(String.self, forKey: .nickname)).or("追书书友")
        self.goldenCoins = (try? c.decode(Int.self, forKey: .goldenCoins)).or(ZhuiShuConstants.Limits.defaultGoldenCoins)
        self.vouchers = (try? c.decode(Int.self, forKey: .vouchers)).or(ZhuiShuConstants.Limits.defaultVouchers)
        self.isVIP = (try? c.decode(Bool.self, forKey: .isVIP)).orFalse
        self.consecutiveCheckInDays = (try? c.decode(Int.self, forKey: .consecutiveCheckInDays)).or(1)
        self.totalReadingMinutes = (try? c.decode(Int.self, forKey: .totalReadingMinutes)).orZero
    }
}

/// 书架排序方式
public enum ZSShelfSortOrder: String, CaseIterable, Codable, Sendable {
    case recentRead
    case titleAsc
    case chaptersDesc

    public var displayName: String {
        switch self {
        case .recentRead: return "最近阅读"
        case .titleAsc: return "按书名排序"
        case .chaptersDesc: return "按章节数"
        }
    }
}

/// 有声书单集模型
public struct ZSAudioTrack: Codable, Hashable, Sendable {
    public let id: String
    public let index: Int
    public let title: String
    public let durationText: String
    public let scriptText: String

    public init(id: String, index: Int, title: String, durationText: String, scriptText: String) {
        self.id = id
        self.index = index
        self.title = title
        self.durationText = durationText
        self.scriptText = scriptText
    }
}

/// 有声书专辑模型（复刻原版听书专区）
public struct ZSAudioAlbum: Codable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let narrator: String
    public let category: String
    public let playCountText: String
    public let coverHexColor: String
    public let intro: String
    public let tracks: [ZSAudioTrack]

    public init(
        id: String,
        title: String,
        narrator: String,
        category: String,
        playCountText: String,
        coverHexColor: String,
        intro: String,
        tracks: [ZSAudioTrack]
    ) {
        self.id = id
        self.title = title
        self.narrator = narrator
        self.category = category
        self.playCountText = playCountText
        self.coverHexColor = coverHexColor
        self.intro = intro
        self.tracks = tracks
    }
}

/// 意见反馈记录
public struct ZSFeedbackRecord: Codable, Hashable, Sendable {
    public let id: String
    public let content: String
    public let contact: String
    public let createdAt: Date

    public init(id: String = UUID().uuidString, content: String, contact: String, createdAt: Date = Date()) {
        self.id = id
        self.content = content
        self.contact = contact
        self.createdAt = createdAt
    }
}

/// 阅读历史记录
public struct ZSReadHistoryItem: Codable, Hashable, Sendable {
    public let bookID: String
    public let bookTitle: String
    public let chapterTitle: String
    public let readAt: Date

    public init(bookID: String, bookTitle: String, chapterTitle: String, readAt: Date = Date()) {
        self.bookID = bookID
        self.bookTitle = bookTitle
        self.chapterTitle = chapterTitle
        self.readAt = readAt
    }
}

/// 应用主题常量（复刻原版追书红 #A70B0B）
public enum ZhuiShuPalette {
    public static let brandRed = UIColor(red: 0.655, green: 0.043, blue: 0.043, alpha: 1.0)
    public static let tabInactive = UIColor(red: 0.478, green: 0.478, blue: 0.478, alpha: 1.0)

    public static func color(fromHex hex: String) -> UIColor {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        guard cleaned.count == 6, let rgb = UInt64(cleaned, radix: 16) else {
            return brandRed
        }
        let r = CGFloat((rgb & 0xFF0000) >> 16) / 255.0
        let g = CGFloat((rgb & 0x00FF00) >> 8) / 255.0
        let b = CGFloat(rgb & 0x0000FF) / 255.0
        return UIColor(red: r, green: g, blue: b, alpha: 1.0)
    }
}
