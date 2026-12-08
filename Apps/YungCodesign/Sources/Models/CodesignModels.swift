import Foundation

public enum SignFileType: String, Codable, Hashable, Sendable {
    case unknown
    case certificate
    case dylib
    case application
    case mobileprovision
    case zip
    case p8

    public static func detect(fileName: String) -> SignFileType {
        switch URL(fileURLWithPath: fileName).pathExtension.lowercased() {
        case CodesignConstants.Extension.p12:
            return .certificate
        case CodesignConstants.Extension.mobileprovision:
            return .mobileprovision
        case CodesignConstants.Extension.ipa, CodesignConstants.Extension.tipa, CodesignConstants.Extension.app:
            return .application
        case CodesignConstants.Extension.dylib, CodesignConstants.Extension.framework, CodesignConstants.Extension.staticLib:
            return .dylib
        case CodesignConstants.Extension.zip, CodesignConstants.Extension.rar:
            return .zip
        case CodesignConstants.Extension.p8:
            return .p8
        default:
            return .unknown
        }
    }
}

public struct CertificateInfo: Codable, Hashable, Sendable {
    public var commonName: String
    public var organization: String
    public var teamID: String
    public var serialNumber: String
    public var expiresAt: Date?
    public var isRevoked: Bool

    public init(
        commonName: String,
        organization: String = "",
        teamID: String = "",
        serialNumber: String = "",
        expiresAt: Date? = nil,
        isRevoked: Bool = false
    ) {
        self.commonName = commonName
        self.organization = organization
        self.teamID = teamID
        self.serialNumber = serialNumber
        self.expiresAt = expiresAt
        self.isRevoked = isRevoked
    }
}

public struct CertificateFileItem: Identifiable, Hashable, Sendable {
    public var id: String { filePath }
    public let fileName: String
    public let filePath: String
    public let fileSize: Int64
    public let certificate: CertificateInfo

    public init(fileName: String, filePath: String, fileSize: Int64, certificate: CertificateInfo) {
        self.fileName = fileName
        self.filePath = filePath
        self.fileSize = fileSize
        self.certificate = certificate
    }
}

public struct MobileProvisionProfile: Codable, Hashable, Sendable {
    public let name: String
    public let appIDName: String?
    public let uuid: String
    public let teamName: String
    public let teamIdentifier: [String]
    public let creationDate: Date?
    public let expirationDate: Date?
    public let provisionedDevices: [String]?
    public let provisionsAllDevices: Bool?

    public var primaryTeamID: String {
        teamIdentifier.first.orEmpty
    }

    enum CodingKeys: String, CodingKey {
        case name = "Name"
        case appIDName = "AppIDName"
        case uuid = "UUID"
        case teamName = "TeamName"
        case teamIdentifier = "TeamIdentifier"
        case creationDate = "CreationDate"
        case expirationDate = "ExpirationDate"
        case provisionedDevices = "ProvisionedDevices"
        case provisionsAllDevices = "ProvisionsAllDevices"
    }
}

public struct ProvisionFileItem: Identifiable, Hashable, Sendable {
    public var id: String { filePath }
    public let fileName: String
    public let filePath: String
    public let fileSize: Int64
    public let profile: MobileProvisionProfile
}

public enum SigningState: Hashable, Sendable {
    case unsigned
    case signed(certificateName: String)

    public var isResigned: Bool {
        if case .signed = self { return true }
        return false
    }

    public var certificateName: String? {
        if case .signed(let name) = self { return name }
        return nil
    }
}

public struct AppBundleInfo: Codable, Hashable, Sendable {
    public let bundleName: String
    public let bundleIdentifier: String
    public let version: String
    public let buildVersion: String
    public let iconPath: String?

    public init(
        bundleName: String,
        bundleIdentifier: String,
        version: String = CodesignConstants.Defaults.version,
        buildVersion: String = CodesignConstants.Defaults.buildVersion,
        iconPath: String? = nil
    ) {
        self.bundleName = bundleName
        self.bundleIdentifier = bundleIdentifier
        self.version = version
        self.buildVersion = buildVersion
        self.iconPath = iconPath
    }

    public static func fallback(for name: String) -> AppBundleInfo {
        AppBundleInfo(
            bundleName: name,
            bundleIdentifier: CodesignConstants.Defaults.fallbackBundleID(for: name)
        )
    }
}

public struct ApplicationFileItem: Identifiable, Hashable, Sendable {
    public var id: String { "\(signingState.isResigned ? "signed" : "unsigned"):\(dirName)/\(fileName)" }

    public let packageURL: URL
    public let appName: String
    public let fileSize: Int64
    public let addedAt: Date?
    public let bundleInfo: AppBundleInfo
    public let signingState: SigningState

    // 派生属性：单一数据源，避免冗余字段不一致
    public var filePath: String { packageURL.path }
    public var fileName: String { packageURL.lastPathComponent }
    public var dirName: String { packageURL.deletingLastPathComponent().lastPathComponent }

    public var isResigned: Bool { signingState.isResigned }
    public var signedCertificateName: String { signingState.certificateName.orEmpty }
    public var bundleName: String { bundleInfo.bundleName }
    public var bundleIdentifier: String { bundleInfo.bundleIdentifier }
    public var bundleVersion: String { bundleInfo.version }
    public var bundleBuildVersion: String { bundleInfo.buildVersion }
    public var iconPath: String? { bundleInfo.iconPath }

    public init(
        packageURL: URL,
        appBundleName: String? = nil,
        fileSize: Int64 = 0,
        addedAt: Date? = nil,
        bundleInfo: AppBundleInfo,
        signingState: SigningState = .unsigned
    ) {
        self.packageURL = packageURL
        let fallbackDir = packageURL.deletingLastPathComponent().lastPathComponent
        self.appName = appBundleName.nonEmpty(or: CodesignConstants.Defaults.defaultAppBundleName(for: fallbackDir))
        self.fileSize = fileSize
        self.addedAt = addedAt
        self.bundleInfo = bundleInfo
        self.signingState = signingState
    }

    public init(
        packageURL: URL,
        appBundleName: String? = nil,
        resourceValues: URLResourceValues?,
        bundleInfo: AppBundleInfo,
        signingState: SigningState = .unsigned
    ) {
        self.init(
            packageURL: packageURL,
            appBundleName: appBundleName,
            fileSize: Int64((resourceValues?.fileSize).orZero),
            addedAt: resourceValues?.creationDate,
            bundleInfo: bundleInfo,
            signingState: signingState
        )
    }

    public var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
    }
}

public struct StoreAppItem: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let bundleIdentifier: String
    public let version: String
    public let summary: String
    public let downloadURL: URL
    public let iconURL: URL?
}

public struct DownloadTaskItem: Identifiable, Hashable, Sendable {
    public enum Status: Hashable, Sendable {
        case queued
        case downloading(progress: Double, bytesTransferred: Int64 = 0, totalBytes: Int64 = -1)
        case downloaded(localPath: String)
        case importing(localPath: String)
        case importFailed(localPath: String, message: String)
        case completed(localPath: String)
        case failed(message: String)
        case cancelled

        public var isActive: Bool {
            switch self {
            case .queued, .downloading, .downloaded, .importing:
                return true
            case .importFailed, .completed, .failed, .cancelled:
                return false
            }
        }

        public var canRetry: Bool {
            switch self {
            case .importFailed, .failed, .cancelled:
                return true
            case .queued, .downloading, .downloaded, .importing, .completed:
                return false
            }
        }

        public var isImportOnlyRetry: Bool {
            if case .importFailed = self { return true }
            return false
        }
    }

    public let id: String
    public let name: String
    public let sourceURL: URL
    public let destinationURL: URL
    public var status: Status

    public init(
        id: String,
        name: String,
        sourceURL: URL,
        destinationURL: URL,
        status: Status
    ) {
        self.id = id
        self.name = name
        self.sourceURL = sourceURL
        self.destinationURL = destinationURL
        self.status = status
    }
}

public struct FileBrowserEntry: Identifiable, Hashable, Sendable {
    public var id: String { fullPath }
    public let name: String
    public let fullPath: String
    public let isDirectory: Bool
    public let fileSize: Int64
    public let fileType: SignFileType
}
