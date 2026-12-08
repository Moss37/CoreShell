import CoreShell
import AVFoundation
import Foundation
import MediaPlayer
import UIKit

// MARK: - 1. ShellVideoPlayerView & ShellFeedAutoPlayCoordinator（原生视频播放器与信息流自动播放）

@MainActor
public final class ShellVideoPlayerView: UIView {
    private let playerLayer = AVPlayerLayer()
    private var player: AVPlayer?
    public private(set) var isMuted: Bool = true
    public private(set) var playbackRate: Float = 1.0

    public override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        playerLayer.videoGravity = .resizeAspectFill
        layer.addSublayer(playerLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func layoutSubviews() {
        super.layoutSubviews()
        playerLayer.frame = bounds
    }

    public func load(url: URL, autoPlay: Bool = true, muted: Bool = true) {
        let item = AVPlayerItem(url: url)
        let avPlayer = AVPlayer(playerItem: item)
        avPlayer.isMuted = muted
        isMuted = muted
        player = avPlayer
        playerLayer.player = avPlayer
        if autoPlay {
            play()
        }
    }

    public func play() {
        player?.play()
        player?.rate = playbackRate
    }

    public func pause() {
        player?.pause()
    }

    public func setMuted(_ muted: Bool) {
        isMuted = muted
        player?.isMuted = muted
    }

    public func setRate(_ rate: Float) {
        playbackRate = max(0.5, min(2.0, rate))
        if player?.timeControlStatus == .playing {
            player?.rate = playbackRate
        }
    }
}

/// 信息流视频自动播放协调器：计算滚动视口内居中可见度最高的候选 Cell 并自动播放
@MainActor
public final class ShellFeedAutoPlayCoordinator {
    public private(set) var activeIndexPath: IndexPath?

    public init() {}

    /// 从可见 Cell 列表及各自在滚动容器中的 frame 选出最居中且可见比例 >= 60% 的目标
    @discardableResult
    public func selectBestCandidate(
        visibleFrames: [(indexPath: IndexPath, frame: CGRect)],
        viewport: CGRect
    ) -> IndexPath? {
        let viewportCenterY = viewport.midY
        var best: (IndexPath, CGFloat)?

        for entry in visibleFrames {
            let intersection = entry.frame.intersection(viewport)
            guard entry.frame.height > 0 else { continue }
            let visibility = intersection.height / entry.frame.height
            guard visibility >= 0.6 else { continue }
            let distance = abs(entry.frame.midY - viewportCenterY)
            if let current = best {
                if distance < current.1 {
                    best = (entry.indexPath, distance)
                }
            } else {
                best = (entry.indexPath, distance)
            }
        }
        activeIndexPath = best?.0
        return activeIndexPath
    }
}

// MARK: - 2. ShellAudioPlayerService & ShellMiniAudioBar（全局后台音频播放与锁屏控制）

public struct ShellAudioTrack: Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let artist: String
    public let url: URL
    public let durationSeconds: Double

    public init(id: String, title: String, artist: String, url: URL, durationSeconds: Double = 0) {
        self.id = id
        self.title = title
        self.artist = artist
        self.url = url
        self.durationSeconds = max(0, durationSeconds)
    }
}

@MainActor
public final class ShellAudioPlayerService {
    public static let shared = ShellAudioPlayerService()

    private var player: AVPlayer?
    public private(set) var queue: [ShellAudioTrack] = []
    public private(set) var currentIndex: Int = 0
    public private(set) var isPlaying: Bool = false
    public var onStateChange: (@MainActor (_ track: ShellAudioTrack?, _ isPlaying: Bool) -> Void)?

    public var currentTrack: ShellAudioTrack? {
        guard currentIndex >= 0, currentIndex < queue.count else { return nil }
        return queue[currentIndex]
    }

    public init() {}

    public func setQueue(_ tracks: [ShellAudioTrack], startAt index: Int = 0, autoPlay: Bool = false) {
        queue = tracks
        currentIndex = max(0, min(index, max(0, tracks.count - 1)))
        if let track = currentTrack {
            player = AVPlayer(url: track.url)
            updateNowPlayingInfo(for: track)
            if autoPlay {
                play()
            } else {
                isPlaying = false
                onStateChange?(track, false)
            }
        }
    }

    public func play() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        try? AVAudioSession.sharedInstance().setActive(true)
        player?.play()
        isPlaying = true
        onStateChange?(currentTrack, true)
    }

    public func pause() {
        player?.pause()
        isPlaying = false
        onStateChange?(currentTrack, false)
    }

    public func togglePlayPause() {
        if isPlaying { pause() } else { play() }
    }

    public func playNext() {
        guard !queue.isEmpty else { return }
        currentIndex = (currentIndex + 1) % queue.count
        if let track = currentTrack {
            player = AVPlayer(url: track.url)
            updateNowPlayingInfo(for: track)
            play()
        }
    }

    private func updateNowPlayingInfo(for track: ShellAudioTrack) {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPMediaItemPropertyPlaybackDuration: track.durationSeconds
        ]
    }
}

@MainActor
public final class ShellMiniAudioBar: UIView {
    private let titleLabel = ShellLabel(style: .caption, color: .textPrimary)
    private let playButton = UIButton(type: .system)
    private let nextButton = UIButton(type: .system)

    public override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = ShellColor.bgSurface.uiColor
        layer.cornerRadius = ShellMetrics.radiusMd
        layer.borderWidth = 1
        layer.borderColor = ShellColor.divider.uiColor.cgColor

        let stack = UIStackView()
        stack.axis = .horizontal
        stack.spacing = ShellMetrics.sm
        stack.alignment = .center
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12)

        titleLabel.text = "暂无播放曲目"
        playButton.setImage(UIImage(systemName: "play.fill"), for: .normal)
        playButton.tintColor = ShellColor.brandPrimary.uiColor
        playButton.addTarget(self, action: #selector(didTapPlay), for: .touchUpInside)

        nextButton.setImage(UIImage(systemName: "forward.end.fill"), for: .normal)
        nextButton.tintColor = ShellColor.textPrimary.uiColor
        nextButton.addTarget(self, action: #selector(didTapNext), for: .touchUpInside)

        stack.addArrangedSubview(titleLabel)
        stack.addArrangedSubview(playButton)
        stack.addArrangedSubview(nextButton)
        addSubview(stack)
        stack.shell.pinEdges(to: self)
        heightAnchor.constraint(equalToConstant: 48).isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public func render(track: ShellAudioTrack?, isPlaying: Bool) {
        titleLabel.text = track.map { "\($0.title) · \($0.artist)" } ?? "暂无播放曲目"
        playButton.setImage(UIImage(systemName: isPlaying ? "pause.fill" : "play.fill"), for: .normal)
    }

    @objc private func didTapPlay() {
        ShellAudioPlayerService.shared.togglePlayPause()
    }

    @objc private func didTapNext() {
        ShellAudioPlayerService.shared.playNext()
    }
}

// MARK: - 3. ShellImageCropperViewController（头像与封面比例裁剪器）

public enum ShellCropAspectRatio: Equatable, Sendable {
    case square
    case circle
    case ratio3x4
    case ratio16x9

    public var aspectWidthOverHeight: CGFloat {
        switch self {
        case .square, .circle: return 1.0
        case .ratio3x4: return 3.0 / 4.0
        case .ratio16x9: return 16.0 / 9.0
        }
    }
}

@MainActor
public final class ShellImageCropperViewController: UIViewController {
    private let sourceImage: UIImage
    private let cropMode: ShellCropAspectRatio
    private let onComplete: @MainActor (UIImage) -> Void
    private let imageView = UIImageView()

    public init(
        image: UIImage,
        mode: ShellCropAspectRatio = .circle,
        onComplete: @escaping @MainActor (UIImage) -> Void
    ) {
        self.sourceImage = image
        self.cropMode = mode
        self.onComplete = onComplete
        super.init(nibName: nil, bundle: nil)
        title = "裁剪图片"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        imageView.image = sourceImage
        imageView.contentMode = .scaleAspectFit
        view.addSubview(imageView)
        imageView.shell.pinEdges(to: view.safeAreaLayoutGuide)

        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "取消", style: .plain, target: self, action: #selector(cancelCrop))
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "完成", style: .done, target: self, action: #selector(confirmCrop))
    }

    /// 按目标比例中心裁剪并输出高清图
    public static func centerCrop(image: UIImage, mode: ShellCropAspectRatio) -> UIImage {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return image }
        let ratio = mode.aspectWidthOverHeight
        let targetWidth = min(size.width, size.height * ratio)
        let targetHeight = targetWidth / ratio
        let outSize = CGSize(width: targetWidth, height: targetHeight)
        let renderer = UIGraphicsImageRenderer(size: outSize)
        return renderer.image { ctx in
            if mode == .circle {
                UIBezierPath(ovalIn: CGRect(origin: .zero, size: outSize)).addClip()
            }
            let drawOrigin = CGPoint(x: -(size.width - targetWidth) / 2, y: -(size.height - targetHeight) / 2)
            image.draw(at: drawOrigin)
        }
    }

    @objc private func cancelCrop() {
        dismiss(animated: true)
    }

    @objc private func confirmCrop() {
        let cropped = Self.centerCrop(image: sourceImage, mode: cropMode)
        dismiss(animated: true) { [onComplete] in
            onComplete(cropped)
        }
    }
}

// MARK: - 4. ShellCameraScannerViewController（原生二维码/条码扫码器：真机采集 + 模拟器降级）

@MainActor
public final class ShellCameraScannerViewController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    private let onScanResult: @MainActor (String) -> Void
    private nonisolated(unsafe) var captureSession: AVCaptureSession?
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private let simulatorFallbackButton = ShellButton("模拟扫码结果（无摄像头降级）", variant: .secondary)
    private var isTorchOn = false
    private var hasDeliveredResult = false

    public init(onScanResult: @escaping @MainActor (String) -> Void) {
        self.onScanResult = onScanResult
        super.init(nibName: nil, bundle: nil)
        title = "扫一扫"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        captureSession?.stopRunning()
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "关闭", style: .plain, target: self, action: #selector(closeScanner))
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "flashlight.off.fill"),
            style: .plain,
            target: self,
            action: #selector(toggleTorch)
        )

        let hint = ShellLabel(style: .body, color: .textOnBrand)
        hint.text = "将二维码 / 条码放入框内即可自动扫描"
        hint.textAlignment = .center
        hint.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(hint)
        NSLayoutConstraint.activate([
            hint.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            hint.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -ShellMetrics.xl)
        ])

        simulatorFallbackButton.isHidden = true
        simulatorFallbackButton.onTap { [weak self] in
            self?.deliverResult("https://coreshell.dev/scan/demo-888")
        }
        view.addSubview(simulatorFallbackButton)
        NSLayoutConstraint.activate([
            simulatorFallbackButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            simulatorFallbackButton.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])

        Task { @MainActor [weak self] in
            await self?.configureCameraSessionIfAvailable()
        }
    }

    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }

    public override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        captureSession?.stopRunning()
    }

    private func configureCameraSessionIfAvailable() async {
        let status = await ShellPermission.ensure(
            .camera,
            rationaleTitle: "开启相机扫码",
            rationaleMessage: "用于扫描二维码与条形码。",
            from: self
        )
        guard status.isGranted,
              let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device) else {
            simulatorFallbackButton.isHidden = false
            return
        }

        let session = AVCaptureSession()
        let output = AVCaptureMetadataOutput()
        guard session.canAddInput(input), session.canAddOutput(output) else {
            simulatorFallbackButton.isHidden = false
            return
        }

        session.addInput(input)
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: DispatchQueue.main)
        let supported = output.availableMetadataObjectTypes
        let desired: [AVMetadataObject.ObjectType] = [.qr, .ean13, .ean8, .code128, .code39, .pdf417]
        output.metadataObjectTypes = desired.filter { supported.contains($0) }

        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        layer.frame = view.bounds
        view.layer.insertSublayer(layer, at: 0)

        self.captureSession = session
        self.previewLayer = layer
        self.simulatorFallbackButton.isHidden = true

        nonisolated(unsafe) let capturedSession = session
        DispatchQueue.global(qos: .userInitiated).async {
            capturedSession.startRunning()
        }
    }

    public nonisolated func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard let codeObj = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              let value = codeObj.stringValue,
              !value.isEmpty else { return }
        Task { @MainActor [weak self] in
            self?.deliverResult(value)
        }
    }

    public func deliverResult(_ payload: String) {
        guard !hasDeliveredResult else { return }
        hasDeliveredResult = true
        captureSession?.stopRunning()
        ShellHaptics.trigger(.success)
        dismiss(animated: true) { [onScanResult] in
            onScanResult(payload)
        }
    }

    @objc private func closeScanner() {
        captureSession?.stopRunning()
        dismiss(animated: true)
    }

    @objc private func toggleTorch() {
        guard let device = AVCaptureDevice.default(for: .video), device.hasTorch else {
            Shell.hud.toast("当前设备不支持闪光灯", style: .info)
            return
        }
        isTorchOn.toggle()
        try? device.lockForConfiguration()
        device.torchMode = isTorchOn ? .on : .off
        device.unlockForConfiguration()
        navigationItem.rightBarButtonItem?.image = UIImage(systemName: isTorchOn ? "flashlight.on.fill" : "flashlight.off.fill")
    }
}
