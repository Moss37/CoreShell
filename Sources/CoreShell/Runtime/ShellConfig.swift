import Foundation

public enum ShellEnvironment: String, Sendable {
    case dev
    case staging
    case production
}

public struct ShellConfig: Sendable {
    public let appName: String
    public let environment: ShellEnvironment
    public let baseURL: URL
    public let theme: ShellTheme
    public let logLevel: ShellLogLevel
    public let responseDecoder: any ShellResponseDecoder
    public let privacyConsentRequired: Bool

    public init(
        appName: String,
        environment: ShellEnvironment,
        baseURL: URL,
        theme: ShellTheme = .defaultBrand(),
        logLevel: ShellLogLevel? = nil,
        responseDecoder: any ShellResponseDecoder = StandardEnvelopeDecoder(),
        privacyConsentRequired: Bool = false
    ) {
        self.appName = appName
        self.environment = environment
        self.baseURL = baseURL
        self.theme = theme
        self.logLevel = logLevel.or(environment == .production ? .warning : .debug)
        self.responseDecoder = responseDecoder
        self.privacyConsentRequired = privacyConsentRequired
    }
}

public enum ShellServiceScope: Sendable {
    case singleton
    case transient
}

/// 线程安全轻量服务容器（单飞 singleton 工厂初始化、防跨线程死锁递归协调器、循环依赖检测与可选注册冻结）
public final class ShellContainer: @unchecked Sendable {
    private final class Registration: @unchecked Sendable {
        let scope: ShellServiceScope
        let factory: @Sendable () -> Any
        var cachedInstance: Any?

        init(scope: ShellServiceScope, factory: @escaping @Sendable () -> Any) {
            self.scope = scope
            self.factory = factory
        }
    }

    private let registryLock = NSLock()
    /// 使用容器级可重入锁协调 singleton 首次构造：
    /// - 同线程嵌套解析 A -> B 可无缝重入；
    /// - 同线程环路 A -> B -> A 通过 `resolvingKeys` 立即检出并返回 nil；
    /// - 跨线程并发解析 A(依赖B) 与 B(依赖A) 串行进入协调区，彻底杜绝 AB-BA 跨线程锁顺序死锁。
    private let singletonInitLock = NSRecursiveLock()
    private var resolvingKeys: Set<ObjectIdentifier> = []
    private var registrations: [ObjectIdentifier: Registration] = [:]
    private var isFrozen = false

    public init() {}

    /// 冻结容器，防止启动完成后运行时误覆盖已注册服务
    public func freeze() {
        registryLock.withLock { isFrozen = true }
    }

    public func isContainerFrozen() -> Bool {
        registryLock.withLock { isFrozen }
    }

    @discardableResult
    public func register<Service>(
        _ type: Service.Type,
        scope: ShellServiceScope = .singleton,
        factory: @escaping @Sendable () -> Service
    ) -> Bool {
        let key = ObjectIdentifier(type)
        return registryLock.withLock {
            if isFrozen {
                Shell.log.warning("Ignored registration for '\(type)' because ShellContainer is frozen.", category: "Runtime")
                return false
            }
            registrations[key] = Registration(scope: scope, factory: factory)
            return true
        }
    }

    public func resolve<Service>(_ type: Service.Type) -> Service? {
        let key = ObjectIdentifier(type)
        guard let registration = registryLock.withLock({ registrations[key] }) else {
            return nil
        }

        // 热路径：已构造好的 singleton 直接无阻塞返回
        if registration.scope == .singleton {
            singletonInitLock.lock()
            if let cached = registration.cachedInstance as? Service {
                singletonInitLock.unlock()
                return cached
            }
            if resolvingKeys.contains(key) {
                singletonInitLock.unlock()
                Shell.log.error("Cyclic dependency detected while resolving '\(type)'.", category: "Runtime")
                return nil
            }
            resolvingKeys.insert(key)
            defer {
                resolvingKeys.remove(key)
                singletonInitLock.unlock()
            }
            let created = registration.factory()
            registration.cachedInstance = created
            return created as? Service
        }

        // transient 解析：同线程循环检测
        singletonInitLock.lock()
        if resolvingKeys.contains(key) {
            singletonInitLock.unlock()
            Shell.log.error("Cyclic dependency detected while resolving transient '\(type)'.", category: "Runtime")
            return nil
        }
        resolvingKeys.insert(key)
        defer {
            resolvingKeys.remove(key)
            singletonInitLock.unlock()
        }
        return registration.factory() as? Service
    }

    public func removeAll() {
        singletonInitLock.lock()
        defer { singletonInitLock.unlock() }
        registryLock.withLock {
            registrations.removeAll()
            resolvingKeys.removeAll()
            isFrozen = false
        }
    }
}
