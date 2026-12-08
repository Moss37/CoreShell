import CoreShell
import Foundation
import UIKit
#if canImport(JVerification)
import JVerification
#endif

/// 运营商一键登录 Adapter（锁定 `JVerification` 3.2.0）：
/// - 严格在隐私同意后的 `activate(config:)` 中调用 SDK 初始化与预取号，避免启动期违规获取运营商蜂窝信息
@MainActor
public final class OneClickAuthAdapter: ShellAuthProvider {
    public let identifier: String
    public let appKey: String
    public let channel: ShellAuthChannel = .oneClickPhone
    public let preLoginTimeoutSeconds: TimeInterval

    public init(
        identifier: String = "coreshell.adapter.oneclick",
        appKey: String,
        preLoginTimeoutSeconds: TimeInterval = 5.0
    ) {
        self.identifier = identifier
        self.appKey = appKey
        self.preLoginTimeoutSeconds = preLoginTimeoutSeconds
    }

    public func activate(config: ShellConfig) {
        #if canImport(JVerification)
        let authConfig = JVAuthConfig()
        authConfig.appKey = appKey
        authConfig.isProduction = (config.environment == .production)
        JVERIFICATIONService.setup(with: authConfig)
        JVERIFICATIONService.preLogin(preLoginTimeoutSeconds) { _ in }
        #else
        Shell.log.warning("JVerification.xcframework not linked; place official binary under Adapters/CoreShellOneClickAuth/Vendor/.", category: "Services")
        #endif
    }

    public func authorize(params: [String: String]) async throws -> ShellAuthCredential {
        #if canImport(JVerification)
        guard let presenter = UIApplication.shellTopViewController() else {
            throw ShellAuthError.failed(code: -2030, message: "未找到可用于展示一键登录授权页的顶层控制器")
        }
        return try await withCheckedThrowingContinuation { continuation in
            JVERIFICATIONService.getAuthorizationWith(presenter, hide: true) { result in
                let code = (result?["code"] as? Int) ?? -1
                if code == 6000, let loginToken = result?["loginToken"] as? String, !loginToken.isEmpty {
                    let operatorName = (result?["operator"] as? String) ?? ""
                    continuation.resume(
                        returning: ShellAuthCredential(
                            channel: .oneClickPhone,
                            code: loginToken,
                            extra: operatorName.isEmpty ? [:] : ["operator": operatorName]
                        )
                    )
                } else if code == 6002 {
                    continuation.resume(throwing: ShellAuthError.cancelled)
                } else {
                    let msg = (result?["content"] as? String) ?? "一键登录授权失败 (\(code))"
                    continuation.resume(throwing: ShellAuthError.failed(code: code, message: msg))
                }
            }
        }
        #else
        throw ShellAuthError.failed(code: -2099, message: "未链接 JVerification.xcframework（锁定版本 3.2.0）")
        #endif
    }
}
