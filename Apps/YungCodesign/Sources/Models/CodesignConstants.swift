import Foundation

/// YungCodesign 统一常量与默认兜底定义（消除分散的魔法字符串与数字）
public enum CodesignConstants {

    public enum App {
        public static let name = "YungCodesign"
        public static let giteeBaseURLString = "https://gitee.com"
        public static let httpServerQueueLabel = "com.enterprise.yungcodesign.httpserver"
        public static let httpServerLogCategory = "HTTPServer"
    }

    public enum LaunchTask {
        public static let workspaceBootstrap = "yungcodesign.bootstrap.workspace"
        public static let localHTTPServer = "yungcodesign.bootstrap.httpserver"
    }

    public enum NotificationName {
        public static let downloadTasksDidChange = "YungCodesign.DownloadTasksDidChange"
    }

    public enum InfoPlistKey {
        public static let shortVersion = "CFBundleShortVersionString"
        public static let buildVersion = "CFBundleVersion"
    }

    public enum Defaults {
        public static let version = "1.0.0"
        public static let buildVersion = "1"
        public static let bundleIDPrefix = "com.app."
        public static let certificateName = "Local AdHoc"
        public static let udidPlaceholder = "未获取（点击配置）"
        public static let appVersion = "2.0.0"
        public static let remoteDownloadFallbackName = "RemoteApp"

        public static func fallbackBundleID(for name: String) -> String {
            "\(bundleIDPrefix)\(name.lowercased())"
        }

        public static func defaultAppBundleName(for dirName: String) -> String {
            "\(dirName).\(Extension.app)"
        }
    }

    public enum Server {
        public static let host = "127.0.0.1"
        public static let defaultPort: UInt16 = 13141
        public static let otaInstallSchemePrefix = "itms-services://?action=download-manifest&url="
        public static let otaAssetKindSoftwarePackage = "software-package"
        public static let otaMetadataKindSoftware = "software"

        public static func localFileURLString(port: UInt16 = defaultPort, relativePath: String) -> String {
            let trimmed = relativePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return "http://\(host):\(port)/\(trimmed)"
        }
    }

    public enum MIME {
        public static let xml = "application/xml"
        public static let mobileconfig = "application/x-apple-aspen-config"
        public static let json = "application/json"
        public static let octetStream = "application/octet-stream"
        public static let plainText = "text/plain"
    }

    public enum Directory {
        public static let applications = "Application"
        public static let unsignedApps = "UnsignedApplication"
        public static let signedApps = "SignedApplication"
        public static let certificates = "Certificates"
        public static let install = "Install"
        public static let downloads = "Downloads"
    }

    public enum Storage {
        public static let signedMetaFileName = "SignedMeta.plist"
        public static let signedIconFileName = "AppIcon_Signed.png"
        public static let infoPlistFileName = "Info.plist"
        public static let signedPlaceholderPayload = "SIGNED-IPA-PLACEHOLDER"
        public static let udidDefaultKey = "yungcodesign.device_udid"
        public static let p12PasswordKeyPrefix = "yungcodesign.p12.password."

        public static func p12PasswordKey(for fileName: String) -> String {
            "\(p12PasswordKeyPrefix)\(fileName)"
        }
    }

    public enum Extension {
        public static let ipa = "ipa"
        public static let tipa = "tipa"
        public static let app = "app"
        public static let plist = "plist"
        public static let xml = "xml"
        public static let json = "json"
        public static let mobileconfig = "mobileconfig"
        public static let p12 = "p12"
        public static let mobileprovision = "mobileprovision"
        public static let dylib = "dylib"
        public static let framework = "framework"
        public static let staticLib = "a"
        public static let zip = "zip"
        public static let rar = "rar"
        public static let p8 = "p8"
    }
}

public extension String {
    /// 去除首尾空白后若非空则返回自身，否则返回 nil（防止空字符串绕过 `??` 兜底）
    var nonEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
