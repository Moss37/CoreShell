import CoreShell
import CryptoKit
import UIKit

/// Tab 5：企业级基础架构全量交互演示实验室（覆盖 P0 / P1 / P2 全部新增能力）
@MainActor
public final class ShowcaseEnterpriseLabViewController: UIViewController {
    public let scroll = ShellScrollStack(spacing: ShellMetrics.md)

    public let diagnosticsLabel = ShellLabel(style: .caption, color: .textSecondary)
    public let featureFlagsLabel = ShellLabel(style: .caption, color: .textSecondary)
    public let securityLabel = ShellLabel(style: .caption, color: .textSecondary)
    public let updateLabel = ShellLabel(style: .caption, color: .textSecondary)
    public let databaseLabel = ShellLabel(style: .caption, color: .textSecondary)
    public let realtimeLabel = ShellLabel(style: .caption, color: .textSecondary)
    public let tenantL10nLabel = ShellLabel(style: .caption, color: .textSecondary)
    public let hybridAdaptiveLabel = ShellLabel(style: .caption, color: .textSecondary)

    private let demoSuiteName: String
    private let demoKV: UserDefaultsKVStorage
    private let flagService: ShellFeatureFlagService
    private let tenantManager: ShellTenantManager
    private let l10nManager: ShellLocalizationManager
    private let deepLinkManager: ShellDeferredDeepLinkManager
    private var isDebugOverrideOn = false
    private var currentLanguageIndex = 0
    private var isTenantBActive = false

    public init(suiteName: String = "com.enterprise.coreshell.showcase.enterprise_lab") {
        self.demoSuiteName = suiteName
        let kv = UserDefaultsKVStorage(suiteName: suiteName)
        self.demoKV = kv
        self.flagService = ShellFeatureFlagService(storage: kv, bucketIdentifier: "showcase_user_01")
        self.tenantManager = ShellTenantManager(storage: kv, eventBus: ShellEventBus())
        self.l10nManager = ShellLocalizationManager(storage: kv, eventBus: ShellEventBus())
        self.deepLinkManager = ShellDeferredDeepLinkManager(storage: kv)
        super.init(nibName: nil, bundle: nil)

        l10nManager.registerStringPack(["greeting": "欢迎使用 CoreShell 企业底座（%@）"], for: .zhHans)
        l10nManager.registerStringPack(["greeting": "Welcome to CoreShell Enterprise (%@)"], for: .en)
        l10nManager.registerStringPack(["greeting": "مرحباً بك في CoreShell (%@)"], for: .ar)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "企业底座实验室"
        view.backgroundColor = ShellColor.bgCanvas.uiColor

        view.addSubview(scroll)
        scroll.shell.pinEdges(to: view.safeAreaLayoutGuide)

        setupDiagnosticsCard()
        setupFeatureFlagCard()
        setupSecurityCard()
        setupUpdateAndMaintenanceCard()
        setupDatabaseCard()
        setupRealtimeAndOutboxCard()
        setupTenantAndL10nCard()
        setupHybridAndAdaptiveCard()
    }

    // MARK: - P0.1: 生产诊断与 FOOM

    private func setupDiagnosticsCard() {
        let card = makeCard(
            title: "P0.1 生产诊断 / MetricKit / FOOM",
            resultLabel: diagnosticsLabel,
            initialText: "点击演示面包屑记录、MetricKit 启动与前台 OOM 启发式检测。"
        )
        let runBtn = ShellButton("执行生产诊断与 FOOM 模拟", variant: .primary)
        runBtn.onTap { [weak self] in
            self?.runDiagnosticsDemo()
        }
        card.contentStack.add(runBtn)
        scroll.add(card)
    }

    public func runDiagnosticsDemo() {
        ShellMetricKitCollector.shared.start()
        ShellCrash.addBreadcrumb(category: "EnterpriseLab", message: "Triggered FOOM & MetricKit check")

        let foomKV = UserDefaultsKVStorage(suiteName: "\(demoSuiteName).foom")
        let detector = ShellFOOMDetector(storage: foomKV)
        _ = detector.evaluatePreviousSessionAndMarkLaunch(appVersion: "1.0.0", osVersion: UIDevice.current.systemVersion)
        detector.markMemoryWarningReceived()
        let report = detector.evaluatePreviousSessionAndMarkLaunch(appVersion: "1.0.0", osVersion: UIDevice.current.systemVersion)

        let crumbCount = ShellCrash.recentBreadcrumbs().count
        let mkCount = ShellMetricKitCollector.shared.storedReports().count
        diagnosticsLabel.text = """
        面包屑数量：\(crumbCount) · MetricKit 报告：\(mkCount)
        FOOM 检测结果：\(report?.kind.rawValue ?? "none")
        摘要：\(report?.summary ?? "无异常")
        """
        Shell.hud.toast("生产诊断与 FOOM 演示完成", style: .success)
    }

    // MARK: - P0.2: 远程配置与 Feature Flag

    private func setupFeatureFlagCard() {
        let card = makeCard(
            title: "P0.2 远程配置 / Feature Flag / A/B",
            resultLabel: featureFlagsLabel,
            initialText: "点击应用远程快照（含 immediate / nextLaunch）并切换 DEBUG 本地覆写。"
        )
        let applyBtn = ShellButton("应用远程快照并激活下次启动规则", variant: .primary)
        applyBtn.onTap { [weak self] in
            self?.runFeatureFlagsDemo()
        }
        let overrideBtn = ShellButton("切换 DEBUG 覆写（Kill Switch）", variant: .secondary)
        overrideBtn.onTap { [weak self] in
            self?.toggleFeatureFlagOverride()
        }
        card.contentStack.add([applyBtn, overrideBtn])
        scroll.add(card)
    }

    public func runFeatureFlagsDemo() {
        flagService.registerDefaults([
            "new_checkout": .bool(false),
            "banner_title": .string("编译期默认标题")
        ])
        let snapshot = ShellRemoteConfigSnapshot(
            version: 3,
            rules: [
                ShellFeatureFlagRule(
                    key: "new_checkout",
                    value: .bool(true),
                    rolloutPercentage: 100,
                    experimentID: "exp_checkout",
                    variant: "B",
                    activationMode: .immediate
                ),
                ShellFeatureFlagRule(
                    key: "banner_title",
                    value: .string("远程灰度标题 v3"),
                    rolloutPercentage: 100,
                    activationMode: .nextLaunch
                )
            ]
        )
        _ = flagService.applyRemoteSnapshot(snapshot)
        let beforeLaunchTitle = flagService.string(forKey: "banner_title")
        flagService.activateStagedRulesOnLaunch()
        let afterLaunchTitle = flagService.string(forKey: "banner_title")
        let bucket = ShellFeatureFlagService.bucket(forKey: "new_checkout", identifier: "showcase_user_01")

        featureFlagsLabel.text = """
        new_checkout = \(flagService.bool(forKey: "new_checkout"))（灰度桶 #\(bucket)）
        nextLaunch 激活前：\(beforeLaunchTitle)
        nextLaunch 激活后：\(afterLaunchTitle)
        """
    }

    public func toggleFeatureFlagOverride() {
        isDebugOverrideOn.toggle()
        if isDebugOverrideOn {
            flagService.setDebugOverride(.bool(false), forKey: "new_checkout")
        } else {
            flagService.clearDebugOverrides()
        }
        featureFlagsLabel.text = "DEBUG 覆写状态：\(isDebugOverrideOn ? "已强制关闭 new_checkout" : "已清除覆写") -> 当前值：\(flagService.bool(forKey: "new_checkout"))"
    }

    // MARK: - P0.3: 安全加固与 SPKI Pinning

    private func setupSecurityCard() {
        let card = makeCard(
            title: "P0.3 客户端安全加固与防截屏容器",
            resultLabel: securityLabel,
            initialText: "点击执行运行环境安全评估、SPKI Pin 校验与 1.5 秒退后台隐私遮罩预览。"
        )

        let protectedBox = ShellScreenProtectedContainerView()
        protectedBox.backgroundColor = ShellColor.bgCanvas.uiColor
        protectedBox.layer.cornerRadius = ShellMetrics.radiusSm
        protectedBox.translatesAutoresizingMaskIntoConstraints = false
        protectedBox.heightAnchor.constraint(equalToConstant: 44).isActive = true

        let secretLabel = ShellLabel(style: .mono, color: .textPrimary)
        secretLabel.text = "防截屏保护区：TOKEN-CS-9527"
        secretLabel.textAlignment = .center
        secretLabel.translatesAutoresizingMaskIntoConstraints = false
        protectedBox.addProtectedSubview(secretLabel)
        NSLayoutConstraint.activate([
            secretLabel.leadingAnchor.constraint(equalTo: protectedBox.leadingAnchor, constant: ShellMetrics.sm),
            secretLabel.trailingAnchor.constraint(equalTo: protectedBox.trailingAnchor, constant: -ShellMetrics.sm),
            secretLabel.centerYAnchor.constraint(equalTo: protectedBox.centerYAnchor)
        ])

        let auditBtn = ShellButton("执行安全评估与 SPKI 校验", variant: .primary)
        auditBtn.onTap { [weak self] in
            self?.runSecurityDemo()
        }
        let blurBtn = ShellButton("预览退后台隐私模糊遮罩（1.5s）", variant: .secondary)
        blurBtn.onTap { [weak self] in
            self?.previewPrivacyOverlay()
        }

        card.contentStack.add([protectedBox, auditBtn, blurBtn])
        scroll.add(card)
    }

    public func runSecurityDemo() {
        let assessment = ShellSecurityGuard.shared.assessEnvironment()
        let pin = ShellSPKIPin(
            hostPattern: "*.coreshell.dev",
            sha256Base64Hashes: [ShellSPKITrustEvaluator.sha256Base64(for: Data("demo_public_key".utf8))]
        )
        let hostMatch = pin.matches(host: "api.coreshell.dev")
        let riskNames = assessment.risks.isEmpty ? "无风险" : assessment.risks.map(\.rawValue).sorted().joined(separator: ", ")

        securityLabel.text = """
        环境风险项：\(riskNames)（高危：\(assessment.isHighRisk ? "是" : "否")）
        SPKI 域名通配匹配（api.coreshell.dev）：\(hostMatch ? "命中" : "未命中")
        """
    }

    public func previewPrivacyOverlay() {
        ShellSecurityGuard.shared.showPrivacyOverlay(style: .blur, in: view.window)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            ShellSecurityGuard.shared.hidePrivacyOverlay()
        }
    }

    // MARK: - P0.4: 版本更新与停服维护

    private func setupUpdateAndMaintenanceCard() {
        let card = makeCard(
            title: "P0.4 版本更新治理与停服维护拦截",
            resultLabel: updateLabel,
            initialText: "点击验证强更/弱更冷却策略、跨版本迁移器，或预览停服维护页。"
        )
        let evalBtn = ShellButton("评估更新策略与执行版本迁移", variant: .primary)
        evalBtn.onTap { [weak self] in
            self?.runUpdateAndMigrationDemo()
        }
        let maintBtn = ShellButton("预览停服维护拦截页", variant: .secondary)
        maintBtn.onTap { [weak self] in
            self?.presentMaintenancePreview()
        }
        card.contentStack.add([evalBtn, maintBtn])
        scroll.add(card)
    }

    public func runUpdateAndMigrationDemo() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let coordinator = ShellAppUpdateCoordinator(storage: self.demoKV)
            let decision = coordinator.evaluate(
                policy: .force(
                    minimumVersion: ShellSemanticVersion(major: 2, minor: 0, patch: 0),
                    title: "发现重要版本",
                    message: "请升级至 2.0.0 以继续使用服务",
                    storeURL: URL(string: "https://apps.apple.com")!
                ),
                currentVersion: ShellSemanticVersion(major: 1, minor: 0, patch: 0)
            )
            let migKV = UserDefaultsKVStorage(suiteName: "\(self.demoSuiteName).migrator.\(UUID().uuidString)")
            let migrator = ShellAppVersionMigrator(storage: migKV)
            let migrated = (try? await migrator.runMigrations(
                currentVersion: ShellSemanticVersion(major: 2, minor: 0, patch: 0),
                steps: [
                    ShellVersionMigrationStep(targetVersion: ShellSemanticVersion(major: 1, minor: 5, patch: 0)) {},
                    ShellVersionMigrationStep(targetVersion: ShellSemanticVersion(major: 2, minor: 0, patch: 0)) {}
                ]
            )) ?? []

            self.updateLabel.text = """
            策略评估结果：\(decision == .none ? "无需升级" : "触发强制升级")
            已执行跨版本迁移：\(migrated.map(\.description).joined(separator: " -> "))
            """
        }
    }

    public func presentMaintenancePreview() {
        let vc = ShellMaintenanceViewController(
            titleText: "系统例行升级维护中",
            messageText: "我们正在升级核心交易集群，期间服务暂不可用，感谢您的耐心等待。",
            estimatedRecoveryText: "今日 04:00"
        )
        vc.navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "关闭预览",
            style: .done,
            target: self,
            action: #selector(dismissPresentedPreview)
        )
        let nav = UINavigationController(rootViewController: vc)
        nav.modalPresentationStyle = .fullScreen
        present(nav, animated: true)
    }

    @objc private func dismissPresentedPreview() {
        dismiss(animated: true)
    }

    // MARK: - P1.1: SQLite3 与 FTS5

    private func setupDatabaseCard() {
        let card = makeCard(
            title: "P1.1 嵌入式 SQLite3 与 FTS5 全文检索",
            resultLabel: databaseLabel,
            initialText: "零三方依赖 libsqlite3：执行事务迁移、写入记录与 FTS5 全文匹配查询。"
        )
        let runBtn = ShellButton("执行 SQLite 迁移与 FTS5 检索", variant: .primary)
        runBtn.onTap { [weak self] in
            self?.runDatabaseDemo()
        }
        card.contentStack.add(runBtn)
        scroll.add(card)
    }

    public func runDatabaseDemo() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let db = try ShellDatabase(path: ":memory:")
                let ver = try await db.migrate([
                    ShellDatabaseMigration(version: 1, statements: [
                        "CREATE TABLE docs (id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT NOT NULL, content TEXT NOT NULL);"
                    ])
                ])
                try await db.execute(
                    "INSERT INTO docs (title, content) VALUES (?, ?);",
                    bindings: [.text("CoreShell"), .text("Enterprise Swift 6 SQLite3 Engine")]
                )
                try await db.createFTS5Table(name: "docs_fts", columns: ["title", "content"])
                try await db.execute(
                    "INSERT INTO docs_fts (title, content) VALUES (?, ?);",
                    bindings: [.text("CoreShell"), .text("Enterprise Swift 6 SQLite3 Engine")]
                )
                let hits = try await db.searchFTS5(table: "docs_fts", query: "SQLite3")
                self.databaseLabel.text = "Schema 版本：v\(ver) · FTS5 命中：\(hits.count) 条（\(hits.first?.string("title") ?? "-")）"
            } catch {
                self.databaseLabel.text = "数据库错误：\(error.localizedDescription)"
            }
        }
    }

    // MARK: - P1.2: SSE 与离线写队列

    private func setupRealtimeAndOutboxCard() {
        let card = makeCard(
            title: "P1.2 SSE 流式解析与离线 Outbox 队列",
            resultLabel: realtimeLabel,
            initialText: "演示分片 SSE 增量解析与弱网离线任务入队、重发补偿及死信分流。"
        )
        let runBtn = ShellButton("运行 SSE 解析与 Outbox 补偿", variant: .primary)
        runBtn.onTap { [weak self] in
            self?.runRealtimeAndOutboxDemo()
        }
        card.contentStack.add(runBtn)
        scroll.add(card)
    }

    public func runRealtimeAndOutboxDemo() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            var parser = ShellSSEParser()
            _ = parser.feed("id: 101\nevent: delta\ndata: CoreShell ")
            let events = parser.feed("Enterprise Ready\n\n")

            let outboxKV = UserDefaultsKVStorage(suiteName: "\(self.demoSuiteName).outbox.\(UUID().uuidString)")
            let queue = ShellOfflineQueue(storage: outboxKV)
            _ = await queue.enqueue(ShellOfflineTask(idempotencyKey: "ok_1", path: "/v1/orders", maxAttempts: 2))
            _ = await queue.enqueue(ShellOfflineTask(idempotencyKey: "bad_1", path: "/v1/fail", maxAttempts: 1))
            await queue.configure(executor: { task in
                if task.idempotencyKey == "bad_1" {
                    throw ShellError.timeout
                }
            })
            let drained = await queue.drain()
            let remaining = await queue.pendingTasks().count

            self.realtimeLabel.text = """
            SSE 解析事件：\(events.first?.event ?? "-") -> \(events.first?.data ?? "-")
            Outbox 成功补偿：\(drained) 条 · 剩余队列：\(remaining) 条（失败已进死信）
            """
        }
    }

    // MARK: - P1.3 & P1.4: 多租户隔离与运行时多语言

    private func setupTenantAndL10nCard() {
        let card = makeCard(
            title: "P1.3 多租户沙箱与 P1.4 运行时多语言 / RTL",
            resultLabel: tenantL10nLabel,
            initialText: "点击在两个企业租户间热切换（数据隔离不覆盖），并循环切换中/英/阿语（RTL）。"
        )
        let tenantBtn = ShellButton("切换活跃企业租户（A ↔ B）", variant: .primary)
        tenantBtn.onTap { [weak self] in
            self?.toggleTenantDemo()
        }
        let langBtn = ShellButton("热切换语言（简中 / EN / AR-RTL）", variant: .secondary)
        langBtn.onTap { [weak self] in
            self?.cycleLanguageDemo()
        }
        card.contentStack.add([tenantBtn, langBtn])
        scroll.add(card)
    }

    public func toggleTenantDemo() {
        isTenantBActive.toggle()
        let tenantA = ShellTenantDescriptor(tenantID: "org_alpha", userID: "u_1", displayName: "阿尔法科技")
        let tenantB = ShellTenantDescriptor(tenantID: "org_beta", userID: "u_2", displayName: "贝塔集团")
        tenantManager.kvStorage(for: tenantA).set("A租户机密草稿", forKey: "draft")
        tenantManager.kvStorage(for: tenantB).set("B租户机密草稿", forKey: "draft")

        let target = isTenantBActive ? tenantB : tenantA
        tenantManager.switchTo(target)
        let currentDraft = tenantManager.kvStorage(for: target).get(String.self, forKey: "draft") ?? "-"
        tenantL10nLabel.text = """
        当前租户：\(target.displayName)（\(target.namespaceKey)）
        隔离草稿读取：\(currentDraft)
        """
    }

    public func cycleLanguageDemo() {
        let languages: [ShellLanguage] = [.zhHans, .en, .ar]
        currentLanguageIndex = (currentLanguageIndex + 1) % languages.count
        let lang = languages[currentLanguageIndex]
        l10nManager.setLanguage(lang)
        let greeting = l10nManager.localized("greeting", arguments: [lang.code ?? "sys"])
        tenantL10nLabel.text = "语言：\(lang.code ?? "system") · RTL：\(l10nManager.isRightToLeft ? "是" : "否")\n文案：\(greeting)"
    }

    // MARK: - P2: Hybrid 安全/离线包、无障碍巡检与延迟深链

    private func setupHybridAndAdaptiveCard() {
        let card = makeCard(
            title: "P2 Hybrid 鉴权/离线包 · 无障碍巡检 · 延迟深链",
            resultLabel: hybridAdaptiveLabel,
            initialText: "一键验证 JSBridge 方法级鉴权、离线包防穿越、当前页无障碍巡检与延迟深链续跳。"
        )
        let hybridBtn = ShellButton("校验 JSBridge 鉴权与 H5 离线包", variant: .primary)
        hybridBtn.onTap { [weak self] in
            self?.runHybridAndAuditDemo()
        }
        let deepLinkBtn = ShellButton("模拟延迟深链捕获与续跳（路由详情 #88）", variant: .secondary)
        deepLinkBtn.onTap { [weak self] in
            self?.runDeferredDeepLinkDemo()
        }
        card.contentStack.add([hybridBtn, deepLinkBtn])
        scroll.add(card)
    }

    public func runHybridAndAuditDemo() {
        let policy = ShellJSBridgePermissionPolicy(rules: [
            ShellJSBridgePermissionRule(hostPattern: "*.company.com", allowedActions: ["getToken", "share"]),
            ShellJSBridgePermissionRule(hostPattern: "promo.partner.com", allowedActions: ["share"])
        ])
        let corpAllowed = policy.isActionAllowed("getToken", forHost: "app.company.com")
        let partnerDenied = !policy.isActionAllowed("getToken", forHost: "promo.partner.com")

        let issues = ShellAccessibilityAuditor.audit(rootView: view)
        hybridAdaptiveLabel.text = """
        JSBridge 鉴权：企业域名放行=\(corpAllowed)，合作域名拦截敏感方法=\(partnerDenied)
        当前页面无障碍巡检发现：\(issues.count) 项建议
        """
    }

    public func runDeferredDeepLinkDemo() {
        guard let url = URL(string: "coreshell:///showcase/detail/88?utm_source=wechat&invite_code=ENT2026") else { return }
        let captured = deepLinkManager.capture(url: url)
        let consumed = deepLinkManager.consumeIfReady(via: Shell.router, style: .push)
        hybridAdaptiveLabel.text = """
        延迟深链归因：source=\(captured.attribution.source ?? "-") · invite=\(captured.attribution.inviteCode ?? "-")
        续跳状态：\(consumed != nil ? "已消费并触发路由" : "未触发")
        """
    }

    // MARK: - Helper

    private func makeCard(title: String, resultLabel: ShellLabel, initialText: String) -> ShellCard {
        let card = ShellCard(spacing: ShellMetrics.sm)
        let header = ShellLabel(style: .title2, color: .textPrimary)
        header.text = title
        header.numberOfLines = 0
        resultLabel.numberOfLines = 0
        resultLabel.text = initialText
        card.contentStack.add([header, resultLabel])
        return card
    }
}
