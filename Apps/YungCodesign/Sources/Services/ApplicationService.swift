import CoreShell
import Foundation

/// 应用沙盒管理服务（管理未签名与已签名 IPA/TIPA 目录及强类型元数据解析）
public actor ApplicationService {
    private struct BundleMetadata: Codable {
        var bundleName: String?
        var bundleIdentifier: String?
        var shortVersion: String?
        var buildVersion: String?
        var signedCertificateName: String?
        var iconFileName: String?

        enum CodingKeys: String, CodingKey {
            case bundleName = "CFBundleName"
            case bundleIdentifier = "CFBundleIdentifier"
            case shortVersion = "CFBundleShortVersionString"
            case buildVersion = "CFBundleVersion"
            case signedCertificateName = "SignedCertificateName"
            case iconFileName = "SignedIconFileName"
        }

        func resolvedBundleInfo(fallbackName: String, appDir: URL) -> AppBundleInfo {
            let resolvedIconPath: String? = iconFileName.flatMap { name in
                let candidate = appDir.appendingPathComponent(name)
                return FileManager.default.fileExists(atPath: candidate.path) ? candidate.path : nil
            }
            return AppBundleInfo(
                bundleName: bundleName.nonEmpty(or: fallbackName),
                bundleIdentifier: bundleIdentifier.nonEmpty(or: CodesignConstants.Defaults.fallbackBundleID(for: fallbackName)),
                version: shortVersion.nonEmpty(or: CodesignConstants.Defaults.version),
                buildVersion: buildVersion.nonEmpty(or: CodesignConstants.Defaults.buildVersion),
                iconPath: resolvedIconPath
            )
        }
    }

    public let paths: WorkspacePaths

    public private(set) var unsignedApps: [ApplicationFileItem] = []
    public private(set) var signedApps: [ApplicationFileItem] = []

    public init(paths: WorkspacePaths) {
        self.paths = paths
    }

    public func reloadAll() {
        paths.ensureDirectoriesExist()
        unsignedApps = scanDirectory(paths.unsignedAppsURL, isResigned: false)
        signedApps = scanDirectory(paths.signedAppsURL, isResigned: true)
    }

    public func app(byID id: String) -> ApplicationFileItem? {
        unsignedApps.first { $0.id == id }.orOptional(signedApps.first { $0.id == id })
    }

    @discardableResult
    public func importIPA(from sourceURL: URL) throws -> ApplicationFileItem {
        paths.ensureDirectoriesExist()
        let fm = FileManager.default
        let baseName = sourceURL.deletingPathExtension().lastPathComponent
        let targetDir = paths.unsignedAppsURL.appendingPathComponent(baseName, isDirectory: true)
        try fm.createDirectory(at: targetDir, withIntermediateDirectories: true)

        let targetFile = targetDir.appendingPathComponent(sourceURL.lastPathComponent)
        if fm.fileExists(atPath: targetFile.path) {
            try fm.removeItem(at: targetFile)
        }
        try fm.copyItem(at: sourceURL, to: targetFile)
        reloadAll()

        if let imported = unsignedApps.first(where: { $0.dirName == baseName }) {
            return imported
        }
        let values = try? targetFile.resourceValues(forKeys: [.fileSizeKey, .creationDateKey])
        return ApplicationFileItem(
            packageURL: targetFile,
            resourceValues: values,
            bundleInfo: .fallback(for: baseName),
            signingState: .unsigned
        )
    }

    public func delete(_ app: ApplicationFileItem) throws {
        let baseDir = app.isResigned ? paths.signedAppsURL : paths.unsignedAppsURL
        let appDir = baseDir.appendingPathComponent(app.dirName, isDirectory: true)
        if FileManager.default.fileExists(atPath: appDir.path) {
            try FileManager.default.removeItem(at: appDir)
        }
        reloadAll()
    }

    public func registerSignedOutput(
        from source: ApplicationFileItem,
        outputFileName: String,
        bundleName: String,
        bundleIdentifier: String,
        bundleVersion: String,
        certificateName: String,
        sanitizedIconPNGData: Data? = nil
    ) throws -> ApplicationFileItem {
        paths.ensureDirectoriesExist()
        let fm = FileManager.default
        let signedDir = paths.signedAppsURL.appendingPathComponent(source.dirName, isDirectory: true)
        try fm.createDirectory(at: signedDir, withIntermediateDirectories: true)

        let ext = URL(fileURLWithPath: outputFileName).pathExtension.lowercased()
        let finalPackageName = TrollStoreConstants.supportedPackageExtensions.contains(ext)
            ? outputFileName
            : "\(outputFileName).\(CodesignConstants.Extension.ipa)"
        let destPackageURL = signedDir.appendingPathComponent(finalPackageName)
        if fm.fileExists(atPath: destPackageURL.path) {
            try fm.removeItem(at: destPackageURL)
        }
        if fm.fileExists(atPath: source.filePath) {
            try fm.copyItem(at: URL(fileURLWithPath: source.filePath), to: destPackageURL)
        } else {
            try Data(CodesignConstants.Storage.signedPlaceholderPayload.utf8).write(to: destPackageURL)
        }

        var writtenIconFileName: String?
        var writtenIconPath: String?
        if let sanitizedIconPNGData {
            let iconURL = signedDir.appendingPathComponent(CodesignConstants.Storage.signedIconFileName)
            try sanitizedIconPNGData.write(to: iconURL, options: .atomic)
            writtenIconFileName = CodesignConstants.Storage.signedIconFileName
            writtenIconPath = iconURL.path
        }

        let metadata = BundleMetadata(
            bundleName: bundleName,
            bundleIdentifier: bundleIdentifier,
            shortVersion: bundleVersion,
            buildVersion: source.bundleBuildVersion,
            signedCertificateName: certificateName,
            iconFileName: writtenIconFileName
        )
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .xml
        if let metaData = try? encoder.encode(metadata) {
            try? metaData.write(to: signedDir.appendingPathComponent(CodesignConstants.Storage.signedMetaFileName), options: .atomic)
        }

        reloadAll()
        return signedApps.first { $0.dirName == source.dirName && $0.fileName == finalPackageName }
            .or(ApplicationFileItem(
                packageURL: destPackageURL,
                appBundleName: source.appName,
                fileSize: source.fileSize,
                addedAt: source.addedAt,
                bundleInfo: AppBundleInfo(
                    bundleName: bundleName,
                    bundleIdentifier: bundleIdentifier,
                    version: bundleVersion,
                    buildVersion: source.bundleBuildVersion,
                    iconPath: writtenIconPath
                ),
                signingState: .signed(certificateName: certificateName)
            ))
    }

    // MARK: - Private Helpers

    private func scanDirectory(_ directoryURL: URL, isResigned: Bool) -> [ApplicationFileItem] {
        let fm = FileManager.default
        guard let subDirs = try? fm.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        return subDirs
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .compactMap { buildApplicationItem(in: $0, isResigned: isResigned) }
    }

    private func buildApplicationItem(in appDir: URL, isResigned: Bool) -> ApplicationFileItem? {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.fileSizeKey, .creationDateKey]
        guard let entries = try? fm.contentsOfDirectory(
            at: appDir,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        guard let packageURL = entries.first(where: {
            TrollStoreConstants.supportedPackageExtensions.contains($0.pathExtension.lowercased())
        }) else {
            return nil
        }

        let dirName = appDir.lastPathComponent
        let resourceValues = try? packageURL.resourceValues(forKeys: Set(keys))
        let appBundleURL = entries.first { $0.pathExtension.lowercased() == CodesignConstants.Extension.app }
        let metadata = loadMetadata(in: appDir, appBundleURL: appBundleURL)
        let bundleInfo = (metadata?.resolvedBundleInfo(fallbackName: dirName, appDir: appDir)).or(.fallback(for: dirName))
        let signingState: SigningState = isResigned
            ? .signed(certificateName: (metadata?.signedCertificateName).orEmpty)
            : .unsigned

        return ApplicationFileItem(
            packageURL: packageURL,
            appBundleName: appBundleURL?.lastPathComponent,
            resourceValues: resourceValues,
            bundleInfo: bundleInfo,
            signingState: signingState
        )
    }

    private func loadMetadata(in appDir: URL, appBundleURL: URL?) -> BundleMetadata? {
        var candidates = [appDir.appendingPathComponent(CodesignConstants.Storage.signedMetaFileName)]
        if let appBundleURL {
            candidates.append(appBundleURL.appendingPathComponent(CodesignConstants.Storage.infoPlistFileName))
        }
        let decoder = PropertyListDecoder()
        for url in candidates {
            if let data = try? Data(contentsOf: url),
               let decoded = try? decoder.decode(BundleMetadata.self, from: data) {
                return decoded
            }
        }
        return nil
    }
}
