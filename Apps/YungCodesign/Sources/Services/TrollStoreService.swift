import CoreShell
import Darwin
import Foundation
import UIKit

// MARK: - TrollStore 官方常量与路径规范（严格对齐 opa334/TrollStore Shared/TSUtil.h & TSUtil.m）

public enum TrollStoreConstants {
    public static let bundleContainersRoot = "/var/containers/Bundle/Application"
    public static let activeMarker = "_TrollStore"
    public static let liteMarker = "_TrollStoreLite"
    public static let persistenceHelperMarker = ".TrollStorePersistenceHelper"

    public static let trollStoreBundleID = "com.opa334.TrollStore"
    public static let trollStoreLiteBundleID = "com.opa334.TrollStoreLite"
    public static let excludedAppBundleNames: Set<String> = ["TrollStore.app", "TrollStoreLite.app"]

    public static let helperBinaryName = "trollstorehelper"
    public static let urlScheme = "apple-magnifier"
    public static let iconsCachePath = "/var/containers/Shared/SystemGroup/systemgroup.com.apple.lsd.iconscache/Library/Caches/com.apple.IconsCache"
    public static let supportedPackageExtensions: Set<String> = ["ipa", "tipa"]
}

// MARK: - 安装/卸载方式与注册状态（严格对齐 TSApplicationsManager.m & RootHelper/main.m）

public enum TrollStoreInstallMethod: String, CaseIterable, Codable, Sendable {
    /// TrollStore 默认安装方式（installationMethod == 1）
    case custom = "custom"
    /// 系统 installd 安装方式（installationMethod == 0）
    case installd = "installd"
}

public enum TrollStoreUninstallMethod: String, CaseIterable, Codable, Sendable {
    /// TrollStore 默认卸载方式（uninstallationMethod == 0）
    case installd = "installd"
    /// 自定义直接清理卸载方式（uninstallationMethod == 1）
    case custom = "custom"
}

public enum TrollStoreRegistrationState: String, Codable, Sendable {
    case system = "System"
    case user = "User"
}

// MARK: - TrollStore 完整错误码（166–185，严格对齐 TSApplicationsManager.m）

public enum TrollStoreError: Error, Equatable, LocalizedError, Sendable {
    case helperNotFound
    case unsupportedFileExtension(String)
    case invalidInstallURL
    case helperFailed(code: Int, description: String, log: String?)

    public var isNonFatalWarning: Bool {
        if case .helperFailed(let code, _, _) = self {
            return code == 182 || code == 184
        }
        return false
    }

    public var canRetryWithForce: Bool {
        if case .helperFailed(let code, _, _) = self {
            return code == 171
        }
        return false
    }

    public var errorDescription: String? {
        switch self {
        case .helperNotFound:
            return "未检测到 trollstorehelper，请确认设备已安装 TrollStore 或使用 URL Scheme 模式安装。"
        case .unsupportedFileExtension(let ext):
            return "不支持的安装包格式 .\(ext)，TrollStore 仅支持 .ipa / .tipa。"
        case .invalidInstallURL:
            return "无法构造有效的 apple-magnifier:// 安装链接。"
        case .helperFailed(_, let description, _):
            return description
        }
    }

    public static func fromHelperExitCode(_ code: Int, log: String? = nil) -> TrollStoreError {
        let message: String
        switch code {
        case 166: message = "IPA 文件不存在或无法访问 (166)"
        case 167: message = "IPA 文件中不包含有效 .app 应用包 (167)"
        case 168: message = "解压 IPA 文件失败 (168)"
        case 169: message = "解压更新 tar 包失败 (169)"
        case 170: message = "创建应用容器目录失败 (170)"
        case 171: message = "已存在同 Bundle ID 的非 TrollStore 应用，可选择强制安装 (171)"
        case 172: message = "应用包缺少 Info.plist (172)"
        case 173: message = "应用未包含伪造 CoreTrust 签名且未安装 ldid (173)"
        case 174: message = "应用主可执行文件不存在 (174)"
        case 175: message = "应用签名失败：ldid 返回非零状态码 (175)"
        case 176: message = "Info.plist 缺少必要字段 (176)"
        case 177: message = "写入 _TrollStore 标记文件失败 (177)"
        case 178: message = "复制应用包至目标容器失败 (178)"
        case 179: message = "与系统内置应用 Bundle ID 冲突，已阻止安装以防止白苹果 (179)"
        case 180: message = "应用主二进制已加密（未砸壳），无法应用 CoreTrust 绕过 (180)"
        case 181: message = "添加到图标缓存（uicache）失败 (181)"
        case 182: message = "安装成功，但需开启开发者模式后方可运行 (182)"
        case 183: message = "开启开发者模式失败 (183)"
        case 184: message = "安装成功，但附加扩展/插件二进制仍处于加密状态 (184)"
        case 185: message = "应用签名失败：CoreTrust 绕过返回非零状态码 (185)"
        default: message = "trollstorehelper 执行失败，退出码：\(code)"
        }
        return .helperFailed(code: code, description: message, log: log)
    }
}

// MARK: - 已安装的 TrollStore 应用模型

public struct TrollStoreInstalledApp: Identifiable, Hashable, Sendable {
    public var id: String { bundlePath }
    public let bundleID: String
    public let displayName: String
    public let version: String
    public let containerPath: String
    public let bundlePath: String
    public let markerName: String
}

// MARK: - 精确 CLI 命令构造器（严格对齐 RootHelper/main.m）

public enum TrollStoreCommandBuilder {
    public static func installArguments(
        ipaPath: String,
        method: TrollStoreInstallMethod = .custom,
        force: Bool = false,
        skipUICache: Bool = false
    ) -> [String] {
        var args = ["install"]
        if force { args.append("force") }
        args.append(method.rawValue)
        if skipUICache { args.append("skip-uicache") }
        args.append(ipaPath)
        return args
    }

    public static func uninstallByBundleIDArguments(
        bundleID: String,
        method: TrollStoreUninstallMethod = .installd
    ) -> [String] {
        ["uninstall", method.rawValue, bundleID]
    }

    public static func uninstallByPathArguments(
        appBundlePath: String,
        method: TrollStoreUninstallMethod = .installd
    ) -> [String] {
        ["uninstall-path", method.rawValue, appBundlePath]
    }

    public static func refreshArguments(rebuildIconCache: Bool = false) -> [String] {
        [rebuildIconCache ? "refresh-all" : "refresh"]
    }

    public static func enableJITArguments(bundleID: String) -> [String] {
        ["enable-jit", bundleID]
    }

    public static func modifyRegistrationArguments(
        appBundlePath: String,
        state: TrollStoreRegistrationState
    ) -> [String] {
        ["modify-registration", appBundlePath, state.rawValue]
    }
}

// MARK: - URL Scheme 构造器（严格对齐 TSSceneDelegate.m）

public enum TrollStoreURLBuilder {
    public static func installURL(forRemoteOrLocalHTTPURL packageURL: URL) -> URL? {
        var components = URLComponents()
        components.scheme = TrollStoreConstants.urlScheme
        components.host = "install"
        components.queryItems = [
            URLQueryItem(name: "url", value: packageURL.absoluteString)
        ]
        return components.url
    }

    public static func enableJITURL(forBundleID bundleID: String) -> URL? {
        var components = URLComponents()
        components.scheme = TrollStoreConstants.urlScheme
        components.host = "enable-jit"
        components.queryItems = [
            URLQueryItem(name: "bundle-id", value: bundleID)
        ]
        return components.url
    }
}

// MARK: - RootHelper 进程执行协议（真机通过 posix_spawn root persona 执行，测试可 Mock）

public struct TrollStoreExecutionResult: Equatable, Sendable {
    public let exitCode: Int
    public let standardOutput: String
    public let standardError: String

    public init(exitCode: Int, standardOutput: String = "", standardError: String = "") {
        self.exitCode = exitCode
        self.standardOutput = standardOutput
        self.standardError = standardError
    }
}

public protocol TrollStoreProcessExecutor: Sendable {
    func executeRootHelper(at helperPath: String, arguments: [String]) async -> TrollStoreExecutionResult
}

public struct PosixTrollStoreExecutor: TrollStoreProcessExecutor {
    public init() {}

    public func executeRootHelper(at helperPath: String, arguments: [String]) async -> TrollStoreExecutionResult {
        await Task.detached(priority: .userInitiated) {
            Self.spawnProcess(path: helperPath, arguments: arguments)
        }.value
    }

    private static func spawnProcess(path: String, arguments: [String]) -> TrollStoreExecutionResult {
        let argvStrings = [path] + arguments
        let duplicated = argvStrings.map { strdup($0) }
        defer { duplicated.forEach { if let ptr = $0 { free(ptr) } } }

        let cArgs: [UnsafePointer<CChar>?] = duplicated.map { $0.map { UnsafePointer($0) } } + [nil]
        var outPtr: UnsafeMutablePointer<CChar>?
        var errPtr: UnsafeMutablePointer<CChar>?

        let exitCode = cArgs.withUnsafeBufferPointer { buffer in
            Int(ts_spawn_root_helper(path, buffer.baseAddress, &outPtr, &errPtr))
        }

        let stdoutStr = outPtr.map { String(cString: $0) }.orEmpty
        let stderrStr = errPtr.map { String(cString: $0) }.orEmpty
        if let outPtr { free(outPtr) }
        if let errPtr { free(errPtr) }

        return TrollStoreExecutionResult(
            exitCode: exitCode,
            standardOutput: stdoutStr,
            standardError: stderrStr
        )
    }
}

// MARK: - TrollStore 核心服务（支持直接 RootHelper 与 URL Scheme 双模式）

public enum TrollStoreInstallOutcome: Equatable, Sendable {
    case installedDirectly
    case installedWithWarning(TrollStoreError)
    case handedOffViaURLScheme(URL)
}

public actor TrollStoreService {
    private struct BundleInfoPlist: Decodable {
        let bundleID: String?
        let displayName: String?
        let bundleName: String?
        let shortVersion: String?

        enum CodingKeys: String, CodingKey {
            case bundleID = "CFBundleIdentifier"
            case displayName = "CFBundleDisplayName"
            case bundleName = "CFBundleName"
            case shortVersion = "CFBundleShortVersionString"
        }
    }

    public let bundleContainersRoot: String
    public let activeMarker: String
    public let localServerPort: UInt16
    private let workspacePaths: WorkspacePaths
    private let executor: any TrollStoreProcessExecutor
    private let customHelperPath: String?

    public init(
        workspacePaths: WorkspacePaths,
        bundleContainersRoot: String = TrollStoreConstants.bundleContainersRoot,
        activeMarker: String = TrollStoreConstants.activeMarker,
        localServerPort: UInt16 = CodesignConstants.Server.defaultPort,
        executor: any TrollStoreProcessExecutor = PosixTrollStoreExecutor(),
        customHelperPath: String? = nil
    ) {
        self.workspacePaths = workspacePaths
        self.bundleContainersRoot = bundleContainersRoot
        self.activeMarker = activeMarker
        self.localServerPort = localServerPort
        self.executor = executor
        self.customHelperPath = customHelperPath
    }

    /// 严格按 TrollStore 规则定位 trollstorehelper（优先内置 -> /var/containers/Bundle/Application/*/TrollStore.app）
    public func resolveRootHelperPath() -> String? {
        let fm = FileManager.default
        return candidateHelperURLs().first { fm.isExecutableFile(atPath: $0.path) }?.path
    }

    /// 严格按 TSUtil.m `trollStoreInstalledAppBundlePathsInternal` 规则扫描已安装 TrollStore 应用
    public func scanInstalledApps() -> [TrollStoreInstalledApp] {
        let fm = FileManager.default
        let rootURL = URL(fileURLWithPath: bundleContainersRoot, isDirectory: true)
        guard let containers = try? fm.contentsOfDirectory(
            at: rootURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        return containers
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .flatMap { parseInstalledApps(in: $0) }
    }

    /// 构造本地 HTTP URL -> `apple-magnifier://install?url=...` 唤起链接
    public func makeURLSchemeInstallURL(forLocalPackagePath filePath: String) throws -> URL {
        let packageURL = URL(fileURLWithPath: filePath)
        let ext = packageURL.pathExtension.lowercased()
        guard TrollStoreConstants.supportedPackageExtensions.contains(ext) else {
            throw TrollStoreError.unsupportedFileExtension(ext)
        }

        let rootPath = workspacePaths.rootURL.standardizedFileURL.path
        let normalizedFile = packageURL.standardizedFileURL.path
        let relativePath: String
        if normalizedFile.hasPrefix(rootPath) {
            relativePath = String(normalizedFile.dropFirst(rootPath.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        } else {
            relativePath = packageURL.lastPathComponent
        }

        let encodedRelative = relativePath.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed).or(relativePath)
        let localURLString = CodesignConstants.Server.localFileURLString(port: localServerPort, relativePath: encodedRelative)
        guard let localHTTPURL = URL(string: localURLString),
              let schemeURL = TrollStoreURLBuilder.installURL(forRemoteOrLocalHTTPURL: localHTTPURL) else {
            throw TrollStoreError.invalidInstallURL
        }
        return schemeURL
    }

    /// 安装 IPA / TIPA：若具备 trollstorehelper 则直接按官方参数执行，否则自动降级为 apple-magnifier:// 唤起 TrollStore
    public func installPackage(
        at ipaPath: String,
        method: TrollStoreInstallMethod = .custom,
        force: Bool = false,
        skipUICache: Bool = false,
        preferDirectHelper: Bool = true
    ) async throws -> TrollStoreInstallOutcome {
        let ext = URL(fileURLWithPath: ipaPath).pathExtension.lowercased()
        guard TrollStoreConstants.supportedPackageExtensions.contains(ext) else {
            throw TrollStoreError.unsupportedFileExtension(ext)
        }

        if preferDirectHelper, let helperPath = resolveRootHelperPath() {
            let args = TrollStoreCommandBuilder.installArguments(
                ipaPath: ipaPath,
                method: method,
                force: force,
                skipUICache: skipUICache
            )
            let result = await executor.executeRootHelper(at: helperPath, arguments: args)
            if result.exitCode == 0 {
                return .installedDirectly
            }
            let tsError = TrollStoreError.fromHelperExitCode(result.exitCode, log: result.standardError)
            if tsError.isNonFatalWarning {
                return .installedWithWarning(tsError)
            }
            throw tsError
        }

        let schemeURL = try makeURLSchemeInstallURL(forLocalPackagePath: ipaPath)
        return .handedOffViaURLScheme(schemeURL)
    }

    /// 按 Bundle ID 卸载 TrollStore 应用（默认使用 installd，与官方 TSApplicationsManager 一致）
    public func uninstallApp(
        bundleID: String,
        method: TrollStoreUninstallMethod = .installd
    ) async throws {
        try await runHelperCommand(
            TrollStoreCommandBuilder.uninstallByBundleIDArguments(bundleID: bundleID, method: method)
        )
    }

    /// 按 .app 完整路径卸载 TrollStore 应用
    public func uninstallApp(
        bundlePath: String,
        method: TrollStoreUninstallMethod = .installd
    ) async throws {
        try await runHelperCommand(
            TrollStoreCommandBuilder.uninstallByPathArguments(appBundlePath: bundlePath, method: method)
        )
    }

    /// 刷新 TrollStore 应用注册状态（uicache）
    public func refreshAppRegistrations(rebuildAll: Bool = false) async throws {
        try await runHelperCommand(
            TrollStoreCommandBuilder.refreshArguments(rebuildIconCache: rebuildAll)
        )
    }

    /// 修改 TrollStore 应用注册类型（System / User）
    public func modifyRegistration(
        appBundlePath: String,
        to state: TrollStoreRegistrationState
    ) async throws {
        try await runHelperCommand(
            TrollStoreCommandBuilder.modifyRegistrationArguments(appBundlePath: appBundlePath, state: state)
        )
    }

    @MainActor
    public static func isTrollStoreURLSchemeAvailable() -> Bool {
        guard let url = URL(string: "\(TrollStoreConstants.urlScheme)://") else { return false }
        return UIApplication.shared.canOpenURL(url)
    }

    // MARK: - Private Helpers

    private func runHelperCommand(_ arguments: [String]) async throws {
        guard let helperPath = resolveRootHelperPath() else {
            throw TrollStoreError.helperNotFound
        }
        let result = await executor.executeRootHelper(at: helperPath, arguments: arguments)
        guard result.exitCode == 0 else {
            throw TrollStoreError.fromHelperExitCode(result.exitCode, log: result.standardError)
        }
    }

    private func candidateHelperURLs() -> [URL] {
        var candidates: [URL] = []
        if let customHelperPath {
            candidates.append(URL(fileURLWithPath: customHelperPath))
        }
        candidates.append(
            Bundle.main.bundleURL.appendingPathComponent(TrollStoreConstants.helperBinaryName)
        )

        let rootURL = URL(fileURLWithPath: bundleContainersRoot, isDirectory: true)
        if let containers = try? FileManager.default.contentsOfDirectory(
            at: rootURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for container in containers {
                for appName in TrollStoreConstants.excludedAppBundleNames {
                    candidates.append(
                        container
                            .appendingPathComponent(appName, isDirectory: true)
                            .appendingPathComponent(TrollStoreConstants.helperBinaryName)
                    )
                }
            }
        }
        return candidates
    }

    private func parseInstalledApps(in containerURL: URL) -> [TrollStoreInstalledApp] {
        let fm = FileManager.default
        let markerURL = containerURL.appendingPathComponent(activeMarker)
        guard fm.fileExists(atPath: markerURL.path) else { return [] }

        let isTrollStoreSelf = TrollStoreConstants.excludedAppBundleNames.contains {
            fm.fileExists(atPath: containerURL.appendingPathComponent($0).path)
        }
        if isTrollStoreSelf { return [] }

        guard let items = try? fm.contentsOfDirectory(
            at: containerURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let decoder = PropertyListDecoder()
        return items
            .filter { $0.pathExtension.lowercased() == CodesignConstants.Extension.app }
            .map { bundleURL in
                let infoURL = bundleURL.appendingPathComponent(CodesignConstants.Storage.infoPlistFileName)
                let info = (try? Data(contentsOf: infoURL)).flatMap {
                    try? decoder.decode(BundleInfoPlist.self, from: $0)
                }
                let fallbackName = bundleURL.deletingPathExtension().lastPathComponent
                return TrollStoreInstalledApp(
                    bundleID: (info?.bundleID).nonEmptyOrEmpty,
                    displayName: (info?.displayName).nonEmpty(or: (info?.bundleName).nonEmpty(or: fallbackName)),
                    version: (info?.shortVersion).nonEmpty(or: CodesignConstants.Defaults.version),
                    containerPath: containerURL.path,
                    bundlePath: bundleURL.path,
                    markerName: activeMarker
                )
            }
    }
}
