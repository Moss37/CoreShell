import UIKit

/// 无障碍合规巡检问题类型
public enum ShellAccessibilityIssueKind: String, Equatable, Sendable {
    case missingLabel
    case insufficientTouchTarget
    case dynamicTypeDisabled
}

/// 单条无障碍巡检问题记录
public struct ShellAccessibilityIssue: Equatable, Sendable {
    public let viewClassName: String
    public let kind: ShellAccessibilityIssueKind
    public let detail: String

    public init(viewClassName: String, kind: ShellAccessibilityIssueKind, detail: String) {
        self.viewClassName = viewClassName
        self.kind = kind
        self.detail = detail
    }
}

/// 无障碍与动态字体自动化巡检器（可在单元测试与 Debug 调试中心中直接调用）
@MainActor
public enum ShellAccessibilityAuditor {
    public static let minimumTouchTargetDimension: CGFloat = 44.0

    /// 遍历指定根视图树，检测缺失无障碍标签、点击热区小于 44x44pt、以及未开启 Dynamic Type 的文本控件
    public static func audit(rootView: UIView) -> [ShellAccessibilityIssue] {
        var issues: [ShellAccessibilityIssue] = []
        traverse(view: rootView, issues: &issues)
        return issues
    }

    private static func traverse(view: UIView, issues: inout [ShellAccessibilityIssue]) {
        guard !view.isHidden, view.alpha > 0.01 else { return }

        let className = String(describing: type(of: view))

        if let control = view as? UIControl, control.isEnabled {
            let label = (control.accessibilityLabel ?? (control as? UIButton)?.currentTitle ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if label.isEmpty {
                issues.append(ShellAccessibilityIssue(
                    viewClassName: className,
                    kind: .missingLabel,
                    detail: "Interactive UIControl is missing accessibilityLabel or title."
                ))
            }

            let bounds = control.bounds
            if bounds.width > 0 && bounds.height > 0 &&
                (bounds.width < minimumTouchTargetDimension || bounds.height < minimumTouchTargetDimension) {
                issues.append(ShellAccessibilityIssue(
                    viewClassName: className,
                    kind: .insufficientTouchTarget,
                    detail: String(format: "Touch target %.1fx%.1fpt is smaller than 44x44pt.", bounds.width, bounds.height)
                ))
            }
        }

        if let label = view as? UILabel,
           let text = label.text,
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !label.adjustsFontForContentSizeCategory {
            issues.append(ShellAccessibilityIssue(
                viewClassName: className,
                kind: .dynamicTypeDisabled,
                detail: "UILabel displaying '\(text.prefix(20))' has adjustsFontForContentSizeCategory = false."
            ))
        }

        for subview in view.subviews {
            traverse(view: subview, issues: &issues)
        }
    }
}
