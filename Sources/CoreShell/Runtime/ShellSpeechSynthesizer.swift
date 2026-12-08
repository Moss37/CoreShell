import AVFoundation
import Foundation

/// 语音朗读状态
public enum ShellSpeechState: Equatable, Sendable {
    case idle
    case speaking
    case paused
}

/// 语音合成发音人描述
public struct ShellSpeechVoiceInfo: Equatable, Sendable {
    public let identifier: String
    public let name: String
    public let language: String

    public init(identifier: String, name: String, language: String) {
        self.identifier = identifier
        self.name = name
        self.language = language
    }
}

/// 通用文本转语音朗读服务（封装 AVSpeechSynthesizer，支持播放/暂停/继续/停止、发音人选择、语速调节、定时关闭与播完回调）
@MainActor
public final class ShellSpeechSynthesizer: NSObject, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private nonisolated(unsafe) var sleepTimerTask: Task<Void, Never>?
    public private(set) var sleepTimerDeadline: Date?
    public private(set) var state: ShellSpeechState = .idle

    public var onStateChange: (@MainActor (ShellSpeechState) -> Void)?
    public var onDidFinishUtterance: (@MainActor () -> Void)?

    public override init() {
        super.init()
        synthesizer.delegate = self
    }

    deinit {
        sleepTimerTask?.cancel()
    }

    /// 获取系统可用的指定语言前缀发音人列表（默认中文）
    public static func availableVoices(languagePrefix: String = "zh") -> [ShellSpeechVoiceInfo] {
        let voices = AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.lowercased().hasPrefix(languagePrefix.lowercased()) }
            .sorted { lhs, rhs in
                if lhs.language != rhs.language {
                    return lhs.language < rhs.language
                }
                return lhs.name < rhs.name
            }
        return voices.map {
            ShellSpeechVoiceInfo(identifier: $0.identifier, name: $0.name, language: $0.language)
        }
    }

    public func speak(
        text: String,
        language: String = "zh-CN",
        voiceIdentifier: String? = nil,
        rate: Float = AVSpeechUtteranceDefaultSpeechRate,
        pitch: Float = 1.0
    ) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if synthesizer.isSpeaking || synthesizer.isPaused {
            synthesizer.stopSpeaking(at: .immediate)
        }

        configureAudioSessionIfNeeded()
        let utterance = AVSpeechUtterance(string: trimmed)
        if let voiceIdentifier, !voiceIdentifier.isEmpty, let customVoice = AVSpeechSynthesisVoice(identifier: voiceIdentifier) {
            utterance.voice = customVoice
        } else {
            utterance.voice = AVSpeechSynthesisVoice(language: language)
        }
        utterance.rate = min(AVSpeechUtteranceMaximumSpeechRate, max(AVSpeechUtteranceMinimumSpeechRate, rate))
        utterance.pitchMultiplier = min(2.0, max(0.5, pitch))

        updateState(.speaking)
        synthesizer.speak(utterance)
    }

    /// 设置听书定时关闭（到达时长后自动停止朗读并触发回调）
    public func scheduleSleepTimer(seconds: TimeInterval, onExpired: (@MainActor () -> Void)? = nil) {
        cancelSleepTimer()
        guard seconds > 0 else { return }
        sleepTimerDeadline = Date().addingTimeInterval(seconds)
        let nanos = UInt64(max(0.1, seconds) * 1_000_000_000)
        sleepTimerTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: nanos)
            guard let self, !Task.isCancelled else { return }
            self.sleepTimerDeadline = nil
            self.sleepTimerTask = nil
            self.stop()
            onExpired?()
        }
    }

    /// 取消当前听书定时关闭
    public func cancelSleepTimer() {
        sleepTimerTask?.cancel()
        sleepTimerTask = nil
        sleepTimerDeadline = nil
    }

    /// 剩余定时关闭秒数（未开启返回 nil）
    public var remainingSleepSeconds: TimeInterval? {
        guard let deadline = sleepTimerDeadline else { return nil }
        let remaining = deadline.timeIntervalSinceNow
        return remaining > 0 ? remaining : nil
    }

    public func pause() {
        guard synthesizer.isSpeaking else { return }
        synthesizer.pauseSpeaking(at: .word)
        updateState(.paused)
    }

    public func resume() {
        guard synthesizer.isPaused else { return }
        synthesizer.continueSpeaking()
        updateState(.speaking)
    }

    public func stop() {
        cancelSleepTimer()
        if synthesizer.isSpeaking || synthesizer.isPaused {
            synthesizer.stopSpeaking(at: .immediate)
        }
        updateState(.idle)
    }

    private func updateState(_ newState: ShellSpeechState) {
        guard state != newState else { return }
        state = newState
        onStateChange?(newState)
    }

    private func configureAudioSessionIfNeeded() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        try? session.setActive(true)
    }

    // MARK: - AVSpeechSynthesizerDelegate

    public nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.updateState(.idle)
            self.onDidFinishUtterance?()
        }
    }

    public nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            self?.updateState(.idle)
        }
    }
}
