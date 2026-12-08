import CoreGraphics
import Foundation

/// 媒体附件类型
public enum ShellMediaKind: String, Codable, Hashable, Sendable {
    case image
    case video
}

/// 媒体附件来源（相册 / 现场拍摄 / 本地文件 / 远程回显）
public enum ShellMediaSource: Equatable, Hashable, Codable, Sendable {
    case photoLibrary(assetIdentifier: String?)
    case cameraCapture
    case localFile
    case remote(URL)
}

/// 媒体预览元数据（缩略图、像素尺寸、视频时长）
public struct ShellMediaPreview: Equatable, Codable, Sendable {
    public let thumbnailURL: URL?
    public let pixelSize: CGSize?
    public let durationSeconds: TimeInterval?

    public init(
        thumbnailURL: URL? = nil,
        pixelSize: CGSize? = nil,
        durationSeconds: TimeInterval? = nil
    ) {
        self.thumbnailURL = thumbnailURL
        self.pixelSize = pixelSize
        self.durationSeconds = durationSeconds
    }

    /// 格式化视频时长（如 `01:25`）
    public var formattedDuration: String? {
        guard let durationSeconds, durationSeconds >= 0 else { return nil }
        let total = Int(durationSeconds.rounded())
        let minutes = total / 60
        let seconds = total % 60
        return String(format: "%02d:%02d", minutes, seconds)
    }
}

/// 统一媒体附件模型：相册选择、现场拍摄、服务端回显共用同一数据结构
public struct ShellMediaAttachment: Identifiable, Equatable, Codable, Sendable {
    public let id: String
    public let kind: ShellMediaKind
    public let source: ShellMediaSource
    /// 本地可用文件（拍摄或相册导出后非空；远程回显附件可为 `nil`）
    public let localFileURL: URL?
    public let preview: ShellMediaPreview
    /// 是否由选择器/拍摄器生成的临时文件（用于明确取消清理与草稿保留归属）
    public let ownsTemporaryFile: Bool

    public init(
        id: String = UUID().uuidString,
        kind: ShellMediaKind,
        source: ShellMediaSource,
        localFileURL: URL? = nil,
        preview: ShellMediaPreview = ShellMediaPreview(),
        ownsTemporaryFile: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.source = source
        self.localFileURL = localFileURL
        self.preview = preview
        self.ownsTemporaryFile = ownsTemporaryFile
    }

    public static func remoteImage(
        id: String,
        url: URL,
        thumbnailURL: URL? = nil,
        pixelSize: CGSize? = nil
    ) -> ShellMediaAttachment {
        ShellMediaAttachment(
            id: id,
            kind: .image,
            source: .remote(url),
            localFileURL: nil,
            preview: ShellMediaPreview(thumbnailURL: thumbnailURL ?? url, pixelSize: pixelSize),
            ownsTemporaryFile: false
        )
    }

    public static func remoteVideo(
        id: String,
        url: URL,
        thumbnailURL: URL? = nil,
        durationSeconds: TimeInterval? = nil,
        pixelSize: CGSize? = nil
    ) -> ShellMediaAttachment {
        ShellMediaAttachment(
            id: id,
            kind: .video,
            source: .remote(url),
            localFileURL: nil,
            preview: ShellMediaPreview(thumbnailURL: thumbnailURL, pixelSize: pixelSize, durationSeconds: durationSeconds),
            ownsTemporaryFile: false
        )
    }

    public static func localImage(
        id: String = UUID().uuidString,
        fileURL: URL,
        source: ShellMediaSource = .localFile,
        pixelSize: CGSize? = nil,
        ownsTemporaryFile: Bool = false
    ) -> ShellMediaAttachment {
        ShellMediaAttachment(
            id: id,
            kind: .image,
            source: source,
            localFileURL: fileURL,
            preview: ShellMediaPreview(thumbnailURL: fileURL, pixelSize: pixelSize),
            ownsTemporaryFile: ownsTemporaryFile
        )
    }

    public static func localVideo(
        id: String = UUID().uuidString,
        fileURL: URL,
        thumbnailURL: URL? = nil,
        durationSeconds: TimeInterval? = nil,
        pixelSize: CGSize? = nil,
        source: ShellMediaSource = .localFile,
        ownsTemporaryFile: Bool = false
    ) -> ShellMediaAttachment {
        ShellMediaAttachment(
            id: id,
            kind: .video,
            source: source,
            localFileURL: fileURL,
            preview: ShellMediaPreview(thumbnailURL: thumbnailURL, pixelSize: pixelSize, durationSeconds: durationSeconds),
            ownsTemporaryFile: ownsTemporaryFile
        )
    }
}

/// 媒体选择与拍摄的三条独立规则：总数限制、分类限制、录制/导入视频时长限制
public struct ShellMediaSelectionRules: Equatable, Sendable {
    public let maxTotalCount: Int
    public let maxImageCount: Int?
    public let maxVideoCount: Int?
    public let maxVideoDuration: TimeInterval?
    public let allowedKinds: Set<ShellMediaKind>

    public init(
        maxTotalCount: Int,
        maxImageCount: Int? = nil,
        maxVideoCount: Int? = nil,
        maxVideoDuration: TimeInterval? = nil,
        allowedKinds: Set<ShellMediaKind> = [.image, .video]
    ) {
        self.maxTotalCount = max(1, maxTotalCount)
        self.maxImageCount = maxImageCount.map { max(0, $0) }
        self.maxVideoCount = maxVideoCount.map { max(0, $0) }
        self.maxVideoDuration = maxVideoDuration.map { max(1, $0) }
        self.allowedKinds = allowedKinds
    }

    /// 预设 1：单图选择（如头像/单张凭证）
    public static let singleImage = ShellMediaSelectionRules(
        maxTotalCount: 1,
        maxImageCount: 1,
        maxVideoCount: 0,
        allowedKinds: [.image]
    )

    /// 预设 2：多图选择
    public static func multipleImages(maxCount: Int) -> ShellMediaSelectionRules {
        ShellMediaSelectionRules(
            maxTotalCount: max(1, maxCount),
            maxImageCount: max(1, maxCount),
            maxVideoCount: 0,
            allowedKinds: [.image]
        )
    }

    /// 预设 3：图视频混选（支持同时限制总数、图片数、视频数与视频时长上限）
    public static func mixed(
        maxTotal: Int,
        maxImages: Int? = nil,
        maxVideos: Int? = nil,
        maxVideoDuration: TimeInterval? = 180
    ) -> ShellMediaSelectionRules {
        var kinds: Set<ShellMediaKind> = []
        if maxImages ?? maxTotal > 0 { kinds.insert(.image) }
        if maxVideos ?? maxTotal > 0 { kinds.insert(.video) }
        return ShellMediaSelectionRules(
            maxTotalCount: max(1, maxTotal),
            maxImageCount: maxImages,
            maxVideoCount: maxVideos,
            maxVideoDuration: maxVideoDuration,
            allowedKinds: kinds
        )
    }
}

/// 附件被规则拒绝的具体原因
public enum ShellMediaRejectionReason: Equatable, Sendable {
    case kindNotAllowed(ShellMediaKind)
    case totalLimitReached(max: Int)
    case imageLimitReached(max: Int)
    case videoLimitReached(max: Int)
    case videoDurationExceeded(actual: TimeInterval, max: TimeInterval)
}

/// 附件合并校验结果
public struct ShellMediaMergeResult: Equatable, Sendable {
    public let attachments: [ShellMediaAttachment]
    public let added: [ShellMediaAttachment]
    public let rejected: [(attachment: ShellMediaAttachment, reason: ShellMediaRejectionReason)]

    public static func == (lhs: ShellMediaMergeResult, rhs: ShellMediaMergeResult) -> Bool {
        lhs.attachments == rhs.attachments
            && lhs.added == rhs.added
            && lhs.rejected.count == rhs.rejected.count
            && zip(lhs.rejected, rhs.rejected).allSatisfy { $0.attachment == $1.attachment && $0.reason == $1.reason }
    }
}

/// 剩余配额快照
public struct ShellMediaRemainingQuota: Equatable, Sendable {
    public let total: Int
    public let images: Int
    public let videos: Int

    public var canAddAny: Bool {
        total > 0 && (images > 0 || videos > 0)
    }
}

/// 纯函数配额与合并校验器（已有远程与本地附件均占配额，重复 ID 自动去重不重复计数）
public enum ShellMediaQuotaEvaluator {
    public static func remainingQuota(
        existing: [ShellMediaAttachment],
        rules: ShellMediaSelectionRules
    ) -> ShellMediaRemainingQuota {
        let totalUsed = existing.count
        let imageUsed = existing.filter { $0.kind == .image }.count
        let videoUsed = existing.filter { $0.kind == .video }.count

        let remainingTotal = max(0, rules.maxTotalCount - totalUsed)
        let remainingImages: Int
        if rules.allowedKinds.contains(.image) {
            let imageCap = rules.maxImageCount ?? rules.maxTotalCount
            remainingImages = min(remainingTotal, max(0, imageCap - imageUsed))
        } else {
            remainingImages = 0
        }

        let remainingVideos: Int
        if rules.allowedKinds.contains(.video) {
            let videoCap = rules.maxVideoCount ?? rules.maxTotalCount
            remainingVideos = min(remainingTotal, max(0, videoCap - videoUsed))
        } else {
            remainingVideos = 0
        }

        return ShellMediaRemainingQuota(
            total: remainingTotal,
            images: remainingImages,
            videos: remainingVideos
        )
    }

    public static func canAdd(
        kind: ShellMediaKind,
        existing: [ShellMediaAttachment],
        rules: ShellMediaSelectionRules
    ) -> Bool {
        let quota = remainingQuota(existing: existing, rules: rules)
        switch kind {
        case .image: return quota.images > 0
        case .video: return quota.videos > 0
        }
    }

    public static func merge(
        existing: [ShellMediaAttachment],
        incoming: [ShellMediaAttachment],
        rules: ShellMediaSelectionRules
    ) -> ShellMediaMergeResult {
        var merged = existing
        var existingIDs = Set(existing.map(\.id))
        var added: [ShellMediaAttachment] = []
        var rejected: [(attachment: ShellMediaAttachment, reason: ShellMediaRejectionReason)] = []

        for item in incoming {
            // 稳定 ID 去重：二次打开回显已选项不会重复占用配额
            if existingIDs.contains(item.id) {
                continue
            }

            if !rules.allowedKinds.contains(item.kind) {
                rejected.append((item, .kindNotAllowed(item.kind)))
                continue
            }

            if item.kind == .video,
               let maxDuration = rules.maxVideoDuration,
               let actual = item.preview.durationSeconds,
               actual > maxDuration {
                rejected.append((item, .videoDurationExceeded(actual: actual, max: maxDuration)))
                continue
            }

            if merged.count >= rules.maxTotalCount {
                rejected.append((item, .totalLimitReached(max: rules.maxTotalCount)))
                continue
            }

            switch item.kind {
            case .image:
                if let maxImages = rules.maxImageCount,
                   merged.filter({ $0.kind == .image }).count >= maxImages {
                    rejected.append((item, .imageLimitReached(max: maxImages)))
                    continue
                }
            case .video:
                if let maxVideos = rules.maxVideoCount,
                   merged.filter({ $0.kind == .video }).count >= maxVideos {
                    rejected.append((item, .videoLimitReached(max: maxVideos)))
                    continue
                }
            }

            merged.append(item)
            existingIDs.insert(item.id)
            added.append(item)
        }

        return ShellMediaMergeResult(attachments: merged, added: added, rejected: rejected)
    }
}

/// 媒体临时文件归属与生命周期管理器：
/// - 选择器/拍摄器产出的临时文件落盘于独立暂存目录；
/// - 取消或删除时自动清理暂存文件；
/// - 调用方可通过 `retainToDraft` 将已确认文件拷贝/接管到业务草稿目录。
public final class ShellMediaFileStore: Sendable {
    public static let shared = ShellMediaFileStore()

    public let stagingDirectoryURL: URL

    public init(stagingDirectoryURL: URL? = nil) {
        let base = stagingDirectoryURL
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("CoreShellMediaStaging", isDirectory: true)
        self.stagingDirectoryURL = base
    }

    public func ensureStagingDirectory() throws {
        try FileManager.default.createDirectory(at: stagingDirectoryURL, withIntermediateDirectories: true)
    }

    public func writeTemporaryData(_ data: Data, fileExtension: String) throws -> URL {
        try ensureStagingDirectory()
        let ext = fileExtension.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let url = stagingDirectoryURL.appendingPathComponent("\(UUID().uuidString).\(ext.isEmpty ? "dat" : ext)")
        try data.write(to: url, options: .atomic)
        return url
    }

    public func stageTemporaryCopy(from sourceURL: URL, preferredExtension: String? = nil) throws -> URL {
        try ensureStagingDirectory()
        let ext = preferredExtension ?? sourceURL.pathExtension
        let destination = stagingDirectoryURL.appendingPathComponent("\(UUID().uuidString).\(ext.isEmpty ? "dat" : ext)")
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.copyItem(at: sourceURL, to: destination)
        return destination
    }

    /// 清理取消操作或删除附件时由框架管理的临时文件（绝不删除远程或宿主自有文件）
    public func cleanupOwnedFiles(for attachments: [ShellMediaAttachment]) {
        for attachment in attachments where attachment.ownsTemporaryFile {
            if let fileURL = attachment.localFileURL {
                try? FileManager.default.removeItem(at: fileURL)
            }
            if let thumbURL = attachment.preview.thumbnailURL,
               thumbURL.isFileURL,
               thumbURL != attachment.localFileURL,
               thumbURL.standardizedFileURL.path.hasPrefix(stagingDirectoryURL.standardizedFileURL.path) {
                try? FileManager.default.removeItem(at: thumbURL)
            }
        }
    }

    /// 将已确认附件持久化接管到业务草稿目录（返回不再标记为临时文件的新附件副本）
    public func retainToDraft(
        _ attachment: ShellMediaAttachment,
        in draftDirectoryURL: URL
    ) throws -> ShellMediaAttachment {
        guard let sourceURL = attachment.localFileURL else {
            return attachment
        }
        try FileManager.default.createDirectory(at: draftDirectoryURL, withIntermediateDirectories: true)
        let ext = sourceURL.pathExtension
        let targetURL = draftDirectoryURL.appendingPathComponent("\(attachment.id).\(ext.isEmpty ? "dat" : ext)")
        if FileManager.default.fileExists(atPath: targetURL.path) {
            try FileManager.default.removeItem(at: targetURL)
        }
        try FileManager.default.copyItem(at: sourceURL, to: targetURL)

        var targetThumbURL = attachment.preview.thumbnailURL
        if let thumbURL = attachment.preview.thumbnailURL, thumbURL.isFileURL {
            if thumbURL == sourceURL {
                targetThumbURL = targetURL
            } else {
                let thumbExt = thumbURL.pathExtension.isEmpty ? "jpg" : thumbURL.pathExtension
                let copiedThumb = draftDirectoryURL.appendingPathComponent("\(attachment.id)_thumb.\(thumbExt)")
                if FileManager.default.fileExists(atPath: copiedThumb.path) {
                    try FileManager.default.removeItem(at: copiedThumb)
                }
                try FileManager.default.copyItem(at: thumbURL, to: copiedThumb)
                targetThumbURL = copiedThumb
            }
        }

        return ShellMediaAttachment(
            id: attachment.id,
            kind: attachment.kind,
            source: attachment.source,
            localFileURL: targetURL,
            preview: ShellMediaPreview(
                thumbnailURL: targetThumbURL,
                pixelSize: attachment.preview.pixelSize,
                durationSeconds: attachment.preview.durationSeconds
            ),
            ownsTemporaryFile: false
        )
    }
}
