import CoreShell
import Foundation
import UIKit
#if canImport(WechatOpenSDK)
import WechatOpenSDK
#endif

/// 微信官方 SDK 内部协调桥（锁定 `WechatOpenSDK` 2.1.0）：
/// - 统一承接 `WXApi.registerApp`、`handleOpen`、`handleOpenUniversalLink` 与 `WXApiDelegate` 回调，避免支付/授权/分享重复注册
@MainActor
internal final class WeChatSDKCoordinator: NSObject {
    let appId: String
    let universalLink: String
    private var isRegisteredToWX = false

    var pendingPayContinuation: CheckedContinuation<ShellPayResult, Never>?
    var pendingAuthContinuation: CheckedContinuation<ShellAuthCredential, Error>?
    var pendingShareContinuation: CheckedContinuation<Bool, Never>?

    init(appId: String, universalLink: String) {
        self.appId = appId
        self.universalLink = universalLink
        super.init()
    }

    var isInstalled: Bool {
        #if canImport(WechatOpenSDK)
        return WXApi.isWXAppInstalled()
        #else
        return false
        #endif
    }

    func activateOnce(config: ShellConfig) {
        guard !isRegisteredToWX else { return }
        isRegisteredToWX = true
        #if canImport(WechatOpenSDK)
        WXApi.registerApp(appId, universalLink: universalLink)
        #else
        Shell.log.warning("WechatOpenSDK.xcframework not linked; place official binary under Adapters/CoreShellWeChat/Vendor/.", category: "Services")
        #endif
    }

    func handleOpenURL(_ url: URL) -> Bool {
        #if canImport(WechatOpenSDK)
        return WXApi.handleOpen(url, delegate: self)
        #else
        return false
        #endif
    }

    func handleUniversalLink(_ userActivity: NSUserActivity) -> Bool {
        #if canImport(WechatOpenSDK)
        return WXApi.handleOpenUniversalLink(userActivity, delegate: self)
        #else
        return false
        #endif
    }
}

#if canImport(WechatOpenSDK)
extension WeChatSDKCoordinator: WXApiDelegate {
    nonisolated func onResp(_ resp: BaseResp) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let payResp = resp as? PayResp {
                let result: ShellPayResult
                switch payResp.errCode {
                case WXSuccess.rawValue:
                    result = .success(transactionId: payResp.returnKey)
                case WXErrCodeUserCancel.rawValue:
                    result = .cancelled
                default:
                    result = .failed(code: Int(payResp.errCode), message: payResp.errStr.isEmpty ? "微信支付失败" : payResp.errStr)
                }
                self.pendingPayContinuation?.resume(returning: result)
                self.pendingPayContinuation = nil
            } else if let authResp = resp as? SendAuthResp {
                if authResp.errCode == WXSuccess.rawValue, let code = authResp.code {
                    self.pendingAuthContinuation?.resume(returning: ShellAuthCredential(channel: .wechat, code: code))
                } else if authResp.errCode == WXErrCodeUserCancel.rawValue {
                    self.pendingAuthContinuation?.resume(throwing: ShellAuthError.cancelled)
                } else {
                    self.pendingAuthContinuation?.resume(throwing: ShellAuthError.failed(code: Int(authResp.errCode), message: authResp.errStr))
                }
                self.pendingAuthContinuation = nil
            } else if resp is SendMessageToWXResp {
                self.pendingShareContinuation?.resume(returning: resp.errCode == WXSuccess.rawValue)
                self.pendingShareContinuation = nil
            }
        }
    }
}
#endif

/// 微信支付适配器
@MainActor
public final class WeChatPayAdapter: ShellPayProvider {
    public let identifier: String
    public let channel: ShellPayChannel = .wechat
    private let coordinator: WeChatSDKCoordinator

    public var isInstalled: Bool { coordinator.isInstalled }

    public convenience init(
        identifier: String = "coreshell.adapter.wechat.pay",
        appId: String,
        universalLink: String
    ) {
        self.init(identifier: identifier, coordinator: WeChatSDKCoordinator(appId: appId, universalLink: universalLink))
    }

    internal init(identifier: String, coordinator: WeChatSDKCoordinator) {
        self.identifier = identifier
        self.coordinator = coordinator
    }

    public func activate(config: ShellConfig) {
        coordinator.activateOnce(config: config)
    }

    public func handleOpenURL(_ url: URL) -> Bool {
        coordinator.handleOpenURL(url)
    }

    public func handleUniversalLink(_ userActivity: NSUserActivity) -> Bool {
        coordinator.handleUniversalLink(userActivity)
    }

    public func pay(order: ShellPayOrder) async -> ShellPayResult {
        #if canImport(WechatOpenSDK)
        guard let partnerId = order.payload["partnerId"],
              let prepayId = order.payload["prepayId"],
              let nonceStr = order.payload["nonceStr"],
              let timeStampRaw = order.payload["timeStamp"],
              let timeStamp = UInt32(timeStampRaw),
              let sign = order.payload["sign"] else {
            return .failed(code: -1010, message: "微信支付参数不完整")
        }
        let req = PayReq()
        req.partnerId = partnerId
        req.prepayId = prepayId
        req.nonceStr = nonceStr
        req.timeStamp = timeStamp
        req.package = order.payload["package"] ?? "Sign=WXPay"
        req.sign = sign

        return await withCheckedContinuation { continuation in
            coordinator.pendingPayContinuation?.resume(returning: .cancelled)
            coordinator.pendingPayContinuation = continuation
            WXApi.send(req) { [weak coordinator] sent in
                if !sent {
                    Task { @MainActor [weak coordinator] in
                        coordinator?.pendingPayContinuation?.resume(returning: .failed(code: -1011, message: "拉起微信支付失败"))
                        coordinator?.pendingPayContinuation = nil
                    }
                }
            }
        }
        #else
        return .failed(code: -1099, message: "未链接 WechatOpenSDK.xcframework（锁定版本 2.1.0）")
        #endif
    }
}

/// 微信授权登录适配器
@MainActor
public final class WeChatAuthAdapter: ShellAuthProvider {
    public let identifier: String
    public let channel: ShellAuthChannel = .wechat
    private let coordinator: WeChatSDKCoordinator

    public convenience init(
        identifier: String = "coreshell.adapter.wechat.auth",
        appId: String,
        universalLink: String
    ) {
        self.init(identifier: identifier, coordinator: WeChatSDKCoordinator(appId: appId, universalLink: universalLink))
    }

    internal init(identifier: String, coordinator: WeChatSDKCoordinator) {
        self.identifier = identifier
        self.coordinator = coordinator
    }

    public func activate(config: ShellConfig) {
        coordinator.activateOnce(config: config)
    }

    public func handleOpenURL(_ url: URL) -> Bool {
        coordinator.handleOpenURL(url)
    }

    public func handleUniversalLink(_ userActivity: NSUserActivity) -> Bool {
        coordinator.handleUniversalLink(userActivity)
    }

    public func authorize(params: [String: String]) async throws -> ShellAuthCredential {
        #if canImport(WechatOpenSDK)
        let req = SendAuthReq()
        req.scope = params["scope"] ?? "snsapi_userinfo"
        req.state = params["state"] ?? UUID().uuidString
        return try await withCheckedThrowingContinuation { continuation in
            coordinator.pendingAuthContinuation?.resume(throwing: ShellAuthError.cancelled)
            coordinator.pendingAuthContinuation = continuation
            WXApi.send(req) { [weak coordinator] sent in
                if !sent {
                    Task { @MainActor [weak coordinator] in
                        coordinator?.pendingAuthContinuation?.resume(throwing: ShellAuthError.failed(code: -2011, message: "拉起微信授权失败"))
                        coordinator?.pendingAuthContinuation = nil
                    }
                }
            }
        }
        #else
        throw ShellAuthError.failed(code: -2099, message: "未链接 WechatOpenSDK.xcframework（锁定版本 2.1.0）")
        #endif
    }
}

/// 微信会话/朋友圈分享适配器
@MainActor
public final class WeChatShareAdapter: ShellShareProvider {
    public let identifier: String
    public let supportedChannels: Set<ShellShareChannel> = [.wechatSession, .wechatTimeline]
    private let coordinator: WeChatSDKCoordinator

    public convenience init(
        identifier: String = "coreshell.adapter.wechat.share",
        appId: String,
        universalLink: String
    ) {
        self.init(identifier: identifier, coordinator: WeChatSDKCoordinator(appId: appId, universalLink: universalLink))
    }

    internal init(identifier: String, coordinator: WeChatSDKCoordinator) {
        self.identifier = identifier
        self.coordinator = coordinator
    }

    public func activate(config: ShellConfig) {
        coordinator.activateOnce(config: config)
    }

    public func handleOpenURL(_ url: URL) -> Bool {
        coordinator.handleOpenURL(url)
    }

    public func handleUniversalLink(_ userActivity: NSUserActivity) -> Bool {
        coordinator.handleUniversalLink(userActivity)
    }

    public func share(_ content: ShellShareContent, to channel: ShellShareChannel) async -> Bool {
        #if canImport(WechatOpenSDK)
        let message = WXMediaMessage()
        message.title = content.title
        message.description = content.description ?? ""
        if let thumb = content.thumbnailData {
            message.thumbData = thumb
        }
        if let url = content.webpageURL {
            let webObj = WXWebpageObject()
            webObj.webpageUrl = url.absoluteString
            message.mediaObject = webObj
        }
        let req = SendMessageToWXReq()
        req.bText = (content.webpageURL == nil)
        req.text = content.title
        req.message = message
        req.scene = Int32((channel == .wechatTimeline ? WXSceneTimeline : WXSceneSession).rawValue)

        return await withCheckedContinuation { continuation in
            coordinator.pendingShareContinuation?.resume(returning: false)
            coordinator.pendingShareContinuation = continuation
            WXApi.send(req) { [weak coordinator] sent in
                if !sent {
                    Task { @MainActor [weak coordinator] in
                        coordinator?.pendingShareContinuation?.resume(returning: false)
                        coordinator?.pendingShareContinuation = nil
                    }
                }
            }
        }
        #else
        return false
        #endif
    }
}

/// 一键注册微信支付 + 授权 + 分享（共享同一个底层 `WXApi` 协调实例）
@MainActor
public enum WeChatAdapters {
    public static func registerAll(
        appId: String,
        universalLink: String,
        in services: ShellServices = .shared
    ) {
        let sharedCoordinator = WeChatSDKCoordinator(appId: appId, universalLink: universalLink)
        ShellPay.register(WeChatPayAdapter(identifier: "coreshell.adapter.wechat.pay", coordinator: sharedCoordinator), in: services)
        ShellAuth.register(WeChatAuthAdapter(identifier: "coreshell.adapter.wechat.auth", coordinator: sharedCoordinator), in: services)
        ShellShare.register(WeChatShareAdapter(identifier: "coreshell.adapter.wechat.share", coordinator: sharedCoordinator), in: services)
    }
}
