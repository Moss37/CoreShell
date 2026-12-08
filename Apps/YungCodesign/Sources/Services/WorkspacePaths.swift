import Foundation

public struct WorkspacePaths: Sendable {
    public let rootURL: URL

    public init(rootURL: URL? = nil) {
        if let rootURL {
            self.rootURL = rootURL
        } else {
            self.rootURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        }
    }

    public var applicationsURL: URL { rootURL.appendingPathComponent(CodesignConstants.Directory.applications, isDirectory: true) }
    public var unsignedAppsURL: URL { applicationsURL.appendingPathComponent(CodesignConstants.Directory.unsignedApps, isDirectory: true) }
    public var signedAppsURL: URL { applicationsURL.appendingPathComponent(CodesignConstants.Directory.signedApps, isDirectory: true) }
    public var certificatesURL: URL { rootURL.appendingPathComponent(CodesignConstants.Directory.certificates, isDirectory: true) }
    public var installURL: URL { rootURL.appendingPathComponent(CodesignConstants.Directory.install, isDirectory: true) }
    public var downloadsURL: URL { rootURL.appendingPathComponent(CodesignConstants.Directory.downloads, isDirectory: true) }

    public func ensureDirectoriesExist() {
        let fm = FileManager.default
        let dirs = [applicationsURL, unsignedAppsURL, signedAppsURL, certificatesURL, installURL, downloadsURL]
        for dir in dirs {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }
}
