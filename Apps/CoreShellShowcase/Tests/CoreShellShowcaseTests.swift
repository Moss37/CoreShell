import CoreShell
import CoreShellConsumerKit
@testable import CoreShellShowcase
import UserNotifications
import XCTest

final class CoreShellShowcaseTests: XCTestCase {

    @MainActor
    func testAllFiveShowcaseTabsInstantiateAndCoreFlowsWork() async {
        // 1) 主 TabBar 5 个 Tab 完整装配
        let tabBar = ShowcaseTabBarController()
        tabBar.loadViewIfNeeded()
        XCTAssertEqual(tabBar.viewControllers?.count, 5)

        // 2) Tab 1：首页组件（轮播、金刚位、区块标题、默认/开关/消息/勾选列表行）
        let homeVC = ShowcaseHomeViewController()
        homeVC.loadViewIfNeeded()
        XCTAssertEqual(homeVC.shortcutGrid.items.count, 4)
        XCTAssertTrue((homeVC.unreadMessageRow.accessibilityLabel ?? "").contains("128条消息"))

        // 3) Tab 2：分页查询与列表绑定
        let pagedVC = ShowcasePagedListViewController()
        pagedVC.loadViewIfNeeded()
        let deadline = Date().addingTimeInterval(2.0)
        while pagedVC.collectionList.currentItems.isEmpty && Date() < deadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(pagedVC.collectionList.currentItems.count, 6)
        XCTAssertTrue(pagedVC.collectionList.hasMore)
        XCTAssertNotNil(pagedVC.collectionList.refreshFooter)

        // 4) Tab 3：聊天输入（含键盘管理）与附件网格
        let chatMediaVC = ShowcaseChatAndMediaViewController()
        chatMediaVC.loadViewIfNeeded()
        XCTAssertTrue(chatMediaVC.chatComposer.isAutomaticKeyboardAvoidanceEnabled)
        chatMediaVC.chatComposer.controller.insertText("你好👨‍👩‍👧‍👦")
        chatMediaVC.chatComposer.controller.deleteBackward()
        _ = chatMediaVC.chatComposer.controller.submitCurrentText()
        XCTAssertEqual(chatMediaVC.messages.last, "文字：你好")
        XCTAssertEqual(chatMediaVC.attachmentGrid.countSummaryText, "已选 1/3")

        // 5) Tab 4：架构与存储实验室
        let infraVC = ShowcaseInfraViewController()
        infraVC.loadViewIfNeeded()
        XCTAssertNotNil(infraVC.view)

        // 6) Tab 5：企业底座实验室
        let enterpriseVC = ShowcaseEnterpriseLabViewController(suiteName: "coreshell.showcase.ent.smoke.\(UUID().uuidString)")
        enterpriseVC.loadViewIfNeeded()
        XCTAssertNotNil(enterpriseVC.view)

        // 7) 仿微信自定义相册与相机控制器初始化检查
        let albumVC = ShellWeChatAlbumPickerViewController(rules: .mixed(maxTotal: 9)) { _ in }
        albumVC.loadViewIfNeeded()
        XCTAssertNotNil(albumVC.view)

        let cameraVC = ShellWeChatCameraViewController(mode: .photoAndVideo) { _ in }
        XCTAssertEqual(cameraVC.modalPresentationStyle, .fullScreen)

        // 8) 仿微信文件选择器：搜索、分类筛选、多选上限校验
        let f1 = ShellPickedFile(id: "f1", fileURL: URL(fileURLWithPath: "/tmp/a.pdf"), fileName: "架构设计.pdf", fileSizeBytes: 1024 * 1024)
        let f2 = ShellPickedFile(id: "f2", fileURL: URL(fileURLWithPath: "/tmp/b.xlsx"), fileName: "统计表.xlsx", fileSizeBytes: 512 * 1024)
        let f3 = ShellPickedFile(id: "f3", fileURL: URL(fileURLWithPath: "/tmp/c.zip"), fileName: "压缩包.zip", fileSizeBytes: 2048 * 1024)
        let filePicker = ShellWeChatFilePickerViewController(maxSelectionCount: 2, initialChatFiles: [f1, f2, f3]) { _ in }
        filePicker.loadViewIfNeeded()
        XCTAssertEqual(filePicker.filteredFiles.count, 3)

        filePicker.selectCategory(.pdf)
        XCTAssertEqual(filePicker.filteredFiles.map(\.id), ["f1"])
        filePicker.selectCategory(.all)
        filePicker.applySearch(keyword: "统计")
        XCTAssertEqual(filePicker.filteredFiles.map(\.id), ["f2"])
        filePicker.applySearch(keyword: "")

        XCTAssertTrue(filePicker.toggleSelection(for: f1))
        XCTAssertTrue(filePicker.toggleSelection(for: f2))
        XCTAssertFalse(filePicker.toggleSelection(for: f3))
        XCTAssertEqual(filePicker.selectedFiles.count, 2)
    }

    @MainActor
    func testConsumerKitDemoEntryAndCoreFlows() async {
        let homeVC = ShowcaseHomeViewController()
        let nav = UINavigationController(rootViewController: homeVC)
        homeVC.loadViewIfNeeded()
        homeVC.consumerKitRow.triggerRowTap()

        XCTAssertEqual(nav.viewControllers.count, 2)
        guard let kitVC = nav.topViewController as? ShowcaseConsumerKitViewController else {
            return XCTFail("Expected ShowcaseConsumerKitViewController")
        }
        kitVC.loadViewIfNeeded()
        kitVC.runPosterDemo()
        kitVC.runSWRAndTokenDemo()

        let deadline = Date().addingTimeInterval(2.0)
        while Date() < deadline {
            if kitVC.posterPreview.image != nil && (kitVC.radStatusLabel.text ?? "").contains("SWR 发射序列") {
                break
            }
            try? await Task.sleep(nanoseconds: 15_000_000)
        }
        XCTAssertNotNil(kitVC.posterPreview.image)
        XCTAssertTrue((kitVC.radStatusLabel.text ?? "").contains("SWR 发射序列"))

        kitVC.runReviewPrompterDemo()
        XCTAssertFalse((kitVC.growthStatusLabel.text ?? "").isEmpty)

        let wfVC = ShowcaseWaterfallDemoViewController()
        wfVC.loadViewIfNeeded()
        XCTAssertEqual(wfVC.collectionView.numberOfItems(inSection: 0), 12)

        let segVC = ShowcaseSegmentedDemoViewController()
        segVC.loadViewIfNeeded()
        segVC.pagerView.selectPage(at: 2, animated: false)
        XCTAssertEqual(segVC.pagerView.selectedIndex, 2)
    }

    @MainActor
    func testEnterpriseLabAllDemoFlowsExecuteCleanly() async {
        let suite = "com.enterprise.coreshell.showcase.enterprise_lab.test.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }

        let labVC = ShowcaseEnterpriseLabViewController(suiteName: suite)
        labVC.loadViewIfNeeded()

        labVC.runDiagnosticsDemo()
        XCTAssertTrue((labVC.diagnosticsLabel.text ?? "").contains("foregroundOOM"))

        labVC.runFeatureFlagsDemo()
        XCTAssertTrue((labVC.featureFlagsLabel.text ?? "").contains("远程灰度标题 v3"))
        labVC.toggleFeatureFlagOverride()
        XCTAssertTrue((labVC.featureFlagsLabel.text ?? "").contains("false"))

        labVC.runSecurityDemo()
        XCTAssertTrue((labVC.securityLabel.text ?? "").contains("命中"))

        labVC.runUpdateAndMigrationDemo()
        labVC.runDatabaseDemo()
        labVC.runRealtimeAndOutboxDemo()

        let deadline = Date().addingTimeInterval(2.0)
        while Date() < deadline {
            let dbDone = (labVC.databaseLabel.text ?? "").contains("FTS5 命中：1")
            let rtDone = (labVC.realtimeLabel.text ?? "").contains("Enterprise Ready")
            let upDone = (labVC.updateLabel.text ?? "").contains("1.5.0 -> 2.0.0")
            if dbDone && rtDone && upDone { break }
            try? await Task.sleep(nanoseconds: 15_000_000)
        }
        XCTAssertTrue((labVC.databaseLabel.text ?? "").contains("FTS5 命中：1"))
        XCTAssertTrue((labVC.realtimeLabel.text ?? "").contains("Enterprise Ready"))
        XCTAssertTrue((labVC.updateLabel.text ?? "").contains("1.5.0 -> 2.0.0"))

        labVC.toggleTenantDemo()
        XCTAssertTrue((labVC.tenantL10nLabel.text ?? "").contains("贝塔集团"))
        labVC.cycleLanguageDemo()
        XCTAssertTrue((labVC.tenantL10nLabel.text ?? "").contains("Welcome"))

        labVC.runHybridAndAuditDemo()
        XCTAssertTrue((labVC.hybridAdaptiveLabel.text ?? "").contains("企业域名放行=true"))
        labVC.runDeferredDeepLinkDemo()
        XCTAssertTrue((labVC.hybridAdaptiveLabel.text ?? "").contains("ENT2026"))
    }

    @MainActor
    func testNotificationSettingsNavigationAndPreferencesPersistence() {
        // 1) 点击首页「通知设置」应 push 到通知设置页，而非仅弹出 Toast
        let homeVC = ShowcaseHomeViewController()
        let nav = UINavigationController(rootViewController: homeVC)
        homeVC.loadViewIfNeeded()
        homeVC.notificationRow.triggerRowTap()

        XCTAssertEqual(nav.viewControllers.count, 2)
        XCTAssertTrue(nav.topViewController is ShowcaseNotificationSettingsViewController)

        // 2) 验证前台通知展示选项包含横幅/列表/角标及按需声音
        let withSound = UNMutableNotificationContent()
        withSound.sound = .default
        let soundOptions = ShellNotificationHub.shared.presentationOptions(for: withSound)
        XCTAssertTrue(soundOptions.contains([.banner, .list, .badge, .sound]))

        let silentContent = UNMutableNotificationContent()
        let silentOptions = ShellNotificationHub.shared.presentationOptions(for: silentContent)
        XCTAssertTrue(silentOptions.contains([.banner, .list, .badge]))
        XCTAssertFalse(silentOptions.contains(.sound))

        // 3) 验证通知设置页分组渲染与本地偏好持久化
        let suiteName = "com.enterprise.coreshell.showcase.notification.tests.\(UUID().uuidString)"
        let storage = UserDefaultsKVStorage(suiteName: suiteName)
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }

        let settingsVC = ShowcaseNotificationSettingsViewController(kvStorage: storage)
        settingsVC.loadViewIfNeeded()
        XCTAssertEqual(settingsVC.staticTable.sections.count, 3)
        XCTAssertEqual(settingsVC.preferences, .defaultValue)

        settingsVC.updatePreferences {
            $0.receiveNewMessage = false
            $0.quietHoursEnabled = true
            $0.promotionEnabled = false
        }

        let reloadedVC = ShowcaseNotificationSettingsViewController(kvStorage: storage)
        XCTAssertFalse(reloadedVC.preferences.receiveNewMessage)
        XCTAssertTrue(reloadedVC.preferences.quietHoursEnabled)
        XCTAssertFalse(reloadedVC.preferences.promotionEnabled)

        reloadedVC.loadViewIfNeeded()
        reloadedVC.resetPreferences()
        XCTAssertEqual(reloadedVC.preferences, .defaultValue)
        XCTAssertEqual(
            storage.get(ShowcaseNotificationPreferences.self, forKey: ShowcaseNotificationSettingsViewController.preferencesStorageKey),
            .defaultValue
        )
    }

    @MainActor
    func testDebugShortcutPresentsDebugHub() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let homeVC = ShowcaseHomeViewController()
        let nav = UINavigationController(rootViewController: homeVC)
        window.rootViewController = nav
        window.makeKeyAndVisible()
        window.layoutIfNeeded()

        if let debugItem = homeVC.shortcutGrid.items.first(where: { $0.id == "debug" }) {
            homeVC.shortcutGrid.onSelect?(debugItem)
        } else {
            XCTFail("Expected debug shortcut item to exist")
        }

        #if DEBUG
        let presentedNav = homeVC.presentedViewController as? UINavigationController
        XCTAssertNotNil(presentedNav, "Clicking debug shortcut should present ShellDebugHub")
        XCTAssertTrue(presentedNav?.topViewController is ShellDebugHubViewController)
        #endif
    }

    @MainActor
    func testPagedListFooterExactAlignmentAndVisibleLoadingAnimationAcrossPages() async {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let pagedVC = ShowcasePagedListViewController()
        pagedVC.simulatedLatency = 0.18
        let nav = UINavigationController(rootViewController: pagedVC)
        window.rootViewController = nav
        window.makeKeyAndVisible()
        window.layoutIfNeeded()

        let cv = pagedVC.collectionList.collectionView

        func waitUntilCount(_ expected: Int) async {
            let deadline = Date().addingTimeInterval(3.0)
            while Date() < deadline {
                let snap = pagedVC.pagedQuery.snapshot
                if pagedVC.collectionList.currentItems.count == expected
                    && !snap.isLoadingInitial && !snap.isRefreshing && !snap.isLoadingMore {
                    break
                }
                try? await Task.sleep(nanoseconds: 15_000_000)
            }
            window.layoutIfNeeded()
        }

        func assertVisibleFooterAligned(_ tag: String, expectedState: ShellRefreshFooterState, expectedText: String) {
            window.layoutIfNeeded()
            let count = pagedVC.collectionList.currentItems.count
            XCTAssertGreaterThan(count, 0, "[\(tag)] items should not be empty")
            let lastIP = IndexPath(item: count - 1, section: 0)
            let lastCellFrame = cv.cellForItem(at: lastIP)?.frame ?? .zero
            guard let visibleFooter = pagedVC.collectionList.visibleRefreshFooterView,
                  let footerSuperview = visibleFooter.superview else {
                return XCTFail("[\(tag)] visibleRefreshFooterView not mounted on screen")
            }
            let footerInCV = cv.convert(visibleFooter.frame, from: footerSuperview)
            let gap = footerInCV.minY - lastCellFrame.maxY
            print("[FOOTER_VERIFY][\(tag)] count=\(count) gap=\(gap) state=\(visibleFooter.state) text=\(visibleFooter.stateLabel.text ?? "") animating=\(visibleFooter.activityIndicator.isAnimating)")
            XCTAssertFalse(visibleFooter.isHidden, "[\(tag)] footer should be visible")
            XCTAssertGreaterThan(lastCellFrame.height, 0, "[\(tag)] last cell should be visible")
            XCTAssertEqual(gap, 8.0, accuracy: 1.0, "[\(tag)] footer drifted from last cell")
            XCTAssertEqual(visibleFooter.state, expectedState, "[\(tag)] unexpected footer state")
            XCTAssertEqual(visibleFooter.stateLabel.text, expectedText, "[\(tag)] unexpected footer label")
            if expectedState == .refreshing {
                XCTAssertTrue(visibleFooter.activityIndicator.isAnimating, "[\(tag)] spinner must be visibly animating")
            }
        }

        func scrollToExposeFooterWithoutTriggering() {
            window.layoutIfNeeded()
            let count = pagedVC.collectionList.currentItems.count
            guard count > 0 else { return }
            cv.scrollToItem(at: IndexPath(item: count - 1, section: 0), at: .bottom, animated: false)
            window.layoutIfNeeded()
        }

        func scrollToVeryBottom() {
            window.layoutIfNeeded()
            let maxY = max(0, cv.contentSize.height - cv.bounds.height + cv.adjustedContentInset.bottom)
            cv.setContentOffset(CGPoint(x: 0, y: maxY), animated: false)
            window.layoutIfNeeded()
        }

        // 1) 首屏第 1 页加载完成（6 条）：不会自动抢跑第 2 页，紧贴第 6 条下方 8pt 显示“点击或上拉加载更多”
        await waitUntilCount(6)
        assertVisibleFooterAligned("page1_idle", expectedState: .idle, expectedText: "点击或上拉加载更多")

        // 2) 第一次加载更多（6 -> 12）：触发瞬间原地切换为菊花旋转 + “正在加载更多的数据...”，绝不消失
        _ = pagedVC.pagedQuery.loadMore()
        assertVisibleFooterAligned("load1_in_progress", expectedState: .refreshing, expectedText: "正在加载更多的数据...")
        await waitUntilCount(12)

        // 3) 第二次加载更多（12 -> 18）：真实滚到底部露出 Footer 自动触发，加载期间菊花与文案清晰可见且紧贴第 12 条 8pt
        scrollToVeryBottom()
        assertVisibleFooterAligned("load2_in_progress", expectedState: .refreshing, expectedText: "正在加载更多的数据...")
        await waitUntilCount(18)

        // 4) 第三次加载更多（18 -> 24）：再次滚到底部露出 Footer 自动触发，加载期间菊花与文案清晰可见且紧贴第 18 条 8pt
        scrollToVeryBottom()
        assertVisibleFooterAligned("load3_in_progress", expectedState: .refreshing, expectedText: "正在加载更多的数据...")
        await waitUntilCount(24)

        // 5) 全部 4 页加载完毕（24 条）：滚到底部紧贴第 24 条 8pt 显示“已经全部加载完毕”
        scrollToVeryBottom()
        assertVisibleFooterAligned("page4_no_more", expectedState: .noMoreData, expectedText: "已经全部加载完毕")

        // 6) 下拉刷新回到第 1 页（6 条）：回到顶部紧贴第 6 条 8pt 恢复“点击或上拉加载更多”
        _ = pagedVC.pagedQuery.refresh()
        await waitUntilCount(6)
        cv.setContentOffset(.zero, animated: false)
        assertVisibleFooterAligned("after_refresh_idle", expectedState: .idle, expectedText: "点击或上拉加载更多")

        // 7) 切换分类回到第 1 页（6 条）：紧贴第 6 条 8pt 显示“点击或上拉加载更多”
        _ = pagedVC.pagedQuery.replace(query: "科技")
        await waitUntilCount(6)
        cv.setContentOffset(.zero, animated: false)
        assertVisibleFooterAligned("after_switch_idle", expectedState: .idle, expectedText: "点击或上拉加载更多")

        // 8) 切换为自定义品牌刷新头尾（继承 ShellRefreshHeader / ShellRefreshFooter），验证替换生效且仍零漂移
        pagedVC.toggleCustomRefreshStyle()
        window.layoutIfNeeded()
        XCTAssertTrue(pagedVC.collectionList.refreshHeader is ShowcasePagedListViewController.BrandRefreshHeader)
        XCTAssertTrue(pagedVC.collectionList.visibleRefreshFooterView is ShowcasePagedListViewController.BrandRefreshFooter)
        pagedVC.toggleCustomRefreshStyle()
        window.layoutIfNeeded()
        XCTAssertFalse(pagedVC.collectionList.refreshHeader is ShowcasePagedListViewController.BrandRefreshHeader)
    }
}
