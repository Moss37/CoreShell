import CoreShell
import Foundation

public struct CodesignRoute: ShellRoute {
    public static let pathPattern = "/app/codesign"
    public static let appIDParamKey = "appId"

    public let appID: String
    public var queryParameters: [String: String] { [Self.appIDParamKey: appID] }

    public init(appID: String) {
        self.appID = appID
    }
}

public struct CertificateManageRoute: ShellRoute {
    public static let pathPattern = "/setting/certificates"
    public init() {}
}

public struct FileBrowserRoute: ShellRoute {
    public static let pathPattern = "/setting/file-browser"
    public static let pathParamKey = "path"

    public let directoryPath: String
    public var queryParameters: [String: String] { [Self.pathParamKey: directoryPath] }

    public init(directoryPath: String) {
        self.directoryPath = directoryPath
    }
}

public struct FilePreviewRoute: ShellRoute {
    public static let pathPattern = "/setting/file-preview"
    public static let filePathParamKey = "filePath"

    public let filePath: String
    public var queryParameters: [String: String] { [Self.filePathParamKey: filePath] }

    public init(filePath: String) {
        self.filePath = filePath
    }
}

public struct TrollStoreManageRoute: ShellRoute {
    public static let pathPattern = "/setting/trollstore"
    public init() {}
}
