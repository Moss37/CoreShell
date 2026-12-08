import AVFoundation
@testable import CoreShell
import CoreShellTesting
import CoreVideo
import Foundation
import XCTest

private actor ControlledInspectionBackend: ShellMediaInspectionBackend {
    private var startCounts: [String: Int] = [:]
    private var cancelledKeys: Set<String> = []
    private var pending: [String: CheckedContinuation<Result<ShellVideoFrameResult, Error>, Never>] = [:]
    private var startWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]

    func probe(url: URL, timeout: TimeInterval) async throws -> ShellMediaInfo {
        ShellMediaInfo(pixelSize: CGSize(width: 1280, height: 720), hasVideoTrack: true)
    }

    func extractFrame(
        request: ShellVideoFrameRequest,
        includeMediaInfo: Bool
    ) async throws -> ShellVideoFrameResult {
        let key = request.mediaURL.lastPathComponent
        startCounts[key, default: 0] += 1
        if let waiters = startWaiters.removeValue(forKey: key) {
            for w in waiters { w.resume() }
        }

        let result: Result<ShellVideoFrameResult, Error> = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                pending[key] = continuation
            }
        } onCancel: {
            Task { await self.markCancelled(key: key) }
        }
        return try result.get()
    }

    private func markCancelled(key: String) {
        cancelledKeys.insert(key)
        if let cont = pending.removeValue(forKey: key) {
            cont.resume(returning: .failure(ShellMediaInspectionError.cancelled))
        }
    }

    func waitUntilStarted(key: String) async {
        if (startCounts[key] ?? 0) > 0 { return }
        await withCheckedContinuation { continuation in
            startWaiters[key, default: []].append(continuation)
        }
    }

    func resolve(key: String, result: Result<ShellVideoFrameResult, Error>) {
        guard let cont = pending.removeValue(forKey: key) else {
            XCTFail("No pending extraction for key \(key)")
            return
        }
        cont.resume(returning: result)
    }

    func startCount(for key: String) -> Int {
        startCounts[key] ?? 0
    }

    func wasCancelled(key: String) -> Bool {
        cancelledKeys.contains(key)
    }
}

final class ShellMediaInspectionAndM3UTests: XCTestCase {

    // MARK: - 1. 本地真实视频取帧与媒体探测

    func testLocalVideoExtractsFrameAndProbesMetadata() async throws {
        let sandbox = TemporaryStorageSandbox(prefix: "LocalVideoInspect")
        let videoURL = sandbox.rootURL.appendingPathComponent("sample.mp4")
        try await Self.generateTestMP4(at: videoURL, width: 160, height: 120, frameCount: 15, fps: 15)

        let inspector = ShellMediaInspector.shared

        // 独立探测
        let info = try await inspector.probe(url: videoURL)
        XCTAssertTrue(info.hasVideoTrack)
        XCTAssertEqual(info.pixelSize, CGSize(width: 160, height: 120))
        XCTAssertNotNil(info.durationSeconds)
        XCTAssertGreaterThan(info.durationSeconds ?? 0, 0.5)

        // 一次打开同时取帧并复用媒体信息
        let request = ShellVideoFrameRequest(
            mediaURL: videoURL,
            strategy: .atTime(seconds: 0.2),
            targetSize: CGSize(width: 80, height: 60)
        )
        let frame = try await inspector.extractFrame(request, includeMediaInfo: true)
        XCTAssertFalse(frame.imageData.isEmpty)
        XCTAssertLessThanOrEqual(frame.pixelSize.width, 80)
        XCTAssertLessThanOrEqual(frame.pixelSize.height, 60)
        XCTAssertEqual(frame.mediaInfo?.pixelSize, CGSize(width: 160, height: 120))
        XCTAssertGreaterThanOrEqual(frame.extractionDuration, 0)
    }

    // MARK: - 2. 纯音频取帧返回“无视频轨”

    func testAudioOnlyFileExtractionThrowsNoVideoTrackAndProbesAudio() async throws {
        let sandbox = TemporaryStorageSandbox(prefix: "AudioOnlyInspect")
        let wavURL = sandbox.rootURL.appendingPathComponent("audio_only.wav")
        try Self.generateTestWAV(at: wavURL, durationSeconds: 0.5)

        let inspector = ShellMediaInspector.shared

        let info = try await inspector.probe(url: wavURL)
        XCTAssertFalse(info.hasVideoTrack)
        XCTAssertTrue(info.hasAudioTrack)
        XCTAssertNil(info.pixelSize)
        XCTAssertNotNil(info.durationSeconds)

        do {
            _ = try await inspector.extractFrame(ShellVideoFrameRequest(mediaURL: wavURL))
            XCTFail("Expected .noVideoTrack for audio-only file")
        } catch let error as ShellMediaInspectionError {
            XCTAssertEqual(error, .noVideoTrack)
        }
    }

    // MARK: - 3. 预览调度器：取消慢源释放槽位、相同请求合并与双计时/分层缓存

    func testPreviewSchedulerCancellingSlowRequestReleasesSlotCoalescesDuplicatesAndCachesByPolicy() async throws {
        let sandbox = TemporaryStorageSandbox(prefix: "PreviewScheduler")
        let clock = TestClock(initialDate: Date(timeIntervalSince1970: 1_700_000_000))
        let cache = ShellDiskCache(
            directoryName: "PreviewCache",
            maxBytes: 1024 * 1024,
            maxMemoryBytes: 1024 * 1024,
            baseDirectory: sandbox.rootURL,
            clock: clock
        )
        let backend = ControlledInspectionBackend()
        let scheduler = ShellPreviewScheduler(
            maxConcurrentTasks: 1,
            backend: backend,
            cache: cache,
            vodCacheTTL: 3600,
            liveCacheTTL: 10,
            clock: clock
        )

        // 3A) maxConcurrentTasks = 1：慢源 A 占槽，B 排队；取消 A 后立即释放槽位让 B 执行，并统计排队耗时
        let reqA = ShellVideoFrameRequest(mediaURL: URL(string: "https://stream.example.com/slowA.m3u8")!, isLiveStream: true)
        let reqB = ShellVideoFrameRequest(mediaURL: URL(string: "https://stream.example.com/fastB.mp4")!, resourceVersion: "v1")

        let taskA = await scheduler.submit(reqA)
        await backend.waitUntilStarted(key: "slowA.m3u8")

        let taskB = await scheduler.submit(reqB)
        // 等待 B 入队
        for _ in 0..<20 {
            let m = await scheduler.metrics()
            if m.queued == 1 { break }
            await Task.yield()
        }

        // 推进时钟 2 秒后取消慢源 A
        clock.advance(by: 2.0)
        taskA.cancel()

        do {
            _ = try await taskA.value
            XCTFail("Expected slowA to be cancelled")
        } catch let error as ShellMediaInspectionError {
            XCTAssertEqual(error, .cancelled)
        }

        // B 必须立刻拿到释放出来的执行名额并启动
        await backend.waitUntilStarted(key: "fastB.mp4")
        let wasACancelled = await backend.wasCancelled(key: "slowA.m3u8")
        XCTAssertTrue(wasACancelled)

        await backend.resolve(
            key: "fastB.mp4",
            result: .success(ShellVideoFrameResult(imageData: Data("frame-B".utf8), pixelSize: CGSize(width: 320, height: 180), extractionDuration: 0.35))
        )
        let resultB = try await taskB.value
        XCTAssertEqual(resultB.imageData, Data("frame-B".utf8))
        XCTAssertGreaterThanOrEqual(resultB.queueWaitDuration, 2.0)
        XCTAssertEqual(resultB.extractionDuration, 0.35, accuracy: 0.001)

        // 3B) 相同请求合并：两个调用方请求同一个 URL，只触发 1 次底层调用；单方取消不中断另一方
        let reqC = ShellVideoFrameRequest(mediaURL: URL(string: "https://stream.example.com/liveC.m3u8")!, isLiveStream: true)
        let taskC1 = await scheduler.submit(reqC)
        let taskC2 = await scheduler.submit(reqC)
        await backend.waitUntilStarted(key: "liveC.m3u8")
        let cCount = await backend.startCount(for: "liveC.m3u8")
        XCTAssertEqual(cCount, 1)

        // 仅取消 C1，底层不被取消，C2 仍可完成
        taskC1.cancel()
        do {
            _ = try await taskC1.value
            XCTFail("Expected C1 cancelled")
        } catch let error as ShellMediaInspectionError {
            XCTAssertEqual(error, .cancelled)
        }
        let cCancelled = await backend.wasCancelled(key: "liveC.m3u8")
        XCTAssertFalse(cCancelled)

        await backend.resolve(
            key: "liveC.m3u8",
            result: .success(ShellVideoFrameResult(imageData: Data("frame-C".utf8), pixelSize: CGSize(width: 640, height: 360), extractionDuration: 0.2))
        )
        let resultC2 = try await taskC2.value
        XCTAssertEqual(resultC2.imageData, Data("frame-C".utf8))

        // 3C) 缓存键策略：直播 10s 内命中缓存不重拉，超过 10s 后重新请求；点播不同 resourceVersion 独立缓存键
        let cachedC = await scheduler.submit(reqC)
        let cachedCResult = try await cachedC.value
        XCTAssertEqual(cachedCResult.imageData, Data("frame-C".utf8))
        let countAfterCacheHit = await backend.startCount(for: "liveC.m3u8")
        XCTAssertEqual(countAfterCacheHit, 1)

        let keyV1 = ShellPreviewScheduler.cacheKey(for: ShellVideoFrameRequest(mediaURL: reqB.mediaURL, strategy: .atTime(seconds: 1), targetSize: CGSize(width: 160, height: 90), resourceVersion: "v1"))
        let keyV2 = ShellPreviewScheduler.cacheKey(for: ShellVideoFrameRequest(mediaURL: reqB.mediaURL, strategy: .atTime(seconds: 1), targetSize: CGSize(width: 160, height: 90), resourceVersion: "v2"))
        XCTAssertNotEqual(keyV1, keyV2)
    }

    // MARK: - 4. M3U 频道目录纯解析器

    func testM3UParserParsesChannelsDistinguishesEmptyHTMLAndHLSMediaPlaylist() throws {
        // 4A) 标准清单 + 相对路径结合 baseURL + 保持原顺序
        let sample = """
        #EXTM3U
        #EXTINF:-1 tvg-id="hb1" tvg-logo="logos/hb.png" group-title="湖北",湖北卫视
        streams/hb.m3u8
        #EXTINF:-1 group-title="央视",CCTV-1
        http://example.com/cctv1.m3u8
        """
        let baseURL = URL(string: "https://iptv.example.com/playlist/main.m3u")!
        let channels = try ShellM3UParser.parse(sample, baseURL: baseURL)

        XCTAssertEqual(channels.count, 2)
        XCTAssertEqual(channels[0].name, "湖北卫视")
        XCTAssertEqual(channels[0].group, "湖北")
        XCTAssertEqual(channels[0].tvgID, "hb1")
        XCTAssertEqual(channels[0].logoURL?.absoluteString, "https://iptv.example.com/playlist/logos/hb.png")
        XCTAssertEqual(channels[0].mediaURL.absoluteString, "https://iptv.example.com/playlist/streams/hb.m3u8")
        XCTAssertEqual(channels[1].name, "CCTV-1")
        XCTAssertEqual(channels[1].group, "央视")
        XCTAssertEqual(channels[1].mediaURL.absoluteString, "http://example.com/cctv1.m3u8")

        // 4B) 合法空目录返回空数组（成功结果）
        XCTAssertEqual(try ShellM3UParser.parse(""), [])
        XCTAssertEqual(try ShellM3UParser.parse("#EXTM3U\n# 仅头部与注释\n"), [])

        // 4C) 服务器返回 HTML 错误页 -> 抛出 .htmlResponseDetected
        let html = "<!DOCTYPE html><html><body><h1>404 Not Found</h1></body></html>"
        XCTAssertThrowsError(try ShellM3UParser.parse(html)) { error in
            XCTAssertEqual(error as? ShellM3UParseError, .htmlResponseDetected)
        }

        // 4D) HLS 媒体分片清单 -> 抛出 .hlsMediaPlaylistNotDirectory，避免把分片当频道
        let hlsSegments = """
        #EXTM3U
        #EXT-X-VERSION:3
        #EXT-X-TARGETDURATION:6
        #EXT-X-MEDIA-SEQUENCE:100
        #EXTINF:6.000,
        seg100.ts
        #EXTINF:6.000,
        seg101.ts
        #EXT-X-ENDLIST
        """
        XCTAssertThrowsError(try ShellM3UParser.parse(hlsSegments, baseURL: baseURL)) { error in
            XCTAssertEqual(error as? ShellM3UParseError, .hlsMediaPlaylistNotDirectory)
        }
    }

    // MARK: - 测试媒体文件生成器（零外部静态文件依赖）

    private static func generateTestMP4(
        at url: URL,
        width: Int,
        height: Int,
        frameCount: Int,
        fps: Int32
    ) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height
            ]
        )
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)

        for frameIndex in 0..<frameCount {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 5_000_000)
            }
            var pixelBuffer: CVPixelBuffer?
            CVPixelBufferCreate(
                kCFAllocatorDefault,
                width,
                height,
                kCVPixelFormatType_32BGRA,
                nil,
                &pixelBuffer
            )
            if let buffer = pixelBuffer {
                CVPixelBufferLockBaseAddress(buffer, [])
                if let base = CVPixelBufferGetBaseAddress(buffer) {
                    memset(base, Int32((frameIndex * 16) % 255), CVPixelBufferGetDataSize(buffer))
                }
                CVPixelBufferUnlockBaseAddress(buffer, [])
                adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frameIndex), timescale: fps))
            }
        }
        input.markAsFinished()
        await writer.finishWriting()
        if let error = writer.error {
            throw error
        }
    }

    private static func generateTestWAV(at url: URL, durationSeconds: Double) throws {
        let sampleRate: UInt32 = 16_000
        let channels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let numSamples = UInt32(Double(sampleRate) * durationSeconds)
        let dataSize = numSamples * UInt32(channels) * UInt32(bitsPerSample / 8)
        let byteRate = sampleRate * UInt32(channels) * UInt32(bitsPerSample / 8)
        let blockAlign = channels * (bitsPerSample / 8)
        let chunkSize = 36 + dataSize

        var wav = Data()
        wav.append("RIFF".data(using: .ascii)!)
        wav.append(withUnsafeBytes(of: chunkSize.littleEndian) { Data($0) })
        wav.append("WAVE".data(using: .ascii)!)
        wav.append("fmt ".data(using: .ascii)!)
        wav.append(withUnsafeBytes(of: UInt32(16).littleEndian) { Data($0) })
        wav.append(withUnsafeBytes(of: UInt16(1).littleEndian) { Data($0) })
        wav.append(withUnsafeBytes(of: channels.littleEndian) { Data($0) })
        wav.append(withUnsafeBytes(of: sampleRate.littleEndian) { Data($0) })
        wav.append(withUnsafeBytes(of: byteRate.littleEndian) { Data($0) })
        wav.append(withUnsafeBytes(of: blockAlign.littleEndian) { Data($0) })
        wav.append(withUnsafeBytes(of: bitsPerSample.littleEndian) { Data($0) })
        wav.append("data".data(using: .ascii)!)
        wav.append(withUnsafeBytes(of: dataSize.littleEndian) { Data($0) })
        wav.append(Data(repeating: 0, count: Int(dataSize)))
        try wav.write(to: url, options: .atomic)
    }
}
