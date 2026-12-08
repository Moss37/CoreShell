import CoreShell
import Foundation
import Security
import UIKit

public final class MockNetworkClient: ShellNetworkClient, @unchecked Sendable {
    private let lock = NSLock()
    private var responses: [String: Result<Any, Error>] = [:]
    public private(set) var recordedPaths: [String] = []

    public init() {}

    public func stub<T: Sendable>(_ endpoint: any ShellEndpoint, response: T) {
        lock.withLock {
            responses[endpoint.path] = .success(response)
        }
    }

    public func stubError(_ endpoint: any ShellEndpoint, error: ShellError) {
        lock.withLock {
            responses[endpoint.path] = .failure(error)
        }
    }

    public func request<T: Decodable & Sendable>(_ endpoint: any ShellEndpoint) async throws -> T {
        let entry: Result<Any, Error>? = lock.withLock {
            recordedPaths.append(endpoint.path)
            return responses[endpoint.path]
        }
        guard let entry else {
            throw ShellError.unknown("No stub registered for path: \(endpoint.path)")
        }
        switch entry {
        case .success(let value):
            guard let typed = value as? T else {
                throw ShellError.decoding(underlying: "Stub type mismatch for \(endpoint.path)")
            }
            return typed
        case .failure(let error):
            throw error
        }
    }
}

public final class InMemoryKVStorage: ShellKVStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var store: [String: Data] = [:]

    public init() {}

    public func get<T: Codable>(_ type: T.Type, forKey key: String) -> T? {
        guard let data = lock.withLock({ store[key] }) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    public func set<T: Codable>(_ value: T?, forKey key: String) {
        guard let value else {
            remove(forKey: key)
            return
        }
        if let data = try? JSONEncoder().encode(value) {
            lock.withLock { store[key] = data }
        }
    }

    public func remove(forKey key: String) {
        _ = lock.withLock { store.removeValue(forKey: key) }
    }
}

public final class InMemoryKeychainStorage: ShellKeychainStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var store: [String: String] = [:]

    public init() {}

    public func setString(_ value: String, forKey key: String, accessibility: ShellKeychainAccessibility) throws {
        lock.withLock { store[key] = value }
    }

    public func string(forKey key: String) throws -> String? {
        lock.withLock { store[key] }
    }

    public func remove(forKey key: String) throws {
        _ = lock.withLock { store.removeValue(forKey: key) }
    }

    public func setBiometricString(_ value: String, forKey key: String) async throws {
        lock.withLock { store[key] = value }
    }

    public func biometricString(forKey key: String, prompt: String) async throws -> String? {
        lock.withLock { store[key] }
    }
}

public final class SpyRouter: ShellRouterProtocol, @unchecked Sendable {
    @MainActor public private(set) var openedRequests: [ShellRouteRequest] = []

    public init() {}

    @MainActor public func register(
        pattern: String,
        builder: @escaping @MainActor (ShellRouteRequest) -> UIViewController?
    ) {}

    @MainActor public func addInterceptor(_ interceptor: any ShellRouteInterceptor) {}

    @MainActor public func setFallbackHandler(_ handler: @escaping @MainActor (ShellRouteRequest) -> Void) {}

    @MainActor @discardableResult
    public func open(_ route: any ShellRoute, style: ShellRoutePresentationStyle = .push) -> Bool {
        open(path: route.path, params: route.queryParameters, style: style)
    }

    @MainActor @discardableResult
    public func open(path: String, params: [String: String] = [:], style: ShellRoutePresentationStyle = .push) -> Bool {
        openedRequests.append(ShellRouteRequest(path: path, queryParameters: params, style: style))
        return true
    }

    @MainActor @discardableResult
    public func open(url: URL, style: ShellRoutePresentationStyle = .push) -> Bool {
        openedRequests.append(ShellRouteRequest(path: url.path, style: style))
        return true
    }

    @MainActor public func resumePendingRouteIfNeeded() {}
}

public final class SpyHUD: ShellHUDProtocol, @unchecked Sendable {
    @MainActor public private(set) var toasts: [(message: String, style: ShellToastStyle)] = []
    @MainActor public private(set) var isLoadingVisible = false

    public init() {}

    @MainActor public func toast(_ message: String, style: ShellToastStyle, duration: TimeInterval) {
        toasts.append((message, style))
    }

    @MainActor public func showLoading(_ message: String?) {
        isLoadingVisible = true
    }

    @MainActor public func hideLoading() {
        isLoadingVisible = false
    }

    @MainActor public func alert(
        title: String,
        message: String?,
        confirmTitle: String,
        onConfirm: (@MainActor () -> Void)?
    ) {}

    @MainActor public func sheet(
        _ viewController: UIViewController,
        detents: [UISheetPresentationController.Detent]
    ) {}
}

// MARK: - Storage Fault Injection Doubles

/// 可注入下一次 Add / Update / Delete 失败的 Keychain 后端替身，配合 `SystemKeychainStorage(backend:)` 测试真实原位更新与回滚语义
public final class FaultInjectingKeychainBackend: ShellKeychainBackend, @unchecked Sendable {
    private struct ItemKey: Hashable {
        let service: String
        let accessGroup: String?
        let account: String
    }

    private struct StoredEntry {
        var data: Data
        var accessibility: String?
        var hasAccessControl: Bool
    }

    private let lock = NSLock()
    private var items: [ItemKey: StoredEntry] = [:]
    private var nextAddFailure: OSStatus?
    private var nextUpdateFailure: OSStatus?
    private var nextDeleteFailure: OSStatus?

    public private(set) var addCount = 0
    public private(set) var updateCount = 0
    public private(set) var deleteCount = 0
    public private(set) var copyMatchingCount = 0

    public init() {}

    public func failNextAdd(with status: OSStatus = errSecIO) {
        lock.withLock { nextAddFailure = status }
    }

    public func failNextUpdate(with status: OSStatus = errSecInteractionNotAllowed) {
        lock.withLock { nextUpdateFailure = status }
    }

    public func failNextDelete(with status: OSStatus = errSecIO) {
        lock.withLock { nextDeleteFailure = status }
    }

    public func storedHasAccessControl(service: String, account: String, accessGroup: String? = nil) -> Bool? {
        lock.withLock {
            items[ItemKey(service: service, accessGroup: accessGroup, account: account)]?.hasAccessControl
        }
    }

    public func storedString(service: String, account: String, accessGroup: String? = nil) -> String? {
        lock.withLock {
            guard let data = items[ItemKey(service: service, accessGroup: accessGroup, account: account)]?.data else {
                return nil
            }
            return String(data: data, encoding: .utf8)
        }
    }

    public func add(_ query: [String: Any]) -> OSStatus {
        lock.withLock {
            addCount += 1
            if let failure = nextAddFailure {
                nextAddFailure = nil
                return failure
            }
            guard let key = extractKey(from: query),
                  let data = query[kSecValueData as String] as? Data else {
                return errSecParam
            }
            if items[key] != nil {
                return errSecDuplicateItem
            }
            let accessibility = query[kSecAttrAccessible as String] as? String
            let hasAccessControl = query[kSecAttrAccessControl as String] != nil
            items[key] = StoredEntry(data: data, accessibility: accessibility, hasAccessControl: hasAccessControl)
            return errSecSuccess
        }
    }

    public func update(_ query: [String: Any], attributes: [String: Any]) -> OSStatus {
        lock.withLock {
            updateCount += 1
            guard let key = extractKey(from: query) else {
                return errSecParam
            }
            guard var existing = items[key] else {
                return errSecItemNotFound
            }
            if let failure = nextUpdateFailure {
                nextUpdateFailure = nil
                return failure
            }
            if let data = attributes[kSecValueData as String] as? Data {
                existing.data = data
            }
            if let accessibility = attributes[kSecAttrAccessible as String] as? String {
                existing.accessibility = accessibility
            }
            items[key] = existing
            return errSecSuccess
        }
    }

    public func copyMatching(_ query: [String: Any]) -> (status: OSStatus, result: AnyObject?) {
        lock.withLock {
            copyMatchingCount += 1
            guard let key = extractKey(from: query) else {
                return (errSecParam, nil)
            }
            guard let existing = items[key] else {
                return (errSecItemNotFound, nil)
            }
            return (errSecSuccess, existing.data as NSData)
        }
    }

    public func delete(_ query: [String: Any]) -> OSStatus {
        lock.withLock {
            deleteCount += 1
            if let failure = nextDeleteFailure {
                nextDeleteFailure = nil
                return failure
            }
            guard let key = extractKey(from: query) else {
                return errSecParam
            }
            guard items.removeValue(forKey: key) != nil else {
                return errSecItemNotFound
            }
            return errSecSuccess
        }
    }

    private func extractKey(from query: [String: Any]) -> ItemKey? {
        guard let service = query[kSecAttrService as String] as? String,
              let account = query[kSecAttrAccount as String] as? String else {
            return nil
        }
        let accessGroup = query[kSecAttrAccessGroup as String] as? String
        return ItemKey(service: service, accessGroup: accessGroup, account: account)
    }
}

/// 可精确注入“下一次数据写入失败”或“下一次索引提交失败”的真实磁盘 I/O 包装器
public final class FaultInjectingDiskCacheFileIO: ShellDiskCacheFileIO, @unchecked Sendable {
    private struct InjectedIOError: LocalizedError, Sendable {
        let message: String
        var errorDescription: String? { message }
    }

    private let wrapped = SystemDiskCacheFileIO()
    private let lock = NSLock()
    private var nextDataWriteFailure: String?
    private var nextIndexCommitFailure: String?
    private var nextDataReadFailure: String?
    private var nextIndexReadFailure: String?

    public private(set) var dataWriteCount = 0
    public private(set) var indexCommitCount = 0
    public private(set) var dataReadCount = 0
    public private(set) var indexReadCount = 0
    public private(set) var removeCount = 0

    public init() {}

    public func failNextDataWrite(message: String = "Injected disk data write failure") {
        lock.withLock { nextDataWriteFailure = message }
    }

    public func failNextIndexCommit(message: String = "Injected disk index commit failure") {
        lock.withLock { nextIndexCommitFailure = message }
    }

    public func failNextDataRead(message: String = "Injected disk data read failure") {
        lock.withLock { nextDataReadFailure = message }
    }

    public func failNextIndexRead(message: String = "Injected disk index read failure") {
        lock.withLock { nextIndexReadFailure = message }
    }

    public func createDirectory(at url: URL) throws {
        try wrapped.createDirectory(at: url)
    }

    public func writeData(_ data: Data, to url: URL) throws {
        let injected: String? = lock.withLock {
            dataWriteCount += 1
            let failure = nextDataWriteFailure
            nextDataWriteFailure = nil
            return failure
        }
        if let injected {
            throw InjectedIOError(message: injected)
        }
        try wrapped.writeData(data, to: url)
    }

    public func writeIndex(_ data: Data, to url: URL) throws {
        let injected: String? = lock.withLock {
            indexCommitCount += 1
            let failure = nextIndexCommitFailure
            nextIndexCommitFailure = nil
            return failure
        }
        if let injected {
            throw InjectedIOError(message: injected)
        }
        try wrapped.writeIndex(data, to: url)
    }

    public func readData(from url: URL) throws -> Data {
        let injected: String? = lock.withLock {
            dataReadCount += 1
            let failure = nextDataReadFailure
            nextDataReadFailure = nil
            return failure
        }
        if let injected {
            throw InjectedIOError(message: injected)
        }
        return try wrapped.readData(from: url)
    }

    public func readIndex(from url: URL) throws -> Data {
        let injected: String? = lock.withLock {
            indexReadCount += 1
            let failure = nextIndexReadFailure
            nextIndexReadFailure = nil
            return failure
        }
        if let injected {
            throw InjectedIOError(message: injected)
        }
        return try wrapped.readIndex(from: url)
    }

    public func removeItem(at url: URL) throws {
        lock.withLock { removeCount += 1 }
        try wrapped.removeItem(at: url)
    }

    public func fileExists(at url: URL) -> Bool {
        wrapped.fileExists(at: url)
    }

    public func contentsOfDirectory(at url: URL) throws -> [URL] {
        try wrapped.contentsOfDirectory(at: url)
    }
}
