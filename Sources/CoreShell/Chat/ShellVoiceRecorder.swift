import AVFoundation
import Foundation

/// 语音录制配置（时长上下限与手势阈值）
public struct ShellVoiceRecordingConfiguration: Equatable, Sendable {
    public var minDuration: TimeInterval
    public var maxDuration: TimeInterval
    public var cancelDragThreshold: CGFloat

    public init(
        minDuration: TimeInterval = 1.0,
        maxDuration: TimeInterval = 60.0,
        cancelDragThreshold: CGFloat = 60.0
    ) {
        self.minDuration = max(0.1, minDuration)
        self.maxDuration = max(self.minDuration, maxDuration)
        self.cancelDragThreshold = max(20, cancelDragThreshold)
    }

    public static let `default` = ShellVoiceRecordingConfiguration()
}

/// 成功录制的语音文件描述：
/// 契约约定：一旦交付给宿主，组件不再自动删除该文件，由宿主负责上传或通过 `ShellMediaFileStore.retainToDraft` 持久化
public struct ShellChatVoiceNote: Identifiable, Equatable, Sendable {
    public let id: String
    public let fileURL: URL
    public let duration: TimeInterval
    public let ownsTemporaryFile: Bool

    public init(
        id: String = UUID().uuidString,
        fileURL: URL,
        duration: TimeInterval,
        ownsTemporaryFile: Bool = true
    ) {
        self.id = id
        self.fileURL = fileURL
        self.duration = max(0, duration)
        self.ownsTemporaryFile = ownsTemporaryFile
    }
}

/// 语音录制错误类型
public enum ShellVoiceRecordingError: Error, Equatable, Sendable {
    case permissionDenied
    case tooShort(actual: TimeInterval, min: TimeInterval)
    case interrupted(String)
    case failed(String)
}

/// 语音录制服务协议：
/// 默认由 `AVFoundationVoiceRecorder` 提供实现；已有播放器、直播或通话的宿主可注入自定义音频会话管理
@MainActor
public protocol ShellVoiceRecording: AnyObject {
    func currentMicrophonePermissionStatus() async -> ShellPermissionStatus
    func requestMicrophonePermission() async -> ShellPermissionStatus
    func startRecording(maxDuration: TimeInterval, onAutoFinish: @escaping @MainActor (Result<ShellChatVoiceNote, ShellVoiceRecordingError>) -> Void) throws
    func finishRecording() throws -> ShellChatVoiceNote
    func cancelRecording()
}

/// 默认基于 AVAudioRecorder 与 `ShellPermission` 的语音录制实现
@MainActor
public final class AVFoundationVoiceRecorder: NSObject, ShellVoiceRecording {
    private let fileStore: ShellMediaFileStore
    private var recorder: AVAudioRecorder?
    private var currentFileURL: URL?
    private var startedAt: Date?
    private nonisolated(unsafe) var maxDurationTask: Task<Void, Never>?
    private var onAutoFinish: (@MainActor (Result<ShellChatVoiceNote, ShellVoiceRecordingError>) -> Void)?
    private nonisolated(unsafe) var interruptionObserver: NSObjectProtocol?

    public init(fileStore: ShellMediaFileStore = .shared) {
        self.fileStore = fileStore
        super.init()
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let typeRaw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: typeRaw),
                  type == .began else { return }
            Task { @MainActor [weak self] in
                self?.handleAudioSessionInterruption()
            }
        }
    }

    deinit {
        maxDurationTask?.cancel()
        if let interruptionObserver {
            NotificationCenter.default.removeObserver(interruptionObserver)
        }
    }

    public func currentMicrophonePermissionStatus() async -> ShellPermissionStatus {
        await ShellPermission.status(for: .microphone)
    }

    public func requestMicrophonePermission() async -> ShellPermissionStatus {
        await ShellPermission.request(.microphone)
    }

    public func startRecording(
        maxDuration: TimeInterval,
        onAutoFinish: @escaping @MainActor (Result<ShellChatVoiceNote, ShellVoiceRecordingError>) -> Void
    ) throws {
        cancelRecording()

        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
            try session.setActive(true)
        } catch {
            throw ShellVoiceRecordingError.failed("音频会话激活失败: \(error.localizedDescription)")
        }

        try fileStore.ensureStagingDirectory()
        let fileURL = fileStore.stagingDirectoryURL.appendingPathComponent("voice_\(UUID().uuidString).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue
        ]

        let audioRecorder: AVAudioRecorder
        do {
            audioRecorder = try AVAudioRecorder(url: fileURL, settings: settings)
        } catch {
            throw ShellVoiceRecordingError.failed("无法创建录音器: \(error.localizedDescription)")
        }

        guard audioRecorder.record() else {
            try? FileManager.default.removeItem(at: fileURL)
            throw ShellVoiceRecordingError.failed("无法开始录音")
        }

        self.recorder = audioRecorder
        self.currentFileURL = fileURL
        self.startedAt = Date()
        self.onAutoFinish = onAutoFinish

        let ns = UInt64(max(0.5, maxDuration) * 1_000_000_000)
        self.maxDurationTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: ns)
            guard !Task.isCancelled, let self, self.recorder != nil else { return }
            let callback = self.onAutoFinish
            do {
                let note = try self.finishRecording()
                callback?(.success(note))
            } catch let error as ShellVoiceRecordingError {
                callback?(.failure(error))
            } catch {
                callback?(.failure(.failed(error.localizedDescription)))
            }
        }
    }

    public func finishRecording() throws -> ShellChatVoiceNote {
        maxDurationTask?.cancel()
        maxDurationTask = nil
        onAutoFinish = nil

        guard let recorder, let fileURL = currentFileURL else {
            throw ShellVoiceRecordingError.failed("当前未处于录音状态")
        }

        let elapsed = max(recorder.currentTime, Date().timeIntervalSince(startedAt ?? Date()))
        recorder.stop()
        self.recorder = nil
        self.currentFileURL = nil
        self.startedAt = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)

        return ShellChatVoiceNote(
            fileURL: fileURL,
            duration: elapsed,
            ownsTemporaryFile: true
        )
    }

    public func cancelRecording() {
        maxDurationTask?.cancel()
        maxDurationTask = nil
        onAutoFinish = nil

        if let recorder {
            recorder.stop()
            self.recorder = nil
        }
        if let fileURL = currentFileURL {
            try? FileManager.default.removeItem(at: fileURL)
            self.currentFileURL = nil
        }
        startedAt = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func handleAudioSessionInterruption() {
        guard recorder != nil else { return }
        let callback = onAutoFinish
        cancelRecording()
        callback?(.failure(.interrupted("系统音频中断，已取消本次录音")))
    }
}
