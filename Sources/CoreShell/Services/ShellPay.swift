import Foundation

public enum ShellPayChannel: Hashable, Sendable {
    case wechat
    case alipay
    case appleIAP
    case custom(String)
}

public struct ShellPayOrder: Equatable, Sendable {
    public let channel: ShellPayChannel
    /// 服务端返回的原始支付参数（如支付宝 orderString、微信 prepayId/sign 等）
    public let payload: [String: String]

    public init(channel: ShellPayChannel, payload: [String: String]) {
        self.channel = channel
        self.payload = payload
    }
}

public enum ShellPayResult: Equatable, Sendable {
    case success(transactionId: String?)
    case cancelled
    case failed(code: Int, message: String)
}

/// 支付渠道提供者协议（由外部 Adapter 或业务方实现）
@MainActor
public protocol ShellPayProvider: ShellServicePlugin {
    var channel: ShellPayChannel { get }
    var isInstalled: Bool { get }
    func pay(order: ShellPayOrder) async -> ShellPayResult
}

/// 业务侧统一支付调用门面（底层状态托管于 `Shell.runtime.services`）
@MainActor
public enum ShellPay {
    public static func register(_ provider: any ShellPayProvider, in services: ShellServices = .shared) {
        services.payProviders[provider.channel] = provider
        services.register(plugin: provider)
    }

    public static func isChannelAvailable(_ channel: ShellPayChannel, in services: ShellServices = .shared) -> Bool {
        services.payProviders[channel]?.isInstalled ?? false
    }

    public static func pay(_ order: ShellPayOrder, in services: ShellServices = .shared) async -> ShellPayResult {
        guard let provider = services.payProviders[order.channel] else {
            return .failed(code: -1001, message: "未注册该支付渠道: \(order.channel)")
        }
        guard services.isPrivacyAgreed, services.isPluginActivated(provider) else {
            return .failed(code: -1003, message: "尚未完成隐私授权，无法调用三方支付服务")
        }
        guard provider.isInstalled else {
            return .failed(code: -1002, message: "未安装对应支付客户端")
        }
        return await provider.pay(order: order)
    }
}
