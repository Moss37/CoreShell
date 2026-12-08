import CoreShell
import Foundation
import Network
import UIKit

// MARK: - Native Signing Engine Protocol (可无缝挂载原生 zsign / ecsign C++ 二进制引擎)

public struct CodesignOptions: Sendable {
    public let bundleName: String
    public let bundleIdentifier: String
    public let bundleVersion: String
    public let outputFileName: String
    public let installAfterSign: Bool
    public let customIconData: Data?
    public let iconWatermarkBadge: String?

    public init(
        bundleName: String,
        bundleIdentifier: String,
        bundleVersion: String,
        outputFileName: String,
        installAfterSign: Bool = false,
        customIconData: Data? = nil,
        iconWatermarkBadge: String? = nil
    ) {
        self.bundleName = bundleName
        self.bundleIdentifier = bundleIdentifier
        self.bundleVersion = bundleVersion
        self.outputFileName = outputFileName
        self.installAfterSign = installAfterSign
        self.customIconData = customIconData
        self.iconWatermarkBadge = iconWatermarkBadge
    }
}

public protocol NativeSigningEngine: Sendable {
    func sign(
        app: ApplicationFileItem,
        certificate: CertificateFileItem?,
        provision: ProvisionFileItem?,
        password: String,
        options: CodesignOptions
    ) async throws
}

/// 默认签名执行器（真机可替换为桥接 zsign/ecsign 的实现）
public struct DefaultSigningEngine: NativeSigningEngine {
    public init() {}

    public func sign(
        app: ApplicationFileItem,
        certificate: CertificateFileItem?,
        provision: ProvisionFileItem?,
        password: String,
        options: CodesignOptions
    ) async throws {
        try await Task.sleep(nanoseconds: 150_000_000)
    }
}

// MARK: - OTA Plist Manifest & Gitee API (基于 CoreShellNetwork)

public struct GiteeContentResponse: Codable, Sendable {
    public struct ContentInfo: Codable, Sendable {
        public let path: String?
    }
    public let content: ContentInfo?
}

public struct GiteePlistUploadEndpoint: ShellEndpoint {
    public let owner: String
    public let repo: String
    public let remotePath: String
    public let accessToken: String
    public let base64Content: String

    public var path: String {
        "/api/v5/repos/\(owner)/\(repo)/contents/\(remotePath)"
    }
    public var method: ShellHTTPMethod { .post }
    public var headers: [String: String] { ["Content-Type": "application/json"] }
    public var bodyData: Data? {
        let payload: [String: String] = [
            "access_token": accessToken,
            "content": base64Content,
            "message": "Add \(remotePath)"
        ]
        return try? JSONSerialization.data(withJSONObject: payload)
    }
}

// MARK: - CodesignService

public actor CodesignService {
    public let paths: WorkspacePaths
    private let appService: ApplicationService
    private let certService: CertificateService
    private let signingEngine: any NativeSigningEngine
    private let network: any ShellNetworkClient

    public init(
        paths: WorkspacePaths,
        appService: ApplicationService,
        certService: CertificateService,
        signingEngine: any NativeSigningEngine = DefaultSigningEngine(),
        network: any ShellNetworkClient = Shell.network
    ) {
        self.paths = paths
        self.appService = appService
        self.certService = certService
        self.signingEngine = signingEngine
        self.network = network
    }

    private struct OTAManifest: Encodable {
        struct Item: Encodable {
            struct Asset: Encodable {
                let kind: String
                let url: String
            }
            struct Metadata: Encodable {
                let bundleIdentifier: String
                let bundleVersion: String
                let kind: String
                let title: String

                enum CodingKeys: String, CodingKey {
                    case bundleIdentifier = "bundle-identifier"
                    case bundleVersion = "bundle-version"
                    case kind
                    case title
                }
            }
            let assets: [Asset]
            let metadata: Metadata
        }
        let items: [Item]
    }

    public func performSign(app: ApplicationFileItem, options: CodesignOptions) async throws -> ApplicationFileItem {
        let cert = await certService.selectedCertificate
        let prov: ProvisionFileItem? = if let cert {
            await certService.matchingProvision(for: cert)
        } else {
            nil
        }
        let pwd: String = if let cert {
            await certService.password(forCertificateFileName: cert.fileName)
        } else {
            ""
        }

        var sanitizedIconPNG: Data?
        if let rawIcon = options.customIconData {
            let watermark: ShellImageWatermark? = options.iconWatermarkBadge?.nonEmpty.map {
                .text(
                    $0,
                    fontSize: 18,
                    color: .white,
                    position: .bottomRight,
                    inset: 10
                )
            }
            guard let iconTransform = ShellImageTransform(
                width: 180,
                height: 180,
                resize: .centerCrop,
                backgroundColor: .white,
                watermark: watermark
            ) else {
                throw ShellImageProcessor.ProcessingError.invalidImage
            }
            sanitizedIconPNG = try await ShellImageProcessor.encode(
                rawIcon,
                transform: iconTransform,
                format: .png,
                stripMetadata: true
            )
        }

        try await signingEngine.sign(
            app: app,
            certificate: cert,
            provision: prov,
            password: pwd,
            options: options
        )

        return try await appService.registerSignedOutput(
            from: app,
            outputFileName: options.outputFileName,
            bundleName: options.bundleName,
            bundleIdentifier: options.bundleIdentifier,
            bundleVersion: options.bundleVersion,
            certificateName: (cert?.certificate.commonName).nonEmpty(or: CodesignConstants.Defaults.certificateName),
            sanitizedIconPNGData: sanitizedIconPNG
        )
    }

    /// 生成标准 iOS OTA 安装描述 plist 并返回 (base64, fileName, localURL)
    public func generateOTAManifest(for app: ApplicationFileItem, localPort: UInt16 = CodesignConstants.Server.defaultPort) throws -> (base64: String, fileName: String, fileURL: URL) {
        paths.ensureDirectoriesExist()
        let timestamp = Int(Date().timeIntervalSince1970)
        let fileName = "\(app.dirName)_\(timestamp).\(CodesignConstants.Extension.plist)"
        let fileURL = paths.installURL.appendingPathComponent(fileName)

        let relativeIPAPath = "\(CodesignConstants.Directory.applications)/\(CodesignConstants.Directory.signedApps)/\(app.dirName)/\(app.fileName)"
        let ipaURLString = CodesignConstants.Server.localFileURLString(port: localPort, relativePath: relativeIPAPath)
        let manifest = OTAManifest(items: [
            .init(
                assets: [.init(kind: CodesignConstants.Server.otaAssetKindSoftwarePackage, url: ipaURLString)],
                metadata: .init(
                    bundleIdentifier: app.bundleIdentifier,
                    bundleVersion: app.bundleVersion,
                    kind: CodesignConstants.Server.otaMetadataKindSoftware,
                    title: app.bundleName
                )
            )
        ])

        let encoder = PropertyListEncoder()
        encoder.outputFormat = .xml
        let data = try encoder.encode(manifest)
        try data.write(to: fileURL, options: .atomic)
        return (data.base64EncodedString(), fileName, fileURL)
    }

    public func buildInstallURL(manifestHTTPSURL: String) -> URL? {
        URL(string: "\(CodesignConstants.Server.otaInstallSchemePrefix)\(manifestHTTPSURL)")
    }

    /// 生成 OTA 安装 Manifest 并同步渲染高清二维码（若应用含签名图标，自动提取安全深色主色调并将图标嵌入二维码中心）
    public func generateOTAInstallQRCode(
        for app: ApplicationFileItem,
        localPort: UInt16 = CodesignConstants.Server.defaultPort,
        sizePixels: Int = 420
    ) async throws -> (installURL: URL, manifestFileName: String, qrImage: UIImage, qrPNGData: Data) {
        let manifest = try generateOTAManifest(for: app, localPort: localPort)
        let manifestHTTPURL = CodesignConstants.Server.localFileURLString(
            port: localPort,
            relativePath: "\(CodesignConstants.Directory.install)/\(manifest.fileName)"
        )
        guard let installURL = buildInstallURL(manifestHTTPSURL: manifestHTTPURL) else {
            throw ShellBarcodeError.emptyPayload
        }

        let logoData: Data? = app.iconPath.flatMap { try? Data(contentsOf: URL(fileURLWithPath: $0)) }
        var qrForeground = ShellRGBAColor(red: 20, green: 36, blue: 72, alpha: 255)
        if let logoData, let dominant = try? await ShellImageProcessor.dominantColor(from: logoData) {
            // 确保二维码前景色具备足够对比度（避免浅色图标导致白底无法识别）
            let luminance = 0.2126 * Double(dominant.red) + 0.7152 * Double(dominant.green) + 0.0722 * Double(dominant.blue)
            if dominant.alpha >= 200, luminance < 140 {
                qrForeground = dominant
            }
        }

        let pngData = try await ShellBarcodeProcessor.generateQRCodePNGData(
            payload: installURL.absoluteString,
            sizePixels: sizePixels,
            correctionLevel: .high,
            foreground: qrForeground,
            background: .white,
            centerLogoData: logoData
        )
        guard let qrImage = UIImage(data: pngData) else {
            throw ShellBarcodeError.generationFailed
        }
        return (installURL, manifest.fileName, qrImage, pngData)
    }
}

// MARK: - 轻量本地静态文件 HTTP 服务（基于 Apple Network.framework，替代 CocoaHTTPServer）

public final class LocalHTTPServer: @unchecked Sendable {
    private let port: UInt16
    private let documentRoot: URL
    private let queue = DispatchQueue(label: CodesignConstants.App.httpServerQueueLabel)
    private var listener: NWListener?

    public init(port: UInt16 = CodesignConstants.Server.defaultPort, documentRoot: URL) {
        self.port = port
        self.documentRoot = documentRoot
    }

    public func start() {
        guard listener == nil, let nwPort = NWEndpoint.Port(rawValue: port) else { return }
        do {
            let listener = try NWListener(using: .tcp, on: nwPort)
            listener.newConnectionHandler = { [weak self] connection in
                self?.handle(connection)
            }
            listener.start(queue: queue)
            self.listener = listener
            Shell.log.info("LocalHTTPServer started on http://\(CodesignConstants.Server.host):\(port)", category: CodesignConstants.App.httpServerLogCategory)
        } catch {
            Shell.log.error("LocalHTTPServer failed to start: \(error.localizedDescription)", category: CodesignConstants.App.httpServerLogCategory)
        }
    }

    public func stop() {
        listener?.cancel()
        listener = nil
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, _, _ in
            guard let self, let data, let requestText = String(data: data, encoding: .utf8) else {
                connection.cancel()
                return
            }
            let firstLine = requestText.components(separatedBy: "\r\n").first.orEmpty
            let parts = firstLine.split(separator: " ")
            let rawPath = parts.count >= 2 ? String(parts[1]) : "/"
            let cleanPath = (rawPath.removingPercentEncoding?.trimmingCharacters(in: CharacterSet(charactersIn: "/"))).orEmpty
            let targetURL = self.documentRoot.appendingPathComponent(cleanPath).standardizedFileURL

            // 防止目录穿越攻击
            guard targetURL.path.hasPrefix(self.documentRoot.standardizedFileURL.path),
                  let fileData = try? Data(contentsOf: targetURL) else {
                self.sendResponse(status: "404 Not Found", contentType: CodesignConstants.MIME.plainText, body: Data("Not Found".utf8), on: connection)
                return
            }

            let contentType = Self.mimeType(for: targetURL.pathExtension.lowercased())
            self.sendResponse(status: "200 OK", contentType: contentType, body: fileData, on: connection)
        }
    }

    private func sendResponse(status: String, contentType: String, body: Data, on connection: NWConnection) {
        let header = "HTTP/1.1 \(status)\r\nContent-Length: \(body.count)\r\nContent-Type: \(contentType)\r\nConnection: close\r\n\r\n"
        var response = Data(header.utf8)
        response.append(body)
        connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
    }

    private static func mimeType(for ext: String) -> String {
        switch ext {
        case CodesignConstants.Extension.plist, CodesignConstants.Extension.xml:
            return CodesignConstants.MIME.xml
        case CodesignConstants.Extension.mobileconfig:
            return CodesignConstants.MIME.mobileconfig
        case CodesignConstants.Extension.json:
            return CodesignConstants.MIME.json
        default:
            return CodesignConstants.MIME.octetStream
        }
    }
}

// MARK: - DownloadService (Backed by CoreShell ShellTransferService)

@MainActor
public final class DownloadService {
    public typealias PackageImporter = @Sendable (URL) async throws -> ApplicationFileItem
    public static let tasksDidChangeNotification = Notification.Name(CodesignConstants.NotificationName.downloadTasksDidChange)

    private let appService: ApplicationService
    private let transferService: any ShellTransferService
    private let hud: any ShellHUDProtocol
    private let packageImporter: PackageImporter

    private var observationTask: Task<Void, Never>?
    private var isObservationSubscribed = false
    private var subscriptionReadyWaiters: [CheckedContinuation<Void, Never>] = []

    private var inFlightImportKeys: Set<String> = []
    private var completedImportPathsByKey: [String: String] = [:]
    private var failedImportsByKey: [String: (localPath: String, message: String)] = [:]
    private var notifiedCompletionKeys: Set<String> = []

    private var listSubscribers: [UUID: AsyncStream<[DownloadTaskItem]>.Continuation] = [:]
    private var itemSubscribers: [String: [UUID: AsyncStream<DownloadTaskItem>.Continuation]] = [:]

    public private(set) var tasks: [DownloadTaskItem] = []

    public init(
        appService: ApplicationService,
        transferService: any ShellTransferService = Shell.transfers,
        hud: any ShellHUDProtocol = Shell.hud,
        packageImporter: PackageImporter? = nil
    ) {
        self.appService = appService
        self.transferService = transferService
        self.hud = hud
        self.packageImporter = packageImporter ?? { [appService] packageURL in
            try await appService.importIPA(from: packageURL)
        }
        startObservingTransferService()
    }

    deinit {
        observationTask?.cancel()
    }

    /// 供页面订阅完整任务列表快照流（连接时立即推送当前快照，离开页面取消订阅不中断底层传输）
    public func taskUpdates() -> AsyncStream<[DownloadTaskItem]> {
        let subscriberID = UUID()
        let currentSnapshot = tasks
        return AsyncStream(bufferingPolicy: .bufferingNewest(32)) { continuation in
            continuation.yield(currentSnapshot)
            listSubscribers[subscriberID] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.listSubscribers.removeValue(forKey: subscriberID)
                }
            }
        }
    }

    /// 订阅指定任务 ID 的状态流（覆盖网络传输、已下载、导入中、导入失败与导入完成全阶段）
    public func updates(for id: String) -> AsyncStream<DownloadTaskItem> {
        let subscriberID = UUID()
        let currentItem = tasks.first(where: { $0.id == id })
        return AsyncStream(bufferingPolicy: .bufferingNewest(32)) { continuation in
            if let currentItem {
                continuation.yield(currentItem)
            }
            itemSubscribers[id, default: [:]][subscriberID] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.itemSubscribers[id]?.removeValue(forKey: subscriberID)
                    if self?.itemSubscribers[id]?.isEmpty == true {
                        self?.itemSubscribers.removeValue(forKey: id)
                    }
                }
            }
        }
    }

    /// 主动与底层 `ShellTransferService` 同步一次全量快照
    public func refreshFromTransferService() async {
        await ensureObservationSubscribed()
        let snapshots = await transferService.allTasks()
        for snapshot in snapshots.reversed() {
            await applyTransferSnapshot(snapshot)
        }
    }

    public func enqueueDownload(
        name: String,
        url: URL,
        integrity: ShellTransferIntegrity? = nil
    ) {
        Task { @MainActor [weak self] in
            _ = await self?.enqueueDownloadAndWait(name: name, url: url, integrity: integrity)
        }
    }

    @discardableResult
    public func enqueueDownloadAndWait(
        name: String,
        url: URL,
        integrity: ShellTransferIntegrity? = nil
    ) async -> String {
        await ensureObservationSubscribed()
        let destinationURL = makeDestinationURL(name: name, url: url)
        let request = ShellTransferRequest(
            sourceURL: url,
            destinationURL: destinationURL,
            displayName: name,
            deduplicationKey: destinationURL.standardizedFileURL.path,
            integrity: integrity
        )
        let snapshot = await transferService.enqueue(request)
        await applyTransferSnapshot(snapshot)
        return snapshot.id.rawValue
    }

    /// 从包含二维码的图片二进制中识别全部 HTTP/HTTPS IPA 下载链接并自动入队传输
    @discardableResult
    public func enqueueDownloadsFromQRCodeImage(_ imageData: Data) async throws -> [String] {
        let payloads = try await ShellBarcodeProcessor.detectQRCodes(in: imageData)
        var enqueuedIDs: [String] = []
        for raw in payloads {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URL(string: trimmed),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" else {
                continue
            }
            let baseName = url.deletingPathExtension().lastPathComponent
            let resolvedName = baseName.nonEmpty ?? CodesignConstants.Defaults.remoteDownloadFallbackName
            let taskID = await enqueueDownloadAndWait(name: resolvedName, url: url)
            enqueuedIDs.append(taskID)
        }
        return enqueuedIDs
    }

    public func cancelDownload(id: String) async {
        await ensureObservationSubscribed()
        let transferID = ShellTransferID(rawValue: id)
        if let snapshot = await transferService.cancel(id: transferID) {
            await applyTransferSnapshot(snapshot)
        }
    }

    /// 智能重试入口：
    /// - 若文件已下载成功但处于 `.importFailed` 且本地文件仍在，仅重新执行本地导入（0 次网络请求）
    /// - 若属于网络/校验失败或已取消，委托 `ShellTransferService` 重新下载
    public func retryDownload(id: String) async {
        await ensureObservationSubscribed()
        if let current = tasks.first(where: { $0.id == id }), current.status.isImportOnlyRetry {
            await retryImport(id: id)
            return
        }
        let transferID = ShellTransferID(rawValue: id)
        if let snapshot = await transferService.retry(id: transferID) {
            await applyTransferSnapshot(snapshot)
        }
    }

    /// 仅重试下载后导入步骤；若本地已下载文件完好则不触发任何网络请求，若本地文件已丢失则自动回退到重新下载
    public func retryImport(id: String) async {
        await ensureObservationSubscribed()
        let transferID = ShellTransferID(rawValue: id)
        guard let snapshot = await transferService.task(id: transferID) else { return }

        if case let .succeeded(destinationURL, _) = snapshot.state,
           FileManager.default.fileExists(atPath: destinationURL.path) {
            let key = Self.attemptKey(for: snapshot)
            failedImportsByKey.removeValue(forKey: key)
            await performPostDownloadImport(
                snapshot: snapshot,
                destinationURL: destinationURL,
                attemptKey: key
            )
            return
        }

        if let retried = await transferService.retry(id: transferID) {
            await applyTransferSnapshot(retried)
        }
    }

    private func ensureObservationSubscribed() async {
        if isObservationSubscribed { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            if isObservationSubscribed {
                continuation.resume()
            } else {
                subscriptionReadyWaiters.append(continuation)
            }
        }
    }

    private func markObservationSubscribed() {
        guard !isObservationSubscribed else { return }
        isObservationSubscribed = true
        let waiters = subscriptionReadyWaiters
        subscriptionReadyWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }

    private func startObservingTransferService() {
        observationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let stream = await self.transferService.updates()
            self.markObservationSubscribed()

            let existingSnapshots = await self.transferService.allTasks()
            for snapshot in existingSnapshots.reversed() {
                await self.applyTransferSnapshot(snapshot)
            }

            for await snapshot in stream {
                guard !Task.isCancelled else { break }
                await self.applyTransferSnapshot(snapshot)
            }
        }
    }

    private func makeDestinationURL(name: String, url: URL) -> URL {
        let downloadsDir = appService.paths.downloadsURL
        try? FileManager.default.createDirectory(at: downloadsDir, withIntermediateDirectories: true)

        let ext = url.pathExtension.lowercased()
        let rawFileName: String
        if TrollStoreConstants.supportedPackageExtensions.contains(ext), !url.lastPathComponent.isEmpty {
            rawFileName = url.lastPathComponent
        } else {
            let safeBase = name.replacingOccurrences(
                of: "[^A-Za-z0-9._-]",
                with: "_",
                options: .regularExpression
            ).nonEmpty ?? CodesignConstants.Defaults.remoteDownloadFallbackName
            rawFileName = "\(safeBase).\(CodesignConstants.Extension.ipa)"
        }
        return downloadsDir.appendingPathComponent(rawFileName)
    }

    private func applyTransferSnapshot(_ snapshot: ShellTransferSnapshot) async {
        switch snapshot.state {
        case .queued:
            upsertItem(snapshot: snapshot, status: .queued)

        case let .running(progress):
            upsertItem(
                snapshot: snapshot,
                status: .downloading(
                    progress: progress.fractionCompleted,
                    bytesTransferred: progress.bytesTransferred,
                    totalBytes: progress.totalBytes
                )
            )

        case .cancelled:
            upsertItem(snapshot: snapshot, status: .cancelled)

        case let .failed(error):
            upsertItem(snapshot: snapshot, status: .failed(message: error.localizedDescription))

        case let .succeeded(destinationURL, _):
            let key = Self.attemptKey(for: snapshot)
            if let completedPath = completedImportPathsByKey[key] {
                upsertItem(snapshot: snapshot, status: .completed(localPath: completedPath))
                return
            }
            if let failedImport = failedImportsByKey[key] {
                upsertItem(
                    snapshot: snapshot,
                    status: .importFailed(localPath: failedImport.localPath, message: failedImport.message)
                )
                return
            }
            if inFlightImportKeys.contains(key) {
                return
            }
            await performPostDownloadImport(
                snapshot: snapshot,
                destinationURL: destinationURL,
                attemptKey: key
            )
        }
    }

    private func performPostDownloadImport(
        snapshot: ShellTransferSnapshot,
        destinationURL: URL,
        attemptKey: String
    ) async {
        guard !inFlightImportKeys.contains(attemptKey) else { return }
        if let completedPath = completedImportPathsByKey[attemptKey] {
            upsertItem(snapshot: snapshot, status: .completed(localPath: completedPath))
            return
        }

        inFlightImportKeys.insert(attemptKey)
        defer { inFlightImportKeys.remove(attemptKey) }

        let localPath = destinationURL.path
        upsertItem(snapshot: snapshot, status: .downloaded(localPath: localPath))
        upsertItem(snapshot: snapshot, status: .importing(localPath: localPath))

        do {
            let imported = try await packageImporter(destinationURL)
            completedImportPathsByKey[attemptKey] = imported.filePath
            failedImportsByKey.removeValue(forKey: attemptKey)
            upsertItem(snapshot: snapshot, status: .completed(localPath: imported.filePath))

            if notifiedCompletionKeys.insert(attemptKey).inserted {
                hud.toast("\(snapshot.displayName) 已下载并导入未签名列表", style: .success)
            }
        } catch {
            let message = error.localizedDescription
            failedImportsByKey[attemptKey] = (localPath: localPath, message: message)
            upsertItem(
                snapshot: snapshot,
                status: .importFailed(localPath: localPath, message: message)
            )
        }
    }

    private static func attemptKey(for snapshot: ShellTransferSnapshot) -> String {
        "\(snapshot.id.rawValue)#\(snapshot.attemptCount)"
    }

    private func upsertItem(snapshot: ShellTransferSnapshot, status: DownloadTaskItem.Status) {
        let item = DownloadTaskItem(
            id: snapshot.id.rawValue,
            name: snapshot.displayName,
            sourceURL: snapshot.sourceURL,
            destinationURL: snapshot.destinationURL,
            status: status
        )
        if let existingIndex = tasks.firstIndex(where: { $0.id == item.id }) {
            guard tasks[existingIndex] != item else { return }
            tasks[existingIndex] = item
        } else {
            tasks.insert(item, at: 0)
        }
        notifyChange(updatedItem: item)
    }

    private func notifyChange(updatedItem: DownloadTaskItem) {
        let current = tasks
        for continuation in listSubscribers.values {
            continuation.yield(current)
        }
        if let continuations = itemSubscribers[updatedItem.id] {
            for continuation in continuations.values {
                continuation.yield(updatedItem)
            }
        }
        NotificationCenter.default.post(name: Self.tasksDidChangeNotification, object: nil)
    }
}
