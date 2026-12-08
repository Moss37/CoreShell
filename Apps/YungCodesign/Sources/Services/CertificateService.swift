import CoreShell
import Foundation
import Security

/// 纯 Swift `.mobileprovision` 解析器（替代原 C 代码 provision-dump + HandyJSON）
public enum MobileProvisionParser {
    private static let xmlStartTag = Data("<?xml".utf8)
    private static let plistEndTag = Data("</plist>".utf8)

    public static func parse(at fileURL: URL) -> MobileProvisionProfile? {
        guard let rawData = try? Data(contentsOf: fileURL) else { return nil }
        return parse(data: rawData)
    }

    public static func parse(data: Data) -> MobileProvisionProfile? {
        guard let startRange = data.range(of: xmlStartTag),
              let endRange = data.range(of: plistEndTag, in: startRange.lowerBound..<data.endIndex) else {
            return nil
        }
        let plistSlice = data.subdata(in: startRange.lowerBound..<endRange.upperBound)
        return try? PropertyListDecoder().decode(MobileProvisionProfile.self, from: plistSlice)
    }
}

/// 证书与描述文件管理服务（基于 Security.framework + CoreShell Keychain，替代 OpenSSL & UserDefaults）
public actor CertificateService {
    public let paths: WorkspacePaths
    private let keychain: any ShellKeychainStorage

    public private(set) var certificateFiles: [CertificateFileItem] = []
    public private(set) var provisionFiles: [ProvisionFileItem] = []
    public private(set) var selectedCertificate: CertificateFileItem?

    public init(paths: WorkspacePaths, keychain: any ShellKeychainStorage = Shell.keychain) {
        self.paths = paths
        self.keychain = keychain
    }

    public func reloadAll() {
        paths.ensureDirectoriesExist()
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: paths.certificatesURL,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            certificateFiles = []
            provisionFiles = []
            return
        }

        var loadedCerts: [CertificateFileItem] = []
        var loadedProvisions: [ProvisionFileItem] = []

        for fileURL in urls.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let size = Int64((try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).orZero)
            switch SignFileType.detect(fileName: fileURL.lastPathComponent) {
            case .certificate:
                loadedCerts.append(loadCertificateItem(from: fileURL, size: size))
            case .mobileprovision:
                if let item = loadProvisionItem(from: fileURL, size: size) {
                    loadedProvisions.append(item)
                }
            default:
                break
            }
        }

        self.certificateFiles = loadedCerts
        self.provisionFiles = loadedProvisions
        if let current = selectedCertificate, loadedCerts.contains(where: { $0.id == current.id }) {
            return
        }
        self.selectedCertificate = loadedCerts.first
    }

    public func selectCertificate(_ item: CertificateFileItem) {
        self.selectedCertificate = item
    }

    public func savePassword(_ password: String, forCertificateFileName fileName: String) throws {
        try keychain.setString(password, forKey: passwordKey(for: fileName), accessibility: .afterFirstUnlockThisDeviceOnly)
    }

    public func password(forCertificateFileName fileName: String) -> String {
        (try? keychain.string(forKey: passwordKey(for: fileName))).orEmpty
    }

    public func importFile(from sourceURL: URL, password: String? = nil) throws {
        paths.ensureDirectoriesExist()
        let destination = paths.certificatesURL.appendingPathComponent(sourceURL.lastPathComponent)
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }
        try fm.copyItem(at: sourceURL, to: destination)
        if let password, !password.isEmpty {
            try savePassword(password, forCertificateFileName: sourceURL.lastPathComponent)
        }
        reloadAll()
    }

    public func matchingProvision(for cert: CertificateFileItem) -> ProvisionFileItem? {
        if !cert.certificate.teamID.isEmpty,
           let matched = provisionFiles.first(where: { $0.profile.primaryTeamID == cert.certificate.teamID }) {
            return matched
        }
        return provisionFiles.first
    }

    // MARK: - Private Helpers

    private func loadCertificateItem(from url: URL, size: Int64) -> CertificateFileItem {
        let fileName = url.lastPathComponent
        let savedPassword = password(forCertificateFileName: fileName)
        let info = parseP12(at: url, password: savedPassword)
            .or(CertificateInfo(commonName: url.deletingPathExtension().lastPathComponent))
        return CertificateFileItem(
            fileName: fileName,
            filePath: url.path,
            fileSize: size,
            certificate: info
        )
    }

    private func loadProvisionItem(from url: URL, size: Int64) -> ProvisionFileItem? {
        guard let profile = MobileProvisionParser.parse(at: url) else { return nil }
        return ProvisionFileItem(
            fileName: url.lastPathComponent,
            filePath: url.path,
            fileSize: size,
            profile: profile
        )
    }

    private func passwordKey(for fileName: String) -> String {
        CodesignConstants.Storage.p12PasswordKey(for: fileName)
    }

    private func parseP12(at url: URL, password: String) -> CertificateInfo? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let options: [String: Any] = [kSecImportExportPassphrase as String: password]
        var rawItems: CFArray?
        guard SecPKCS12Import(data as CFData, options as CFDictionary, &rawItems) == errSecSuccess,
              let items = rawItems as? [[String: Any]],
              let rawIdentity = items.first?[kSecImportItemIdentity as String] else {
            return nil
        }

        let cfIdentity = rawIdentity as CFTypeRef
        guard CFGetTypeID(cfIdentity) == SecIdentityGetTypeID() else { return nil }
        let identity = unsafeDowncast(cfIdentity, to: SecIdentity.self)

        var certRef: SecCertificate?
        guard SecIdentityCopyCertificate(identity, &certRef) == errSecSuccess,
              let cert = certRef else {
            return nil
        }
        let summary = (SecCertificateCopySubjectSummary(cert) as String?).or(url.deletingPathExtension().lastPathComponent)
        return CertificateInfo(commonName: summary)
    }
}
