import Foundation
import UIKit
import UserNotifications

// MARK: - 1. ShellHaptics（语义化触觉反馈管理器）

public enum ShellHapticKind: Sendable {
    case tap
    case selection
    case like
    case success
    case warning
    case error
}

@MainActor
public enum ShellHaptics {
    public static var isEnabled: Bool = true

    public static func trigger(_ kind: ShellHapticKind) {
        guard isEnabled else { return }
        switch kind {
        case .tap:
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case .selection:
            UISelectionFeedbackGenerator().selectionChanged()
        case .like:
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        case .success:
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        case .warning:
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        case .error:
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
    }
}

// MARK: - 2. ShellMarqueeView（轮播公告跑马灯）

@MainActor
public final class ShellMarqueeView: UIView {
    private let label = ShellLabel(style: .caption, color: .textPrimary)
    private var messages: [String] = []
    private var currentIndex = 0
    private nonisolated(unsafe) var loopTask: Task<Void, Never>?

    public override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = ShellColor.bgSurface.uiColor
        layer.cornerRadius = ShellMetrics.radiusSm
        clipsToBounds = true

        let icon = UIImageView(image: UIImage(systemName: "megaphone.fill"))
        icon.tintColor = ShellColor.brandPrimary.uiColor
        icon.contentMode = .scaleAspectFit
        icon.translatesAutoresizingMaskIntoConstraints = false

        label.numberOfLines = 1
        label.translatesAutoresizingMaskIntoConstraints = false

        addSubview(icon)
        addSubview(label)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 36),
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        loopTask?.cancel()
    }

    public func setMessages(_ items: [String], intervalSeconds: TimeInterval = 3.0) {
        messages = items
        currentIndex = 0
        label.text = items.first ?? ""
        loopTask?.cancel()
        guard items.count > 1 else { return }

        let ns = UInt64(max(1.0, intervalSeconds) * 1_000_000_000)
        loopTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled {
                try? await Task.sleep(nanoseconds: ns)
                guard !Task.isCancelled, !self.messages.isEmpty else { break }
                self.currentIndex = (self.currentIndex + 1) % self.messages.count
                UIView.transition(with: self.label, duration: 0.25, options: .transitionCrossDissolve) {
                    self.label.text = self.messages[self.currentIndex]
                }
            }
        }
    }
}

// MARK: - 3. ShellFloatingNoticeBar（仿微信顶部滑入轻通知横幅）

@MainActor
public final class ShellFloatingNoticeBar: UIView {
    private nonisolated(unsafe) var dismissTask: Task<Void, Never>?
    private var onTapAction: (@MainActor () -> Void)?

    public static func show(
        title: String,
        subtitle: String,
        durationSeconds: TimeInterval = 3.0,
        in window: UIWindow? = nil,
        onTap: (@MainActor () -> Void)? = nil
    ) {
        guard let targetWindow = window ?? UIApplication.shellKeyWindow else { return }
        let bar = ShellFloatingNoticeBar(title: title, subtitle: subtitle, onTap: onTap)
        bar.translatesAutoresizingMaskIntoConstraints = false
        targetWindow.addSubview(bar)

        let topConstraint = bar.topAnchor.constraint(equalTo: targetWindow.safeAreaLayoutGuide.topAnchor, constant: -90)
        NSLayoutConstraint.activate([
            topConstraint,
            bar.leadingAnchor.constraint(equalTo: targetWindow.leadingAnchor, constant: ShellMetrics.md),
            bar.trailingAnchor.constraint(equalTo: targetWindow.trailingAnchor, constant: -ShellMetrics.md)
        ])
        targetWindow.layoutIfNeeded()

        ShellHaptics.trigger(.tap)
        topConstraint.constant = ShellMetrics.sm
        UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 0.8, initialSpringVelocity: 0.6) {
            targetWindow.layoutIfNeeded()
        }

        bar.dismissTask = Task { @MainActor [weak bar, weak targetWindow] in
            try? await Task.sleep(nanoseconds: UInt64(max(1.0, durationSeconds) * 1_000_000_000))
            guard let bar, let targetWindow else { return }
            topConstraint.constant = -100
            UIView.animate(withDuration: 0.25, animations: {
                targetWindow.layoutIfNeeded()
                bar.alpha = 0
            }, completion: { _ in
                bar.removeFromSuperview()
            })
        }
    }

    private init(title: String, subtitle: String, onTap: (@MainActor () -> Void)?) {
        self.onTapAction = onTap
        super.init(frame: .zero)
        backgroundColor = ShellColor.bgSurface.uiColor
        layer.cornerRadius = ShellMetrics.radiusMd
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.16
        layer.shadowRadius = 10
        layer.shadowOffset = CGSize(width: 0, height: 4)

        let stack = ShellStack(axis: .vertical, spacing: 2)
        let titleLabel = ShellLabel(style: .body, color: .textPrimary)
        titleLabel.text = title
        let subLabel = ShellLabel(style: .caption, color: .textSecondary)
        subLabel.text = subtitle
        subLabel.numberOfLines = 2
        stack.add([titleLabel, subLabel])
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14)
        ])

        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleTap)))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        dismissTask?.cancel()
    }

    @objc private func handleTap() {
        dismissTask?.cancel()
        removeFromSuperview()
        onTapAction?()
    }
}

// MARK: - 4. ShellClipboardSmartParser（分享口令智能识别与去重）

public struct ShellClipboardTokenMatch: Equatable, Sendable {
    public let rawToken: String
    public let kind: String
    public let value: String

    public init(rawToken: String, kind: String, value: String) {
        self.rawToken = rawToken
        self.kind = kind
        self.value = value
    }
}

public final class ShellClipboardSmartParser: @unchecked Sendable {
    private static let consumedKey = "coreshell.clipboard.consumed_tokens"
    private let storage: any ShellKVStorage
    private let lock = NSLock()

    public init(storage: any ShellKVStorage = Shell.kvStorage) {
        self.storage = storage
    }

    /// 识别分享口令（如 `【CoreShell口令#INVITE_2026】` 或 `coreshell://...`），自动过滤已消费过的口令
    public func parseIfUnconsumed(_ text: String) -> ShellClipboardTokenMatch? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let match: ShellClipboardTokenMatch?
        if let range = trimmed.range(of: #"#([A-Za-z0-9_-]{4,32})"#, options: .regularExpression) {
            let token = String(trimmed[range].dropFirst())
            match = ShellClipboardTokenMatch(rawToken: trimmed, kind: "invite_token", value: token)
        } else if let range = trimmed.range(of: #"coreshell://[^\s]+"#, options: .regularExpression) {
            let link = String(trimmed[range])
            match = ShellClipboardTokenMatch(rawToken: link, kind: "deeplink", value: link)
        } else {
            match = nil
        }

        guard let resolved = match else { return nil }
        let isNew: Bool = lock.withLock {
            var consumed = Set(storage.get([String].self, forKey: Self.consumedKey) ?? [])
            if consumed.contains(resolved.value) {
                return false
            }
            consumed.insert(resolved.value)
            storage.set(Array(consumed.prefix(50)), forKey: Self.consumedKey)
            return true
        }
        return isNew ? resolved : nil
    }
}

// MARK: - 5. ShellNotificationHub（底座级通知中心收口）

public final class ShellNotificationHub: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    public static let shared = ShellNotificationHub()

    private let lock = NSLock()
    private var onTapRouteHandler: (@MainActor @Sendable (_ routeURL: URL) -> Void)?

    private override init() {
        super.init()
    }

    public func installIfNeeded(onTapRoute: (@MainActor @Sendable (_ routeURL: URL) -> Void)? = nil) {
        lock.withLock {
            if let onTapRoute {
                self.onTapRouteHandler = onTapRoute
            }
        }
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let center = UNUserNotificationCenter.current()
        if center.delegate == nil {
            center.delegate = self
        }
    }

    public func presentationOptions(for content: UNNotificationContent) -> UNNotificationPresentationOptions {
        var options: UNNotificationPresentationOptions = [.banner, .list, .badge]
        if content.sound != nil {
            options.insert(.sound)
        }
        return options
    }

    public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler(presentationOptions(for: notification.request.content))
    }

    public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let routeStr = response.notification.request.content.userInfo["route"] as? String
        let handler = lock.withLock { onTapRouteHandler }
        if let routeStr, let url = URL(string: routeStr) {
            Task { @MainActor in
                if let handler {
                    handler(url)
                } else {
                    _ = Shell.router.open(url: url, style: .push)
                }
            }
        }
        completionHandler()
    }
}
