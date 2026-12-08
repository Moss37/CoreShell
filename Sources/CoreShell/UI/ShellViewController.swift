import UIKit

public enum ShellViewState {
    case content
    case loading(message: String? = nil)
    case empty(title: String = ShellL10n.string(for: .empty))
    case error(ShellError, retry: (@MainActor () -> Void)? = nil)
}

public enum ShellNavigationBarStyle: Sendable {
    case standard
    case transparent
    case hidden
}

/// 标准化页面基类：统一状态机、模板生命周期与自动取消托管任务
@MainActor
open class ShellViewController: UIViewController {
    private struct ManagedTaskEntry {
        let id: UUID
        let task: Task<Void, Never>
    }

    private var managedTasks: [String: ManagedTaskEntry] = [:]
    private var stateOverlayView: UIView?
    private nonisolated(unsafe) var themeObserver: NSObjectProtocol?
    private nonisolated(unsafe) var keyboardObservers: [NSObjectProtocol] = []
    public private(set) var currentState: ShellViewState = .content

    open var navigationBarStyle: ShellNavigationBarStyle { .standard }
    open var observesKeyboard: Bool { false }

    open override func viewDidLoad() {
        super.viewDidLoad()
        applyTheme(ShellThemeManager.shared.current)
        observeThemeChanges()
        if observesKeyboard {
            observeKeyboardChanges()
        }
        setupUI()
        setupConstraints()
        bindData()
    }

    open override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        applyNavigationBarStyle()
    }

    deinit {
        for entry in managedTasks.values {
            entry.task.cancel()
        }
        if let themeObserver {
            NotificationCenter.default.removeObserver(themeObserver)
        }
        for observer in keyboardObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    /// 子类覆写：运行时主题热切换回调（默认更新页面背景色）
    open func applyTheme(_ theme: ShellTheme) {
        view.backgroundColor = theme.bgCanvas
    }

    /// 子类覆写：当 `observesKeyboard == true` 时接收键盘高度变化
    open func keyboardHeightDidChange(_ height: CGFloat, duration: TimeInterval) {}

    /// 子类覆写：构建视图层级
    open func setupUI() {}

    /// 子类覆写：配置约束
    open func setupConstraints() {}

    /// 子类覆写：发起数据加载与状态绑定
    open func bindData() {}

    /// 启动与页面生命周期绑定的异步任务；同 key 重入会取消前序任务，并通过独立任务 ID 防止旧任务延迟结束误删新任务记录
    public func launchTask(
        key: String = UUID().uuidString,
        priority: TaskPriority? = nil,
        operation: @escaping @MainActor () async -> Void
    ) {
        managedTasks[key]?.task.cancel()
        let taskID = UUID()
        let task = Task(priority: priority) { @MainActor [weak self] in
            await operation()
            if self?.managedTasks[key]?.id == taskID {
                self?.managedTasks.removeValue(forKey: key)
            }
        }
        managedTasks[key] = ManagedTaskEntry(id: taskID, task: task)
    }

    /// 供单元测试等待当前页面所有托管任务执行完毕
    public func waitForTasks() async {
        let entries = Array(managedTasks.values)
        for entry in entries {
            await entry.task.value
        }
    }

    public func cancelTask(key: String) {
        managedTasks[key]?.task.cancel()
        managedTasks.removeValue(forKey: key)
    }

    /// 查询指定 key 当前是否仍有活跃托管任务
    public func hasActiveTask(key: String) -> Bool {
        managedTasks[key] != nil
    }

    public func showState(_ state: ShellViewState) {
        currentState = state
        stateOverlayView?.removeFromSuperview()
        stateOverlayView = nil

        switch state {
        case .content:
            return
        case .loading(let message):
            let overlay = makeOverlayContainer()
            let stack = UIStackView()
            stack.axis = .vertical
            stack.alignment = .center
            stack.spacing = ShellMetrics.sm

            let indicator = UIActivityIndicatorView(style: .medium)
            indicator.startAnimating()
            stack.addArrangedSubview(indicator)

            let label = ShellLabel(style: .caption, color: .textSecondary)
            label.text = message.or(ShellL10n.string(for: .loading))
            stack.addArrangedSubview(label)

            overlay.addSubview(stack)
            stack.shell.centerInSuperview()
            attachOverlay(overlay)

        case .empty(let title):
            let overlay = makeOverlayContainer()
            let label = ShellLabel(style: .body, color: .textSecondary)
            label.text = title
            overlay.addSubview(label)
            label.shell.centerInSuperview()
            attachOverlay(overlay)

        case .error(let error, let retry):
            let overlay = makeOverlayContainer()
            let stack = UIStackView()
            stack.axis = .vertical
            stack.alignment = .center
            stack.spacing = ShellMetrics.md

            let label = ShellLabel(style: .body, color: .textSecondary)
            label.text = error.localizedDescription
            label.numberOfLines = 0
            label.textAlignment = .center
            stack.addArrangedSubview(label)

            if let retry {
                let button = ShellButton(ShellL10n.string(for: .retry), variant: .secondary)
                button.onTap(retry)
                stack.addArrangedSubview(button)
            }

            overlay.addSubview(stack)
            stack.shell.centerInSuperview()
            attachOverlay(overlay)
        }
    }

    private func observeThemeChanges() {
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

    private func observeKeyboardChanges() {
        let showObs = NotificationCenter.default.addObserver(
            forName: UIResponder.keyboardWillShowNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let height = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect)?.height
            let duration = (note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? TimeInterval)
            Task { @MainActor [weak self] in
                self?.keyboardHeightDidChange(height.orZero, duration: duration.or(0.25))
            }
        }
        let hideObs = NotificationCenter.default.addObserver(
            forName: UIResponder.keyboardWillHideNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let duration = (note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? TimeInterval)
            Task { @MainActor [weak self] in
                self?.keyboardHeightDidChange(0, duration: duration.or(0.25))
            }
        }
        keyboardObservers = [showObs, hideObs]
    }

    private func makeOverlayContainer() -> UIView {
        let container = UIView()
        container.backgroundColor = ShellColor.bgCanvas.uiColor
        return container
    }

    private func attachOverlay(_ overlay: UIView) {
        view.addSubview(overlay)
        overlay.shell.pinEdges(to: view.safeAreaLayoutGuide)
        stateOverlayView = overlay
    }

    private func applyNavigationBarStyle() {
        switch navigationBarStyle {
        case .standard:
            navigationController?.setNavigationBarHidden(false, animated: true)
            let appearance = UINavigationBarAppearance()
            appearance.configureWithDefaultBackground()
            navigationItem.standardAppearance = appearance
            navigationItem.scrollEdgeAppearance = appearance
        case .transparent:
            navigationController?.setNavigationBarHidden(false, animated: true)
            let appearance = UINavigationBarAppearance()
            appearance.configureWithTransparentBackground()
            navigationItem.standardAppearance = appearance
            navigationItem.scrollEdgeAppearance = appearance
        case .hidden:
            navigationController?.setNavigationBarHidden(true, animated: true)
        }
    }
}

@MainActor
open class ShellNavigationController: UINavigationController, UIGestureRecognizerDelegate {
    open override func viewDidLoad() {
        super.viewDidLoad()
        interactivePopGestureRecognizer?.delegate = self
    }

    public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        viewControllers.count > 1
    }
}
