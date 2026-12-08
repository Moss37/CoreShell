import Foundation

/// 聊天输入模式
public enum ShellChatComposerMode: Equatable, Sendable {
    case text
    case voice
    case emoji
    case more
}

/// 语音录制交互态
public enum ShellVoiceInteractionState: Equatable, Sendable {
    case idle
    case requestingPermission
    case recording(willCancel: Bool)
}

/// 可持久化/可跨会话切换恢复的文字草稿（含选区）
public struct ShellChatDraft: Equatable, Codable, Sendable {
    public var text: String
    public var selectionLocation: Int
    public var selectionLength: Int

    public init(text: String = "", selectedRange: NSRange = NSRange(location: 0, length: 0)) {
        self.text = text
        let utf16Count = (text as NSString).length
        let loc = min(max(0, selectedRange.location), utf16Count)
        let len = min(max(0, selectedRange.length), utf16Count - loc)
        self.selectionLocation = loc
        self.selectionLength = len
    }

    public var selectedRange: NSRange {
        NSRange(location: selectionLocation, length: selectionLength)
    }
}

/// 一次文字提交快照：将“提交输入”与“消息发送成功”解耦
public struct ShellChatTextSubmission: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let text: String
    public let revision: UInt64

    public init(id: UUID = UUID(), text: String, revision: UInt64) {
        self.id = id
        self.text = text
        self.revision = revision
    }
}

/// Emoji 项与分类数据模型
public struct ShellChatEmojiItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let symbol: String
    public let accessibilityLabel: String

    public init(id: String? = nil, symbol: String, accessibilityLabel: String? = nil) {
        self.id = id ?? symbol
        self.symbol = symbol
        self.accessibilityLabel = accessibilityLabel ?? symbol
    }
}

public struct ShellChatEmojiCategory: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let iconSymbol: String
    public let items: [ShellChatEmojiItem]

    public init(id: String, title: String, iconSymbol: String? = nil, items: [ShellChatEmojiItem]) {
        self.id = id
        self.title = title
        self.iconSymbol = iconSymbol ?? items.first?.symbol ?? "😀"
        self.items = items
    }

    public static let defaultCategories: [ShellChatEmojiCategory] = [
        ShellChatEmojiCategory(
            id: "smileys",
            title: "笑脸与情绪",
            iconSymbol: "😀",
            items: [
                "😀", "😃", "😄", "😁", "😆", "😅", "🤣", "😂",
                "🙂", "🙃", "😉", "😊", "😇", "🥰", "😍", "🤩",
                "😘", "😗", "😚", "😙", "🥲", "😋", "😛", "😜",
                "🤪", "😝", "🤑", "🤗", "🤭", "🤫", "🤔", "🤐",
                "🤨", "😐", "😑", "😶", "😏", "😒", "🙄", "😬",
                "😌", "😔", "😪", "🤤", "😴", "😷", "🤒", "🤕",
                "🤢", "🤮", "🤧", "🥵", "🥶", "🥴", "😵", "🤯",
                "🤠", "🥳", "🥸", "😎", "🤓", "🧐", "😕", "😟",
                "😮", "😯", "😲", "😳", "🥺", "🥹", "😨", "😰",
                "😥", "😢", "😭", "😱", "😖", "😣", "😞", "😓",
                "😩", "😫", "🥱", "😤", "😡", "😠", "🤬", "😈",
                "💀", "💩", "🤡", "👻", "👽", "🤖", "😺", "😹"
            ].map { ShellChatEmojiItem(symbol: $0) }
        ),
        ShellChatEmojiCategory(
            id: "gestures",
            title: "手势与人物",
            iconSymbol: "👍",
            items: [
                "👋", "🤚", "🖐️", "✋", "🖖", "👌", "🤌", "🤏",
                "✌️", "🤞", "🤟", "🤘", "🤙", "👈", "👉", "👆",
                "👇", "☝️", "👍", "👍🏽", "👎", "✊", "👊", "🤛",
                "🤜", "👏", "🙌", "👐", "🤲", "🤝", "🙏", "✍️",
                "💪", "🫶", "👀", "🗣️", "🤦‍♂️", "🤷‍♀️", "🙋‍♂️", "👨‍👩‍👧‍👦"
            ].map { ShellChatEmojiItem(symbol: $0) }
        ),
        ShellChatEmojiCategory(
            id: "hearts",
            title: "爱心与祝福",
            iconSymbol: "❤️",
            items: [
                "❤️", "🧡", "💛", "💚", "💙", "💜", "🖤", "🤍",
                "🤎", "💔", "❣️", "💕", "💞", "💓", "💗", "💖",
                "💘", "💝", "💟", "❤️‍🔥", "✨", "🌟", "⭐️", "💫",
                "🔥", "💥", "🎉", "🎊", "🎈", "🎁", "🏆", "💯"
            ].map { ShellChatEmojiItem(symbol: $0) }
        ),
        ShellChatEmojiCategory(
            id: "nature",
            title: "动物与自然",
            iconSymbol: "🐶",
            items: [
                "🐶", "🐱", "🐭", "🐹", "🐰", "🦊", "🐻", "🐼",
                "🐨", "🐯", "🦁", "🐮", "🐷", "🐸", "🐵", "🙈",
                "🙉", "🙊", "🐔", "🐧", "🐦", "🐤", "🦄", "🐝",
                "🦋", "🐢", "🐙", "🐬", "🐳", "🌹", "🌸", "🍀"
            ].map { ShellChatEmojiItem(symbol: $0) }
        ),
        ShellChatEmojiCategory(
            id: "food",
            title: "美食与饮品",
            iconSymbol: "🍔",
            items: [
                "🍎", "🍐", "🍊", "🍋", "🍌", "🍉", "🍇", "🍓",
                "🍒", "🍑", "🥭", "🍍", "🥝", "🍅", "🥑", "🍔",
                "🍟", "🍕", "🌭", "🥪", "🌮", "🍜", "🍣", "🍤",
                "🍦", "🍩", "🍪", "🎂", "🍰", "☕️", "🧋", "🍻"
            ].map { ShellChatEmojiItem(symbol: $0) }
        ),
        ShellChatEmojiCategory(
            id: "activities",
            title: "活动与出行",
            iconSymbol: "⚽️",
            items: [
                "⚽️", "🏀", "🏈", "⚾️", "🎾", "🏐", "🎱", "🏓",
                "🏸", "🎯", "🎮", "🎲", "🎸", "🎹", "🎤", "🎧",
                "🎬", "🚗", "🚕", "🚌", "🚑", "🚒", "✈️", "🚀"
            ].map { ShellChatEmojiItem(symbol: $0) }
        ),
        ShellChatEmojiCategory(
            id: "objects",
            title: "常用符号",
            iconSymbol: "💡",
            items: [
                "📱", "💻", "⌚️", "📷", "💡", "🔋", "💰", "💳",
                "💎", "📚", "📝", "📌", "📎", "🔑", "🔒", "🔔",
                "⏰", "📅", "✅", "❌", "⚠️", "❓", "❗️", "💬"
            ].map { ShellChatEmojiItem(symbol: $0) }
        )
    ]
}

/// 「＋」功能面板动作模型（稳定 ID、标题、图标、可用状态与点选后是否收起面板）
public struct ShellChatComposerAction: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let systemImageName: String
    public var isEnabled: Bool
    public var dismissesPanelOnTap: Bool

    public init(
        id: String,
        title: String,
        systemImageName: String,
        isEnabled: Bool = true,
        dismissesPanelOnTap: Bool = true
    ) {
        self.id = id
        self.title = title
        self.systemImageName = systemImageName
        self.isEnabled = isEnabled
        self.dismissesPanelOnTap = dismissesPanelOnTap
    }

    public static let photoLibrary = ShellChatComposerAction(
        id: "coreshell.chat.action.photo_library",
        title: "相册",
        systemImageName: "photo.on.rectangle"
    )

    public static let camera = ShellChatComposerAction(
        id: "coreshell.chat.action.camera",
        title: "拍摄",
        systemImageName: "camera.fill"
    )

    public static let videoCall = ShellChatComposerAction(
        id: "coreshell.chat.action.video_call",
        title: "视频通话",
        systemImageName: "video.fill"
    )

    public static let location = ShellChatComposerAction(
        id: "coreshell.chat.action.location",
        title: "位置",
        systemImageName: "location.fill"
    )

    public static let redPacket = ShellChatComposerAction(
        id: "coreshell.chat.action.red_packet",
        title: "红包",
        systemImageName: "envelope.fill"
    )

    public static let transfer = ShellChatComposerAction(
        id: "coreshell.chat.action.transfer",
        title: "转账",
        systemImageName: "arrow.left.arrow.right.circle.fill"
    )

    public static let voiceInput = ShellChatComposerAction(
        id: "coreshell.chat.action.voice_input",
        title: "语音输入",
        systemImageName: "mic.fill"
    )

    public static let favorites = ShellChatComposerAction(
        id: "coreshell.chat.action.favorites",
        title: "收藏",
        systemImageName: "star.fill"
    )

    public static let file = ShellChatComposerAction(
        id: "coreshell.chat.action.file",
        title: "文件",
        systemImageName: "doc.fill"
    )

    public static let contactCard = ShellChatComposerAction(
        id: "coreshell.chat.action.contact_card",
        title: "名片",
        systemImageName: "person.crop.rectangle.fill"
    )

    public static let music = ShellChatComposerAction(
        id: "coreshell.chat.action.music",
        title: "音乐",
        systemImageName: "music.note"
    )

    public static let poll = ShellChatComposerAction(
        id: "coreshell.chat.action.poll",
        title: "群投票",
        systemImageName: "chart.bar.fill"
    )

    public static let defaultActions: [ShellChatComposerAction] = [
        .photoLibrary, .camera, .videoCall, .location,
        .redPacket, .transfer, .voiceInput, .favorites,
        .file, .contactCard, .music, .poll
    ]
}

/// 聊天输入栏统一对外事件
public enum ShellChatComposerEvent: Equatable, Sendable {
    case submitText(ShellChatTextSubmission)
    case submitVoice(ShellChatVoiceNote)
    case submitSticker(id: String, payload: [String: String])
    case triggerAction(ShellChatComposerAction)
    case voiceError(ShellVoiceRecordingError)
    case modeChanged(ShellChatComposerMode)
}

/// 聊天输入栏配置项
public struct ShellChatComposerConfiguration: Equatable, Sendable {
    public var placeholder: String
    public var maxVisibleLines: Int
    public var characterLimit: Int?
    public var returnKeySubmits: Bool
    public var autoAcceptTextSubmission: Bool
    public var enableVoice: Bool
    public var enableEmoji: Bool
    public var enableMore: Bool
    public var voiceConfiguration: ShellVoiceRecordingConfiguration
    public var emojiCategories: [ShellChatEmojiCategory]
    public var actions: [ShellChatComposerAction]

    public init(
        placeholder: String = "发消息...",
        maxVisibleLines: Int = 5,
        characterLimit: Int? = nil,
        returnKeySubmits: Bool = true,
        autoAcceptTextSubmission: Bool = true,
        enableVoice: Bool = true,
        enableEmoji: Bool = true,
        enableMore: Bool = true,
        voiceConfiguration: ShellVoiceRecordingConfiguration = .default,
        emojiCategories: [ShellChatEmojiCategory] = ShellChatEmojiCategory.defaultCategories,
        actions: [ShellChatComposerAction] = ShellChatComposerAction.defaultActions
    ) {
        self.placeholder = placeholder
        self.maxVisibleLines = max(1, maxVisibleLines)
        self.characterLimit = characterLimit.map { max(1, $0) }
        self.returnKeySubmits = returnKeySubmits
        self.autoAcceptTextSubmission = autoAcceptTextSubmission
        self.enableVoice = enableVoice
        self.enableEmoji = enableEmoji
        self.enableMore = enableMore
        self.voiceConfiguration = voiceConfiguration
        self.emojiCategories = emojiCategories
        self.actions = actions
    }

    public static let `default` = ShellChatComposerConfiguration()
}

/// 聊天输入状态快照（供完全自定义 UI 或默认 `ShellChatComposer` 订阅渲染）
public struct ShellChatComposerState: Equatable, Sendable {
    public let mode: ShellChatComposerMode
    public let draft: ShellChatDraft
    public let canSendText: Bool
    public let voiceState: ShellVoiceInteractionState

    public init(
        mode: ShellChatComposerMode,
        draft: ShellChatDraft,
        canSendText: Bool,
        voiceState: ShellVoiceInteractionState
    ) {
        self.mode = mode
        self.draft = draft
        self.canSendText = canSendText
        self.voiceState = voiceState
    }
}

/// 聊天输入核心逻辑控制器（无 UIView 依赖，支持完全自定义 UI 接入与纯逻辑单元测试）：
/// - 契约 1（草稿清空）：提交文字时生成带修订号的快照；宿主确认后仅在期间无新输入时清空草稿，异步等待期间新输入的内容完整保留；
/// - 契约 2（录音文件归属）：取消、过短或中断时自动删除临时文件；成功交付 `.submitVoice` 后文件归属移交宿主；
/// - 契约 3（自定义面板编辑动作）：任意自定义面板统一调用 `insertText` / `deleteBackward` / `submitCurrentText` / `submitSticker` / `triggerAction`。
@MainActor
public final class ShellChatComposerController {
    public var configuration: ShellChatComposerConfiguration
    public private(set) var state: ShellChatComposerState {
        didSet {
            if state != oldValue {
                onStateChange?(state)
            }
        }
    }

    public var onStateChange: (@MainActor (ShellChatComposerState) -> Void)?
    public var onEvent: (@MainActor (ShellChatComposerEvent) -> Void)?

    private let voiceRecorder: any ShellVoiceRecording
    private var draftRevision: UInt64 = 0
    private var pendingSubmissions: [UUID: UInt64] = [:]

    // 语音按住/首次授权时序状态
    private var isPressingVoiceButton = false
    private var voicePressToken: UInt64 = 0

    public init(
        configuration: ShellChatComposerConfiguration = .default,
        voiceRecorder: (any ShellVoiceRecording)? = nil
    ) {
        self.configuration = configuration
        self.voiceRecorder = voiceRecorder ?? AVFoundationVoiceRecorder()
        let initialDraft = ShellChatDraft()
        self.state = ShellChatComposerState(
            mode: .text,
            draft: initialDraft,
            canSendText: false,
            voiceState: .idle
        )
    }

    // MARK: - 模式与草稿管理

    public func setMode(_ mode: ShellChatComposerMode) {
        guard mode != state.mode else { return }
        if case .recording = state.voiceState {
            cancelVoiceRecording()
        }
        publishState(mode: mode, draft: state.draft, voiceState: state.voiceState)
        onEvent?(.modeChanged(mode))
    }

    public func saveDraft() -> ShellChatDraft {
        state.draft
    }

    public func restoreDraft(_ draft: ShellChatDraft) {
        draftRevision &+= 1
        publishState(mode: state.mode, draft: draft, voiceState: state.voiceState)
    }

    // MARK: - 统一文字与自定义面板编辑契约

    /// 同步 `UITextView` 或自定义输入框的文本与选区变化
    public func updateDraft(text: String, selectedRange: NSRange) {
        let limitedText = applyCharacterLimit(to: text)
        let normalized = ShellChatDraft(text: limitedText, selectedRange: selectedRange)
        if normalized.text != state.draft.text {
            draftRevision &+= 1
        }
        publishState(mode: state.mode, draft: normalized, voiceState: state.voiceState)
    }

    public func updateSelection(_ selectedRange: NSRange) {
        let normalized = ShellChatDraft(text: state.draft.text, selectedRange: selectedRange)
        publishState(mode: state.mode, draft: normalized, voiceState: state.voiceState)
    }

    /// 在当前光标位置插入或替换选区（适用于自定义表情面板与默认面板）
    public func insertText(_ insertion: String) {
        guard !insertion.isEmpty else { return }
        let nsText = state.draft.text as NSString
        let range = clampedRange(state.draft.selectedRange, in: nsText)
        let candidate = nsText.replacingCharacters(in: range, with: insertion)

        if let limit = configuration.characterLimit, candidate.count > limit {
            return
        }

        let newCursor = range.location + (insertion as NSString).length
        draftRevision &+= 1
        let updated = ShellChatDraft(text: candidate, selectedRange: NSRange(location: newCursor, length: 0))
        publishState(mode: state.mode, draft: updated, voiceState: state.voiceState)
    }

    /// 按扩展字形簇一次完整删除一个字符或组合 emoji（含肤色与 ZWJ 家庭 emoji）
    public func deleteBackward() {
        let nsText = state.draft.text as NSString
        let range = clampedRange(state.draft.selectedRange, in: nsText)

        let deleteRange: NSRange
        if range.length > 0 {
            deleteRange = range
        } else if range.location > 0 {
            deleteRange = nsText.rangeOfComposedCharacterSequence(at: range.location - 1)
        } else {
            return
        }

        let updatedText = nsText.replacingCharacters(in: deleteRange, with: "")
        draftRevision &+= 1
        let updated = ShellChatDraft(
            text: updatedText,
            selectedRange: NSRange(location: deleteRange.location, length: 0)
        )
        publishState(mode: state.mode, draft: updated, voiceState: state.voiceState)
    }

    /// 提交当前文字草稿（空白草稿禁止提交）
    @discardableResult
    public func submitCurrentText() -> ShellChatTextSubmission? {
        let trimmed = state.draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let submission = ShellChatTextSubmission(
            text: state.draft.text,
            revision: draftRevision
        )
        pendingSubmissions[submission.id] = submission.revision
        onEvent?(.submitText(submission))

        if configuration.autoAcceptTextSubmission {
            acknowledgeTextSubmission(submission.id)
        }
        return submission
    }

    /// 宿主接管消息后调用：仅当用户等待期间未继续编辑草稿时才清空草稿，否则保留新输入内容
    public func acknowledgeTextSubmission(_ submissionID: UUID) {
        guard let submittedRevision = pendingSubmissions.removeValue(forKey: submissionID) else {
            return
        }
        guard draftRevision == submittedRevision else {
            // 用户在异步等待期间输入了新内容，保留新草稿
            return
        }
        draftRevision &+= 1
        publishState(
            mode: state.mode,
            draft: ShellChatDraft(text: "", selectedRange: NSRange(location: 0, length: 0)),
            voiceState: state.voiceState
        )
    }

    /// 自定义面板发送图片贴纸（独立事件，保留贴纸 ID）
    public func submitSticker(id: String, payload: [String: String] = [:]) {
        onEvent?(.submitSticker(id: id, payload: payload))
    }

    /// 触发「＋」功能面板动作
    public func triggerAction(_ action: ShellChatComposerAction) {
        guard action.isEnabled else { return }
        if action.dismissesPanelOnTap && state.mode == .more {
            publishState(mode: .text, draft: state.draft, voiceState: state.voiceState)
            onEvent?(.modeChanged(.text))
        }
        onEvent?(.triggerAction(action))
    }

    // MARK: - 语音录制控制（按住说话 + 点击开始/点击结束辅助模式）

    /// 按住说话开始：
    /// 首次触发系统权限弹窗时，若用户在弹窗期间松手，授权完成后回到 `.idle` 不误录，下次按住才开始录音
    public func beginVoicePress() {
        guard configuration.enableVoice else { return }
        guard case .idle = state.voiceState else { return }

        isPressingVoiceButton = true
        voicePressToken &+= 1
        let token = voicePressToken

        Task { @MainActor [weak self] in
            guard let self else { return }
            let currentStatus = await self.voiceRecorder.currentMicrophonePermissionStatus()
            guard self.voicePressToken == token else { return }

            switch currentStatus {
            case .authorized, .limited:
                guard self.isPressingVoiceButton else {
                    self.publishState(mode: self.state.mode, draft: self.state.draft, voiceState: .idle)
                    return
                }
                self.startRecorderNow()

            case .notDetermined:
                self.publishState(mode: self.state.mode, draft: self.state.draft, voiceState: .requestingPermission)
                let grantedStatus = await self.voiceRecorder.requestMicrophonePermission()
                guard self.voicePressToken == token else { return }
                if !grantedStatus.isGranted {
                    self.isPressingVoiceButton = false
                    self.publishState(mode: self.state.mode, draft: self.state.draft, voiceState: .idle)
                    self.onEvent?(.voiceError(.permissionDenied))
                    return
                }
                // 关键时序：授权弹窗期间用户已松手 -> 回到待录状态，不误录
                guard self.isPressingVoiceButton else {
                    self.publishState(mode: self.state.mode, draft: self.state.draft, voiceState: .idle)
                    return
                }
                self.startRecorderNow()

            case .denied, .restricted, .unavailable:
                self.isPressingVoiceButton = false
                self.publishState(mode: self.state.mode, draft: self.state.draft, voiceState: .idle)
                self.onEvent?(.voiceError(.permissionDenied))
            }
        }
    }

    /// 按住期间手指上滑距离更新（超过阈值进入取消区，移回按钮恢复继续录制）
    public func updateVoiceDrag(upwardDistance: CGFloat) {
        guard case .recording = state.voiceState else { return }
        let willCancel = upwardDistance >= configuration.voiceConfiguration.cancelDragThreshold
        publishState(mode: state.mode, draft: state.draft, voiceState: .recording(willCancel: willCancel))
    }

    /// 松开按住说话按钮
    public func endVoicePress() {
        isPressingVoiceButton = false
        switch state.voiceState {
        case .idle:
            break
        case .requestingPermission:
            // 弹窗期间松手，立即回到待录态
            publishState(mode: state.mode, draft: state.draft, voiceState: .idle)
        case let .recording(willCancel):
            if willCancel {
                cancelVoiceRecording()
            } else {
                finishVoiceRecording()
            }
        }
    }

    /// 辅助模式：点击开始 / 再次点击结束录音
    public func toggleTapToRecord() {
        switch state.voiceState {
        case .idle:
            beginVoicePress()
        case .requestingPermission:
            isPressingVoiceButton = false
            publishState(mode: state.mode, draft: state.draft, voiceState: .idle)
        case .recording:
            isPressingVoiceButton = false
            finishVoiceRecording()
        }
    }

    /// 取消当前录音并清理临时音频文件
    public func cancelVoiceRecording() {
        isPressingVoiceButton = false
        voicePressToken &+= 1
        voiceRecorder.cancelRecording()
        publishState(mode: state.mode, draft: state.draft, voiceState: .idle)
    }

    /// 处理进入后台或音频中断事件
    public func handleVoiceInterruption(reason: String = "应用进入后台，已取消本次录音") {
        guard state.voiceState != .idle else { return }
        cancelVoiceRecording()
        onEvent?(.voiceError(.interrupted(reason)))
    }

    private func startRecorderNow() {
        do {
            try voiceRecorder.startRecording(maxDuration: configuration.voiceConfiguration.maxDuration) { [weak self] result in
                guard let self else { return }
                self.isPressingVoiceButton = false
                self.publishState(mode: self.state.mode, draft: self.state.draft, voiceState: .idle)
                switch result {
                case let .success(note):
                    self.deliverCompletedVoiceNote(note)
                case let .failure(error):
                    self.onEvent?(.voiceError(error))
                }
            }
            publishState(mode: state.mode, draft: state.draft, voiceState: .recording(willCancel: false))
        } catch let error as ShellVoiceRecordingError {
            isPressingVoiceButton = false
            publishState(mode: state.mode, draft: state.draft, voiceState: .idle)
            onEvent?(.voiceError(error))
        } catch {
            isPressingVoiceButton = false
            publishState(mode: state.mode, draft: state.draft, voiceState: .idle)
            onEvent?(.voiceError(.failed(error.localizedDescription)))
        }
    }

    private func finishVoiceRecording() {
        do {
            let note = try voiceRecorder.finishRecording()
            publishState(mode: state.mode, draft: state.draft, voiceState: .idle)
            deliverCompletedVoiceNote(note)
        } catch let error as ShellVoiceRecordingError {
            publishState(mode: state.mode, draft: state.draft, voiceState: .idle)
            onEvent?(.voiceError(error))
        } catch {
            publishState(mode: state.mode, draft: state.draft, voiceState: .idle)
            onEvent?(.voiceError(.failed(error.localizedDescription)))
        }
    }

    private func deliverCompletedVoiceNote(_ note: ShellChatVoiceNote) {
        let minDuration = configuration.voiceConfiguration.minDuration
        if note.duration < minDuration {
            if note.ownsTemporaryFile {
                try? FileManager.default.removeItem(at: note.fileURL)
            }
            onEvent?(.voiceError(.tooShort(actual: note.duration, min: minDuration)))
            return
        }
        // 成功交付给宿主：组件不再删除该文件，归属由宿主管理
        onEvent?(.submitVoice(note))
    }

    // MARK: - 辅助计算

    private func publishState(
        mode: ShellChatComposerMode,
        draft: ShellChatDraft,
        voiceState: ShellVoiceInteractionState
    ) {
        let canSend = !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        state = ShellChatComposerState(
            mode: mode,
            draft: draft,
            canSendText: canSend,
            voiceState: voiceState
        )
    }

    private func applyCharacterLimit(to text: String) -> String {
        guard let limit = configuration.characterLimit, text.count > limit else {
            return text
        }
        return String(text.prefix(limit))
    }

    private func clampedRange(_ range: NSRange, in text: NSString) -> NSRange {
        let loc = min(max(0, range.location), text.length)
        let len = min(max(0, range.length), text.length - loc)
        return NSRange(location: loc, length: len)
    }
}
