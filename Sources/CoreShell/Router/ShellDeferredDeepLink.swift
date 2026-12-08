import Foundation

/// 外部渠道归因参数模型（自动提取 UTM 与邀请码参数）
public struct ShellAttributionPayload: Codable, Equatable, Sendable {
    public let source: String?
    public let medium: String?
    public let campaign: String?
    public let inviteCode: String?
    public let rawQuery: [String: String]

    public init(
        source: String? = nil,
        medium: String? = nil,
        campaign: String? = nil,
        inviteCode: String? = nil,
        rawQuery: [String: String] = [:]
    ) {
        self.source = source
        self.medium = medium
        self.campaign = campaign
        self.inviteCode = inviteCode
        self.rawQuery = rawQuery
    }

    public static func parse(from url: URL) -> ShellAttributionPayload {
        var queryDict: [String: String] = [:]
        if let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let items = components.queryItems {
            for item in items {
                if let value = item.value {
                    queryDict[item.name] = value
                }
            }
        }
        return ShellAttributionPayload(
            source: queryDict["utm_source"] ?? queryDict["source"],
            medium: queryDict["utm_medium"],
            campaign: queryDict["utm_campaign"],
            inviteCode: queryDict["invite_code"] ?? queryDict["ref"],
            rawQuery: queryDict
        )
    }
}

/// 待续跳的延迟深链记录（带过期时间保护）
public struct ShellDeferredDeepLinkRecord: Codable, Equatable, Sendable {
    public let url: URL
    public let attribution: ShellAttributionPayload
    public let capturedAt: Date
    public let expiresAt: Date

    public init(url: URL, attribution: ShellAttributionPayload, capturedAt: Date, expiresAt: Date) {
        self.url = url
        self.attribution = attribution
        self.capturedAt = capturedAt
        self.expiresAt = expiresAt
    }
}

/// 延迟深链与归因管理器：
/// 在隐私协议授权、引导页或首次登录前持久化外部唤起 URL 与渠道归因参数，待业务就绪后无损还原跳转
public final class ShellDeferredDeepLinkManager: @unchecked Sendable {
    public static let storageKey = "coreshell.deeplink.deferred_record"

    private let storage: any ShellKVStorage
    private let clock: any ShellClock
    private let defaultTTLSeconds: TimeInterval

    public init(
        storage: any ShellKVStorage = Shell.kvStorage,
        clock: any ShellClock = SystemShellClock(),
        defaultTTLSeconds: TimeInterval = 24 * 3600
    ) {
        self.storage = storage
        self.clock = clock
        self.defaultTTLSeconds = max(60, defaultTTLSeconds)
    }

    /// 捕获并暂存外部深链（自动解析 UTM / 邀请码归因并设置 TTL）
    @discardableResult
    public func capture(url: URL, ttlSeconds: TimeInterval? = nil) -> ShellDeferredDeepLinkRecord {
        let now = clock.now()
        let record = ShellDeferredDeepLinkRecord(
            url: url,
            attribution: ShellAttributionPayload.parse(from: url),
            capturedAt: now,
            expiresAt: now.addingTimeInterval(ttlSeconds ?? defaultTTLSeconds)
        )
        storage.set(record, forKey: Self.storageKey)
        return record
    }

    /// 查看当前未过期的待处理延迟深链
    public func pendingRecord() -> ShellDeferredDeepLinkRecord? {
        guard let record = storage.get(ShellDeferredDeepLinkRecord.self, forKey: Self.storageKey) else {
            return nil
        }
        if record.expiresAt <= clock.now() {
            storage.remove(forKey: Self.storageKey)
            return nil
        }
        return record
    }

    /// 业务就绪（如完成隐私同意与登录）后消费延迟深链并通过路由器跳转
    @MainActor
    @discardableResult
    public func consumeIfReady(
        via router: any ShellRouterProtocol = Shell.router,
        style: ShellRoutePresentationStyle = .push
    ) -> ShellDeferredDeepLinkRecord? {
        guard let record = pendingRecord() else { return nil }
        storage.remove(forKey: Self.storageKey)
        _ = router.open(url: record.url, style: style)
        return record
    }

    public func clear() {
        storage.remove(forKey: Self.storageKey)
    }
}
