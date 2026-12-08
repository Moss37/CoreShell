@preconcurrency import AVFoundation
import UIKit

/// 仿微信自定义相机拍摄模式
public enum ShellWeChatCameraMode: Equatable, Sendable {
    /// 仅拍照（轻触快门拍照）
    case photoOnly
    /// 仅录短视频（点击或长按录制）
    case videoOnly
    /// 微信经典二合一（轻触拍照，长按录制短视频）
    case photoAndVideo
}

/// 仿微信自定义相机控制器（纯 `AVFoundation` + UIKit，绝不使用系统 `UIImagePickerController`）：
/// - 全屏实时取景，支持点击对焦测光动画、双指捏合变焦、闪光灯切换（自动/开/关）、前后摄像头翻转
/// - 底部微信经典圆形快门：支持轻触拍照、长按录短视频（带微信绿进度圆环与顶部录制计时）
/// - 拍后 / 录后全屏确认页：照片定格预览、视频自动循环播放，左下角“重拍”、右下角微信绿“使用”
@MainActor
public final class ShellWeChatCameraViewController: UIViewController {
    private let mode: ShellWeChatCameraMode
    private let photoOptions: ShellPhotoCaptureOptions
    private let videoOptions: ShellVideoCaptureOptions
    private let fileStore: ShellMediaFileStore
    private let completion: @MainActor (ShellMediaDriverOutcome) -> Void

    private let wechatGreen = UIColor(red: 0.03, green: 0.76, blue: 0.38, alpha: 1.0)
    private let sessionQueue = DispatchQueue(label: "com.coreshell.wechat.camera.session")
    private let captureSession = AVCaptureSession()
    private let photoOutput = AVCapturePhotoOutput()
    private let movieOutput = AVCaptureMovieFileOutput()

    private var videoDeviceInput: AVCaptureDeviceInput?
    private var audioDeviceInput: AVCaptureDeviceInput?
    private var currentPosition: AVCaptureDevice.Position
    private var flashMode: AVCaptureDevice.FlashMode = .auto
    private var baseZoomFactor: CGFloat = 1.0

    private let previewContainer = UIView()
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private let focusBoxView = UIView()

    // 顶部控制区
    private let closeButton = UIButton(type: .system)
    private let flashButton = UIButton(type: .system)
    private let switchCameraButton = UIButton(type: .system)
    private let recordingBadge = UIView()
    private let recordingTimeLabel = UILabel()

    // 底部快门与提示
    private let hintLabel = UILabel()
    private let shutterContainer = UIView()
    private let shutterOuterRing = UIView()
    private let shutterInnerCircle = UIView()
    private let progressRingLayer = CAShapeLayer()

    // 拍后 / 录后确认预览区
    private let reviewContainer = UIView()
    private let reviewImageView = UIImageView()
    private var reviewPlayer: AVPlayer?
    private var reviewPlayerLayer: AVPlayerLayer?
    private var reviewLoopObserver: NSObjectProtocol?
    private let retakeButton = UIButton(type: .system)
    private let confirmButton = UIButton(type: .system)

    private var isRecording = false
    private var recordingStartDate: Date?
    private var recordingTimer: Timer?
    private var pendingPhotoImage: UIImage?
    private var pendingVideoURL: URL?
    private var didFinish = false

    public init(
        mode: ShellWeChatCameraMode,
        photoOptions: ShellPhotoCaptureOptions = .default,
        videoOptions: ShellVideoCaptureOptions = .default,
        fileStore: ShellMediaFileStore = .shared,
        completion: @escaping @MainActor (ShellMediaDriverOutcome) -> Void
    ) {
        self.mode = mode
        self.photoOptions = photoOptions
        self.videoOptions = videoOptions
        self.fileStore = fileStore
        self.completion = completion
        let preferredPosition = (mode == .videoOnly) ? videoOptions.cameraPosition : photoOptions.cameraPosition
        self.currentPosition = (preferredPosition == .front) ? .front : .back
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }
    public override var prefersStatusBarHidden: Bool { true }

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        setupUI()
        configureCaptureSession()
    }

    public override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        startSessionIfNeeded()
    }

    public override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopRecordingTimer()
        stopReviewPlayback()
        stopSession()
    }

    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = previewContainer.bounds
        reviewPlayerLayer?.frame = reviewContainer.bounds
        layoutProgressRing()
    }

    // MARK: - AVFoundation 会话配置

    private func configureCaptureSession() {
        guard let videoDevice = Self.cameraDevice(for: currentPosition) else {
            finish(with: .hardwareUnavailable(.camera))
            return
        }

        let layer = AVCaptureVideoPreviewLayer(session: captureSession)
        layer.videoGravity = .resizeAspectFill
        layer.frame = previewContainer.bounds
        previewContainer.layer.insertSublayer(layer, at: 0)
        previewLayer = layer

        captureSession.beginConfiguration()
        captureSession.sessionPreset = .high

        do {
            let input = try AVCaptureDeviceInput(device: videoDevice)
            if captureSession.canAddInput(input) {
                captureSession.addInput(input)
                videoDeviceInput = input
            }
        } catch {
            captureSession.commitConfiguration()
            finish(with: .failed("无法初始化相机输入：\(error.localizedDescription)"))
            return
        }

        if mode != .photoOnly, let audioDevice = AVCaptureDevice.default(for: .audio) {
            if let audioInput = try? AVCaptureDeviceInput(device: audioDevice),
               captureSession.canAddInput(audioInput) {
                captureSession.addInput(audioInput)
                audioDeviceInput = audioInput
            }
        }

        if captureSession.canAddOutput(photoOutput) {
            captureSession.addOutput(photoOutput)
        }
        if mode != .photoOnly, captureSession.canAddOutput(movieOutput) {
            movieOutput.maxRecordedDuration = CMTime(seconds: videoOptions.maxDuration, preferredTimescale: 600)
            captureSession.addOutput(movieOutput)
        }

        captureSession.commitConfiguration()
        updateFlashButtonAppearance()
    }

    private func startSessionIfNeeded() {
        let session = captureSession
        sessionQueue.async {
            if !session.isRunning {
                session.startRunning()
            }
        }
    }

    private func stopSession() {
        let session = captureSession
        sessionQueue.async {
            if session.isRunning {
                session.stopRunning()
            }
        }
    }

    private static func cameraDevice(for position: AVCaptureDevice.Position) -> AVCaptureDevice? {
        if let dual = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position) {
            return dual
        }
        return AVCaptureDevice.default(for: .video)
    }

    // MARK: - 拍照与短视频录制操作

    @objc private func handleShutterTap() {
        guard !isRecording else {
            if mode == .videoOnly {
                stopVideoRecording()
            }
            return
        }
        switch mode {
        case .photoOnly, .photoAndVideo:
            capturePhoto()
        case .videoOnly:
            startVideoRecording()
        }
    }

    @objc private func handleShutterLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard mode != .photoOnly else { return }
        switch gesture.state {
        case .began:
            startVideoRecording()
        case .ended, .cancelled, .failed:
            if isRecording {
                stopVideoRecording()
            }
        default:
            break
        }
    }

    private func capturePhoto() {
        guard videoDeviceInput != nil else { return }
        let settings = AVCapturePhotoSettings()
        if photoOutput.supportedFlashModes.contains(flashMode) {
            settings.flashMode = flashMode
        }
        shutterContainer.isUserInteractionEnabled = false
        photoOutput.capturePhoto(with: settings, delegate: self)
    }

    private func startVideoRecording() {
        guard !isRecording, !movieOutput.isRecording else { return }
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("shell_cam_\(UUID().uuidString).mov")

        isRecording = true
        recordingStartDate = Date()
        recordingBadge.isHidden = false
        hintLabel.isHidden = true
        closeButton.isHidden = true
        flashButton.isHidden = true
        switchCameraButton.isHidden = true

        UIView.animate(withDuration: 0.2) {
            self.shutterOuterRing.transform = CGAffineTransform(scaleX: 1.28, y: 1.28)
            self.shutterInnerCircle.transform = CGAffineTransform(scaleX: 0.62, y: 0.62)
        }
        progressRingLayer.isHidden = false
        progressRingLayer.strokeEnd = 0

        movieOutput.startRecording(to: tempURL, recordingDelegate: self)
        recordingTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.updateRecordingProgress()
            }
        }
    }

    private func stopVideoRecording() {
        guard isRecording else { return }
        isRecording = false
        stopRecordingTimer()
        if movieOutput.isRecording {
            movieOutput.stopRecording()
        }
        resetShutterAppearance()
    }

    private func updateRecordingProgress() {
        guard isRecording, let start = recordingStartDate else { return }
        let elapsed = Date().timeIntervalSince(start)
        let progress = min(1.0, elapsed / videoOptions.maxDuration)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        progressRingLayer.strokeEnd = CGFloat(progress)
        CATransaction.commit()

        let secs = Int(elapsed)
        let maxSecs = Int(videoOptions.maxDuration)
        recordingTimeLabel.text = String(format: "%02d:%02d / %02d:%02d", secs / 60, secs % 60, maxSecs / 60, maxSecs % 60)

        if elapsed >= videoOptions.maxDuration {
            stopVideoRecording()
        }
    }

    private func stopRecordingTimer() {
        recordingTimer?.invalidate()
        recordingTimer = nil
    }

    private func resetShutterAppearance() {
        recordingBadge.isHidden = true
        progressRingLayer.isHidden = true
        progressRingLayer.strokeEnd = 0
        UIView.animate(withDuration: 0.2) {
            self.shutterOuterRing.transform = .identity
            self.shutterInnerCircle.transform = .identity
        }
    }

    // MARK: - 拍后 / 录后预览确认

    private func showPhotoReview(_ image: UIImage) {
        let processed = photoOptions.postProcess?(image) ?? image
        pendingPhotoImage = processed
        pendingVideoURL = nil

        reviewImageView.image = processed
        reviewImageView.isHidden = false
        reviewContainer.isHidden = false
        setCaptureControlsHidden(true)
        shutterContainer.isUserInteractionEnabled = true
    }

    private func showVideoReview(url: URL) {
        pendingVideoURL = url
        pendingPhotoImage = nil

        reviewImageView.isHidden = true
        reviewContainer.isHidden = false
        setCaptureControlsHidden(true)
        shutterContainer.isUserInteractionEnabled = true

        stopReviewPlayback()
        let player = AVPlayer(url: url)
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resizeAspect
        layer.frame = reviewContainer.bounds
        reviewContainer.layer.insertSublayer(layer, at: 0)
        reviewPlayer = player
        reviewPlayerLayer = layer

        reviewLoopObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: player.currentItem,
            queue: .main
        ) { [weak player] _ in
            Task { @MainActor in
                player?.seek(to: .zero)
                player?.play()
            }
        }
        player.play()
    }

    private func stopReviewPlayback() {
        if let observer = reviewLoopObserver {
            NotificationCenter.default.removeObserver(observer)
            reviewLoopObserver = nil
        }
        reviewPlayer?.pause()
        reviewPlayer = nil
        reviewPlayerLayer?.removeFromSuperlayer()
        reviewPlayerLayer = nil
    }

    private func setCaptureControlsHidden(_ hidden: Bool) {
        closeButton.isHidden = hidden
        flashButton.isHidden = hidden
        switchCameraButton.isHidden = hidden
        shutterContainer.isHidden = hidden
        hintLabel.isHidden = hidden
    }

    @objc private func handleRetakeTap() {
        stopReviewPlayback()
        if let url = pendingVideoURL {
            try? FileManager.default.removeItem(at: url)
        }
        pendingVideoURL = nil
        pendingPhotoImage = nil
        reviewImageView.image = nil
        reviewContainer.isHidden = true
        setCaptureControlsHidden(false)
    }

    @objc private func handleConfirmTap() {
        if let image = pendingPhotoImage {
            confirmPhoto(image)
        } else if let videoURL = pendingVideoURL {
            confirmVideo(url: videoURL)
        }
    }

    private func confirmPhoto(_ image: UIImage) {
        guard let data = image.jpegData(compressionQuality: photoOptions.jpegCompressionQuality),
              let url = try? fileStore.writeTemporaryData(data, fileExtension: "jpg") else {
            finish(with: .failed("无法保存拍摄的照片"))
            return
        }
        let pixelSize = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        let attachment = ShellMediaAttachment.localImage(
            fileURL: url,
            source: .cameraCapture,
            pixelSize: pixelSize,
            ownsTemporaryFile: true
        )
        finish(with: .picked([attachment]))
    }

    private func confirmVideo(url: URL) {
        stopReviewPlayback()
        confirmButton.isEnabled = false
        let fileStore = self.fileStore
        Task { @MainActor [weak self] in
            guard let copiedURL = try? fileStore.stageTemporaryCopy(from: url, preferredExtension: "mov") else {
                try? FileManager.default.removeItem(at: url)
                self?.finish(with: .failed("无法保存录制的视频"))
                return
            }
            try? FileManager.default.removeItem(at: url)

            let meta = await ShellVideoMetadataExtractor.extract(from: copiedURL, fileStore: fileStore)
            let attachment = ShellMediaAttachment.localVideo(
                fileURL: copiedURL,
                thumbnailURL: meta.thumbnailURL,
                durationSeconds: meta.durationSeconds,
                pixelSize: meta.pixelSize,
                source: .cameraCapture,
                ownsTemporaryFile: true
            )
            self?.finish(with: .picked([attachment]))
        }
    }

    // MARK: - 摄像头交互（切换前后摄、闪光灯、点击对焦、捏合变焦）

    @objc private func handleCloseTap() {
        if let url = pendingVideoURL {
            try? FileManager.default.removeItem(at: url)
        }
        finish(with: .cancelled())
    }

    @objc private func handleFlashTap() {
        switch flashMode {
        case .auto: flashMode = .on
        case .on: flashMode = .off
        case .off: flashMode = .auto
        @unknown default: flashMode = .auto
        }
        updateFlashButtonAppearance()
    }

    private func updateFlashButtonAppearance() {
        let symbol: String
        switch flashMode {
        case .auto: symbol = "bolt.badge.a"
        case .on: symbol = "bolt.fill"
        case .off: symbol = "bolt.slash"
        @unknown default: symbol = "bolt.badge.a"
        }
        flashButton.setImage(UIImage(systemName: symbol), for: .normal)
    }

    @objc private func handleSwitchCameraTap() {
        guard !isRecording else { return }
        let nextPosition: AVCaptureDevice.Position = (currentPosition == .back) ? .front : .back
        guard let nextDevice = Self.cameraDevice(for: nextPosition),
              let nextInput = try? AVCaptureDeviceInput(device: nextDevice) else {
            return
        }
        captureSession.beginConfiguration()
        if let currentInput = videoDeviceInput {
            captureSession.removeInput(currentInput)
        }
        if captureSession.canAddInput(nextInput) {
            captureSession.addInput(nextInput)
            videoDeviceInput = nextInput
            currentPosition = nextPosition
        }
        captureSession.commitConfiguration()
    }

    @objc private func handlePreviewTap(_ gesture: UITapGestureRecognizer) {
        guard let previewLayer, let device = videoDeviceInput?.device else { return }
        let point = gesture.location(in: previewContainer)
        let devicePoint = previewLayer.captureDevicePointConverted(fromLayerPoint: point)

        do {
            try device.lockForConfiguration()
            if device.isFocusPointOfInterestSupported {
                device.focusPointOfInterest = devicePoint
                device.focusMode = .autoFocus
            }
            if device.isExposurePointOfInterestSupported {
                device.exposurePointOfInterest = devicePoint
                device.exposureMode = .autoExpose
            }
            device.unlockForConfiguration()
        } catch {
            return
        }

        focusBoxView.center = point
        focusBoxView.isHidden = false
        focusBoxView.alpha = 1
        focusBoxView.transform = CGAffineTransform(scaleX: 1.35, y: 1.35)
        UIView.animate(withDuration: 0.22) {
            self.focusBoxView.transform = .identity
        } completion: { _ in
            UIView.animate(withDuration: 0.3, delay: 0.6) {
                self.focusBoxView.alpha = 0
            }
        }
    }

    @objc private func handlePinchZoom(_ gesture: UIPinchGestureRecognizer) {
        guard let device = videoDeviceInput?.device else { return }
        if gesture.state == .began {
            baseZoomFactor = device.videoZoomFactor
        }
        let maxZoom = min(6.0, device.activeFormat.videoMaxZoomFactor)
        let target = min(maxZoom, max(1.0, baseZoomFactor * gesture.scale))
        do {
            try device.lockForConfiguration()
            device.videoZoomFactor = target
            device.unlockForConfiguration()
        } catch {
            return
        }
    }

    private func finish(with outcome: ShellMediaDriverOutcome) {
        guard !didFinish else { return }
        didFinish = true
        stopRecordingTimer()
        stopReviewPlayback()
        stopSession()
        dismiss(animated: true) { [completion] in
            completion(outcome)
        }
    }

    // MARK: - UI 搭建

    private func setupUI() {
        previewContainer.backgroundColor = .black
        previewContainer.translatesAutoresizingMaskIntoConstraints = false
        previewContainer.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handlePreviewTap(_:))))
        previewContainer.addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(handlePinchZoom(_:))))

        focusBoxView.frame = CGRect(x: 0, y: 0, width: 72, height: 72)
        focusBoxView.layer.borderColor = UIColor.systemYellow.cgColor
        focusBoxView.layer.borderWidth = 1.5
        focusBoxView.isHidden = true
        focusBoxView.isUserInteractionEnabled = false
        previewContainer.addSubview(focusBoxView)

        let topSymbolConfig = UIImage.SymbolConfiguration(pointSize: 20, weight: .semibold)
        closeButton.setImage(UIImage(systemName: "xmark", withConfiguration: topSymbolConfig), for: .normal)
        closeButton.tintColor = .white
        closeButton.addTarget(self, action: #selector(handleCloseTap), for: .touchUpInside)
        closeButton.translatesAutoresizingMaskIntoConstraints = false

        flashButton.setImage(UIImage(systemName: "bolt.badge.a", withConfiguration: topSymbolConfig), for: .normal)
        flashButton.tintColor = .white
        flashButton.addTarget(self, action: #selector(handleFlashTap), for: .touchUpInside)
        flashButton.translatesAutoresizingMaskIntoConstraints = false

        switchCameraButton.setImage(UIImage(systemName: "arrow.triangle.2.circlepath.camera", withConfiguration: topSymbolConfig), for: .normal)
        switchCameraButton.tintColor = .white
        switchCameraButton.addTarget(self, action: #selector(handleSwitchCameraTap), for: .touchUpInside)
        switchCameraButton.translatesAutoresizingMaskIntoConstraints = false

        // 顶部录制计时胶囊
        recordingBadge.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        recordingBadge.layer.cornerRadius = 13
        recordingBadge.isHidden = true
        recordingBadge.translatesAutoresizingMaskIntoConstraints = false
        let redDot = UIView()
        redDot.backgroundColor = .systemRed
        redDot.layer.cornerRadius = 4
        redDot.translatesAutoresizingMaskIntoConstraints = false
        recordingTimeLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        recordingTimeLabel.textColor = .white
        recordingTimeLabel.text = "00:00"
        recordingTimeLabel.translatesAutoresizingMaskIntoConstraints = false
        recordingBadge.addSubview(redDot)
        recordingBadge.addSubview(recordingTimeLabel)

        // 底部提示与微信快门
        hintLabel.font = .systemFont(ofSize: 13, weight: .medium)
        hintLabel.textColor = UIColor.white.withAlphaComponent(0.9)
        hintLabel.textAlignment = .center
        switch mode {
        case .photoOnly: hintLabel.text = "轻触拍照"
        case .videoOnly: hintLabel.text = "轻触或长按录制短视频"
        case .photoAndVideo: hintLabel.text = "轻触拍照，按住摄像"
        }
        hintLabel.translatesAutoresizingMaskIntoConstraints = false

        shutterContainer.translatesAutoresizingMaskIntoConstraints = false
        shutterOuterRing.backgroundColor = UIColor.white.withAlphaComponent(0.32)
        shutterOuterRing.layer.cornerRadius = 40
        shutterOuterRing.translatesAutoresizingMaskIntoConstraints = false

        shutterInnerCircle.backgroundColor = .white
        shutterInnerCircle.layer.cornerRadius = 29
        shutterInnerCircle.translatesAutoresizingMaskIntoConstraints = false

        progressRingLayer.fillColor = UIColor.clear.cgColor
        progressRingLayer.strokeColor = wechatGreen.cgColor
        progressRingLayer.lineWidth = 5
        progressRingLayer.lineCap = .round
        progressRingLayer.strokeEnd = 0
        progressRingLayer.isHidden = true
        shutterOuterRing.layer.addSublayer(progressRingLayer)

        shutterContainer.addSubview(shutterOuterRing)
        shutterContainer.addSubview(shutterInnerCircle)
        shutterContainer.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleShutterTap)))
        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleShutterLongPress(_:)))
        longPress.minimumPressDuration = 0.25
        shutterContainer.addGestureRecognizer(longPress)

        // 拍后确认页
        reviewContainer.backgroundColor = .black
        reviewContainer.isHidden = true
        reviewContainer.translatesAutoresizingMaskIntoConstraints = false

        reviewImageView.contentMode = .scaleAspectFit
        reviewImageView.translatesAutoresizingMaskIntoConstraints = false

        let actionSymbolConfig = UIImage.SymbolConfiguration(pointSize: 24, weight: .bold)
        retakeButton.setImage(UIImage(systemName: "arrow.uturn.backward", withConfiguration: actionSymbolConfig), for: .normal)
        retakeButton.tintColor = .black
        retakeButton.backgroundColor = UIColor.white.withAlphaComponent(0.92)
        retakeButton.layer.cornerRadius = 34
        retakeButton.addTarget(self, action: #selector(handleRetakeTap), for: .touchUpInside)
        retakeButton.translatesAutoresizingMaskIntoConstraints = false

        confirmButton.setImage(UIImage(systemName: "checkmark", withConfiguration: actionSymbolConfig), for: .normal)
        confirmButton.tintColor = .white
        confirmButton.backgroundColor = wechatGreen
        confirmButton.layer.cornerRadius = 34
        confirmButton.addTarget(self, action: #selector(handleConfirmTap), for: .touchUpInside)
        confirmButton.translatesAutoresizingMaskIntoConstraints = false

        reviewContainer.addSubview(reviewImageView)
        reviewContainer.addSubview(retakeButton)
        reviewContainer.addSubview(confirmButton)

        view.addSubview(previewContainer)
        view.addSubview(closeButton)
        view.addSubview(flashButton)
        view.addSubview(switchCameraButton)
        view.addSubview(recordingBadge)
        view.addSubview(hintLabel)
        view.addSubview(shutterContainer)
        view.addSubview(reviewContainer)

        NSLayoutConstraint.activate([
            previewContainer.topAnchor.constraint(equalTo: view.topAnchor),
            previewContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            previewContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            previewContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            closeButton.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 14),
            closeButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            closeButton.widthAnchor.constraint(equalToConstant: 40),
            closeButton.heightAnchor.constraint(equalToConstant: 40),

            switchCameraButton.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            switchCameraButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            switchCameraButton.widthAnchor.constraint(equalToConstant: 40),
            switchCameraButton.heightAnchor.constraint(equalToConstant: 40),

            flashButton.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            flashButton.trailingAnchor.constraint(equalTo: switchCameraButton.leadingAnchor, constant: -14),
            flashButton.widthAnchor.constraint(equalToConstant: 40),
            flashButton.heightAnchor.constraint(equalToConstant: 40),

            recordingBadge.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            recordingBadge.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            recordingBadge.heightAnchor.constraint(equalToConstant: 26),
            redDot.leadingAnchor.constraint(equalTo: recordingBadge.leadingAnchor, constant: 10),
            redDot.centerYAnchor.constraint(equalTo: recordingBadge.centerYAnchor),
            redDot.widthAnchor.constraint(equalToConstant: 8),
            redDot.heightAnchor.constraint(equalToConstant: 8),
            recordingTimeLabel.leadingAnchor.constraint(equalTo: redDot.trailingAnchor, constant: 6),
            recordingTimeLabel.trailingAnchor.constraint(equalTo: recordingBadge.trailingAnchor, constant: -10),
            recordingTimeLabel.centerYAnchor.constraint(equalTo: recordingBadge.centerYAnchor),

            shutterContainer.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            shutterContainer.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -28),
            shutterContainer.widthAnchor.constraint(equalToConstant: 80),
            shutterContainer.heightAnchor.constraint(equalToConstant: 80),

            shutterOuterRing.topAnchor.constraint(equalTo: shutterContainer.topAnchor),
            shutterOuterRing.leadingAnchor.constraint(equalTo: shutterContainer.leadingAnchor),
            shutterOuterRing.trailingAnchor.constraint(equalTo: shutterContainer.trailingAnchor),
            shutterOuterRing.bottomAnchor.constraint(equalTo: shutterContainer.bottomAnchor),

            shutterInnerCircle.centerXAnchor.constraint(equalTo: shutterContainer.centerXAnchor),
            shutterInnerCircle.centerYAnchor.constraint(equalTo: shutterContainer.centerYAnchor),
            shutterInnerCircle.widthAnchor.constraint(equalToConstant: 58),
            shutterInnerCircle.heightAnchor.constraint(equalToConstant: 58),

            hintLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            hintLabel.bottomAnchor.constraint(equalTo: shutterContainer.topAnchor, constant: -16),

            reviewContainer.topAnchor.constraint(equalTo: view.topAnchor),
            reviewContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            reviewContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            reviewContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            reviewImageView.topAnchor.constraint(equalTo: reviewContainer.topAnchor),
            reviewImageView.leadingAnchor.constraint(equalTo: reviewContainer.leadingAnchor),
            reviewImageView.trailingAnchor.constraint(equalTo: reviewContainer.trailingAnchor),
            reviewImageView.bottomAnchor.constraint(equalTo: reviewContainer.bottomAnchor),

            retakeButton.leadingAnchor.constraint(equalTo: reviewContainer.leadingAnchor, constant: 48),
            retakeButton.bottomAnchor.constraint(equalTo: reviewContainer.safeAreaLayoutGuide.bottomAnchor, constant: -36),
            retakeButton.widthAnchor.constraint(equalToConstant: 68),
            retakeButton.heightAnchor.constraint(equalToConstant: 68),

            confirmButton.trailingAnchor.constraint(equalTo: reviewContainer.trailingAnchor, constant: -48),
            confirmButton.bottomAnchor.constraint(equalTo: reviewContainer.safeAreaLayoutGuide.bottomAnchor, constant: -36),
            confirmButton.widthAnchor.constraint(equalToConstant: 68),
            confirmButton.heightAnchor.constraint(equalToConstant: 68)
        ])
    }

    private func layoutProgressRing() {
        let bounds = shutterOuterRing.bounds
        guard bounds.width > 0 else { return }
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let radius = bounds.width / 2 - 2.5
        let path = UIBezierPath(
            arcCenter: center,
            radius: radius,
            startAngle: -.pi / 2,
            endAngle: .pi * 1.5,
            clockwise: true
        )
        progressRingLayer.path = path.cgPath
        progressRingLayer.frame = bounds
    }
}

// MARK: - AVCapturePhotoCaptureDelegate & AVCaptureFileOutputRecordingDelegate

extension ShellWeChatCameraViewController: AVCapturePhotoCaptureDelegate, AVCaptureFileOutputRecordingDelegate {
    public nonisolated func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishProcessingPhoto photo: AVCapturePhoto,
        error: Error?
    ) {
        let imageData = photo.fileDataRepresentation()
        let errorMessage = error?.localizedDescription
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let errorMessage {
                self.shutterContainer.isUserInteractionEnabled = true
                Shell.hud.toast("拍照失败：\(errorMessage)", style: .error)
                return
            }
            guard let imageData, var image = UIImage(data: imageData) else {
                self.shutterContainer.isUserInteractionEnabled = true
                Shell.hud.toast("无法解析拍摄的照片", style: .error)
                return
            }
            if self.currentPosition == .front, let cgImage = image.cgImage {
                image = UIImage(cgImage: cgImage, scale: image.scale, orientation: .leftMirrored)
            }
            self.showPhotoReview(image)
        }
    }

    public nonisolated func fileOutput(
        _ output: AVCaptureFileOutput,
        didFinishRecordingTo outputFileURL: URL,
        from connections: [AVCaptureConnection],
        error: Error?
    ) {
        let errorCode = (error as NSError?)?.code
        let errorMessage = error?.localizedDescription
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.isRecording = false
            self.stopRecordingTimer()
            self.resetShutterAppearance()

            // AVErrorMaximumDurationReached (code -11810) 属于达到时长上限正常结束
            if let errorMessage, errorCode != AVError.maximumDurationReached.rawValue {
                try? FileManager.default.removeItem(at: outputFileURL)
                self.setCaptureControlsHidden(false)
                Shell.hud.toast("录制失败：\(errorMessage)", style: .error)
                return
            }
            self.showVideoReview(url: outputFileURL)
        }
    }
}
