import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 视频取帧与媒体探测错误（无 UI 依赖，可直接用于后台任务诊断）
public enum ShellMediaInspectionError: Error, Equatable, Sendable {
    case cancelled
    case timeout(seconds: TimeInterval)
    case noVideoTrack
    case openFailed(String)
    case decodeFailed(String)
}

/// 视频取帧时间点策略
public enum ShellFrameExtractionStrategy: Equatable, Hashable, Sendable {
    /// 点播或本地视频指定时间点（秒）
    case atTime(seconds: TimeInterval)
    /// 直播或首帧快速解码首个可解码帧
    case firstDecodableFrame
}

/// 视频取帧请求（零 UI 依赖）
public struct ShellVideoFrameRequest: Equatable, Hashable, Sendable {
    public let mediaURL: URL
    public let strategy: ShellFrameExtractionStrategy
    public let targetSize: CGSize?
    public let timeout: TimeInterval
    /// 点播资源版本标识（用于区分同名 URL 内容变更后的缓存键）
    public let resourceVersion: String?
    public let isLiveStream: Bool

    public init(
        mediaURL: URL,
        strategy: ShellFrameExtractionStrategy = .firstDecodableFrame,
        targetSize: CGSize? = nil,
        timeout: TimeInterval = 15.0,
        resourceVersion: String? = nil,
        isLiveStream: Bool = false
    ) {
        self.mediaURL = mediaURL
        self.strategy = strategy
        self.targetSize = targetSize
        self.timeout = max(0.05, timeout)
        self.resourceVersion = resourceVersion
        self.isLiveStream = isLiveStream
    }

    public static func == (lhs: ShellVideoFrameRequest, rhs: ShellVideoFrameRequest) -> Bool {
        lhs.mediaURL == rhs.mediaURL
            && lhs.strategy == rhs.strategy
            && lhs.targetSize == rhs.targetSize
            && lhs.timeout == rhs.timeout
            && lhs.resourceVersion == rhs.resourceVersion
            && lhs.isLiveStream == rhs.isLiveStream
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(mediaURL)
        hasher.combine(strategy)
        hasher.combine(targetSize?.width)
        hasher.combine(targetSize?.height)
        hasher.combine(timeout)
        hasher.combine(resourceVersion)
        hasher.combine(isLiveStream)
    }
}

/// 媒体探测元数据（直播时长、未知码率、纯音频尺寸等均以 `nil` 表示）
public struct ShellMediaInfo: Equatable, Codable, Sendable {
    public let pixelSize: CGSize?
    public let durationSeconds: TimeInterval?
    public let frameRate: Double?
    public let bitrate: Int64?
    public let hasVideoTrack: Bool
    public let hasAudioTrack: Bool
    public let probeDuration: TimeInterval

    public init(
        pixelSize: CGSize? = nil,
        durationSeconds: TimeInterval? = nil,
        frameRate: Double? = nil,
        bitrate: Int64? = nil,
        hasVideoTrack: Bool = false,
        hasAudioTrack: Bool = false,
        probeDuration: TimeInterval = 0
    ) {
        self.pixelSize = pixelSize
        self.durationSeconds = durationSeconds
        self.frameRate = frameRate
        self.bitrate = bitrate
        self.hasVideoTrack = hasVideoTrack
        self.hasAudioTrack = hasAudioTrack
        self.probeDuration = probeDuration
    }
}

/// 视频取帧结果（纯数据，不依赖 UIImage/UIView；附带排队耗时与实际取帧耗时）
public struct ShellVideoFrameResult: Equatable, Sendable {
    /// JPEG 编码的封面图像字节
    public let imageData: Data
    public let pixelSize: CGSize
    public let queueWaitDuration: TimeInterval
    public let extractionDuration: TimeInterval
    public let mediaInfo: ShellMediaInfo?

    public init(
        imageData: Data,
        pixelSize: CGSize,
        queueWaitDuration: TimeInterval = 0,
        extractionDuration: TimeInterval = 0,
        mediaInfo: ShellMediaInfo? = nil
    ) {
        self.imageData = imageData
        self.pixelSize = pixelSize
        self.queueWaitDuration = max(0, queueWaitDuration)
        self.extractionDuration = max(0, extractionDuration)
        self.mediaInfo = mediaInfo
    }

    public func withQueueWaitDuration(_ wait: TimeInterval) -> ShellVideoFrameResult {
        ShellVideoFrameResult(
            imageData: imageData,
            pixelSize: pixelSize,
            queueWaitDuration: max(0, wait),
            extractionDuration: extractionDuration,
            mediaInfo: mediaInfo
        )
    }
}

/// 可插拔的视频取帧与媒体探测后端协议（默认使用系统 AVFoundation，也可接入外部直播/FFmpeg 解码器）
public protocol ShellMediaInspectionBackend: Sendable {
    func probe(url: URL, timeout: TimeInterval) async throws -> ShellMediaInfo
    func extractFrame(request: ShellVideoFrameRequest, includeMediaInfo: Bool) async throws -> ShellVideoFrameResult
}

/// 公共媒体探测与视频取帧服务（后台任务可直接调用，不依赖 UIView/UIViewController）
public final class ShellMediaInspector: Sendable {
    public static let shared = ShellMediaInspector()

    public let backend: any ShellMediaInspectionBackend

    public init(backend: any ShellMediaInspectionBackend = AVFoundationMediaInspectionBackend()) {
        self.backend = backend
    }

    public func probe(url: URL, timeout: TimeInterval = 15.0) async throws -> ShellMediaInfo {
        try await backend.probe(url: url, timeout: max(0.05, timeout))
    }

    public func extractFrame(
        _ request: ShellVideoFrameRequest,
        includeMediaInfo: Bool = false
    ) async throws -> ShellVideoFrameResult {
        try await backend.extractFrame(request: request, includeMediaInfo: includeMediaInfo)
    }
}

/// 默认系统后端：基于 AVFoundation + ImageIO 实现本地视频与点播的探测与取帧（零 UIKit 视图依赖）
public struct AVFoundationMediaInspectionBackend: ShellMediaInspectionBackend {
    public init() {}

    public func probe(url: URL, timeout: TimeInterval) async throws -> ShellMediaInfo {
        let start = Date()
        return try await runWithTimeout(seconds: timeout) {
            try Task.checkCancellation()
            let asset = AVURLAsset(url: url)
            return try await Self.inspectAsset(asset, startTime: start)
        }
    }

    public func extractFrame(
        request: ShellVideoFrameRequest,
        includeMediaInfo: Bool
    ) async throws -> ShellVideoFrameResult {
        let start = Date()
        return try await runWithTimeout(seconds: request.timeout) {
            try Task.checkCancellation()
            let asset = AVURLAsset(url: request.mediaURL)

            // 一次打开媒体同时复用探测信息，避免重复解析容器
            let info = try await Self.inspectAsset(asset, startTime: start)
            guard info.hasVideoTrack else {
                throw ShellMediaInspectionError.noVideoTrack
            }

            try Task.checkCancellation()
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.requestedTimeToleranceBefore = .positiveInfinity
            generator.requestedTimeToleranceAfter = .positiveInfinity
            if let targetSize = request.targetSize, targetSize.width > 0, targetSize.height > 0 {
                generator.maximumSize = targetSize
            }

            let targetTime: CMTime
            switch request.strategy {
            case .firstDecodableFrame:
                targetTime = .zero
            case let .atTime(seconds):
                let clamped = max(0, seconds)
                targetTime = CMTime(seconds: clamped, preferredTimescale: 600)
            }

            let box = UncheckedImageGeneratorBox(generator)
            let cgImage: CGImage = try await withTaskCancellationHandler {
                try await Task.detached(priority: .userInitiated) {
                    try Task.checkCancellation()
                    do {
                        return try box.generator.copyCGImage(at: targetTime, actualTime: nil)
                    } catch {
                        if Task.isCancelled {
                            throw ShellMediaInspectionError.cancelled
                        }
                        throw ShellMediaInspectionError.decodeFailed(error.localizedDescription)
                    }
                }.value
            } onCancel: {
                box.generator.cancelAllCGImageGeneration()
            }

            guard let jpegData = Self.encodeJPEG(cgImage, quality: 0.85) else {
                throw ShellMediaInspectionError.decodeFailed("Failed to encode extracted CGImage to JPEG")
            }

            let elapsed = max(0, Date().timeIntervalSince(start))
            return ShellVideoFrameResult(
                imageData: jpegData,
                pixelSize: CGSize(width: cgImage.width, height: cgImage.height),
                queueWaitDuration: 0,
                extractionDuration: elapsed,
                mediaInfo: includeMediaInfo ? info : nil
            )
        }
    }

    private static func inspectAsset(_ asset: AVURLAsset, startTime: Date) async throws -> ShellMediaInfo {
        if asset.url.isFileURL && !FileManager.default.fileExists(atPath: asset.url.path) {
            throw ShellMediaInspectionError.openFailed("File not found at \(asset.url.path)")
        }

        let tracks: [AVAssetTrack]
        let rawDuration: CMTime
        do {
            tracks = try await asset.load(.tracks)
            rawDuration = try await asset.load(.duration)
        } catch is CancellationError {
            throw ShellMediaInspectionError.cancelled
        } catch {
            throw ShellMediaInspectionError.openFailed(error.localizedDescription)
        }

        let videoTracks = tracks.filter { $0.mediaType == .video }
        let audioTracks = tracks.filter { $0.mediaType == .audio }
        if videoTracks.isEmpty && audioTracks.isEmpty {
            throw ShellMediaInspectionError.openFailed("No readable audio or video tracks found")
        }

        let durationSeconds: TimeInterval?
        if rawDuration.isIndefinite || !rawDuration.seconds.isFinite || rawDuration.seconds < 0 {
            durationSeconds = nil
        } else {
            durationSeconds = rawDuration.seconds
        }

        var pixelSize: CGSize?
        var frameRate: Double?
        var totalBitrate: Double = 0

        if let videoTrack = videoTracks.first {
            if let naturalSize = try? await videoTrack.load(.naturalSize),
               let transform = try? await videoTrack.load(.preferredTransform) {
                let transformed = naturalSize.applying(transform)
                let w = abs(transformed.width)
                let h = abs(transformed.height)
                if w > 0 && h > 0 {
                    pixelSize = CGSize(width: w, height: h)
                }
            }
            if let fps = try? await videoTrack.load(.nominalFrameRate), fps > 0 {
                frameRate = Double(fps)
            }
            if let rate = try? await videoTrack.load(.estimatedDataRate), rate > 0 {
                totalBitrate += Double(rate)
            }
        }
        for audioTrack in audioTracks {
            if let rate = try? await audioTrack.load(.estimatedDataRate), rate > 0 {
                totalBitrate += Double(rate)
            }
        }

        let bitrate: Int64? = totalBitrate > 0 ? Int64(totalBitrate.rounded()) : nil
        let elapsed = max(0, Date().timeIntervalSince(startTime))
        return ShellMediaInfo(
            pixelSize: pixelSize,
            durationSeconds: durationSeconds,
            frameRate: frameRate,
            bitrate: bitrate,
            hasVideoTrack: !videoTracks.isEmpty,
            hasAudioTrack: !audioTracks.isEmpty,
            probeDuration: elapsed
        )
    }

    private static func encodeJPEG(_ cgImage: CGImage, quality: CGFloat) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data as CFMutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImage(destination, cgImage, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            return nil
        }
        return data as Data
    }

    private func runWithTimeout<T: Sendable>(
        seconds: TimeInterval,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try await operation()
            }
            group.addTask {
                let ns = UInt64(max(0.05, seconds) * 1_000_000_000)
                try await Task.sleep(nanoseconds: ns)
                throw ShellMediaInspectionError.timeout(seconds: seconds)
            }
            do {
                guard let first = try await group.next() else {
                    throw ShellMediaInspectionError.cancelled
                }
                group.cancelAll()
                return first
            } catch is CancellationError {
                group.cancelAll()
                throw ShellMediaInspectionError.cancelled
            } catch {
                group.cancelAll()
                throw error
            }
        }
    }
}

private final class UncheckedImageGeneratorBox: @unchecked Sendable {
    let generator: AVAssetImageGenerator
    init(_ generator: AVAssetImageGenerator) {
        self.generator = generator
    }
}
