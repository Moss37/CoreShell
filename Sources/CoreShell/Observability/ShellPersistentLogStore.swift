import Foundation
import UIKit

/// 持久化日志上传结果
public struct ShellLogUploadResult: Equatable, Sendable {
    public let uploadedFileName: String
    public let byteSize: Int64
    public let statusCode: Int
    public let responseBody: String?
    public let uploadedAt: Date

    public init(
        uploadedFileName: String,
        byteSize: Int64,
        statusCode: Int,
        responseBody: String? = nil,
        uploadedAt: Date = Date()
    ) {
        self.uploadedFileName = uploadedFileName
        self.byteSize = byteSize
        self.statusCode = statusCode
        self.responseBody = responseBody
        self.uploadedAt = uploadedAt
    }
}

/// 沙盒永久持久化日志仓库（按天分片落盘至 Application Support/CoreShellLogs，排除 iCloud 备份，敏感日志自动脱敏）
public actor ShellPersistentLogStore {
    public static let shared = ShellPersistentLogStore()

    public nonisolated let directoryURL: URL
    private let fileManager = FileManager.default
    private let dayFormatter: DateFormatter
    private let timestampFormatter: DateFormatter

    public init(directoryName: String = ShellConstants.Storage.defaultLogDirectory, baseDirectory: URL? = nil) {
        let fm = FileManager.default
        let root: URL
        if let baseDirectory {
            root = baseDirectory
        } else if let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            root = appSupport
        } else {
            root = fm.temporaryDirectory
        }

        let dir = root.appendingPathComponent(directoryName, isDirectory: true)
        self.directoryURL = dir

        let dayFmt = DateFormatter()
        dayFmt.locale = Locale(identifier: ShellConstants.Storage.posixLocaleID)
        dayFmt.dateFormat = ShellConstants.Storage.logDayFormat
        self.dayFormatter = dayFmt

        let tsFmt = DateFormatter()
        tsFmt.locale = Locale(identifier: ShellConstants.Storage.posixLocaleID)
        tsFmt.dateFormat = ShellConstants.Storage.logTimestampFormat
        self.timestampFormatter = tsFmt

        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableDir = dir
        try? mutableDir.setResourceValues(values)
    }

    public func isExcludedFromBackup() -> Bool {
        (try? directoryURL.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup).orFalse
    }

    /// 追加一条日志到当日沙盒日志文件（进程重启后永久保留）
    public func append(
        level: ShellLogLevel,
        category: String,
        message: String,
        isSensitive: Bool = false,
        timestamp: Date = Date()
    ) {
        guard level != .none else { return }
        ensureDirectoryExists()

        let safeMessage = isSensitive ? ShellConstants.UI.redactedPlaceholder : message
        let levelTag: String
        switch level {
        case .debug: levelTag = "DEBUG"
        case .info: levelTag = "INFO"
        case .warning: levelTag = "WARN"
        case .error: levelTag = "ERROR"
        case .none: levelTag = "NONE"
        }

        let line = "[\(timestampFormatter.string(from: timestamp))] [\(levelTag)] [\(category)] \(safeMessage)\n"
        guard let data = line.data(using: .utf8) else { return }

        let fileURL = logFileURL(for: timestamp)
        if !fileManager.fileExists(atPath: fileURL.path) {
            fileManager.createFile(atPath: fileURL.path, contents: data)
            return
        }

        if let handle = try? FileHandle(forWritingTo: fileURL) {
            defer { try? handle.close() }
            do {
                try handle.seekToEnd()
                try handle.write(contentsOf: data)
            } catch {
                // 回退写入，避免极端句柄错误丢日志
                if var existing = try? Data(contentsOf: fileURL) {
                    existing.append(data)
                    try? existing.write(to: fileURL, options: .atomic)
                }
            }
        }
    }

    /// 列出沙盒中所有已持久化日志文件（按文件名倒序，最新日期在前）
    public func logFiles() -> [URL] {
        guard let urls = try? fileManager.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return urls
            .filter { $0.pathExtension.lowercased() == "log" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    /// 计算所有持久化日志占用的总字节数
    public func totalStorageBytes() -> Int64 {
        var total: Int64 = 0
        for file in logFiles() {
            let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize).orZero
            total += Int64(size)
        }
        return total
    }

    /// 读取指定日志文件内容
    public func readLog(at fileURL: URL) -> String {
        guard let data = try? Data(contentsOf: fileURL),
              let text = String(data: data, encoding: .utf8) else {
            return ""
        }
        return text
    }

    /// 读取合并后的全部历史日志文本（可选限制最大读取字节数，保留最新尾部内容）
    public func readAllLogs(maxBytes: Int? = nil) -> String {
        let files = logFiles().reversed() // 按时间正序拼接
        var combined = Data()
        for file in files {
            guard let data = try? Data(contentsOf: file) else { continue }
            combined.append(data)
        }
        if let maxBytes, maxBytes > 0, combined.count > maxBytes {
            combined = Data(combined.suffix(maxBytes))
        }
        return String(data: combined, encoding: .utf8).orEmpty
    }

    /// 将所有历史日志文件合并导出为一个临时上传文件（调用方上传后可删除）
    public func exportCombinedLogFile(fileNamePrefix: String = "coreshell-logs") throws -> URL {
        let files = logFiles().reversed()
        guard !files.isEmpty else {
            throw ShellError.unknown("沙盒中暂无可上传的日志文件")
        }

        let exportName = "\(fileNamePrefix)-\(dayFormatter.string(from: Date()))-\(UUID().uuidString.prefix(8)).log"
        let exportURL = fileManager.temporaryDirectory.appendingPathComponent(exportName)
        var combined = Data()
        for file in files {
            let header = Data("\n===== \(file.lastPathComponent) =====\n".utf8)
            combined.append(header)
            if let data = try? Data(contentsOf: file) {
                combined.append(data)
            }
        }
        try combined.write(to: exportURL, options: .atomic)
        return exportURL
    }

    /// 显式清空全部沙盒日志文件
    public func clearAllLogs() {
        for file in logFiles() {
            try? fileManager.removeItem(at: file)
        }
    }

    private func ensureDirectoryExists() {
        if !fileManager.fileExists(atPath: directoryURL.path) {
            try? fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        }
    }

    private func logFileURL(for date: Date) -> URL {
        directoryURL.appendingPathComponent("coreshell-\(dayFormatter.string(from: date)).log")
    }
}

/// 日志手动上传服务（支持 multipart/form-data 上传合并日志或单文件，并允许预配置默认上传地址）
public actor ShellLogUploader {
    public static let shared = ShellLogUploader()

    private let store: ShellPersistentLogStore
    private let session: URLSession
    private var defaultEndpointURL: URL?
    private var defaultHeaders: [String: String] = [:]

    public init(
        store: ShellPersistentLogStore = .shared,
        session: URLSession = .shared
    ) {
        self.store = store
        self.session = session
    }

    /// 预配置默认日志上传地址与请求头（如鉴权 Token / AppKey）
    public func configure(endpointURL: URL, headers: [String: String] = [:]) {
        self.defaultEndpointURL = endpointURL
        self.defaultHeaders = headers
    }

    public func configuredEndpointURL() -> URL? {
        defaultEndpointURL
    }

    /// 手动上传沙盒中所有已持久化日志（自动合并为单个 .log 文件通过 multipart/form-data 上传）
    public func uploadAllLogs(
        to endpointURL: URL? = nil,
        headers: [String: String] = [:],
        extraMetadata: [String: String] = [:]
    ) async throws -> ShellLogUploadResult {
        guard let targetURL = endpointURL.orOptional(defaultEndpointURL) else {
            throw ShellError.unknown("未配置日志上传地址，请传入 endpointURL 或先调用 configure(endpointURL:)")
        }
        let exportedURL = try await store.exportCombinedLogFile()
        defer { try? FileManager.default.removeItem(at: exportedURL) }
        return try await upload(
            fileURL: exportedURL,
            to: targetURL,
            headers: headers,
            extraMetadata: extraMetadata
        )
    }

    /// 手动上传指定单个日志文件
    public func upload(
        fileURL: URL,
        to endpointURL: URL? = nil,
        headers: [String: String] = [:],
        extraMetadata: [String: String] = [:]
    ) async throws -> ShellLogUploadResult {
        guard let targetURL = endpointURL.orOptional(defaultEndpointURL) else {
            throw ShellError.unknown("未配置日志上传地址")
        }
        let fileData: Data
        do {
            fileData = try Data(contentsOf: fileURL)
        } catch {
            throw ShellError.unknown("读取待上传日志文件失败：\(error.localizedDescription)")
        }

        let boundary = "Boundary-CoreShellLog-\(UUID().uuidString)"
        var request = URLRequest(url: targetURL, timeoutInterval: ShellConstants.Network.defaultUploadTimeout)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        for (k, v) in defaultHeaders {
            request.setValue(v, forHTTPHeaderField: k)
        }
        for (k, v) in headers {
            request.setValue(v, forHTTPHeaderField: k)
        }

        var metadata = await Self.defaultDeviceMetadata()
        for (k, v) in extraMetadata {
            metadata[k] = v
        }

        let body = Self.makeMultipartBody(
            boundary: boundary,
            fileName: fileURL.lastPathComponent,
            fileData: fileData,
            fields: metadata
        )
        request.httpBody = body

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw ShellError.from(error)
        }

        guard let http = response as? HTTPURLResponse else {
            throw ShellError.unknown("日志上传收到无效 HTTP 响应")
        }

        guard (200..<300).contains(http.statusCode) else {
            throw ShellError.server(statusCode: http.statusCode)
        }

        return ShellLogUploadResult(
            uploadedFileName: fileURL.lastPathComponent,
            byteSize: Int64(fileData.count),
            statusCode: http.statusCode,
            responseBody: String(data: data, encoding: .utf8)
        )
    }

    private static func defaultDeviceMetadata() async -> [String: String] {
        let osVersion = await MainActor.run { UIDevice.current.systemVersion }
        let model = await MainActor.run { UIDevice.current.model }
        return [
            "bundleId": (Bundle.main.bundleIdentifier).or("unknown"),
            "appVersion": Bundle.main.shell.shortVersion(),
            "buildVersion": Bundle.main.shell.buildVersion(),
            "osVersion": osVersion,
            "deviceModel": model
        ]
    }

    private static func makeMultipartBody(
        boundary: String,
        fileName: String,
        fileData: Data,
        fields: [String: String]
    ) -> Data {
        var body = Data()
        for key in fields.keys.sorted() {
            if let value = fields[key] {
                body.append(Data("--\(boundary)\r\n".utf8))
                body.append(Data("Content-Disposition: form-data; name=\"\(key)\"\r\n\r\n".utf8))
                body.append(Data("\(value)\r\n".utf8))
            }
        }
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"\(fileName)\"\r\n".utf8))
        body.append(Data("Content-Type: text/plain; charset=utf-8\r\n\r\n".utf8))
        body.append(fileData)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return body
    }
}
