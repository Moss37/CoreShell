import CoreGraphics
import CoreImage
import CoreText
import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

// MARK: - Value-Type Color & Geometry Primitives

/// 纯值类型 RGBA 颜色（`Hashable & Sendable`，保证跨线程安全与确定性缓存键生成）
public struct ShellRGBAColor: Hashable, Codable, Sendable {
    public let red: UInt8
    public let green: UInt8
    public let blue: UInt8
    public let alpha: UInt8

    public static let white = ShellRGBAColor(red: 255, green: 255, blue: 255, alpha: 255)
    public static let black = ShellRGBAColor(red: 0, green: 0, blue: 0, alpha: 255)
    public static let clear = ShellRGBAColor(red: 0, green: 0, blue: 0, alpha: 0)

    public init(red: UInt8, green: UInt8, blue: UInt8, alpha: UInt8 = 255) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    public init(uiColor: UIColor) {
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        if uiColor.getRed(&r, green: &g, blue: &b, alpha: &a) {
            self.red = UInt8((min(1, max(0, r)) * 255).rounded())
            self.green = UInt8((min(1, max(0, g)) * 255).rounded())
            self.blue = UInt8((min(1, max(0, b)) * 255).rounded())
            self.alpha = UInt8((min(1, max(0, a)) * 255).rounded())
        } else {
            self.red = 0
            self.green = 0
            self.blue = 0
            self.alpha = 255
        }
    }

    public var uiColor: UIColor {
        UIColor(
            red: CGFloat(red) / 255.0,
            green: CGFloat(green) / 255.0,
            blue: CGFloat(blue) / 255.0,
            alpha: CGFloat(alpha) / 255.0
        )
    }

    public var cgColor: CGColor {
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let components: [CGFloat] = [
            CGFloat(red) / 255.0,
            CGFloat(green) / 255.0,
            CGFloat(blue) / 255.0,
            CGFloat(alpha) / 255.0
        ]
        return CGColor(colorSpace: space, components: components) ?? UIColor.black.cgColor
    }

    public var hexKey: String {
        String(format: "%02X%02X%02X%02X", red, green, blue, alpha)
    }
}

/// 归一化裁剪矩形（取值范围 `0.0 ... 1.0`，坐标系原点位于方向回正后图像的左上角）
public struct ShellNormalizedCropRect: Hashable, Codable, Sendable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init?(x: Double, y: Double, width: Double, height: Double) {
        guard x.isFinite, y.isFinite, width.isFinite, height.isFinite,
              x >= 0, y >= 0, width > 0, height > 0,
              x + width <= 1.000_001, y + height <= 1.000_001 else {
            return nil
        }
        self.x = min(1.0, max(0.0, x))
        self.y = min(1.0, max(0.0, y))
        self.width = min(1.0 - self.x, width)
        self.height = min(1.0 - self.y, height)
    }

    var cacheToken: String {
        String(format: "%.4f,%.4f,%.4f,%.4f", x, y, width, height)
    }
}

/// 顺时针正交旋转角度
public enum ShellImageRotation: Int, Hashable, Codable, Sendable {
    case none = 0
    case clockwise90 = 90
    case clockwise180 = 180
    case clockwise270 = 270
}

/// 亮度、对比度与饱和度调节参数
public struct ShellColorAdjustment: Hashable, Codable, Sendable {
    /// 亮度偏移（`-1.0 ... 1.0`，默认 `0`）
    public let brightness: Double
    /// 对比度倍率（`0.0 ... 4.0`，默认 `1`）
    public let contrast: Double
    /// 饱和度倍率（`0.0 ... 2.0`，默认 `1`）
    public let saturation: Double

    public init(
        brightness: Double = 0.0,
        contrast: Double = 1.0,
        saturation: Double = 1.0
    ) {
        self.brightness = brightness.isFinite ? min(1.0, max(-1.0, brightness)) : 0.0
        self.contrast = contrast.isFinite ? min(4.0, max(0.0, contrast)) : 1.0
        self.saturation = saturation.isFinite ? min(2.0, max(0.0, saturation)) : 1.0
    }

    public var isIdentity: Bool {
        abs(brightness) < 0.0001 && abs(contrast - 1.0) < 0.0001 && abs(saturation - 1.0) < 0.0001
    }

    var cacheToken: String {
        String(format: "b%.2fc%.2fs%.2f", brightness, contrast, saturation)
    }
}

/// 水印九宫格锚点位置
public enum ShellWatermarkPosition: String, Hashable, Codable, Sendable {
    case topLeft
    case topRight
    case bottomLeft
    case bottomRight
    case center
}

/// 文字或图片徽标水印配置
public enum ShellImageWatermark: Hashable, Sendable {
    case text(
        String,
        fontSize: Double = 14.0,
        color: ShellRGBAColor = ShellRGBAColor(red: 255, green: 255, blue: 255, alpha: 230),
        position: ShellWatermarkPosition = .bottomRight,
        inset: Double = 8.0
    )
    case image(
        Data,
        maxPixelSize: Int = 48,
        opacity: Double = 0.9,
        position: ShellWatermarkPosition = .bottomRight,
        inset: Double = 8.0
    )

    var cacheToken: String {
        switch self {
        case let .text(content, fontSize, color, position, inset):
            let textHash = ShellCrypto.sha256Hex(content).prefix(12)
            return "txt:\(textHash):\(Int(fontSize.rounded())):\(color.hexKey):\(position.rawValue):\(Int(inset.rounded()))"
        case let .image(data, maxPixelSize, opacity, position, inset):
            let imgHash = ShellCrypto.sha256Hex(data).prefix(12)
            return "img:\(imgHash):\(maxPixelSize):\(String(format: "%.2f", opacity)):\(position.rawValue):\(Int(inset.rounded()))"
        }
    }
}

// MARK: - ShellImageTransform

/// 输出尺寸以像素为单位：
/// - `fit` 在目标框内保持长宽比缩放；
/// - `centerCrop` 填满目标框并对超出像素对称居中裁剪。
public struct ShellImageTransform: Hashable, Sendable {
    public enum Resize: String, Sendable { case fit, centerCrop }

    public let width: Int
    public let height: Int
    public let resize: Resize
    public let grayscale: Bool
    public let cropRegion: ShellNormalizedCropRect?
    public let rotation: ShellImageRotation
    public let flipHorizontal: Bool
    public let flipVertical: Bool
    public let cornerRadius: Int
    public let backgroundColor: ShellRGBAColor?
    public let blurRadius: Double
    public let colorAdjustment: ShellColorAdjustment?
    public let watermark: ShellImageWatermark?

    public init?(
        width: Int,
        height: Int,
        resize: Resize = .fit,
        grayscale: Bool = false,
        cropRegion: ShellNormalizedCropRect? = nil,
        rotation: ShellImageRotation = .none,
        flipHorizontal: Bool = false,
        flipVertical: Bool = false,
        cornerRadius: Int = 0,
        backgroundColor: ShellRGBAColor? = nil,
        blurRadius: Double = 0.0,
        colorAdjustment: ShellColorAdjustment? = nil,
        watermark: ShellImageWatermark? = nil
    ) {
        guard (1...4096).contains(width), (1...4096).contains(height) else { return nil }
        guard blurRadius.isFinite, blurRadius >= 0 else { return nil }
        self.width = width
        self.height = height
        self.resize = resize
        self.grayscale = grayscale
        self.cropRegion = cropRegion
        self.rotation = rotation
        self.flipHorizontal = flipHorizontal
        self.flipVertical = flipVertical
        self.cornerRadius = max(0, cornerRadius)
        self.backgroundColor = backgroundColor
        self.blurRadius = min(128.0, blurRadius)
        self.colorAdjustment = (colorAdjustment?.isIdentity == true) ? nil : colorAdjustment
        self.watermark = watermark
    }

    var cacheSuffix: String {
        var parts = ["\(width)x\(height)", resize.rawValue, "\(grayscale)"]
        if let cropRegion { parts.append("crop(\(cropRegion.cacheToken))") }
        if rotation != .none { parts.append("rot\(rotation.rawValue)") }
        if flipHorizontal { parts.append("fh") }
        if flipVertical { parts.append("fv") }
        if cornerRadius > 0 { parts.append("r\(cornerRadius)") }
        if let backgroundColor { parts.append("bg\(backgroundColor.hexKey)") }
        if blurRadius > 0 { parts.append(String(format: "blur%.1f", blurRadius)) }
        if let colorAdjustment { parts.append(colorAdjustment.cacheToken) }
        if let watermark { parts.append("wm(\(watermark.cacheToken))") }
        return parts.joined(separator: ":")
    }
}

// MARK: - ShellImageProcessor

public enum ShellImageProcessor {
    public enum Format: Hashable, Sendable {
        case png
        case jpeg(quality: Double)
        case heic(quality: Double)
    }

    public enum ProcessingError: Error, Equatable, Sendable {
        case invalidImage
        case invalidQuality
        case invalidBudget
        case unsupportedFormat
        case renderingFailed
        case encodingFailed
    }

    private static let sharedCIContext = CIContext(options: [
        .useSoftwareRenderer: false,
        .cacheIntermediates: false
    ])

    /// 当前运行环境是否支持 HEIC 硬件/系统图像编码
    public static var isHEICEncodingSupported: Bool {
        let identifiers = (CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? []
        return identifiers.contains(UTType.heic.identifier)
    }

    /// 处理首帧图像：先回正 EXIF 方向，再依次执行区域裁剪、旋转/翻转、缩放裁剪、滤镜、圆角背景合成与水印叠加
    public static func image(from data: Data, transform: ShellImageTransform) async throws -> UIImage {
        let bitmap = try await render(data, transform: transform)
        try Task.checkCancellation()
        return UIImage(cgImage: bitmap)
    }

    /// 编码输出图像二进制：
    /// - PNG 保留透明通道；JPEG 将透明像素默认合成至白底（除非 `transform.backgroundColor` 显式指定底色）；HEIC 支持高质量有损编码
    /// - `stripMetadata` 默认为 `true`，彻底剥离源图中的 EXIF / GPS / 设备序列号等隐私元数据
    public static func encode(
        _ data: Data,
        transform: ShellImageTransform,
        format: Format,
        stripMetadata: Bool = true
    ) async throws -> Data {
        let (utType, properties, forcesOpaque) = try resolveDestinationConfig(for: format)
        let bitmap = try await render(data, transform: transform, opaque: forcesOpaque)
        try Task.checkCancellation()

        var finalProperties = properties
        if !stripMetadata, let preserved = extractSafeNonLocationMetadata(from: data) {
            for (k, v) in preserved where finalProperties[k] == nil {
                finalProperties[k] = v
            }
        }
        return try encodeBitmap(bitmap, type: utType, properties: finalProperties)
    }

    /// 快速剥离原图中的 EXIF / GPS / 拍摄设备等隐私元数据并回正方向重新编码（不改变原图可视长宽比）
    public static func stripMetadata(
        from data: Data,
        format: Format = .jpeg(quality: 0.9)
    ) async throws -> Data {
        try Task.checkCancellation()
        let (utType, properties, forcesOpaque) = try resolveDestinationConfig(for: format)
        let (source, orientedWidth, orientedHeight) = try inspectOrientedDimensions(data: data)
        let clampedW = min(4096, max(1, orientedWidth))
        let clampedH = min(4096, max(1, orientedHeight))
        guard let passthrough = ShellImageTransform(width: clampedW, height: clampedH, resize: .fit) else {
            throw ProcessingError.invalidImage
        }
        _ = source
        let bitmap = try await render(data, transform: passthrough, opaque: forcesOpaque)
        try Task.checkCancellation()
        return try encodeBitmap(bitmap, type: utType, properties: properties)
    }

    /// 检测图像二进制中是否包含 GPS 定位、拍摄时间、相机/镜头序列号或作者等敏感隐私元数据（忽略纯尺寸/色彩空间标准编码头）
    public static func containsSensitiveMetadata(in data: Data) -> Bool {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return false
        }
        if let gps = props[kCGImagePropertyGPSDictionary] as? [CFString: Any], !gps.isEmpty {
            return true
        }
        if let iptc = props[kCGImagePropertyIPTCDictionary] as? [CFString: Any], !iptc.isEmpty {
            return true
        }
        if let makerApple = props[kCGImagePropertyMakerAppleDictionary] as? [CFString: Any], !makerApple.isEmpty {
            return true
        }
        if let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            let benignExifKeys: Set<CFString> = [
                kCGImagePropertyExifPixelXDimension,
                kCGImagePropertyExifPixelYDimension,
                kCGImagePropertyExifColorSpace,
                kCGImagePropertyExifVersion,
                kCGImagePropertyExifFlashPixVersion,
                kCGImagePropertyExifComponentsConfiguration
            ]
            if exif.keys.contains(where: { !benignExifKeys.contains($0) }) {
                return true
            }
        }
        if let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            let sensitiveTIFFKeys: [CFString] = [
                kCGImagePropertyTIFFMake,
                kCGImagePropertyTIFFModel,
                kCGImagePropertyTIFFSoftware,
                kCGImagePropertyTIFFDateTime,
                kCGImagePropertyTIFFArtist,
                kCGImagePropertyTIFFHostComputer
            ]
            if sensitiveTIFFKeys.contains(where: { tiff[$0] != nil }) {
                return true
            }
        }
        return false
    }

    /// 按目标最大字节上限自适应编码（先二分查找最优压缩质量，仍超限时自动阶梯降采样像素尺寸，同时默认剥离隐私元数据）
    public static func encodeFittingMaxBytes(
        _ data: Data,
        maxBytes: Int,
        maxDimension: Int = 2048,
        preferHEIC: Bool = false,
        minQuality: Double = 0.15
    ) async throws -> Data {
        guard maxBytes > 0 else {
            throw ProcessingError.invalidBudget
        }
        let clampedMinQ = minQuality.isFinite ? min(0.9, max(0.05, minQuality)) : 0.15
        guard clampedMinQ <= 0.95 else {
            throw ProcessingError.invalidQuality
        }

        let (_, orientedW, orientedH) = try inspectOrientedDimensions(data: data)
        let boundedMaxDim = min(4096, max(16, maxDimension))
        let useHEIC = preferHEIC && isHEICEncodingSupported

        func makeFormat(quality: Double) -> Format {
            useHEIC ? .heic(quality: quality) : .jpeg(quality: quality)
        }

        var currentLimit = min(boundedMaxDim, max(orientedW, orientedH))
        currentLimit = max(16, currentLimit)

        for step in 0..<7 {
            try Task.checkCancellation()
            guard let transform = ShellImageTransform(width: currentLimit, height: currentLimit, resize: .fit) else {
                throw ProcessingError.invalidImage
            }

            let bitmap = try await render(data, transform: transform, opaque: !useHEIC)

            // 先测试最低质量是否能放进预算：若能，再二分逼近最高可用画质
            let (_, minProps, _) = try resolveDestinationConfig(for: makeFormat(quality: clampedMinQ))
            let minCandidate = try encodeBitmap(
                bitmap,
                type: useHEIC ? .heic : .jpeg,
                properties: minProps
            )

            if minCandidate.count <= maxBytes {
                var low = clampedMinQ
                var high = 0.92
                var best = minCandidate

                for _ in 0..<6 {
                    try Task.checkCancellation()
                    let mid = (low + high) * 0.5
                    let (_, midProps, _) = try resolveDestinationConfig(for: makeFormat(quality: mid))
                    let candidate = try encodeBitmap(
                        bitmap,
                        type: useHEIC ? .heic : .jpeg,
                        properties: midProps
                    )
                    if candidate.count <= maxBytes {
                        best = candidate
                        low = mid
                    } else {
                        high = mid
                    }
                }
                return best
            }

            if currentLimit <= 16 || step == 6 {
                break
            }

            let areaRatio = sqrt(Double(maxBytes) / Double(max(1, minCandidate.count))) * 0.88
            let shrinkFactor = min(0.8, max(0.4, areaRatio))
            currentLimit = max(16, Int((Double(currentLimit) * shrinkFactor).rounded(.down)))
        }

        throw ProcessingError.invalidBudget
    }

    /// 提取图像主色调（自动过滤透明背景像素，避免透明 PNG 图标主色调被黑色透明区拉偏）
    public static func dominantColor(from data: Data) async throws -> ShellRGBAColor {
        try Task.checkCancellation()
        guard let sampleTransform = ShellImageTransform(width: 32, height: 32, resize: .fit) else {
            throw ProcessingError.invalidImage
        }
        let sample = try await render(data, transform: sampleTransform, opaque: false)
        let w = sample.width
        let h = sample.height
        guard w > 0, h > 0 else { throw ProcessingError.invalidImage }

        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        var buffer = [UInt8](repeating: 0, count: w * h * 4)
        let created = buffer.withUnsafeMutableBytes { rawPtr -> Bool in
            guard let base = rawPtr.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: w,
                      height: h,
                      bitsPerComponent: 8,
                      bytesPerRow: w * 4,
                      space: space,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else {
                return false
            }
            ctx.draw(sample, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard created else { throw ProcessingError.renderingFailed }

        struct Bucket {
            var weight: Double = 0
            var rSum: Double = 0
            var gSum: Double = 0
            var bSum: Double = 0
        }

        var buckets: [Int: Bucket] = [:]
        let pixelCount = w * h
        for i in 0..<pixelCount {
            let offset = i * 4
            let a = buffer[offset + 3]
            guard a >= 32 else { continue }

            // 还原预乘 Alpha 到真实 sRGB 分量
            let alphaNorm = Double(a) / 255.0
            let r = min(255.0, Double(buffer[offset]) / alphaNorm)
            let g = min(255.0, Double(buffer[offset + 1]) / alphaNorm)
            let b = min(255.0, Double(buffer[offset + 2]) / alphaNorm)

            let qr = min(15, Int(r) >> 4)
            let qg = min(15, Int(g) >> 4)
            let qb = min(15, Int(b) >> 4)
            let key = (qr << 8) | (qg << 4) | qb

            let maxC = max(r, g, b)
            let minC = min(r, g, b)
            let saturationBoost = 1.0 + ((maxC - minC) / 255.0) * 0.35
            let wgt = alphaNorm * saturationBoost

            var bucket = buckets[key, default: Bucket()]
            bucket.weight += wgt
            bucket.rSum += r * wgt
            bucket.gSum += g * wgt
            bucket.bSum += b * wgt
            buckets[key] = bucket
        }

        guard let best = buckets.values.max(by: { $0.weight < $1.weight }), best.weight > 0 else {
            return .clear
        }
        return ShellRGBAColor(
            red: UInt8(min(255, max(0, (best.rSum / best.weight).rounded()))),
            green: UInt8(min(255, max(0, (best.gSum / best.weight).rounded()))),
            blue: UInt8(min(255, max(0, (best.bSum / best.weight).rounded()))),
            alpha: 255
        )
    }

    // MARK: - Core Rendering Pipeline

    private static func resolveDestinationConfig(for format: Format) throws -> (UTType, [CFString: Any], Bool) {
        switch format {
        case .png:
            return (.png, [:], false)
        case let .jpeg(quality):
            guard quality.isFinite, (0.0...1.0).contains(quality) else {
                throw ProcessingError.invalidQuality
            }
            return (.jpeg, [kCGImageDestinationLossyCompressionQuality: quality], true)
        case let .heic(quality):
            guard quality.isFinite, (0.0...1.0).contains(quality) else {
                throw ProcessingError.invalidQuality
            }
            guard isHEICEncodingSupported else {
                throw ProcessingError.unsupportedFormat
            }
            return (.heic, [kCGImageDestinationLossyCompressionQuality: quality], false)
        }
    }

    private static func encodeBitmap(
        _ bitmap: CGImage,
        type: UTType,
        properties: [CFString: Any]
    ) throws -> Data {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output,
            type.identifier as CFString,
            1,
            nil
        ) else {
            throw ProcessingError.encodingFailed
        }
        CGImageDestinationAddImage(destination, bitmap, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw ProcessingError.encodingFailed
        }
        return output as Data
    }

    private static func inspectOrientedDimensions(data: Data) throws -> (CGImageSource, Int, Int) {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
              let metadata = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let rawW = metadata[kCGImagePropertyPixelWidth] as? Int,
              let rawH = metadata[kCGImagePropertyPixelHeight] as? Int,
              rawW > 0, rawH > 0 else {
            throw ProcessingError.invalidImage
        }
        let orientation = metadata[kCGImagePropertyOrientation] as? Int ?? 1
        let swapped = (5...8).contains(orientation)
        return (source, swapped ? rawH : rawW, swapped ? rawW : rawH)
    }

    private static func extractSafeNonLocationMetadata(from data: Data) -> [CFString: Any]? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
              let raw = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return nil
        }
        var filtered = raw
        // 即使调用方显式要求保留基础元数据，方向也必须重置为已回正的 1，防止二次旋转
        filtered[kCGImagePropertyOrientation] = 1
        if var tiff = filtered[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            filtered[kCGImagePropertyTIFFDictionary] = tiff
        }
        return filtered
    }

    private static func render(
        _ data: Data,
        transform: ShellImageTransform,
        opaque: Bool = false
    ) async throws -> CGImage {
        try Task.checkCancellation()
        let (source, orientedIntW, orientedIntH) = try inspectOrientedDimensions(data: data)

        // 计算是否存在前置几何裁剪/旋转，或是否存在超宽/超高全景图 centerCrop（避免 min(4096, maxSide) 把短边压小后放大变糊）
        let baseW = CGFloat(orientedIntW)
        let baseH = CGFloat(orientedIntH)
        let preliminaryScale: CGFloat = {
            let sx = CGFloat(transform.width) / baseW
            let sy = CGFloat(transform.height) / baseH
            return transform.resize == .fit ? min(sx, sy) : max(sx, sy)
        }()
        let preliminaryMaxScaled = max(baseW * preliminaryScale, baseH * preliminaryScale)
        let needsFullOrientedROI = transform.cropRegion != nil ||
            (transform.resize == .centerCrop && preliminaryMaxScaled > 4096)

        let decodeMaxPixel: Int
        if needsFullOrientedROI {
            decodeMaxPixel = min(16_384, max(orientedIntW, orientedIntH))
        } else {
            decodeMaxPixel = max(1, min(4096, Int(preliminaryMaxScaled.rounded(.up))))
        }

        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: decodeMaxPixel
        ]
        guard var workingImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary) else {
            throw ProcessingError.invalidImage
        }
        try Task.checkCancellation()

        // 1. 可选指定归一化区域裁剪
        if let cropRegion = transform.cropRegion {
            let srcW = CGFloat(workingImage.width)
            let srcH = CGFloat(workingImage.height)
            let pixelRect = CGRect(
                x: (CGFloat(cropRegion.x) * srcW).rounded(.down),
                y: (CGFloat(cropRegion.y) * srcH).rounded(.down),
                width: max(1, (CGFloat(cropRegion.width) * srcW).rounded()),
                height: max(1, (CGFloat(cropRegion.height) * srcH).rounded())
            ).intersection(CGRect(x: 0, y: 0, width: srcW, height: srcH))

            guard !pixelRect.isEmpty, pixelRect.width >= 1, pixelRect.height >= 1,
                  let cropped = workingImage.cropping(to: pixelRect) else {
                throw ProcessingError.invalidImage
            }
            workingImage = cropped
        }

        // 2. 正交旋转与水平/垂直镜像翻转
        if transform.rotation != .none || transform.flipHorizontal || transform.flipVertical {
            workingImage = try applyOrientationTransform(
                to: workingImage,
                rotation: transform.rotation,
                flipHorizontal: transform.flipHorizontal,
                flipVertical: transform.flipVertical
            )
        }

        // 3. 若为全景大图 centerCrop，先在源图精确裁出目标宽高比中心 ROI，立即释放外围大图内存并保留 100% 短边清晰度
        let currentW = CGFloat(workingImage.width)
        let currentH = CGFloat(workingImage.height)
        if transform.resize == .centerCrop {
            let targetAspect = CGFloat(transform.width) / CGFloat(transform.height)
            let sourceAspect = currentW / currentH
            if abs(sourceAspect - targetAspect) > 0.001, max(currentW, currentH) > CGFloat(max(transform.width, transform.height)) {
                let roiRect: CGRect
                if sourceAspect > targetAspect {
                    let roiW = max(1, (currentH * targetAspect).rounded())
                    let roiX = ((currentW - roiW) * 0.5).rounded(.down)
                    roiRect = CGRect(x: roiX, y: 0, width: min(currentW - roiX, roiW), height: currentH)
                } else {
                    let roiH = max(1, (currentW / targetAspect).rounded())
                    let roiY = ((currentH - roiH) * 0.5).rounded(.down)
                    roiRect = CGRect(x: 0, y: roiY, width: currentW, height: min(currentH - roiY, roiH))
                }
                if let croppedROI = workingImage.cropping(to: roiRect) {
                    workingImage = croppedROI
                }
            }
        }

        let stageW = CGFloat(workingImage.width)
        let stageH = CGFloat(workingImage.height)
        let sx = CGFloat(transform.width) / stageW
        let sy = CGFloat(transform.height) / stageH
        let scale = transform.resize == .fit ? min(sx, sy) : max(sx, sy)
        let scaled = CGSize(width: stageW * scale, height: stageH * scale)
        let outW = transform.resize == .fit ? max(1, Int(scaled.width.rounded())) : transform.width
        let outH = transform.resize == .fit ? max(1, Int(scaled.height.rounded())) : transform.height

        // 4. 先渲染缩放/居中裁剪后的主图层（sRGB 色彩空间，确保 CoreImage 滤镜与透明通道一致）
        let sRGB = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let stageContext = CGContext(
            data: nil,
            width: outW,
            height: outH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: sRGB,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw ProcessingError.renderingFailed
        }
        stageContext.interpolationQuality = .high
        let canvas = CGRect(x: 0, y: 0, width: outW, height: outH)
        let drawRect = transform.resize == .fit
            ? canvas
            : CGRect(
                x: (canvas.width - scaled.width) * 0.5,
                y: (canvas.height - scaled.height) * 0.5,
                width: scaled.width,
                height: scaled.height
            )
        stageContext.draw(workingImage, in: drawRect)
        guard var processedImage = stageContext.makeImage() else {
            throw ProcessingError.renderingFailed
        }

        try Task.checkCancellation()

        // 5. CoreImage 滤镜链（亮度/对比度/饱和度、灰度去色、边缘延展无黑边高斯模糊）
        let needsCIFilters = transform.grayscale || transform.colorAdjustment != nil || transform.blurRadius > 0
        if needsCIFilters {
            processedImage = try applyCoreImageFilters(
                to: processedImage,
                grayscale: transform.grayscale,
                colorAdjustment: transform.colorAdjustment,
                blurRadius: transform.blurRadius
            )
        }

        try Task.checkCancellation()

        // 6. 背景合成、圆角裁剪与水印叠加
        guard let finalContext = CGContext(
            data: nil,
            width: outW,
            height: outH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: sRGB,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw ProcessingError.renderingFailed
        }
        finalContext.interpolationQuality = .high

        // 若导出 JPEG（opaque=true）而未指定背景色，默认铺白底；若显式指定了 backgroundColor 则铺指定背景色
        if opaque, transform.backgroundColor == nil {
            finalContext.setFillColor(ShellRGBAColor.white.cgColor)
            finalContext.fill(canvas)
        }

        let maxRadius = CGFloat(min(outW, outH)) * 0.5
        let clampedRadius = min(maxRadius, CGFloat(transform.cornerRadius))
        if clampedRadius > 0 {
            let clipPath = CGPath(
                roundedRect: canvas,
                cornerWidth: clampedRadius,
                cornerHeight: clampedRadius,
                transform: nil
            )
            finalContext.addPath(clipPath)
            finalContext.clip()
        }

        if let bg = transform.backgroundColor {
            finalContext.setFillColor(bg.cgColor)
            finalContext.fill(canvas)
        }

        finalContext.draw(processedImage, in: canvas)

        if let watermark = transform.watermark {
            try drawWatermark(watermark, in: finalContext, canvasSize: CGSize(width: outW, height: outH))
        }

        guard let result = finalContext.makeImage() else {
            throw ProcessingError.renderingFailed
        }
        return result
    }

    private static func applyOrientationTransform(
        to image: CGImage,
        rotation: ShellImageRotation,
        flipHorizontal: Bool,
        flipVertical: Bool
    ) throws -> CGImage {
        let srcW = image.width
        let srcH = image.height
        let swapsAxes = (rotation == .clockwise90 || rotation == .clockwise270)
        let dstW = swapsAxes ? srcH : srcW
        let dstH = swapsAxes ? srcW : srcH

        let sRGB = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: dstW,
            height: dstH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: sRGB,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw ProcessingError.renderingFailed
        }
        ctx.interpolationQuality = .high

        ctx.translateBy(x: CGFloat(dstW) * 0.5, y: CGFloat(dstH) * 0.5)
        if flipHorizontal || flipVertical {
            ctx.scaleBy(
                x: flipHorizontal ? -1.0 : 1.0,
                y: flipVertical ? -1.0 : 1.0
            )
        }
        // CoreGraphics 默认坐标系 Y 轴向上，顺时针旋转 90° 对应负角度 -π/2
        switch rotation {
        case .none:
            break
        case .clockwise90:
            ctx.rotate(by: -.pi * 0.5)
        case .clockwise180:
            ctx.rotate(by: .pi)
        case .clockwise270:
            ctx.rotate(by: .pi * 0.5)
        }
        ctx.draw(
            image,
            in: CGRect(
                x: -CGFloat(srcW) * 0.5,
                y: -CGFloat(srcH) * 0.5,
                width: CGFloat(srcW),
                height: CGFloat(srcH)
            )
        )
        guard let transformed = ctx.makeImage() else {
            throw ProcessingError.renderingFailed
        }
        return transformed
    }

    private static func applyCoreImageFilters(
        to image: CGImage,
        grayscale: Bool,
        colorAdjustment: ShellColorAdjustment?,
        blurRadius: Double
    ) throws -> CGImage {
        let extent = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        var ciImage = CIImage(cgImage: image)

        if colorAdjustment != nil || grayscale {
            guard let controls = CIFilter(name: "CIColorControls") else {
                throw ProcessingError.renderingFailed
            }
            controls.setValue(ciImage, forKey: kCIInputImageKey)
            controls.setValue(colorAdjustment?.brightness ?? 0.0, forKey: kCIInputBrightnessKey)
            controls.setValue(colorAdjustment?.contrast ?? 1.0, forKey: kCIInputContrastKey)
            let saturation = grayscale ? 0.0 : (colorAdjustment?.saturation ?? 1.0)
            controls.setValue(saturation, forKey: kCIInputSaturationKey)
            guard let output = controls.outputImage else {
                throw ProcessingError.renderingFailed
            }
            ciImage = output
        }

        if blurRadius > 0 {
            let clamped = ciImage.clampedToExtent()
            guard let blur = CIFilter(name: "CIGaussianBlur") else {
                throw ProcessingError.renderingFailed
            }
            blur.setValue(clamped, forKey: kCIInputImageKey)
            blur.setValue(blurRadius, forKey: kCIInputRadiusKey)
            guard let output = blur.outputImage else {
                throw ProcessingError.renderingFailed
            }
            ciImage = output.cropped(to: extent)
        }

        let sRGB = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let cgOut = sharedCIContext.createCGImage(ciImage, from: extent, format: .RGBA8, colorSpace: sRGB) else {
            throw ProcessingError.renderingFailed
        }
        return cgOut
    }

    private static func drawWatermark(
        _ watermark: ShellImageWatermark,
        in context: CGContext,
        canvasSize: CGSize
    ) throws {
        switch watermark {
        case let .text(rawText, fontSize, color, position, inset):
            let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let clampedFontSize = CGFloat(max(8.0, min(256.0, fontSize)))
            let ctFont = CTFontCreateWithName("HelveticaNeue-Medium" as CFString, clampedFontSize, nil)
            let attributes: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): ctFont,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): color.cgColor
            ]
            let attrString = NSAttributedString(string: trimmed, attributes: attributes)
            let line = CTLineCreateWithAttributedString(attrString)
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            let textWidth = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
            let textHeight = max(1, ascent + descent)
            let boxSize = CGSize(width: ceil(textWidth), height: ceil(textHeight))

            let originCG = computeWatermarkOriginInCoreGraphics(
                itemSize: boxSize,
                canvasSize: canvasSize,
                position: position,
                inset: CGFloat(max(0, inset))
            )
            context.saveGState()
            context.textMatrix = .identity
            context.textPosition = CGPoint(x: originCG.x, y: originCG.y + descent)
            CTLineDraw(line, context)
            context.restoreGState()

        case let .image(wmData, maxPixelSize, opacity, position, inset):
            let clampedMax = max(8, min(1024, maxPixelSize))
            let options: [CFString: Any] = [
                kCGImageSourceShouldCache: false,
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: clampedMax
            ]
            guard let src = CGImageSourceCreateWithData(wmData as CFData, nil),
                  let wmCG = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else {
                throw ProcessingError.invalidImage
            }
            let itemSize = CGSize(width: wmCG.width, height: wmCG.height)
            let originCG = computeWatermarkOriginInCoreGraphics(
                itemSize: itemSize,
                canvasSize: canvasSize,
                position: position,
                inset: CGFloat(max(0, inset))
            )
            context.saveGState()
            context.setAlpha(CGFloat(min(1.0, max(0.0, opacity))))
            context.draw(wmCG, in: CGRect(origin: originCG, size: itemSize))
            context.restoreGState()
        }
    }

    /// 计算水印在 CoreGraphics 坐标系（原点左下角，Y 轴向上）中的绘制起点
    private static func computeWatermarkOriginInCoreGraphics(
        itemSize: CGSize,
        canvasSize: CGSize,
        position: ShellWatermarkPosition,
        inset: CGFloat
    ) -> CGPoint {
        let x: CGFloat
        let y: CGFloat
        switch position {
        case .topLeft:
            x = inset
            y = canvasSize.height - itemSize.height - inset
        case .topRight:
            x = canvasSize.width - itemSize.width - inset
            y = canvasSize.height - itemSize.height - inset
        case .bottomLeft:
            x = inset
            y = inset
        case .bottomRight:
            x = canvasSize.width - itemSize.width - inset
            y = inset
        case .center:
            x = (canvasSize.width - itemSize.width) * 0.5
            y = (canvasSize.height - itemSize.height) * 0.5
        }
        return CGPoint(
            x: max(0, min(max(0, canvasSize.width - itemSize.width), x)),
            y: max(0, min(max(0, canvasSize.height - itemSize.height), y))
        )
    }
}
