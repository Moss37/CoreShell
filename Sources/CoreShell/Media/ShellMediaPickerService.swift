import AVFoundation
import PhotosUI
import UIKit
import UniformTypeIdentifiers

public enum ShellCameraPosition: Sendable {
    case rear
    case front

    internal var uiCameraDevice: UIImagePickerController.CameraDevice {
        switch self {
        case .rear: return .rear
        case .front: return .front
        }
    }
}

public enum ShellMediaHardwareKind: Equatable, Sendable {
    case camera
    case microphone
}

/// 拍照配置（支持前后摄像头与拍后处理，如头像方形裁剪、凭证保留原图）
public struct ShellPhotoCaptureOptions: Sendable {
    public let cameraPosition: ShellCameraPosition
    public let jpegCompressionQuality: CGFloat
    public let postProcess: (@Sendable (UIImage) -> UIImage)?

    public init(
        cameraPosition: ShellCameraPosition = .rear,
        jpegCompressionQuality: CGFloat = 0.9,
        postProcess: (@Sendable (UIImage) -> UIImage)? = nil
    ) {
        self.cameraPosition = cameraPosition
        self.jpegCompressionQuality = min(1.0, max(0.1, jpegCompressionQuality))
        self.postProcess = postProcess
    }

    public static let `default` = ShellPhotoCaptureOptions()
}

/// 短视频录制配置
public struct ShellVideoCaptureOptions: Sendable {
    public let maxDuration: TimeInterval
    public let cameraPosition: ShellCameraPosition
    public let quality: UIImagePickerController.QualityType

    public init(
        maxDuration: TimeInterval = 180,
        cameraPosition: ShellCameraPosition = .rear,
        quality: UIImagePickerController.QualityType = .typeHigh
    ) {
        self.maxDuration = max(1, maxDuration)
        self.cameraPosition = cameraPosition
        self.quality = quality
    }

    public static let `default` = ShellVideoCaptureOptions()
}

/// 媒体选择与拍摄统一返回结果（清晰区分成功、取消、权限拒绝、硬件不可用、录制中断与失败）
public enum ShellMediaPickResult: Equatable, Sendable {
    case completed(ShellMediaMergeResult)
    case cancelled
    case permissionDenied(ShellPermissionKind)
    case hardwareUnavailable(ShellMediaHardwareKind)
    case interrupted(String)
    case failed(String)
}

/// 底层采集驱动原始返回（供 `ShellMediaPicker` 统一执行配额合并、去重与临时文件清理）
public enum ShellMediaDriverOutcome: Equatable, Sendable {
    case picked([ShellMediaAttachment])
    case cancelled(orphanedTemporaryAttachments: [ShellMediaAttachment] = [])
    case permissionDenied(ShellPermissionKind)
    case hardwareUnavailable(ShellMediaHardwareKind)
    case interrupted(String)
    case failed(String)
}

/// 媒体采集驱动协议（生产默认使用系统 `PHPickerViewController` + `UIImagePickerController`，测试可注入可控驱动）
@MainActor
public protocol ShellMediaAcquisitionDriver: AnyObject {
    func presentPhotoLibrary(
        from presenter: UIViewController,
        rules: ShellMediaSelectionRules,
        existing: [ShellMediaAttachment],
        fileStore: ShellMediaFileStore
    ) async -> ShellMediaDriverOutcome

    func presentPhotoCapture(
        from presenter: UIViewController,
        options: ShellPhotoCaptureOptions,
        fileStore: ShellMediaFileStore
    ) async -> ShellMediaDriverOutcome

    func presentVideoCapture(
        from presenter: UIViewController,
        options: ShellVideoCaptureOptions,
        fileStore: ShellMediaFileStore
    ) async -> ShellMediaDriverOutcome
}

/// 统一媒体选择、拍照与短视频录制门面：
/// - 统一执行总数限制、分类限制、视频时长校验与已有项稳定 ID 去重；
/// - 取消或被规则拒绝的临时文件由 `ShellMediaFileStore` 自动清理，已确认文件在关闭选择器后仍保留可预览。
@MainActor
public final class ShellMediaPicker {
    public static let shared = ShellMediaPicker()

    public let fileStore: ShellMediaFileStore
    private let driver: any ShellMediaAcquisitionDriver

    public init(
        fileStore: ShellMediaFileStore = .shared,
        driver: (any ShellMediaAcquisitionDriver)? = nil
    ) {
        self.fileStore = fileStore
        self.driver = driver ?? ShellWeChatMediaAcquisitionDriver()
    }

    /// 从相册选择图片/视频（已有远程与本地附件均计入配额，取消保留原选择）
    public func pickFromLibrary(
        from presenter: UIViewController,
        existing: [ShellMediaAttachment] = [],
        rules: ShellMediaSelectionRules = .singleImage
    ) async -> ShellMediaPickResult {
        let quota = ShellMediaQuotaEvaluator.remainingQuota(existing: existing, rules: rules)
        guard quota.canAddAny else {
            return .completed(ShellMediaMergeResult(attachments: existing, added: [], rejected: []))
        }

        let outcome = await driver.presentPhotoLibrary(
            from: presenter,
            rules: rules,
            existing: existing,
            fileStore: fileStore
        )
        return finalize(outcome: outcome, existing: existing, rules: rules)
    }

    /// 现场拍照（复用 `ShellPermission` 检查相机权限，支持前后摄像头与拍后处理）
    public func capturePhoto(
        from presenter: UIViewController,
        existing: [ShellMediaAttachment] = [],
        rules: ShellMediaSelectionRules = .singleImage,
        options: ShellPhotoCaptureOptions = .default
    ) async -> ShellMediaPickResult {
        guard ShellMediaQuotaEvaluator.canAdd(kind: .image, existing: existing, rules: rules) else {
            return .completed(ShellMediaMergeResult(attachments: existing, added: [], rejected: []))
        }

        let outcome = await driver.presentPhotoCapture(
            from: presenter,
            options: options,
            fileStore: fileStore
        )
        return finalize(outcome: outcome, existing: existing, rules: rules)
    }

    /// 现场短视频录制（检查相机与麦克风权限，限制录制时长，返回视频文件、时长、尺寸与封面）
    public func captureVideo(
        from presenter: UIViewController,
        existing: [ShellMediaAttachment] = [],
        rules: ShellMediaSelectionRules = .mixed(maxTotal: 1, maxImages: 0, maxVideos: 1, maxVideoDuration: 180),
        options: ShellVideoCaptureOptions? = nil
    ) async -> ShellMediaPickResult {
        guard ShellMediaQuotaEvaluator.canAdd(kind: .video, existing: existing, rules: rules) else {
            return .completed(ShellMediaMergeResult(attachments: existing, added: [], rejected: []))
        }

        let resolvedOptions = options ?? ShellVideoCaptureOptions(
            maxDuration: rules.maxVideoDuration ?? 180
        )
        let outcome = await driver.presentVideoCapture(
            from: presenter,
            options: resolvedOptions,
            fileStore: fileStore
        )
        return finalize(outcome: outcome, existing: existing, rules: rules)
    }

    /// 微信经典二合一拍摄入口（轻触拍照、长按录短视频）
    public func captureMedia(
        from presenter: UIViewController,
        existing: [ShellMediaAttachment] = [],
        rules: ShellMediaSelectionRules = .mixed(maxTotal: 9, maxVideoDuration: 180),
        photoOptions: ShellPhotoCaptureOptions = .default,
        videoOptions: ShellVideoCaptureOptions? = nil
    ) async -> ShellMediaPickResult {
        let quota = ShellMediaQuotaEvaluator.remainingQuota(existing: existing, rules: rules)
        guard quota.canAddAny else {
            return .completed(ShellMediaMergeResult(attachments: existing, added: [], rejected: []))
        }

        let resolvedVideo = videoOptions ?? ShellVideoCaptureOptions(maxDuration: rules.maxVideoDuration ?? 180)
        if let wechatDriver = driver as? ShellWeChatMediaAcquisitionDriver {
            let mode: ShellWeChatCameraMode
            if quota.images > 0 && quota.videos > 0 {
                mode = .photoAndVideo
            } else if quota.images > 0 {
                mode = .photoOnly
            } else {
                mode = .videoOnly
            }
            let outcome = await wechatDriver.presentCamera(
                from: presenter,
                mode: mode,
                photoOptions: photoOptions,
                videoOptions: resolvedVideo,
                fileStore: fileStore
            )
            return finalize(outcome: outcome, existing: existing, rules: rules)
        }

        if quota.images > 0 {
            return await capturePhoto(from: presenter, existing: existing, rules: rules, options: photoOptions)
        }
        return await captureVideo(from: presenter, existing: existing, rules: rules, options: resolvedVideo)
    }

    private func finalize(
        outcome: ShellMediaDriverOutcome,
        existing: [ShellMediaAttachment],
        rules: ShellMediaSelectionRules
    ) -> ShellMediaPickResult {
        switch outcome {
        case let .picked(incoming):
            let merged = ShellMediaQuotaEvaluator.merge(
                existing: existing,
                incoming: incoming,
                rules: rules
            )
            // 被规则拒绝的新增项，自动清理其临时文件
            let rejectedAttachments = merged.rejected.map(\.attachment)
            if !rejectedAttachments.isEmpty {
                fileStore.cleanupOwnedFiles(for: rejectedAttachments)
            }
            return .completed(merged)

        case let .cancelled(orphans):
            if !orphans.isEmpty {
                fileStore.cleanupOwnedFiles(for: orphans)
            }
            return .cancelled

        case let .permissionDenied(kind):
            return .permissionDenied(kind)

        case let .hardwareUnavailable(hardware):
            return .hardwareUnavailable(hardware)

        case let .interrupted(reason):
            return .interrupted(reason)

        case let .failed(message):
            return .failed(message)
        }
    }
}

// MARK: - 默认仿微信自定义驱动（ShellWeChatAlbumPickerViewController + ShellWeChatCameraViewController）

@MainActor
public final class ShellWeChatMediaAcquisitionDriver: ShellMediaAcquisitionDriver {
    public init() {}

    public func presentPhotoLibrary(
        from presenter: UIViewController,
        rules: ShellMediaSelectionRules,
        existing: [ShellMediaAttachment],
        fileStore: ShellMediaFileStore
    ) async -> ShellMediaDriverOutcome {
        let quota = ShellMediaQuotaEvaluator.remainingQuota(existing: existing, rules: rules)
        guard quota.canAddAny else { return .picked([]) }

        let status = await ShellPermission.request(.photoLibrary)
        guard status.isGranted else {
            return .permissionDenied(.photoLibrary)
        }

        return await withCheckedContinuation { continuation in
            let albumVC = ShellWeChatAlbumPickerViewController(
                rules: rules,
                existing: existing,
                fileStore: fileStore
            ) { outcome in
                continuation.resume(returning: outcome)
            }
            presenter.present(albumVC, animated: true)
        }
    }

    public func presentPhotoCapture(
        from presenter: UIViewController,
        options: ShellPhotoCaptureOptions,
        fileStore: ShellMediaFileStore
    ) async -> ShellMediaDriverOutcome {
        await presentCamera(
            from: presenter,
            mode: .photoOnly,
            photoOptions: options,
            videoOptions: .default,
            fileStore: fileStore
        )
    }

    public func presentVideoCapture(
        from presenter: UIViewController,
        options: ShellVideoCaptureOptions,
        fileStore: ShellMediaFileStore
    ) async -> ShellMediaDriverOutcome {
        await presentCamera(
            from: presenter,
            mode: .videoOnly,
            photoOptions: .default,
            videoOptions: options,
            fileStore: fileStore
        )
    }

    public func presentCamera(
        from presenter: UIViewController,
        mode: ShellWeChatCameraMode,
        photoOptions: ShellPhotoCaptureOptions,
        videoOptions: ShellVideoCaptureOptions,
        fileStore: ShellMediaFileStore
    ) async -> ShellMediaDriverOutcome {
        guard AVCaptureDevice.default(for: .video) != nil else {
            return .hardwareUnavailable(.camera)
        }
        let cameraStatus = await ShellPermission.request(.camera)
        guard cameraStatus.isGranted else {
            return .permissionDenied(.camera)
        }
        if mode != .photoOnly {
            let micStatus = await ShellPermission.request(.microphone)
            guard micStatus.isGranted else {
                return .permissionDenied(.microphone)
            }
        }

        return await withCheckedContinuation { continuation in
            let cameraVC = ShellWeChatCameraViewController(
                mode: mode,
                photoOptions: photoOptions,
                videoOptions: videoOptions,
                fileStore: fileStore
            ) { outcome in
                continuation.resume(returning: outcome)
            }
            presenter.present(cameraVC, animated: true)
        }
    }
}

// MARK: - 可选系统实现（PHPickerViewController + UIImagePickerController）

@MainActor
public final class SystemMediaAcquisitionDriver: NSObject, ShellMediaAcquisitionDriver {
    private var activePHPickerDelegate: PHPickerBridge?
    private var activeCameraDelegate: CameraBridge?

    public override init() {
        super.init()
    }

    public func presentPhotoLibrary(
        from presenter: UIViewController,
        rules: ShellMediaSelectionRules,
        existing: [ShellMediaAttachment],
        fileStore: ShellMediaFileStore
    ) async -> ShellMediaDriverOutcome {
        let quota = ShellMediaQuotaEvaluator.remainingQuota(existing: existing, rules: rules)
        guard quota.canAddAny else { return .picked([]) }

        var configuration = PHPickerConfiguration(photoLibrary: .shared())
        configuration.selectionLimit = quota.total
        configuration.preferredAssetRepresentationMode = .current

        let allowImage = quota.images > 0
        let allowVideo = quota.videos > 0
        if allowImage && allowVideo {
            configuration.filter = .any(of: [.images, .videos])
        } else if allowImage {
            configuration.filter = .images
        } else if allowVideo {
            configuration.filter = .videos
        }

        return await withCheckedContinuation { continuation in
            let picker = PHPickerViewController(configuration: configuration)
            let bridge = PHPickerBridge(fileStore: fileStore) { [weak self] outcome in
                self?.activePHPickerDelegate = nil
                continuation.resume(returning: outcome)
            }
            self.activePHPickerDelegate = bridge
            picker.delegate = bridge
            presenter.present(picker, animated: true)
        }
    }

    public func presentPhotoCapture(
        from presenter: UIViewController,
        options: ShellPhotoCaptureOptions,
        fileStore: ShellMediaFileStore
    ) async -> ShellMediaDriverOutcome {
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            return .hardwareUnavailable(.camera)
        }
        let cameraStatus = await ShellPermission.request(.camera)
        guard cameraStatus.isGranted else {
            return .permissionDenied(.camera)
        }

        return await withCheckedContinuation { continuation in
            let picker = UIImagePickerController()
            picker.sourceType = .camera
            picker.mediaTypes = [UTType.image.identifier]
            if UIImagePickerController.isCameraDeviceAvailable(options.cameraPosition.uiCameraDevice) {
                picker.cameraDevice = options.cameraPosition.uiCameraDevice
            }
            let bridge = CameraBridge(
                mode: .photo(options),
                fileStore: fileStore
            ) { [weak self] outcome in
                self?.activeCameraDelegate = nil
                continuation.resume(returning: outcome)
            }
            self.activeCameraDelegate = bridge
            picker.delegate = bridge
            presenter.present(picker, animated: true)
        }
    }

    public func presentVideoCapture(
        from presenter: UIViewController,
        options: ShellVideoCaptureOptions,
        fileStore: ShellMediaFileStore
    ) async -> ShellMediaDriverOutcome {
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            return .hardwareUnavailable(.camera)
        }
        let cameraStatus = await ShellPermission.request(.camera)
        guard cameraStatus.isGranted else {
            return .permissionDenied(.camera)
        }
        let micStatus = await ShellPermission.request(.microphone)
        guard micStatus.isGranted else {
            return .permissionDenied(.microphone)
        }

        return await withCheckedContinuation { continuation in
            let picker = UIImagePickerController()
            picker.sourceType = .camera
            picker.mediaTypes = [UTType.movie.identifier]
            picker.videoMaximumDuration = options.maxDuration
            picker.videoQuality = options.quality
            if UIImagePickerController.isCameraDeviceAvailable(options.cameraPosition.uiCameraDevice) {
                picker.cameraDevice = options.cameraPosition.uiCameraDevice
            }
            let bridge = CameraBridge(
                mode: .video,
                fileStore: fileStore
            ) { [weak self] outcome in
                self?.activeCameraDelegate = nil
                continuation.resume(returning: outcome)
            }
            self.activeCameraDelegate = bridge
            picker.delegate = bridge
            presenter.present(picker, animated: true)
        }
    }
}

@MainActor
private final class PHPickerBridge: NSObject, PHPickerViewControllerDelegate {
    private let fileStore: ShellMediaFileStore
    private let completion: @MainActor (ShellMediaDriverOutcome) -> Void
    private var didFinish = false

    init(fileStore: ShellMediaFileStore, completion: @escaping @MainActor (ShellMediaDriverOutcome) -> Void) {
        self.fileStore = fileStore
        self.completion = completion
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        guard !didFinish else { return }
        didFinish = true
        picker.dismiss(animated: true)

        guard !results.isEmpty else {
            completion(.cancelled())
            return
        }

        let fileStore = self.fileStore
        let completion = self.completion
        Task {
            var loaded: [ShellMediaAttachment] = []
            for item in results {
                if let attachment = await Self.exportResult(item, fileStore: fileStore) {
                    loaded.append(attachment)
                }
            }
            await MainActor.run {
                if loaded.isEmpty {
                    completion(.failed("未能读取所选媒体文件"))
                } else {
                    completion(.picked(loaded))
                }
            }
        }
    }

    private static func exportResult(
        _ result: PHPickerResult,
        fileStore: ShellMediaFileStore
    ) async -> ShellMediaAttachment? {
        let provider = result.itemProvider
        let assetID = result.assetIdentifier
        let stableID = assetID ?? UUID().uuidString

        if provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier) {
            guard let stagedURL = await loadStagedFile(
                from: provider,
                typeIdentifier: UTType.movie.identifier,
                preferredExtension: "mov",
                fileStore: fileStore
            ) else { return nil }
            let meta = await ShellVideoMetadataExtractor.extract(from: stagedURL, fileStore: fileStore)
            return ShellMediaAttachment.localVideo(
                id: stableID,
                fileURL: stagedURL,
                thumbnailURL: meta.thumbnailURL,
                durationSeconds: meta.durationSeconds,
                pixelSize: meta.pixelSize,
                source: .photoLibrary(assetIdentifier: assetID),
                ownsTemporaryFile: true
            )
        }

        if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
            guard let stagedURL = await loadStagedFile(
                from: provider,
                typeIdentifier: UTType.image.identifier,
                preferredExtension: "jpg",
                fileStore: fileStore
            ) else { return nil }
            let size = UIImage(contentsOfFile: stagedURL.path)?.size
            return ShellMediaAttachment.localImage(
                id: stableID,
                fileURL: stagedURL,
                source: .photoLibrary(assetIdentifier: assetID),
                pixelSize: size,
                ownsTemporaryFile: true
            )
        }
        return nil
    }

    private static func loadStagedFile(
        from provider: NSItemProvider,
        typeIdentifier: String,
        preferredExtension: String,
        fileStore: ShellMediaFileStore
    ) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { url, _ in
                guard let url else {
                    continuation.resume(returning: nil)
                    return
                }
                let copied = try? fileStore.stageTemporaryCopy(from: url, preferredExtension: preferredExtension)
                continuation.resume(returning: copied)
            }
        }
    }
}

@MainActor
private final class CameraBridge: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    enum Mode {
        case photo(ShellPhotoCaptureOptions)
        case video
    }

    private let mode: Mode
    private let fileStore: ShellMediaFileStore
    private let completion: @MainActor (ShellMediaDriverOutcome) -> Void
    private var didFinish = false

    init(
        mode: Mode,
        fileStore: ShellMediaFileStore,
        completion: @escaping @MainActor (ShellMediaDriverOutcome) -> Void
    ) {
        self.mode = mode
        self.fileStore = fileStore
        self.completion = completion
    }

    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        guard !didFinish else { return }
        didFinish = true
        picker.dismiss(animated: true)
        completion(.cancelled())
    }

    func imagePickerController(
        _ picker: UIImagePickerController,
        didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
    ) {
        guard !didFinish else { return }
        didFinish = true
        picker.dismiss(animated: true)

        switch mode {
        case let .photo(options):
            guard let rawImage = (info[.editedImage] as? UIImage) ?? (info[.originalImage] as? UIImage) else {
                completion(.failed("拍照结果为空"))
                return
            }
            let processed = options.postProcess?(rawImage) ?? rawImage
            guard let jpegData = processed.jpegData(compressionQuality: options.jpegCompressionQuality) else {
                completion(.failed("图片编码失败"))
                return
            }
            do {
                let fileURL = try fileStore.writeTemporaryData(jpegData, fileExtension: "jpg")
                let attachment = ShellMediaAttachment.localImage(
                    fileURL: fileURL,
                    source: .cameraCapture,
                    pixelSize: processed.size,
                    ownsTemporaryFile: true
                )
                completion(.picked([attachment]))
            } catch {
                completion(.failed(error.localizedDescription))
            }

        case .video:
            guard let mediaURL = info[.mediaURL] as? URL else {
                completion(.interrupted("录制未生成有效视频文件"))
                return
            }
            let fileStore = self.fileStore
            let completion = self.completion
            Task {
                do {
                    let stagedURL = try fileStore.stageTemporaryCopy(from: mediaURL, preferredExtension: "mov")
                    let meta = await ShellVideoMetadataExtractor.extract(from: stagedURL, fileStore: fileStore)
                    let attachment = ShellMediaAttachment.localVideo(
                        fileURL: stagedURL,
                        thumbnailURL: meta.thumbnailURL,
                        durationSeconds: meta.durationSeconds,
                        pixelSize: meta.pixelSize,
                        source: .cameraCapture,
                        ownsTemporaryFile: true
                    )
                    await MainActor.run {
                        completion(.picked([attachment]))
                    }
                } catch {
                    await MainActor.run {
                        completion(.failed(error.localizedDescription))
                    }
                }
            }
        }
    }
}

/// 视频时长、尺寸与首帧封面提取工具（复用公共 `ShellMediaInspector` 服务，一次打开媒体同时获取信息与封面）
internal enum ShellVideoMetadataExtractor {
    struct Metadata: Sendable {
        let durationSeconds: TimeInterval?
        let pixelSize: CGSize?
        let thumbnailURL: URL?
    }

    static func extract(
        from url: URL,
        fileStore: ShellMediaFileStore,
        inspector: ShellMediaInspector = .shared
    ) async -> Metadata {
        let request = ShellVideoFrameRequest(
            mediaURL: url,
            strategy: .atTime(seconds: 0.1),
            timeout: 10.0
        )
        if let frame = try? await inspector.extractFrame(request, includeMediaInfo: true) {
            let thumbURL = try? fileStore.writeTemporaryData(frame.imageData, fileExtension: "jpg")
            return Metadata(
                durationSeconds: frame.mediaInfo?.durationSeconds,
                pixelSize: frame.mediaInfo?.pixelSize ?? frame.pixelSize,
                thumbnailURL: thumbURL
            )
        }
        if let info = try? await inspector.probe(url: url, timeout: 10.0) {
            return Metadata(
                durationSeconds: info.durationSeconds,
                pixelSize: info.pixelSize,
                thumbnailURL: nil
            )
        }
        return Metadata(durationSeconds: nil, pixelSize: nil, thumbnailURL: nil)
    }
}
