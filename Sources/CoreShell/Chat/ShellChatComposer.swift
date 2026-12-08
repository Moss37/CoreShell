import UIKit

/// 默认 UIKit 聊天输入栏：
/// - 支持快速接入（文字、按住说话、表情面板、「＋」面板）、局部视图插槽替换，或与 `ShellChatComposerController` 解耦用于完全自定义 UI
/// - 正确处理中文输入法拼音组词（`markedTextRange != nil` 时不误发），多行增高到上限后自动内部滚动
@MainActor
public final class ShellChatComposer: UIView, UITextViewDelegate {
    public let controller: ShellChatComposerController

    public var onEvent: (@MainActor (ShellChatComposerEvent) -> Void)? {
        didSet { controller.onEvent = onEvent }
    }

    /// 辅助操作开关：为 `true` 时语音按钮改为“点击开始 / 再次点击结束”
    public var useTapToRecordMode: Bool = false {
        didSet { updateHoldToTalkTitle() }
    }
    /// 是否由 `ShellChatComposer` 自动借助 `ShellKeyboardManager` 管理键盘高度避让（默认开启）
    public var isAutomaticKeyboardAvoidanceEnabled: Bool = true {
        didSet {
            if !isAutomaticKeyboardAvoidanceEnabled {
                updateKeyboardSpacer(height: 0, change: nil)
            }
        }
    }
    /// 当前由键盘管理器计算出的底部避让高度
    public private(set) var currentKeyboardOverlapHeight: CGFloat = 0
    /// 键盘避让高度变化回调（可用于消息列表自动滚动到底部）
    public var onKeyboardHeightChange: (@MainActor (_ overlapHeight: CGFloat, _ change: ShellKeyboardChange) -> Void)?

    public let textView = UITextView()
    public let voiceModeButton = UIButton(type: .system)
    public let emojiModeButton = UIButton(type: .system)
    public let moreModeButton = UIButton(type: .system)
    public private(set) var sendButton: UIButton
    public let holdToTalkButton = UIButton(type: .system)

    public var isEmojiPanelVisible: Bool { !panelContainer.isHidden && controller.state.mode == .emoji }
    public var isMorePanelVisible: Bool { !panelContainer.isHidden && controller.state.mode == .more }
    public var isVoiceStatusVisible: Bool { !voiceStatusBanner.isHidden }

    private let rootStack = UIStackView()
    private let voiceStatusBanner = UIView()
    private let voiceStatusLabel = ShellLabel(style: .caption, color: .textOnBrand)
    private let topBar = UIStackView()
    private let inputContainer = UIView()
    private let placeholderLabel = ShellLabel(style: .body, color: .textSecondary)
    private let sendButtonSlot = UIView()
    private let panelContainer = UIView()
    private let keyboardSpacerView = UIView()

    private let keyboardManager: ShellKeyboardManager
    private var keyboardObserverToken: ShellKeyboardObserverToken?

    private var defaultEmojiPanel: ShellChatEmojiPanelView?
    private var defaultMorePanel: UIView?
    private var customEmojiPanel: UIView?
    private var customMorePanel: UIView?
    private var customVoiceStatusView: UIView?
    private var actionTileBuilder: (@MainActor (ShellChatComposerAction) -> UIView)?

    private var textViewHeightConstraint: NSLayoutConstraint!
    private var panelHeightConstraint: NSLayoutConstraint!
    private var keyboardSpacerHeightConstraint: NSLayoutConstraint!
    private var isSyncingTextFromController = false
    private var voicePressStartY: CGFloat = 0
    private nonisolated(unsafe) var backgroundObserver: NSObjectProtocol?

    public init(
        controller: ShellChatComposerController = ShellChatComposerController(),
        panelHeight: CGFloat = 268,
        keyboardManager: ShellKeyboardManager = .shared
    ) {
        self.controller = controller
        self.keyboardManager = keyboardManager
        let defaultSend = ShellButton("发送", variant: .primary)
        self.sendButton = defaultSend
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = ShellColor.bgSurface.uiColor

        setupHierarchy(panelHeight: max(180, panelHeight))
        bindController()
        observeKeyboard()
        observeBackgroundLifecycle()
        apply(state: controller.state)
    }

    public convenience init(
        configuration: ShellChatComposerConfiguration = .default,
        voiceRecorder: (any ShellVoiceRecording)? = nil,
        panelHeight: CGFloat = 268,
        keyboardManager: ShellKeyboardManager = .shared
    ) {
        self.init(
            controller: ShellChatComposerController(
                configuration: configuration,
                voiceRecorder: voiceRecorder
            ),
            panelHeight: panelHeight,
            keyboardManager: keyboardManager
        )
    }

    deinit {
        if let backgroundObserver {
            NotificationCenter.default.removeObserver(backgroundObserver)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: - 局部视图定制插槽（复用同一套 controller 逻辑）

    public func setEmojiPanelView(_ view: UIView?) {
        customEmojiPanel = view
        if controller.state.mode == .emoji {
            renderActivePanel(for: .emoji)
        }
    }

    public func setMorePanelView(_ view: UIView?) {
        customMorePanel = view
        if controller.state.mode == .more {
            renderActivePanel(for: .more)
        }
    }

    public func setVoiceStatusView(_ view: UIView?) {
        customVoiceStatusView?.removeFromSuperview()
        customVoiceStatusView = view
        if let view {
            voiceStatusLabel.isHidden = true
            view.translatesAutoresizingMaskIntoConstraints = false
            voiceStatusBanner.addSubview(view)
            view.shell.pinEdges(to: voiceStatusBanner)
        } else {
            voiceStatusLabel.isHidden = false
        }
    }

    public func setActionTileBuilder(_ builder: (@MainActor (ShellChatComposerAction) -> UIView)?) {
        actionTileBuilder = builder
        defaultMorePanel = nil
        if controller.state.mode == .more {
            renderActivePanel(for: .more)
        }
    }

    public func setSendButton(_ button: UIButton) {
        sendButton.removeFromSuperview()
        sendButton = button
        button.translatesAutoresizingMaskIntoConstraints = false
        button.removeTarget(self, action: #selector(handleSendTap), for: .touchUpInside)
        button.addTarget(self, action: #selector(handleSendTap), for: .touchUpInside)
        sendButtonSlot.addSubview(button)
        button.shell.pinEdges(to: sendButtonSlot)
        sendButton.isEnabled = controller.state.canSendText
    }

    /// 供测试或键盘回车逻辑判断当前是否正在输入法组词
    public func handleReturnKeyPress() -> Bool {
        guard textView.markedTextRange == nil else {
            // 中文拼音候选确认优先，绝不误发送
            return true
        }
        guard controller.configuration.returnKeySubmits else {
            return true
        }
        _ = controller.submitCurrentText()
        return false
    }

    /// 统一收起系统键盘与表情/「＋」功能面板
    public func dismissInput() {
        if textView.isFirstResponder {
            textView.resignFirstResponder()
        }
        if controller.state.mode == .emoji || controller.state.mode == .more {
            controller.setMode(.text)
        }
        updateKeyboardSpacer(height: 0, change: nil)
    }

    // MARK: - UITextViewDelegate

    public func textViewDidBeginEditing(_ textView: UITextView) {
        if controller.state.mode != .text {
            controller.setMode(.text)
        }
    }

    public func textViewDidChange(_ textView: UITextView) {
        guard !isSyncingTextFromController else { return }
        // 组词期间不同步截断，避免打断中文拼音候选
        if textView.markedTextRange == nil {
            controller.updateDraft(text: textView.text ?? "", selectedRange: textView.selectedRange)
        }
        placeholderLabel.isHidden = !(textView.text ?? "").isEmpty
        updateTextViewHeight()
    }

    public func textViewDidChangeSelection(_ textView: UITextView) {
        guard !isSyncingTextFromController, textView.markedTextRange == nil else { return }
        controller.updateSelection(textView.selectedRange)
    }

    public func textView(
        _ textView: UITextView,
        shouldChangeTextIn range: NSRange,
        replacementText text: String
    ) -> Bool {
        if text == "\n" {
            return handleReturnKeyPress()
        }
        if textView.markedTextRange == nil,
           let limit = controller.configuration.characterLimit {
            let current = (textView.text ?? "") as NSString
            let next = current.replacingCharacters(in: range, with: text)
            if next.count > limit {
                return false
            }
        }
        return true
    }

    // MARK: - 内部绑定与状态渲染

    private func bindController() {
        controller.onStateChange = { [weak self] state in
            self?.apply(state: state)
        }
    }

    private func observeKeyboard() {
        keyboardObserverToken = keyboardManager.observe { [weak self] change in
            self?.handleKeyboardChange(change)
        }
    }

    private func handleKeyboardChange(_ change: ShellKeyboardChange) {
        guard isAutomaticKeyboardAvoidanceEnabled else { return }

        guard change.isVisible else {
            updateKeyboardSpacer(height: 0, change: change)
            return
        }

        // 仅当自身在屏幕可见、处于文字输入态且输入框正在编辑时才抬升，避免被无关控件弹出键盘误触发
        guard window != nil, !isHidden, alpha > 0.01, let container = superview else { return }
        guard textView.isFirstResponder else { return }
        if controller.state.mode == .emoji || controller.state.mode == .more {
            return
        }

        let overlap = change.overlapHeight(in: container)
        updateKeyboardSpacer(height: overlap, change: change)
    }

    private func updateKeyboardSpacer(height: CGFloat, change: ShellKeyboardChange?) {
        let clamped = max(0, height)
        let changed = abs(currentKeyboardOverlapHeight - clamped) > 0.5
        currentKeyboardOverlapHeight = clamped

        let applyLayout: @MainActor () -> Void = {
            self.keyboardSpacerHeightConstraint.constant = clamped
            self.keyboardSpacerView.isHidden = clamped <= 0.5
            self.superview?.layoutIfNeeded()
        }

        if let change, changed, window != nil {
            ShellKeyboardManager.animate(alongside: change, animations: applyLayout)
        } else {
            applyLayout()
        }

        if let change, changed {
            onKeyboardHeightChange?(clamped, change)
        }
    }

    private func observeBackgroundLifecycle() {
        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.controller.handleVoiceInterruption()
            }
        }
    }

    private func apply(state: ShellChatComposerState) {
        // 1. 同步文字与选区（避免与 UITextView 回调死循环）
        isSyncingTextFromController = true
        if textView.markedTextRange == nil {
            if textView.text != state.draft.text {
                textView.text = state.draft.text
            }
            if textView.selectedRange != state.draft.selectedRange {
                textView.selectedRange = state.draft.selectedRange
            }
        }
        isSyncingTextFromController = false

        placeholderLabel.isHidden = !state.draft.text.isEmpty
        sendButton.isEnabled = state.canSendText
        sendButton.alpha = state.canSendText ? 1.0 : 0.45
        defaultEmojiPanel?.setSendEnabled(state.canSendText)
        updateTextViewHeight()

        // 2. 切换文字输入区与“按住说话”按钮
        let isVoiceMode = (state.mode == .voice)
        textView.isHidden = isVoiceMode
        placeholderLabel.isHidden = isVoiceMode || !state.draft.text.isEmpty
        holdToTalkButton.isHidden = !isVoiceMode

        voiceModeButton.setImage(
            UIImage(systemName: isVoiceMode ? "keyboard" : "waveform.circle"),
            for: .normal
        )
        voiceModeButton.accessibilityLabel = isVoiceMode ? "切换到文字输入" : "切换到语音输入"

        emojiModeButton.setImage(
            UIImage(systemName: state.mode == .emoji ? "keyboard" : "face.smiling"),
            for: .normal
        )
        emojiModeButton.accessibilityLabel = state.mode == .emoji ? "收起表情面板" : "打开表情面板"

        moreModeButton.accessibilityLabel = state.mode == .more ? "收起更多功能" : "打开更多功能"

        // 3. 面板显隐与键盘焦点协调
        switch state.mode {
        case .text:
            panelContainer.isHidden = true
        case .voice:
            panelContainer.isHidden = true
            updateKeyboardSpacer(height: 0, change: nil)
            if textView.isFirstResponder { textView.resignFirstResponder() }
        case .emoji, .more:
            updateKeyboardSpacer(height: 0, change: nil)
            if textView.isFirstResponder { textView.resignFirstResponder() }
            renderActivePanel(for: state.mode)
            panelContainer.isHidden = false
        }

        // 4. 录音浮层提示
        switch state.voiceState {
        case .idle:
            voiceStatusBanner.isHidden = true
        case .requestingPermission:
            voiceStatusBanner.isHidden = false
            voiceStatusBanner.backgroundColor = ShellColor.brandPrimary.uiColor
            voiceStatusLabel.text = "正在请求麦克风权限..."
        case let .recording(willCancel):
            voiceStatusBanner.isHidden = false
            voiceStatusBanner.backgroundColor = willCancel ? ShellColor.statusError.uiColor : ShellColor.brandPrimary.uiColor
            voiceStatusLabel.text = willCancel ? "松开手指，取消发送" : "正在录音，上滑取消"
        }
        updateHoldToTalkTitle()
    }

    private func updateHoldToTalkTitle() {
        switch controller.state.voiceState {
        case .idle:
            holdToTalkButton.setTitle(useTapToRecordMode ? "点击开始录音" : "按住 说话", for: .normal)
        case .requestingPermission:
            holdToTalkButton.setTitle("等待麦克风授权...", for: .normal)
        case let .recording(willCancel):
            if useTapToRecordMode {
                holdToTalkButton.setTitle("点击结束并发送", for: .normal)
            } else {
                holdToTalkButton.setTitle(willCancel ? "松开 取消" : "松开 发送", for: .normal)
            }
        }
    }

    private func updateTextViewHeight() {
        let font = textView.font ?? UIFont.preferredFont(forTextStyle: .body)
        let lineHeight = font.lineHeight
        let verticalPadding = textView.textContainerInset.top + textView.textContainerInset.bottom
        let minHeight = max(36, ceil(lineHeight + verticalPadding))
        let maxHeight = ceil(lineHeight * CGFloat(controller.configuration.maxVisibleLines) + verticalPadding)

        let fittingWidth = max(120, textView.bounds.width > 0 ? textView.bounds.width : 200)
        let needed = textView.sizeThatFits(CGSize(width: fittingWidth, height: .greatestFiniteMagnitude)).height
        let clamped = min(maxHeight, max(minHeight, needed))
        textView.isScrollEnabled = needed > maxHeight + 1
        if abs(textViewHeightConstraint.constant - clamped) > 0.5 {
            textViewHeightConstraint.constant = clamped
            invalidateIntrinsicContentSize()
        }
    }

    // MARK: - 面板构建

    private func renderActivePanel(for mode: ShellChatComposerMode) {
        panelContainer.subviews.forEach { $0.removeFromSuperview() }
        let viewToShow: UIView
        switch mode {
        case .emoji:
            viewToShow = customEmojiPanel ?? getOrCreateDefaultEmojiPanel()
        case .more:
            viewToShow = customMorePanel ?? getOrCreateDefaultMorePanel()
        case .text, .voice:
            return
        }
        viewToShow.translatesAutoresizingMaskIntoConstraints = false
        panelContainer.addSubview(viewToShow)
        viewToShow.shell.pinEdges(to: panelContainer)
    }

    private func getOrCreateDefaultEmojiPanel() -> UIView {
        if let existing = defaultEmojiPanel {
            existing.setSendEnabled(controller.state.canSendText)
            return existing
        }
        let panel = ShellChatEmojiPanelView(categories: controller.configuration.emojiCategories)
        panel.setSendEnabled(controller.state.canSendText)
        panel.onSelectEmoji = { [weak self] item in
            self?.controller.insertText(item.symbol)
        }
        panel.onDeleteBackward = { [weak self] in
            self?.controller.deleteBackward()
        }
        panel.onSend = { [weak self] in
            _ = self?.controller.submitCurrentText()
        }
        defaultEmojiPanel = panel
        return panel
    }

    private func getOrCreateDefaultMorePanel() -> UIView {
        if let existing = defaultMorePanel { return existing }
        let panel = ShellChatMorePanelView(
            actions: controller.configuration.actions,
            tileBuilder: actionTileBuilder
        ) { [weak self] action in
            self?.controller.triggerAction(action)
        }
        defaultMorePanel = panel
        return panel
    }

    // MARK: - 内部布局搭建

    private func setupHierarchy(panelHeight: CGFloat) {
        let topDivider = UIView()
        topDivider.backgroundColor = ShellColor.divider.uiColor
        topDivider.translatesAutoresizingMaskIntoConstraints = false
        topDivider.heightAnchor.constraint(equalToConstant: 0.5).isActive = true

        voiceStatusBanner.isHidden = true
        voiceStatusBanner.backgroundColor = ShellColor.brandPrimary.uiColor
        voiceStatusBanner.translatesAutoresizingMaskIntoConstraints = false
        voiceStatusLabel.textAlignment = .center
        voiceStatusBanner.addSubview(voiceStatusLabel)
        NSLayoutConstraint.activate([
            voiceStatusLabel.topAnchor.constraint(equalTo: voiceStatusBanner.topAnchor, constant: 6),
            voiceStatusLabel.bottomAnchor.constraint(equalTo: voiceStatusBanner.bottomAnchor, constant: -6),
            voiceStatusLabel.leadingAnchor.constraint(equalTo: voiceStatusBanner.leadingAnchor, constant: ShellMetrics.md),
            voiceStatusLabel.trailingAnchor.constraint(equalTo: voiceStatusBanner.trailingAnchor, constant: -ShellMetrics.md)
        ])

        configureIconButton(voiceModeButton, symbol: "waveform.circle", action: #selector(handleVoiceModeTap))
        configureIconButton(emojiModeButton, symbol: "face.smiling", action: #selector(handleEmojiModeTap))
        configureIconButton(moreModeButton, symbol: "plus.circle", action: #selector(handleMoreModeTap))

        voiceModeButton.isHidden = !controller.configuration.enableVoice
        emojiModeButton.isHidden = !controller.configuration.enableEmoji
        moreModeButton.isHidden = !controller.configuration.enableMore

        // 输入区
        inputContainer.backgroundColor = ShellColor.bgCanvas.uiColor
        inputContainer.layer.cornerRadius = ShellMetrics.radiusSm
        inputContainer.translatesAutoresizingMaskIntoConstraints = false

        textView.delegate = self
        textView.font = UIFont.preferredFont(forTextStyle: .body)
        textView.adjustsFontForContentSizeCategory = true
        textView.backgroundColor = .clear
        textView.textColor = ShellColor.textPrimary.uiColor
        textView.textContainerInset = UIEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        textView.returnKeyType = controller.configuration.returnKeySubmits ? .send : .default
        textView.isScrollEnabled = false
        textView.accessibilityLabel = "消息输入框"
        textView.translatesAutoresizingMaskIntoConstraints = false
        textViewHeightConstraint = textView.heightAnchor.constraint(equalToConstant: 36)
        textViewHeightConstraint.isActive = true

        placeholderLabel.text = controller.configuration.placeholder
        placeholderLabel.isUserInteractionEnabled = false
        placeholderLabel.translatesAutoresizingMaskIntoConstraints = false

        holdToTalkButton.isHidden = true
        holdToTalkButton.setTitleColor(ShellColor.textPrimary.uiColor, for: .normal)
        holdToTalkButton.titleLabel?.font = UIFont.preferredFont(forTextStyle: .callout)
        holdToTalkButton.titleLabel?.adjustsFontForContentSizeCategory = true
        holdToTalkButton.accessibilityLabel = "按住说话"
        holdToTalkButton.translatesAutoresizingMaskIntoConstraints = false
        holdToTalkButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 36).isActive = true
        holdToTalkButton.addTarget(self, action: #selector(handleVoiceTouchDown(_:forEvent:)), for: .touchDown)
        holdToTalkButton.addTarget(self, action: #selector(handleVoiceTouchDrag(_:forEvent:)), for: [.touchDragInside, .touchDragOutside])
        holdToTalkButton.addTarget(self, action: #selector(handleVoiceTouchUp), for: [.touchUpInside, .touchUpOutside, .touchCancel])

        inputContainer.addSubview(textView)
        inputContainer.addSubview(placeholderLabel)
        inputContainer.addSubview(holdToTalkButton)
        NSLayoutConstraint.activate([
            textView.topAnchor.constraint(equalTo: inputContainer.topAnchor),
            textView.leadingAnchor.constraint(equalTo: inputContainer.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: inputContainer.trailingAnchor),
            textView.bottomAnchor.constraint(equalTo: inputContainer.bottomAnchor),

            placeholderLabel.leadingAnchor.constraint(equalTo: inputContainer.leadingAnchor, constant: 13),
            placeholderLabel.centerYAnchor.constraint(equalTo: inputContainer.centerYAnchor),
            placeholderLabel.trailingAnchor.constraint(lessThanOrEqualTo: inputContainer.trailingAnchor, constant: -10),

            holdToTalkButton.topAnchor.constraint(equalTo: inputContainer.topAnchor),
            holdToTalkButton.leadingAnchor.constraint(equalTo: inputContainer.leadingAnchor),
            holdToTalkButton.trailingAnchor.constraint(equalTo: inputContainer.trailingAnchor),
            holdToTalkButton.bottomAnchor.constraint(equalTo: inputContainer.bottomAnchor)
        ])

        sendButtonSlot.translatesAutoresizingMaskIntoConstraints = false
        sendButton.translatesAutoresizingMaskIntoConstraints = false
        sendButton.addTarget(self, action: #selector(handleSendTap), for: .touchUpInside)
        sendButtonSlot.addSubview(sendButton)
        sendButton.shell.pinEdges(to: sendButtonSlot)

        topBar.axis = .horizontal
        topBar.alignment = .bottom
        topBar.spacing = ShellMetrics.sm
        topBar.isLayoutMarginsRelativeArrangement = true
        topBar.insetsLayoutMarginsFromSafeArea = false
        topBar.directionalLayoutMargins = NSDirectionalEdgeInsets(
            top: ShellMetrics.sm,
            leading: ShellMetrics.sm,
            bottom: ShellMetrics.sm,
            trailing: ShellMetrics.sm
        )
        topBar.addArrangedSubview(voiceModeButton)
        topBar.addArrangedSubview(inputContainer)
        topBar.addArrangedSubview(emojiModeButton)
        topBar.addArrangedSubview(moreModeButton)
        topBar.addArrangedSubview(sendButtonSlot)

        panelContainer.isHidden = true
        panelContainer.translatesAutoresizingMaskIntoConstraints = false
        panelHeightConstraint = panelContainer.heightAnchor.constraint(equalToConstant: panelHeight)
        panelHeightConstraint.isActive = true

        keyboardSpacerView.isHidden = true
        keyboardSpacerView.backgroundColor = .clear
        keyboardSpacerView.translatesAutoresizingMaskIntoConstraints = false
        keyboardSpacerHeightConstraint = keyboardSpacerView.heightAnchor.constraint(equalToConstant: 0)
        keyboardSpacerHeightConstraint.isActive = true

        rootStack.axis = .vertical
        rootStack.spacing = 0
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        rootStack.addArrangedSubview(topDivider)
        rootStack.addArrangedSubview(voiceStatusBanner)
        rootStack.addArrangedSubview(topBar)
        rootStack.addArrangedSubview(panelContainer)
        rootStack.addArrangedSubview(keyboardSpacerView)

        addSubview(rootStack)
        rootStack.shell.pinEdges(to: self)
    }

    private func configureIconButton(_ button: UIButton, symbol: String, action: Selector) {
        button.setImage(UIImage(systemName: symbol), for: .normal)
        button.tintColor = ShellColor.textPrimary.uiColor
        button.translatesAutoresizingMaskIntoConstraints = false
        button.widthAnchor.constraint(equalToConstant: 44).isActive = true
        button.heightAnchor.constraint(equalToConstant: 44).isActive = true
        button.addTarget(self, action: action, for: .touchUpInside)
    }

    // MARK: - 交互事件转发

    @objc private func handleVoiceModeTap() {
        let next: ShellChatComposerMode = (controller.state.mode == .voice) ? .text : .voice
        controller.setMode(next)
        if next == .text { textView.becomeFirstResponder() }
    }

    @objc private func handleEmojiModeTap() {
        let next: ShellChatComposerMode = (controller.state.mode == .emoji) ? .text : .emoji
        controller.setMode(next)
        if next == .text { textView.becomeFirstResponder() }
    }

    @objc private func handleMoreModeTap() {
        let next: ShellChatComposerMode = (controller.state.mode == .more) ? .text : .more
        controller.setMode(next)
        if next == .text { textView.becomeFirstResponder() }
    }

    @objc private func handleSendTap() {
        _ = controller.submitCurrentText()
    }

    @objc private func handleVoiceTouchDown(_ sender: UIButton, forEvent event: UIEvent) {
        if useTapToRecordMode {
            controller.toggleTapToRecord()
            return
        }
        voicePressStartY = event.allTouches?.first?.location(in: self).y ?? 0
        controller.beginVoicePress()
    }

    @objc private func handleVoiceTouchDrag(_ sender: UIButton, forEvent event: UIEvent) {
        guard !useTapToRecordMode else { return }
        guard let currentY = event.allTouches?.first?.location(in: self).y else { return }
        let upward = max(0, voicePressStartY - currentY)
        controller.updateVoiceDrag(upwardDistance: upward)
    }

    @objc private func handleVoiceTouchUp() {
        guard !useTapToRecordMode else { return }
        controller.endVoicePress()
    }
}
