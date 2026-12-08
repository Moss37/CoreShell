@testable import CoreShell
import CoreShellTesting
import UIKit
import XCTest

@MainActor
private final class MockMediaAcquisitionDriver: ShellMediaAcquisitionDriver {
    var nextLibraryOutcome: ShellMediaDriverOutcome = .cancelled()
    var nextPhotoOutcome: ShellMediaDriverOutcome = .cancelled()
    var nextVideoOutcome: ShellMediaDriverOutcome = .cancelled()

    private(set) var lastVideoOptions: ShellVideoCaptureOptions?
    private(set) var lastPhotoOptions: ShellPhotoCaptureOptions?

    func presentPhotoLibrary(
        from presenter: UIViewController,
        rules: ShellMediaSelectionRules,
        existing: [ShellMediaAttachment],
        fileStore: ShellMediaFileStore
    ) async -> ShellMediaDriverOutcome {
        nextLibraryOutcome
    }

    func presentPhotoCapture(
        from presenter: UIViewController,
        options: ShellPhotoCaptureOptions,
        fileStore: ShellMediaFileStore
    ) async -> ShellMediaDriverOutcome {
        lastPhotoOptions = options
        return nextPhotoOutcome
    }

    func presentVideoCapture(
        from presenter: UIViewController,
        options: ShellVideoCaptureOptions,
        fileStore: ShellMediaFileStore
    ) async -> ShellMediaDriverOutcome {
        lastVideoOptions = options
        return nextVideoOutcome
    }
}

final class ShellMediaAttachmentTests: XCTestCase {

    /// 样例 A（学生作品提交页：最多 3 个混合附件）
    /// 验证：远程附件占配额、二次打开去重不重复计数、拍摄文件关闭选择器后仍可预览、取消保原值并清理临时文件、草稿接管
    @MainActor
    func testStudentSubmissionMaxThreeMixedAttachmentsQuotaDedupCancelAndFileOwnership() async throws {
        let sandbox = TemporaryStorageSandbox(prefix: "StudentMedia")
        let fileStore = ShellMediaFileStore(stagingDirectoryURL: sandbox.rootURL.appendingPathComponent("staging", isDirectory: true))
        let driver = MockMediaAcquisitionDriver()
        let picker = ShellMediaPicker(fileStore: fileStore, driver: driver)
        let presenter = UIViewController()

        let remoteExisting = ShellMediaAttachment.remoteImage(
            id: "remote-art-1",
            url: URL(string: "https://cdn.example.com/art/1.jpg")!
        )
        let grid = ShellAttachmentGrid(
            rules: .mixed(maxTotal: 3, maxVideoDuration: 180),
            initialAttachments: [remoteExisting],
            picker: picker
        )

        // 1) 已有远程附件必须计入配额
        XCTAssertEqual(grid.attachments.count, 1)
        XCTAssertEqual(grid.remainingQuota().total, 2)
        XCTAssertEqual(grid.countSummaryText, "已选 1/3")
        XCTAssertTrue(grid.isAddTileVisible)

        // 2) 二次打开相册回显了已有 ID + 1 张新图 -> 稳定 ID 去重，不重复计数
        let pickedURL = try fileStore.writeTemporaryData(Data("img-2".utf8), fileExtension: "jpg")
        let pickedImage = ShellMediaAttachment.localImage(
            id: "asset-2",
            fileURL: pickedURL,
            source: .photoLibrary(assetIdentifier: "asset-2"),
            pixelSize: CGSize(width: 800, height: 600),
            ownsTemporaryFile: true
        )
        driver.nextLibraryOutcome = .picked([remoteExisting, pickedImage])
        _ = await grid.addFromPhotoLibrary(from: presenter)
        XCTAssertEqual(grid.attachments.map(\.id), ["remote-art-1", "asset-2"])
        XCTAssertEqual(grid.remainingQuota().total, 1)
        XCTAssertEqual(grid.countSummaryText, "已选 2/3")

        // 3) 现场拍照新增第 3 个附件 -> 达到 3/3 上限自动隐藏添加格，且文件在关闭选择器后仍存在磁盘可预览
        let capturedURL = try fileStore.writeTemporaryData(Data("captured-photo".utf8), fileExtension: "jpg")
        let capturedPhoto = ShellMediaAttachment.localImage(
            id: "cam-3",
            fileURL: capturedURL,
            source: .cameraCapture,
            pixelSize: CGSize(width: 1080, height: 1440),
            ownsTemporaryFile: true
        )
        driver.nextPhotoOutcome = .picked([capturedPhoto])
        _ = await grid.addByPhotoCapture(from: presenter)
        XCTAssertEqual(grid.attachments.count, 3)
        XCTAssertFalse(grid.isAddTileVisible)
        XCTAssertTrue(FileManager.default.fileExists(atPath: capturedURL.path))

        // 4) 已确认文件可由调用方接管到草稿目录
        let draftDir = sandbox.rootURL.appendingPathComponent("drafts", isDirectory: true)
        let drafted = try fileStore.retainToDraft(capturedPhoto, in: draftDir)
        XCTAssertFalse(drafted.ownsTemporaryFile)
        XCTAssertTrue(FileManager.default.fileExists(atPath: drafted.localFileURL!.path))

        // 5) 删除第 2 个本地临时附件 -> 释放配额、重新显示添加格、自动清理其临时文件
        grid.removeAttachment(id: "asset-2")
        XCTAssertEqual(grid.attachments.map(\.id), ["remote-art-1", "cam-3"])
        XCTAssertTrue(grid.isAddTileVisible)
        XCTAssertFalse(FileManager.default.fileExists(atPath: pickedURL.path))

        // 6) 取消操作：保留原选择，且取消产生的临时文件必须被自动清理
        let orphanURL = try fileStore.writeTemporaryData(Data("cancelled-temp".utf8), fileExtension: "jpg")
        let orphan = ShellMediaAttachment.localImage(id: "orphan", fileURL: orphanURL, ownsTemporaryFile: true)
        driver.nextLibraryOutcome = .cancelled(orphanedTemporaryAttachments: [orphan])
        let cancelResult = await grid.addFromPhotoLibrary(from: presenter)
        XCTAssertEqual(cancelResult, .cancelled)
        XCTAssertEqual(grid.attachments.map(\.id), ["remote-art-1", "cam-3"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphanURL.path))
    }

    /// 样例 B（教师点评页：图片、视频各限 1 个，录制/导入视频时长上限 3 分钟）
    @MainActor
    func testTeacherReviewPerKindQuotaAndThreeMinuteVideoLimit() async throws {
        let sandbox = TemporaryStorageSandbox(prefix: "TeacherReviewMedia")
        let fileStore = ShellMediaFileStore(stagingDirectoryURL: sandbox.rootURL.appendingPathComponent("staging", isDirectory: true))
        let driver = MockMediaAcquisitionDriver()
        let picker = ShellMediaPicker(fileStore: fileStore, driver: driver)
        let presenter = UIViewController()

        let existingRemoteImage = ShellMediaAttachment.remoteImage(
            id: "review-img-1",
            url: URL(string: "https://cdn.example.com/review/1.jpg")!
        )
        let rules = ShellMediaSelectionRules.mixed(
            maxTotal: 2,
            maxImages: 1,
            maxVideos: 1,
            maxVideoDuration: 180
        )

        var rejectedReasons: [ShellMediaRejectionReason] = []
        let grid = ShellAttachmentGrid(
            rules: rules,
            initialAttachments: [existingRemoteImage],
            picker: picker
        )
        grid.onRejectedAttachments = { items in
            rejectedReasons.append(contentsOf: items.map(\.reason))
        }

        // 1) 已有 1 张远程图：图片剩余 0，视频剩余 1
        XCTAssertEqual(grid.remainingQuota(), ShellMediaRemainingQuota(total: 1, images: 0, videos: 1))
        XCTAssertEqual(grid.countSummaryText, "图片 1/1 · 视频 0/1")

        // 2) 相册尝试再加 1 张图 + 1 段 200 秒超时视频 -> 均被拒绝且清理临时文件
        let extraImgURL = try fileStore.writeTemporaryData(Data("extra-img".utf8), fileExtension: "jpg")
        let longVideoURL = try fileStore.writeTemporaryData(Data("long-video".utf8), fileExtension: "mov")
        let extraImg = ShellMediaAttachment.localImage(id: "extra-img", fileURL: extraImgURL, ownsTemporaryFile: true)
        let longVideo = ShellMediaAttachment.localVideo(
            id: "long-vid",
            fileURL: longVideoURL,
            durationSeconds: 200,
            ownsTemporaryFile: true
        )
        driver.nextLibraryOutcome = .picked([extraImg, longVideo])
        _ = await grid.addFromPhotoLibrary(from: presenter)

        XCTAssertEqual(grid.attachments.count, 1)
        XCTAssertEqual(rejectedReasons, [.imageLimitReached(max: 1), .videoDurationExceeded(actual: 200, max: 180)])
        XCTAssertFalse(FileManager.default.fileExists(atPath: extraImgURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: longVideoURL.path))

        // 3) 现场录制 45 秒短视频（带封面、尺寸）-> 成功合并并隐藏添加格
        let vidURL = try fileStore.writeTemporaryData(Data("short-video".utf8), fileExtension: "mov")
        let thumbURL = try fileStore.writeTemporaryData(Data("thumb".utf8), fileExtension: "jpg")
        let validVideo = ShellMediaAttachment.localVideo(
            id: "recorded-vid-1",
            fileURL: vidURL,
            thumbnailURL: thumbURL,
            durationSeconds: 45,
            pixelSize: CGSize(width: 720, height: 1280),
            source: .cameraCapture,
            ownsTemporaryFile: true
        )
        driver.nextVideoOutcome = .picked([validVideo])
        _ = await grid.addByVideoCapture(from: presenter)

        XCTAssertEqual(driver.lastVideoOptions?.maxDuration, 180)
        XCTAssertEqual(grid.attachments.map(\.id), ["review-img-1", "recorded-vid-1"])
        XCTAssertEqual(grid.countSummaryText, "图片 1/1 · 视频 1/1")
        XCTAssertFalse(grid.isAddTileVisible)
        XCTAssertEqual(validVideo.preview.formattedDuration, "00:45")

        // 4) 删除远程图片 -> 图片配额释放，恢复显示添加格
        grid.removeAttachment(id: "review-img-1")
        XCTAssertEqual(grid.remainingQuota(), ShellMediaRemainingQuota(total: 1, images: 1, videos: 0))
        XCTAssertTrue(grid.isAddTileVisible)
    }

    /// 验证权限拒绝、硬件不可用、录制中断的可区分结果与局部自定义插槽
    @MainActor
    func testAcquisitionErrorDistinctionAndAttachmentGridCustomSlots() async {
        let driver = MockMediaAcquisitionDriver()
        let picker = ShellMediaPicker(driver: driver)
        let presenter = UIViewController()

        var receivedFailures: [ShellMediaPickResult] = []
        let grid = ShellAttachmentGrid(
            rules: .mixed(maxTotal: 3, maxVideoDuration: 60),
            picker: picker
        )
        grid.onAcquisitionFailure = { result in
            receivedFailures.append(result)
        }

        driver.nextPhotoOutcome = .permissionDenied(.camera)
        _ = await grid.addByPhotoCapture(from: presenter)

        driver.nextVideoOutcome = .hardwareUnavailable(.microphone)
        _ = await grid.addByVideoCapture(from: presenter)

        driver.nextVideoOutcome = .interrupted("来电中断录制")
        _ = await grid.addByVideoCapture(from: presenter)

        XCTAssertEqual(receivedFailures, [
            .permissionDenied(.camera),
            .hardwareUnavailable(.microphone),
            .interrupted("来电中断录制")
        ])

        // 验证局部自定义插槽被调用
        var customAddBuilt = false
        grid.customAddTileBuilder = {
            customAddBuilt = true
            return ShellLabel(style: .caption)
        }
        XCTAssertTrue(customAddBuilt)
    }
}
