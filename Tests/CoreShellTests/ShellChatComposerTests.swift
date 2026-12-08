@testable import CoreShell
import CoreShellTesting
import UIKit
import XCTest

@MainActor
private final class MockVoiceRecorder: ShellVoiceRecording {
    var permissionStatus: ShellPermissionStatus = .authorized
    var nextRequestedPermissionStatus: ShellPermissionStatus = .authorized
    var nextFinishDuration: TimeInterval = 3.5

    private let fileStore: ShellMediaFileStore
    private var permissionContinuation: CheckedContinuation<ShellPermissionStatus, Never>?
    private var permissionRequestWaiters: [CheckedContinuation<Void, Never>] = []
    private var activeFileURL: URL?
    private var autoFinishCallback: (@MainActor (Result<ShellChatVoiceNote, ShellVoiceRecordingError>) -> Void)?

    private(set) var startCount = 0
    private(set) var cancelCount = 0
    private(set) var lastCreatedFileURL: URL?

    init(fileStore: ShellMediaFileStore) {
        self.fileStore = fileStore
    }

    func currentMicrophonePermissionStatus() async -> ShellPermissionStatus {
        permissionStatus
    }

    func requestMicrophonePermission() async -> ShellPermissionStatus {
        await withCheckedContinuation { continuation in
            permissionContinuation = continuation
            let waiters = permissionRequestWaiters
            permissionRequestWaiters.removeAll()
            for w in waiters { w.resume() }
        }
    }

    func waitForPermissionRequest() async {
        if permissionContinuation != nil { return }
        await withCheckedContinuation { continuation in
            permissionRequestWaiters.append(continuation)
        }
    }

    func resolvePermissionRequest(with status: ShellPermissionStatus) {
        permissionStatus = status
        let cont = permissionContinuation
        permissionContinuation = nil
        cont?.resume(returning: status)
    }

    func startRecording(
        maxDuration: TimeInterval,
        onAutoFinish: @escaping @MainActor (Result<ShellChatVoiceNote, ShellVoiceRecordingError>) -> Void
    ) throws {
        startCount += 1
        let url = try fileStore.writeTemporaryData(Data("mock-m4a-audio".utf8), fileExtension: "m4a")
        activeFileURL = url
        lastCreatedFileURL = url
        autoFinishCallback = onAutoFinish
    }

    func finishRecording() throws -> ShellChatVoiceNote {
        guard let url = activeFileURL else {
            throw ShellVoiceRecordingError.failed("not recording")
        }
        activeFileURL = nil
        autoFinishCallback = nil
        return ShellChatVoiceNote(fileURL: url, duration: nextFinishDuration, ownsTemporaryFile: true)
    }

    func cancelRecording() {
        cancelCount += 1
        autoFinishCallback = nil
        if let url = activeFileURL {
            try? FileManager.default.removeItem(at: url)
            activeFileURL = nil
        }
    }

    func triggerMaxDurationAutoFinish(duration: TimeInterval) {
        guard let url = activeFileURL, let cb = autoFinishCallback else { return }
        activeFileURL = nil
        autoFinishCallback = nil
        cb(.success(ShellChatVoiceNote(fileURL: url, duration: duration, ownsTemporaryFile: true)))
    }
}

final class ShellChatComposerTests: XCTestCase {

    // MARK: - 阶段 1：文字草稿、选区、面板切换与异步提交保新输入

    @MainActor
    func testModeSwitchingPreservesDraftSelectionAndAsyncAckProtectsNewInput() {
        let config = ShellChatComposerConfiguration(autoAcceptTextSubmission: false)
        let controller = ShellChatComposerController(configuration: config)
        var events: [ShellChatComposerEvent] = []
        controller.onEvent = { events.append($0) }

        // 空白草稿禁止发送
        controller.updateDraft(text: "   \n ", selectedRange: NSRange(location: 4, length: 0))
        XCTAssertFalse(controller.state.canSendText)
        XCTAssertNil(controller.submitCurrentText())

        // 输入半句话并把光标置于中间，连续切换 表情 → 更多 → 语音 → 文字，保留草稿与选区
        controller.updateDraft(text: "你好世界", selectedRange: NSRange(location: 2, length: 0))
        XCTAssertTrue(controller.state.canSendText)

        controller.setMode(.emoji)
        controller.setMode(.more)
        controller.setMode(.voice)
        controller.setMode(.text)
        XCTAssertEqual(controller.state.draft.text, "你好世界")
        XCTAssertEqual(controller.state.draft.selectedRange, NSRange(location: 2, length: 0))

        // 保存与恢复跨会话草稿
        let saved = controller.saveDraft()
        controller.updateDraft(text: "其他会话", selectedRange: NSRange(location: 4, length: 0))
        controller.restoreDraft(saved)
        XCTAssertEqual(controller.state.draft, saved)

        // 异步提交契约：等待期间用户继续输入新内容，acknowledge 不得误清用户新草稿
        let sub1 = controller.submitCurrentText()
        XCTAssertNotNil(sub1)
        controller.insertText("新内容")
        controller.acknowledgeTextSubmission(sub1!.id)
        XCTAssertEqual(controller.state.draft.text, "你好新内容世界")

        // 等待期间无新输入，acknowledge 后安全清空草稿
        let sub2 = controller.submitCurrentText()
        XCTAssertNotNil(sub2)
        controller.acknowledgeTextSubmission(sub2!.id)
        XCTAssertEqual(controller.state.draft.text, "")
        XCTAssertEqual(controller.state.draft.selectedRange, NSRange(location: 0, length: 0))
    }

    // MARK: - 阶段 2：组合 Emoji 一次删除、「＋」动作与自定义面板复用编辑契约

    @MainActor
    func testComposedEmojiAtomicDeletionCustomActionAndCustomPanelReuse() {
        let sendCourse = ShellChatComposerAction(id: "biz.send_course", title: "发课程", systemImageName: "book")
        let config = ShellChatComposerConfiguration(
            actions: ShellChatComposerAction.defaultActions + [sendCourse]
        )
        let composer = ShellChatComposer(configuration: config)
        var events: [ShellChatComposerEvent] = []
        composer.onEvent = { events.append($0) }

        // 替换整个表情面板为自定义面板，验证共用同一套 controller 编辑动作
        let customPanel = UIView()
        composer.setEmojiPanelView(customPanel)
        composer.controller.setMode(.emoji)
        XCTAssertTrue(composer.isEmojiPanelVisible)

        // 在句子中间插入组合 emoji 与肤色 emoji，每次 deleteBackward 完整删除一个字形簇
        composer.controller.updateDraft(text: "你!好", selectedRange: NSRange(location: 1, length: 1))
        composer.controller.insertText("👨‍👩‍👧‍👦")
        composer.controller.insertText("👍🏽")
        XCTAssertEqual(composer.controller.state.draft.text, "你👨‍👩‍👧‍👦👍🏽好")

        composer.controller.deleteBackward()
        XCTAssertEqual(composer.controller.state.draft.text, "你👨‍👩‍👧‍👦好")

        composer.controller.deleteBackward()
        XCTAssertEqual(composer.controller.state.draft.text, "你好")

        // 独立贴纸事件与自定义「＋」动作
        composer.controller.submitSticker(id: "sticker-cat-01", payload: ["pack": "cats"])
        composer.controller.setMode(.more)
        XCTAssertTrue(composer.isMorePanelVisible)
        composer.controller.triggerAction(sendCourse)
        XCTAssertEqual(composer.controller.state.mode, .text)

        XCTAssertTrue(events.contains(.submitSticker(id: "sticker-cat-01", payload: ["pack": "cats"])))
        XCTAssertTrue(events.contains(.triggerAction(sendCourse)))
    }

    // MARK: - 阶段 3：语音录制全时序（首次授权松手、过短、上滑取消/移回继续、达上限、中断、点击模式）

    @MainActor
    func testVoiceRecordingPermissionReleaseTimingCancelShortMaxDurationAndInterruption() async throws {
        let sandbox = TemporaryStorageSandbox(prefix: "ChatVoiceTests")
        let fileStore = ShellMediaFileStore(stagingDirectoryURL: sandbox.rootURL)
        let recorder = MockVoiceRecorder(fileStore: fileStore)
        recorder.permissionStatus = .notDetermined

        let controller = ShellChatComposerController(
            configuration: ShellChatComposerConfiguration(
                voiceConfiguration: ShellVoiceRecordingConfiguration(minDuration: 1.0, maxDuration: 60.0, cancelDragThreshold: 50)
            ),
            voiceRecorder: recorder
        )
        var events: [ShellChatComposerEvent] = []
        controller.onEvent = { events.append($0) }

        // 1) 首次按住触发权限弹窗，用户在弹窗期间提前松手 -> 授权通过后回到 .idle 不误录
        controller.beginVoicePress()
        await recorder.waitForPermissionRequest()
        XCTAssertEqual(controller.state.voiceState, .requestingPermission)

        controller.endVoicePress()
        recorder.resolvePermissionRequest(with: .authorized)
        for _ in 0..<10 { await Task.yield() }

        XCTAssertEqual(controller.state.voiceState, .idle)
        XCTAssertEqual(recorder.startCount, 0)

        // 2) 第二次按住真正开始录音：上滑进入取消区 -> 移回按钮继续 -> 松开发送成功且保留文件供宿主上传
        recorder.nextFinishDuration = 4.2
        controller.beginVoicePress()
        for _ in 0..<10 where controller.state.voiceState == .idle { await Task.yield() }
        XCTAssertEqual(controller.state.voiceState, .recording(willCancel: false))
        XCTAssertEqual(recorder.startCount, 1)

        controller.updateVoiceDrag(upwardDistance: 65)
        XCTAssertEqual(controller.state.voiceState, .recording(willCancel: true))

        controller.updateVoiceDrag(upwardDistance: 20)
        XCTAssertEqual(controller.state.voiceState, .recording(willCancel: false))

        controller.endVoicePress()
        XCTAssertEqual(controller.state.voiceState, .idle)
        guard case let .submitVoice(submittedNote)? = events.last else {
            return XCTFail("Expected .submitVoice event, got \(events)")
        }
        XCTAssertEqual(submittedNote.duration, 4.2, accuracy: 0.01)
        XCTAssertTrue(FileManager.default.fileExists(atPath: submittedNote.fileURL.path))

        // 3) 上滑取消：删除临时音频文件，不发 submitVoice
        controller.beginVoicePress()
        for _ in 0..<10 where controller.state.voiceState == .idle { await Task.yield() }
        let cancelledURL = try XCTUnwrap(recorder.lastCreatedFileURL)
        controller.updateVoiceDrag(upwardDistance: 80)
        controller.endVoicePress()
        XCTAssertFalse(FileManager.default.fileExists(atPath: cancelledURL.path))

        // 4) 录音过短（0.4s < 1.0s）：删除临时文件并报 .tooShort
        recorder.nextFinishDuration = 0.4
        controller.beginVoicePress()
        for _ in 0..<10 where controller.state.voiceState == .idle { await Task.yield() }
        let shortURL = try XCTUnwrap(recorder.lastCreatedFileURL)
        controller.endVoicePress()
        XCTAssertEqual(events.last, .voiceError(.tooShort(actual: 0.4, min: 1.0)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: shortURL.path))

        // 5) 达到最大时长自动结束提交
        controller.beginVoicePress()
        for _ in 0..<10 where controller.state.voiceState == .idle { await Task.yield() }
        recorder.triggerMaxDurationAutoFinish(duration: 60.0)
        XCTAssertEqual(controller.state.voiceState, .idle)
        if case let .submitVoice(maxNote)? = events.last {
            XCTAssertEqual(maxNote.duration, 60.0, accuracy: 0.01)
        } else {
            XCTFail("Expected auto-finished .submitVoice")
        }

        // 6) 进入后台/音频中断：清理临时文件并上报 .interrupted
        controller.beginVoicePress()
        for _ in 0..<10 where controller.state.voiceState == .idle { await Task.yield() }
        let interruptedURL = try XCTUnwrap(recorder.lastCreatedFileURL)
        controller.handleVoiceInterruption(reason: "进入后台")
        XCTAssertEqual(events.last, .voiceError(.interrupted("进入后台")))
        XCTAssertFalse(FileManager.default.fileExists(atPath: interruptedURL.path))

        // 7) 辅助点击模式：点击开始 -> 再次点击结束提交
        recorder.nextFinishDuration = 2.5
        controller.toggleTapToRecord()
        for _ in 0..<10 where controller.state.voiceState == .idle { await Task.yield() }
        XCTAssertEqual(controller.state.voiceState, .recording(willCancel: false))
        controller.toggleTapToRecord()
        if case let .submitVoice(tapNote)? = events.last {
            XCTAssertEqual(tapNote.duration, 2.5, accuracy: 0.01)
        } else {
            XCTFail("Expected tap-to-record .submitVoice")
        }

        // 8) 权限被拒绝：上报 .permissionDenied
        recorder.permissionStatus = .denied
        controller.beginVoicePress()
        for _ in 0..<10 where events.last != .voiceError(.permissionDenied) { await Task.yield() }
        XCTAssertEqual(events.last, .voiceError(.permissionDenied))
    }

    // MARK: - 阶段 4：默认输入栏布局、多行滚动、局部替换与 VoiceOver

    @MainActor
    func testComposerLayoutMultilineScrollingCustomizationAndAccessibility() {
        let composer = ShellChatComposer(
            configuration: ShellChatComposerConfiguration(maxVisibleLines: 3)
        )
        let host = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 400))
        host.addSubview(composer)
        NSLayoutConstraint.activate([
            composer.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            composer.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            composer.bottomAnchor.constraint(equalTo: host.bottomAnchor)
        ])
        host.layoutIfNeeded()

        // 空白时发送按钮禁用
        XCTAssertFalse(composer.sendButton.isEnabled)
        XCTAssertEqual(composer.textView.accessibilityLabel, "消息输入框")
        XCTAssertEqual(composer.voiceModeButton.accessibilityLabel, "切换到语音输入")

        // 超过最大行数后自动开启内部滚动
        let longText = (1...10).map { "第\($0)行很长的测试聊天内容" }.joined(separator: "\n")
        composer.controller.updateDraft(text: longText, selectedRange: NSRange(location: 0, length: 0))
        host.layoutIfNeeded()
        XCTAssertTrue(composer.textView.isScrollEnabled)
        XCTAssertTrue(composer.sendButton.isEnabled)

        // 局部替换发送键与录音提示视图
        let customSend = UIButton(type: .system)
        customSend.setTitle("发出", for: .normal)
        composer.setSendButton(customSend)
        XCTAssertTrue(composer.sendButton === customSend)
        XCTAssertTrue(customSend.isEnabled)

        let customOverlay = ShellLabel(style: .caption)
        customOverlay.text = "自定义录音浮层"
        composer.setVoiceStatusView(customOverlay)
        XCTAssertEqual(customOverlay.superview != nil, true)
    }
}
