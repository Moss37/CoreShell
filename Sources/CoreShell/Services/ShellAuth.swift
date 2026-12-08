import Foundation

public enum ShellAuthChannel: Hashable, Sendable {
    case wechat
    case apple
    case oneClickPhone
    case custom(String)
}

public struct ShellAuthCredential: Equatable, Sendable {
    public let channel: ShellAuthChannel
    /// 授权码或临时凭证（如微信 code、运营商一键登录 token、Apple identityToken）
    public let code: String
    public let extra: [String: String]

    public init(channel: ShellAuthChannel, code: String, extra: [String: String] = [:]) {
        self.channel = channel
        self.code = code
        self.extra = extra
    }
}

public enum ShellAuthError: Error, Equatable, LocalizedError, Sendable {
    case providerNotRegistered(ShellAuthChannel)
    case privacyConsentRequired
    case cancelled
    case failed(code: Int, message: String)

    public var errorDescription: String? {
        switch self {
        case .providerNotRegistered(let channel):
            return "未注册登录渠道: \(channel)"
        case .privacyConsentRequired:
            return "尚未完成隐私授权，无法调用三方登录服务"
        case .cancelled:
            return "用户已取消授权登录"
        case let .failed(_, message):
            return message
        }
    }
}

/// 第三方登录/授权提供者协议
@MainActor
public protocol ShellAuthProvider: ShellServicePlugin {
    var channel: ShellAuthChannel { get }
    func authorize(params: [String: String]) async throws -> ShellAuthCredential
}

/// 业务侧统一授权登录调用门面（底层状态托管于 `Shell.runtime.services`）
@MainActor
public enum ShellAuth {
    public static func register(_ provider: any ShellAuthProvider, in services: ShellServices = .shared) {
        services.authProviders[provider.channel] = provider
        services.register(plugin: provider)
    }

    public static func isChannelRegistered(_ channel: ShellAuthChannel, in services: ShellServices = .shared) -> Bool {
        services.authProviders[channel] != nil
    }

    public static func authorize(
        via channel: ShellAuthChannel,
        params: [String: String] = [:],
        in services: ShellServices = .shared
    ) async throws -> ShellAuthCredential {
        guard let provider = services.authProviders[channel] else {
            throw ShellAuthError.providerNotRegistered(channel)
        }
        guard services.isPrivacyAgreed, services.isPluginActivated(provider) else {
            throw ShellAuthError.privacyConsentRequired
        }
        return try await provider.authorize(params: params)
    }
}
