import Foundation
import UIKit

/// 语义化版本号（支持 1.2.3 比较）
public struct ShellSemanticVersion: Comparable, Equatable, Hashable, Codable, Sendable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public var description: String { "\(major).\(minor).\(patch)" }

    public init(major: Int, minor: Int = 0, patch: Int = 0) {
        self.major = max(0, major)
        self.minor = max(0, minor)
        self.patch = max(0, patch)
    }

    public init?(_ raw: String) {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = cleaned.split(separator: ".").compactMap { Int($0) }
        guard !parts.isEmpty else { return nil }
        self.major = max(0, parts[0])
        self.minor = parts.count > 1 ? max(0, parts[1]) : 0
        self.patch = parts.count > 2 ? max(0, parts[2]) : 0
    }

    public static func < (lhs: ShellSemanticVersion, rhs: ShellSemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }
}

/// 版本更新与停服维护策略
public enum ShellAppUpdatePolicy: Codable, Equatable, Sendable {
    case upToDate
    case optional(
        latestVersion: ShellSemanticVersion,
        title: String,
        message: String,
        storeURL: URL,
        remindIntervalDays: Int
    )
    case force(
        minimumVersion: ShellSemanticVersion,
        title: String,
        message: String,
        storeURL: URL
    )
    case maintenance(
        title: String,
        message: String,
        estimatedRecoveryText: String?
    )
}

/// 版本治理评估结果
public enum ShellAppUpdateDecision: Equatable, Sendable {
    case none
    case showOptionalUpdate(title: String, message: String, storeURL: URL)
    case showForceUpdate(title: String, message: String, storeURL: URL)
    case showMaintenance(title: String, message: String, estimatedRecoveryText: String?)
}

/// 应用版本更新与停服维护协调器
@MainActor
public final class ShellAppUpdateCoordinator {
    public static let lastOptionalRemindKey = "coreshell.update.last_optional_remind"

    private let storage: any ShellKVStorage
    private let clock: any ShellClock

    public init(
        storage: any ShellKVStorage = Shell.kvStorage,
        clock: any ShellClock = SystemShellClock()
    ) {
        self.storage = storage
        self.clock = clock
    }

    /// 评估服务端策略与当前版本，返回是否应展示弹窗或全屏维护拦截页
    public func evaluate(
        policy: ShellAppUpdatePolicy,
        currentVersion: ShellSemanticVersion
    ) -> ShellAppUpdateDecision {
        switch policy {
        case .upToDate:
            return .none

        case let .maintenance(title, message, estimatedRecoveryText):
            return .showMaintenance(
                title: title,
                message: message,
                estimatedRecoveryText: estimatedRecoveryText
            )

        case let .force(minimumVersion, title, message, storeURL):
            guard currentVersion < minimumVersion else { return .none }
            return .showForceUpdate(title: title, message: message, storeURL: storeURL)

        case let .optional(latestVersion, title, message, storeURL, remindIntervalDays):
            guard currentVersion < latestVersion else { return .none }
            let now = clock.now()
            if let lastRemind = storage.get(Date.self, forKey: Self.lastOptionalRemindKey) {
                let interval = TimeInterval(max(0, remindIntervalDays)) * 86_400
                if now.timeIntervalSince(lastRemind) < interval {
                    return .none
                }
            }
            storage.set(now, forKey: Self.lastOptionalRemindKey)
            return .showOptionalUpdate(title: title, message: message, storeURL: storeURL)
        }
    }

    /// 根据决策自动弹出不可关闭强更弹窗、可忽略弱提示弹窗或全屏停服维护页
    @discardableResult
    public func presentIfNeeded(
        decision: ShellAppUpdateDecision,
        from presenter: UIViewController? = nil
    ) -> Bool {
        guard let host = presenter ?? UIApplication.shellTopViewController else { return false }
        switch decision {
        case .none:
            return false

        case let .showOptionalUpdate(title, message, storeURL):
            let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "稍后再说", style: .cancel))
            alert.addAction(UIAlertAction(title: "立即更新", style: .default) { _ in
                UIApplication.shared.open(storeURL)
            })
            host.present(alert, animated: true)
            return true

        case let .showForceUpdate(title, message, storeURL):
            let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "立即升级", style: .default) { _ in
                UIApplication.shared.open(storeURL)
            })
            host.present(alert, animated: true)
            return true

        case let .showMaintenance(title, message, recoveryText):
            let vc = ShellMaintenanceViewController(
                titleText: title,
                messageText: message,
                estimatedRecoveryText: recoveryText
            )
            vc.modalPresentationStyle = .fullScreen
            host.present(vc, animated: true)
            return true
        }
    }
}

/// 系统停服维护全屏拦截页
@MainActor
public final class ShellMaintenanceViewController: UIViewController {
    private let titleText: String
    private let messageText: String
    private let estimatedRecoveryText: String?

    public init(titleText: String, messageText: String, estimatedRecoveryText: String? = nil) {
        self.titleText = titleText
        self.messageText = messageText
        self.estimatedRecoveryText = estimatedRecoveryText
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ShellColor.bgCanvas.uiColor

        let stack = ShellStack(axis: .vertical, spacing: ShellMetrics.md)
        let icon = UIImageView(image: UIImage(systemName: "wrench.and.screwdriver.fill"))
        icon.tintColor = ShellColor.brandPrimary.uiColor
        icon.contentMode = .scaleAspectFit
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.heightAnchor.constraint(equalToConstant: 56).isActive = true

        let titleLabel = ShellLabel(style: .title1, color: .textPrimary)
        titleLabel.text = titleText
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 0

        let messageLabel = ShellLabel(style: .body, color: .textSecondary)
        messageLabel.text = messageText
        messageLabel.textAlignment = .center
        messageLabel.numberOfLines = 0

        stack.add([icon, titleLabel, messageLabel])

        if let estimatedRecoveryText, !estimatedRecoveryText.isEmpty {
            let recoveryLabel = ShellLabel(style: .caption, color: .textTertiary)
            recoveryLabel.text = "预计恢复时间：\(estimatedRecoveryText)"
            recoveryLabel.textAlignment = .center
            stack.add(recoveryLabel)
        }

        view.addSubview(stack)
        stack.shell.centerInSuperview()
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: ShellMetrics.xl),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -ShellMetrics.xl)
        ])
    }
}

/// 单次跨版本本地数据迁移步骤
public struct ShellVersionMigrationStep: Sendable {
    public let targetVersion: ShellSemanticVersion
    public let execute: @Sendable () async throws -> Void

    public init(targetVersion: ShellSemanticVersion, execute: @escaping @Sendable () async throws -> Void) {
        self.targetVersion = targetVersion
        self.execute = execute
    }
}

/// 跨 App 版本本地数据迁移调度器
public final class ShellAppVersionMigrator: @unchecked Sendable {
    public static let lastVersionKey = "coreshell.app.last_migrated_version"

    private let storage: any ShellKVStorage

    public init(storage: any ShellKVStorage = Shell.kvStorage) {
        self.storage = storage
    }

    /// 执行介于 `(lastVersion, currentVersion]` 之间的所有迁移步骤并记录最新版本号
    @discardableResult
    public func runMigrations(
        currentVersion: ShellSemanticVersion,
        steps: [ShellVersionMigrationStep]
    ) async throws -> [ShellSemanticVersion] {
        let lastVersion = storage.get(ShellSemanticVersion.self, forKey: Self.lastVersionKey)
        let pending = steps
            .filter { step in
                let afterLast = lastVersion.map { step.targetVersion > $0 } ?? true
                return afterLast && step.targetVersion <= currentVersion
            }
            .sorted { $0.targetVersion < $1.targetVersion }

        var executed: [ShellSemanticVersion] = []
        for step in pending {
            try await step.execute()
            executed.append(step.targetVersion)
        }
        storage.set(currentVersion, forKey: Self.lastVersionKey)
        return executed
    }
}
