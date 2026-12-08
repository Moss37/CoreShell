@testable import CoreShell
@testable import CoreShellTesting
import Foundation
import UIKit
import XCTest

// MARK: - Test Adapters (Zero Third-Party SDK Dependencies)

@MainActor
private final class StubPayAdapter: ShellPayProvider {
    let identifier: String
    let channel: ShellPayChannel
    var isInstalled: Bool
    var activateCount = 0
    var handledURLs: [URL] = []
    var handledUniversalLinks: [URL] = []
    var receivedDeviceTokens: [Data] = []
    var nextResult: ShellPayResult = .success(transactionId: "tx_001")

    init(identifier: String, channel: ShellPayChannel, isInstalled: Bool = true) {
        self.identifier = identifier
        self.channel = channel
        self.isInstalled = isInstalled
    }

    func activate(config: ShellConfig) {
        activateCount += 1
    }

    func handleOpenURL(_ url: URL) -> Bool {
        guard url.scheme == "wx123456" else { return false }
        handledURLs.append(url)
        return true
    }

    func handleUniversalLink(_ userActivity: NSUserActivity) -> Bool {
        guard let url = userActivity.webpageURL, url.path.hasPrefix("/wx-callback") else { return false }
        handledUniversalLinks.append(url)
        return true
    }

    func didRegisterRemoteNotifications(deviceToken: Data) {
        receivedDeviceTokens.append(deviceToken)
    }

    func pay(order: ShellPayOrder) async -> ShellPayResult {
        nextResult
    }
}

@MainActor
private final class StubAuthAdapter: ShellAuthProvider {
    let identifier: String
    let channel: ShellAuthChannel
    var activateCount = 0
    var tokenToReturn: String

    init(identifier: String, channel: ShellAuthChannel, tokenToReturn: String = "one_click_token_999") {
        self.identifier = identifier
        self.channel = channel
        self.tokenToReturn = tokenToReturn
    }

    func activate(config: ShellConfig) {
        activateCount += 1
    }

    func authorize(params: [String: String]) async throws -> ShellAuthCredential {
        ShellAuthCredential(channel: channel, code: tokenToReturn, extra: params)
    }
}

@MainActor
private final class StubAnalyticsAdapter: ShellAnalyticsProvider {
    let identifier: String
    var activateCount = 0
    var trackedEvents: [String] = []
    var trackedPages: [String] = []
    var identifiedUsers: [String?] = []
    var recordedErrors: [String] = []

    init(identifier: String) {
        self.identifier = identifier
    }

    func activate(config: ShellConfig) {
        activateCount += 1
    }

    func track(event: String, properties: [String: any Sendable]) {
        trackedEvents.append(event)
    }

    func trackPageView(pageName: String, properties: [String: any Sendable]) {
        trackedPages.append(pageName)
    }

    func identify(userId: String?, traits: [String: any Sendable]) {
        identifiedUsers.append(userId)
    }

    func recordError(_ error: Error, context: [String: String]) {
        recordedErrors.append(error.localizedDescription)
    }
}

@MainActor
private final class StubShareAdapter: ShellShareProvider {
    let identifier = "stub.share"
    let supportedChannels: Set<ShellShareChannel> = [.wechatSession, .custom("enterprise_im")]
    var activateCount = 0
    var sharedTitles: [String] = []

    func activate(config: ShellConfig) {
        activateCount += 1
    }

    func share(_ content: ShellShareContent, to channel: ShellShareChannel) async -> Bool {
        sharedTitles.append("\(channel):\(content.title)")
        return true
    }
}

@MainActor
private final class StubPushAdapter: ShellPushProvider {
    let identifier = "stub.push"
    var activateCount = 0
    var boundAliases: [String] = []
    var unbindCount = 0
    var lastTags: Set<String> = []
    var receivedTokens: [Data] = []

    func activate(config: ShellConfig) {
        activateCount += 1
    }

    func didRegisterRemoteNotifications(deviceToken: Data) {
        receivedTokens.append(deviceToken)
    }

    func bindAlias(_ alias: String) {
        boundAliases.append(alias)
    }

    func unbindAlias() {
        unbindCount += 1
    }

    func setTags(_ tags: Set<String>) {
        lastTags = tags
    }
}

final class ShellServicesTests: XCTestCase {

    // MARK: - 1. 两阶段隐私合规门禁、幂等激活、APNs Token 暂存补发与动态注册

    @MainActor
    func testTwoPhasePrivacyGateIdempotentActivationBufferedTokenAndLateRegistration() async throws {
        let config = ShellConfig(
            appName: "PrivacyGateApp",
            environment: .dev,
            baseURL: URL(string: "https://api.example.com")!,
            privacyConsentRequired: true
        )
        let runtime = ShellRuntime(config: config, kvStorage: InMemoryKVStorage(), keychain: InMemoryKeychainStorage())
        let services = runtime.services

        let payAdapter = StubPayAdapter(identifier: "wechat.pay", channel: .wechat)
        let authAdapter = StubAuthAdapter(identifier: "oneclick.auth", channel: .oneClickPhone)
        let analyticsAdapter = StubAnalyticsAdapter(identifier: "sensors")
        let pushAdapter = StubPushAdapter()

        ShellPay.register(payAdapter, in: services)
        ShellAuth.register(authAdapter, in: services)
        ShellAnalytics.register(analyticsAdapter, in: services)
        ShellPush.register(pushAdapter, in: services)

        // 1) 同意隐私前：绝不激活任何三方 SDK，且所有能力调用被合规门禁拦截
        XCTAssertFalse(services.isPrivacyAgreed)
        XCTAssertEqual(payAdapter.activateCount, 0)
        XCTAssertEqual(authAdapter.activateCount, 0)
        XCTAssertEqual(analyticsAdapter.activateCount, 0)
        XCTAssertEqual(pushAdapter.activateCount, 0)

        let blockedPay = await ShellPay.pay(ShellPayOrder(channel: .wechat, payload: [:]), in: services)
        if case let .failed(code, _) = blockedPay {
            XCTAssertEqual(code, -1003)
        } else {
            XCTFail("Expected privacy gate block for pay before consent")
        }

        do {
            _ = try await ShellAuth.authorize(via: .oneClickPhone, in: services)
            XCTFail("Expected privacyConsentRequired")
        } catch let err as ShellAuthError {
            XCTAssertEqual(err, .privacyConsentRequired)
        }

        ShellAnalytics.track("should_be_dropped_before_consent", in: services)
        ShellPush.bindAlias("user_before_consent", in: services)
        XCTAssertTrue(analyticsAdapter.trackedEvents.isEmpty)
        XCTAssertTrue(pushAdapter.boundAliases.isEmpty)

        // 同意隐私前收到 APNs DeviceToken：先暂存不提前派发
        let rawToken = Data([0xDE, 0xAD, 0xBE, 0xEF])
        services.dispatchDeviceToken(rawToken)
        XCTAssertTrue(pushAdapter.receivedTokens.isEmpty)

        // 2) 用户点击同意隐私协议：统一激活且补发暂存的 DeviceToken
        services.activateAfterPrivacyAgreed()
        XCTAssertTrue(services.isPrivacyAgreed)
        XCTAssertEqual(payAdapter.activateCount, 1)
        XCTAssertEqual(authAdapter.activateCount, 1)
        XCTAssertEqual(analyticsAdapter.activateCount, 1)
        XCTAssertEqual(pushAdapter.activateCount, 1)
        XCTAssertEqual(pushAdapter.receivedTokens, [rawToken])

        // 重复调用 activateAfterPrivacyAgreed 必须保持幂等（不重复初始化）
        services.activateAfterPrivacyAgreed()
        XCTAssertEqual(payAdapter.activateCount, 1)
        XCTAssertEqual(pushAdapter.activateCount, 1)

        // 3) 隐私同意后动态注册新适配器应立即自动激活 1 次并收到已有 DeviceToken
        let latePayAdapter = StubPayAdapter(identifier: "alipay.late", channel: .alipay)
        ShellPay.register(latePayAdapter, in: services)
        XCTAssertEqual(latePayAdapter.activateCount, 1)
        XCTAssertEqual(latePayAdapter.receivedDeviceTokens, [rawToken])
    }

    // MARK: - 2. 生命周期回调总线：openURL / Universal Links 优先由三方 SDK 消费，未消费才回落业务深链路由

    @MainActor
    func testAppDelegateDispatchesOpenURLUniversalLinksAndDeviceTokenBeforeRouter() async {
        defer { Shell.resetOverrides() }

        final class TestServicesDelegate: ShellAppDelegate {
            override func configureShell() -> ShellConfig {
                ShellConfig(
                    appName: "LifecycleBusApp",
                    environment: .dev,
                    baseURL: URL(string: "https://api.example.com")!,
                    privacyConsentRequired: false
                )
            }
            override func rootViewController() -> UIViewController {
                UINavigationController(rootViewController: UIViewController())
            }
        }

        let spyRouter = SpyRouter()
        let delegate = TestServicesDelegate()
        _ = delegate.application(UIApplication.shared, didFinishLaunchingWithOptions: nil)
        Shell.override(router: spyRouter)

        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 568))
        delegate.attachWindow(window, initialURL: nil)
        await delegate.executeLaunchPipeline()

        let wechatPlugin = StubPayAdapter(identifier: "wechat.bus", channel: .wechat)
        ShellPay.register(wechatPlugin)

        // 1) 微信支付回调 URL 应被插件拦截消费，不进入业务路由
        let wxCallback = URL(string: "wx123456://pay/?ret=0")!
        XCTAssertTrue(delegate.application(UIApplication.shared, open: wxCallback))
        XCTAssertEqual(wechatPlugin.handledURLs, [wxCallback])
        XCTAssertTrue(spyRouter.openedRequests.isEmpty)

        // 2) 非三方 SDK 的业务深链应回落到业务路由
        let bizDeepLink = URL(string: "coreshell://order/detail")!
        XCTAssertTrue(delegate.application(UIApplication.shared, open: bizDeepLink))
        XCTAssertEqual(spyRouter.openedRequests.count, 1)
        XCTAssertEqual(spyRouter.openedRequests.first?.path, "/detail")

        // 3) 微信 Universal Link 被插件拦截消费，不进入业务路由；普通业务 Universal Link 进入业务路由
        let wxActivity = NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
        wxActivity.webpageURL = URL(string: "https://app.example.com/wx-callback/auth")!
        XCTAssertTrue(delegate.application(UIApplication.shared, continue: wxActivity, restorationHandler: { _ in }))
        XCTAssertEqual(wechatPlugin.handledUniversalLinks.count, 1)
        XCTAssertEqual(spyRouter.openedRequests.count, 1)

        let bizActivity = NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
        bizActivity.webpageURL = URL(string: "https://app.example.com/product/42")!
        XCTAssertTrue(delegate.application(UIApplication.shared, continue: bizActivity, restorationHandler: { _ in }))
        XCTAssertEqual(spyRouter.openedRequests.count, 2)
        XCTAssertEqual(spyRouter.openedRequests.last?.path, "/product/42")

        // 4) APNs DeviceToken 自动转发
        let apnsToken = Data([0x01, 0x02, 0x03, 0x04])
        delegate.application(UIApplication.shared, didRegisterForRemoteNotificationsWithDeviceToken: apnsToken)
        XCTAssertEqual(wechatPlugin.receivedDeviceTokens.last, apnsToken)
    }

    // MARK: - 3. 支付、授权登录、多通道广播埋点、分享、推送与多 Runtime 隔离

    @MainActor
    func testPayAuthMulticastAnalyticsSharePushAndRuntimeIsolation() async throws {
        let config = ShellConfig(appName: "FullServicesApp", environment: .dev, baseURL: URL(string: "https://api.example.com")!)
        let runtimeA = ShellRuntime(config: config, kvStorage: InMemoryKVStorage(), keychain: InMemoryKeychainStorage())
        let runtimeB = ShellRuntime(config: config, kvStorage: InMemoryKVStorage(), keychain: InMemoryKeychainStorage())

        let servicesA = runtimeA.services
        let servicesB = runtimeB.services

        let unionPay = StubPayAdapter(identifier: "unionpay", channel: .custom("unionpay"), isInstalled: true)
        unionPay.nextResult = .success(transactionId: "UP-20261208")
        let uninstalledWeChat = StubPayAdapter(identifier: "wechat.missing", channel: .wechat, isInstalled: false)

        let oneClick = StubAuthAdapter(identifier: "jverify", channel: .oneClickPhone, tokenToReturn: "mobile_token_abc")
        let sensors = StubAnalyticsAdapter(identifier: "sensors")
        let customLog = StubAnalyticsAdapter(identifier: "custom.log")
        let shareAdapter = StubShareAdapter()
        let pushAdapter = StubPushAdapter()

        ShellPay.register(unionPay, in: servicesA)
        ShellPay.register(uninstalledWeChat, in: servicesA)
        ShellAuth.register(oneClick, in: servicesA)
        ShellAnalytics.register(sensors, in: servicesA)
        ShellAnalytics.register(customLog, in: servicesA)
        ShellShare.register(shareAdapter, in: servicesA)
        ShellPush.register(pushAdapter, in: servicesA)

        servicesA.activateAfterPrivacyAgreed()
        servicesB.activateAfterPrivacyAgreed()

        // 支付：自定义渠道成功、未安装渠道报错、未注册渠道报错、runtimeB 隔离不可见
        XCTAssertTrue(ShellPay.isChannelAvailable(.custom("unionpay"), in: servicesA))
        XCTAssertFalse(ShellPay.isChannelAvailable(.custom("unionpay"), in: servicesB))
        XCTAssertFalse(ShellPay.isChannelAvailable(.wechat, in: servicesA))

        let payOK = await ShellPay.pay(ShellPayOrder(channel: .custom("unionpay"), payload: ["tn": "123"]), in: servicesA)
        XCTAssertEqual(payOK, .success(transactionId: "UP-20261208"))

        let payNotInstalled = await ShellPay.pay(ShellPayOrder(channel: .wechat, payload: [:]), in: servicesA)
        if case let .failed(code, _) = payNotInstalled {
            XCTAssertEqual(code, -1002)
        } else {
            XCTFail("Expected -1002 when client not installed")
        }

        let payUnregistered = await ShellPay.pay(ShellPayOrder(channel: .appleIAP, payload: [:]), in: servicesA)
        if case let .failed(code, _) = payUnregistered {
            XCTAssertEqual(code, -1001)
        } else {
            XCTFail("Expected -1001 when provider not registered")
        }

        // 登录：一键登录成功
        let cred = try await ShellAuth.authorize(via: .oneClickPhone, params: ["scene": "checkout"], in: servicesA)
        XCTAssertEqual(cred.channel, .oneClickPhone)
        XCTAssertEqual(cred.code, "mobile_token_abc")
        XCTAssertEqual(cred.extra["scene"], "checkout")

        // 埋点多通道广播：同时投递给神策与自研日志
        ShellAnalytics.track("order_pay_success", properties: ["amount": 99.0], in: servicesA)
        ShellAnalytics.trackPage("CheckoutPage", in: servicesA)
        ShellAnalytics.identify(userId: "uid_42", traits: ["vip": true], in: servicesA)
        ShellAnalytics.recordError(ShellError.timeout, context: ["step": "pay"], in: servicesA)

        XCTAssertEqual(sensors.trackedEvents, ["order_pay_success"])
        XCTAssertEqual(customLog.trackedEvents, ["order_pay_success"])
        XCTAssertEqual(sensors.trackedPages, ["CheckoutPage"])
        XCTAssertEqual(customLog.identifiedUsers, ["uid_42"])
        XCTAssertEqual(sensors.recordedErrors.count, 1)
        XCTAssertEqual(customLog.recordedErrors.count, 1)

        // 分享与推送
        let shared = await ShellShare.share(
            ShellShareContent(title: "CoreShell Release", webpageURL: URL(string: "https://example.com")),
            to: .custom("enterprise_im"),
            in: servicesA
        )
        XCTAssertTrue(shared)
        XCTAssertEqual(shareAdapter.sharedTitles.count, 1)

        let unsupportedShare = await ShellShare.share(
            ShellShareContent(title: "Unsupported"),
            to: .wechatTimeline,
            in: servicesA
        )
        XCTAssertFalse(unsupportedShare)

        ShellPush.bindAlias("uid_42", in: servicesA)
        ShellPush.setTags(["vip", "ios"], in: servicesA)
        ShellPush.unbindAlias(in: servicesA)
        XCTAssertEqual(pushAdapter.boundAliases, ["uid_42"])
        XCTAssertEqual(pushAdapter.lastTags, ["vip", "ios"])
        XCTAssertEqual(pushAdapter.unbindCount, 1)
    }
}
