import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// 二维码纠错等级（嵌入中心 Logo 时建议 `.high` 30% 纠错容量）
public enum ShellQRCorrectionLevel: String, Hashable, Codable, Sendable {
    case low = "L"
    case medium = "M"
    case quartile = "Q"
    case high = "H"
}

public enum ShellBarcodeError: Error, Equatable, LocalizedError, Sendable {
    case emptyPayload
    case invalidDimensions
    case generationFailed
    case invalidImage

    public var errorDescription: String? {
        switch self {
        case .emptyPayload:
            return "二维码内容不能为空"
        case .invalidDimensions:
            return "二维码目标像素尺寸超出合法范围（64...4096）"
        case .generationFailed:
            return "二维码图像渲染失败"
        case .invalidImage:
            return "无法解码输入图像以识别二维码"
        }
    }
}

/// 基于 CoreImage / ImageIO 的零第三方依赖高清二维码生成与静态图二维码识别处理器
public enum ShellBarcodeProcessor {
    private static let sharedCIContext = CIContext(options: [
        .useSoftwareRenderer: false,
        .cacheIntermediates: false
    ])

    /// 生成边缘锐利（无插值模糊）的高清二维码 `UIImage`，支持自定义前背景色与可选中心圆角 Logo 嵌标
    public static func generateQRCode(
        payload: String,
        sizePixels: Int = 512,
        correctionLevel: ShellQRCorrectionLevel = .medium,
        foreground: ShellRGBAColor = .black,
        background: ShellRGBAColor = .white,
        centerLogoData: Data? = nil
    ) async throws -> UIImage {
        let bitmap = try await renderQRCodeBitmap(
            payload: payload,
            sizePixels: sizePixels,
            correctionLevel: correctionLevel,
            foreground: foreground,
            background: background,
            centerLogoData: centerLogoData
        )
        try Task.checkCancellation()
        return UIImage(cgImage: bitmap)
    }

    /// 生成高清二维码并直接编码为 PNG 二进制数据
    public static func generateQRCodePNGData(
        payload: String,
        sizePixels: Int = 512,
        correctionLevel: ShellQRCorrectionLevel = .medium,
        foreground: ShellRGBAColor = .black,
        background: ShellRGBAColor = .white,
        centerLogoData: Data? = nil
    ) async throws -> Data {
        let bitmap = try await renderQRCodeBitmap(
            payload: payload,
            sizePixels: sizePixels,
            correctionLevel: correctionLevel,
            foreground: foreground,
            background: background,
            centerLogoData: centerLogoData
        )
        try Task.checkCancellation()
        let output = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else {
            throw ShellBarcodeError.generationFailed
        }
        CGImageDestinationAddImage(dest, bitmap, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw ShellBarcodeError.generationFailed
        }
        return output as Data
    }

    /// 从图像二进制数据中识别全部二维码文本载荷（自动回正 EXIF 方向）
    public static func detectQRCodes(in data: Data) async throws -> [String] {
        try Task.checkCancellation()
        let srcOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, srcOptions) else {
            throw ShellBarcodeError.invalidImage
        }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 2048
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
            throw ShellBarcodeError.invalidImage
        }
        return try detectQRCodes(in: cgImage)
    }

    /// 从 `UIImage` 中识别全部二维码文本载荷
    public static func detectQRCodes(in image: UIImage) async throws -> [String] {
        try Task.checkCancellation()
        if let cgImage = image.cgImage {
            return try detectQRCodes(in: cgImage)
        }
        guard let pngData = image.pngData() else {
            throw ShellBarcodeError.invalidImage
        }
        return try await detectQRCodes(in: pngData)
    }

    // MARK: - Internal Rendering & Detection

    private static func detectQRCodes(in cgImage: CGImage) throws -> [String] {
        try Task.checkCancellation()
        guard let detector = CIDetector(
            ofType: CIDetectorTypeQRCode,
            context: sharedCIContext,
            options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]
        ) else {
            return []
        }
        let ciImage = CIImage(cgImage: cgImage)
        let features = detector.features(in: ciImage)
        var payloads: [String] = []
        for case let qrFeature as CIQRCodeFeature in features {
            if let message = qrFeature.messageString, !message.isEmpty {
                payloads.append(message)
            }
        }
        return payloads
    }

    private static func renderQRCodeBitmap(
        payload: String,
        sizePixels: Int,
        correctionLevel: ShellQRCorrectionLevel,
        foreground: ShellRGBAColor,
        background: ShellRGBAColor,
        centerLogoData: Data?
    ) async throws -> CGImage {
        try Task.checkCancellation()
        guard !payload.isEmpty else {
            throw ShellBarcodeError.emptyPayload
        }
        guard (64...4096).contains(sizePixels) else {
            throw ShellBarcodeError.invalidDimensions
        }

        // 当嵌入中心 Logo 时，自动至少使用 H 级（30%）纠错率确保中心遮挡后仍可稳定解码
        let effectiveCorrection: ShellQRCorrectionLevel = (centerLogoData != nil) ? .high : correctionLevel

        guard let qrFilter = CIFilter(name: "CIQRCodeGenerator") else {
            throw ShellBarcodeError.generationFailed
        }
        qrFilter.setValue(Data(payload.utf8), forKey: "inputMessage")
        qrFilter.setValue(effectiveCorrection.rawValue, forKey: "inputCorrectionLevel")

        guard var ciOutput = qrFilter.outputImage else {
            throw ShellBarcodeError.generationFailed
        }

        if let colorFilter = CIFilter(name: "CIFalseColor") {
            colorFilter.setValue(ciOutput, forKey: kCIInputImageKey)
            colorFilter.setValue(CIColor(cgColor: foreground.cgColor), forKey: "inputColor0")
            colorFilter.setValue(CIColor(cgColor: background.cgColor), forKey: "inputColor1")
            if let colored = colorFilter.outputImage {
                ciOutput = colored
            }
        }

        let sRGB = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let rawExtent = ciOutput.extent.integral
        guard rawExtent.width > 0, rawExtent.height > 0,
              let rawQRBitmap = sharedCIContext.createCGImage(ciOutput, from: rawExtent, format: .RGBA8, colorSpace: sRGB) else {
            throw ShellBarcodeError.generationFailed
        }

        guard let context = CGContext(
            data: nil,
            width: sizePixels,
            height: sizePixels,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: sRGB,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw ShellBarcodeError.generationFailed
        }

        let canvas = CGRect(x: 0, y: 0, width: sizePixels, height: sizePixels)
        context.setFillColor(background.cgColor)
        context.fill(canvas)

        // 强制使用最近邻无插值放大，确保二维码每一个黑白模块边缘 100% 锐利
        context.interpolationQuality = .none
        context.draw(rawQRBitmap, in: canvas)

        if let centerLogoData {
            try Task.checkCancellation()
            try overlayCenterLogo(
                logoData: centerLogoData,
                in: context,
                qrSize: CGFloat(sizePixels),
                borderColor: background
            )
        }

        guard let finalBitmap = context.makeImage() else {
            throw ShellBarcodeError.generationFailed
        }
        return finalBitmap
    }

    private static func overlayCenterLogo(
        logoData: Data,
        in context: CGContext,
        qrSize: CGFloat,
        borderColor: ShellRGBAColor
    ) throws {
        // 控制中心 Logo 边长不超过二维码总边长的 18%，保证远低于 H 级 30% 纠错上限
        let logoSide = max(16.0, (qrSize * 0.18).rounded(.down))
        let borderThickness = max(2.0, (logoSide * 0.12).rounded())
        let outerSide = logoSide + borderThickness * 2.0
        let outerRect = CGRect(
            x: ((qrSize - outerSide) * 0.5).rounded(),
            y: ((qrSize - outerSide) * 0.5).rounded(),
            width: outerSide,
            height: outerSide
        )
        let innerRect = outerRect.insetBy(dx: borderThickness, dy: borderThickness)
        let outerRadius = (outerSide * 0.22).rounded()
        let innerRadius = (logoSide * 0.18).rounded()

        guard let logoTransform = ShellImageTransform(
            width: Int(logoSide),
            height: Int(logoSide),
            resize: .centerCrop,
            cornerRadius: Int(innerRadius)
        ) else {
            throw ShellBarcodeError.invalidImage
        }

        let srcOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(logoData as CFData, srcOptions),
              let thumb = CGImageSourceCreateThumbnailAtIndex(
                  source,
                  0,
                  [
                      kCGImageSourceCreateThumbnailFromImageAlways: true,
                      kCGImageSourceCreateThumbnailWithTransform: true,
                      kCGImageSourceThumbnailMaxPixelSize: Int(logoSide * 2)
                  ] as CFDictionary
              ) else {
            throw ShellBarcodeError.invalidImage
        }
        _ = logoTransform

        context.saveGState()
        context.interpolationQuality = .high
        let outerPath = CGPath(
            roundedRect: outerRect,
            cornerWidth: outerRadius,
            cornerHeight: outerRadius,
            transform: nil
        )
        context.addPath(outerPath)
        context.setFillColor(borderColor.cgColor)
        context.fillPath()

        let innerPath = CGPath(
            roundedRect: innerRect,
            cornerWidth: innerRadius,
            cornerHeight: innerRadius,
            transform: nil
        )
        context.addPath(innerPath)
        context.clip()
        context.draw(thumb, in: innerRect)
        context.restoreGState()
    }
}
