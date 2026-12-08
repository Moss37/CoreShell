#if DEBUG
import Foundation
import UIKit

/// 业务自定义调试指令（支持外部模块按需注册到调试中心「扩展」Tab）
public struct ShellDebugAction: Sendable {
    public let id: String
    public let title: String
    public let subtitle: String?
    public let handler: @MainActor @Sendable () -> Void

    public init(
        id: String,
        title: String,
        subtitle: String? = nil,
        handler: @escaping @MainActor @Sendable () -> Void
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.handler = handler
    }
}

/// 调试中心全局注册器与可选悬浮球控制器（仅 DEBUG 构建编译）
@MainActor
public final class ShellDebugHub {
    public static let shared = ShellDebugHub()

    private var customActions: [ShellDebugAction] = []
    private var defaultNodeSelector: ShellNodeSelector?
    private var defaultFallbackBaseURL: URL = URL(string: "https://api.example.com")!
    private weak var floatingButton: ShellDebugFloatingButton?

    private init() {}

    public func configure(nodeSelector: ShellNodeSelector?, fallbackBaseURL: URL) {
        self.defaultNodeSelector = nodeSelector
        self.defaultFallbackBaseURL = fallbackBaseURL
    }

    public func registerAction(
        id: String,
        title: String,
        subtitle: String? = nil,
        handler: @escaping @MainActor @Sendable () -> Void
    ) {
        customActions.removeAll { $0.id == id }
        customActions.append(ShellDebugAction(id: id, title: title, subtitle: subtitle, handler: handler))
    }

    public func unregisterAction(id: String) {
        customActions.removeAll { $0.id == id }
    }

    public func registeredActions() -> [ShellDebugAction] {
        customActions
    }

    public func makeHubViewController(
        nodeSelector: ShellNodeSelector? = nil,
        fallbackBaseURL: URL? = nil
    ) -> ShellDebugHubViewController {
        let resolvedSelector = nodeSelector.orOptional(defaultNodeSelector)
        let resolvedURL = fallbackBaseURL.or(defaultFallbackBaseURL)
        return ShellDebugHubViewController(
            nodeSelector: resolvedSelector,
            fallbackBaseURL: resolvedURL
        )
    }

    /// 显示或隐藏全局可拖动悬浮调试球（默认关闭，摇一摇默认开启）
    public func setFloatingButtonVisible(_ visible: Bool, in window: UIWindow? = nil) {
        if visible {
            guard let targetWindow = window.orOptional(UIApplication.shellKeyWindow) else { return }
            if floatingButton == nil {
                let button = ShellDebugFloatingButton()
                button.frame = CGRect(x: targetWindow.bounds.width - 60, y: targetWindow.bounds.midY, width: 46, height: 46)
                button.onTap = { [weak self] in
                    self?.present(from: nil)
                }
                targetWindow.addSubview(button)
                floatingButton = button
            }
        } else {
            floatingButton?.removeFromSuperview()
            floatingButton = nil
        }
    }

    @discardableResult
    public func present(
        from presenter: UIViewController? = nil,
        nodeSelector: ShellNodeSelector? = nil,
        fallbackBaseURL: URL? = nil,
        animated: Bool = true
    ) -> Bool {
        let target = presenter.orOptional(UIApplication.shellTopViewController)
        guard let target else { return false }

        if target is ShellDebugHubViewController || target is ShellNetworkDebugViewController {
            return false
        }
        if let nav = target as? UINavigationController,
           nav.topViewController is ShellDebugHubViewController || nav.topViewController is ShellNetworkDebugViewController {
            return false
        }
        if target.presentedViewController != nil || target.isBeingPresented || target.isBeingDismissed {
            return false
        }

        let hubVC = makeHubViewController(nodeSelector: nodeSelector, fallbackBaseURL: fallbackBaseURL)
        let nav = UINavigationController(rootViewController: hubVC)
        nav.modalPresentationStyle = .pageSheet
        target.present(nav, animated: animated)
        return true
    }
}

/// 可拖动吸边的悬浮调试球
@MainActor
public final class ShellDebugFloatingButton: UIButton {
    public var onTap: (@MainActor () -> Void)?

    public override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = ShellColor.brandPrimary.uiColor.withAlphaComponent(0.9)
        setTitle("DBG", for: .normal)
        setTitleColor(.white, for: .normal)
        titleLabel?.font = .monospacedSystemFont(ofSize: 12, weight: .bold)
        layer.cornerRadius = 23
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.28
        layer.shadowRadius = 6
        layer.shadowOffset = CGSize(width: 0, height: 2)

        addTarget(self, action: #selector(handleTap), for: .touchUpInside)
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        addGestureRecognizer(pan)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func handleTap() {
        onTap?()
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        guard let superview else { return }
        let translation = gesture.translation(in: superview)
        center = CGPoint(
            x: min(max(bounds.width / 2, center.x + translation.x), superview.bounds.width - bounds.width / 2),
            y: min(max(bounds.height / 2 + 24, center.y + translation.y), superview.bounds.height - bounds.height / 2 - 24)
        )
        gesture.setTranslation(.zero, in: superview)

        if gesture.state == .ended {
            let targetX: CGFloat = center.x < superview.bounds.midX ? (bounds.width / 2 + 10) : (superview.bounds.width - bounds.width / 2 - 10)
            UIView.animate(withDuration: 0.2) {
                self.center.x = targetX
            }
        }
    }
}

/// CoreShell 统一 6 模块调试中心（网络 / 视图 / 性能 / 日志 / 存储 / 扩展）
@MainActor
public final class ShellDebugHubViewController: UIViewController {
    public enum Tab: Int, CaseIterable, Sendable {
        case network = 0
        case view = 1
        case performance = 2
        case logs = 3
        case storage = 4
        case plugins = 5

        public var title: String {
            switch self {
            case .network: return "网络"
            case .view: return "视图"
            case .performance: return "性能"
            case .logs: return "日志"
            case .storage: return "存储"
            case .plugins: return "扩展"
            }
        }
    }

    private let nodeSelector: ShellNodeSelector?
    private let fallbackBaseURL: URL
    private let networkStore: ShellNetworkDiagnosticsStore
    private let logStore: ShellDebugLogStore
    private let performanceStore: ShellPerformanceStore

    public let segmentedControl = UISegmentedControl(items: Tab.allCases.map(\.title))
    private let contentScrollStack = ShellScrollStack(spacing: ShellMetrics.md, insets: UIEdgeInsets(top: 12, left: 16, bottom: 20, right: 16))
    public private(set) var activeTab: Tab = .network

    // 视图过滤 / 日志过滤 / DeepLink / KV 查询临时状态
    private var viewFilterKeyword = ""
    private var logMinLevel: ShellLogLevel = .debug
    private var logKeyword = ""
    private var deepLinkInput = ""
    private var kvQueryKey = ""
    private var kvQueryResult = "输入 Key 点击查询"

    public init(
        nodeSelector: ShellNodeSelector? = nil,
        fallbackBaseURL: URL = URL(string: "https://api.example.com")!,
        networkStore: ShellNetworkDiagnosticsStore = .shared,
        logStore: ShellDebugLogStore = .shared,
        performanceStore: ShellPerformanceStore = .shared
    ) {
        self.nodeSelector = nodeSelector
        self.fallbackBaseURL = fallbackBaseURL
        self.networkStore = networkStore
        self.logStore = logStore
        self.performanceStore = performanceStore
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ShellColor.bgCanvas.uiColor
        title = "CoreShell 调试中心"

        navigationItem.leftBarButtonItem = UIBarButtonItem(
            title: "复制报告",
            style: .plain,
            target: self,
            action: #selector(didTapCopyFullReport)
        )
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "关闭",
            style: .done,
            target: self,
            action: #selector(didTapClose)
        )

        segmentedControl.selectedSegmentIndex = activeTab.rawValue
        segmentedControl.addTarget(self, action: #selector(didChangeTab), for: .valueChanged)
        segmentedControl.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(segmentedControl)
        view.addSubview(contentScrollStack)

        NSLayoutConstraint.activate([
            segmentedControl.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: ShellMetrics.sm),
            segmentedControl.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: ShellMetrics.md),
            segmentedControl.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -ShellMetrics.md),

            contentScrollStack.topAnchor.constraint(equalTo: segmentedControl.bottomAnchor, constant: ShellMetrics.sm),
            contentScrollStack.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            contentScrollStack.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            contentScrollStack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor)
        ])
        contentScrollStack.translatesAutoresizingMaskIntoConstraints = false

        renderActiveTab()
    }

    public func selectTab(_ tab: Tab) {
        activeTab = tab
        segmentedControl.selectedSegmentIndex = tab.rawValue
        renderActiveTab()
    }

    @objc private func didChangeTab() {
        if let tab = Tab(rawValue: segmentedControl.selectedSegmentIndex) {
            activeTab = tab
            renderActiveTab()
        }
    }

    @objc private func didTapClose() {
        dismiss(animated: true)
    }

    @objc public func didTapCopyFullReport() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let report = await self.buildFullDiagnosticsReport()
            UIPasteboard.general.string = report
            Shell.hud.toast("全量诊断报告已复制到剪贴板", style: .success)
        }
    }

    public func buildFullDiagnosticsReport() async -> String {
        let currentURL: URL
        if let nodeSelector {
            currentURL = await nodeSelector.currentBaseURL(fallback: fallbackBaseURL)
        } else {
            currentURL = fallbackBaseURL
        }
        let networkReport = await networkStore.exportReportText(activeBaseURL: currentURL)
        let warnLogs = await logStore.exportText(minLevel: .warning)
        let perf = ShellPerformanceMonitor.shared.currentSnapshot()
        let hitches = await performanceStore.recentHitches()

        return """
        \(networkReport)

        [实时性能]
        - \(perf.compactText) | 卡顿记录: \(hitches.count) 次

        [最近警告/错误日志]
        \(warnLogs)
        """
    }

    // MARK: - Tab 渲染分发

    private func renderActiveTab() {
        for subview in contentScrollStack.arrangedSubviews {
            subview.removeFromSuperview()
        }
        switch activeTab {
        case .network:
            renderNetworkTab()
        case .view:
            renderViewDebugTab()
        case .performance:
            renderPerformanceTab()
        case .logs:
            renderLogsTab()
        case .storage:
            renderStorageTab()
        case .plugins:
            renderPluginsTab()
        }
    }

    // MARK: - Tab 1: 网络诊断与故障注入

    private func renderNetworkTab() {
        let infoTextView = makeMonospaceTextView(height: 280, initialText: "加载网络诊断快照中...")

        let actionsRow1 = ShellStack(axis: .horizontal, spacing: ShellMetrics.sm, alignment: .fill, distribution: .fillEqually)
            .add([
                makeActionButton("切换节点") { [weak self] in self?.presentNodeSwitcher() },
                makeActionButton("立即测速") { [weak self] in self?.runNodeBenchmark() },
                makeActionButton("复制 cURL") { [weak self] in self?.copyLatestCURL() }
            ])

        let actionsRow2 = ShellStack(axis: .horizontal, spacing: ShellMetrics.sm, alignment: .fill, distribution: .fillEqually)
            .add([
                makeActionButton("故障/Mock 注入") { [weak self] in self?.presentFaultInjectorSheet() },
                makeActionButton("清空错误") { [weak self] in
                    Task { @MainActor in
                        await self?.networkStore.clearErrors()
                        self?.renderActiveTab()
                    }
                }
            ])

        contentScrollStack.add([actionsRow1, actionsRow2, infoTextView])

        Task { @MainActor [weak self] in
            guard let self else { return }
            let currentURL: URL
            if let selector = self.nodeSelector {
                currentURL = await selector.currentBaseURL(fallback: self.fallbackBaseURL)
            } else {
                currentURL = self.fallbackBaseURL
            }
            let faultRule = await ShellNetworkFaultInjector.shared.currentRule()
            let report = await self.networkStore.exportReportText(activeBaseURL: currentURL)
            let prefixText = faultRule.pathPrefix.map { " (前缀: \($0))" }.orEmpty
            infoTextView.text = "故障注入状态: \(faultRule.mode.displayName)\(prefixText)\n\n\(report)"
        }
    }

    private func presentNodeSwitcher() {
        guard let nodeSelector else {
            Shell.hud.toast("当前未配置多节点选择器", style: .info)
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let nodes = await nodeSelector.availableNodes()
            let currentURL = await nodeSelector.currentBaseURL(fallback: self.fallbackBaseURL)
            let sheet = UIAlertController(title: "切换活跃节点", message: currentURL.absoluteString, preferredStyle: .actionSheet)
            for node in nodes {
                let host = (node.baseURL.host).or(node.baseURL.absoluteString)
                let mark = node.baseURL == currentURL ? "✓ " : ""
                sheet.addAction(UIAlertAction(title: "\(mark)\(node.id) (\(host))", style: .default) { [weak self] _ in
                    Task { @MainActor in
                        await nodeSelector.selectNode(node)
                        self?.renderActiveTab()
                    }
                })
            }
            sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
            self.presentActionSheet(sheet)
        }
    }

    private func runNodeBenchmark() {
        guard let nodeSelector else {
            Shell.hud.toast("当前未配置多节点选择器", style: .info)
            return
        }
        Task { @MainActor [weak self] in
            let results = await nodeSelector.benchmarkAll(method: .head, timeout: 3.0)
            await self?.networkStore.recordBenchmark(results)
            Shell.hud.toast("测速完成（\(results.count) 节点）", style: .success)
            self?.renderActiveTab()
        }
    }

    private func copyLatestCURL() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let curl = await self.networkStore.latestCURLCommand() {
                UIPasteboard.general.string = curl
                Shell.hud.toast("最近请求 cURL 已复制", style: .success)
            } else {
                Shell.hud.toast("暂无可导出的请求记录", style: .info)
            }
        }
    }

    private func presentFaultInjectorSheet() {
        let sheet = UIAlertController(title: "网络故障 / Mock 注入（DEBUG）", message: "仅对当前调试会话生效", preferredStyle: .actionSheet)
        let presets: [(String, ShellNetworkFaultMode)] = [
            ("恢复正常", .none),
            ("弱网延迟 +1500ms", .addedLatency(ms: 1500)),
            ("强制超时 (Timeout)", .forceTimeout),
            ("模拟网关 503（触发 Failover）", .forceStatusCode(503)),
            ("模拟鉴权 401（触发刷新/登出）", .forceStatusCode(401)),
            ("Mock 空数据 JSON (200)", .mockResponse(statusCode: 200, jsonBody: "{\"code\":0,\"message\":\"mock\",\"data\":{}}"))
        ]
        for (title, mode) in presets {
            sheet.addAction(UIAlertAction(title: title, style: .default) { [weak self] _ in
                Task { @MainActor in
                    await ShellNetworkFaultInjector.shared.setMode(mode)
                    Shell.hud.toast("已切换：\(mode.displayName)", style: .warning)
                    self?.renderActiveTab()
                }
            })
        }
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        presentActionSheet(sheet)
    }

    // MARK: - Tab 2: 视图调试

    private func renderViewDebugTab() {
        let debugger = ShellViewDebugger.shared

        let flexRow = ShellStack(axis: .horizontal, spacing: ShellMetrics.sm, alignment: .fill, distribution: .fillEqually)
            .add([
                makeActionButton(debugger.isFLEXExplorerVisible ? "关闭 FLEX 调试条" : "开启 FLEX 调试条") { [weak self] in
                    if debugger.isFLEXExplorerVisible {
                        debugger.hideFLEXExplorer()
                        self?.renderActiveTab()
                    } else {
                        self?.dismiss(animated: true) {
                            debugger.showFLEXExplorer()
                        }
                    }
                },
                makeActionButton("交互式层级树 (FLEX)") { [weak self] in
                    guard let self, let win = UIApplication.shellKeyWindow else { return }
                    let hierarchy = ShellFLEXHierarchyViewController(rootView: win) { picked in
                        debugger.showFLEXExplorer(in: win)
                        if let flexOverlay = win.subviews.compactMap({ $0 as? ShellFLEXExplorerOverlay }).last {
                            flexOverlay.select(view: picked)
                        }
                    }
                    self.present(UINavigationController(rootViewController: hierarchy), animated: true)
                }
            ])

        let wireframeTitle = debugger.isWireframeEnabled ? "关闭线框透视" : "开启线框透视"
        let row1 = ShellStack(axis: .horizontal, spacing: ShellMetrics.sm, alignment: .fill, distribution: .fillEqually)
            .add([
                makeActionButton(wireframeTitle) { [weak self] in
                    debugger.setWireframeEnabled(!debugger.isWireframeEnabled)
                    self?.renderActiveTab()
                },
                makeActionButton("点击拾取检查器") { [weak self] in
                    self?.dismiss(animated: true) {
                        debugger.showInspectorOverlay()
                    }
                }
            ])

        let row2 = ShellStack(axis: .horizontal, spacing: ShellMetrics.sm, alignment: .fill, distribution: .fillEqually)
            .add([
                makeActionButton("屏幕标尺 / 取色") { [weak self] in
                    self?.dismiss(animated: true) {
                        debugger.showRulerOverlay()
                    }
                },
                makeActionButton("扫描歧义约束") {
                    let ambiguous = debugger.findAmbiguousViews()
                    if ambiguous.isEmpty {
                        Shell.hud.toast("未发现歧义布局（Ambiguous Layout）", style: .success)
                    } else {
                        Shell.hud.toast("发现 \(ambiguous.count) 个歧义布局视图", style: .warning)
                    }
                }
            ])

        let styleRow = ShellStack(axis: .horizontal, spacing: ShellMetrics.sm, alignment: .fill, distribution: .fillEqually)
            .add([
                makeActionButton("跟随系统") { debugger.setInterfaceStyle(.unspecified) },
                makeActionButton("浅色模式") { debugger.setInterfaceStyle(.light) },
                makeActionButton("暗黑模式") { debugger.setInterfaceStyle(.dark) }
            ])

        let filterField = UITextField()
        filterField.borderStyle = .roundedRect
        filterField.placeholder = "过滤视图类名或 accessibilityIdentifier..."
        filterField.text = viewFilterKeyword
        filterField.font = .systemFont(ofSize: 13)

        let treeView = makeMonospaceTextView(
            height: 220,
            initialText: debugger.dumpHierarchy(filter: viewFilterKeyword)
        )

        let treeButtons = ShellStack(axis: .horizontal, spacing: ShellMetrics.sm, alignment: .fill, distribution: .fillEqually)
            .add([
                makeActionButton("刷新视图树") { [weak self] in
                    self?.viewFilterKeyword = filterField.text.orEmpty
                    treeView.text = debugger.dumpHierarchy(filter: self?.viewFilterKeyword)
                },
                makeActionButton("复制视图树") {
                    UIPasteboard.general.string = treeView.text.orEmpty
                    Shell.hud.toast("视图层级树已复制", style: .success)
                }
            ])

        contentScrollStack.add([flexRow, row1, row2, styleRow, filterField, treeButtons, treeView])
    }

    // MARK: - Tab 3: 性能监控与启动耗时

    private func renderPerformanceTab() {
        let monitor = ShellPerformanceMonitor.shared
        let sample = monitor.currentSnapshot()
        let hudTitle = monitor.isHUDVisible ? "关闭性能悬浮条" : "开启性能悬浮条"

        let summaryLabel = makeInfoLabel("实时采样: \(sample.compactText)")
        let btnRow = ShellStack(axis: .horizontal, spacing: ShellMetrics.sm, alignment: .fill, distribution: .fillEqually)
            .add([
                makeActionButton(hudTitle) { [weak self] in
                    monitor.setPerformanceHUDVisible(!monitor.isHUDVisible)
                    self?.renderActiveTab()
                },
                makeActionButton("刷新采样") { [weak self] in
                    self?.renderActiveTab()
                },
                makeActionButton("清空卡顿") { [weak self] in
                    Task { @MainActor in
                        await self?.performanceStore.clearHitches()
                        self?.renderActiveTab()
                    }
                }
            ])

        let detailView = makeMonospaceTextView(height: 280, initialText: "读取性能记录中...")
        contentScrollStack.add([summaryLabel, btnRow, detailView])

        Task { @MainActor [weak self] in
            guard let self else { return }
            let hitches = await self.performanceStore.recentHitches()
            let launches = await self.performanceStore.launchTaskRecords()

            var lines: [String] = ["=== 冷启动任务耗时 (\(launches.count)) ==="]
            if launches.isEmpty {
                lines.append("暂无启动任务记录")
            } else {
                for task in launches {
                    let mark = task.succeeded ? "OK" : "FAIL"
                    lines.append(String(format: "• %@: %.1f ms [%@]", task.identifier, task.durationMs, mark))
                }
            }

            lines.append("")
            lines.append("=== 主线程卡顿记录 (>250ms, 共 \(hitches.count) 次) ===")
            if hitches.isEmpty {
                lines.append("运行流畅，暂无主线程卡顿记录")
            } else {
                let formatter = DateFormatter()
                formatter.dateFormat = "HH:mm:ss"
                for hitch in hitches {
                    lines.append(String(format: "• [%@] 主线程阻塞 %.0f ms", formatter.string(from: hitch.timestamp), hitch.durationMs))
                }
            }

            detailView.text = lines.joined(separator: "\n")
        }
    }

    // MARK: - Tab 4: 实时日志流与沙盒持久化上传

    private func renderLogsTab() {
        let persistentStatusLabel = makeInfoLabel("沙盒持久化日志: 统计中...")

        let levelSegment = UISegmentedControl(items: ["ALL", "INFO+", "WARN+", "ERROR"])
        switch logMinLevel {
        case .debug: levelSegment.selectedSegmentIndex = 0
        case .info: levelSegment.selectedSegmentIndex = 1
        case .warning: levelSegment.selectedSegmentIndex = 2
        case .error, .none: levelSegment.selectedSegmentIndex = 3
        }

        let searchField = UITextField()
        searchField.borderStyle = .roundedRect
        searchField.placeholder = "关键字 / 分类过滤..."
        searchField.text = logKeyword
        searchField.font = .systemFont(ofSize: 13)

        let logTextView = makeMonospaceTextView(height: 230, initialText: "加载日志中...")

        let btnRow1 = ShellStack(axis: .horizontal, spacing: ShellMetrics.sm, alignment: .fill, distribution: .fillEqually)
            .add([
                makeActionButton("筛选刷新") { [weak self] in
                    guard let self else { return }
                    let levels: [ShellLogLevel] = [.debug, .info, .warning, .error]
                    self.logMinLevel = levels[max(0, min(3, levelSegment.selectedSegmentIndex))]
                    self.logKeyword = searchField.text.orEmpty
                    self.renderActiveTab()
                },
                makeActionButton("复制日志") {
                    UIPasteboard.general.string = logTextView.text.orEmpty
                    Shell.hud.toast("日志已复制", style: .success)
                },
                makeActionButton("清空内存") { [weak self] in
                    Task { @MainActor in
                        await self?.logStore.clear()
                        self?.renderActiveTab()
                    }
                }
            ])

        let btnRow2 = ShellStack(axis: .horizontal, spacing: ShellMetrics.sm, alignment: .fill, distribution: .fillEqually)
            .add([
                makeActionButton("手动上传日志") { [weak self] in
                    self?.promptAndUploadLogs()
                },
                makeActionButton("浏览沙盒日志") { [weak self] in
                    let browser = ShellSandboxBrowserViewController(directoryURL: Shell.logStore.directoryURL)
                    self?.navigationController?.pushViewController(browser, animated: true)
                }
            ])

        contentScrollStack.add([persistentStatusLabel, levelSegment, searchField, btnRow1, btnRow2, logTextView])

        Task { @MainActor [weak self] in
            guard let self else { return }
            let files = await Shell.logStore.logFiles()
            let totalBytes = await Shell.logStore.totalStorageBytes()
            persistentStatusLabel.text = "沙盒永久日志: \(files.count) 个文件（共 \(ShellSandboxFileItem.formatBytes(totalBytes))）"

            let text = await self.logStore.exportText(minLevel: self.logMinLevel, keyword: self.logKeyword)
            logTextView.text = text
        }
    }

    private func promptAndUploadLogs() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let configuredURL = await Shell.logUploader.configuredEndpointURL() {
                await self.performManualLogUpload(to: configuredURL)
                return
            }

            let alert = UIAlertController(
                title: "手动上传沙盒日志",
                message: "请输入日志接收接口 URL（POST multipart/form-data）",
                preferredStyle: .alert
            )
            alert.addTextField { tf in
                tf.placeholder = "https://logs.example.com/v1/upload"
                tf.keyboardType = .URL
                tf.autocapitalizationType = .none
            }
            alert.addAction(UIAlertAction(title: "取消", style: .cancel))
            alert.addAction(UIAlertAction(title: "立即上传", style: .default) { [weak self] _ in
                guard let self,
                      let raw = alert.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines),
                      let url = URL(string: raw),
                      url.scheme != nil else {
                    Shell.hud.toast("请输入有效的上传 URL", style: .warning)
                    return
                }
                Task { @MainActor in
                    await self.performManualLogUpload(to: url)
                }
            })
            self.present(alert, animated: true)
        }
    }

    private func performManualLogUpload(to url: URL) async {
        Shell.hud.showLoading("正在上传日志...")
        defer { Shell.hud.hideLoading() }
        do {
            let result = try await Shell.logUploader.uploadAllLogs(to: url)
            Shell.hud.toast("日志上传成功（\(ShellSandboxFileItem.formatBytes(result.byteSize))）", style: .success)
        } catch {
            Shell.hud.toast("日志上传失败：\(error.localizedDescription)", style: .error)
        }
    }

    // MARK: - Tab 5: 存储、沙盒与会话

    private func renderStorageTab() {
        let statusLabel = makeInfoLabel("当前会话代际: #\(Shell.session.activeGeneration())\n磁盘缓存占用: 计算中...")

        let row1 = ShellStack(axis: .horizontal, spacing: ShellMetrics.sm, alignment: .fill, distribution: .fillEqually)
            .add([
                makeActionButton("沙盒文件浏览器") { [weak self] in
                    let browser = ShellSandboxBrowserViewController()
                    self?.navigationController?.pushViewController(browser, animated: true)
                },
                makeActionButton("清理磁盘缓存") { [weak self] in
                    Task { @MainActor in
                        await Shell.cache.clearAll()
                        Shell.hud.toast("磁盘缓存已清空", style: .success)
                        self?.renderActiveTab()
                    }
                }
            ])

        let row2 = ShellStack(axis: .horizontal, spacing: ShellMetrics.sm, alignment: .fill, distribution: .fillEqually)
            .add([
                makeActionButton("模拟 Token 失效") { [weak self] in
                    Shell.session.terminate(reason: .tokenRefreshFailed)
                    self?.renderActiveTab()
                },
                makeActionButton("触发手动登出") { [weak self] in
                    Shell.session.logout()
                    self?.renderActiveTab()
                }
            ])

        let kvField = UITextField()
        kvField.borderStyle = .roundedRect
        kvField.placeholder = "输入 KV Key（如 user.nickname）"
        kvField.text = kvQueryKey
        kvField.font = .systemFont(ofSize: 13)

        let kvResultLabel = makeInfoLabel("KV 查询结果: \(kvQueryResult)")
        let kvButtons = ShellStack(axis: .horizontal, spacing: ShellMetrics.sm, alignment: .fill, distribution: .fillEqually)
            .add([
                makeActionButton("查询 String KV") { [weak self] in
                    let key = kvField.text.orEmpty.trimmingCharacters(in: .whitespacesAndNewlines)
                    self?.kvQueryKey = key
                    if let val = Shell.kvStorage.get(String.self, forKey: key) {
                        self?.kvQueryResult = val
                    } else {
                        self?.kvQueryResult = "<nil>"
                    }
                    kvResultLabel.text = "KV 查询结果: \((self?.kvQueryResult).or("<nil>"))"
                },
                makeActionButton("删除该 Key") { [weak self] in
                    let key = kvField.text.orEmpty.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !key.isEmpty else { return }
                    Shell.kvStorage.remove(forKey: key)
                    self?.kvQueryResult = "已删除"
                    kvResultLabel.text = "KV 查询结果: 已删除"
                }
            ])

        contentScrollStack.add([statusLabel, row1, row2, kvField, kvButtons, kvResultLabel])

        Task { @MainActor in
            let bytes = await Shell.cache.totalBytes()
            statusLabel.text = "当前会话代际: #\(Shell.session.activeGeneration())\n磁盘缓存占用: \(ShellSandboxFileItem.formatBytes(Int64(bytes)))"
        }
    }

    // MARK: - Tab 6: 路由、环境与业务扩展插件

    private func renderPluginsTab() {
        let envName = Shell.config.map { "\($0.environment)" }.or("未配置")
        let appName = Bundle.main.shell.displayName(default: "App")
        let version = "\(Bundle.main.shell.shortVersion()) (\(Bundle.main.shell.buildVersion()))"
        let bundleID = (Bundle.main.bundleIdentifier).or("-")
        let appSummary = """
        App: \(appName) \(version)
        BundleID: \(bundleID)
        环境: \(envName) | iOS \(UIDevice.current.systemVersion)
        """
        let envLabel = makeInfoLabel(appSummary)

        let routeField = UITextField()
        routeField.borderStyle = .roundedRect
        routeField.placeholder = "输入路由路径或 DeepLink（如 /user/profile）"
        routeField.text = deepLinkInput
        routeField.font = .systemFont(ofSize: 13)

        let routeRow = ShellStack(axis: .horizontal, spacing: ShellMetrics.sm, alignment: .fill, distribution: .fillEqually)
            .add([
                makeActionButton("测试路由跳转") { [weak self] in
                    let path = routeField.text.orEmpty.trimmingCharacters(in: .whitespacesAndNewlines)
                    self?.deepLinkInput = path
                    guard !path.isEmpty else { return }
                    self?.dismiss(animated: true) {
                        if let url = URL(string: path), url.scheme != nil {
                            _ = Shell.router.open(url: url, style: .push)
                        } else if let fallbackURL = URL(string: "coreshell://app\(path.hasPrefix("/") ? path : "/\(path)")") {
                            _ = Shell.router.open(url: fallbackURL, style: .push)
                        }
                    }
                },
                makeActionButton("切换悬浮调试球") {
                    ShellDebugHub.shared.setFloatingButtonVisible(true)
                    Shell.hud.toast("已开启悬浮调试球", style: .success)
                }
            ])

        contentScrollStack.add([envLabel, routeField, routeRow])

        let actions = ShellDebugHub.shared.registeredActions()
        if actions.isEmpty {
            contentScrollStack.add(makeInfoLabel("暂无业务自定义调试指令。\n可通过 ShellDebugHub.shared.registerAction(...) 挂载。"))
        } else {
            for action in actions {
                let caption = action.subtitle.map { "\(action.title) — \($0)" }.or(action.title)
                contentScrollStack.add(makeActionButton(caption) {
                    action.handler()
                })
            }
        }
    }

    // MARK: - UI 构建辅助

    private func makeInfoLabel(_ text: String) -> UILabel {
        let label = UILabel()
        label.font = .monospacedSystemFont(ofSize: 12, weight: .medium)
        label.textColor = ShellColor.textPrimary.uiColor
        label.numberOfLines = 0
        label.text = text
        return label
    }

    private func makeMonospaceTextView(height: CGFloat, initialText: String) -> UITextView {
        let tv = UITextView()
        tv.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        tv.textColor = ShellColor.textSecondary.uiColor
        tv.backgroundColor = ShellColor.bgSurface.uiColor
        tv.isEditable = false
        tv.layer.borderColor = ShellColor.divider.uiColor.cgColor
        tv.layer.borderWidth = 0.5
        tv.layer.cornerRadius = ShellMetrics.radiusMd
        tv.text = initialText
        tv.heightAnchor.constraint(equalToConstant: height).isActive = true
        return tv
    }

    private func makeActionButton(_ title: String, handler: @escaping @MainActor () -> Void) -> UIButton {
        var config = UIButton.Configuration.tinted()
        config.title = title
        config.cornerStyle = .medium
        config.buttonSize = .small
        let button = UIButton(configuration: config, primaryAction: UIAction { _ in
            handler()
        })
        return button
    }

    private func presentActionSheet(_ sheet: UIAlertController) {
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = view
            popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
        }
        present(sheet, animated: true)
    }
}
#endif
