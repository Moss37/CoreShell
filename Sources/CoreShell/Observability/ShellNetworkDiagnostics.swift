#if DEBUG
import Foundation
import UIKit

/// 单条网络错误诊断记录（仅 DEBUG 构建编译）
public struct ShellNetworkErrorRecord: Equatable, Sendable {
    public let timestamp: Date
    public let endpointPath: String
    public let baseURL: String
    public let code: Int
    public let message: String

    public init(
        timestamp: Date = Date(),
        endpointPath: String,
        baseURL: String,
        code: Int,
        message: String
    ) {
        self.timestamp = timestamp
        self.endpointPath = endpointPath
        self.baseURL = baseURL
        self.code = code
        self.message = message
    }
}

/// 网络诊断实时快照（仅 DEBUG 构建编译）
public struct ShellNetworkDiagnosticsSnapshot: Sendable {
    public let activeBaseURL: String
    public let nodeResults: [ShellNodeBenchmarkResult]
    public let recentErrors: [ShellNetworkErrorRecord]
    public let lastBenchmarkAt: Date?

    public init(
        activeBaseURL: String,
        nodeResults: [ShellNodeBenchmarkResult],
        recentErrors: [ShellNetworkErrorRecord],
        lastBenchmarkAt: Date?
    ) {
        self.activeBaseURL = activeBaseURL
        self.nodeResults = nodeResults
        self.recentErrors = recentErrors
        self.lastBenchmarkAt = lastBenchmarkAt
    }
}

/// 单条请求耗时诊断记录（仅 DEBUG 构建编译）
public struct ShellRequestTimingRecord: Equatable, Sendable {
    public let timestamp: Date
    public let method: String
    public let endpointPath: String
    public let baseURL: String
    public let durationMs: Double
    public let statusCode: Int?
    public let succeeded: Bool
    public let curlCommand: String?

    public init(
        timestamp: Date = Date(),
        method: String = "GET",
        endpointPath: String,
        baseURL: String,
        durationMs: Double,
        statusCode: Int? = nil,
        succeeded: Bool,
        curlCommand: String? = nil
    ) {
        self.timestamp = timestamp
        self.method = method
        self.endpointPath = endpointPath
        self.baseURL = baseURL
        self.durationMs = durationMs
        self.statusCode = statusCode
        self.succeeded = succeeded
        self.curlCommand = curlCommand
    }
}

/// 请求耗时统计汇总（仅 DEBUG 构建编译）
public struct ShellRequestTimingStats: Equatable, Sendable {
    public let sampleCount: Int
    public let averageDurationMs: Double?
    public let maxDurationMs: Double?
    public let recentRecords: [ShellRequestTimingRecord]

    public init(
        sampleCount: Int,
        averageDurationMs: Double?,
        maxDurationMs: Double?,
        recentRecords: [ShellRequestTimingRecord]
    ) {
        self.sampleCount = sampleCount
        self.averageDurationMs = averageDurationMs
        self.maxDurationMs = maxDurationMs
        self.recentRecords = recentRecords
    }
}

/// 按接口路径聚合的请求耗时统计（仅 DEBUG 构建编译）
public struct ShellEndpointTimingSummary: Equatable, Sendable {
    public let endpointPath: String
    public let count: Int
    public let averageMs: Double
    public let maxMs: Double
    public let failureCount: Int

    public init(
        endpointPath: String,
        count: Int,
        averageMs: Double,
        maxMs: Double,
        failureCount: Int
    ) {
        self.endpointPath = endpointPath
        self.count = count
        self.averageMs = averageMs
        self.maxMs = maxMs
        self.failureCount = failureCount
    }
}

/// 线程安全的网络诊断状态仓库（保留最近 10 条错误、最近 30 条请求耗时样本与最新节点测速结果）
public actor ShellNetworkDiagnosticsStore {
    public static let shared = ShellNetworkDiagnosticsStore()

    private var latestResults: [ShellNodeBenchmarkResult] = []
    private var lastBenchmarkAt: Date?
    private var recentErrors: [ShellNetworkErrorRecord] = []
    private var timingRecords: [ShellRequestTimingRecord] = []
    private let maxErrorCount: Int
    private let maxTimingSamples: Int

    public init(maxErrorCount: Int = 10, maxTimingSamples: Int = 30) {
        self.maxErrorCount = max(1, maxErrorCount)
        self.maxTimingSamples = max(1, maxTimingSamples)
    }

    public func recordBenchmark(_ results: [ShellNodeBenchmarkResult]) {
        self.latestResults = results
        self.lastBenchmarkAt = Date()
    }

    public func recordError(_ record: ShellNetworkErrorRecord) {
        recentErrors.insert(record, at: 0)
        if recentErrors.count > maxErrorCount {
            recentErrors.removeLast(recentErrors.count - maxErrorCount)
        }
    }

    public func recordRequestTiming(_ record: ShellRequestTimingRecord) {
        timingRecords.insert(record, at: 0)
        if timingRecords.count > maxTimingSamples {
            timingRecords.removeLast(timingRecords.count - maxTimingSamples)
        }
    }

    public func timingStats() -> ShellRequestTimingStats {
        guard !timingRecords.isEmpty else {
            return ShellRequestTimingStats(
                sampleCount: 0,
                averageDurationMs: nil,
                maxDurationMs: nil,
                recentRecords: []
            )
        }
        let durations = timingRecords.map(\.durationMs)
        let sum = durations.reduce(0, +)
        return ShellRequestTimingStats(
            sampleCount: timingRecords.count,
            averageDurationMs: sum / Double(timingRecords.count),
            maxDurationMs: durations.max(),
            recentRecords: Array(timingRecords.prefix(10))
        )
    }

    public func clearErrors() {
        recentErrors.removeAll()
    }

    public func clearTimings() {
        timingRecords.removeAll()
    }

    public func latestCURLCommand() -> String? {
        timingRecords.first(where: { $0.curlCommand != nil })?.curlCommand
    }

    public func resetAll() {
        latestResults.removeAll()
        lastBenchmarkAt = nil
        recentErrors.removeAll()
        timingRecords.removeAll()
    }

    public func snapshot(activeBaseURL: URL) -> ShellNetworkDiagnosticsSnapshot {
        ShellNetworkDiagnosticsSnapshot(
            activeBaseURL: activeBaseURL.absoluteString,
            nodeResults: latestResults,
            recentErrors: recentErrors,
            lastBenchmarkAt: lastBenchmarkAt
        )
    }

    /// 按接口路径聚合平均耗时与最慢耗时，按最慢耗时降序排列
    public func timingSummariesByPath() -> [ShellEndpointTimingSummary] {
        let grouped = Dictionary(grouping: timingRecords, by: \.endpointPath)
        return grouped.map { path, items in
            let total = items.reduce(0.0) { $0 + $1.durationMs }
            let avg = total / Double(max(1, items.count))
            let maxVal = items.map(\.durationMs).max().or(0.0)
            let failures = items.filter { !$0.succeeded }.count
            return ShellEndpointTimingSummary(
                endpointPath: path,
                count: items.count,
                averageMs: avg,
                maxMs: maxVal,
                failureCount: failures
            )
        }
        .sorted { $0.maxMs > $1.maxMs }
    }

    /// 导出可直接粘贴到工单或 IM 的结构化纯文本诊断报告
    public func exportReportText(activeBaseURL: URL) -> String {
        let snap = snapshot(activeBaseURL: activeBaseURL)
        let overall = timingStats()
        let perPath = timingSummariesByPath()

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"

        let avgText = overall.averageDurationMs.map { String(format: "%.1f ms", $0) }.or("-")
        let maxText = overall.maxDurationMs.map { String(format: "%.1f ms", $0) }.or("-")

        var lines: [String] = [
            "=== CoreShell 网络诊断报告 ===",
            "生成时间: \(formatter.string(from: Date()))",
            "当前节点: \(snap.activeBaseURL)",
            "总体耗时: 均 \(avgText) / 最慢 \(maxText) / 样本 \(overall.sampleCount)",
            "",
            "[节点测速]"
        ]

        if snap.nodeResults.isEmpty {
            lines.append("- 无测速记录")
        } else {
            for item in snap.nodeResults {
                let rtt: String
                if item.pingResult.isReachable, let ms = item.pingResult.latencyMs {
                    rtt = String(format: "%.1f ms (HTTP %d)", ms, item.pingResult.statusCode.orZero)
                } else {
                    rtt = "不可达 (\(item.pingResult.errorMessage.or("-")))"
                }
                lines.append("- \(item.node.id) [\(item.node.baseURL.absoluteString)]: \(rtt)")
            }
        }

        lines.append("")
        lines.append("[按接口路径聚合耗时]")
        if perPath.isEmpty {
            lines.append("- 无请求耗时记录")
        } else {
            for summary in perPath {
                lines.append(
                    String(
                        format: "- %@ | 次数:%d | 均:%.1f ms | 最慢:%.1f ms | 失败:%d",
                        summary.endpointPath,
                        summary.count,
                        summary.averageMs,
                        summary.maxMs,
                        summary.failureCount
                    )
                )
            }
        }

        lines.append("")
        lines.append("[最近错误]")
        if snap.recentErrors.isEmpty {
            lines.append("- 无错误记录")
        } else {
            for err in snap.recentErrors {
                lines.append("- [\(formatter.string(from: err.timestamp))] \(err.endpointPath) (\(err.code)): \(err.message)")
            }
        }

        return lines.joined(separator: "\n")
    }
}

/// DEBUG 专用简易网络诊断面板：展示当前活跃节点/延迟、最近网络错误，并支持一键测速与清空错误
@MainActor
public final class ShellNetworkDebugViewController: UIViewController {
    private let nodeSelector: ShellNodeSelector
    private let fallbackBaseURL: URL
    private let store: ShellNetworkDiagnosticsStore

    public let summaryLabel = UILabel()
    public let textView = UITextView()
    public let switchNodeButton = UIButton(type: .system)
    public let benchmarkButton = UIButton(type: .system)
    public let copyReportButton = UIButton(type: .system)
    public let clearErrorsButton = UIButton(type: .system)
    public let closeButton = UIButton(type: .system)

    public init(
        nodeSelector: ShellNodeSelector,
        fallbackBaseURL: URL,
        store: ShellNetworkDiagnosticsStore = .shared
    ) {
        self.nodeSelector = nodeSelector
        self.fallbackBaseURL = fallbackBaseURL
        self.store = store
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ShellColor.bgCanvas.uiColor
        title = "网络诊断（DEBUG）"
        setupUI()
        refreshSnapshot()
    }

    private func setupUI() {
        summaryLabel.font = .monospacedSystemFont(ofSize: 13, weight: .medium)
        summaryLabel.textColor = ShellColor.textPrimary.uiColor
        summaryLabel.numberOfLines = 0

        textView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.textColor = ShellColor.textSecondary.uiColor
        textView.backgroundColor = ShellColor.bgSurface.uiColor
        textView.isEditable = false
        textView.layer.borderColor = ShellColor.divider.uiColor.cgColor
        textView.layer.borderWidth = 0.5
        textView.layer.cornerRadius = ShellMetrics.radiusMd

        switchNodeButton.setTitle("切换节点", for: .normal)
        switchNodeButton.addTarget(self, action: #selector(didTapSwitchNode), for: .touchUpInside)

        benchmarkButton.setTitle("立即测速", for: .normal)
        benchmarkButton.addTarget(self, action: #selector(didTapBenchmark), for: .touchUpInside)

        copyReportButton.setTitle("复制报告", for: .normal)
        copyReportButton.addTarget(self, action: #selector(didTapCopyReport), for: .touchUpInside)

        clearErrorsButton.setTitle("清空错误", for: .normal)
        clearErrorsButton.addTarget(self, action: #selector(didTapClearErrors), for: .touchUpInside)

        closeButton.setTitle("关闭", for: .normal)
        closeButton.addTarget(self, action: #selector(didTapClose), for: .touchUpInside)

        let buttonStack = ShellStack(axis: .horizontal, spacing: ShellMetrics.xs, alignment: .fill, distribution: .fillEqually)
            .add([switchNodeButton, benchmarkButton, copyReportButton, clearErrorsButton, closeButton])

        let mainStack = ShellStack(axis: .vertical, spacing: ShellMetrics.md, alignment: .fill)
            .add([summaryLabel, buttonStack, textView])

        view.addSubview(mainStack)
        mainStack.shell.pinEdges(to: view.safeAreaLayoutGuide, inset: ShellMetrics.lg)
    }

    @objc public func didTapSwitchNode() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let candidates = await self.nodeSelector.availableNodes()
            let currentURL = await self.nodeSelector.currentBaseURL(fallback: self.fallbackBaseURL)

            let sheet = UIAlertController(
                title: "选择当前活跃节点",
                message: "当前：\(currentURL.absoluteString)",
                preferredStyle: .actionSheet
            )
            for node in candidates {
                let isCurrent = (node.baseURL == currentURL)
                let hostText = (node.baseURL.host).or(node.baseURL.absoluteString)
                let actionTitle = isCurrent ? "✓ \(node.id) (\(hostText))" : "\(node.id) (\(hostText))"
                sheet.addAction(UIAlertAction(title: actionTitle, style: .default) { [weak self] _ in
                    guard let self else { return }
                    Task { @MainActor in
                        await self.nodeSelector.selectNode(node)
                        self.refreshSnapshot()
                    }
                })
            }
            sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
            if let popover = sheet.popoverPresentationController {
                popover.sourceView = self.switchNodeButton
                popover.sourceRect = self.switchNodeButton.bounds
            }
            self.present(sheet, animated: true)
        }
    }

    @objc public func didTapBenchmark() {
        benchmarkButton.isEnabled = false
        benchmarkButton.setTitle("测速中...", for: .normal)

        Task { @MainActor [weak self] in
            guard let self else { return }
            let results = await self.nodeSelector.benchmarkAll(method: .head, timeout: 3.0)
            await self.store.recordBenchmark(results)
            self.benchmarkButton.isEnabled = true
            self.benchmarkButton.setTitle("立即测速", for: .normal)
            self.refreshSnapshot()
        }
    }

    @objc public func didTapCopyReport() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let currentURL = await self.nodeSelector.currentBaseURL(fallback: self.fallbackBaseURL)
            let report = await self.store.exportReportText(activeBaseURL: currentURL)
            UIPasteboard.general.string = report
            Shell.hud.toast("诊断报告已复制到剪贴板", style: .success)
        }
    }

    @objc public func didTapClearErrors() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.store.clearErrors()
            self.refreshSnapshot()
        }
    }

    @objc private func didTapClose() {
        dismiss(animated: true)
    }

    public func refreshSnapshot() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let currentURL = await self.nodeSelector.currentBaseURL(fallback: self.fallbackBaseURL)
            let snap = await self.store.snapshot(activeBaseURL: currentURL)
            let timing = await self.store.timingStats()
            let pathSummaries = await self.store.timingSummariesByPath()

            let activeLatencyText: String = {
                if let match = snap.nodeResults.first(where: { $0.node.baseURL == currentURL }),
                   let ms = match.pingResult.latencyMs {
                    return String(format: "%.1f ms", ms)
                }
                return "未测速"
            }()

            let avgText = timing.averageDurationMs.map { String(format: "%.1f ms", $0) }.or("-")
            let maxText = timing.maxDurationMs.map { String(format: "%.1f ms", $0) }.or("-")

            let summary = """
            当前节点: \(snap.activeBaseURL)
            当前延迟: \(activeLatencyText)
            请求耗时: 均 \(avgText) / 峰 \(maxText) (共 \(timing.sampleCount) 次)
            错误总数: \(snap.recentErrors.count)
            """

            var lines: [String] = ["=== 节点延迟列表 ==="]
            if snap.nodeResults.isEmpty {
                lines.append("暂无测速记录，点击“立即测速”开始")
            } else {
                for item in snap.nodeResults {
                    let rtt: String
                    if item.pingResult.isReachable, let ms = item.pingResult.latencyMs {
                        rtt = String(format: "%.1f ms", ms)
                    } else {
                        rtt = "不可达 (\(item.pingResult.errorMessage.or("-")))"
                    }
                    let marker = (item.node.baseURL == currentURL) ? " [当前]" : ""
                    lines.append("• [\(item.node.id)]\(marker) \(rtt)")
                }
            }

            lines.append("")
            lines.append("=== 按接口路径耗时聚合（按最慢排序）===")
            if pathSummaries.isEmpty {
                lines.append("暂无接口请求统计")
            } else {
                for item in pathSummaries {
                    let failTag = item.failureCount > 0 ? " | 失败:\(item.failureCount)" : ""
                    lines.append(
                        String(
                            format: "• %@ — 均 %.1f ms / 最慢 %.1f ms (%d次%@)",
                            item.endpointPath,
                            item.averageMs,
                            item.maxMs,
                            item.count,
                            failTag
                        )
                    )
                }
            }

            let formatter = DateFormatter()
            formatter.dateFormat = "HH:mm:ss"

            lines.append("")
            lines.append("=== 最近请求耗时 ===")
            if timing.recentRecords.isEmpty {
                lines.append("暂无请求耗时样本")
            } else {
                for rec in timing.recentRecords {
                    let timeStr = formatter.string(from: rec.timestamp)
                    let statusTag = rec.succeeded ? "OK" : "ERR(\(rec.statusCode.or(-1)))"
                    lines.append("• [\(timeStr)] \(rec.endpointPath) -> \(String(format: "%.1f ms", rec.durationMs)) [\(statusTag)]")
                }
            }

            lines.append("")
            lines.append("=== 最近错误 ===")
            if snap.recentErrors.isEmpty {
                lines.append("暂无网络错误")
            } else {
                for err in snap.recentErrors {
                    let timeStr = formatter.string(from: err.timestamp)
                    lines.append("• [\(timeStr)] \(err.endpointPath) (code \(err.code)): \(err.message)")
                }
            }

            self.summaryLabel.text = summary
            self.textView.text = lines.joined(separator: "\n")
        }
    }
}

/// 支持摇一摇手势全局呼出网络诊断面板的 Window（仅 DEBUG 构建编译，无 Swizzle 副作用）
@MainActor
public final class ShellDebugWindow: UIWindow {
    public var nodeSelector: ShellNodeSelector?
    public var fallbackBaseURL: URL?
    public var diagnosticsStore: ShellNetworkDiagnosticsStore = .shared

    public override func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        super.motionEnded(motion, with: event)
        guard motion == .motionShake else { return }
        _ = presentNetworkDebugPanelIfNeeded(animated: true)
    }

    /// 尝试呼出网络诊断面板（若已在面板内或正在过渡动画中则跳过，返回是否实际触发弹出）
    @discardableResult
    public func presentNetworkDebugPanelIfNeeded(animated: Bool = true) -> Bool {
        guard let selector = nodeSelector,
              let baseURL = fallbackBaseURL,
              let topVC = Self.topMostViewController(from: rootViewController) else {
            return false
        }

        if topVC is ShellNetworkDebugViewController || topVC is ShellDebugHubViewController { return false }
        if let nav = topVC as? UINavigationController,
           nav.topViewController is ShellNetworkDebugViewController || nav.topViewController is ShellDebugHubViewController {
            return false
        }
        if topVC.presentedViewController != nil || topVC.isBeingPresented || topVC.isBeingDismissed {
            return false
        }

        let hubVC = ShellDebugHubViewController(
            nodeSelector: selector,
            fallbackBaseURL: baseURL,
            networkStore: diagnosticsStore
        )
        let nav = UINavigationController(rootViewController: hubVC)
        nav.modalPresentationStyle = .pageSheet
        topVC.present(nav, animated: animated)
        return true
    }

    public static func topMostViewController(from root: UIViewController?) -> UIViewController? {
        var current = root
        while let next = current?.presentedViewController {
            current = next
        }
        if let tab = current as? UITabBarController {
            return topMostViewController(from: tab.selectedViewController)
        }
        if let nav = current as? UINavigationController {
            return topMostViewController(from: nav.visibleViewController)
        }
        return current
    }
}
#endif

import UIKit

/// 统一的 App Window 工厂：DEBUG 下自动返回支持摇一摇诊断的调试窗口，Release 下返回普通 `UIWindow`
public enum ShellWindowFactory {
    @MainActor
    public static func makeWindow(
        for scene: UIWindowScene,
        nodeSelector: ShellNodeSelector? = nil,
        fallbackBaseURL: URL? = nil
    ) -> UIWindow {
        #if DEBUG
        let window = ShellDebugWindow(windowScene: scene)
        window.nodeSelector = nodeSelector
        window.fallbackBaseURL = fallbackBaseURL
        return window
        #else
        return UIWindow(windowScene: scene)
        #endif
    }
}
