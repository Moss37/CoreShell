import UIKit

public enum ShellMetrics {
    public static let xs: CGFloat = 4
    public static let sm: CGFloat = 8
    public static let md: CGFloat = 12
    public static let lg: CGFloat = 16
    public static let xl: CGFloat = 24
    public static let xxl: CGFloat = 32

    public static let radiusSm: CGFloat = 6
    public static let radiusMd: CGFloat = 12
    public static let radiusLg: CGFloat = 16
    public static let radiusPill: CGFloat = 999
}

public enum ShellFont: Sendable {
    case display
    case title1
    case title2
    case body
    case caption
    case mono

    public func font(maxPointSize: CGFloat? = nil) -> UIFont {
        let base: UIFont
        let textStyle: UIFont.TextStyle
        switch self {
        case .display:
            base = .systemFont(ofSize: 28, weight: .bold)
            textStyle = .largeTitle
        case .title1:
            base = .systemFont(ofSize: 20, weight: .semibold)
            textStyle = .title2
        case .title2:
            base = .systemFont(ofSize: 17, weight: .semibold)
            textStyle = .headline
        case .body:
            base = .systemFont(ofSize: 15, weight: .regular)
            textStyle = .body
        case .caption:
            base = .systemFont(ofSize: 12, weight: .regular)
            textStyle = .caption1
        case .mono:
            base = .monospacedDigitSystemFont(ofSize: 15, weight: .medium)
            textStyle = .body
        }

        let metrics = UIFontMetrics(forTextStyle: textStyle)
        if let maxPointSize {
            return metrics.scaledFont(for: base, maximumPointSize: maxPointSize)
        }
        return metrics.scaledFont(for: base)
    }
}

public enum ShellColor: Sendable {
    case brandPrimary
    case bgCanvas
    case bgSurface
    case textPrimary
    case textSecondary
    case textOnBrand
    case divider
    case statusSuccess
    case statusWarning
    case statusError

    /// 返回动态 `UIColor`，每次视图重绘或主题热切换时自动解析最新 `ShellTheme`
    @MainActor
    public var uiColor: UIColor {
        let token = self
        return UIColor { traits in
            ShellThemeManager.resolveColor(for: token, traits: traits)
        }
    }
}

/// 遵循该协议的视图在 `ShellThemeManager.shared.apply(_:)` 触发时会自动收到全树热更新回调
@MainActor
public protocol ShellThemeUpdatable: AnyObject {
    func applyShellTheme(_ theme: ShellTheme)
}

public struct ShellTheme: @unchecked Sendable {
    public let brandPrimary: UIColor
    public let bgCanvas: UIColor
    public let bgSurface: UIColor
    public let textPrimary: UIColor
    public let textSecondary: UIColor
    public let textOnBrand: UIColor
    public let divider: UIColor
    public let statusSuccess: UIColor
    public let statusWarning: UIColor
    public let statusError: UIColor

    public init(
        brandPrimary: UIColor,
        bgCanvas: UIColor = .systemGroupedBackground,
        bgSurface: UIColor = .secondarySystemGroupedBackground,
        textPrimary: UIColor = .label,
        textSecondary: UIColor = .secondaryLabel,
        textOnBrand: UIColor = .white,
        divider: UIColor = .separator,
        statusSuccess: UIColor = .systemGreen,
        statusWarning: UIColor = .systemOrange,
        statusError: UIColor = .systemRed
    ) {
        self.brandPrimary = brandPrimary
        self.bgCanvas = bgCanvas
        self.bgSurface = bgSurface
        self.textPrimary = textPrimary
        self.textSecondary = textSecondary
        self.textOnBrand = textOnBrand
        self.divider = divider
        self.statusSuccess = statusSuccess
        self.statusWarning = statusWarning
        self.statusError = statusError
    }

    public static func defaultBrand(
        primary: UIColor = UIColor(red: 0.086, green: 0.467, blue: 1.0, alpha: 1.0)
    ) -> ShellTheme {
        ShellTheme(brandPrimary: primary)
    }

    public static func brand(primary: UIColor) -> ShellTheme {
        ShellTheme(brandPrimary: primary)
    }
}

@MainActor
public final class ShellThemeManager {
    public static let shared = ShellThemeManager()
    public static let themeDidChangeNotification = Notification.Name("CoreShell.ThemeDidChange")

    private final class SnapshotBox: @unchecked Sendable {
        private let lock = NSLock()
        private var theme: ShellTheme = .defaultBrand()

        func get() -> ShellTheme {
            lock.lock()
            defer { lock.unlock() }
            return theme
        }

        func set(_ newTheme: ShellTheme) {
            lock.lock()
            theme = newTheme
            lock.unlock()
        }
    }

    private nonisolated static let snapshotBox = SnapshotBox()

    public private(set) var current: ShellTheme = .defaultBrand()

    private init() {}

    internal nonisolated static func resolveColor(for token: ShellColor, traits: UITraitCollection) -> UIColor {
        let theme = snapshotBox.get()
        let base: UIColor
        switch token {
        case .brandPrimary: base = theme.brandPrimary
        case .bgCanvas: base = theme.bgCanvas
        case .bgSurface: base = theme.bgSurface
        case .textPrimary: base = theme.textPrimary
        case .textSecondary: base = theme.textSecondary
        case .textOnBrand: base = theme.textOnBrand
        case .divider: base = theme.divider
        case .statusSuccess: base = theme.statusSuccess
        case .statusWarning: base = theme.statusWarning
        case .statusError: base = theme.statusError
        }
        return base.resolvedColor(with: traits)
    }

    public func apply(_ theme: ShellTheme) {
        self.current = theme
        Self.snapshotBox.set(theme)

        UINavigationBar.appearance().tintColor = theme.brandPrimary
        UITabBar.appearance().tintColor = theme.brandPrimary

        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
        for window in windows {
            window.tintColor = theme.brandPrimary
            propagateTheme(theme, in: window)
        }

        NotificationCenter.default.post(name: Self.themeDidChangeNotification, object: nil)
    }

    private func propagateTheme(_ theme: ShellTheme, in view: UIView) {
        if let updatable = view as? ShellThemeUpdatable {
            updatable.applyShellTheme(theme)
        }
        if let tabBar = view as? UITabBar {
            tabBar.tintColor = theme.brandPrimary
        } else if let navBar = view as? UINavigationBar {
            navBar.tintColor = theme.brandPrimary
        }
        view.setNeedsDisplay()
        for subview in view.subviews {
            propagateTheme(theme, in: subview)
        }
    }
}

public enum ShellL10nKey: String, Sendable {
    case loading
    case retry
    case empty
    case confirm
    case cancel
}

public enum ShellL10n {
    private final class Store: @unchecked Sendable {
        let lock = NSLock()
        var overrides: [String: String] = [:]
    }

    private static let store = Store()
    private static let defaults: [ShellL10nKey: String] = [
        .loading: "加载中...",
        .retry: "点击重试",
        .empty: "暂无数据",
        .confirm: "确定",
        .cancel: "取消"
    ]

    public static func registerOverride(_ value: String, forKey key: String) {
        store.lock.withLock { store.overrides[key] = value }
    }

    public static func registerOverride(_ value: String, for key: ShellL10nKey) {
        registerOverride(value, forKey: key.rawValue)
    }

    public static func string(for key: ShellL10nKey) -> String {
        string(forKey: key.rawValue)
    }

    public static func string(forKey key: String) -> String {
        if let custom = store.lock.withLock({ store.overrides[key] }) {
            return custom
        }
        if let typed = ShellL10nKey(rawValue: key), let fallback = defaults[typed] {
            return fallback
        }
        return key
    }
}
