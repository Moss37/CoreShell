import Foundation

/// 多租户 / 多账号工作空间描述符
public struct ShellTenantDescriptor: Codable, Equatable, Hashable, Sendable {
    public let tenantID: String
    public let userID: String
    public let displayName: String

    /// 用于目录与存储前缀的清洗后安全命名空间
    public var namespaceKey: String {
        let raw = "\(tenantID)_\(userID)"
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-"))
        return raw.unicodeScalars.map { allowed.contains($0) ? String($0) : "_" }.joined()
    }

    public init(tenantID: String, userID: String, displayName: String) {
        self.tenantID = tenantID
        self.userID = userID
        self.displayName = displayName
    }
}

/// 租户切换前置事件
public struct ShellTenantWillSwitchEvent: ShellEvent {
    public let fromTenant: ShellTenantDescriptor?
    public let toTenant: ShellTenantDescriptor

    public init(fromTenant: ShellTenantDescriptor?, toTenant: ShellTenantDescriptor) {
        self.fromTenant = fromTenant
        self.toTenant = toTenant
    }
}

/// 租户切换完成事件
public struct ShellTenantDidSwitchEvent: ShellEvent {
    public let fromTenant: ShellTenantDescriptor?
    public let toTenant: ShellTenantDescriptor

    public init(fromTenant: ShellTenantDescriptor?, toTenant: ShellTenantDescriptor) {
        self.fromTenant = fromTenant
        self.toTenant = toTenant
    }
}

/// 租户级隔离 KV 存储（通过命名空间前缀实现同一设备上多租户物理键空间零冲突）
public final class ShellTenantScopedKVStorage: ShellKVStorage, @unchecked Sendable {
    public let namespacePrefix: String
    private let underlying: any ShellKVStorage

    public init(tenant: ShellTenantDescriptor, underlying: any ShellKVStorage = Shell.kvStorage) {
        self.namespacePrefix = "tenant.\(tenant.namespaceKey)."
        self.underlying = underlying
    }

    public func get<T: Codable>(_ type: T.Type, forKey key: String) -> T? {
        underlying.get(type, forKey: namespacePrefix + key)
    }

    public func set<T: Codable>(_ value: T?, forKey key: String) {
        underlying.set(value, forKey: namespacePrefix + key)
    }

    public func remove(forKey key: String) {
        underlying.remove(forKey: namespacePrefix + key)
    }
}

/// 多租户与多账号隔离协调器：
/// 支持同一设备并存多个企业/账号并快速热切换，保留各租户本地磁盘数据不销毁，仅隔离存储路径并广播切换事件
public final class ShellTenantManager: @unchecked Sendable {
    public static let tenantsStorageKey = "coreshell.tenants.registered"
    public static let activeTenantStorageKey = "coreshell.tenants.active"

    private let lock = NSLock()
    private let storage: any ShellKVStorage
    private let baseDirectory: URL
    private let eventBus: ShellEventBus
    private var registeredTenants: [ShellTenantDescriptor]
    private var currentTenant: ShellTenantDescriptor?

    public init(
        storage: any ShellKVStorage = Shell.kvStorage,
        baseDirectory: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0],
        eventBus: ShellEventBus = Shell.events
    ) {
        self.storage = storage
        self.baseDirectory = baseDirectory
        self.eventBus = eventBus
        self.registeredTenants = storage.get([ShellTenantDescriptor].self, forKey: Self.tenantsStorageKey) ?? []
        self.currentTenant = storage.get(ShellTenantDescriptor.self, forKey: Self.activeTenantStorageKey)
    }

    public var activeTenant: ShellTenantDescriptor? {
        lock.withLock { currentTenant }
    }

    public var allTenants: [ShellTenantDescriptor] {
        lock.withLock { registeredTenants }
    }

    /// 注册或更新一个租户工作空间
    public func register(_ tenant: ShellTenantDescriptor) {
        let updated: [ShellTenantDescriptor] = lock.withLock {
            registeredTenants.removeAll { $0.tenantID == tenant.tenantID && $0.userID == tenant.userID }
            registeredTenants.append(tenant)
            return registeredTenants
        }
        storage.set(updated, forKey: Self.tenantsStorageKey)
    }

    /// 切换当前活跃租户（保留原租户磁盘与 KV 数据，仅广播切换生命周期事件）
    public func switchTo(_ tenant: ShellTenantDescriptor) {
        register(tenant)
        let previous = lock.withLock { currentTenant }
        guard previous != tenant else { return }

        lock.withLock { currentTenant = tenant }
        storage.set(tenant, forKey: Self.activeTenantStorageKey)
        let bus = eventBus
        Task {
            await bus.publish(ShellTenantWillSwitchEvent(fromTenant: previous, toTenant: tenant))
            await bus.publish(ShellTenantDidSwitchEvent(fromTenant: previous, toTenant: tenant))
        }
    }

    /// 为指定租户生成隔离的 KV 存储实例
    public func kvStorage(for tenant: ShellTenantDescriptor) -> ShellTenantScopedKVStorage {
        ShellTenantScopedKVStorage(tenant: tenant, underlying: storage)
    }

    /// 为指定租户生成独立的磁盘缓存实例
    public func diskCache(for tenant: ShellTenantDescriptor, maxBytes: Int = 50 * 1024 * 1024) -> ShellDiskCache {
        ShellDiskCache(
            directoryName: "TenantCache_\(tenant.namespaceKey)",
            maxBytes: maxBytes,
            baseDirectory: baseDirectory
        )
    }

    /// 为指定租户生成独立的 SQLite 数据库路径
    public func databasePath(for tenant: ShellTenantDescriptor, fileName: String = "workspace.sqlite") -> String {
        baseDirectory
            .appendingPathComponent("Tenants", isDirectory: true)
            .appendingPathComponent(tenant.namespaceKey, isDirectory: true)
            .appendingPathComponent(fileName)
            .path
    }
}
