import CoreShell
import CoreShellTesting
import ImageIO
import UIKit
import UniformTypeIdentifiers
import XCTest

final class ShellImageProcessorTests: XCTestCase {
    // Transparent border and opaque red center distinguish cropping from stretching.
    private func fixture(orientation: Int = 1) throws -> Data {
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 80, height: 40, bitsPerComponent: 8,
                                          bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        ctx.fill(CGRect(x: 20, y: 0, width: 40, height: 40))
        let output = NSMutableData()
        let type = orientation == 1 ? "public.png" : "public.tiff"
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(output, type as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try XCTUnwrap(ctx.makeImage()),
                                   [kCGImagePropertyOrientation: orientation] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return output as Data
    }

    private func pixel(_ image: CGImage, x: Int, y: Int) throws -> [UInt8] {
        let ctx = try XCTUnwrap(CGContext(data: nil, width: image.width, height: image.height,
                                          bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let ptr = try XCTUnwrap(ctx.data).assumingMemoryBound(to: UInt8.self) + (y * image.width + x) * 4
        return Array(UnsafeBufferPointer(start: ptr, count: 4))
    }

    func testFitCropGrayscaleAndExport() async throws {
        let input = try fixture()
        let fit = try XCTUnwrap(ShellImageTransform(width: 20, height: 20))
        let crop = try XCTUnwrap(ShellImageTransform(width: 20, height: 20, resize: .centerCrop, grayscale: true))
        let png = try await ShellImageProcessor.encode(input, transform: fit, format: .png)
        let fitted = try XCTUnwrap(UIImage(data: png)?.cgImage)
        XCTAssertEqual(fitted.width, 20)
        XCTAssertEqual(fitted.height, 10)
        XCTAssertEqual(try pixel(fitted, x: 2, y: 5)[3], 0)
        let processed = try await ShellImageProcessor.image(from: input, transform: crop)
        let cropped = try XCTUnwrap(processed.cgImage)
        XCTAssertEqual(cropped.height, 20)
        let gray = try pixel(cropped, x: 2, y: 10)
        XCTAssertEqual(gray[3], 255)
        XCTAssertEqual(gray[0], gray[1], accuracy: 2)
        XCTAssertEqual(gray[1], gray[2], accuracy: 2)
        let jpeg = try await ShellImageProcessor.encode(input, transform: fit, format: .jpeg(quality: 1))
        let flattened = try XCTUnwrap(UIImage(data: jpeg)?.cgImage)
        XCTAssertTrue(try pixel(flattened, x: 1, y: 5).allSatisfy { $0 > 240 })
        let rotated = try await ShellImageProcessor.image(from: fixture(orientation: 6), transform: fit)
        XCTAssertEqual(rotated.cgImage?.width, 10)
        XCTAssertEqual(rotated.cgImage?.height, 20)
    }

    func testPipelineKeepsFitAndCropVariantsSeparate() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = ShellDiskCache(baseDirectory: directory)
        let url = directory.appendingPathComponent("cover.png")
        try fixture().write(to: url)
        let pipeline = ShellImagePipeline(diskCache: cache)
        let fit = try XCTUnwrap(ShellImageTransform(width: 24, height: 24))
        let crop = try XCTUnwrap(ShellImageTransform(width: 24, height: 24, resize: .centerCrop))
        let first = await pipeline.loadImage(url: url, transform: fit)
        XCTAssertEqual(first?.cgImage?.height, 12)
        // With the source gone, the crop must be regenerated from the disk-cached original.
        try FileManager.default.removeItem(at: url)
        let second = await pipeline.loadImage(url: url, transform: crop)
        XCTAssertEqual(second?.cgImage?.height, 24)
        let cached = await pipeline.loadImage(url: url, transform: fit)
        XCTAssertTrue(cached === first)
    }

    func testInvalidInputAndSizeKeys() async throws {
        XCTAssertNil(ShellImageTransform(width: 0, height: 1))
        XCTAssertNil(ShellImageTransform(width: 1, height: 4097))
        let url = URL(fileURLWithPath: "/cover.png")
        XCTAssertNotEqual(ShellImagePipeline.memoryCacheKey(for: url, maxPixelSize: 33),
                          ShellImagePipeline.memoryCacheKey(for: url, maxPixelSize: 64))
        let transform = try XCTUnwrap(ShellImageTransform(width: 32, height: 32))
        do {
            _ = try await ShellImageProcessor.image(from: Data(), transform: transform)
            XCTFail("Expected invalidImage")
        } catch ShellImageProcessor.ProcessingError.invalidImage {}
        do {
            _ = try await ShellImageProcessor.encode(Data(), transform: transform, format: .jpeg(quality: .nan))
            XCTFail("Expected invalidQuality")
        } catch ShellImageProcessor.ProcessingError.invalidQuality {}
    }

    // MARK: - 1. 超宽全景图无损 centerCrop + 区域裁剪 / 旋转翻转 / 圆角背景合成

    func testPanoramaCenterCropSharpnessCropRegionRotationFlipAndRoundedBackground() async throws {
        // 构造 6000x60 超宽全景图：左半纯蓝 (0,0,255)，右半纯绿 (0,255,0)，分界线在 x = 3000
        let panoWidth = 6000
        let panoHeight = 60
        let panoCtx = try XCTUnwrap(
            CGContext(
                data: nil,
                width: panoWidth,
                height: panoHeight,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        )
        panoCtx.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        panoCtx.fill(CGRect(x: 0, y: 0, width: panoWidth / 2, height: panoHeight))
        panoCtx.setFillColor(red: 0, green: 1, blue: 0, alpha: 1)
        panoCtx.fill(CGRect(x: panoWidth / 2, y: 0, width: panoWidth / 2, height: panoHeight))

        let panoData = NSMutableData()
        let panoDest = try XCTUnwrap(CGImageDestinationCreateWithData(panoData, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(panoDest, try XCTUnwrap(panoCtx.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(panoDest))

        let centerSquare = try XCTUnwrap(ShellImageTransform(width: 60, height: 60, resize: .centerCrop))
        let croppedPano = try await ShellImageProcessor.image(from: panoData as Data, transform: centerSquare)
        let panoCG = try XCTUnwrap(croppedPano.cgImage)
        XCTAssertEqual(panoCG.width, 60)
        XCTAssertEqual(panoCG.height, 60)

        // 中心左右紧邻像素（x=28 与 x=31）必须保持清晰纯蓝与纯绿，未因 4096 缩略图预压再拉伸而大范围混色
        let leftNearBoundary = try pixel(panoCG, x: 28, y: 30)
        let rightNearBoundary = try pixel(panoCG, x: 31, y: 30)
        XCTAssertGreaterThan(leftNearBoundary[2], 240)
        XCTAssertLessThan(leftNearBoundary[1], 15)
        XCTAssertGreaterThan(rightNearBoundary[1], 240)
        XCTAssertLessThan(rightNearBoundary[2], 15)

        // 区域裁剪（仅取右半纯绿区域）+ 顺时针旋转 90° + 圆角 16px
        let rightHalfRegion = try XCTUnwrap(ShellNormalizedCropRect(x: 0.6, y: 0.0, width: 0.4, height: 1.0))
        let geoTransform = try XCTUnwrap(
            ShellImageTransform(
                width: 40,
                height: 40,
                resize: .centerCrop,
                cropRegion: rightHalfRegion,
                rotation: .clockwise90,
                flipHorizontal: true,
                cornerRadius: 16,
                backgroundColor: ShellRGBAColor(red: 255, green: 255, blue: 255, alpha: 255)
            )
        )
        let roundedGeo = try await ShellImageProcessor.image(from: panoData as Data, transform: geoTransform)
        let geoCG = try XCTUnwrap(roundedGeo.cgImage)
        // (0, 0) 位于圆角裁剪外侧，Alpha 必须为 0；中心 (20, 20) 为绿色且不透明
        XCTAssertEqual(try pixel(geoCG, x: 0, y: 0)[3], 0)
        let centerPx = try pixel(geoCG, x: 20, y: 20)
        XCTAssertGreaterThan(centerPx[1], 235)
        XCTAssertEqual(centerPx[3], 255)
    }

    // MARK: - 2. 无黑边高斯模糊、色彩控制、文字/图片水印与透明背景安全的主色调提取

    func testEdgeClampedBlurColorControlsWatermarksAndDominantColor() async throws {
        // 1) 纯红满幅图像做大半径高斯模糊：四角边缘必须依然不透明纯红（验证 clampedToExtent 消除边缘收缩暗边）
        let redImage = UIColor(red: 1, green: 0, blue: 0, alpha: 1).shellImage(size: CGSize(width: 60, height: 60))
        let redData = try XCTUnwrap(redImage.pngData())

        let blurTransform = try XCTUnwrap(
            ShellImageTransform(
                width: 60,
                height: 60,
                resize: .fit,
                blurRadius: 12.0,
                colorAdjustment: ShellColorAdjustment(brightness: 0.0, contrast: 1.0, saturation: 1.0)
            )
        )
        let blurred = try await ShellImageProcessor.image(from: redData, transform: blurTransform)
        let blurredCG = try XCTUnwrap(blurred.cgImage)
        let cornerPx = try pixel(blurredCG, x: 1, y: 1)
        XCTAssertGreaterThan(cornerPx[0], 240)
        XCTAssertEqual(cornerPx[3], 255)

        // 2) 在纯白底图右下角叠加纯蓝徽标水印与文字水印
        let whiteData = try XCTUnwrap(UIColor.white.shellImage(size: CGSize(width: 100, height: 100)).pngData())
        let blueBadgeData = try XCTUnwrap(UIColor(red: 0, green: 0, blue: 1, alpha: 1).shellImage(size: CGSize(width: 24, height: 24)).pngData())

        let imgWmTransform = try XCTUnwrap(
            ShellImageTransform(
                width: 100,
                height: 100,
                resize: .fit,
                watermark: .image(blueBadgeData, maxPixelSize: 24, opacity: 1.0, position: .bottomRight, inset: 4)
            )
        )
        let withBadgeImage = try await ShellImageProcessor.image(from: whiteData, transform: imgWmTransform)
        let withBadge = try XCTUnwrap(withBadgeImage.cgImage)
        // 右下角徽标中心位于 x=84, y=84（顶左像素坐标系）
        let badgePx = try pixel(withBadge, x: 84, y: 84)
        XCTAssertLessThan(badgePx[0], 20)
        XCTAssertGreaterThan(badgePx[2], 235)

        let textWmTransform = try XCTUnwrap(
            ShellImageTransform(
                width: 120,
                height: 60,
                resize: .fit,
                watermark: .text("SIGNED", fontSize: 18, color: .black, position: .center, inset: 0)
            )
        )
        let withTextImage = try await ShellImageProcessor.image(from: whiteData, transform: textWmTransform)
        let withText = try XCTUnwrap(withTextImage.cgImage)
        // 扫描中心区域确保文字黑像素已真实绘制到画布上
        var darkPixelCount = 0
        for y in 20..<40 {
            for x in 25..<95 {
                let p = try pixel(withText, x: x, y: y)
                if p[0] < 128 { darkPixelCount += 1 }
            }
        }
        XCTAssertGreaterThan(darkPixelCount, 20)

        // 3) 主色调提取：大面积全透明背景中间仅有一小块纯蓝图标，主色调必须为蓝色而非透明黑
        let iconCtx = try XCTUnwrap(
            CGContext(
                data: nil,
                width: 64,
                height: 64,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        )
        iconCtx.setFillColor(red: 0.1, green: 0.3, blue: 0.95, alpha: 1.0)
        iconCtx.fill(CGRect(x: 24, y: 24, width: 16, height: 16))
        let iconOut = NSMutableData()
        let iconDest = try XCTUnwrap(CGImageDestinationCreateWithData(iconOut, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(iconDest, try XCTUnwrap(iconCtx.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(iconDest))

        let dominant = try await ShellImageProcessor.dominantColor(from: iconOut as Data)
        XCTAssertGreaterThan(dominant.blue, 200)
        XCTAssertLessThan(dominant.red, 60)
    }

    // MARK: - 3. EXIF/GPS 隐私元数据剥离、HEIC 导出与目标字节数上限自适应压缩

    func testPrivacyMetadataStrippingHEICAndAdaptiveMaxBytesEncoding() async throws {
        // 构造带 GPS 坐标与相机拍摄设备信息的 JPEG
        let rawImage = try XCTUnwrap(UIColor.systemTeal.shellImage(size: CGSize(width: 400, height: 300)).cgImage)
        let rawWithGPS = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(rawWithGPS, UTType.jpeg.identifier as CFString, 1, nil))
        let sensitiveProps: [CFString: Any] = [
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: 31.2304,
                kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 121.4737,
                kCGImagePropertyGPSLongitudeRef: "E"
            ],
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifDateTimeOriginal: "2026:12:08 12:00:00",
                kCGImagePropertyExifLensModel: "Internal Test Lens"
            ],
            kCGImagePropertyTIFFDictionary: [
                kCGImagePropertyTIFFMake: "Apple",
                kCGImagePropertyTIFFModel: "iPhone Test"
            ]
        ]
        CGImageDestinationAddImage(dest, rawImage, sensitiveProps as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))

        let dirtyData = rawWithGPS as Data
        XCTAssertTrue(ShellImageProcessor.containsSensitiveMetadata(in: dirtyData))

        // 1) stripMetadata 必须彻底清除 GPS / EXIF / 拍摄设备字典
        let stripped = try await ShellImageProcessor.stripMetadata(from: dirtyData, format: .jpeg(quality: 0.85))
        XCTAssertFalse(ShellImageProcessor.containsSensitiveMetadata(in: stripped))

        // 2) encode 默认同样剥离隐私元数据，并支持 HEIC（在支持 HEIC 的平台上验证编解码闭环）
        let thumbTransform = try XCTUnwrap(ShellImageTransform(width: 120, height: 90, resize: .fit))
        if ShellImageProcessor.isHEICEncodingSupported {
            let heicData = try await ShellImageProcessor.encode(dirtyData, transform: thumbTransform, format: .heic(quality: 0.8))
            XCTAssertFalse(ShellImageProcessor.containsSensitiveMetadata(in: heicData))
            XCTAssertNotNil(UIImage(data: heicData))
        }

        // 3) 自适应目标字节数上限压缩（构造高频噪声大图以触发质量二分 + 尺寸降采样，确保输出严格 <= maxBytes）
        let noisyWidth = 600
        let noisyHeight = 600
        var randomPixels = [UInt8](repeating: 255, count: noisyWidth * noisyHeight * 4)
        var seed: UInt64 = 0x1234_5678_9ABC_DEF0
        for i in stride(from: 0, to: randomPixels.count, by: 4) {
            seed = seed &* 6364136223846793005 &+ 1
            randomPixels[i] = UInt8((seed >> 32) & 0xFF)
            randomPixels[i + 1] = UInt8((seed >> 24) & 0xFF)
            randomPixels[i + 2] = UInt8((seed >> 16) & 0xFF)
        }
        let noisyData = try randomPixels.withUnsafeMutableBytes { ptr -> Data in
            let ctx = try XCTUnwrap(
                CGContext(
                    data: ptr.baseAddress,
                    width: noisyWidth,
                    height: noisyHeight,
                    bitsPerComponent: 8,
                    bytesPerRow: noisyWidth * 4,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                )
            )
            let out = NSMutableData()
            let d = try XCTUnwrap(CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(d, try XCTUnwrap(ctx.makeImage()), nil)
            XCTAssertTrue(CGImageDestinationFinalize(d))
            return out as Data
        }

        let budgetBytes = 12_000
        let compressed = try await ShellImageProcessor.encodeFittingMaxBytes(
            noisyData,
            maxBytes: budgetBytes,
            maxDimension: 600
        )
        XCTAssertLessThanOrEqual(compressed.count, budgetBytes)
        XCTAssertNotNil(UIImage(data: compressed))

        do {
            _ = try await ShellImageProcessor.encodeFittingMaxBytes(noisyData, maxBytes: 0)
            XCTFail("Expected invalidBudget")
        } catch ShellImageProcessor.ProcessingError.invalidBudget {}
    }

    // MARK: - 4. 高清二维码生成（含自定义配色与中心圆角 Logo 嵌标）及静态图二维码识别闭环

    func testQRCodeGenerationWithCenterLogoAndRoundTripDetection() async throws {
        let expectedPayload = "itms-services://?action=download-manifest&url=https://enterprise.example.com/ota/YungCodesign.plist"
        let logoData = try XCTUnwrap(
            UIColor(red: 0.14, green: 0.40, blue: 0.84, alpha: 1.0)
                .shellImage(size: CGSize(width: 96, height: 96))
                .pngData()
        )

        let qrPNG = try await ShellBarcodeProcessor.generateQRCodePNGData(
            payload: expectedPayload,
            sizePixels: 480,
            correctionLevel: .high,
            foreground: ShellRGBAColor(red: 15, green: 28, blue: 58, alpha: 255),
            background: .white,
            centerLogoData: logoData
        )
        let qrImage = try XCTUnwrap(UIImage(data: qrPNG))
        XCTAssertEqual(qrImage.cgImage?.width, 480)
        XCTAssertEqual(qrImage.cgImage?.height, 480)

        let detectedFromData = try await ShellBarcodeProcessor.detectQRCodes(in: qrPNG)
        XCTAssertEqual(detectedFromData, [expectedPayload])

        let detectedFromUIImage = try await ShellBarcodeProcessor.detectQRCodes(in: qrImage)
        XCTAssertEqual(detectedFromUIImage, [expectedPayload])

        do {
            _ = try await ShellBarcodeProcessor.generateQRCode(payload: "")
            XCTFail("Expected emptyPayload")
        } catch ShellBarcodeError.emptyPayload {}

        do {
            _ = try await ShellBarcodeProcessor.generateQRCode(payload: "ok", sizePixels: 16)
            XCTFail("Expected invalidDimensions")
        } catch ShellBarcodeError.invalidDimensions {}
    }

    // MARK: - 5. ShellRuntime.images 依赖注入隔离与内存二进制变换缓存单飞复用

    func testShellRuntimeImagesIsolationAndInMemoryProcessImageCaching() async throws {
        let sandboxA = TemporaryStorageSandbox(prefix: "ImagesRuntimeA")
        let sandboxB = TemporaryStorageSandbox(prefix: "ImagesRuntimeB")
        let runtimeA = sandboxA.makeRuntime()
        let runtimeB = sandboxB.makeRuntime()

        let raw = try fixture()
        let transform = try XCTUnwrap(ShellImageTransform(width: 32, height: 32, resize: .centerCrop, cornerRadius: 8))

        let firstA = try await runtimeA.images.processImage(data: raw, cacheKey: "app-icon-v1", transform: transform)
        let cachedA = try await runtimeA.images.processImage(data: raw, cacheKey: "app-icon-v1", transform: transform)
        let firstB = try await runtimeB.images.processImage(data: raw, cacheKey: "app-icon-v1", transform: transform)

        XCTAssertTrue(firstA === cachedA, "Same runtime and cacheKey+transform must hit in-memory instance")
        XCTAssertFalse(firstA === firstB, "Distinct ShellRuntime instances must maintain isolated image caches")
    }
}
