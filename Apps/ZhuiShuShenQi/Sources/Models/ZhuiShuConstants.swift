import CoreGraphics
import Foundation

/// 追书神器全局常量收敛中心（消除业务层分散的硬编码字符串、URL、Cell ID、图标名与阈值）
public enum ZhuiShuConstants {
    public enum App {
        public static let name = "追书神器"
        public static let apiBaseURLString = "https://api.zhuishushenqi.com"
        public static let backupBaseURLString = "https://api.boquge.com"
        public static let healthPath = "/"
        public static let nodeMainID = "zs-main"
        public static let nodeBackupID = "zs-backup"
        public static let logCategory = "ZhuiShu"
        public static let dailyCheckInTaskID = "zhuishu.daily_checkin"
        public static let debugSeedActionID = "zhuishu.seed_books"
        public static let mobileUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X)"
        public static let dateFormatDay = "yyyy-MM-dd"
        public static let posixLocaleID = "en_US_POSIX"

        public static var apiBaseURL: URL { URL(string: apiBaseURLString)! }
        public static var backupBaseURL: URL { URL(string: backupBaseURLString)! }
    }

    public enum Routes {
        public static let search = "/search"
        public static let sources = "/sources"
    }

    public enum StorageKeys {
        public static let shelfBooks = "zhuishu.shelf.books"
        public static let readerSettings = "zhuishu.reader.settings"
        public static let bookmarks = "zhuishu.reader.bookmarks"
        public static let searchHistory = "zhuishu.search.history"
        public static let readHistory = "zhuishu.read.history"
        public static let bookSources = "zhuishu.sources.list"
        public static let lastCheckInDay = "zhuishu.mine.checkin_day"
        public static let onboardingDone = "zhuishu.onboarding.completed"
        public static let genderPreference = "zhuishu.onboarding.gender"
        public static let currentUser = "zhuishu.auth.user"
        public static let bookReviews = "zhuishu.book.reviews"
        public static let communityPosts = "zhuishu.community.posts"
        public static let notifications = "zhuishu.community.notifications"
        public static let followedAuthors = "zhuishu.community.followed"
        public static let shelfSortOrder = "zhuishu.shelf.sort_order"
        public static let darkModeEnabled = "zhuishu.ui.dark_mode"
        public static let feedbackRecords = "zhuishu.mine.feedback"
        public static let chapterCachePrefix = "zs.chapter."
    }

    public enum Limits {
        public static let maxSearchHistory = 12
        public static let maxReadHistory = 30
        public static let maxAutoCompleteCount = 8
        public static let maxConcurrentDownloads = 3
        public static let initialShelfSeedCount = 3
        public static let onboardingRecommendCount = 2
        public static let checkInRewardCoins = 20
        public static let defaultGoldenCoins = 120
        public static let defaultVouchers = 50
        public static let bookmarkExcerptLength = 48
        public static let searchDebounceSeconds: TimeInterval = 0.2
        public static let minVerifyCodeLength = 4
        public static let defaultMockVerifyCode = "123456"
    }

    public enum Reader {
        public static let minFontSize: CGFloat = 14
        public static let maxFontSize: CGFloat = 28
        public static let fontStep: CGFloat = 2
        public static let defaultFontSize: CGFloat = 18
        public static let defaultLineSpacing: CGFloat = 9
        public static let defaultSpeechRate: Float = 0.5
        public static let defaultAutoTurnSeconds: Double = 6.0
        public static let minAutoTurnSeconds: Double = 2.0
        public static let minBrightness: Float = 0.05
        public static let maxBrightness: Float = 1.0
        public static let leftTapRatio: CGFloat = 0.3
        public static let rightTapRatio: CGFloat = 0.7
        public static let minPageWidth: CGFloat = 220
        public static let minPageHeight: CGFloat = 320
        public static let horizontalPadding: CGFloat = 20
        public static let verticalChromeHeight: CGFloat = 150
        public static let barAnimationDuration: TimeInterval = 0.2
        public static let shelfRowHeight: CGFloat = 76
    }

    public enum CellID {
        public static let shelfBook = "ShelfBookCell"
        public static let storeBook = "StoreBookCell"
        public static let search = "SearchCell"
        public static let catalog = "CatalogCell"
        public static let switchSource = "SwitchSourceCell"
        public static let rank = "RankCell"
        public static let rankBook = "RankBookCell"
        public static let categoryBook = "CatBookCell"
        public static let topic = "TopicCell"
        public static let topicBook = "TopicBookCell"
        public static let post = "PostCell"
        public static let notification = "NotiCell"
        public static let discover = "DiscoverCell"
        public static let mine = "MineCell"
        public static let source = "SourceCell"
        public static let audioAlbum = "AudioAlbumCell"
        public static let audioTrack = "AudioTrackCell"
        public static let speaker = "SpeakerCell"
        public static let setting = "SettingCell"
        public static let moreSetting = "MoreSettingCell"
    }

    public enum Icons {
        public static let shelf = "books.vertical"
        public static let shelfSelected = "books.vertical.fill"
        public static let store = "flame"
        public static let storeSelected = "flame.fill"
        public static let community = "bubble.left.and.bubble.right"
        public static let communitySelected = "bubble.left.and.bubble.right.fill"
        public static let discover = "safari"
        public static let discoverSelected = "safari.fill"
        public static let mine = "person"
        public static let mineSelected = "person.fill"
        public static let trophy = "trophy.fill"
        public static let topic = "rectangle.stack.fill"
        public static let book = "book.fill"
        public static let bookClosed = "book.closed.fill"
        public static let localDoc = "doc.text.fill"
        public static let category = "square.grid.2x2"
        public static let search = "magnifyingglass"
        public static let clock = "clock"
        public static let bell = "bell"
        public static let dice = "dice.fill"
        public static let globe = "globe"
        public static let pin = "pin"
        public static let info = "info.circle"
        public static let download = "arrow.down.circle"
        public static let trash = "trash"
        public static let headphones = "headphones"
        public static let speaker = "waveform"
        public static let gear = "gearshape"
        public static let moon = "moon.fill"
        public static let sort = "arrow.up.arrow.down"
        public static let safari = "safari.fill"
        public static let star = "star.fill"
    }

    public enum SourceDefaults {
        public static let webStoreURLString = "https://m.zhuishushenqi.com/"
        public static let logUploadPlaceholderURL = "https://logs.example.com/v1/upload"
        public static let booksSelector = ".panel-body ul li"
        public static let bookNameRule = "@.col-xs-3 a@0@"
        public static let bookAuthorRule = "@.col-xs-2@0@"
        public static let bookUrlRule = "@.col-xs-3 a@0@abs:href"
        public static let bookLastChapterRule = "@.col-xs-4 a@0@"
        public static let chaptersSelector = ".list-group-item li a"
        public static let contentRule = "@div#txtContent@0@"
        public static let sampleVerifyHTML = """
        <div class="panel-body"><ul><li class="list-group-item">
          <div class="col-xs-3"><a href="/xs/135992/index.html">夜的命名术</a></div>
          <div class="col-xs-4"><a href="/book/135992/1.html">第1章 倒计时归零</a></div>
          <div class="col-xs-2">会说话的肘子</div>
        </li></ul></div>
        <div id="txtContent">蓝与紫的霓虹中，浓密的钢铁苍穹下。笔趣阁手机版阅读网址</div>
        """
    }
}
