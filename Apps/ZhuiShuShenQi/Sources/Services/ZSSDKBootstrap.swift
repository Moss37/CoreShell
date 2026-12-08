import CoreShell
import CoreShellAlipay
import CoreShellJPush
import CoreShellOneClickAuth
import CoreShellSensors
import CoreShellUMeng
import CoreShellWeChat
import Foundation

/// 追书神器三方 SDK 统一注册与两阶段隐私合规启动器
@MainActor
public enum ZSSDKBootstrap {
    public struct Configuration: Sendable {
        public let sensorsServerURL: String
        public let umengAppKey: String
        public let jpushAppKey: String
        public let wechatAppID: String
        public let wechatUniversalLink: String
        public let alipayAppScheme: String
        public let oneClickAppKey: String
        public let channel: String

        public static let demo = Configuration(
            sensorsServerURL: "https://analytics.zhuishushenqi.com/sa?project=default",
            umengAppKey: "zs-demo-umeng-appkey",
            jpushAppKey: "zs-demo-jpush-appkey",
            wechatAppID: "wx_zhuishu_demo_appid",
            wechatUniversalLink: "https://app.zhuishushenqi.com/wechat/",
            alipayAppScheme: "zhuishushenqi",
            oneClickAppKey: "zs-demo-oneclick-appkey",
            channel: "App Store"
        )
    }

    /// 第一阶段：仅向 CoreShellServices 总线注册 6 大三方 SDK Adapter，不触发任何底层 SDK 初始化
    public static func registerAllAdapters(
        configuration: Configuration = .demo,
        in services: ShellServices = .shared
    ) {
        // 1) 神策埋点（官方 SPM）
        ShellAnalytics.register(
            SensorsAnalyticsAdapter(
                serverURL: configuration.sensorsServerURL,
                enableLog: false,
                enableAutoTrack: false
            ),
            in: services
        )

        // 2) 友盟统计（官方 SPM）
        ShellAnalytics.register(
            UMengAnalyticsAdapter(
                appKey: configuration.umengAppKey,
                channel: configuration.channel
            ),
            in: services
        )

        // 3) 极光推送（官方 SPM）
        ShellPush.register(
            JPushAdapter(
                appKey: configuration.jpushAppKey,
                channel: configuration.channel
            ),
            in: services
        )

        // 4) 微信支付 / 微信授权 / 微信分享（官方 binaryTarget）
        WeChatAdapters.registerAll(
            appId: configuration.wechatAppID,
            universalLink: configuration.wechatUniversalLink,
            in: services
        )

        // 5) 支付宝支付（官方 binaryTarget）
        ShellPay.register(
            AlipayAdapter(appScheme: configuration.alipayAppScheme),
            in: services
        )

        // 6) 运营商一键登录（官方 binaryTarget）
        ShellAuth.register(
            OneClickAuthAdapter(appKey: configuration.oneClickAppKey),
            in: services
        )
    }

    /// 第二阶段：用户同意《隐私政策》后统一幂等激活所有已注册的三方 SDK
    public static func activateAfterPrivacyAgreed(
        in services: ShellServices = .shared,
        config: ShellConfig? = nil
    ) {
        services.activateAfterPrivacyAgreed(config: config)
    }
}
