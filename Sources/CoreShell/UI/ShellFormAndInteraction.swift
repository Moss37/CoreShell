import UIKit

// MARK: - ShellValidationRule (声明式表单校验规则)

public struct ShellValidationRule: Sendable {
    private let check: @Sendable (String) -> String?

    public init(_ check: @escaping @Sendable (String) -> String?) {
        self.check = check
    }

    public func validate(_ value: String) -> String? {
        check(value)
    }

    public static func nonEmpty(message: String = "该项不能为空") -> ShellValidationRule {
        ShellValidationRule { value in
            value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? message : nil
        }
    }

    public static func minLength(_ min: Int, message: String? = nil) -> ShellValidationRule {
        ShellValidationRule { value in
            value.count < min ? message.or("长度不能少于 \(min) 位") : nil
        }
    }

    public static func maxLength(_ max: Int, message: String? = nil) -> ShellValidationRule {
        ShellValidationRule { value in
            value.count > max ? message.or("长度不能超过 \(max) 位") : nil
        }
    }

    public static func regex(_ pattern: String, message: String) -> ShellValidationRule {
        ShellValidationRule { value in
            let matched = value.range(of: pattern, options: .regularExpression) != nil
            return matched ? nil : message
        }
    }

    public static func email(message: String = "请输入有效的邮箱地址") -> ShellValidationRule {
        .regex(#"^[A-Z0-9a-z._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$"#, message: message)
    }

    public static func phoneCN(message: String = "请输入有效的中国大陆手机号") -> ShellValidationRule {
        .regex(#"^1[3-9]\d{9}$"#, message: message)
    }
}

public extension ShellInput {
    func setRules(_ rules: [ShellValidationRule]) {
        setValidator { value in
            for rule in rules {
                if let errorMessage = rule.validate(value) {
                    return errorMessage
                }
            }
            return nil
        }
    }
}

// MARK: - ShellHaptics (统一触觉反馈)

public enum ShellHapticStyle: Sendable {
    case light
    case medium
    case heavy
    case selection
    case success
    case warning
    case error
}

@MainActor
public enum ShellHaptics {
    public static func trigger(_ style: ShellHapticStyle) {
        switch style {
        case .light:
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case .medium:
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        case .heavy:
            UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        case .selection:
            UISelectionFeedbackGenerator().selectionChanged()
        case .success:
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        case .warning:
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        case .error:
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
    }
}

// MARK: - ShellTabBarController (支持主题热切换的标签栏基类)

@MainActor
open class ShellTabBarController: UITabBarController {
    private nonisolated(unsafe) var themeObserver: NSObjectProtocol?

    open override func viewDidLoad() {
        super.viewDidLoad()
        applyTheme(ShellThemeManager.shared.current)
        themeObserver = NotificationCenter.default.addObserver(
            forName: ShellThemeManager.themeDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.applyTheme(ShellThemeManager.shared.current)
            }
        }
    }

    deinit {
        if let themeObserver {
            NotificationCenter.default.removeObserver(themeObserver)
        }
    }

    open func applyTheme(_ theme: ShellTheme) {
        let appearance = UITabBarAppearance()
        appearance.configureWithDefaultBackground()
        tabBar.standardAppearance = appearance
        tabBar.scrollEdgeAppearance = appearance
        tabBar.tintColor = theme.brandPrimary
    }
}
