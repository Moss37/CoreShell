import Foundation
import UIKit

/// 故障恢复建议动作
public enum ShellRecoveryAction: Equatable, Sendable {
    case retry
    case inspectExistingRecord(title: String)
    case openNetworkSettings

    public var defaultButtonTitle: String {
        switch self {
        case .retry:
            return "重新加载"
        case let .inspectExistingRecord(title):
            return title
        case .openNetworkSettings:
            return "检查网络"
        }
    }
}

/// 面向用户层的错误展示模型（无技术黑话、区分读/写与有无已有内容）
public struct ShellFailurePresentation: Equatable, Sendable {
    public let title: String
    public let message: String
    public let isWriteOperation: Bool
    public let suggestedAction: ShellRecoveryAction

    public init(
        title: String,
        message: String,
        isWriteOperation: Bool,
        suggestedAction: ShellRecoveryAction = .retry
    ) {
        self.title = title
        self.message = message
        self.isWriteOperation = isWriteOperation
        self.suggestedAction = suggestedAction
    }

    public var actionTitle: String {
        suggestedAction.defaultButtonTitle
    }
}

/// 将底层网络/超时/Failover 错误映射为清晰、克制的用户提示
public enum ShellFailureMapper {
    public static func makePresentation(
        from error: Error,
        endpoint: any ShellEndpoint,
        hasExistingContent: Bool
    ) -> ShellFailurePresentation {
        let isWriteOperation: Bool
        switch endpoint.method {
        case .get, .head, .options:
            isWriteOperation = false
        case .post, .put, .patch, .delete:
            isWriteOperation = true
        }
        return makePresentation(
            from: error,
            isWriteOperation: isWriteOperation,
            hasExistingContent: hasExistingContent
        )
    }

    public static func makePresentation(
        from error: Error,
        isWriteOperation: Bool,
        hasExistingContent: Bool
    ) -> ShellFailurePresentation {
        let normalized = ShellError.from(error)

        // 业务显式提示优先透传
        if case let .business(_, businessMessage) = normalized, !businessMessage.isEmpty {
            return ShellFailurePresentation(
                title: isWriteOperation ? "提交未完成" : "提示",
                message: businessMessage,
                isWriteOperation: isWriteOperation,
                suggestedAction: .retry
            )
        }

        let nsError = error as NSError
        let isTimeout: Bool = {
            if case .timeout = normalized { return true }
            if case .server(let code) = normalized, code == 504 { return true }
            return nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorTimedOut
        }()

        if isWriteOperation {
            let message = isTimeout
                ? "网络响应超时，操作结果可能正在处理中。请稍后核对状态，或确认未重复生效后再重试。"
                : "当前网络不可用，暂未能完成提交。你的填写内容已保留，可稍后重试。"
            return ShellFailurePresentation(
                title: isTimeout ? "处理超时" : "提交未完成",
                message: message,
                isWriteOperation: true,
                suggestedAction: isTimeout ? .inspectExistingRecord(title: "查看最新记录") : .retry
            )
        }

        if hasExistingContent {
            let message = isTimeout
                ? "网络较慢，刷新超时，当前仍为你展示已加载内容"
                : "当前网络不可用，暂时无法更新内容"
            return ShellFailurePresentation(
                title: "提示",
                message: message,
                isWriteOperation: false,
                suggestedAction: .retry
            )
        }

        let message = isTimeout
            ? "连接服务器超时，请检查网络或点击下方按钮重试"
            : "无法连接到服务，请检查网络设置后重试"
        return ShellFailurePresentation(
            title: "加载失败",
            message: message,
            isWriteOperation: false,
            suggestedAction: .retry
        )
    }
}

/// 并发失败提示短窗口去重器：避免多接口同时超时连续弹出重复 Toast
public actor ShellToastDeduplicator {
    public static let shared = ShellToastDeduplicator()

    private var lastMessage: String?
    private var lastShownAt: Date?
    private let cooldown: TimeInterval

    public init(cooldown: TimeInterval = ShellConstants.UI.defaultToastCooldown) {
        self.cooldown = max(0, cooldown)
    }

    public func shouldShow(_ message: String, now: Date = Date()) -> Bool {
        if lastMessage == message,
           let last = lastShownAt,
           now.timeIntervalSince(last) < cooldown {
            return false
        }
        lastMessage = message
        lastShownAt = now
        return true
    }

    public func reset() {
        lastMessage = nil
        lastShownAt = nil
    }
}

/// 统一网络故障展示与后台静默复测协调器
public enum ShellFailurePresenter {
    /// 按场景分发错误提示：
    /// - 读操作且无历史数据：走 `onInlineError` 展示错误态视图（不弹重复 Toast）
    /// - 写操作或已有历史数据：保留现场并经 `ShellToastDeduplicator` 去重后弹轻量 Toast
    /// - 若传入 `nodeSelector`，在网络不可达/超时/网关异常时自动触发一次后台静默测速
    @MainActor
    @discardableResult
    public static func present(
        error: Error,
        isWriteOperation: Bool,
        hasExistingContent: Bool,
        deduplicator: ShellToastDeduplicator = .shared,
        hud: (any ShellHUDProtocol)? = nil,
        nodeSelector: ShellNodeSelector? = nil,
        onInlineError: (@MainActor (_ presentation: ShellFailurePresentation) -> Void)? = nil
    ) -> ShellFailurePresentation {
        let presentation = ShellFailureMapper.makePresentation(
            from: error,
            isWriteOperation: isWriteOperation,
            hasExistingContent: hasExistingContent
        )

        if let nodeSelector, shouldTriggerBackgroundRebenchmark(for: error) {
            Task {
                _ = await nodeSelector.benchmarkAll()
            }
        }

        if !isWriteOperation, !hasExistingContent, let onInlineError {
            onInlineError(presentation)
            return presentation
        }

        let targetHUD = hud.or(Shell.hud)
        Task {
            if await deduplicator.shouldShow(presentation.message) {
                await MainActor.run {
                    targetHUD.toast(presentation.message, style: .warning, duration: 2.0)
                }
            }
        }
        return presentation
    }

    private static func shouldTriggerBackgroundRebenchmark(for error: Error) -> Bool {
        switch ShellError.from(error) {
        case .networkUnavailable, .timeout:
            return true
        case .server(let code):
            return (502...504).contains(code)
        default:
            return false
        }
    }
}
