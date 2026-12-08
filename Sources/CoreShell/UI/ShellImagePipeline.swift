import Foundation
import ImageIO
import UIKit

/// 高性能图片加载管线：
/// - 尺寸化内存缓存键（URL + 像素桶，避免小图/大图互相覆盖与失真）
/// - 同 URL + 同尺寸并发请求单飞合并（In-flight Coalescing）
/// - 真正后台线程 ImageIO 降采样解码（Task.detached，不阻塞主线程）
/// - 内存字节预算（NSCache totalCostLimit）+ 磁盘缓存（ShellDiskCache）+ 批量预取（prefetch）
public actor ShellImagePipeline {
    public static let shared = ShellImagePipeline()

    private let memoryCache = NSCache<NSString, UIImage>()
    private let diskCache: ShellDiskCache
    private let session: URLSession
    private var inFlightLoads: [String: Task<UIImage?, Never>] = [:]
    private let defaultDiskTTL: TimeInterval

    public init(
        diskCache: ShellDiskCache = Shell.cache,
        session: URLSession = .shared,
        memoryCostLimitBytes: Int = 32 * 1024 * 1024,
        defaultDiskTTL: TimeInterval = 7 * 24 * 3600
    ) {
        self.diskCache = diskCache
        self.session = session
        self.defaultDiskTTL = defaultDiskTTL
        self.memoryCache.totalCostLimit = max(1 * 1024 * 1024, memoryCostLimitBytes)
    }

    /// 使用实际解码的像素上限，避免复用分辨率不足的图片。
    public static func memoryCacheKey(for url: URL, maxPixelSize: CGFloat) -> String {
        let bucket = normalizedSize(maxPixelSize)
        return "\(url.absoluteString)#px\(bucket)"
    }

    public static func memoryCacheKey(for url: URL, transform: ShellImageTransform) -> String {
        "\(url.absoluteString)#transform:\(transform.cacheSuffix)"
    }

    private static func normalizedSize(_ value: CGFloat) -> Int {
        value.isFinite ? Int(min(16384, max(16, value.rounded(.up)))) : 16
    }

    public func cachedImage(for url: URL, maxPixelSize: CGFloat) -> UIImage? {
        let key = Self.memoryCacheKey(for: url, maxPixelSize: maxPixelSize) as NSString
        return memoryCache.object(forKey: key)
    }

    public func cachedImage(for url: URL, transform: ShellImageTransform) -> UIImage? {
        let key = Self.memoryCacheKey(for: url, transform: transform) as NSString
        return memoryCache.object(forKey: key)
    }

    /// 加载并降采样图片（自动合并并发重复请求，解码全程在后台线程完成）
    public func loadImage(url: URL, maxPixelSize: CGFloat) async -> UIImage? {
        await load(url: url, key: Self.memoryCacheKey(for: url, maxPixelSize: maxPixelSize)) { data in
            await Self.downsampleInBackground(data: data, maxPixelSize: maxPixelSize)
        }
    }

    public func loadImage(url: URL, transform: ShellImageTransform) async -> UIImage? {
        await load(url: url, key: Self.memoryCacheKey(for: url, transform: transform)) { data in
            try? await ShellImageProcessor.image(from: data, transform: transform)
        }
    }

    /// 对内存图像二进制执行变换并支持可选缓存键单飞与内存缓存复用
    public func processImage(
        data: Data,
        cacheKey: String? = nil,
        transform: ShellImageTransform
    ) async throws -> UIImage {
        guard let cacheKey, !cacheKey.isEmpty else {
            return try await ShellImageProcessor.image(from: data, transform: transform)
        }
        let fullKey = "data:\(cacheKey)#transform:\(transform.cacheSuffix)"
        if let hit = memoryCache.object(forKey: fullKey as NSString) {
            return hit
        }
        if let existing = inFlightLoads[fullKey] {
            if let coalesced = await existing.value {
                return coalesced
            }
        }
        let task = Task<UIImage?, Never> {
            try? await ShellImageProcessor.image(from: data, transform: transform)
        }
        inFlightLoads[fullKey] = task
        let rendered = await task.value
        inFlightLoads.removeValue(forKey: fullKey)
        guard let rendered else {
            throw ShellImageProcessor.ProcessingError.invalidImage
        }
        memoryCache.setObject(rendered, forKey: fullKey as NSString, cost: Self.estimatedByteCost(of: rendered))
        return rendered
    }

    private func load(url: URL, key memKey: String, decode: @escaping @Sendable (Data) async -> UIImage?) async -> UIImage? {
        if let hit = memoryCache.object(forKey: memKey as NSString) {
            return hit
        }

        if let existing = inFlightLoads[memKey] {
            return await existing.value
        }

        let diskKey = "coreshell.img.\(url.absoluteString)"
        let disk = self.diskCache
        let urlSession = self.session
        let ttl = self.defaultDiskTTL

        let task = Task<UIImage?, Never> {
            // 1) 优先读磁盘原始数据并在后台线程降采样
            if let diskData = await disk.data(forKey: diskKey) {
                if let decoded = await decode(diskData) {
                    return decoded
                }
            }

            // 2) 回源下载并校验 HTTP 2xx
            guard let (data, response) = try? await urlSession.data(from: url) else {
                return nil
            }
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                return nil
            }
            guard let decoded = await decode(data) else {
                return nil
            }
            await disk.set(data, forKey: diskKey, ttl: ttl)
            return decoded
        }

        inFlightLoads[memKey] = task
        let image = await task.value
        inFlightLoads.removeValue(forKey: memKey)

        if let image {
            let cost = Self.estimatedByteCost(of: image)
            memoryCache.setObject(image, forKey: memKey as NSString, cost: cost)
        }
        return image
    }

    /// 批量预取图片至内存/磁盘缓存（常用于列表滚动前预热）
    public func prefetch(urls: [URL], maxPixelSize: CGFloat) {
        for url in urls {
            Task {
                _ = await self.loadImage(url: url, maxPixelSize: maxPixelSize)
            }
        }
    }

    public func prefetch(urls: [URL], transform: ShellImageTransform) {
        for url in urls {
            Task {
                _ = await self.loadImage(url: url, transform: transform)
            }
        }
    }

    public func clearMemoryCache() {
        memoryCache.removeAllObjects()
    }

    /// 在后台 detached 任务执行 ImageIO 降采样解码，确保绝不阻塞 MainActor
    public static func downsampleInBackground(data: Data, maxPixelSize: CGFloat) async -> UIImage? {
        await Task.detached(priority: .userInitiated) {
            let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
            guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
                return nil
            }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: normalizedSize(maxPixelSize)
            ]
            guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                return nil
            }
            return UIImage(cgImage: cgImage)
        }.value
    }

    private static func estimatedByteCost(of image: UIImage) -> Int {
        guard let cgImage = image.cgImage else {
            return Int(image.size.width * image.size.height * 4)
        }
        return cgImage.bytesPerRow * cgImage.height
    }
}
