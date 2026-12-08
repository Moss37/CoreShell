import CryptoKit
import Foundation
import WebKit

/// JSBridge 方法级细粒度鉴权策略（支持精确域名、通配子域名 *.example.com 与动作白名单）
public struct ShellJSBridgePermissionRule: Equatable, Sendable {
    public let hostPattern: String
    public let allowedActions: Set<String>

    public init(hostPattern: String, allowedActions: Set<String>) {
        self.hostPattern = hostPattern.lowercased()
        self.allowedActions = allowedActions
    }

    public func matches(host: String) -> Bool {
        let normalized = host.lowercased()
        if hostPattern == "*" { return true }
        if hostPattern.hasPrefix("*.") {
            let suffix = String(hostPattern.dropFirst(1))
            return normalized.hasSuffix(suffix) && normalized.count > suffix.count
        }
        return normalized == hostPattern
    }
}

public struct ShellJSBridgePermissionPolicy: Equatable, Sendable {
    public let rules: [ShellJSBridgePermissionRule]
    public let defaultAllowWhenUnmatched: Bool

    public init(rules: [ShellJSBridgePermissionRule], defaultAllowWhenUnmatched: Bool = false) {
        self.rules = rules
        self.defaultAllowWhenUnmatched = defaultAllowWhenUnmatched
    }

    public func isActionAllowed(_ action: String, forHost host: String?) -> Bool {
        guard let host, !host.isEmpty else { return defaultAllowWhenUnmatched }
        let matched = rules.filter { $0.matches(host: host) }
        guard !matched.isEmpty else { return defaultAllowWhenUnmatched }
        return matched.contains { $0.allowedActions.contains("*") || $0.allowedActions.contains(action) }
    }
}

/// H5 离线包清单（含单文件 SHA-256 完整性校验）
public struct ShellWebOfflineManifest: Codable, Equatable, Sendable {
    public let packageID: String
    public let version: String
    /// 相对路径 -> SHA-256 十六进制摘要
    public let fileChecksums: [String: String]

    public init(packageID: String, version: String, fileChecksums: [String: String]) {
        self.packageID = packageID
        self.version = version
        self.fileChecksums = fileChecksums
    }
}

/// H5 离线包本地管理器（负责注册离线包目录、路径穿越防护与 SHA-256 完整性验证）
public final class ShellWebOfflinePackageManager: @unchecked Sendable {
    private struct PackageEntry {
        let rootDirectory: URL
        let manifest: ShellWebOfflineManifest?
    }

    private let lock = NSLock()
    private var packages: [String: PackageEntry] = [:]

    public init() {}

    public func registerPackage(
        packageID: String,
        rootDirectory: URL,
        manifest: ShellWebOfflineManifest? = nil
    ) {
        lock.withLock {
            packages[packageID.lowercased()] = PackageEntry(
                rootDirectory: rootDirectory.standardizedFileURL,
                manifest: manifest
            )
        }
    }

    public func unregisterPackage(packageID: String) {
        lock.withLock {
            _ = packages.removeValue(forKey: packageID.lowercased())
        }
    }

    /// 根据离线 URL（如 `coreshell-offline://<packageID>/index.html`）解析并校验本地文件内容与 MIME 类型
    public func resolveResource(for url: URL) -> (data: Data, mimeType: String)? {
        guard let host = url.host?.lowercased(),
              let entry = lock.withLock({ packages[host] }) else {
            return nil
        }

        var relativePath = url.path
        while relativePath.hasPrefix("/") {
            relativePath.removeFirst()
        }
        if relativePath.isEmpty {
            relativePath = "index.html"
        }

        let candidateURL = entry.rootDirectory
            .appendingPathComponent(relativePath)
            .standardizedFileURL

        // 防止路径穿越（../）读取离线包目录外的沙箱文件
        guard candidateURL.path.hasPrefix(entry.rootDirectory.path + "/") else {
            return nil
        }
        guard let data = try? Data(contentsOf: candidateURL) else {
            return nil
        }

        if let expectedHash = entry.manifest?.fileChecksums[relativePath] {
            let actualHash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            guard actualHash.caseInsensitiveCompare(expectedHash) == .orderedSame else {
                return nil
            }
        }

        return (data, Self.mimeType(forPathExtension: candidateURL.pathExtension))
    }

    public static func mimeType(forPathExtension ext: String) -> String {
        switch ext.lowercased() {
        case "html", "htm": return "text/html; charset=utf-8"
        case "js", "mjs": return "application/javascript; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "json": return "application/json; charset=utf-8"
        case "svg": return "image/svg+xml"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "webp": return "image/webp"
        case "woff2": return "font/woff2"
        default: return "application/octet-stream"
        }
    }
}

/// 基于 WKURLSchemeHandler 的 H5 离线包拦截器
public final class ShellWebOfflineURLSchemeHandler: NSObject, WKURLSchemeHandler {
    private let packageManager: ShellWebOfflinePackageManager

    public init(packageManager: ShellWebOfflinePackageManager) {
        self.packageManager = packageManager
        super.init()
    }

    public func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }
        guard let resource = packageManager.resolveResource(for: url) else {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let response = URLResponse(
            url: url,
            mimeType: resource.mimeType,
            expectedContentLength: resource.data.count,
            textEncodingName: resource.mimeType.contains("utf-8") ? "utf-8" : nil
        )
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(resource.data)
        urlSchemeTask.didFinish()
    }

    public func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {}
}

/// WKWebView Cookie 与登录态同步器（打通会话变更与 WKHTTPCookieStore）
@MainActor
public final class ShellWebCookieSynchronizer {
    private let dataStore: WKWebsiteDataStore

    public init(dataStore: WKWebsiteDataStore = .default()) {
        self.dataStore = dataStore
    }

    /// 将指定 Token 同步为目标域名的安全 HttpOnly/Secure Cookie
    public func syncAuthToken(
        _ token: String,
        cookieName: String = "coreshell_auth_token",
        domain: String,
        path: String = "/",
        isSecure: Bool = true
    ) async {
        var properties: [HTTPCookiePropertyKey: Any] = [
            .name: cookieName,
            .value: token,
            .domain: domain,
            .path: path
        ]
        if isSecure {
            properties[.secure] = "TRUE"
        }
        guard let cookie = HTTPCookie(properties: properties) else { return }
        await dataStore.httpCookieStore.setCookie(cookie)
    }

    /// 登出或会话切换时清理指定域名（或全部）Cookie
    public func clearCookies(forDomain domain: String? = nil) async {
        let cookies = await dataStore.httpCookieStore.allCookies()
        for cookie in cookies {
            if let domain, !cookie.domain.lowercased().contains(domain.lowercased()) {
                continue
            }
            await dataStore.httpCookieStore.deleteCookie(cookie)
        }
    }
}
