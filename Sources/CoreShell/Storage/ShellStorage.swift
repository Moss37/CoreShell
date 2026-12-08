import CryptoKit
import Foundation
import LocalAuthentication
import Security
import UIKit

// MARK: - L1: KV Storage

public protocol ShellKVStorage: Sendable {
    func get<T: Codable>(_ type: T.Type, forKey key: String) -> T?
    func set<T: Codable>(_ value: T?, forKey key: String)
    func remove(forKey key: String)
}

/// 线程安全、整体原子化写穿缓存的 UserDefaults 存储实现（通过同一把同步锁与单调版本号防止旧读回填覆盖新写）
public final class UserDefaultsKVStorage: ShellKVStorage, @unchecked Sendable {
    private let defaults: UserDefaults
    private let lock = NSLock()
    private var memoryCache: [String: Any] = [:]
    private var keyVersions: [String: UInt64] = [:]

    public init(suiteName: String? = nil) {
        if let suiteName, let suite = UserDefaults(suiteName: suiteName) {
            self.defaults = suite
        } else {
            self.defaults = .standard
        }
    }

    public func get<T: Codable>(_ type: T.Type, forKey key: String) -> T? {
        let snapshot: (cached: T?, version: UInt64) = lock.withLock {
            (memoryCache[key] as? T, keyVersions[key].orZero)
        }
        if let cached = snapshot.cached {
            return cached
        }
        guard let data = defaults.data(forKey: key),
              let decoded = try? JSONDecoder().decode(T.self, from: data) else {
            return nil
        }
        // 仅当版本号未发生变更时才回填内存，杜绝并发写入后被旧读结果覆盖
        return lock.withLock {
            if keyVersions[key].orZero == snapshot.version {
                memoryCache[key] = decoded
                return decoded
            }
            return memoryCache[key] as? T
        }
    }

    public func set<T: Codable>(_ value: T?, forKey key: String) {
        guard let value else {
            remove(forKey: key)
            return
        }
        guard let data = try? JSONEncoder().encode(value) else { return }
        lock.withLock {
            defaults.set(data, forKey: key)
            keyVersions[key] = keyVersions[key].orZero &+ 1
            memoryCache[key] = value
        }
    }

    public func remove(forKey key: String) {
        lock.withLock {
            defaults.removeObject(forKey: key)
            keyVersions[key] = keyVersions[key].orZero &+ 1
            _ = memoryCache.removeValue(forKey: key)
        }
    }
}

/// 类型安全属性包装器：强制要求命名空间前缀（例如 "user.last_nickname"）
@propertyWrapper
public struct ShellDefault<Value: Codable & Sendable>: Sendable {
    private let key: String
    private let defaultValue: Value
    private let storage: (any ShellKVStorage)?

    public init(key: String, defaultValue: Value, storage: (any ShellKVStorage)? = nil) {
        precondition(key.contains("."), "ShellDefault key '\(key)' must include a namespace prefix (e.g. 'user.nickname').")
        self.key = key
        self.defaultValue = defaultValue
        self.storage = storage
    }

    public var wrappedValue: Value {
        get {
            let store = storage.or(Shell.kvStorage)
            return store.get(Value.self, forKey: key).or(defaultValue)
        }
        nonmutating set {
            let store = storage.or(Shell.kvStorage)
            store.set(newValue, forKey: key)
        }
    }
}

// MARK: - L2: Keychain Storage (普通凭证与生物识别凭证分离)

public enum ShellKeychainAccessibility: Sendable {
    case afterFirstUnlockThisDeviceOnly
    case whenUnlockedThisDeviceOnly

    internal var cfValue: CFString {
        switch self {
        case .afterFirstUnlockThisDeviceOnly:
            return kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        case .whenUnlockedThisDeviceOnly:
            return kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        }
    }
}

public enum ShellKeychainError: Error, Equatable, Sendable {
    case encodingFailed
    case osStatus(Int32)
    case biometricUnavailable
    case biometricFailed(String)
}

public protocol ShellKeychainStorage: Sendable {
    func setString(_ value: String, forKey key: String, accessibility: ShellKeychainAccessibility) throws
    func string(forKey key: String) throws -> String?
    func remove(forKey key: String) throws

    /// 生物识别保护凭证强制使用异步接口，严禁阻塞主线程
    func setBiometricString(_ value: String, forKey key: String) async throws
    func biometricString(forKey key: String, prompt: String) async throws -> String?
}

/// Keychain 底层系统调用抽象（生产默认直连 Security.framework，测试可注入可控故障替身）
public protocol ShellKeychainBackend: Sendable {
    func add(_ query: [String: Any]) -> OSStatus
    func update(_ query: [String: Any], attributes: [String: Any]) -> OSStatus
    func copyMatching(_ query: [String: Any]) -> (status: OSStatus, result: AnyObject?)
    func delete(_ query: [String: Any]) -> OSStatus
}

public struct SystemKeychainBackend: ShellKeychainBackend {
    public init() {}

    public func add(_ query: [String: Any]) -> OSStatus {
        SecItemAdd(query as CFDictionary, nil)
    }

    public func update(_ query: [String: Any], attributes: [String: Any]) -> OSStatus {
        SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    }

    public func copyMatching(_ query: [String: Any]) -> (status: OSStatus, result: AnyObject?) {
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return (status, result)
    }

    public func delete(_ query: [String: Any]) -> OSStatus {
        SecItemDelete(query as CFDictionary)
    }
}

public final class SystemKeychainStorage: ShellKeychainStorage, @unchecked Sendable {
    private let service: String
    private let accessGroup: String?
    private let backend: any ShellKeychainBackend

    public init(
        service: String = "com.enterprise.coreshell.keychain",
        accessGroup: String? = nil,
        backend: any ShellKeychainBackend = SystemKeychainBackend()
    ) {
        self.service = service
        self.accessGroup = accessGroup
        self.backend = backend
    }

    /// 写入或原位更新普通凭证：
    /// - 优先调用 `SecItemUpdate` 原位更新（绝不先删后加），若更新失败则保留旧凭证不变；
    /// - 仅在 `errSecItemNotFound` 时调用 `SecItemAdd` 首次创建。
    public func setString(
        _ value: String,
        forKey key: String,
        accessibility: ShellKeychainAccessibility = .afterFirstUnlockThisDeviceOnly
    ) throws {
        guard let data = value.data(using: .utf8) else {
            throw ShellKeychainError.encodingFailed
        }
        let query = baseQuery(forKey: key)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: accessibility.cfValue
        ]

        let updateStatus = backend.update(query, attributes: attributes)
        if updateStatus == errSecSuccess {
            return
        }
        if updateStatus != errSecItemNotFound {
            throw ShellKeychainError.osStatus(updateStatus)
        }

        var addQuery = query
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = accessibility.cfValue

        let addStatus = backend.add(addQuery)
        if addStatus == errSecSuccess {
            return
        }
        if addStatus == errSecDuplicateItem {
            // 并发场景下其他线程刚完成创建，回退做一次原位更新
            let retryUpdate = backend.update(query, attributes: attributes)
            guard retryUpdate == errSecSuccess else {
                throw ShellKeychainError.osStatus(retryUpdate)
            }
            return
        }
        throw ShellKeychainError.osStatus(addStatus)
    }

    public func string(forKey key: String) throws -> String? {
        var query = baseQuery(forKey: key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        let (status, result) = backend.copyMatching(query)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw ShellKeychainError.osStatus(status)
        }
        return String(data: data, encoding: .utf8)
    }

    public func remove(forKey key: String) throws {
        let query = baseQuery(forKey: key)
        let status = backend.delete(query)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw ShellKeychainError.osStatus(status)
        }
    }

    /// 写入或原位更新生物识别凭证（使用独立 `.biometric` 服务命名空间，确保绝不与普通凭证混用或降级保护策略）：
    /// - 已有生物识别条目时原位更新值（保留 `.biometryCurrentSet` 访问控制策略），失败时旧凭证仍可读；
    /// - 首次创建时附带 `SecAccessControl` 调用 `SecItemAdd`。
    public func setBiometricString(_ value: String, forKey key: String) async throws {
        guard let data = value.data(using: .utf8) else {
            throw ShellKeychainError.encodingFailed
        }
        var accessError: Unmanaged<CFError>?
        guard let accessControl = SecAccessControlCreateWithFlags(
            kCFAllocatorDefault,
            kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
            .biometryCurrentSet,
            &accessError
        ) else {
            throw ShellKeychainError.biometricUnavailable
        }

        let query = biometricBaseQuery(forKey: key)
        let updateAttributes: [String: Any] = [
            kSecValueData as String: data
        ]

        let updateStatus = backend.update(query, attributes: updateAttributes)
        if updateStatus == errSecSuccess {
            return
        }
        if updateStatus != errSecItemNotFound {
            throw ShellKeychainError.osStatus(updateStatus)
        }

        var addQuery = query
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessControl as String] = accessControl

        let addStatus = backend.add(addQuery)
        if addStatus == errSecSuccess {
            return
        }
        if addStatus == errSecDuplicateItem {
            let retryUpdate = backend.update(query, attributes: updateAttributes)
            guard retryUpdate == errSecSuccess else {
                throw ShellKeychainError.osStatus(retryUpdate)
            }
            return
        }
        throw ShellKeychainError.osStatus(addStatus)
    }

    public func biometricString(forKey key: String, prompt: String) async throws -> String? {
        let context = LAContext()
        var authError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &authError) else {
            throw ShellKeychainError.biometricUnavailable
        }

        let granted = try await context.evaluatePolicy(
            .deviceOwnerAuthenticationWithBiometrics,
            localizedReason: prompt
        )
        guard granted else {
            throw ShellKeychainError.biometricFailed("User authentication not granted")
        }

        var query = biometricBaseQuery(forKey: key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecUseAuthenticationContext as String] = context

        let (status, result) = backend.copyMatching(query)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw ShellKeychainError.osStatus(status)
        }
        return String(data: data, encoding: .utf8)
    }

    /// 显式删除生物识别命名空间下的凭证
    public func removeBiometric(forKey key: String) throws {
        let query = biometricBaseQuery(forKey: key)
        let status = backend.delete(query)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw ShellKeychainError.osStatus(status)
        }
    }

    private func baseQuery(forKey key: String) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        if let accessGroup {
            query[kSecAttrAccessGroup as String] = accessGroup
        }
        return query
    }

    private func biometricBaseQuery(forKey key: String) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "\(service).biometric",
            kSecAttrAccount as String: key
        ]
        if let accessGroup {
            query[kSecAttrAccessGroup as String] = accessGroup
        }
        return query
    }
}

// MARK: - L3: Disk Cache (同目录共享协调器 + Copy-on-Write 事务写入 + 持久化 TTL/LRU 元数据 + 孤立文件清理 + 防 iCloud 备份)

/// 磁盘缓存索引恢复状态（区分首次创建、正常加载、暂时不可读、格式损坏与未知版本）
public enum ShellDiskCacheIndexStatus: Equatable, Sendable {
    case freshEmpty
    case loaded(entryCount: Int)
    case temporarilyUnreadable(reason: String)
    case corrupted(reason: String)
    case unsupportedVersion(found: Int, supported: Int)

    public var isWritableAndCleanable: Bool {
        switch self {
        case .freshEmpty, .loaded:
            return true
        case .temporarilyUnreadable, .corrupted, .unsupportedVersion:
            return false
        }
    }
}

/// 磁盘缓存健康诊断快照（不含任何原始 key 或数据内容）
public struct ShellDiskCacheDiagnostics: Equatable, Sendable {
    public let indexStatus: ShellDiskCacheIndexStatus
    public let cleanupSkipped: Bool
    public let readFailureCount: Int
    public let writeFailureCount: Int
    public let lastReadFailureCategory: String?
    public let lastWriteFailureCategory: String?
    public let lastSuccessfulCommitAt: Date?

    public init(
        indexStatus: ShellDiskCacheIndexStatus,
        cleanupSkipped: Bool,
        readFailureCount: Int,
        writeFailureCount: Int,
        lastReadFailureCategory: String?,
        lastWriteFailureCategory: String?,
        lastSuccessfulCommitAt: Date?
    ) {
        self.indexStatus = indexStatus
        self.cleanupSkipped = cleanupSkipped
        self.readFailureCount = readFailureCount
        self.writeFailureCount = writeFailureCount
        self.lastReadFailureCategory = lastReadFailureCategory
        self.lastWriteFailureCategory = lastWriteFailureCategory
        self.lastSuccessfulCommitAt = lastSuccessfulCommitAt
    }
}

/// 磁盘缓存严格读写错误（明确区分预算超限、写入失败、读取失败、索引不可用与同目录 I/O 冲突）
public enum ShellDiskCacheError: Error, Equatable, Sendable {
    case exceedsBudget(byteCount: Int, maxBytes: Int)
    case dataWriteFailed(underlying: String)
    case indexCommitFailed(underlying: String)
    case dataReadFailed(underlying: String)
    case indexUnavailable(status: ShellDiskCacheIndexStatus)
    case incompatibleDirectoryFileIO(directoryPath: String)
}

/// 磁盘缓存底层文件 I/O 抽象（生产使用 `SystemDiskCacheFileIO`，测试可注入可控故障替身）
public protocol ShellDiskCacheFileIO: Sendable {
    func createDirectory(at url: URL) throws
    func writeData(_ data: Data, to url: URL) throws
    func writeIndex(_ data: Data, to url: URL) throws
    func readData(from url: URL) throws -> Data
    func readIndex(from url: URL) throws -> Data
    func removeItem(at url: URL) throws
    func fileExists(at url: URL) -> Bool
    func contentsOfDirectory(at url: URL) throws -> [URL]
}

public extension ShellDiskCacheFileIO {
    func readIndex(from url: URL) throws -> Data {
        try readData(from: url)
    }
}

public struct SystemDiskCacheFileIO: ShellDiskCacheFileIO {
    public init() {}

    public func createDirectory(at url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    public func writeData(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
    }

    public func writeIndex(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
    }

    public func readData(from url: URL) throws -> Data {
        try Data(contentsOf: url)
    }

    public func readIndex(from url: URL) throws -> Data {
        try Data(contentsOf: url)
    }

    public func removeItem(at url: URL) throws {
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    public func fileExists(at url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    public func contentsOfDirectory(at url: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
    }
}

private enum DiskCacheFileIOIdentity: Equatable {
    case system
    case object(ObjectIdentifier)
    case valueType(ObjectIdentifier)

    static func of(_ fileIO: any ShellDiskCacheFileIO) -> DiskCacheFileIOIdentity {
        if fileIO is SystemDiskCacheFileIO {
            return .system
        }
        let mirrorObj = fileIO as AnyObject
        if type(of: fileIO) is AnyClass {
            return .object(ObjectIdentifier(mirrorObj))
        }
        return .valueType(ObjectIdentifier(type(of: fileIO)))
    }
}

/// 按规范化目录路径弱引用共享的协调器注册表：确保同一磁盘目录即使被多个活跃 `ShellDiskCache` / `ShellRuntime` 同时访问，
/// 也共用同一份串行化索引，并校验 `fileIO` 兼容性，杜绝自定义 `fileIO` 绕过协调导致索引互相覆盖
private final class ShellDiskCacheCoordinatorRegistry: @unchecked Sendable {
    private final class WeakBox {
        weak var backend: ShellDiskCacheBackend?
        let ioIdentity: DiskCacheFileIOIdentity
        init(_ backend: ShellDiskCacheBackend, ioIdentity: DiskCacheFileIOIdentity) {
            self.backend = backend
            self.ioIdentity = ioIdentity
        }
    }

    static let shared = ShellDiskCacheCoordinatorRegistry()
    private let lock = NSLock()
    private var boxes: [String: WeakBox] = [:]

    func backend(
        for directoryURL: URL,
        maxBytes: Int,
        maxMemoryBytes: Int,
        clock: any ShellClock,
        fileIO: any ShellDiskCacheFileIO,
        strictFileIOCompatibility: Bool = false
    ) throws -> ShellDiskCacheBackend {
        let canonicalPath = directoryURL.standardizedFileURL.path
        let identity = DiskCacheFileIOIdentity.of(fileIO)
        return try lock.withLock {
            if let box = boxes[canonicalPath], let existing = box.backend {
                if strictFileIOCompatibility && box.ioIdentity != identity {
                    throw ShellDiskCacheError.incompatibleDirectoryFileIO(directoryPath: canonicalPath)
                }
                existing.budget.tighten(disk: maxBytes, memory: maxMemoryBytes)
                return existing
            }
            let created = ShellDiskCacheBackend(
                directoryURL: directoryURL,
                maxBytes: maxBytes,
                maxMemoryBytes: maxMemoryBytes,
                clock: clock,
                fileIO: fileIO
            )
            boxes[canonicalPath] = WeakBox(created, ioIdentity: identity)
            // 顺手清理已释放的弱引用槽位
            boxes = boxes.filter { $0.value.backend != nil }
            return created
        }
    }
}

/// 同目录使用各调用方预算的最小值，直到共享后端释放。
private final class DirectoryBudget: @unchecked Sendable {
    private let lock = NSLock()
    private var limits: (disk: Int, memory: Int)

    init(disk: Int, memory: Int) {
        limits = (max(0, disk), max(0, memory))
    }

    func tighten(disk: Int, memory: Int) {
        lock.withLock {
            limits = (min(limits.disk, max(0, disk)), min(limits.memory, max(0, memory)))
        }
    }

    func snapshot() -> (disk: Int, memory: Int) {
        lock.withLock { limits }
    }
}

private actor ShellDiskCacheBackend {
    private struct Metadata: Codable {
        let key: String
        let fileName: String
        let expiresAt: Date?
        var lastAccessedAt: Date
        let byteSize: Int
    }

    private struct PersistedIndex: Codable {
        let version: Int
        let entries: [String: Metadata]
    }

    private struct MemoryEntry {
        let data: Data
        let expiresAt: Date?
        var lastAccessedAt: Date
    }

    private static let indexVersion = 1
    private static let indexFileName = "_coreshell_cache_index_v1.json"

    private let directoryURL: URL
    private let indexFileURL: URL
    private let clock: any ShellClock
    private let fileIO: any ShellDiskCacheFileIO
    let budget: DirectoryBudget
    private var maxBytes: Int
    private var maxMemoryBytes: Int
    private var memoryCache: [String: MemoryEntry] = [:]
    private var index: [String: Metadata] = [:]
    private var indexStatus: ShellDiskCacheIndexStatus = .freshEmpty
    private var cleanupSkipped = false
    private var readFailureCount = 0
    private var writeFailureCount = 0
    private var lastReadFailureCategory: String?
    private var lastWriteFailureCategory: String?
    private var lastSuccessfulCommitAt: Date?
    private nonisolated(unsafe) var memoryWarningObserver: NSObjectProtocol?

    init(
        directoryURL: URL,
        maxBytes: Int,
        maxMemoryBytes: Int,
        clock: any ShellClock = SystemShellClock(),
        fileIO: any ShellDiskCacheFileIO = SystemDiskCacheFileIO()
    ) {
        self.directoryURL = directoryURL
        self.indexFileURL = directoryURL.appendingPathComponent(Self.indexFileName)
        self.clock = clock
        self.fileIO = fileIO
        self.budget = DirectoryBudget(disk: maxBytes, memory: maxMemoryBytes)
        self.maxBytes = max(0, maxBytes)
        self.maxMemoryBytes = max(0, maxMemoryBytes)

        try? fileIO.createDirectory(at: directoryURL)
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        var mutableURL = directoryURL
        try? mutableURL.setResourceValues(resourceValues)

        let reconciliation = Self.loadAndReconcileIndex(
            directoryURL: directoryURL,
            indexFileURL: directoryURL.appendingPathComponent(Self.indexFileName),
            maxBytes: max(0, maxBytes),
            now: clock.now,
            fileIO: fileIO
        )
        self.index = reconciliation.entries
        self.indexStatus = reconciliation.status
        self.cleanupSkipped = reconciliation.cleanupSkipped
        if case .temporarilyUnreadable = reconciliation.status {
            self.readFailureCount += 1
            self.lastReadFailureCategory = "indexTemporarilyUnreadable"
        } else if case .corrupted = reconciliation.status {
            self.readFailureCount += 1
            self.lastReadFailureCategory = "indexCorrupted"
        } else if case .unsupportedVersion = reconciliation.status {
            self.readFailureCount += 1
            self.lastReadFailureCategory = "indexUnsupportedVersion"
        }

        self.memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { await self?.clearMemory() }
        }
    }

    deinit {
        if let memoryWarningObserver {
            NotificationCenter.default.removeObserver(memoryWarningObserver)
        }
    }

    func isExcludedFromBackup() -> Bool {
        (try? directoryURL.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup).orFalse
    }

    private func attemptIndexRecoveryIfNeeded() {
        guard !indexStatus.isWritableAndCleanable else { return }
        let reconciliation = Self.loadAndReconcileIndex(
            directoryURL: directoryURL,
            indexFileURL: indexFileURL,
            maxBytes: maxBytes,
            now: clock.now,
            fileIO: fileIO
        )
        if reconciliation.status.isWritableAndCleanable {
            index = reconciliation.entries
            indexStatus = reconciliation.status
            cleanupSkipped = reconciliation.cleanupSkipped
        } else {
            indexStatus = reconciliation.status
            cleanupSkipped = reconciliation.cleanupSkipped
        }
    }

    private func applyDirectoryBudget() {
        let limits = budget.snapshot()
        guard limits != (maxBytes, maxMemoryBytes) else { return }
        maxBytes = limits.disk
        maxMemoryBytes = limits.memory
        if maxMemoryBytes == 0 { memoryCache.removeAll() }
        evictMemoryIfNeeded()
        if indexStatus.isWritableAndCleanable {
            evictDiskIfNeeded()
            persistIndex()
        }
    }

    func diagnostics() -> ShellDiskCacheDiagnostics {
        ShellDiskCacheDiagnostics(
            indexStatus: indexStatus,
            cleanupSkipped: cleanupSkipped,
            readFailureCount: readFailureCount,
            writeFailureCount: writeFailureCount,
            lastReadFailureCategory: lastReadFailureCategory,
            lastWriteFailureCategory: lastWriteFailureCategory,
            lastSuccessfulCommitAt: lastSuccessfulCommitAt
        )
    }

    /// 严格 Copy-on-Write 写入：
    /// 1) 若索引当前不可用，先尝试恢复；仍不可用则抛 `.indexUnavailable`（绝不覆盖未读取的旧索引）；
    /// 2) 超预算直接抛 `.exceedsBudget`，不动旧值；
    /// 3) 写入独立新数据文件（不覆写旧版本文件），失败抛 `.dataWriteFailed`；
    /// 4) 原子提交新索引（含 LRU 淘汰结果），失败时删除未提交新文件、保持旧索引与旧数据完好并抛 `.indexCommitFailed`；
    /// 5) 仅在索引提交成功后才清理被替换的旧数据文件与被淘汰文件。
    func setStrict(_ data: Data, forKey key: String, ttl: TimeInterval?) throws {
        attemptIndexRecoveryIfNeeded()
        guard indexStatus.isWritableAndCleanable else {
            writeFailureCount += 1
            lastWriteFailureCategory = "indexUnavailable"
            throw ShellDiskCacheError.indexUnavailable(status: indexStatus)
        }

        applyDirectoryBudget()
        guard maxBytes > 0, data.count <= maxBytes else {
            writeFailureCount += 1
            lastWriteFailureCategory = "exceedsBudget"
            throw ShellDiskCacheError.exceedsBudget(byteCount: data.count, maxBytes: maxBytes)
        }

        let now = clock.now
        let expiresAt = ttl.map { now.addingTimeInterval($0) }
        let newFileName = Self.uniqueFileName(forKey: key)
        let newFileURL = directoryURL.appendingPathComponent(newFileName)

        do {
            try fileIO.writeData(data, to: newFileURL)
        } catch {
            try? fileIO.removeItem(at: newFileURL)
            writeFailureCount += 1
            lastWriteFailureCategory = "dataWriteFailed"
            throw ShellDiskCacheError.dataWriteFailed(underlying: error.localizedDescription)
        }

        let previousMeta = index[key]
        var candidateIndex = index
        candidateIndex[key] = Metadata(
            key: key,
            fileName: newFileName,
            expiresAt: expiresAt,
            lastAccessedAt: now,
            byteSize: data.count
        )

        // 先在候选索引上计算 LRU 淘汰集合，暂不删除磁盘文件，等索引提交成功后再清理
        var evictedMetas: [Metadata] = []
        var totalSize = candidateIndex.values.reduce(0) { $0 + $1.byteSize }
        if totalSize > maxBytes {
            let sortedByLRU = candidateIndex.values.sorted { $0.lastAccessedAt < $1.lastAccessedAt }
            for item in sortedByLRU where totalSize > maxBytes {
                if item.key == key { continue }
                candidateIndex.removeValue(forKey: item.key)
                evictedMetas.append(item)
                totalSize -= item.byteSize
            }
        }

        do {
            try persistIndexStrict(candidateIndex)
        } catch {
            // 索引提交失败：立即清理未提交的新数据文件，保留旧索引、旧数据与内存快照完整可用
            try? fileIO.removeItem(at: newFileURL)
            writeFailureCount += 1
            lastWriteFailureCategory = "indexCommitFailed"
            throw ShellDiskCacheError.indexCommitFailed(underlying: error.localizedDescription)
        }

        // 索引已原子提交成功，同步内存状态并清理旧版本和被淘汰文件
        index = candidateIndex
        indexStatus = .loaded(entryCount: candidateIndex.count)
        lastSuccessfulCommitAt = now
        for evicted in evictedMetas {
            memoryCache.removeValue(forKey: evicted.key)
            try? fileIO.removeItem(at: directoryURL.appendingPathComponent(evicted.fileName))
        }
        if let previousMeta, previousMeta.fileName != newFileName {
            try? fileIO.removeItem(at: directoryURL.appendingPathComponent(previousMeta.fileName))
        }
        storeInMemory(data: data, forKey: key, expiresAt: expiresAt, now: now)
    }

    @discardableResult
    func set(_ data: Data, forKey key: String, ttl: TimeInterval?) -> Bool {
        do {
            try setStrict(data, forKey: key, ttl: ttl)
            return true
        } catch {
            return false
        }
    }

    /// 严格读取接口：`nil` 表示未命中或已过期；暂时不可读或索引不可用时抛出错误且绝不删除索引映射
    func readStrict(forKey key: String) throws -> Data? {
        attemptIndexRecoveryIfNeeded()
        guard indexStatus.isWritableAndCleanable else {
            readFailureCount += 1
            lastReadFailureCategory = "indexUnavailable"
            throw ShellDiskCacheError.indexUnavailable(status: indexStatus)
        }

        applyDirectoryBudget()
        let now = clock.now
        if var cached = memoryCache[key] {
            if let exp = cached.expiresAt, exp <= now {
                remove(forKey: key)
                return nil
            }
            cached.lastAccessedAt = now
            memoryCache[key] = cached
            if index[key] != nil {
                index[key]?.lastAccessedAt = now
                persistIndex()
            }
            return cached.data
        }

        guard var meta = index[key] else {
            return nil
        }
        if let exp = meta.expiresAt, exp <= now {
            remove(forKey: key)
            return nil
        }

        let url = directoryURL.appendingPathComponent(meta.fileName)
        do {
            let data = try fileIO.readData(from: url)
            meta.lastAccessedAt = now
            index[key] = meta
            storeInMemory(data: data, forKey: key, expiresAt: meta.expiresAt, now: now)
            persistIndex()
            return data
        } catch {
            // 仅在确认文件确实不存在时才清理失效映射；若文件仍在（权限/瞬时 I/O 故障），绝不删除索引项
            if !fileIO.fileExists(at: url) {
                index.removeValue(forKey: key)
                persistIndex()
                return nil
            }
            readFailureCount += 1
            lastReadFailureCategory = "dataReadFailed"
            throw ShellDiskCacheError.dataReadFailed(underlying: error.localizedDescription)
        }
    }

    func data(forKey key: String) -> Data? {
        try? readStrict(forKey: key)
    }

    func remove(forKey key: String) {
        memoryCache.removeValue(forKey: key)
        let removedMeta = index.removeValue(forKey: key)
        let fileName = (removedMeta?.fileName).or(Self.hashedFileName(forKey: key))
        try? fileIO.removeItem(at: directoryURL.appendingPathComponent(fileName))
        persistIndex()
    }

    func clearMemory() {
        memoryCache.removeAll()
    }

    func clearAll() {
        memoryCache.removeAll()
        index.removeAll()
        if let files = try? fileIO.contentsOfDirectory(at: directoryURL) {
            for file in files {
                try? fileIO.removeItem(at: file)
            }
        }
        persistIndex()
    }

    func totalBytes() -> Int {
        applyDirectoryBudget()
        return index.values.reduce(0) { $0 + $1.byteSize }
    }

    func totalMemoryBytes() -> Int {
        applyDirectoryBudget()
        return memoryCache.values.reduce(0) { $0 + $1.data.count }
    }

    private func storeInMemory(data: Data, forKey key: String, expiresAt: Date?, now: Date) {
        guard maxMemoryBytes > 0, data.count <= maxMemoryBytes else {
            memoryCache.removeValue(forKey: key)
            return
        }
        memoryCache[key] = MemoryEntry(data: data, expiresAt: expiresAt, lastAccessedAt: now)
        evictMemoryIfNeeded()
    }

    private func evictMemoryIfNeeded() {
        var currentMem = memoryCache.values.reduce(0) { $0 + $1.data.count }
        guard currentMem > maxMemoryBytes else { return }
        let sorted = memoryCache.sorted { $0.value.lastAccessedAt < $1.value.lastAccessedAt }
        for (key, entry) in sorted where currentMem > maxMemoryBytes {
            memoryCache.removeValue(forKey: key)
            currentMem -= entry.data.count
        }
    }

    private func evictDiskIfNeeded() {
        var currentSize = index.values.reduce(0) { $0 + $1.byteSize }
        guard currentSize > maxBytes else { return }

        let sortedByLRU = index.values.sorted { $0.lastAccessedAt < $1.lastAccessedAt }
        for item in sortedByLRU where currentSize > maxBytes {
            memoryCache.removeValue(forKey: item.key)
            index.removeValue(forKey: item.key)
            try? fileIO.removeItem(at: directoryURL.appendingPathComponent(item.fileName))
            currentSize -= item.byteSize
        }
    }

    private func persistIndexStrict(_ targetIndex: [String: Metadata]) throws {
        let payload = PersistedIndex(version: Self.indexVersion, entries: targetIndex)
        let encoded = try JSONEncoder().encode(payload)
        try fileIO.writeIndex(encoded, to: indexFileURL)
    }

    private func persistIndex() {
        try? persistIndexStrict(index)
    }

    private struct IndexReconciliationResult {
        let entries: [String: Metadata]
        let status: ShellDiskCacheIndexStatus
        let cleanupSkipped: Bool
    }

    private struct IndexVersionProbe: Decodable {
        let version: Int
    }

    private static func loadAndReconcileIndex(
        directoryURL: URL,
        indexFileURL: URL,
        maxBytes: Int,
        now: Date,
        fileIO: any ShellDiskCacheFileIO
    ) -> IndexReconciliationResult {
        // 1) 索引文件不存在 -> 首次创建目录，无需删文件、无需回写空索引
        guard fileIO.fileExists(at: indexFileURL) else {
            return IndexReconciliationResult(entries: [:], status: .freshEmpty, cleanupSkipped: true)
        }

        // 2) 读取索引文件 -> 若暂时不可读，绝不删数据文件，绝不回写空索引
        let raw: Data
        do {
            raw = try fileIO.readIndex(from: indexFileURL)
        } catch {
            return IndexReconciliationResult(
                entries: [:],
                status: .temporarilyUnreadable(reason: error.localizedDescription),
                cleanupSkipped: true
            )
        }

        // 3) 先探测版本，再完整解码 -> 格式损坏或未知版本均跳过破坏性清理与覆盖
        guard let probe = try? JSONDecoder().decode(IndexVersionProbe.self, from: raw) else {
            return IndexReconciliationResult(
                entries: [:],
                status: .corrupted(reason: "Failed to decode cache index header"),
                cleanupSkipped: true
            )
        }
        guard probe.version == indexVersion else {
            return IndexReconciliationResult(
                entries: [:],
                status: .unsupportedVersion(found: probe.version, supported: indexVersion),
                cleanupSkipped: true
            )
        }
        let decoded: PersistedIndex
        do {
            decoded = try JSONDecoder().decode(PersistedIndex.self, from: raw)
        } catch {
            return IndexReconciliationResult(
                entries: [:],
                status: .corrupted(reason: error.localizedDescription),
                cleanupSkipped: true
            )
        }

        // 4) 仅在索引成功读取、解码且版本匹配后，才执行过期条目与孤立文件清理
        var validEntries: [String: Metadata] = [:]
        var validFileNames = Set<String>([indexFileName])
        var didMutate = false

        for (key, meta) in decoded.entries {
            let fileURL = directoryURL.appendingPathComponent(meta.fileName)
            let isExpired = meta.expiresAt.map { $0 <= now }.orFalse
            if isExpired || !fileIO.fileExists(at: fileURL) {
                try? fileIO.removeItem(at: fileURL)
                didMutate = true
                continue
            }
            validEntries[key] = meta
            validFileNames.insert(meta.fileName)
        }

        if let files = try? fileIO.contentsOfDirectory(at: directoryURL) {
            for file in files where !validFileNames.contains(file.lastPathComponent) {
                try? fileIO.removeItem(at: file)
            }
        }

        var total = validEntries.values.reduce(0) { $0 + $1.byteSize }
        if total > maxBytes {
            let sorted = validEntries.values.sorted { $0.lastAccessedAt < $1.lastAccessedAt }
            for item in sorted where total > maxBytes {
                validEntries.removeValue(forKey: item.key)
                try? fileIO.removeItem(at: directoryURL.appendingPathComponent(item.fileName))
                total -= item.byteSize
                didMutate = true
            }
        }

        if didMutate {
            let reconciled = PersistedIndex(version: indexVersion, entries: validEntries)
            if let encoded = try? JSONEncoder().encode(reconciled) {
                try? fileIO.writeIndex(encoded, to: indexFileURL)
            }
        }
        return IndexReconciliationResult(
            entries: validEntries,
            status: .loaded(entryCount: validEntries.count),
            cleanupSkipped: false
        )
    }

    private static func hashedFileName(forKey key: String) -> String {
        let digest = SHA256.hash(data: Data(key.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func uniqueFileName(forKey key: String) -> String {
        let prefix = hashedFileName(forKey: key)
        let suffix = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8)
        return "\(prefix)_\(suffix)"
    }
}

/// 磁盘缓存对外门面（同一目录的多个活跃实例自动共享同一个串行协调后端，确保多实例交错写入不丢索引）
/// 同目录实例分别取最小的磁盘与内存预算，在共享后端存活期间持续生效。
public actor ShellDiskCache {
    public nonisolated let directoryURL: URL
    private let backend: ShellDiskCacheBackend

    public init(
        directoryName: String = "CoreShellCache",
        maxBytes: Int = 50 * 1024 * 1024,
        maxMemoryBytes: Int = 10 * 1024 * 1024,
        baseDirectory: URL? = nil,
        clock: any ShellClock = SystemShellClock(),
        fileIO: (any ShellDiskCacheFileIO)? = nil
    ) {
        let fm = FileManager.default
        let root = baseDirectory.or(fm.urls(for: .cachesDirectory, in: .userDomainMask)[0])
        let dir = root.appendingPathComponent(directoryName, isDirectory: true)
        self.directoryURL = dir
        let resolvedIO: any ShellDiskCacheFileIO = fileIO ?? SystemDiskCacheFileIO()
        // 所有实例（无论是否自定义 fileIO）统一经过目录级协调器，避免同一目录分裂出多份索引互相覆盖
        self.backend = try! ShellDiskCacheCoordinatorRegistry.shared.backend(
            for: dir,
            maxBytes: maxBytes,
            maxMemoryBytes: maxMemoryBytes,
            clock: clock,
            fileIO: resolvedIO,
            strictFileIOCompatibility: false
        )
    }

    /// 严格工厂入口：当同一目录已有活跃实例且传入不兼容的 `fileIO` 时显式抛出 `.incompatibleDirectoryFileIO`
    public static func openStrict(
        directoryName: String = "CoreShellCache",
        maxBytes: Int = 50 * 1024 * 1024,
        maxMemoryBytes: Int = 10 * 1024 * 1024,
        baseDirectory: URL? = nil,
        clock: any ShellClock = SystemShellClock(),
        fileIO: any ShellDiskCacheFileIO = SystemDiskCacheFileIO()
    ) throws -> ShellDiskCache {
        let fm = FileManager.default
        let root = baseDirectory.or(fm.urls(for: .cachesDirectory, in: .userDomainMask)[0])
        let dir = root.appendingPathComponent(directoryName, isDirectory: true)
        let backend = try ShellDiskCacheCoordinatorRegistry.shared.backend(
            for: dir,
            maxBytes: maxBytes,
            maxMemoryBytes: maxMemoryBytes,
            clock: clock,
            fileIO: fileIO,
            strictFileIOCompatibility: true
        )
        return ShellDiskCache(directoryURL: dir, backend: backend)
    }

    private init(directoryURL: URL, backend: ShellDiskCacheBackend) {
        self.directoryURL = directoryURL
        self.backend = backend
    }

    public func isExcludedFromBackup() async -> Bool {
        await backend.isExcludedFromBackup()
    }

    /// 严格写入接口：明确区分超预算、数据写入失败、索引提交失败和索引不可用；失败时自动回滚并保留旧值
    public func setStrict(_ data: Data, forKey key: String, ttl: TimeInterval? = nil) async throws {
        try await backend.setStrict(data, forKey: key, ttl: ttl)
    }

    @discardableResult
    public func set(_ data: Data, forKey key: String, ttl: TimeInterval? = nil) async -> Bool {
        await backend.set(data, forKey: key, ttl: ttl)
    }

    /// 严格读取接口：`nil` 表示未命中或已过期；文件或索引暂时不可读时抛出错误且绝不删除磁盘映射
    public func readStrict(forKey key: String) async throws -> Data? {
        try await backend.readStrict(forKey: key)
    }

    public func data(forKey key: String) async -> Data? {
        await backend.data(forKey: key)
    }

    /// 返回脱敏的存储健康诊断快照（不含原始 key 与数据内容）
    public func diagnostics() async -> ShellDiskCacheDiagnostics {
        await backend.diagnostics()
    }

    public func remove(forKey key: String) async {
        await backend.remove(forKey: key)
    }

    public func clearMemory() async {
        await backend.clearMemory()
    }

    public func clearAll() async {
        await backend.clearAll()
    }

    public func totalBytes() async -> Int {
        await backend.totalBytes()
    }

    public func totalMemoryBytes() async -> Int {
        await backend.totalMemoryBytes()
    }
}

// MARK: - L4: 版本化存储 Schema 迁移器

public struct ShellStorageMigration: Sendable {
    public let targetVersion: Int
    public let migrate: @Sendable (any ShellKVStorage) throws -> Void

    public init(targetVersion: Int, migrate: @escaping @Sendable (any ShellKVStorage) throws -> Void) {
        self.targetVersion = targetVersion
        self.migrate = migrate
    }
}

public struct ShellStorageMigrator: Sendable {
    private let versionKey: String
    private let storage: any ShellKVStorage

    public init(
        storage: any ShellKVStorage = Shell.kvStorage,
        versionKey: String = "coreshell.storage.schema_version"
    ) {
        self.storage = storage
        self.versionKey = versionKey
    }

    public var currentVersion: Int {
        storage.get(Int.self, forKey: versionKey).orZero
    }

    @discardableResult
    public func run(_ migrations: [ShellStorageMigration]) throws -> Int {
        var version = currentVersion
        for step in migrations.sorted(by: { $0.targetVersion < $1.targetVersion }) {
            guard step.targetVersion > version else { continue }
            try step.migrate(storage)
            version = step.targetVersion
            storage.set(version, forKey: versionKey)
        }
        return version
    }
}
