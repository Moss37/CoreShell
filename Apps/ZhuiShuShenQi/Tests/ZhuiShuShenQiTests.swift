import CoreShell
import CoreShellTesting
import Foundation
import XCTest
@testable import ZhuiShuShenQi

final class ZhuiShuShenQiTests: XCTestCase {
    func testBookSourceRuleVerificationMatchesBoqugeHTML() {
        let boquge = ZSCatalogSeedService.defaultBookSources()[0]
        let sampleHTML = """
        <div class="panel-body"><ul><li class="list-group-item">
          <div class="col-xs-3"><a href="/xs/135992/index.html">夜的命名术</a></div>
          <div class="col-xs-4"><a href="/book/135992/178501916.html">为了保住大家的投资</a></div>
          <div class="col-xs-2">会说话的肘子</div>
        </li></ul></div>
        <div id="txtContent">蓝与紫的霓虹中。笔趣阁手机版阅读网址</div>
        """

        let steps = ZSSourceRuleParser.verify(rule: boquge, sampleHTML: sampleHTML)
        XCTAssertEqual(steps.count, 5)
        XCTAssertTrue(steps.allSatisfy(\.passed))
        XCTAssertEqual(steps.first(where: { $0.fieldName == "bookName" })?.matchedValue, "夜的命名术")
        XCTAssertEqual(steps.first(where: { $0.fieldName == "bookAuthor" })?.matchedValue, "会说话的肘子")
        XCTAssertEqual(steps.first(where: { $0.fieldName == "bookUrl" })?.matchedValue, "https://www.boquge.com/xs/135992/index.html")
        XCTAssertEqual(steps.first(where: { $0.fieldName == "content" })?.matchedValue, "蓝与紫的霓虹中。")
    }

    func testShelfRepositoryLocalGBKImportOfflineCacheAndCheckIn() async throws {
        let suiteName = "ZhuiShuTest-\(UUID().uuidString)"
        let kv = UserDefaultsKVStorage(suiteName: suiteName)
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(suiteName)
        let cache = ShellDiskCache(directoryName: "ZSTestCache", baseDirectory: tmpDir)
        defer {
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tmpDir)
        }

        let repo = ZSShelfRepository(kv: kv, cache: cache)

        // 1) 每日自动签到（同一天仅首次返回 true）
        let today = Date()
        XCTAssertTrue(repo.performDailyCheckInIfNeeded(date: today))
        XCTAssertFalse(repo.performDailyCheckInIfNeeded(date: today))
        XCTAssertTrue(repo.hasCheckedInToday(date: today))

        // 2) 本地 GBK TXT 导入与自动分章
        let novelText = """
        第一章 初入江湖
        少年背起长剑，踏出青石镇。

        第二章 剑气长存
        风雨欲来，山雨满楼。
        """
        let gbkData = try XCTUnwrap(ShellTextEncoding.encode(novelText, as: .gbk))
        let txtURL = tmpDir.appendingPathComponent("测试侠客行.txt")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        try gbkData.write(to: txtURL)

        let imported = try repo.importLocalTXT(fileURL: txtURL)
        XCTAssertEqual(imported.title, "测试侠客行")
        XCTAssertTrue(imported.isLocalBook)
        XCTAssertEqual(imported.chapters.count, 2)
        XCTAssertEqual(imported.chapters[0].title, "第一章 初入江湖")
        XCTAssertTrue(imported.chapters[1].content.orEmpty.contains("山雨满楼"))

        // 3) 批量离线缓存章节
        let progress = await repo.cacheChaptersOffline(for: imported)
        XCTAssertEqual(progress.completed, 2)
        XCTAssertEqual(progress.failed, 0)
        let cachedCh1 = await repo.cachedChapterContent(bookID: imported.id, chapterID: imported.chapters[0].id)
        XCTAssertTrue(cachedCh1.orEmpty.contains("青石镇"))
    }

    @MainActor
    func testTabBarAndReaderInstantiation() {
        let tabBar = ZhuiShuTabBarController()
        tabBar.loadViewIfNeeded()
        XCTAssertEqual(tabBar.viewControllers?.count, 5)

        let book = ZSCatalogSeedService.defaultBooks()[0]
        let reader = ZSReaderViewController(book: book)
        reader.loadViewIfNeeded()
        XCTAssertNotNil(reader.view)

        // 验证排行榜、主题书单、分类详情、引导页、登录页、新增书源页实例化
        let rankingVC = ZSRankingViewController()
        rankingVC.loadViewIfNeeded()
        let topicVC = ZSTopicListViewController()
        topicVC.loadViewIfNeeded()
        let addSourceVC = ZSAddSourceViewController(editingRule: nil)
        addSourceVC.loadViewIfNeeded()
        let loginVC = ZSLoginViewController(onLoggedIn: {})
        loginVC.loadViewIfNeeded()
        XCTAssertNotNil(rankingVC.view)
        XCTAssertNotNil(topicVC.view)
        XCTAssertNotNil(addSourceVC.view)
        XCTAssertNotNil(loginVC.view)
    }

    func testBookmarksAuthCommunityReviewsOnboardingAndAutoComplete() async {
        let suiteName = "ZhuiShuFullTest-\(UUID().uuidString)"
        let kv = UserDefaultsKVStorage(suiteName: suiteName)
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(suiteName)
        let cache = ShellDiskCache(directoryName: "ZSFullCache", baseDirectory: tmpDir)
        defer {
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tmpDir)
        }

        let repo = ZSShelfRepository(kv: kv, cache: cache)

        // 1) 新手引导性别偏好 + 推荐书单
        XCTAssertFalse(repo.hasCompletedOnboarding())
        repo.completeOnboarding(gender: .female)
        XCTAssertTrue(repo.hasCompletedOnboarding())
        XCTAssertEqual(repo.preferredGender(), .female)
        XCTAssertTrue(repo.isInShelf(bookID: "book-zfzf"))

        // 2) 置顶、换源与书签切换
        repo.togglePin(bookID: "book-zfzf")
        XCTAssertEqual(repo.shelfBooks().first?.id, "book-zfzf")
        let addedBM = repo.toggleBookmark(bookID: "book-zfzf", chapterIndex: 0, pageIndex: 1, chapterTitle: "第1章", excerpt: "盛家六姑娘")
        XCTAssertTrue(addedBM)
        XCTAssertTrue(repo.hasBookmark(bookID: "book-zfzf", chapterIndex: 0, pageIndex: 1))
        XCTAssertFalse(repo.toggleBookmark(bookID: "book-zfzf", chapterIndex: 0, pageIndex: 1, chapterTitle: "第1章", excerpt: "盛家六姑娘"))

        // 3) 手机号登录、修改昵称、签到加金币与登出
        let user = repo.login(mobile: "13800138000")
        XCTAssertEqual(user.nickname, "书友_8000")
        repo.updateNickname("追书大侠")
        XCTAssertEqual(repo.currentUser()?.nickname, "追书大侠")
        XCTAssertTrue(repo.performDailyCheckInIfNeeded())
        XCTAssertEqual(repo.currentUser()?.goldenCoins, 140)
        repo.logoutAccount()
        XCTAssertNil(repo.currentUser())

        // 4) 书评、社区发帖/点赞/回复/关注与通知已读
        repo.addReview(bookID: "book-gmzz", rating: 5, content: "神作必看")
        XCTAssertTrue(repo.reviews(for: "book-gmzz").contains { $0.content == "神作必看" })

        repo.publishPost(title: "测试推书帖", body: "非常好看", channel: .bookAid, tag: "书荒互助")
        let aidPosts = repo.communityPosts(channel: .bookAid)
        let newPost = aidPosts.first { $0.title == "测试推书帖" }
        XCTAssertNotNil(newPost)
        if let postID = newPost?.id {
            repo.toggleLikePost(postID: postID)
            repo.addComment(to: postID, content: "顶一下")
            let updated = repo.communityPosts(channel: .bookAid).first { $0.id == postID }
            XCTAssertEqual(updated?.likeCount, 1)
            XCTAssertEqual(updated?.comments.count, 1)
        }
        XCTAssertTrue(repo.toggleFollow(author: "青衫客"))
        XCTAssertTrue(repo.isFollowing(author: "青衫客"))

        XCTAssertGreaterThan(repo.unreadNotificationCount(), 0)
        repo.markAllNotificationsRead()
        XCTAssertEqual(repo.unreadNotificationCount(), 0)

        // 5) 联想搜索
        let suggestions = await ZSApiService.shared.autoComplete(query: "诡秘")
        XCTAssertTrue(suggestions.contains("诡秘之主"))
    }

    func testChineseConverterAudioBookSourcesJSONAndAccountFeatures() throws {
        let suiteName = "com.coreshell.zhuishu.test.extra.\(UUID().uuidString)"
        let kv = UserDefaultsKVStorage(suiteName: suiteName)
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(suiteName)
        let cache = ShellDiskCache(directoryName: "ZSExtraCache", baseDirectory: tmpDir)
        defer {
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tmpDir)
        }
        let repo = ZSShelfRepository(kv: kv, cache: cache)

        // 1) CoreShell 简繁实时互转
        let simplified = "追书神器阅读器与书源管理"
        let traditional = ShellChineseConverter.convert(simplified, to: .traditional)
        XCTAssertEqual(traditional, "追書神器閱讀器與書源管理")
        XCTAssertEqual(ShellChineseConverter.convert(traditional, to: .simplified), simplified)

        // 2) 6 种阅读器护眼主题 & 书架排序
        XCTAssertEqual(ZSReaderTheme.allCases.count, 6)
        repo.saveShelfSortOrder(.titleAsc)
        XCTAssertEqual(repo.shelfSortOrder(), .titleAsc)

        // 3) 有声书专辑预置数据
        let albums = ZSCatalogSeedService.defaultAudioAlbums()
        XCTAssertGreaterThanOrEqual(albums.count, 4)
        XCTAssertFalse(albums[0].tracks.isEmpty)

        // 4) 书源 JSON 导出与导入 + 全网书源聚合搜索
        let exportedJSON = repo.exportBookSourcesJSON()
        let importedCount = try repo.importBookSourcesJSON(exportedJSON)
        XCTAssertGreaterThanOrEqual(importedCount, 3)

        let sourceHits = repo.searchAcrossBookSources(keyword: "诡秘")
        XCTAssertFalse(sourceHits.isEmpty)

        // 5) 账户充值 / VIP / 夜间模式 / 意见反馈
        _ = repo.login(mobile: "13900139000")
        let recharged = repo.rechargeAccount(coins: 100, vouchers: 50)
        XCTAssertEqual(recharged?.goldenCoins, ZhuiShuConstants.Limits.defaultGoldenCoins + 100)
        XCTAssertEqual(recharged?.vouchers, ZhuiShuConstants.Limits.defaultVouchers + 50)
        let vip = repo.toggleVIPStatus()
        XCTAssertEqual(vip?.isVIP, true)

        repo.setDarkModeEnabled(true)
        XCTAssertTrue(repo.isDarkModeEnabled())
        repo.submitFeedback(content: "听书体验很流畅", contact: "test@example.com")
        XCTAssertEqual(repo.feedbackRecords().count, 1)
    }

    @MainActor
    func testThirdPartySDKAdaptersBootstrapPrivacyGateAndFacades() async {
        let testConfig = ShellConfig(
            appName: ZhuiShuConstants.App.name,
            environment: .dev,
            baseURL: ZhuiShuConstants.App.apiBaseURL,
            privacyConsentRequired: true
        )
        let services = ShellServices(configProvider: { testConfig })

        // 1) 第一阶段注册：8 个插件（6 大 SDK，其中微信拆分为 pay/auth/share）已挂载，但隐私门禁未放行
        ZSSDKBootstrap.registerAllAdapters(in: services)
        let expectedIDs: Set<String> = [
            "coreshell.adapter.sensors",
            "coreshell.adapter.umeng",
            "coreshell.adapter.jpush",
            "coreshell.adapter.wechat.pay",
            "coreshell.adapter.wechat.auth",
            "coreshell.adapter.wechat.share",
            "coreshell.adapter.alipay",
            "coreshell.adapter.oneclick"
        ]
        XCTAssertEqual(Set(services.registeredPluginIdentifiers), expectedIDs)
        XCTAssertFalse(services.isPrivacyAgreed)

        // 隐私同意前收到 APNs DeviceToken 先暂存，且支付与登录应被隐私门禁拦截
        services.dispatchDeviceToken(Data([0xDE, 0xAD, 0xBE, 0xEF]))
        let preConsentPay = await ShellPay.pay(
            ShellPayOrder(channel: .alipay, payload: ["orderString": "demo"]),
            in: services
        )
        if case let .failed(code, _) = preConsentPay {
            XCTAssertEqual(code, -1003)
        } else {
            XCTFail("Expected privacy gate failure before consent, got \(preConsentPay)")
        }
        do {
            _ = try await ShellAuth.authorize(via: .oneClickPhone, in: services)
            XCTFail("Expected privacyConsentRequired before consent")
        } catch let authError as ShellAuthError {
            XCTAssertEqual(authError, .privacyConsentRequired)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        // 2) 第二阶段激活：同意《隐私政策》后统一激活全部 Adapter 并补发 DeviceToken
        ZSSDKBootstrap.activateAfterPrivacyAgreed(in: services, config: testConfig)
        XCTAssertTrue(services.isPrivacyAgreed)

        // 3) 验证埋点与推送门面真实调用（神策 / 友盟 / 极光官方 SPM 已链接）
        ShellAnalytics.identify(userId: "zs-user-1001", traits: ["vip": true], in: services)
        ShellAnalytics.track("book_read_start", properties: ["book_id": "book-gmzz"], in: services)
        ShellAnalytics.trackPage("ZSReaderViewController", properties: ["chapter": 1], in: services)
        ShellPush.bindAlias("zs-user-1001", in: services)
        ShellPush.setTags(["vip", "xuanhuan"], in: services)

        // 4) 验证支付 / 授权 / 分享门面调用（binaryTarget 未置入本地 xcframework 时应优雅降级返回，不崩溃）
        let wechatPayResult = await ShellPay.pay(
            ShellPayOrder(channel: .wechat, payload: ["prepayId": "wx-demo"]),
            in: services
        )
        if case .failed = wechatPayResult {
            // 未放入 WechatOpenSDK.xcframework 或未安装微信客户端时的预期降级
        } else {
            XCTFail("Expected graceful degradation for WeChat pay in simulator without SDK binary, got \(wechatPayResult)")
        }

        let alipayResult = await ShellPay.pay(
            ShellPayOrder(channel: .alipay, payload: ["orderString": "demo"]),
            in: services
        )
        if case .failed = alipayResult {
            // 未放入 AlipaySDK.xcframework 时的预期降级
        } else {
            XCTFail("Expected graceful degradation for Alipay without SDK binary, got \(alipayResult)")
        }

        do {
            _ = try await ShellAuth.authorize(via: .oneClickPhone, in: services)
            XCTFail("Expected graceful error for OneClickAuth without JVerification binary")
        } catch let authError as ShellAuthError {
            if case .failed = authError {
                // 未放入 JVerification.xcframework 时的预期降级
            } else {
                XCTFail("Expected .failed error, got \(authError)")
            }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        let shared = await ShellShare.share(
            ShellShareContent(title: "诡秘之主", description: "强烈推荐"),
            to: .wechatSession,
            in: services
        )
        XCTAssertFalse(shared)

        // 5) 清理
        services.reset()
        XCTAssertTrue(services.registeredPluginIdentifiers.isEmpty)
    }

    /// 验收 1 + 2（书城搜索页）：输入 A 改 B 乱序返回仅显示 B；点击搜索、清空输入或切换范围后，旧联想绝不重新覆盖页面
    @MainActor
    func testSearchSuggestionsOutOfOrderSubmitClearAndScopeChangeNeverOverwrite() async {
        let suiteName = "ZSSearchGuardTest-\(UUID().uuidString)"
        let kv = UserDefaultsKVStorage(suiteName: suiteName)
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(suiteName)
        let cache = ShellDiskCache(directoryName: "ZSSearchGuardCache", baseDirectory: tmpDir)
        defer {
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tmpDir)
        }
        let repo = ZSShelfRepository(kv: kv, cache: cache)
        let dataSource = ControlledSearchDataSource()
        let vc = ZSSearchViewController(repository: repo, dataSource: dataSource, debounceDelay: 0)
        vc.loadViewIfNeeded()

        // 1) 输入 A 后迅速改为 B，B 先返回、A 晚到 -> 仅显示 B 的联想
        vc.updateSearchText("A")
        await dataSource.waitForSuggestion(key: "A:store")
        vc.updateSearchText("B")
        await dataSource.waitForSuggestion(key: "B:store")

        await dataSource.resolveSuggestion(key: "B:store", items: ["B-联想1", "B-联想2"])
        await waitUntil { vc.displayMode == .suggestions(query: "B", items: ["B-联想1", "B-联想2"]) }

        await dataSource.resolveSuggestion(key: "A:store", items: ["A-过期联想"])
        for _ in 0..<10 { await Task.yield() }
        XCTAssertEqual(vc.displayMode, .suggestions(query: "B", items: ["B-联想1", "B-联想2"]))

        // 2) 输入“凡人”启动联想，不等返回立即点“搜索”提交正式结果，旧联想晚到不得把页面改回联想模式
        vc.updateSearchText("凡人")
        await dataSource.waitForSuggestion(key: "凡人:store")

        let searchTask = vc.submitSearch(keyword: "凡人")
        await dataSource.waitForSearch(key: "凡人:store:0")
        let book = ZSCatalogSeedService.defaultBooks()[0]
        await dataSource.resolveSearch(
            key: "凡人:store:0",
            result: .success(ShellPageResult(items: [ZSSearchResultItem(book: book)], nextCursor: nil))
        )
        await searchTask?.value

        XCTAssertEqual(vc.displayMode, .results(ZSSearchQuery(keyword: "凡人", scope: .store)))
        XCTAssertEqual(vc.resultList.currentItems.count, 1)

        // 旧联想晚到
        await dataSource.resolveSuggestion(key: "凡人:store", items: ["凡人修仙传-旧联想"])
        for _ in 0..<10 { await Task.yield() }
        XCTAssertEqual(vc.displayMode, .results(ZSSearchQuery(keyword: "凡人", scope: .store)))
        XCTAssertFalse(vc.resultList.isHidden)

        // 3) 输入“剑来”启动联想，随后清空输入，旧联想晚到不得重新出现
        vc.updateSearchText("剑来")
        await dataSource.waitForSuggestion(key: "剑来:store")
        vc.updateSearchText("")
        XCTAssertEqual(vc.displayMode, .idle)

        await dataSource.resolveSuggestion(key: "剑来:store", items: ["剑来-旧联想"])
        for _ in 0..<10 { await Task.yield() }
        XCTAssertEqual(vc.displayMode, .idle)

        // 4) 输入“斗破”启动 store 范围联想，切换到 bookSources 范围后旧 store 联想晚到不得覆盖
        vc.updateSearchText("斗破")
        await dataSource.waitForSuggestion(key: "斗破:store")
        vc.selectScope(.bookSources)
        await dataSource.waitForSuggestion(key: "斗破:bookSources")

        await dataSource.resolveSuggestion(key: "斗破:bookSources", items: ["斗破-书源联想"])
        await waitUntil { vc.displayMode == .suggestions(query: "斗破", items: ["斗破-书源联想"]) }

        await dataSource.resolveSuggestion(key: "斗破:store", items: ["斗破-旧书城联想"])
        for _ in 0..<10 { await Task.yield() }
        XCTAssertEqual(vc.displayMode, .suggestions(query: "斗破", items: ["斗破-书源联想"]))
    }

    /// 验收 4（书城搜索页）：第三页加载失败时前两页可读，点击底部重试仅请求第三页一次
    @MainActor
    func testSearchResultsThirdPageFailureAndSingleRetryInViewController() async {
        let suiteName = "ZSSearchPageTest-\(UUID().uuidString)"
        let kv = UserDefaultsKVStorage(suiteName: suiteName)
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(suiteName)
        let cache = ShellDiskCache(directoryName: "ZSSearchPageCache", baseDirectory: tmpDir)
        defer {
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tmpDir)
        }
        let repo = ZSShelfRepository(kv: kv, cache: cache)
        let dataSource = ControlledSearchDataSource()
        let vc = ZSSearchViewController(repository: repo, dataSource: dataSource, debounceDelay: 0)
        vc.loadViewIfNeeded()

        let books = ZSCatalogSeedService.defaultBooks()
        let item1 = ZSSearchResultItem(book: books[0])
        let item2 = ZSSearchResultItem(book: books[min(1, books.count - 1)])
        let item3 = ZSSearchResultItem(book: books[min(2, books.count - 1)])

        // 第 1 页成功
        let p1 = vc.submitSearch(keyword: "玄幻")
        await dataSource.waitForSearch(key: "玄幻:store:0")
        await dataSource.resolveSearch(key: "玄幻:store:0", result: .success(ShellPageResult(items: [item1], nextCursor: 1)))
        await p1?.value

        // 第 2 页成功
        let p2 = vc.pagedQuery.loadMore()
        await dataSource.waitForSearch(key: "玄幻:store:1")
        await dataSource.resolveSearch(key: "玄幻:store:1", result: .success(ShellPageResult(items: [item2], nextCursor: 2)))
        await p2?.value
        XCTAssertEqual(vc.resultList.currentItems, [item1, item2])

        // 第 3 页失败
        let p3Fail = vc.pagedQuery.loadMore()
        await dataSource.waitForSearch(key: "玄幻:store:2")
        await dataSource.resolveSearch(key: "玄幻:store:2", result: .failure(SearchStubError(message: "第3页加载失败")))
        await p3Fail?.value

        XCTAssertEqual(vc.resultList.currentItems, [item1, item2])
        XCTAssertEqual(vc.resultList.footerState, .failed(message: "第3页加载失败"))
        XCTAssertTrue(vc.resultList.isStatusOverlayHidden)

        // 点击底部“重试本页”，仅请求第 3 页一次
        vc.resultList.triggerRetryLoadMore()
        await dataSource.waitForSearch(key: "玄幻:store:2")
        await dataSource.resolveSearch(key: "玄幻:store:2", result: .success(ShellPageResult(items: [item3], nextCursor: nil)))
        await waitUntil { vc.resultList.currentItems.count == 3 }

        XCTAssertEqual(vc.resultList.currentItems, [item1, item2, item3])
        XCTAssertEqual(vc.resultList.footerState, .hidden)
        XCTAssertFalse(vc.resultList.hasMore)

        let cursors = await dataSource.recordedSearchCursors()
        XCTAssertEqual(cursors, [nil, 1, 2, 2])
    }

    /// 第二批试点验收 1：成功打开一次后，推进时间超过软刷新间隔并断网重启 App，仍能显示目录并选章阅读
    @MainActor
    func testCatalogOfflineReadableAfterAppRestartAndSoftRefreshExpiry() async {
        let suiteName = "ZSCatalogOffline-\(UUID().uuidString)"
        let kv = UserDefaultsKVStorage(suiteName: suiteName)
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(suiteName)
        defer {
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tmpDir)
        }

        let clock = TestClock(initialDate: Date(timeIntervalSince1970: 1_700_000_000))
        let policy = ZSCatalogCachePolicy(
            schemaVersion: 1,
            softRefreshInterval: 600,
            hardExpirationInterval: nil
        )
        let chaptersV1 = [
            ZSChapter(id: "c1", index: 0, title: "第一章 绯红", content: "内容1"),
            ZSChapter(id: "c2", index: 1, title: "第二章 情况", content: "内容2")
        ]

        // 第一次启动：在线成功加载并持久化到磁盘
        let firstCache = ShellDiskCache(directoryName: "CatalogCache", baseDirectory: tmpDir, clock: clock)
        let firstStore = ZSCatalogStore(cache: firstCache, clock: clock, policy: policy)
        let onlineFetcher = ControlledCatalogRemoteFetcher()
        let firstController = ZSCatalogController(store: firstStore, remoteFetcher: onlineFetcher)
        let openTask = firstController.open(bookID: "book-gmzz", sourceID: "src-boquge")
        await onlineFetcher.waitForFetch(key: "book-gmzz:src-boquge")
        await onlineFetcher.resolveFetch(key: "book-gmzz:src-boquge", result: .success(chaptersV1))
        await openTask.value
        XCTAssertEqual(firstController.snapshot.chapters, chaptersV1)

        // 模拟“昨天打开过，今天断网重启 App”：
        // 1) 推进时钟超过 softRefreshInterval（1 天 > 600s），确认只触发刷新、不会因软过期丢弃离线数据
        // 2) 清空内存并新建独立 ShellDiskCache / ZSCatalogStore / ZSCatalogViewController 模拟冷启动重启
        await firstCache.clearMemory()
        clock.advance(by: 86_400)

        let restartedCache = ShellDiskCache(directoryName: "CatalogCache", baseDirectory: tmpDir, clock: clock)
        let restartedStore = ZSCatalogStore(cache: restartedCache, clock: clock, policy: policy)
        let offlineFetcher = ControlledCatalogRemoteFetcher()
        let restartedController = ZSCatalogController(store: restartedStore, remoteFetcher: offlineFetcher)
        let repo = ZSShelfRepository(kv: kv, cache: restartedCache)

        var selectedChapter: Int?
        let vc = ZSCatalogViewController(
            bookID: "book-gmzz",
            sourceID: "src-boquge",
            bookTitle: "诡秘之主",
            repository: repo,
            catalogController: restartedController
        ) { chapterIdx, _ in
            selectedChapter = chapterIdx
        }
        vc.loadViewIfNeeded()

        // 超过软刷新时间会发起后台刷新，但在此之前页面已先展示磁盘缓存目录
        await offlineFetcher.waitForFetch(key: "book-gmzz:src-boquge")
        XCTAssertEqual(vc.chapterList.currentItems, chaptersV1)
        XCTAssertTrue(vc.catalogController.snapshot.isShowingCachedData)

        // 断网刷新失败：保留目录可读 + 顶部显示刷新失败轻提示（不遮挡列表）
        await offlineFetcher.resolveFetch(
            key: "book-gmzz:src-boquge",
            result: .failure(SearchStubError(message: "当前无网络连接"))
        )
        await waitUntil { vc.chapterList.refreshErrorMessage == "当前无网络连接" }

        XCTAssertEqual(vc.chapterList.currentItems, chaptersV1)
        XCTAssertTrue(vc.chapterList.isStatusOverlayHidden)
        XCTAssertFalse(vc.chapterList.isRefreshErrorBannerHidden)

        // 断网状态下仍可直接选章阅读
        vc.handleSelectChapter(at: 1)
        XCTAssertEqual(selectedChapter, 1)
    }

    /// 第二批试点验收 2：首次打开且无缓存断网时显示可重试错误，网络恢复点击重试后成功展示并落盘
    @MainActor
    func testCatalogFirstOpenOfflineShowsRetryableErrorAndRecoversOnRetry() async {
        let suiteName = "ZSCatalogFirstOffline-\(UUID().uuidString)"
        let kv = UserDefaultsKVStorage(suiteName: suiteName)
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(suiteName)
        defer {
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tmpDir)
        }

        let clock = TestClock(initialDate: Date(timeIntervalSince1970: 1_700_000_000))
        let cache = ShellDiskCache(directoryName: "CatalogFirstFail", baseDirectory: tmpDir, clock: clock)
        let store = ZSCatalogStore(cache: cache, clock: clock)
        let fetcher = ControlledCatalogRemoteFetcher()
        let controller = ZSCatalogController(store: store, remoteFetcher: fetcher)
        let repo = ZSShelfRepository(kv: kv, cache: cache)

        let vc = ZSCatalogViewController(
            bookID: "book-new",
            sourceID: "src-main",
            bookTitle: "新书",
            repository: repo,
            catalogController: controller
        ) { _, _ in }
        vc.loadViewIfNeeded()

        await fetcher.waitForFetch(key: "book-new:src-main")
        await fetcher.resolveFetch(
            key: "book-new:src-main",
            result: .failure(SearchStubError(message: "网络不可用"))
        )
        await waitUntil { vc.chapterList.currentState == ShellListState.error(message: "网络不可用") }

        XCTAssertTrue(vc.chapterList.currentItems.isEmpty)
        XCTAssertFalse(vc.chapterList.isStatusOverlayHidden)

        // 点击重试，网络恢复后成功展示目录
        let recoveredChapters = [ZSChapter(id: "n1", index: 0, title: "第一章 启程", content: "正文")]
        vc.chapterList.triggerRetryRefresh()
        await fetcher.waitForFetch(key: "book-new:src-main")
        await fetcher.resolveFetch(key: "book-new:src-main", result: .success(recoveredChapters))
        await waitUntil { vc.chapterList.currentItems == recoveredChapters }

        XCTAssertEqual(vc.chapterList.currentItems, recoveredChapters)
        XCTAssertEqual(vc.chapterList.currentState, ShellListState.loaded)
        XCTAssertTrue(vc.chapterList.isStatusOverlayHidden)
    }

    /// 第二批试点验收 3：切换书源后，旧书源的晚到响应不得覆盖新书源目录或污染新书源缓存
    @MainActor
    func testCatalogSwitchSourceIgnoresStaleOldSourceResponse() async {
        let suiteName = "ZSCatalogSwitchSource-\(UUID().uuidString)"
        let kv = UserDefaultsKVStorage(suiteName: suiteName)
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(suiteName)
        defer {
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tmpDir)
        }

        let clock = TestClock(initialDate: Date(timeIntervalSince1970: 1_700_000_000))
        let cache = ShellDiskCache(directoryName: "CatalogSwitchSource", baseDirectory: tmpDir, clock: clock)
        let store = ZSCatalogStore(cache: cache, clock: clock)
        let fetcher = ControlledCatalogRemoteFetcher()
        let controller = ZSCatalogController(store: store, remoteFetcher: fetcher)
        let repo = ZSShelfRepository(kv: kv, cache: cache)

        let vc = ZSCatalogViewController(
            bookID: "book-gmzz",
            sourceID: "src-A",
            bookTitle: "诡秘之主",
            repository: repo,
            catalogController: controller
        ) { _, _ in }
        vc.loadViewIfNeeded()

        // 书源 A 请求发出后挂起
        await fetcher.waitForFetch(key: "book-gmzz:src-A")

        // 用户切换到书源 B
        let switchTask = vc.switchSource(to: "src-B")
        await fetcher.waitForFetch(key: "book-gmzz:src-B")

        let chaptersB = [ZSChapter(id: "b1", index: 0, title: "[书源B] 第一章", content: "B")]
        let chaptersA = [ZSChapter(id: "a1", index: 0, title: "[书源A-过期] 第一章", content: "A")]

        // 书源 B 先返回
        await fetcher.resolveFetch(key: "book-gmzz:src-B", result: .success(chaptersB))
        await switchTask?.value
        XCTAssertEqual(vc.chapterList.currentItems, chaptersB)

        // 旧书源 A 晚到返回 -> 必须被丢弃，不能覆盖书源 B 的目录
        await fetcher.resolveFetch(key: "book-gmzz:src-A", result: .success(chaptersA))
        for _ in 0..<10 { await Task.yield() }

        XCTAssertEqual(vc.catalogController.snapshot.sourceID, "src-B")
        XCTAssertEqual(vc.chapterList.currentItems, chaptersB)

        let cachedB = await store.loadCached(bookID: "book-gmzz", sourceID: "src-B")
        XCTAssertEqual(cachedB?.record.chapters, chaptersB)
    }

    /// 第一批内容组件组合验收：完整首页（轮播 → 金刚位 → 区块标题 → 默认/开关/状态标签/计数列表行）
    @MainActor
    func testHomeShowcaseCompositionDefaultAndCustomizedRows() {
        let vc = ZSHomeShowcaseViewController()
        vc.loadViewIfNeeded()

        var moreTapped = 0
        var toggledStates: [Bool] = []
        var tappedRows: [String] = []

        vc.onTapMoreRecommend = { moreTapped += 1 }
        vc.onToggleNightMode = { toggledStates.append($0) }
        vc.onTapMessageRow = { tappedRows.append($0) }

        XCTAssertEqual(vc.shortcutGrid.items.count, 4)
        vc.recommendHeader.triggerAction()
        XCTAssertEqual(moreTapped, 1)

        vc.notificationSettingRow.triggerRowTap()
        vc.expiringMessageRow.triggerRowTap()
        vc.unreadMessageRow.triggerRowTap()
        XCTAssertEqual(tappedRows, ["notification_settings", "vip_expiring", "community_unread"])

        vc.nightToggleRow.setToggleOn(false, notify: true)
        XCTAssertEqual(toggledStates, [false])
        XCTAssertEqual(tappedRows.count, 3)
        XCTAssertTrue((vc.unreadMessageRow.accessibilityLabel ?? "").contains("128条消息"))
    }

    @MainActor
    private func waitUntil(timeoutSeconds: TimeInterval = 2.0, condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while !condition() && Date() < deadline {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }
}

private actor ControlledCatalogRemoteFetcher: ZSCatalogRemoteFetcher {
    private var pending: [(key: String, continuation: CheckedContinuation<Result<[ZSChapter], Error>, Never>)] = []
    private var waiters: [String: [CheckedContinuation<Void, Never>]] = [:]

    func fetchChapters(bookID: String, sourceID: String) async throws -> [ZSChapter] {
        let key = "\(bookID):\(sourceID)"
        let result: Result<[ZSChapter], Error> = await withCheckedContinuation { continuation in
            pending.append((key: key, continuation: continuation))
            if let list = waiters.removeValue(forKey: key) {
                for waiter in list { waiter.resume() }
            }
        }
        return try result.get()
    }

    func waitForFetch(key: String) async {
        if pending.contains(where: { $0.key == key }) { return }
        await withCheckedContinuation { continuation in
            waiters[key, default: []].append(continuation)
        }
    }

    func resolveFetch(key: String, result: Result<[ZSChapter], Error>) {
        guard let idx = pending.firstIndex(where: { $0.key == key }) else {
            XCTFail("No pending catalog fetch for key \(key)")
            return
        }
        let entry = pending.remove(at: idx)
        entry.continuation.resume(returning: result)
    }
}

private struct SearchStubError: LocalizedError, Sendable {
    let message: String
    var errorDescription: String? { message }
}

private actor ControlledSearchDataSource: ZSSearchDataSource {
    private var pendingSuggestions: [(key: String, continuation: CheckedContinuation<[String], Never>)] = []
    private var suggestionWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]

    private var pendingSearches: [(key: String, continuation: CheckedContinuation<Result<ShellPageResult<ZSSearchResultItem, Int>, Error>, Never>)] = []
    private var searchWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]
    private var searchCursors: [Int?] = []

    private func scopeName(_ scope: ZSSearchScope) -> String {
        scope == .store ? "store" : "bookSources"
    }

    func autoComplete(query: String, scope: ZSSearchScope) async -> [String] {
        let key = "\(query):\(scopeName(scope))"
        return await withCheckedContinuation { continuation in
            pendingSuggestions.append((key: key, continuation: continuation))
            if let waiters = suggestionWaiters.removeValue(forKey: key) {
                for waiter in waiters { waiter.resume() }
            }
        }
    }

    func search(query: ZSSearchQuery, cursor: Int?) async throws -> ShellPageResult<ZSSearchResultItem, Int> {
        searchCursors.append(cursor)
        let key = "\(query.keyword):\(scopeName(query.scope)):\(cursor ?? 0)"
        let result: Result<ShellPageResult<ZSSearchResultItem, Int>, Error> = await withCheckedContinuation { continuation in
            pendingSearches.append((key: key, continuation: continuation))
            if let waiters = searchWaiters.removeValue(forKey: key) {
                for waiter in waiters { waiter.resume() }
            }
        }
        return try result.get()
    }

    func waitForSuggestion(key: String) async {
        if pendingSuggestions.contains(where: { $0.key == key }) { return }
        await withCheckedContinuation { continuation in
            suggestionWaiters[key, default: []].append(continuation)
        }
    }

    func resolveSuggestion(key: String, items: [String]) {
        guard let idx = pendingSuggestions.firstIndex(where: { $0.key == key }) else {
            XCTFail("No pending suggestion for key \(key)")
            return
        }
        let entry = pendingSuggestions.remove(at: idx)
        entry.continuation.resume(returning: items)
    }

    func waitForSearch(key: String) async {
        if pendingSearches.contains(where: { $0.key == key }) { return }
        await withCheckedContinuation { continuation in
            searchWaiters[key, default: []].append(continuation)
        }
    }

    func resolveSearch(key: String, result: Result<ShellPageResult<ZSSearchResultItem, Int>, Error>) {
        guard let idx = pendingSearches.firstIndex(where: { $0.key == key }) else {
            XCTFail("No pending search for key \(key)")
            return
        }
        let entry = pendingSearches.remove(at: idx)
        entry.continuation.resume(returning: result)
    }

    func recordedSearchCursors() -> [Int?] {
        searchCursors
    }
}
