import UIKit

/// iPad / Mac Catalyst 分栏目标列
public enum ShellSplitColumn: Sendable {
    case primary
    case supplementary
    case secondary
}

/// 多形态自适应路由器：
/// - iPad 宽屏分栏模式下自动向指定 UISplitViewController 列展示目标页
/// - iPhone 紧凑屏下自动回退至标准 UINavigationController Push
/// - 多窗口（UIWindowScene）下支持按 ShellSceneContext 精准路由
@MainActor
public final class ShellAdaptiveRouter {
    public static let shared = ShellAdaptiveRouter()

    private init() {}

    /// 自适应展示控制器（自动识别 UISplitViewController 与常规导航栈）
    @discardableResult
    public func show(
        _ viewController: UIViewController,
        preferredColumn: ShellSplitColumn = .secondary,
        in sceneContext: ShellSceneContext? = nil,
        animated: Bool = true
    ) -> Bool {
        let targetWindow = sceneContext?.window ?? UIApplication.shellKeyWindow
        if let splitVC = resolveSplitViewController(from: targetWindow?.rootViewController),
           !splitVC.isCollapsed {
            switch preferredColumn {
            case .primary:
                splitVC.setViewController(viewController, for: .primary)
            case .supplementary:
                splitVC.setViewController(viewController, for: .supplementary)
            case .secondary:
                if let secondaryNav = splitVC.viewController(for: .secondary) as? UINavigationController {
                    secondaryNav.pushViewController(viewController, animated: animated)
                } else {
                    let nav = UINavigationController(rootViewController: viewController)
                    splitVC.setViewController(nav, for: .secondary)
                }
            }
            return true
        }

        if let nav = sceneContext?.rootNavigationController ?? resolveNavigationController(from: targetWindow?.rootViewController) {
            nav.pushViewController(viewController, animated: animated)
            return true
        }

        if let top = UIApplication.shellTopViewController {
            if let nav = top.navigationController {
                nav.pushViewController(viewController, animated: animated)
            } else {
                top.present(UINavigationController(rootViewController: viewController), animated: animated)
            }
            return true
        }
        return false
    }

    private func resolveSplitViewController(from root: UIViewController?) -> UISplitViewController? {
        if let split = root as? UISplitViewController {
            return split
        }
        if let tab = root as? UITabBarController {
            return tab.selectedViewController as? UISplitViewController
        }
        return nil
    }

    private func resolveNavigationController(from root: UIViewController?) -> UINavigationController? {
        if let nav = root as? UINavigationController {
            return nav
        }
        if let tab = root as? UITabBarController {
            return tab.selectedViewController as? UINavigationController
        }
        if let split = root as? UISplitViewController {
            return split.viewController(for: .compact) as? UINavigationController
                ?? split.viewController(for: .secondary) as? UINavigationController
                ?? split.viewController(for: .primary) as? UINavigationController
        }
        return nil
    }
}

/// iPad / Mac Catalyst 外接键盘快捷键描述符
public struct ShellKeyShortcut: Equatable, Sendable {
    public let input: String
    public let modifierFlagsRawValue: Int
    public let discoverabilityTitle: String

    public init(input: String, modifierFlags: UIKeyModifierFlags, discoverabilityTitle: String) {
        self.input = input
        self.modifierFlagsRawValue = modifierFlags.rawValue
        self.discoverabilityTitle = discoverabilityTitle
    }

    public func makeKeyCommand(action: Selector) -> UIKeyCommand {
        let command = UIKeyCommand(
            input: input,
            modifierFlags: UIKeyModifierFlags(rawValue: modifierFlagsRawValue),
            action: action
        )
        command.discoverabilityTitle = discoverabilityTitle
        return command
    }
}
