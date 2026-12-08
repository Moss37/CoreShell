import CoreShell
import Foundation
import UIKit
#if canImport(AlipaySDK)
import AlipaySDK
#endif

/// 支付宝官方 SDK Adapter（锁定 `AlipaySDK` 15.8.17）：
/// - 支持支付宝客户端回调与内置 H5 收银台降级，自动由 `ShellSceneDelegate` / `ShellAppDelegate` 转发 `openURL`
@MainActor
public final class AlipayAdapter: ShellPayProvider {
    public let identifier: String
    public let appScheme: String
    public var channel: ShellPayChannel { .alipay }
    public var isInstalled: Bool { true } // 支付宝支持无客户端时 H5 降级支付

    private var pendingContinuation: CheckedContinuation<ShellPayResult, Never>?

    public init(
        identifier: String = "coreshell.adapter.alipay",
        appScheme: String
    ) {
        self.identifier = identifier
        self.appScheme = appScheme
    }

    public func activate(config: ShellConfig) {
        #if !canImport(AlipaySDK)
        Shell.log.warning("AlipaySDK.xcframework not linked; place official binary under Adapters/CoreShellAlipay/Vendor/.", category: "Services")
        #endif
    }

    public func handleOpenURL(_ url: URL) -> Bool {
        #if canImport(AlipaySDK)
        guard url.host == "safepay" else { return false }
        AlipaySDK.defaultService().processOrder(withPaymentResult: url) { [weak self] resultDict in
            let parsed = Self.parseResult(resultDict)
            Task { @MainActor [weak self] in
                self?.pendingContinuation?.resume(returning: parsed)
                self?.pendingContinuation = nil
            }
        }
        return true
        #else
        return false
        #endif
    }

    public func pay(order: ShellPayOrder) async -> ShellPayResult {
        #if canImport(AlipaySDK)
        guard let orderString = order.payload["orderString"], !orderString.isEmpty else {
            return .failed(code: -1020, message: "缺少支付宝 orderString 参数")
        }
        return await withCheckedContinuation { continuation in
            pendingContinuation?.resume(returning: .cancelled)
            pendingContinuation = continuation
            AlipaySDK.defaultService().payOrder(orderString, fromScheme: appScheme) { [weak self] resultDict in
                let parsed = Self.parseResult(resultDict)
                Task { @MainActor [weak self] in
                    self?.pendingContinuation?.resume(returning: parsed)
                    self?.pendingContinuation = nil
                }
            }
        }
        #else
        return .failed(code: -1099, message: "未链接 AlipaySDK.xcframework（锁定版本 15.8.17）")
        #endif
    }

    private nonisolated static func parseResult(_ dict: [AnyHashable: Any]?) -> ShellPayResult {
        let status = (dict?["resultStatus"] as? String) ?? ""
        let memo = (dict?["memo"] as? String) ?? ""
        switch status {
        case "9000":
            return .success(transactionId: dict?["result"] as? String)
        case "6001":
            return .cancelled
        default:
            let code = Int(status) ?? -1021
            return .failed(code: code, message: memo.isEmpty ? "支付宝支付失败 (\(status))" : memo)
        }
    }
}
