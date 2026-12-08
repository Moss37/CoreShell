import CoreShell
import Foundation
import os
import XCTest

final class CoreShellExtendedTests: XCTestCase {

    // MARK: - 1. ShellEventBus: Typed Publish/Subscribe & Auto Cleanup on Cancel

    func testEventBusDeliversTypedEventsAndCleansUpOnCancel() async {
        struct LoginEvent: ShellEvent, Equatable { let userID: String }
        struct OtherEvent: ShellEvent {}

        let bus = ShellEventBus()

        let receiver = Task<String?, Never> {
            let stream = await bus.subscribe(LoginEvent.self)
            for await event in stream {
                return event.userID
            }
            return nil
        }

        // 等待订阅建立
        while await bus.subscriberCount(for: LoginEvent.self) == 0 {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }

        await bus.publish(OtherEvent())
        await bus.publish(LoginEvent(userID: "u-9527"))

        let received = await receiver.value
        XCTAssertEqual(received, "u-9527")

        try? await Task.sleep(nanoseconds: 50_000_000)
        let countAfter = await bus.subscriberCount(for: LoginEvent.self)
        XCTAssertEqual(countAfter, 0, "Subscription must be automatically removed when stream terminates")
    }

    // MARK: - 2. ShellCrypto: SHA-256, HMAC-SHA256 & AES-GCM

    func testCryptoSHA256HMACAndAESGCM() throws {
        // 标准 SHA-256 已知向量 ("abc")
        XCTAssertEqual(
            ShellCrypto.sha256Hex("abc"),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        )

        let sig1 = ShellCrypto.hmacSHA256Hex(message: "GET:/v1/profile", secret: "top-secret")
        let sig2 = ShellCrypto.hmacSHA256Hex(message: "GET:/v1/profile", secret: "top-secret")
        let sigOther = ShellCrypto.hmacSHA256Hex(message: "GET:/v1/profile", secret: "wrong-secret")
        XCTAssertEqual(sig1, sig2)
        XCTAssertNotEqual(sig1, sigOther)
        XCTAssertEqual(sig1.count, 64)

        let key = ShellCrypto.generateSymmetricKey()
        let plaintext = Data("CoreShell Secret Payload".utf8)
        let sealed = try ShellCrypto.aesGCMSeal(plaintext, using: key)
        XCTAssertNotEqual(sealed, plaintext)

        let opened = try ShellCrypto.aesGCMOpen(sealed, using: key)
        XCTAssertEqual(opened, plaintext)

        // 篡改密文应抛出解密异常
        var tampered = sealed
        tampered[tampered.count - 1] ^= 0xFF
        XCTAssertThrowsError(try ShellCrypto.aesGCMOpen(tampered, using: key))
    }

    // MARK: - 3. Rich UI Components: ShellBadge, ShellAvatarView, ShellSkeletonView

    @MainActor
    func testRichUIComponentsBehavior() {
        let badge = ShellBadge()
        badge.setCount(0)
        XCTAssertTrue(badge.isHidden)

        badge.setCount(12)
        XCTAssertFalse(badge.isHidden)

        badge.setCount(150, maxDisplay: 99)
        XCTAssertFalse(badge.isHidden)

        XCTAssertEqual(ShellAvatarView.extractInitials(from: "Alice Wang"), "AW")
        XCTAssertEqual(ShellAvatarView.extractInitials(from: "Yung"), "Y")
        XCTAssertEqual(ShellAvatarView.extractInitials(from: "   "), "?")

        let avatar = ShellAvatarView(diameter: 48)
        avatar.configure(url: nil, displayName: "Core Shell")

        let skeleton = ShellSkeletonView()
        skeleton.startAnimating()
        skeleton.stopAnimating()

        let empty = ShellEmptyStateView(
            symbolName: "tray",
            title: "暂无记录",
            subtitle: "下拉可刷新列表",
            actionTitle: "重试"
        )
        XCTAssertFalse(empty.subviews.isEmpty)
    }

    // MARK: - 4. ShellReachability Stream

    func testReachabilityEmitsInitialStatus() async {
        let reachability = ShellReachability()
        let stream = reachability.statusStream()
        var firstStatus: ShellNetworkStatus?
        for await status in stream {
            firstStatus = status
            break
        }
        reachability.stop()
        XCTAssertNotNil(firstStatus)
    }

    // MARK: - 5. ShellRetryExecutor & ShellHMACSigningInterceptor

    func testRetryExecutorRetriesTransientFailuresAndStopsOnNonRetryable() async throws {
        actor Counter {
            var count = 0
            func next() -> Int {
                count += 1
                return count
            }
        }

        let counter = Counter()
        let policy = ShellRetryPolicy(maxRetries: 2, baseDelay: 0.01, maxDelay: 0.05)

        let result: String = try await ShellRetryExecutor.run(policy: policy) {
            let attempt = await counter.next()
            if attempt < 3 {
                throw ShellError.server(statusCode: 503)
            }
            return "ok-on-3"
        }
        XCTAssertEqual(result, "ok-on-3")

        // 非可重试错误（如 401 unauthorized）应立即失败，不重试
        let authCounter = Counter()
        do {
            let _: String = try await ShellRetryExecutor.run(policy: policy) {
                _ = await authCounter.next()
                throw ShellError.unauthorized
            }
            XCTFail("Expected unauthorized error")
        } catch let error as ShellError {
            XCTAssertEqual(error, .unauthorized)
            let calls = await authCounter.count
            XCTAssertEqual(calls, 1)
        }
    }

    func testHMACSigningInterceptorInjectsDeterministicHeaders() async throws {
        struct SampleEndpoint: ShellEndpoint {
            var path: String { "/v1/orders" }
            var method: ShellHTTPMethod { .post }
        }

        let interceptor = ShellHMACSigningInterceptor(
            secretKey: "my-secret",
            timestampProvider: { 1_700_000_000 },
            nonceProvider: { "nonce-123" }
        )

        var req = URLRequest(url: URL(string: "https://api.example.com/v1/orders")!)
        req.httpBody = Data("{\"id\":1}".utf8)

        let signed = try await interceptor.adapt(req, for: SampleEndpoint())
        XCTAssertEqual(signed.value(forHTTPHeaderField: "X-Timestamp"), "1700000000")
        XCTAssertEqual(signed.value(forHTTPHeaderField: "X-Nonce"), "nonce-123")
        XCTAssertEqual(signed.value(forHTTPHeaderField: "X-Signature")?.count, 64)
    }

    // MARK: - 6. ShellValidationRule, Debouncer, Throttler & WebView

    @MainActor
    func testValidationRulesDebouncerThrottlerAndWebView() async {
        let input = ShellInput(title: "手机号")
        input.setRules([.nonEmpty(), .phoneCN()])

        input.textField.text = ""
        XCTAssertFalse(input.validate())
        XCTAssertFalse(input.errorLabel.isHidden)

        input.textField.text = "12345"
        XCTAssertFalse(input.validate())

        input.textField.text = "13800138000"
        XCTAssertTrue(input.validate())
        XCTAssertTrue(input.errorLabel.isHidden)

        XCTAssertNil(ShellValidationRule.email().validate("dev@company.com"))
        XCTAssertNotNil(ShellValidationRule.email().validate("not-an-email"))

        // Debouncer 合并高频调用
        var debouncedHits = 0
        let debouncer = ShellDebouncer(delay: 0.03)
        debouncer.schedule { debouncedHits += 1 }
        debouncer.schedule { debouncedHits += 1 }
        debouncer.schedule { debouncedHits += 1 }
        for _ in 0..<20 where debouncedHits == 0 {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(debouncedHits, 1)

        // Throttler 拦截短时间重复触发
        var throttledHits = 0
        let throttler = ShellThrottler(interval: 1.0)
        XCTAssertTrue(throttler.run { throttledHits += 1 })
        XCTAssertFalse(throttler.run { throttledHits += 1 })
        XCTAssertEqual(throttledHits, 1)

        // ShellWebViewController 实例化与桥接注册
        let webVC = ShellWebViewController(url: URL(string: "https://example.com")!, title: "帮助中心")
        webVC.registerBridgeHandler(named: "toast") { _ in }
        webVC.loadViewIfNeeded()
        XCTAssertNotNil(webVC.webView)
    }

    // MARK: - 7. Stack Containers: ShellStack, ShellCard, ShellScrollStack, ShellSection

    @MainActor
    func testStackContainersAndLoginFormComposition() {
        let stack = ShellStack(axis: .vertical, spacing: 12)
        let v1 = UIView()
        let v2 = UIView()
        stack.add([v1, v2]).spacing(16).alignment(.center).addSpacer(8)

        XCTAssertEqual(stack.arrangedSubviews.count, 3)
        XCTAssertFalse(v1.translatesAutoresizingMaskIntoConstraints)

        stack.setArrangedView(v2, hidden: true, animated: false)
        XCTAssertTrue(v2.isHidden)

        stack.removeArranged(v2)
        XCTAssertEqual(stack.arrangedSubviews.count, 2)
        XCTAssertNil(v2.superview)

        let section = ShellSection(title: "账号安全", footer: "密码需至少 8 位")
        section.add([UIView()])
        XCTAssertEqual(section.contentStack.arrangedSubviews.count, 1)

        // 验证业务侧 LoginFormViewController 积木式组合写法
        @MainActor
        final class LoginFormVC: ShellViewController {
            let pageStack = ShellScrollStack(spacing: 16, insets: UIEdgeInsets(top: 20, left: 16, bottom: 24, right: 16))
            let formCard = ShellCard(spacing: 12, insets: UIEdgeInsets(top: 16, left: 16, bottom: 16, right: 16), elevated: true)
            let accountInput = ShellInput(placeholder: "手机号或邮箱")
            let passwordInput = ShellInput(placeholder: "密码", isSecure: true)
            let submitButton = ShellButton("登录", variant: .primary)

            override func setupUI() {
                title = "账号登录"
                view.addSubview(pageStack)
                pageStack.pinToSafeArea(view)
                formCard.add([accountInput, passwordInput, submitButton])
                pageStack.add([formCard])
            }
        }

        let loginVC = LoginFormVC()
        loginVC.loadViewIfNeeded()
        XCTAssertTrue(loginVC.passwordInput.textField.isSecureTextEntry)
        XCTAssertTrue(loginVC.accountInput.titleLabel.isHidden)
        XCTAssertEqual(loginVC.formCard.contentStack.arrangedSubviews.count, 3)
        XCTAssertEqual(loginVC.pageStack.arrangedSubviews.count, 1)
    }

    @MainActor
    func testStackDividerLinkageCustomSpacingAndRemoval() {
        let container = ShellStackContainer(axis: .vertical, spacing: ShellMetrics.md)
        let biometricRow = ShellLabel(style: .body)
        let biometricHint = ShellLabel(style: .caption)
        biometricHint.isHidden = true

        container.addRow(biometricRow, withDivider: true)
        container.addRow(biometricHint, withDivider: false)
        container.setSpacing(20, after: biometricRow)

        // 应包含: biometricRow + linked ShellDivider + biometricHint
        XCTAssertEqual(container.arrangedSubviews.count, 3)
        let linkedDivider = container.arrangedSubviews[1]
        XCTAssertTrue(linkedDivider is ShellDivider)
        XCTAssertEqual(container.customSpacing(after: biometricRow), 20)

        // 隐藏行时，其关联分隔线必须同步隐藏
        container.setView(biometricRow, hidden: true, animated: false)
        XCTAssertTrue(biometricRow.isHidden)
        XCTAssertTrue(linkedDivider.isHidden)

        // 恢复显示时，分隔线同步恢复
        container.setView(biometricRow, hidden: false, animated: false)
        XCTAssertFalse(biometricRow.isHidden)
        XCTAssertFalse(linkedDivider.isHidden)

        // 移除行时，关联分隔线必须一并清理，不留孤立线条
        container.removeArranged(biometricRow)
        XCTAssertEqual(container.arrangedSubviews.count, 1)
        XCTAssertNil(linkedDivider.superview)

        // 垂直分隔线构造与 999 防冲突优先级验证
        let vDivider = ShellDivider(orientation: .vertical(thickness: 1, top: 4, bottom: 4))
        XCTAssertEqual(vDivider.contentHuggingPriority(for: .horizontal), .required)
        XCTAssertEqual(vDivider.constraints.first?.priority, UILayoutPriority(999))

        // 原生 UIStackView 安全显隐扩展验证
        let rawStack = UIStackView()
        let item = UIView()
        rawStack.addArrangedSubview(item)
        rawStack.setArrangedSubview(item, hidden: true, animated: false)
        XCTAssertTrue(item.isHidden)
        rawStack.setArrangedSubview(item, hidden: false, animated: false)
        XCTAssertFalse(item.isHidden)
    }

    // MARK: - 8. ShellCollectionList: State Machine, Pagination Lock & Generation Guard

    @MainActor
    func testShellCollectionListReloadPaginationAndStaleGenerationGuard() {
        struct NoteItem: Equatable, Sendable { let id: Int; let title: String }
        final class NoteRowView: UIView { var renderedTitle = "" }

        var loadMoreGenerations: [UInt64] = []
        var selectedIDs: [Int] = []

        let list = ShellCollectionList<NoteItem, NoteRowView>(prefetchOffsetFromEnd: 2) { row, item, _ in
            row.renderedTitle = item.title
        }
        .enablePaginationWithGeneration { gen in
            loadMoreGenerations.append(gen)
        }
        .onSelect { item, _ in
            selectedIDs.append(item.id)
        }

        // 1. 空数据自动切入 .empty
        list.reload(items: [], hasMore: false)
        XCTAssertEqual(list.currentState, .empty())

        // 2. 加载首屏数据切入 .loaded
        let page1 = (1...5).map { NoteItem(id: $0, title: "Note \($0)") }
        list.reload(items: page1, hasMore: true)
        XCTAssertEqual(list.currentState, .loaded)
        XCTAssertEqual(list.currentItems.count, 5)
        let page1Gen = list.currentGeneration

        // 3. 触底预取触发分页，重复 willDisplay 被防重入锁拦截
        list.collectionView(list.collectionView, willDisplay: UICollectionViewCell(), forItemAt: IndexPath(item: 4, section: 0))
        list.collectionView(list.collectionView, willDisplay: UICollectionViewCell(), forItemAt: IndexPath(item: 4, section: 0))
        XCTAssertEqual(loadMoreGenerations, [page1Gen])
        XCTAssertTrue(list.isLoadingMorePage)

        // 4. 模拟下拉刷新推进代际，旧代际分页结果必须被丢弃
        list.reload(items: [NoteItem(id: 100, title: "Fresh")], hasMore: true)
        let acceptedStale = list.append(items: [NoteItem(id: 6, title: "Stale")], hasMore: false, generation: page1Gen)
        XCTAssertFalse(acceptedStale)
        XCTAssertEqual(list.currentItems.map(\.id), [100])

        // 5. 当前代际分页结果正常追加
        let acceptedCurrent = list.append(items: [NoteItem(id: 101, title: "Page 2")], hasMore: false, generation: list.currentGeneration)
        XCTAssertTrue(acceptedCurrent)
        XCTAssertEqual(list.currentItems.map(\.id), [100, 101])
        XCTAssertFalse(list.hasMore)

        // 6. 点击事件转发
        list.collectionView(list.collectionView, didSelectItemAt: IndexPath(item: 1, section: 0))
        XCTAssertEqual(selectedIDs, [101])
    }

    // MARK: - 9. ShellSectionedCollectionList: Multi-Section, Header/Footer & Cross-Section Pagination

    @MainActor
    func testSectionedCollectionListReloadAppendAndLastSectionPagination() {
        final class HeaderView: UIView { var title = "" }
        final class FooterView: UIView { var subtitle = "" }

        var loadMoreCount = 0
        var selectedItems: [String] = []

        let list = ShellSectionedCollectionList<String, String, UILabel, HeaderView, FooterView>(
            prefetchOffsetFromEnd: 1,
            configureCell: { label, item, _ in
                label.text = item
            },
            configureHeader: { header, section, _ in
                header.title = section.title.orEmpty
            },
            configureFooter: { footer, section, _ in
                footer.subtitle = section.subtitle.orEmpty
            }
        )
        .enablePagination {
            loadMoreCount += 1
        }
        .onSelect { item, _ in
            selectedItems.append(item)
        }

        list.reload(sections: [
            ShellListSection(id: "sec1", title: "基础设置", subtitle: "立即生效", items: ["通知提醒", "深色模式"]),
            ShellListSection(id: "sec2", title: "安全与隐私", subtitle: "建议开启", items: ["生物识别", "设备管理"])
        ], hasMore: true)

        XCTAssertEqual(list.numberOfSections(in: list.collectionView), 2)
        XCTAssertEqual(list.collectionView(list.collectionView, numberOfItemsInSection: 0), 2)
        XCTAssertEqual(list.collectionView(list.collectionView, numberOfItemsInSection: 1), 2)

        // 展示非最后一个 Section 的末尾不应触发分页
        list.collectionView(list.collectionView, willDisplay: UICollectionViewCell(), forItemAt: IndexPath(item: 1, section: 0))
        XCTAssertEqual(loadMoreCount, 0)

        // 展示最后一个 Section 的末尾触发分页
        list.collectionView(list.collectionView, willDisplay: UICollectionViewCell(), forItemAt: IndexPath(item: 1, section: 1))
        XCTAssertEqual(loadMoreCount, 1)

        // 追加条目到 Section 1 + 追加新 Section 2
        let gen = list.currentGeneration
        XCTAssertTrue(list.appendItems(["权限审计"], toSectionAt: 1, hasMore: true, generation: gen))
        XCTAssertEqual(list.collectionView(list.collectionView, numberOfItemsInSection: 1), 3)

        XCTAssertTrue(list.appendSections([
            ShellListSection(id: "sec3", title: "关于", items: ["版本信息"])
        ], hasMore: false, generation: gen))
        XCTAssertEqual(list.numberOfSections(in: list.collectionView), 3)
        XCTAssertFalse(list.hasMore)

        // 点击新 Section 的条目
        list.collectionView(list.collectionView, didSelectItemAt: IndexPath(item: 0, section: 2))
        XCTAssertEqual(selectedItems, ["版本信息"])
    }

    // MARK: - 10. ShellDiffableCollectionList: Incremental CRUD & Automatic Deduplication

    @MainActor
    func testDiffableCollectionListIncrementalCRUDAndDeduplication() {
        struct TodoItem: Hashable, Sendable {
            let id: String
            let title: String
            static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
            func hash(into hasher: inout Hasher) { hasher.combine(id) }
        }
        final class HeaderView: UIView { var title = "" }

        let list = ShellDiffableHeaderList<String, TodoItem, UILabel, HeaderView>(
            configureCell: { label, item, _ in label.text = item.title },
            configureHeader: { header, section, _ in header.title = section.title.orEmpty }
        )

        let t1 = TodoItem(id: "1", title: "封装拦截器")
        let t2 = TodoItem(id: "2", title: "验证打包")
        let t3 = TodoItem(id: "3", title: "补充模板")
        let t4 = TodoItem(id: "4", title: "优化暗黑模式")

        // 1. reload 时自动去重重复元素（不触发 Diffable 崩溃）
        list.reload(sections: [
            ShellSectionModel(id: "today", title: "今天", items: [t1, t2, t1]),
            ShellSectionModel(id: "later", title: "稍后", items: [t3])
        ], hasMore: false, animated: false)

        XCTAssertEqual(list.currentSnapshot.sectionIdentifiers, ["today", "later"])
        XCTAssertEqual(list.currentSnapshot.itemIdentifiers(inSection: "today"), [t1, t2])
        XCTAssertEqual(list.currentSnapshot.itemIdentifiers(inSection: "later"), [t3])

        // 2. append 增量追加并自动忽略已存在的重复 ID (t3)
        XCTAssertTrue(list.append(items: [t3, t4], toSection: "later", hasMore: false, animated: false))
        XCTAssertEqual(list.currentSnapshot.itemIdentifiers(inSection: "later"), [t3, t4])

        // 3. reconfigure 原位局部刷新
        list.reconfigure(items: [t1], animated: false)
        XCTAssertEqual(list.currentSnapshot.itemIdentifiers.count, 4)

        // 4. delete 增量删除
        list.delete(items: [t2], animated: false)
        XCTAssertEqual(list.currentSnapshot.itemIdentifiers(inSection: "today"), [t1])
        XCTAssertEqual(list.currentSnapshot.itemIdentifiers.count, 3)

        // 5. 验证 ShellPlainList / ShellHeaderList 极简便捷构造与 .shellInsetGroupedLayout()
        let plainList = ShellPlainList<String, TodoItem, UILabel>(
            layout: .shellInsetGroupedLayout()
        ) { label, item, _ in
            label.text = item.title
        }
        plainList.reload(sections: [ShellListSection(id: "s1", items: [t1])], hasMore: false)
        XCTAssertEqual(plainList.numberOfSections(in: plainList.collectionView), 1)

        let headerList = ShellHeaderList<String, TodoItem, UILabel, HeaderView>(
            layout: .shellInsetGroupedLayout(hasHeader: true),
            configureCell: { label, item, _ in label.text = item.title },
            configureHeader: { header, section, _ in header.title = section.title.orEmpty }
        )
        headerList.reload(sections: [ShellListSection(id: "s1", title: "分组一", items: [t1, t4])], hasMore: false)
        XCTAssertEqual(headerList.collectionView(headerList.collectionView, numberOfItemsInSection: 0), 2)

        // 6. 状态机保护规则校验：无数据时展示 loading / error / empty，有数据时保护已有列表不遮罩
        let statusList = ShellPlainList<String, TodoItem, UILabel>(layout: .shellInsetGroupedLayout()) { label, item, _ in
            label.text = item.title
        }
        statusList.setStatus(.loading())
        XCTAssertFalse(statusList.statusView.isHidden)

        statusList.setStatus(.error(message: "网络断开"))
        XCTAssertFalse(statusList.statusView.isHidden)

        statusList.reload(sections: [ShellListSection(id: "main", items: [t1])], hasMore: false)
        XCTAssertEqual(statusList.currentStatus, .loaded)
        XCTAssertTrue(statusList.statusView.isHidden)

        // 已有数据时发生错误，状态浮层保持隐藏，不覆盖已有列表
        statusList.setStatus(.error(message: "刷新失败"))
        XCTAssertTrue(statusList.statusView.isHidden)

        // 清空数据后自动切入 .empty 并展示空态
        statusList.reload(sections: [], hasMore: false)
        XCTAssertEqual(statusList.currentStatus, .empty())
        XCTAssertFalse(statusList.statusView.isHidden)
    }

    // MARK: - 11. ShellWebContainer: Whitelist, External Scheme Routing & Auto Bridge Script

    @MainActor
    func testShellWebContainerSecurityPolicyAndBridgeSetup() {
        var externalURLs: [URL] = []
        var loadStates: [ShellWebLoadState] = []

        let config = ShellWebConfig(
            enablesPullToRefresh: true,
            cacheMode: .reloadIgnoringCache,
            allowedHosts: ["Example.com", "m.example.com"],
            customUserAgentSuffix: "CoreShellApp/2.0"
        )

        let container = ShellWebContainer(config: config)
            .onLoadStateChange { loadStates.append($0) }
            .onExternalURL { url in
                externalURLs.append(url)
                return true
            }
            .registerBridge(action: "toast") { _, reply in
                reply(.success(["ok": true]))
            }

        // 自动注入了 window.CoreShellBridge 双向桥接脚本（含 invoke/resolve/on/off/dispatch）
        let scripts = container.webView.configuration.userContentController.userScripts
        XCTAssertEqual(scripts.count, 1)
        let scriptSource = scripts[0].source
        XCTAssertTrue(scriptSource.contains("window.CoreShellBridge"))
        XCTAssertTrue(scriptSource.contains("invoke:"))
        XCTAssertTrue(scriptSource.contains("resolve:"))
        XCTAssertTrue(scriptSource.contains("off:"))
        XCTAssertTrue(scriptSource.contains("dispatch:"))
        XCTAssertNotNil(container.webView.scrollView.refreshControl)

        // 白名单域名放行（大小写不敏感）
        XCTAssertEqual(container.evaluateNavigationPolicy(for: URL(string: "https://example.com/news")!), .allow)
        XCTAssertEqual(container.evaluateNavigationPolicy(for: URL(string: "about:blank")!), .allow)

        // 非白名单域名与自定义协议拦截并转发至 onExternalURL
        XCTAssertEqual(container.evaluateNavigationPolicy(for: URL(string: "https://untrusted.org/x")!), .cancel)
        XCTAssertEqual(container.evaluateNavigationPolicy(for: URL(string: "coreshell://user/profile")!), .cancel)
        XCTAssertEqual(externalURLs.map(\.absoluteString), [
            "https://untrusted.org/x",
            "coreshell://user/profile"
        ])

        // 加载 HTML 触发 .loading 状态并安全调用 postEvent
        container.load(htmlString: "<html><body>Hello CoreShell</body></html>")
        container.postEvent(name: "pageDidAppear", payload: ["ts": 123])
        XCTAssertEqual(loadStates.first, .loading)
    }

    @MainActor
    func testShellWebContainerProcessTerminationRecoveryAndLoopGuard() {
        var terminatedCount = 0
        var states: [ShellWebLoadState] = []

        // 场景 A：无可用恢复地址时，直接上报失败
        let emptyContainer = ShellWebContainer()
            .onProcessTerminated { terminatedCount += 1 }
            .onLoadStateChange { states.append($0) }

        emptyContainer.webViewWebContentProcessDidTerminate(emptyContainer.webView)
        XCTAssertEqual(terminatedCount, 1)
        XCTAssertEqual(states.last, .failed(message: "页面已终止且无可用恢复地址"))

        // 场景 B：有 lastLoadedURL 时，时间窗口内允许自动恢复 2 次，第 3 次熔断为 .failed 防死循环
        states.removeAll()
        terminatedCount = 0
        let container = ShellWebContainer(maxRecoveriesWithinWindow: 2, recoveryWindowSeconds: 10.0)
            .onProcessTerminated { terminatedCount += 1 }
            .onLoadStateChange { states.append($0) }

        container.load(url: URL(string: "https://example.com/app")!)
        states.removeAll()

        // 第 1 次终止 -> 自动恢复 (.loading)
        container.webViewWebContentProcessDidTerminate(container.webView)
        XCTAssertEqual(terminatedCount, 1)
        XCTAssertEqual(states.last, .loading)

        // 第 2 次终止 -> 自动恢复 (.loading)
        container.webViewWebContentProcessDidTerminate(container.webView)
        XCTAssertEqual(terminatedCount, 2)
        XCTAssertEqual(states.last, .loading)

        // 第 3 次终止（10s 内超阈值）-> 熔断停止重载并上报 .failed
        container.webViewWebContentProcessDidTerminate(container.webView)
        XCTAssertEqual(terminatedCount, 3)
        XCTAssertEqual(states.last, .failed(message: "页面渲染进程异常终止，请点击重试"))

        // 重新显式 load(url:) 后重置恢复计数窗口
        container.load(url: URL(string: "https://example.com/fresh")!)
        states.removeAll()
        container.webViewWebContentProcessDidTerminate(container.webView)
        XCTAssertEqual(states.last, .loading)
    }

    // MARK: - 12. CoreShellNetwork: 401 并发挂起、单次 Token 刷新与统一重发

    func testNetwork401ConcurrentCoalescingRetryAndFailureHandling() async throws {
        struct EchoPayload: Decodable, Sendable, Equatable {
            let path: String
            let token: String
            let body: String
        }

        struct AuthEndpoint: ShellEndpoint {
            let path: String
            let method: ShellHTTPMethod = .post
            let bodyData: Data?
            let requiresAuth: Bool = true
        }

        actor BatchBarrier {
            var count = 0
            func mark401() { count += 1 }
            func reset() { count = 0 }
            func waitFor(target: Int) async {
                for _ in 0..<200 where count < target {
                    try? await Task.sleep(nanoseconds: 10_000_000)
                }
                // 留出充足窗口确保所有已收到 401 的请求都已进入 TokenRefreshCoordinator
                try? await Task.sleep(nanoseconds: 150_000_000)
            }
        }

        let barrier = BatchBarrier()

        actor TestTokenProvider: ShellTokenProvider {
            var token: String
            var refreshCount = 0
            var failSessionCount = 0
            var shouldFailRefresh = false
            let barrier: BatchBarrier

            init(initialToken: String, barrier: BatchBarrier) {
                self.token = initialToken
                self.barrier = barrier
            }

            func currentAccessToken() async -> String? { token }

            func refreshAccessToken() async throws -> String {
                refreshCount += 1
                await barrier.waitFor(target: 5)
                if shouldFailRefresh {
                    throw ShellError.unauthorized
                }
                token = "fresh-token-\(refreshCount)"
                return token
            }

            func didFailToRefreshSession() async {
                failSessionCount += 1
            }

            func setShouldFailRefresh(_ value: Bool) {
                shouldFailRefresh = value
            }
        }

        // 1) 5 个并发请求同时触发 401 -> 仅刷新 1 次 -> 全部携带新 Token 与完整 Body 重发成功
        let provider = TestTokenProvider(initialToken: "expired-token", barrier: barrier)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Mock401URLProtocol.self]
        let session = URLSession(configuration: config)

        Mock401URLProtocol.handler = { request in
            let auth = request.value(forHTTPHeaderField: "Authorization").orEmpty
            let bodyStr = request.httpBody.flatMap { String(data: $0, encoding: .utf8) }.orEmpty
            if auth == "Bearer expired-token" {
                Task { await barrier.mark401() }
                let response = HTTPURLResponse(
                    url: request.url!,
                    statusCode: 401,
                    httpVersion: nil,
                    headerFields: nil
                )!
                return (response, Data())
            }
            let payload: [String: String] = [
                "path": request.url?.path ?? "",
                "token": auth,
                "body": bodyStr
            ]
            let data = try JSONSerialization.data(withJSONObject: payload)
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            return (response, data)
        }

        let client = DefaultShellNetworkClient(
            baseURL: URL(string: "https://mock.coreshell.local")!,
            session: session,
            responseDecoder: RawJSONDecoder(),
            tokenProvider: provider
        )

        let results = try await withThrowingTaskGroup(of: EchoPayload.self) { group in
            for idx in 1...5 {
                let endpoint = AuthEndpoint(
                    path: "/v1/orders/\(idx)",
                    bodyData: Data("payload-\(idx)".utf8)
                )
                group.addTask {
                    try await client.request(endpoint)
                }
            }
            var collected: [EchoPayload] = []
            for try await item in group {
                collected.append(item)
            }
            return collected
        }

        let refreshCalls = await provider.refreshCount
        XCTAssertEqual(refreshCalls, 1)
        XCTAssertEqual(results.count, 5)
        XCTAssertTrue(results.allSatisfy { $0.token == "Bearer fresh-token-1" })
        XCTAssertTrue(results.allSatisfy { $0.body.hasPrefix("payload-") })

        // 2) 刷新失败时：并发挂起的所有请求统一抛出 .unauthorized，且 didFailToRefreshSession 仅触发 1 次
        await barrier.reset()
        await provider.setShouldFailRefresh(true)
        Mock401URLProtocol.handler = { request in
            Task { await barrier.mark401() }
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 401,
                httpVersion: nil,
                headerFields: nil
            )!
            return (response, Data())
        }

        let failures = await withTaskGroup(of: ShellError?.self) { group in
            for idx in 1...5 {
                let endpoint = AuthEndpoint(path: "/v1/fail/\(idx)", bodyData: nil)
                group.addTask {
                    do {
                        let _: EchoPayload = try await client.request(endpoint)
                        return nil
                    } catch {
                        return ShellError.from(error)
                    }
                }
            }
            var errs: [ShellError] = []
            for await err in group {
                if let err { errs.append(err) }
            }
            return errs
        }

        let totalRefreshCalls = await provider.refreshCount
        let failSessionCalls = await provider.failSessionCount
        XCTAssertEqual(totalRefreshCalls, 2) // 仅新增 1 次失败刷新
        XCTAssertEqual(failSessionCalls, 1)  // 统一收口登出仅回调 1 次
        XCTAssertEqual(failures.count, 5)
        XCTAssertTrue(failures.allSatisfy { $0 == .unauthorized })

        Mock401URLProtocol.handler = nil
    }

    // MARK: - 13. ShellSession: 会话终止清算、代际防脏写、重入保护与用户/全局缓存隔离

    @MainActor
    func testShellSessionTerminationGenerationGuardAndCacheIsolation() async throws {
        final class InMemoryKeychain: ShellKeychainStorage, @unchecked Sendable {
            private let lock = NSLock()
            private var store: [String: String] = [:]

            func setString(_ value: String, forKey key: String, accessibility: ShellKeychainAccessibility) throws {
                lock.withLock { store[key] = value }
            }

            func string(forKey key: String) throws -> String? {
                lock.withLock { store[key] }
            }

            func remove(forKey key: String) throws {
                _ = lock.withLock { store.removeValue(forKey: key) }
            }

            func setBiometricString(_ value: String, forKey key: String) async throws {}
            func biometricString(forKey key: String, prompt: String) async throws -> String? { nil }
        }

        final class SpyHUD: ShellHUDProtocol, @unchecked Sendable {
            private let lock = NSLock()
            var hideLoadingCount = 0
            var toasts: [(String, ShellToastStyle)] = []

            @MainActor func toast(_ message: String, style: ShellToastStyle, duration: TimeInterval) {
                lock.withLock { toasts.append((message, style)) }
            }
            @MainActor func showLoading(_ message: String?) {}
            @MainActor func hideLoading() {
                lock.withLock { hideLoadingCount += 1 }
            }
            @MainActor func alert(title: String, message: String?, confirmTitle: String, onConfirm: (@MainActor () -> Void)?) {}
            @MainActor func sheet(_ viewController: UIViewController, detents: [UISheetPresentationController.Detent]) {}
        }

        @MainActor
        final class DummyResettableModule: ShellSessionResettable {
            var resetCount = 0
            func resetForSessionTermination() {
                resetCount += 1
            }
        }

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("ShellSessionTest-\(UUID().uuidString)")
        let userCache = ShellDiskCache(directoryName: "UserScope", baseDirectory: tmpDir)
        let globalCache = ShellDiskCache(directoryName: "GlobalScope", baseDirectory: tmpDir)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let keychain = InMemoryKeychain()
        try keychain.setString("acc-123", forKey: "auth.access_token", accessibility: .afterFirstUnlockThisDeviceOnly)
        try keychain.setString("ref-456", forKey: "auth.refresh_token", accessibility: .afterFirstUnlockThisDeviceOnly)

        await userCache.set(Data("user-profile".utf8), forKey: "profile")
        await globalCache.set(Data("theme-dark".utf8), forKey: "theme")

        let hud = SpyHUD()
        let bus = ShellEventBus()
        let eventStream = await bus.subscribe(ShellSessionTerminatedEvent.self)
        var receivedEvents: [ShellSessionTerminatedEvent] = []
        let listenerTask = Task { @MainActor in
            for await event in eventStream {
                receivedEvents.append(event)
                break
            }
        }
        defer { listenerTask.cancel() }

        let session = ShellSession(
            keychain: keychain,
            userCache: userCache,
            hud: hud,
            eventBus: bus
        )
        let module = DummyResettableModule()
        session.registerResettable(module)

        let gen1 = session.activeGeneration()
        let inflightTask = Task<Void, Never> {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
        }
        session.track(task: inflightTask, for: gen1)

        // 1) 触发清算 + 立即重入调用（第二次应被防重入合并忽略）
        let firstAccepted = session.terminate(reason: .tokenRefreshFailed)
        let secondAccepted = session.terminate(reason: .serverUnauthorized)
        XCTAssertTrue(firstAccepted)
        XCTAssertFalse(secondAccepted)
        XCTAssertTrue(inflightTask.isCancelled)
        XCTAssertEqual(session.activeGeneration(), gen1 + 1)

        // 等待异步清理任务完成
        for _ in 0..<50 where receivedEvents.isEmpty {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }

        XCTAssertNil(try keychain.string(forKey: "auth.access_token"))
        XCTAssertNil(try keychain.string(forKey: "auth.refresh_token"))
        let userDataAfter = await userCache.data(forKey: "profile")
        let globalDataAfter = await globalCache.data(forKey: "theme")
        XCTAssertNil(userDataAfter)
        XCTAssertEqual(globalDataAfter, Data("theme-dark".utf8))
        XCTAssertEqual(module.resetCount, 1)
        XCTAssertEqual(hud.hideLoadingCount, 1)
        XCTAssertEqual(hud.toasts.first?.1, .warning)
        XCTAssertEqual(receivedEvents.count, 1)
        XCTAssertEqual(receivedEvents.first?.reason, .tokenRefreshFailed)

        // 2) 代际防脏写：请求发出后会话终止，旧代际响应返回时被丢弃并抛出 .cancelled
        do {
            let _: String = try await session.performSessionBound {
                _ = session.terminate(reason: .manualLogout)
                return "stale-user-data"
            }
            XCTFail("Expected stale response to be rejected with ShellError.cancelled")
        } catch let error as ShellError {
            XCTAssertEqual(error, .cancelled)
        }
    }

    // MARK: - 14. ShellHTTPPingService & ShellPingMonitor

    @MainActor
    func testShellHTTPPingServiceAndMonitor() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Mock401URLProtocol.self]
        let session = URLSession(configuration: config)
        let pingService = ShellHTTPPingService(session: session)
        let healthURL = URL(string: "https://api.coreshell.local/health")!

        // 1) HEAD 204 可达 + RTT 测量
        Mock401URLProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "HEAD")
            let response = HTTPURLResponse(url: request.url!, statusCode: 204, httpVersion: nil, headerFields: nil)!
            return (response, Data())
        }
        let okResult = await pingService.pingOnce(url: healthURL, method: .head, timeout: 3.0)
        XCTAssertTrue(okResult.isReachable)
        XCTAssertEqual(okResult.statusCode, 204)
        XCTAssertNotNil(okResult.latencyMs)
        XCTAssertNil(okResult.errorMessage)

        // 2) 服务端不支持 HEAD 返回 405 -> 不可达且带状态码信息
        Mock401URLProtocol.handler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 405, httpVersion: nil, headerFields: nil)!
            return (response, Data())
        }
        let notAllowed = await pingService.pingOnce(url: healthURL, method: .head, timeout: 3.0)
        XCTAssertFalse(notAllowed.isReachable)
        XCTAssertEqual(notAllowed.statusCode, 405)
        XCTAssertEqual(notAllowed.errorMessage, "服务返回状态码 405")

        // 3) 网络错误（如断网/超时）-> 快速返回不可达
        Mock401URLProtocol.handler = { _ in
            throw URLError(.notConnectedToInternet)
        }
        let offline = await pingService.pingOnce(url: healthURL, method: .get, timeout: 2.0)
        XCTAssertFalse(offline.isReachable)
        XCTAssertNil(offline.statusCode)
        XCTAssertNotNil(offline.errorMessage)

        // 4) ShellHTTPPingService 周期探测：状态翻转去重 + 后台暂停/前台恢复 + 切换节点重置状态
        let statusBox = OSAllocatedUnfairLock(initialState: 200)
        Mock401URLProtocol.handler = { request in
            let code = statusBox.withLock { $0 }
            let response = HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!
            return (response, Data())
        }

        var reachabilityChanges: [Bool] = []
        var sampleCount = 0
        pingService
            .onSampleResult { _ in
                sampleCount += 1
            }
            .onReachabilityChange { reachable, _ in
                reachabilityChanges.append(reachable)
            }
            .startMonitoring(
                url: healthURL,
                method: .head,
                interval: 0.06,
                timeout: 2.0,
                immediateFirstPing: true
            )

        // 等待至少 2 次连续成功采样，但 onReachabilityChange 只应触发 1 次 [true]
        for _ in 0..<40 where sampleCount < 2 {
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertGreaterThanOrEqual(sampleCount, 2)
        XCTAssertEqual(reachabilityChanges, [true])

        // 后端翻转为 503 -> 触发一次 false 状态变化
        statusBox.withLock { $0 = 503 }
        for _ in 0..<40 where reachabilityChanges.count < 2 {
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertEqual(reachabilityChanges, [true, false])

        // 模拟退入后台 -> 停止轮询
        NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        try? await Task.sleep(nanoseconds: 50_000_000)
        let samplesInBackground = sampleCount
        try? await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(sampleCount, samplesInBackground)

        // 模拟回到前台 -> 立即补测并恢复轮询
        statusBox.withLock { $0 = 200 }
        NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        for _ in 0..<40 where reachabilityChanges.count < 3 {
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertEqual(reachabilityChanges, [true, false, true])

        // 切换节点重新调用 startMonitoring -> 重置 lastReachableState 并再次触发初始可达回调
        let backupURL = URL(string: "https://backup.coreshell.local/health")!
        pingService.startMonitoring(url: backupURL, method: .get, interval: 10.0, timeout: 2.0, immediateFirstPing: true)
        for _ in 0..<40 where reachabilityChanges.count < 4 {
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        pingService.stopMonitoring()
        XCTAssertEqual(reachabilityChanges, [true, false, true, true])

        Mock401URLProtocol.handler = nil
    }

    // MARK: - 15. ShellNodeSelector: 多节点并发测速、抖动容差、冷却窗口与自动 Failover

    func testShellNodeSelectorBenchmarkAndNetworkFailover() async throws {
        final class StubPingService: ShellPingService, @unchecked Sendable {
            private let lock = NSLock()
            private var map: [String: ShellPingResult]

            init(_ initial: [String: ShellPingResult]) {
                self.map = initial
            }

            func update(_ newMap: [String: ShellPingResult]) {
                lock.withLock { self.map = newMap }
            }

            func pingOnce(url: URL, method: ShellHTTPMethod, timeout: TimeInterval) async -> ShellPingResult {
                let host = (url.host?.lowercased()).orEmpty
                return lock.withLock {
                    map[host].or(ShellPingResult(isReachable: false, errorMessage: "Not configured"))
                }
            }
        }

        let cnNode = ShellEndpointNode(id: "cn", baseURL: URL(string: "https://cn.coreshell.local")!)
        let sgNode = ShellEndpointNode(id: "sg", baseURL: URL(string: "https://sg.coreshell.local")!)
        let usNode = ShellEndpointNode(id: "us", baseURL: URL(string: "https://us.coreshell.local")!)

        let stubPing = StubPingService([
            "cn.coreshell.local": ShellPingResult(isReachable: true, statusCode: 200, latencyMs: 120),
            "sg.coreshell.local": ShellPingResult(isReachable: true, statusCode: 200, latencyMs: 25),
            "us.coreshell.local": ShellPingResult(isReachable: false, statusCode: 503, latencyMs: 10, errorMessage: "503")
        ])

        let selector = ShellNodeSelector(
            nodes: [cnNode, sgNode, usNode],
            pingService: stubPing,
            switchCooldownSeconds: 30.0,
            jitterMarginMs: 25.0
        )

        // 1) 并发测速选出延迟最低且可达的 sg 节点（自动过滤不可达的 us 节点）
        let benchmarked = await selector.benchmarkAll()
        XCTAssertEqual(benchmarked.count, 3)
        let activeAfterFirst = await selector.currentNode()
        XCTAssertEqual(activeAfterFirst, sgNode)

        // 2) 冷却期内即便 cn 变快也不频繁切线
        stubPing.update([
            "cn.coreshell.local": ShellPingResult(isReachable: true, statusCode: 200, latencyMs: 5),
            "sg.coreshell.local": ShellPingResult(isReachable: true, statusCode: 200, latencyMs: 80),
            "us.coreshell.local": ShellPingResult(isReachable: false, errorMessage: "down")
        ])
        _ = await selector.benchmarkAll()
        let activeDuringCooldown = await selector.currentNode()
        XCTAssertEqual(activeDuringCooldown, sgNode)

        // 3) 若当前活跃节点 sg 变得不可达，则无视冷却期立即切换到可达的 cn
        stubPing.update([
            "cn.coreshell.local": ShellPingResult(isReachable: true, statusCode: 200, latencyMs: 60),
            "sg.coreshell.local": ShellPingResult(isReachable: false, errorMessage: "timeout"),
            "us.coreshell.local": ShellPingResult(isReachable: false, errorMessage: "down")
        ])
        _ = await selector.benchmarkAll()
        let activeAfterOutage = await selector.currentNode()
        XCTAssertEqual(activeAfterOutage, cnNode)

        // 4) 抖动容差测试（无冷却）：差异 10ms < 25ms 不切线，差异 40ms > 25ms 才切线
        let noCooldownSelector = ShellNodeSelector(
            nodes: [cnNode, sgNode],
            pingService: stubPing,
            switchCooldownSeconds: 0,
            jitterMarginMs: 25.0
        )
        stubPing.update([
            "cn.coreshell.local": ShellPingResult(isReachable: true, statusCode: 200, latencyMs: 50),
            "sg.coreshell.local": ShellPingResult(isReachable: true, statusCode: 200, latencyMs: 40)
        ])
        _ = await noCooldownSelector.benchmarkAll()
        let keptWithinJitter = await noCooldownSelector.currentNode()
        XCTAssertEqual(keptWithinJitter, cnNode)

        stubPing.update([
            "cn.coreshell.local": ShellPingResult(isReachable: true, statusCode: 200, latencyMs: 80),
            "sg.coreshell.local": ShellPingResult(isReachable: true, statusCode: 200, latencyMs: 30)
        ])
        _ = await noCooldownSelector.benchmarkAll()
        let switchedBeyondJitter = await noCooldownSelector.currentNode()
        XCTAssertEqual(switchedBeyondJitter, sgNode)

        // 5) DefaultShellNetworkClient 自动 Failover：GET 遇到 503 自动切换备选节点成功；POST 与 401 不切节点
        struct PingEcho: Decodable, Sendable { let host: String }
        struct GetHealthData: ShellEndpoint {
            let path = "/v1/feed"
            let method: ShellHTTPMethod = .get
        }
        struct PostOrder: ShellEndpoint {
            let path = "/v1/order"
            let method: ShellHTTPMethod = .post
        }

        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.protocolClasses = [Mock401URLProtocol.self]
        let mockSession = URLSession(configuration: sessionConfig)

        let visitedHosts = OSAllocatedUnfairLock(initialState: [String]())
        Mock401URLProtocol.handler = { request in
            let host = (request.url?.host).orEmpty
            visitedHosts.withLock { $0.append(host) }
            if host == "sg.coreshell.local" {
                let res = HTTPURLResponse(url: request.url!, statusCode: 503, httpVersion: nil, headerFields: nil)!
                return (res, Data())
            }
            let data = try JSONSerialization.data(withJSONObject: ["host": host])
            let res = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            return (res, data)
        }

        let client = DefaultShellNetworkClient(
            baseURL: cnNode.baseURL,
            session: mockSession,
            responseDecoder: RawJSONDecoder(),
            nodeSelector: noCooldownSelector
        )

        // 当前活跃节点是 sg（返回 503）-> GET 自动 Failover 到 cn 成功
        let echo: PingEcho = try await client.request(GetHealthData())
        XCTAssertEqual(echo.host, "cn.coreshell.local")
        XCTAssertEqual(visitedHosts.withLock { $0 }, ["sg.coreshell.local", "cn.coreshell.local"])

        // 非幂等 POST 遇到 503 不应自动 Failover
        visitedHosts.withLock { $0.removeAll() }
        Mock401URLProtocol.handler = { request in
            let host = (request.url?.host).orEmpty
            visitedHosts.withLock { $0.append(host) }
            let res = HTTPURLResponse(url: request.url!, statusCode: 503, httpVersion: nil, headerFields: nil)!
            return (res, Data())
        }
        do {
            let _: PingEcho = try await client.request(PostOrder())
            XCTFail("Expected POST 503 to fail without failover")
        } catch let err as ShellError {
            XCTAssertEqual(err, .server(statusCode: 503))
            XCTAssertEqual(visitedHosts.withLock { $0 }.count, 1)
        }

        // GET 遇到 401 鉴权错误也不应触发 Failover
        visitedHosts.withLock { $0.removeAll() }
        Mock401URLProtocol.handler = { request in
            let host = (request.url?.host).orEmpty
            visitedHosts.withLock { $0.append(host) }
            let res = HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!
            return (res, Data())
        }
        do {
            let _: PingEcho = try await client.request(GetHealthData())
            XCTFail("Expected GET 401 to throw unauthorized without failover")
        } catch let err as ShellError {
            XCTAssertEqual(err, .unauthorized)
            XCTAssertEqual(visitedHosts.withLock { $0 }.count, 1)
        }

        Mock401URLProtocol.handler = nil
    }

    // MARK: - 16. ShellIdempotencyMode: 幂等策略判定与 Idempotency-Key 自动透传

    func testShellEndpointIdempotencyModesAndHeaderInjection() async throws {
        struct Echo: Decodable, Sendable {
            let host: String
            let key: String
        }

        struct FlexibleEndpoint: ShellEndpoint {
            let path: String
            let method: ShellHTTPMethod
            let baseURLOverride: URL?
            let customMode: ShellIdempotencyMode?

            var idempotencyMode: ShellIdempotencyMode {
                if let customMode { return customMode }
                switch method {
                case .get, .head, .options: return .safeMethodOnly
                case .post, .put, .patch, .delete: return .neverFailover()
                }
            }
        }

        // 1) 策略默认值与 baseURLOverride 约束
        let defaultGet = FlexibleEndpoint(path: "/v1/items", method: .get, baseURLOverride: nil, customMode: nil)
        let defaultOptions = FlexibleEndpoint(path: "/v1/items", method: .options, baseURLOverride: nil, customMode: nil)
        let defaultPost = FlexibleEndpoint(path: "/v1/orders", method: .post, baseURLOverride: nil, customMode: nil)
        let overriddenGet = FlexibleEndpoint(
            path: "/v1/items",
            method: .get,
            baseURLOverride: URL(string: "https://fixed.coreshell.local")!,
            customMode: .alwaysAllowFailover(idempotencyKey: "fixed-key")
        )

        XCTAssertTrue(defaultGet.canAutoFailover)
        XCTAssertTrue(defaultOptions.canAutoFailover)
        XCTAssertFalse(defaultPost.canAutoFailover)
        XCTAssertFalse(overriddenGet.canAutoFailover)
        XCTAssertEqual(overriddenGet.resolvedIdempotencyKey, "fixed-key")

        // 2) .alwaysAllowFailover(idempotencyKey:) 在 503 自动切换节点时透传同一个 Idempotency-Key
        let primary = ShellEndpointNode(id: "p1", baseURL: URL(string: "https://p1.coreshell.local")!)
        let backup = ShellEndpointNode(id: "p2", baseURL: URL(string: "https://p2.coreshell.local")!)
        let selector = ShellNodeSelector(nodes: [primary, backup])

        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.protocolClasses = [Mock401URLProtocol.self]
        let mockSession = URLSession(configuration: sessionConfig)

        let captured = OSAllocatedUnfairLock(initialState: [(String, String)]())
        Mock401URLProtocol.handler = { request in
            let host = (request.url?.host).orEmpty
            let key = request.value(forHTTPHeaderField: "Idempotency-Key").orEmpty
            captured.withLock { $0.append((host, key)) }
            if host == "p1.coreshell.local" {
                let res = HTTPURLResponse(url: request.url!, statusCode: 503, httpVersion: nil, headerFields: nil)!
                return (res, Data())
            }
            let data = try JSONSerialization.data(withJSONObject: ["host": host, "key": key])
            let res = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            return (res, data)
        }

        let client = DefaultShellNetworkClient(
            baseURL: primary.baseURL,
            session: mockSession,
            responseDecoder: RawJSONDecoder(),
            nodeSelector: selector
        )

        let idempotentPost = FlexibleEndpoint(
            path: "/v1/sync",
            method: .post,
            baseURLOverride: nil,
            customMode: .alwaysAllowFailover(idempotencyKey: "idemp-sync-002")
        )
        let echo: Echo = try await client.request(idempotentPost)
        XCTAssertEqual(echo.host, "p2.coreshell.local")
        XCTAssertEqual(echo.key, "idemp-sync-002")
        let records = captured.withLock { $0 }
        XCTAssertEqual(records.count, 2)
        XCTAssertEqual(records[0].1, "idemp-sync-002")
        XCTAssertEqual(records[1].1, "idemp-sync-002")

        // 3) .neverFailover(idempotencyKey:) 注入幂等键但绝不跨节点 Failover
        captured.withLock { $0.removeAll() }
        Mock401URLProtocol.handler = { request in
            let host = (request.url?.host).orEmpty
            let key = request.value(forHTTPHeaderField: "Idempotency-Key").orEmpty
            captured.withLock { $0.append((host, key)) }
            let res = HTTPURLResponse(url: request.url!, statusCode: 503, httpVersion: nil, headerFields: nil)!
            return (res, Data())
        }

        let createOrder = FlexibleEndpoint(
            path: "/v1/orders",
            method: .post,
            baseURLOverride: nil,
            customMode: .neverFailover(idempotencyKey: "order-token-001")
        )
        do {
            let _: Echo = try await client.request(createOrder)
            XCTFail("Expected neverFailover POST to fail without switching nodes")
        } catch let err as ShellError {
            XCTAssertEqual(err, .server(statusCode: 503))
            let orderRecords = captured.withLock { $0 }
            XCTAssertEqual(orderRecords.count, 1)
            XCTAssertEqual(orderRecords[0].1, "order-token-001")
        }

        Mock401URLProtocol.handler = nil
    }

    // MARK: - 17. ShellFailureMapper, ShellToastDeduplicator & ShellFailurePresenter

    @MainActor
    func testShellFailurePresentationDeduplicationAndRouting() async {
        // 1) 写操作超时 -> 克制文案 + 建议查看最新记录（不武断提示“提交失败”）
        let writeTimeout = ShellFailureMapper.makePresentation(
            from: URLError(.timedOut),
            isWriteOperation: true,
            hasExistingContent: true
        )
        XCTAssertEqual(writeTimeout.title, "处理超时")
        XCTAssertEqual(writeTimeout.suggestedAction, .inspectExistingRecord(title: "查看最新记录"))
        XCTAssertTrue(writeTimeout.message.contains("可能正在处理中"))

        // 2) 写操作断网 -> 强调填写内容已保留
        let writeOffline = ShellFailureMapper.makePresentation(
            from: ShellError.networkUnavailable,
            isWriteOperation: true,
            hasExistingContent: false
        )
        XCTAssertEqual(writeOffline.title, "提交未完成")
        XCTAssertEqual(writeOffline.suggestedAction, .retry)
        XCTAssertTrue(writeOffline.message.contains("已保留"))

        // 3) 读操作（已有数据 vs 首屏无数据）+ 504 网关超时
        let readWithContent = ShellFailureMapper.makePresentation(
            from: ShellError.server(statusCode: 504),
            isWriteOperation: false,
            hasExistingContent: true
        )
        XCTAssertTrue(readWithContent.message.contains("已加载内容"))

        let readEmpty = ShellFailureMapper.makePresentation(
            from: ShellError.timeout,
            isWriteOperation: false,
            hasExistingContent: false
        )
        XCTAssertEqual(readEmpty.title, "加载失败")
        XCTAssertEqual(readEmpty.actionTitle, "重新加载")

        // 4) Toast 短窗口去重（1.5s 内相同文案只弹 1 次）
        let dedup = ShellToastDeduplicator(cooldown: 1.5)
        let t0 = Date(timeIntervalSince1970: 1_000)
        let firstAllowed = await dedup.shouldShow("网络较慢", now: t0)
        let secondBlocked = await dedup.shouldShow("网络较慢", now: t0.addingTimeInterval(0.5))
        let thirdAllowedAfterCooldown = await dedup.shouldShow("网络较慢", now: t0.addingTimeInterval(1.6))
        XCTAssertTrue(firstAllowed)
        XCTAssertFalse(secondBlocked)
        XCTAssertTrue(thirdAllowedAfterCooldown)

        // 5) ShellFailurePresenter 分流：首屏无数据走 inline 错误态（不弹 Toast）；有数据时多接口并发超时仅弹 1 条去重 Toast
        final class RecordingHUD: ShellHUDProtocol, @unchecked Sendable {
            private let lock = NSLock()
            var messages: [String] = []
            @MainActor func toast(_ message: String, style: ShellToastStyle, duration: TimeInterval) {
                lock.withLock { messages.append(message) }
            }
            @MainActor func showLoading(_ message: String?) {}
            @MainActor func hideLoading() {}
            @MainActor func alert(title: String, message: String?, confirmTitle: String, onConfirm: (@MainActor () -> Void)?) {}
            @MainActor func sheet(_ viewController: UIViewController, detents: [UISheetPresentationController.Detent]) {}
        }

        let spyHUD = RecordingHUD()
        let presenterDedup = ShellToastDeduplicator(cooldown: 1.5)
        var inlineCaptured: ShellFailurePresentation?

        ShellFailurePresenter.present(
            error: ShellError.timeout,
            isWriteOperation: false,
            hasExistingContent: false,
            deduplicator: presenterDedup,
            hud: spyHUD
        ) { presentation in
            inlineCaptured = presentation
        }
        XCTAssertEqual(inlineCaptured?.title, "加载失败")
        XCTAssertTrue(spyHUD.messages.isEmpty)

        // 模拟同一页面 3 个接口同时刷新超时 -> 去重后仅弹 1 条 Toast
        for _ in 0..<3 {
            ShellFailurePresenter.present(
                error: ShellError.timeout,
                isWriteOperation: false,
                hasExistingContent: true,
                deduplicator: presenterDedup,
                hud: spyHUD
            )
        }
        for _ in 0..<20 where spyHUD.messages.isEmpty {
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(spyHUD.messages.count, 1)
    }

    #if DEBUG
    // MARK: - 18. ShellNetworkDiagnosticsStore & ShellNetworkDebugViewController (DEBUG Only)

    @MainActor
    func testShellNetworkDiagnosticsStoreAndDebugPanel() async {
        final class FastStubPing: ShellPingService, @unchecked Sendable {
            func pingOnce(url: URL, method: ShellHTTPMethod, timeout: TimeInterval) async -> ShellPingResult {
                ShellPingResult(isReachable: true, statusCode: 200, latencyMs: 18.5)
            }
        }

        let store = ShellNetworkDiagnosticsStore(maxErrorCount: 10)
        let node = ShellEndpointNode(id: "edge-cn", baseURL: URL(string: "https://edge-cn.coreshell.local")!)
        let selector = ShellNodeSelector(nodes: [node], pingService: FastStubPing())

        // 1) 记录 12 条错误，验证保留最新 10 条且按倒序排列
        for i in 1...12 {
            await store.recordError(
                ShellNetworkErrorRecord(
                    endpointPath: "/v1/task/\(i)",
                    baseURL: node.baseURL.absoluteString,
                    code: 504,
                    message: "Timeout #\(i)"
                )
            )
        }
        let initialSnap = await store.snapshot(activeBaseURL: node.baseURL)
        XCTAssertEqual(initialSnap.recentErrors.count, 10)
        XCTAssertEqual(initialSnap.recentErrors.first?.endpointPath, "/v1/task/12")
        XCTAssertEqual(initialSnap.recentErrors.last?.endpointPath, "/v1/task/3")

        // 2) 实例化诊断面板并触发“立即测速”与“清空错误”
        let debugVC = ShellNetworkDebugViewController(
            nodeSelector: selector,
            fallbackBaseURL: node.baseURL,
            store: store
        )
        debugVC.loadViewIfNeeded()

        debugVC.didTapBenchmark()
        for _ in 0..<40 where !debugVC.benchmarkButton.isEnabled || !(debugVC.textView.text.orEmpty.contains("18.5 ms")) {
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertTrue(debugVC.benchmarkButton.isEnabled)
        XCTAssertEqual(debugVC.benchmarkButton.title(for: .normal), "立即测速")
        XCTAssertTrue(debugVC.summaryLabel.text.orEmpty.contains("18.5 ms"))
        XCTAssertTrue(debugVC.textView.text.orEmpty.contains("edge-cn"))

        debugVC.didTapClearErrors()
        for _ in 0..<40 where !debugVC.textView.text.orEmpty.contains("暂无网络错误") {
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertTrue(debugVC.summaryLabel.text.orEmpty.contains("错误总数: 0"))
        XCTAssertTrue(debugVC.textView.text.orEmpty.contains("暂无网络错误"))

        // 3) 手动切换节点与请求耗时统计汇总（平均/峰值 + 最近 10 条展示）
        let backupNode = ShellEndpointNode(id: "edge-sg", baseURL: URL(string: "https://edge-sg.coreshell.local")!)
        let multiSelector = ShellNodeSelector(nodes: [node, backupNode], pingService: FastStubPing())
        let candidates = await multiSelector.availableNodes()
        XCTAssertEqual(candidates.count, 2)

        await multiSelector.selectNode(backupNode)
        let activeAfterManualSwitch = await multiSelector.currentNode()
        XCTAssertEqual(activeAfterManualSwitch, backupNode)

        await store.recordRequestTiming(
            ShellRequestTimingRecord(endpointPath: "/v1/feed", baseURL: backupNode.baseURL.absoluteString, durationMs: 40, statusCode: 200, succeeded: true)
        )
        await store.recordRequestTiming(
            ShellRequestTimingRecord(endpointPath: "/v1/pay", baseURL: backupNode.baseURL.absoluteString, durationMs: 120, statusCode: 503, succeeded: false)
        )
        let stats = await store.timingStats()
        XCTAssertEqual(stats.sampleCount, 2)
        XCTAssertEqual(stats.averageDurationMs, 80)
        XCTAssertEqual(stats.maxDurationMs, 120)
        XCTAssertEqual(stats.recentRecords.first?.endpointPath, "/v1/pay")

        let multiDebugVC = ShellNetworkDebugViewController(
            nodeSelector: multiSelector,
            fallbackBaseURL: node.baseURL,
            store: store
        )
        multiDebugVC.loadViewIfNeeded()
        multiDebugVC.didTapBenchmark()
        for _ in 0..<40 where !multiDebugVC.benchmarkButton.isEnabled || !(multiDebugVC.textView.text.orEmpty.contains("[edge-sg] [当前]")) {
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertTrue(multiDebugVC.summaryLabel.text.orEmpty.contains("均 80.0 ms / 峰 120.0 ms"))
        XCTAssertTrue(multiDebugVC.summaryLabel.text.orEmpty.contains("https://edge-sg.coreshell.local"))
        XCTAssertTrue(multiDebugVC.textView.text.orEmpty.contains("[edge-sg] [当前]"))
        XCTAssertTrue(multiDebugVC.textView.text.orEmpty.contains("ERR(503)"))
        XCTAssertTrue(multiDebugVC.textView.text.orEmpty.contains("[OK]"))
    }

    @MainActor
    func testShellDebugWindowShakePresentationAndDuplicateGuard() async {
        let node = ShellEndpointNode(id: "edge-shake", baseURL: URL(string: "https://shake.coreshell.local")!)
        let selector = ShellNodeSelector(nodes: [node])

        let window = ShellDebugWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let rootVC = UIViewController()
        let nav = UINavigationController(rootViewController: rootVC)
        window.rootViewController = nav

        // 1) 未注入 nodeSelector / fallbackBaseURL 时安全跳过
        XCTAssertFalse(window.presentNetworkDebugPanelIfNeeded(animated: false))
        XCTAssertTrue(ShellDebugWindow.topMostViewController(from: window.rootViewController) === rootVC)

        // 2) 注入后，若顶层已是 ShellNetworkDebugViewController（无论直接还是包裹在 UINavigationController 中）必须拦截防叠加
        window.nodeSelector = selector
        window.fallbackBaseURL = node.baseURL

        let existingDebugVC = ShellNetworkDebugViewController(nodeSelector: selector, fallbackBaseURL: node.baseURL)
        window.rootViewController = UINavigationController(rootViewController: existingDebugVC)
        XCTAssertTrue(ShellDebugWindow.topMostViewController(from: window.rootViewController) is ShellNetworkDebugViewController)
        XCTAssertFalse(window.presentNetworkDebugPanelIfNeeded(animated: false))

        window.rootViewController = existingDebugVC
        XCTAssertFalse(window.presentNetworkDebugPanelIfNeeded(animated: false))
    }

    func testNetworkDeferDiagnosticsFailoverSingleAttemptAttribution() async throws {
        struct FeedResp: Decodable, Sendable { let host: String }
        struct FeedEndpoint: ShellEndpoint {
            let path = "/v1/feed"
            let method: ShellHTTPMethod = .get
        }

        await ShellNetworkDiagnosticsStore.shared.resetAll()

        let nodeA = ShellEndpointNode(id: "a", baseURL: URL(string: "https://fail-a.coreshell.local")!)
        let nodeB = ShellEndpointNode(id: "b", baseURL: URL(string: "https://ok-b.coreshell.local")!)
        let selector = ShellNodeSelector(nodes: [nodeA, nodeB])

        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.protocolClasses = [Mock401URLProtocol.self]
        let mockSession = URLSession(configuration: sessionConfig)

        Mock401URLProtocol.handler = { request in
            let host = (request.url?.host).orEmpty
            if host == "fail-a.coreshell.local" {
                let res = HTTPURLResponse(url: request.url!, statusCode: 503, httpVersion: nil, headerFields: nil)!
                return (res, Data())
            }
            let data = try JSONSerialization.data(withJSONObject: ["host": host])
            let res = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            return (res, data)
        }

        let client = DefaultShellNetworkClient(
            baseURL: nodeA.baseURL,
            session: mockSession,
            responseDecoder: RawJSONDecoder(),
            nodeSelector: selector
        )

        let resp: FeedResp = try await client.request(FeedEndpoint())
        XCTAssertEqual(resp.host, "ok-b.coreshell.local")

        // 等待 defer 中的异步上报写入 DiagnosticsStore
        var stats = await ShellNetworkDiagnosticsStore.shared.timingStats()
        for _ in 0..<40 where stats.sampleCount < 2 {
            try? await Task.sleep(nanoseconds: 20_000_000)
            stats = await ShellNetworkDiagnosticsStore.shared.timingStats()
        }

        let feedRecords = stats.recentRecords.filter { $0.endpointPath == "/v1/feed" }
        XCTAssertEqual(feedRecords.count, 2)
        XCTAssertTrue(feedRecords.contains { $0.baseURL == nodeA.baseURL.absoluteString && $0.statusCode == 503 && !$0.succeeded })
        XCTAssertTrue(feedRecords.contains { $0.baseURL == nodeB.baseURL.absoluteString && $0.statusCode == 200 && $0.succeeded })

        let snap = await ShellNetworkDiagnosticsStore.shared.snapshot(activeBaseURL: nodeB.baseURL)
        XCTAssertTrue(snap.recentErrors.contains { $0.baseURL == nodeA.baseURL.absoluteString && $0.code == 503 })

        Mock401URLProtocol.handler = nil
    }

    // MARK: - 19. 全能调试中心套件单元测试 (DEBUG Only)

    func testDebugLogStoreAndNetworkFaultInjectorAndCURL() async throws {
        // 1) ShellDebugLogStore: 脱敏、过滤与容量上限
        let logStore = ShellDebugLogStore(maxCount: 5)
        for i in 1...7 {
            await logStore.append(level: .info, category: "Net", message: "msg-\(i)")
        }
        await logStore.append(level: .error, category: "Auth", message: "secret-token-123", isSensitive: true)

        let allLogs = await logStore.query(minLevel: .debug)
        XCTAssertEqual(allLogs.count, 5)
        XCTAssertEqual(allLogs.first?.message, "[REDACTED]")
        let errorsOnly = await logStore.query(minLevel: .error, keyword: "auth")
        XCTAssertEqual(errorsOnly.count, 1)

        // 2) ShellNetworkFaultInjector: Mock JSON / 强制超时 / 精准 pathPrefix
        struct MockResp: Decodable, Sendable { let ok: Bool }
        struct MockEP: ShellEndpoint {
            let path: String
            let method: ShellHTTPMethod = .get
        }

        let client = DefaultShellNetworkClient(
            baseURL: URL(string: "https://fault.coreshell.local")!,
            responseDecoder: RawJSONDecoder()
        )

        await ShellNetworkFaultInjector.shared.setMode(
            .mockResponse(statusCode: 200, jsonBody: "{\"ok\":true}"),
            pathPrefix: "/v1/mock"
        )
        let mocked: MockResp = try await client.request(MockEP(path: "/v1/mock/ping"))
        XCTAssertTrue(mocked.ok)

        await ShellNetworkFaultInjector.shared.setMode(.forceTimeout, pathPrefix: "/v1/timeout")
        do {
            let _: MockResp = try await client.request(MockEP(path: "/v1/timeout/check"))
            XCTFail("Expected injected timeout error")
        } catch let err as ShellError {
            XCTAssertEqual(err, .timeout)
        }
        await ShellNetworkFaultInjector.shared.reset()

        // 3) ShellCURLBuilder 自动脱敏 Authorization
        var req = URLRequest(url: URL(string: "https://api.coreshell.local/v1/test")!)
        req.httpMethod = "POST"
        req.setValue("Bearer super-secret-jwt", forHTTPHeaderField: "Authorization")
        req.httpBody = Data("{\"a\":1}".utf8)
        let curl = ShellCURLBuilder.build(from: req)
        XCTAssertTrue(curl.contains("curl -X POST"))
        XCTAssertTrue(curl.contains("Bearer <REDACTED>"))
        XCTAssertFalse(curl.contains("super-secret-jwt"))
        XCTAssertTrue(curl.contains("{\"a\":1}"))
    }

    @MainActor
    func testViewDebuggerPerformanceSandboxAndDebugHub() async throws {
        // 1) ShellViewDebugger: 线框无损还原 + 视图检查 + 层级树过滤 + 像素取色 + 暗黑切换
        let debugger = ShellViewDebugger()
        let root = UIView(frame: CGRect(x: 0, y: 0, width: 200, height: 200))
        root.backgroundColor = .red
        let child = UIView(frame: CGRect(x: 10, y: 10, width: 80, height: 40))
        child.accessibilityIdentifier = "pay_button"
        child.layer.borderWidth = 2.5
        child.layer.borderColor = UIColor.green.cgColor
        root.addSubview(child)

        debugger.setWireframeEnabled(true, in: root)
        XCTAssertTrue(debugger.isWireframeEnabled)
        XCTAssertNotEqual(child.layer.borderWidth, 2.5)

        debugger.setWireframeEnabled(false, in: root)
        XCTAssertFalse(debugger.isWireframeEnabled)
        XCTAssertEqual(child.layer.borderWidth, 2.5)

        let snap = debugger.inspect(view: child)
        XCTAssertEqual(snap.accessibilityIdentifier, "pay_button")
        XCTAssertTrue(snap.formattedSummary.contains("pay_button"))

        let filteredTree = debugger.dumpHierarchy(from: root, filter: "pay_button")
        XCTAssertTrue(filteredTree.contains("#pay_button"))

        let colorSample = debugger.sampleColor(at: CGPoint(x: 150, y: 150), in: root)
        XCTAssertEqual(colorSample.hex, "#FF0000")

        let win = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        debugger.setInterfaceStyle(.dark, in: win)
        XCTAssertEqual(win.overrideUserInterfaceStyle, .dark)

        // 2) ShellPerformanceMonitor & ShellPerformanceStore
        XCTAssertGreaterThan(ShellPerformanceMonitor.currentMemoryFootprintMB(), 0)
        XCTAssertGreaterThanOrEqual(ShellPerformanceMonitor.currentCPUUsagePercent(), 0)

        let perfStore = ShellPerformanceStore(maxHitchCount: 2)
        await perfStore.recordHitch(durationMs: 310)
        await perfStore.recordHitch(durationMs: 420)
        await perfStore.recordHitch(durationMs: 530)
        let hitches = await perfStore.recentHitches()
        XCTAssertEqual(hitches.count, 2)
        XCTAssertEqual(hitches.first?.durationMs, 530)

        await perfStore.recordLaunchTask(identifier: "init-db", durationMs: 12.4, succeeded: true)
        let launches = await perfStore.launchTaskRecords()
        XCTAssertEqual(launches.count, 1)

        // 3) ShellSandboxFileItem 目录列表排序与大小格式化
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("SandboxBrowserTest-\(UUID().uuidString)")
        let subDir = tmpDir.appendingPathComponent("SubFolder", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: tmpDir.appendingPathComponent("a.txt"))
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let listed = ShellSandboxFileItem.listItems(in: tmpDir)
        XCTAssertEqual(listed.count, 2)
        XCTAssertTrue(listed[0].isDirectory)
        XCTAssertEqual(listed[1].name, "a.txt")
        XCTAssertEqual(ShellSandboxFileItem.formatBytes(2048), "2.0 KB")

        // 4) 按接口路径聚合耗时 + 报告导出 + ShellDebugHubViewController 6 Tab 切换与插件注册
        let netStore = ShellNetworkDiagnosticsStore()
        await netStore.recordRequestTiming(ShellRequestTimingRecord(endpointPath: "/v1/feed", baseURL: "https://a.local", durationMs: 30, statusCode: 200, succeeded: true))
        await netStore.recordRequestTiming(ShellRequestTimingRecord(endpointPath: "/v1/feed", baseURL: "https://a.local", durationMs: 90, statusCode: 503, succeeded: false))
        await netStore.recordRequestTiming(ShellRequestTimingRecord(endpointPath: "/v1/user", baseURL: "https://a.local", durationMs: 20, statusCode: 200, succeeded: true))

        let summaries = await netStore.timingSummariesByPath()
        XCTAssertEqual(summaries.count, 2)
        XCTAssertEqual(summaries.first?.endpointPath, "/v1/feed")
        XCTAssertEqual(summaries.first?.count, 2)
        XCTAssertEqual(summaries.first?.averageMs, 60)
        XCTAssertEqual(summaries.first?.maxMs, 90)
        XCTAssertEqual(summaries.first?.failureCount, 1)

        let reportText = await netStore.exportReportText(activeBaseURL: URL(string: "https://a.local")!)
        XCTAssertTrue(reportText.contains("=== CoreShell 网络诊断报告 ==="))
        XCTAssertTrue(reportText.contains("/v1/feed"))

        var customActionTriggered = false
        ShellDebugHub.shared.registerAction(id: "test.fill", title: "填充测试账号") {
            customActionTriggered = true
        }
        defer { ShellDebugHub.shared.unregisterAction(id: "test.fill") }

        let hubVC = ShellDebugHubViewController(networkStore: netStore, performanceStore: perfStore)
        hubVC.loadViewIfNeeded()
        for tab in ShellDebugHubViewController.Tab.allCases {
            hubVC.selectTab(tab)
            XCTAssertEqual(hubVC.activeTab, tab)
        }
        ShellDebugHub.shared.registeredActions().first(where: { $0.id == "test.fill" })?.handler()
        XCTAssertTrue(customActionTriggered)

        let fullReport = await hubVC.buildFullDiagnosticsReport()
        XCTAssertTrue(fullReport.contains("[实时性能]"))
    }
    #endif

    // MARK: - 20. ShellPersistentLogStore & ShellLogUploader (沙盒永久日志 + 手动上传)

    func testPersistentLogStoreRetentionAndManualUpload() async throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("PersistentLogs-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = ShellPersistentLogStore(directoryName: "Logs", baseDirectory: tmpDir)
        let isExcluded = await store.isExcludedFromBackup()
        XCTAssertTrue(isExcluded)

        let day1 = Date(timeIntervalSince1970: 1_765_000_000)
        let day2 = day1.addingTimeInterval(86_400)

        await store.append(level: .info, category: "Boot", message: "app-launched", timestamp: day1)
        await store.append(level: .error, category: "Auth", message: "raw-password-999", isSensitive: true, timestamp: day2)
        await store.append(level: .warning, category: "Net", message: "slow-gateway", timestamp: day2)

        // 模拟 App 重启：用新实例指向同一沙盒目录，历史日志永久保留
        let reopenedStore = ShellPersistentLogStore(directoryName: "Logs", baseDirectory: tmpDir)
        let files = await reopenedStore.logFiles()
        XCTAssertEqual(files.count, 2)
        let totalBytes = await reopenedStore.totalStorageBytes()
        XCTAssertGreaterThan(totalBytes, 0)

        let combinedText = await reopenedStore.readAllLogs()
        XCTAssertTrue(combinedText.contains("app-launched"))
        XCTAssertTrue(combinedText.contains("slow-gateway"))
        XCTAssertTrue(combinedText.contains("[REDACTED]"))
        XCTAssertFalse(combinedText.contains("raw-password-999"))

        // 手动 multipart/form-data 上传验证
        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.protocolClasses = [Mock401URLProtocol.self]
        let mockSession = URLSession(configuration: sessionConfig)

        let uploadedCapture = OSAllocatedUnfairLock(initialState: (method: "", contentType: "", token: "", body: ""))
        Mock401URLProtocol.handler = { request in
            let bodyStr = request.httpBody.flatMap { String(data: $0, encoding: .utf8) }.orEmpty
            uploadedCapture.withLock {
                $0 = (
                    method: (request.httpMethod).orEmpty,
                    contentType: request.value(forHTTPHeaderField: "Content-Type").orEmpty,
                    token: request.value(forHTTPHeaderField: "X-Log-Token").orEmpty,
                    body: bodyStr
                )
            }
            let res = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (res, Data("{\"uploaded\":true}".utf8))
        }

        let uploader = ShellLogUploader(store: reopenedStore, session: mockSession)
        let uploadURL = URL(string: "https://logs.coreshell.local/v1/upload")!
        await uploader.configure(endpointURL: uploadURL, headers: ["X-Log-Token": "upload-key-1"])

        let result = try await uploader.uploadAllLogs(extraMetadata: ["ticketId": "INC-42"])
        XCTAssertEqual(result.statusCode, 200)
        XCTAssertGreaterThan(result.byteSize, 0)
        XCTAssertEqual(result.responseBody, "{\"uploaded\":true}")

        let snapshot = uploadedCapture.withLock { $0 }
        XCTAssertEqual(snapshot.method, "POST")
        XCTAssertTrue(snapshot.contentType.hasPrefix("multipart/form-data; boundary="))
        XCTAssertEqual(snapshot.token, "upload-key-1")
        XCTAssertTrue(snapshot.body.contains("INC-42"))
        XCTAssertTrue(snapshot.body.contains("app-launched"))
        XCTAssertTrue(snapshot.body.contains("slow-gateway"))
        XCTAssertFalse(snapshot.body.contains("raw-password-999"))

        Mock401URLProtocol.handler = nil
    }

    // MARK: - 21. 通用增强模块: ShellTextEncoding, ShellTextPaginator, ShellSpeechSynthesizer, ShellBatchDownloader

    @MainActor
    func testGenericTextEncodingPaginatorSpeechAndBatchDownloader() async throws {
        // 1) ShellTextEncoding: UTF-8 BOM & GBK 自动识别解码
        let sample = "追书神器：测试中文编码自动探测"
        let gbkData = try XCTUnwrap(ShellTextEncoding.encode(sample, as: .gbk))
        XCTAssertEqual(ShellTextEncoding.decode(gbkData, preferred: .auto), sample)

        var bomUTF8 = Data([0xEF, 0xBB, 0xBF])
        bomUTF8.append(Data(sample.utf8))
        XCTAssertEqual(ShellTextEncoding.decode(bomUTF8, preferred: .auto), sample)

        // 2) ShellTextPaginator: 长文本精确多页切分与全文无损拼接
        let longText = Array(repeating: "这是一段用于测试 CoreText 长文本精确分页排版引擎的中文段落，包含标点与换行。\n", count: 40).joined()
        let pages = ShellTextPaginator.paginate(
            text: longText,
            containerSize: CGSize(width: 300, height: 420),
            typography: ShellTextTypography(fontSize: 18, lineSpacing: 8)
        )
        XCTAssertGreaterThan(pages.count, 1)
        XCTAssertEqual(pages.map(\.text).joined(), longText.trimmingCharacters(in: .whitespacesAndNewlines))

        // 3) ShellSpeechSynthesizer: 状态初始化与安全停止
        let speech = ShellSpeechSynthesizer()
        XCTAssertEqual(speech.state, .idle)
        speech.stop()
        XCTAssertEqual(speech.state, .idle)

        // 4) ShellBatchDownloader: 并发上限控制 + 成功/失败统计
        let downloader = ShellBatchDownloader(maxConcurrentTasks: 2)
        let activeCounter = OSAllocatedUnfairLock(initialState: (current: 0, peak: 0))
        let progress = await downloader.run(items: Array(1...6)) { item in
            activeCounter.withLock {
                $0.current += 1
                $0.peak = max($0.peak, $0.current)
            }
            try await Task.sleep(nanoseconds: 20_000_000)
            activeCounter.withLock { $0.current -= 1 }
            if item == 4 {
                throw ShellError.timeout
            }
        }
        XCTAssertEqual(progress.total, 6)
        XCTAssertEqual(progress.completed, 5)
        XCTAssertEqual(progress.failed, 1)
        XCTAssertEqual(progress.fractionCompleted, 1.0)
        XCTAssertLessThanOrEqual(activeCounter.withLock { $0.peak }, 2)
    }
}

private final class Mock401URLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        var copy = request
        if copy.httpBody == nil, let stream = request.httpBodyStream {
            stream.open()
            var data = Data()
            let bufferSize = 1024
            let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
            defer {
                buffer.deallocate()
                stream.close()
            }
            while stream.hasBytesAvailable {
                let read = stream.read(buffer, maxLength: bufferSize)
                if read > 0 { data.append(buffer, count: read) } else { break }
            }
            copy.httpBody = data
        }
        do {
            let (response, data) = try handler(copy)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
