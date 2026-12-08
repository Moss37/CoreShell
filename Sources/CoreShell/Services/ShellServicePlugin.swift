import Foundation
import UIKit

/// 所有第三方 SDK Adapter 的基础生命周期协议（纯协议 SPI，底座零三方二进制依赖）
/// - 严禁在 `init()` 中直接初始化三方 SDK；必须在 `activate(config:)` 中完成真正初始化以符合两阶段隐私合规要求
@MainActor
public protocol ShellServicePlugin: AnyObject {
    /// 插件唯一标识（如 "wechat", "alipay", "sensors", "jpush"）
    var identifier: String { get }

    /// 用户同意隐私协议后由 CoreShell 统一触发初始化
    func activate(config: ShellConfig)

    /// 接管 URL Scheme 回调（如微信/支付宝返回 App），消费后返回 `true` 阻断后续路由深链
    func handleOpenURL(_ url: URL) -> Bool

    /// 接管 Universal Links 回调（如微信 OpenSDK 强依赖），消费后返回 `true`
    func handleUniversalLink(_ userActivity: NSUserActivity) -> Bool

    /// 接管 APNs 推送 DeviceToken
    func didRegisterRemoteNotifications(deviceToken: Data)
}

public extension ShellServicePlugin {
    func handleOpenURL(_ url: URL) -> Bool { false }
    func handleUniversalLink(_ userActivity: NSUserActivity) -> Bool { false }
    func didRegisterRemoteNotifications(deviceToken: Data) {}
}
