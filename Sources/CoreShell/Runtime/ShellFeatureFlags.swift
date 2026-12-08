import Foundation

/// 远程配置与 Feature Flag 类型安全值
public enum ShellFeatureFlagValue: Codable, Equatable, Sendable {
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case json(Data)

    public var boolValue: Bool? {
        if case let .bool(v) = self { return v }
        return nil
    }

    public var intValue: Int? {
        if case let .int(v) = self { return v }
        return nil
    }

    public var doubleValue: Double? {
        if case let .double(v) = self { return v }
        return nil
    }

    public var stringValue: String? {
        if case let .string(v) = self { return v }
        return nil
    }

    public var jsonData: Data? {
        if case let .json(v) = self { return v }
        return nil
    }
}

/// 远程配置生效时机
public enum ShellFlagActivationMode: String, Codable, Equatable, Sendable {
    /// 拉取后立即生效（适用于紧急 Kill Switch / 降级熔断）
    case immediate
    /// 暂存至本地，下次冷启动时统一生效（避免会话中途 UI 跳变）
    case nextLaunch
}

/// 单条远程配置 / 灰度 / A/B 实验规则
public struct ShellFeatureFlagRule: Codable, Equatable, Sendable {
    public let key: String
    public let value: ShellFeatureFlagValue
    /// 灰度放量百分比（0...100），100 表示全量生效
    public let rolloutPercentage: Int
    public let experimentID: String?
    public let variant: String?
    public let activationMode: ShellFlagActivationMode

    public init(
        key: String,
        value: ShellFeatureFlagValue,
        rolloutPercentage: Int = 100,
        experimentID: String? = nil,
        variant: String? = nil,
        activationMode: ShellFlagActivationMode = .immediate
    ) {
        self.key = key
        self.value = value
        self.rolloutPercentage = max(0, min(100, rolloutPercentage))
        self.experimentID = experimentID
        self.variant = variant
        self.activationMode = activationMode
    }
}

/// 远程配置下发快照
public struct ShellRemoteConfigSnapshot: Codable, Equatable, Sendable {
    public let version: Int
    public let rules: [ShellFeatureFlagRule]
    public let signature: String?

    public init(version: Int, rules: [ShellFeatureFlagRule], signature: String? = nil) {
        self.version = version
        self.rules = rules
        self.signature = signature
    }
}

/// 远程配置签名校验协议
public protocol ShellRemoteConfigVerifier: Sendable {
    func verify(snapshot: ShellRemoteConfigSnapshot) -> Bool
}

/// 远程配置、Feature Flag 与 A/B 实验分流引擎
/// 优先级链：DEBUG 本地覆写 > 远程活跃缓存（含灰度分桶） > 编译期默认值
public final class ShellFeatureFlagService: @unchecked Sendable {
    public static let activeStorageKey = "coreshell.feature_flags.active"
    public static let stagedStorageKey = "coreshell.feature_flags.staged"
    public static let versionStorageKey = "coreshell.feature_flags.version"

    private let lock = NSLock()
    private let storage: any ShellKVStorage
    private var verifier: (any ShellRemoteConfigVerifier)?
    private var bucketIdentifier: String
    private var defaults: [String: ShellFeatureFlagValue] = [:]
    private var activeRules: [String: ShellFeatureFlagRule] = [:]
    private var stagedRules: [String: ShellFeatureFlagRule] = [:]
    private var debugOverrides: [String: ShellFeatureFlagValue] = [:]
    private var exposedExperiments: Set<String> = []
    private var exposureHandler: (@Sendable (_ experimentID: String, _ variant: String, _ flagKey: String) -> Void)?

    public init(
        storage: any ShellKVStorage = Shell.kvStorage,
        bucketIdentifier: String = "anonymous",
        verifier: (any ShellRemoteConfigVerifier)? = nil
    ) {
        self.storage = storage
        self.bucketIdentifier = bucketIdentifier
        self.verifier = verifier

        if let savedActive = storage.get([ShellFeatureFlagRule].self, forKey: Self.activeStorageKey) {
            for rule in savedActive {
                self.activeRules[rule.key] = rule
            }
        }
        if let savedStaged = storage.get([ShellFeatureFlagRule].self, forKey: Self.stagedStorageKey) {
            for rule in savedStaged {
                self.stagedRules[rule.key] = rule
            }
        }
    }

    public func setBucketIdentifier(_ identifier: String) {
        lock.withLock {
            self.bucketIdentifier = identifier
            self.exposedExperiments.removeAll()
        }
    }

    public func setExposureHandler(_ handler: (@Sendable (_ experimentID: String, _ variant: String, _ flagKey: String) -> Void)?) {
        lock.withLock { self.exposureHandler = handler }
    }

    public func registerDefaults(_ values: [String: ShellFeatureFlagValue]) {
        lock.withLock {
            for (k, v) in values {
                defaults[k] = v
            }
        }
    }

    /// 冷启动时调用：将上次拉取的 `.nextLaunch` 规则晋升为活跃规则
    public func activateStagedRulesOnLaunch() {
        let toPersist: [ShellFeatureFlagRule] = lock.withLock {
            guard !stagedRules.isEmpty else { return Array(activeRules.values) }
            for (key, rule) in stagedRules {
                activeRules[key] = rule
            }
            stagedRules.removeAll()
            return Array(activeRules.values)
        }
        storage.set(toPersist, forKey: Self.activeStorageKey)
        storage.remove(forKey: Self.stagedStorageKey)
    }

    /// 应用远程配置快照（先执行签名校验，再按 activationMode 分流立即生效或下次启动生效）
    @discardableResult
    public func applyRemoteSnapshot(_ snapshot: ShellRemoteConfigSnapshot) -> Bool {
        if let verifier, !verifier.verify(snapshot: snapshot) {
            Shell.log.warning("Remote config snapshot v\(snapshot.version) failed signature verification.", category: "FeatureFlags")
            return false
        }

        let (activeList, stagedList): ([ShellFeatureFlagRule], [ShellFeatureFlagRule]) = lock.withLock {
            for rule in snapshot.rules {
                switch rule.activationMode {
                case .immediate:
                    activeRules[rule.key] = rule
                case .nextLaunch:
                    stagedRules[rule.key] = rule
                }
            }
            return (Array(activeRules.values), Array(stagedRules.values))
        }

        storage.set(activeList, forKey: Self.activeStorageKey)
        storage.set(stagedList, forKey: Self.stagedStorageKey)
        storage.set(snapshot.version, forKey: Self.versionStorageKey)
        return true
    }

    /// DEBUG 调试覆写（最高优先级）
    public func setDebugOverride(_ value: ShellFeatureFlagValue, forKey key: String) {
        lock.withLock { debugOverrides[key] = value }
    }

    public func removeDebugOverride(forKey key: String) {
        lock.withLock { _ = debugOverrides.removeValue(forKey: key) }
    }

    public func clearDebugOverrides() {
        lock.withLock { debugOverrides.removeAll() }
    }

    /// 计算一致性灰度分桶（0..<100），基于 FNV-1a 64-bit 哈希，保证同一用户+Key 分桶结果稳定
    public static func bucket(forKey key: String, identifier: String) -> Int {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in "\(key):\(identifier)".utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1_099_511_628_211
        }
        return Int(hash % 100)
    }

    public func value(forKey key: String) -> ShellFeatureFlagValue? {
        let resolved: (value: ShellFeatureFlagValue?, exposure: (String, String)?, handler: (@Sendable (String, String, String) -> Void)?) = lock.withLock {
            if let overrideValue = debugOverrides[key] {
                return (overrideValue, nil, nil)
            }
            if let rule = activeRules[key] {
                let bucketIndex = Self.bucket(forKey: key, identifier: bucketIdentifier)
                if bucketIndex < rule.rolloutPercentage {
                    var exposure: (String, String)?
                    if let expID = rule.experimentID, let variant = rule.variant {
                        let dedupKey = "\(expID):\(variant)"
                        if exposedExperiments.insert(dedupKey).inserted {
                            exposure = (expID, variant)
                        }
                    }
                    return (rule.value, exposure, exposureHandler)
                }
            }
            return (defaults[key], nil, nil)
        }

        if let (expID, variant) = resolved.exposure {
            resolved.handler?(expID, variant, key)
            Task { @MainActor in
                ShellAnalytics.track(
                    "ab_experiment_exposure",
                    properties: [
                        "experiment_id": expID,
                        "variant": variant,
                        "flag_key": key
                    ]
                )
            }
        }
        return resolved.value
    }

    public func bool(forKey key: String, default fallback: Bool = false) -> Bool {
        value(forKey: key)?.boolValue ?? fallback
    }

    public func int(forKey key: String, default fallback: Int = 0) -> Int {
        value(forKey: key)?.intValue ?? fallback
    }

    public func string(forKey key: String, default fallback: String = "") -> String {
        value(forKey: key)?.stringValue ?? fallback
    }

    public func decodeJSON<T: Decodable>(_ type: T.Type, forKey key: String) -> T? {
        guard let data = value(forKey: key)?.jsonData else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}
