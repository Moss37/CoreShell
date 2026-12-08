import UIKit

/// 系统键盘状态快照（不可变、可跨线程传递）
public struct ShellKeyboardChange: Equatable, Sendable {
    public let isVisible: Bool
    public let frameEndInScreen: CGRect
    public let keyboardHeight: CGFloat
    public let animationDuration: TimeInterval
    public let animationCurveRawValue: Int

    public static let hidden = ShellKeyboardChange(
        isVisible: false,
        frameEndInScreen: .zero,
        keyboardHeight: 0,
        animationDuration: 0.25,
        animationCurveRawValue: UIView.AnimationCurve.easeInOut.rawValue
    )

    public init(
        isVisible: Bool,
        frameEndInScreen: CGRect,
        keyboardHeight: CGFloat,
        animationDuration: TimeInterval,
        animationCurveRawValue: Int
    ) {
        self.isVisible = isVisible
        self.frameEndInScreen = frameEndInScreen
        self.keyboardHeight = max(0, keyboardHeight)
        self.animationDuration = max(0, animationDuration)
        self.animationCurveRawValue = animationCurveRawValue
    }

    /// 转换为与系统键盘完全同频的 `UIView.AnimationOptions`
    public var animationOptions: UIView.AnimationOptions {
        let curveOption = UIView.AnimationOptions(rawValue: UInt(max(0, animationCurveRawValue)) << 16)
        return [curveOption, .beginFromCurrentState]
    }

    /// 精确计算键盘在指定容器视图底部造成的真实遮挡高度（自动扣除 TabBar、SafeArea、Sheet 底部偏移）
    @MainActor
    public func overlapHeight(in containerView: UIView) -> CGFloat {
        guard isVisible, keyboardHeight > 0, containerView.window != nil else {
            return 0
        }
        let keyboardFrameInContainer = containerView.convert(frameEndInScreen, from: nil)
        let overlap = containerView.bounds.maxY - keyboardFrameInContainer.minY
        return max(0, overlap)
    }
}

/// 键盘监听令牌：释放时自动注销监听，避免内存泄漏
@MainActor
public final class ShellKeyboardObserverToken {
    private var cancelAction: (@MainActor () -> Void)?

    internal init(cancelAction: @escaping @MainActor () -> Void) {
        self.cancelAction = cancelAction
    }

    public func invalidate() {
        cancelAction?()
        cancelAction = nil
    }

    deinit {
        let action = cancelAction
        cancelAction = nil
        if let action {
            Task { @MainActor in
                action()
            }
        }
    }
}

/// CoreShell 统一键盘管理器：
/// - 统一监听 `keyboardWillChangeFrame` / `keyboardWillHide`（覆盖弹出、收起、候选栏高度变化、外接键盘与分屏）
/// - 提供基于容器坐标系的精确 `overlapHeight(in:)`，自动适配 TabBar、安全区与弹窗 Sheet
/// - 提供 `observe(_:)`、`bind(bottomConstraint:in:)` 与同频动画辅助方法 `animate(alongside:animations:)`
@MainActor
public final class ShellKeyboardManager {
    public static let shared = ShellKeyboardManager()

    public private(set) var currentState: ShellKeyboardChange = .hidden

    private var observers: [UUID: @MainActor (ShellKeyboardChange) -> Void] = [:]
    private nonisolated(unsafe) var notificationTokens: [NSObjectProtocol] = []

    public init(notificationCenter: NotificationCenter = .default) {
        let willChange = notificationCenter.addObserver(
            forName: UIResponder.keyboardWillChangeFrameNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let userInfo = note.userInfo ?? [:]
            let frameEnd = (userInfo[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect) ?? .zero
            let duration = (userInfo[UIResponder.keyboardAnimationDurationUserInfoKey] as? TimeInterval) ?? 0.25
            let curve = (userInfo[UIResponder.keyboardAnimationCurveUserInfoKey] as? Int) ?? UIView.AnimationCurve.easeInOut.rawValue
            Self.performOnMainSync {
                guard let self else { return }
                self.handleKeyboardEvent(
                    frameEnd: frameEnd,
                    duration: duration,
                    curveRawValue: curve,
                    isHiding: false,
                    screenBounds: self.activeScreenBounds()
                )
            }
        }
        let willHide = notificationCenter.addObserver(
            forName: UIResponder.keyboardWillHideNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let userInfo = note.userInfo ?? [:]
            let frameEnd = (userInfo[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect) ?? .zero
            let duration = (userInfo[UIResponder.keyboardAnimationDurationUserInfoKey] as? TimeInterval) ?? 0.25
            let curve = (userInfo[UIResponder.keyboardAnimationCurveUserInfoKey] as? Int) ?? UIView.AnimationCurve.easeInOut.rawValue
            Self.performOnMainSync {
                guard let self else { return }
                self.handleKeyboardEvent(
                    frameEnd: frameEnd,
                    duration: duration,
                    curveRawValue: curve,
                    isHiding: true,
                    screenBounds: self.activeScreenBounds()
                )
            }
        }
        notificationTokens = [willChange, willHide]
    }

    deinit {
        for token in notificationTokens {
            NotificationCenter.default.removeObserver(token)
        }
    }

    /// 订阅键盘高度与显隐变化；返回令牌释放时自动取消订阅
    public func observe(_ handler: @escaping @MainActor (ShellKeyboardChange) -> Void) -> ShellKeyboardObserverToken {
        let id = UUID()
        observers[id] = handler
        return ShellKeyboardObserverToken { [weak self] in
            self?.observers.removeValue(forKey: id)
        }
    }

    /// 一键将任意视图的底部约束绑定到键盘上沿（自动计算容器内真实遮挡高度并同步键盘曲线动画）
    /// - Parameters:
    ///   - bottomConstraint: 通常为 `targetView.bottomAnchor == containerView.bottomAnchor`（向上抬升时 `constant` 为负值）
    ///   - containerView: 作为坐标系参考的父容器视图
    ///   - baseConstant: 键盘收起时的基准 `constant`（默认 `0`）
    ///   - extraSpacing: 键盘弹出时与键盘顶部的额外间距（默认 `0`）
    ///   - invertedSign: 若约束方向为 `container.bottomAnchor - target.bottomAnchor`（正值抬升）则传 `true`，默认 `false`（负值抬升）
    public func bind(
        bottomConstraint: NSLayoutConstraint,
        in containerView: UIView,
        baseConstant: CGFloat = 0,
        extraSpacing: CGFloat = 0,
        invertedSign: Bool = false,
        animated: Bool = true,
        onDidUpdate: (@MainActor (ShellKeyboardChange, CGFloat) -> Void)? = nil
    ) -> ShellKeyboardObserverToken {
        observe { [weak containerView, weak bottomConstraint] change in
            guard let containerView, let bottomConstraint else { return }
            let overlap = change.overlapHeight(in: containerView)
            let lift = overlap > 0 ? (overlap + extraSpacing) : 0
            let targetConstant = invertedSign ? (baseConstant + lift) : (baseConstant - lift)
            let apply = {
                bottomConstraint.constant = targetConstant
                containerView.layoutIfNeeded()
                onDidUpdate?(change, overlap)
            }
            if animated && change.animationDuration > 0 && containerView.window != nil {
                Self.animate(alongside: change, animations: apply)
            } else {
                apply()
            }
        }
    }

    /// 与系统键盘完全同频（相同时长与曲线）地执行布局动画
    public static func animate(
        alongside change: ShellKeyboardChange,
        animations: () -> Void,
        completion: (@MainActor (Bool) -> Void)? = nil
    ) {
        guard change.animationDuration > 0 else {
            animations()
            completion?(true)
            return
        }
        UIView.animate(
            withDuration: change.animationDuration,
            delay: 0,
            options: change.animationOptions,
            animations: animations,
            completion: completion
        )
    }

    /// 全局收起当前活跃键盘
    public func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    // MARK: - 内部通知解析（同时开放供单元测试确定性模拟）

    internal func handleKeyboardEvent(
        frameEnd: CGRect,
        duration: TimeInterval,
        curveRawValue: Int,
        isHiding: Bool,
        screenBounds: CGRect
    ) {
        let visibleHeight: CGFloat
        if isHiding || frameEnd.isEmpty {
            visibleHeight = 0
        } else {
            let intersection = screenBounds.intersection(frameEnd)
            visibleHeight = intersection.isNull ? 0 : max(0, screenBounds.maxY - intersection.minY)
        }

        let isVisible = visibleHeight > 0.5
        let change = ShellKeyboardChange(
            isVisible: isVisible,
            frameEndInScreen: isVisible ? frameEnd : .zero,
            keyboardHeight: visibleHeight,
            animationDuration: duration,
            animationCurveRawValue: curveRawValue
        )
        currentState = change

        let snapshotObservers = Array(observers.values)
        for handler in snapshotObservers {
            handler(change)
        }
    }

    private func activeScreenBounds() -> CGRect {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let active = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first {
            return active.screen.bounds
        }
        return UIScreen.main.bounds
    }

    private nonisolated static func performOnMainSync(_ work: @MainActor @escaping @Sendable () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated(work)
        } else {
            DispatchQueue.main.async {
                MainActor.assumeIsolated(work)
            }
        }
    }
}
