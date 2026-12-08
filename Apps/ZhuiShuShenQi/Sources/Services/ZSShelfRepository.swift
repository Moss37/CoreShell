import CoreShell
import Foundation

/// 追书神器全量本地持久化与业务状态仓库（基于 CoreShell KV + DiskCache + BatchDownloader）
public final class ZSShelfRepository: @unchecked Sendable {
    public static let shared = ZSShelfRepository()

    private let kv: any ShellKVStorage
    private let cache: ShellDiskCache
    private let downloader: ShellBatchDownloader

    private typealias Keys = ZhuiShuConstants.StorageKeys

    public init(
        kv: any ShellKVStorage = Shell.kvStorage,
        cache: ShellDiskCache = Shell.cache,
        downloader: ShellBatchDownloader = ShellBatchDownloader(maxConcurrentTasks: ZhuiShuConstants.Limits.maxConcurrentDownloads)
    ) {
        self.kv = kv
        self.cache = cache
        self.downloader = downloader
    }

    // MARK: - 首次安装引导与性别偏好

    public func hasCompletedOnboarding() -> Bool {
        kv.get(Bool.self, forKey: Keys.onboardingDone).orFalse
    }

    public func completeOnboarding(gender: ZSGenderPreference) {
        kv.set(true, forKey: Keys.onboardingDone)
        kv.set(gender, forKey: Keys.genderPreference)
        let recommended = ZSCatalogSeedService.defaultBooks().filter { $0.gender == gender }
        for book in recommended.prefix(ZhuiShuConstants.Limits.onboardingRecommendCount) where !isInShelf(bookID: book.id) {
            addToShelf(book)
        }
    }

    public func preferredGender() -> ZSGenderPreference {
        kv.get(ZSGenderPreference.self, forKey: Keys.genderPreference).or(.male)
    }

    // MARK: - 书架管理（置顶 + 排序 + 批量操作）

    public func shelfSortOrder() -> ZSShelfSortOrder {
        kv.get(ZSShelfSortOrder.self, forKey: Keys.shelfSortOrder).or(.recentRead)
    }

    public func saveShelfSortOrder(_ order: ZSShelfSortOrder) {
        kv.set(order, forKey: Keys.shelfSortOrder)
    }

    public func shelfBooks() -> [ZSBook] {
        let sortOrder = shelfSortOrder()
        if let saved = kv.get([ZSBook].self, forKey: Keys.shelfBooks) {
            return saved.sorted { lhs, rhs in
                if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
                switch sortOrder {
                case .recentRead:
                    return lhs.lastReadAt > rhs.lastReadAt
                case .titleAsc:
                    return lhs.title.localizedCompare(rhs.title) == .orderedAscending
                case .chaptersDesc:
                    return lhs.chapters.count > rhs.chapters.count
                }
            }
        }
        let initial = Array(ZSCatalogSeedService.defaultBooks().prefix(ZhuiShuConstants.Limits.initialShelfSeedCount))
        saveShelfBooks(initial)
        return initial
    }

    public func addToShelf(_ book: ZSBook) {
        var books = shelfBooks()
        var updated = book
        updated.lastReadAt = Date()
        books.removeAll { $0.id == book.id }
        books.insert(updated, at: 0)
        saveShelfBooks(books)
    }

    public func removeFromShelf(bookID: String) {
        var books = shelfBooks()
        books.removeAll { $0.id == bookID }
        saveShelfBooks(books)
    }

    public func removeMultipleFromShelf(bookIDs: Set<String>) {
        var books = shelfBooks()
        books.removeAll { bookIDs.contains($0.id) }
        saveShelfBooks(books)
    }

    public func togglePin(bookID: String) {
        var books = shelfBooks()
        if let idx = books.firstIndex(where: { $0.id == bookID }) {
            books[idx].isPinned.toggle()
            saveShelfBooks(books)
        }
    }

    public func switchBookSource(bookID: String, to source: ZSBookSourceRule) {
        var books = shelfBooks()
        if let idx = books.firstIndex(where: { $0.id == bookID }) {
            books[idx].sourceID = source.id
            books[idx].latestChapterTitle = "[\(source.name)] \(books[idx].latestChapterTitle)"
            saveShelfBooks(books)
        }
    }

    public func isInShelf(bookID: String) -> Bool {
        shelfBooks().contains { $0.id == bookID }
    }

    public func updateReadingProgress(bookID: String, chapterIndex: Int, pageIndex: Int, chapterTitle: String) {
        var books = shelfBooks()
        if let idx = books.firstIndex(where: { $0.id == bookID }) {
            books[idx].currentChapterIndex = chapterIndex
            books[idx].currentPageIndex = pageIndex
            books[idx].lastReadAt = Date()
            let bookTitle = books[idx].title
            saveShelfBooks(books)
            appendReadHistory(ZSReadHistoryItem(bookID: bookID, bookTitle: bookTitle, chapterTitle: chapterTitle))
        }
    }

    /// 导入本地 TXT 文件（自动识别 UTF-8 / GBK 编码并自动分章）
    public func importLocalTXT(fileURL: URL) throws -> ZSBook {
        let accessed = fileURL.startAccessingSecurityScopedResource()
        defer {
            if accessed { fileURL.stopAccessingSecurityScopedResource() }
        }
        let data = try Data(contentsOf: fileURL)
        guard let decoded = ShellTextEncoding.decode(data, preferred: .auto), !decoded.isEmpty else {
            throw ShellError.unknown("无法识别文本文件编码或文件为空")
        }

        let bookID = "local-\(UUID().uuidString.prefix(8))"
        let title = fileURL.deletingPathExtension().lastPathComponent
        let chapters = ZSSourceRuleParser.splitLocalTXTChapters(fullText: decoded, bookID: bookID)
        let latestTitle = (chapters.last?.title).or("全文")

        let book = ZSBook(
            id: bookID,
            title: title.isEmpty ? "本地文档" : title,
            author: "本地导入",
            category: "本地TXT",
            summary: "从本地导入的 TXT 书籍，共识别 \(chapters.count) 章。",
            coverHexColor: "#3D5A80",
            wordCountText: "\(decoded.count)字",
            latestChapterTitle: latestTitle,
            isLocalBook: true,
            chapters: chapters
        )
        addToShelf(book)
        return book
    }

    // MARK: - 书签管理

    public func bookmarks(for bookID: String) -> [ZSBookmark] {
        allBookmarks().filter { $0.bookID == bookID }.sorted { $0.createdAt > $1.createdAt }
    }

    public func allBookmarks() -> [ZSBookmark] {
        kv.get([ZSBookmark].self, forKey: Keys.bookmarks).or([])
    }

    @discardableResult
    public func toggleBookmark(bookID: String, chapterIndex: Int, pageIndex: Int, chapterTitle: String, excerpt: String) -> Bool {
        var list = allBookmarks()
        if let existingIdx = list.firstIndex(where: { $0.bookID == bookID && $0.chapterIndex == chapterIndex && $0.pageIndex == pageIndex }) {
            list.remove(at: existingIdx)
            kv.set(list, forKey: Keys.bookmarks)
            return false
        }
        let bookmark = ZSBookmark(
            bookID: bookID,
            chapterIndex: chapterIndex,
            pageIndex: pageIndex,
            chapterTitle: chapterTitle,
            excerpt: String(excerpt.prefix(ZhuiShuConstants.Limits.bookmarkExcerptLength))
        )
        list.insert(bookmark, at: 0)
        kv.set(list, forKey: Keys.bookmarks)
        return true
    }

    public func hasBookmark(bookID: String, chapterIndex: Int, pageIndex: Int) -> Bool {
        allBookmarks().contains { $0.bookID == bookID && $0.chapterIndex == chapterIndex && $0.pageIndex == pageIndex }
    }

    // MARK: - 章节离线批量缓存

    public func cacheChaptersOffline(
        for book: ZSBook,
        onProgress: (@Sendable (ShellBatchProgress) -> Void)? = nil
    ) async -> ShellBatchProgress {
        let diskCache = self.cache
        return await downloader.run(items: book.chapters, onProgress: onProgress) { chapter in
            let text = chapter.content.or("（空章节）")
            await diskCache.set(Data(text.utf8), forKey: "\(Keys.chapterCachePrefix)\(book.id).\(chapter.id)")
        }
    }

    public func cachedChapterContent(bookID: String, chapterID: String) async -> String? {
        guard let data = await cache.data(forKey: "\(Keys.chapterCachePrefix)\(bookID).\(chapterID)") else { return nil }
        return String(data: data, encoding: .utf8)
    }

    // MARK: - 账号登录 / 昵称 / 金币 / 签到

    public func currentUser() -> ZSUserAccount? {
        kv.get(ZSUserAccount.self, forKey: Keys.currentUser)
    }

    @discardableResult
    public func login(mobile: String) -> ZSUserAccount {
        let suffix = String(mobile.suffix(4))
        let user = ZSUserAccount(mobile: mobile, nickname: "书友_\(suffix)")
        kv.set(user, forKey: Keys.currentUser)
        return user
    }

    public func updateNickname(_ nickname: String) {
        guard var user = currentUser() else { return }
        user.nickname = nickname
        kv.set(user, forKey: Keys.currentUser)
    }

    public func logoutAccount() {
        kv.remove(forKey: Keys.currentUser)
    }

    @discardableResult
    public func performDailyCheckInIfNeeded(date: Date = Date()) -> Bool {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: ZhuiShuConstants.App.posixLocaleID)
        fmt.dateFormat = ZhuiShuConstants.App.dateFormatDay
        let today = fmt.string(from: date)
        if kv.get(String.self, forKey: Keys.lastCheckInDay) == today {
            return false
        }
        kv.set(today, forKey: Keys.lastCheckInDay)
        if var user = currentUser() {
            user.goldenCoins += ZhuiShuConstants.Limits.checkInRewardCoins
            user.consecutiveCheckInDays += 1
            kv.set(user, forKey: Keys.currentUser)
        }
        return true
    }

    public func hasCheckedInToday(date: Date = Date()) -> Bool {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: ZhuiShuConstants.App.posixLocaleID)
        fmt.dateFormat = ZhuiShuConstants.App.dateFormatDay
        return kv.get(String.self, forKey: Keys.lastCheckInDay) == fmt.string(from: date)
    }

    // MARK: - 书评、社区帖子、评论、关注与通知

    public func reviews(for bookID: String) -> [ZSBookReview] {
        let all = kv.get([ZSBookReview].self, forKey: Keys.bookReviews).or(ZSCatalogSeedService.defaultReviews())
        return all.filter { $0.bookID == bookID }.sorted { $0.createdAt > $1.createdAt }
    }

    public func addReview(bookID: String, rating: Int, content: String) {
        var all = kv.get([ZSBookReview].self, forKey: Keys.bookReviews).or(ZSCatalogSeedService.defaultReviews())
        let author = (currentUser()?.nickname).or("匿名书友")
        all.insert(ZSBookReview(bookID: bookID, author: author, rating: rating, content: content), at: 0)
        kv.set(all, forKey: Keys.bookReviews)
    }

    public func communityPosts(channel: ZSCommunityChannel? = nil) -> [ZSCommunityPost] {
        let all = kv.get([ZSCommunityPost].self, forKey: Keys.communityPosts).or(ZSCatalogSeedService.defaultCommunityPosts())
        guard let channel else { return all }
        return all.filter { $0.channel == channel }
    }

    public func publishPost(title: String, body: String, channel: ZSCommunityChannel, tag: String) {
        var all = communityPosts()
        let author = (currentUser()?.nickname).or("追书书友")
        let post = ZSCommunityPost(author: author, title: title, body: body, channel: channel, tag: tag)
        all.insert(post, at: 0)
        kv.set(all, forKey: Keys.communityPosts)
    }

    public func toggleLikePost(postID: String) {
        var all = communityPosts()
        if let idx = all.firstIndex(where: { $0.id == postID }) {
            all[idx].isLiked.toggle()
            all[idx].likeCount += all[idx].isLiked ? 1 : -1
            kv.set(all, forKey: Keys.communityPosts)
        }
    }

    public func addComment(to postID: String, content: String) {
        var all = communityPosts()
        if let idx = all.firstIndex(where: { $0.id == postID }) {
            let author = (currentUser()?.nickname).or("追书书友")
            all[idx].comments.append(ZSPostComment(author: author, content: content))
            kv.set(all, forKey: Keys.communityPosts)
        }
    }

    public func isFollowing(author: String) -> Bool {
        let set = kv.get([String].self, forKey: Keys.followedAuthors).or([])
        return set.contains(author)
    }

    @discardableResult
    public func toggleFollow(author: String) -> Bool {
        var list = kv.get([String].self, forKey: Keys.followedAuthors).or([])
        if let idx = list.firstIndex(of: author) {
            list.remove(at: idx)
            kv.set(list, forKey: Keys.followedAuthors)
            return false
        }
        list.append(author)
        kv.set(list, forKey: Keys.followedAuthors)
        return true
    }

    public func notifications() -> [ZSNotificationItem] {
        kv.get([ZSNotificationItem].self, forKey: Keys.notifications).or(ZSCatalogSeedService.defaultNotifications())
    }

    public func unreadNotificationCount() -> Int {
        notifications().filter { !$0.isRead }.count
    }

    public func markAllNotificationsRead() {
        var list = notifications()
        for idx in list.indices {
            list[idx].isRead = true
        }
        kv.set(list, forKey: Keys.notifications)
    }

    // MARK: - 阅读器设置、搜索历史、阅读记录与书源

    public func readerSettings() -> ZSReaderSettings {
        kv.get(ZSReaderSettings.self, forKey: Keys.readerSettings).or(ZSReaderSettings())
    }

    public func saveReaderSettings(_ settings: ZSReaderSettings) {
        kv.set(settings, forKey: Keys.readerSettings)
    }

    public func searchHistory() -> [String] {
        kv.get([String].self, forKey: Keys.searchHistory).or([])
    }

    public func recordSearchKeyword(_ keyword: String) {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var history = searchHistory()
        history.removeAll { $0 == trimmed }
        history.insert(trimmed, at: 0)
        if history.count > ZhuiShuConstants.Limits.maxSearchHistory {
            history = Array(history.prefix(ZhuiShuConstants.Limits.maxSearchHistory))
        }
        kv.set(history, forKey: Keys.searchHistory)
    }

    public func clearSearchHistory() {
        kv.set([String](), forKey: Keys.searchHistory)
    }

    public func readHistory() -> [ZSReadHistoryItem] {
        kv.get([ZSReadHistoryItem].self, forKey: Keys.readHistory).or([])
    }

    private func appendReadHistory(_ item: ZSReadHistoryItem) {
        var list = readHistory()
        list.removeAll { $0.bookID == item.bookID }
        list.insert(item, at: 0)
        if list.count > ZhuiShuConstants.Limits.maxReadHistory {
            list = Array(list.prefix(ZhuiShuConstants.Limits.maxReadHistory))
        }
        kv.set(list, forKey: Keys.readHistory)
    }

    public func bookSources() -> [ZSBookSourceRule] {
        if let saved = kv.get([ZSBookSourceRule].self, forKey: Keys.bookSources), !saved.isEmpty {
            return saved
        }
        let seeds = ZSCatalogSeedService.defaultBookSources()
        kv.set(seeds, forKey: Keys.bookSources)
        return seeds
    }

    public func saveBookSource(_ rule: ZSBookSourceRule) {
        var list = bookSources()
        list.removeAll { $0.id == rule.id }
        list.insert(rule, at: 0)
        kv.set(list, forKey: Keys.bookSources)
    }

    public func removeBookSource(id: String) {
        var list = bookSources()
        list.removeAll { $0.id == id }
        kv.set(list, forKey: Keys.bookSources)
    }

    /// 导出全部自定义书源为格式化 JSON 字符串
    public func exportBookSourcesJSON() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(bookSources()),
              let text = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return text
    }

    /// 从 JSON 字符串批量导入书源并按 ID 合并去重，返回新增/更新数量
    public func importBookSourcesJSON(_ jsonText: String) throws -> Int {
        guard let data = jsonText.data(using: .utf8) else {
            throw NSError(domain: "ZhuiShu.SourceImport", code: -1, userInfo: [NSLocalizedDescriptionKey: "无效的 UTF-8 文本"])
        }
        let imported = try JSONDecoder().decode([ZSBookSourceRule].self, from: data)
        var current = bookSources()
        for rule in imported {
            current.removeAll { $0.id == rule.id }
            current.insert(rule, at: 0)
        }
        kv.set(current, forKey: Keys.bookSources)
        return imported.count
    }

    /// 全网书源聚合搜索（按已启用书源生成带来源标记的搜索结果）
    public func searchAcrossBookSources(keyword: String) -> [(source: ZSBookSourceRule, book: ZSBook)] {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let enabledSources = bookSources().filter(\.isEnabled)
        let catalogMatches = ZSCatalogSeedService.defaultBooks().filter {
            $0.title.localizedCaseInsensitiveContains(trimmed)
                || $0.author.localizedCaseInsensitiveContains(trimmed)
                || $0.category.localizedCaseInsensitiveContains(trimmed)
                || $0.tags.contains(where: { $0.localizedCaseInsensitiveContains(trimmed) })
        }
        var results: [(source: ZSBookSourceRule, book: ZSBook)] = []
        for source in enabledSources {
            if !catalogMatches.isEmpty {
                for match in catalogMatches {
                    var copy = match
                    copy.sourceID = source.id
                    results.append((source, copy))
                }
            } else {
                let syntheticID = "src-\(source.id)-\(trimmed.hashValue)"
                let synthetic = ZSBook(
                    id: syntheticID,
                    title: trimmed,
                    author: "全网书源收录",
                    category: "书源聚合",
                    gender: preferredGender(),
                    summary: "由书源「\(source.name)」实时检索匹配，支持直接加入书架阅读与换源。",
                    coverHexColor: "#34495E",
                    latestChapterTitle: "第1章 \(trimmed)初遇",
                    sourceID: source.id,
                    tags: [source.name, "全网书源"],
                    chapters: [
                        ZSChapter(id: "\(syntheticID)-0", index: 0, title: "第1章 \(trimmed)初遇", content: "　　正在通过书源「\(source.name)」为您加载《\(trimmed)》正文内容。您可以在阅读器内随时切换其他书源或开启离线缓存。")
                    ]
                )
                results.append((source, synthetic))
            }
        }
        return results
    }

    // MARK: - 账户充值 / VIP / 夜间模式 / 意见反馈

    public func rechargeAccount(coins: Int, vouchers: Int) -> ZSUserAccount? {
        guard var user = currentUser() else { return nil }
        user.goldenCoins += max(0, coins)
        user.vouchers += max(0, vouchers)
        kv.set(user, forKey: Keys.currentUser)
        return user
    }

    public func toggleVIPStatus() -> ZSUserAccount? {
        guard var user = currentUser() else { return nil }
        user.isVIP.toggle()
        kv.set(user, forKey: Keys.currentUser)
        return user
    }

    public func isDarkModeEnabled() -> Bool {
        kv.get(Bool.self, forKey: Keys.darkModeEnabled).orFalse
    }

    public func setDarkModeEnabled(_ enabled: Bool) {
        kv.set(enabled, forKey: Keys.darkModeEnabled)
    }

    public func feedbackRecords() -> [ZSFeedbackRecord] {
        kv.get([ZSFeedbackRecord].self, forKey: Keys.feedbackRecords).or([])
    }

    public func submitFeedback(content: String, contact: String) {
        var list = feedbackRecords()
        list.insert(ZSFeedbackRecord(content: content, contact: contact), at: 0)
        kv.set(list, forKey: Keys.feedbackRecords)
    }

    public func clearReadHistory() {
        kv.set([ZSReadHistoryItem](), forKey: Keys.readHistory)
    }

    private func saveShelfBooks(_ books: [ZSBook]) {
        kv.set(books, forKey: Keys.shelfBooks)
    }
}
