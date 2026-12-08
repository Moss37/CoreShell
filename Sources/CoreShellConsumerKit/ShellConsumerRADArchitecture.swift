import CoreShell
import Foundation

// MARK: - 1. ShellStore<State, Action>（轻量单向数据流状态容器）

@MainActor
public final class ShellStore<State: Equatable & Sendable, Action: Sendable> {
    public typealias Reducer = @MainActor (inout State, Action) -> Void

    public private(set) var state: State
    private let reducer: Reducer
    private var subscribers: [UUID: @MainActor (State) -> Void] = [:]

    public init(initialState: State, reducer: @escaping Reducer) {
        self.state = initialState
        self.reducer = reducer
    }

    public func send(_ action: Action) {
        let oldState = state
        reducer(&state, action)
        guard state != oldState else { return }
        let current = state
        for sub in subscribers.values {
            sub(current)
        }
    }

    /// 订阅局部切片状态（仅当切片值发生变化时才触发回调，避免冗余 UI 刷新）
    @discardableResult
    public func select<Slice: Equatable>(
        _ keyPath: KeyPath<State, Slice>,
        deliverImmediately: Bool = true,
        onChange: @escaping @MainActor (Slice) -> Void
    ) -> UUID {
        let id = UUID()
        var lastSlice = state[keyPath: keyPath]
        if deliverImmediately {
            onChange(lastSlice)
        }
        subscribers[id] = { newState in
            let nextSlice = newState[keyPath: keyPath]
            if nextSlice != lastSlice {
                lastSlice = nextSlice
                onChange(nextSlice)
            }
        }
        return id
    }

    public func unsubscribe(_ id: UUID) {
        subscribers.removeValue(forKey: id)
    }
}

// MARK: - 2. ShellSWRRepository（Stale-While-Revalidate 首屏秒开仓库）

public enum ShellSWRSource: String, Equatable, Sendable {
    case cache
    case network
}

public struct ShellSWREmission<Value: Sendable>: Sendable {
    public let value: Value
    public let source: ShellSWRSource

    public init(value: Value, source: ShellSWRSource) {
        self.value = value
        self.source = source
    }
}

/// C 端首屏秒开仓库模板：先立即发射本地缓存（0ms 白屏），再后台静默拉取远端数据并回写缓存
public final class ShellSWRRepository<Value: Codable & Equatable & Sendable>: @unchecked Sendable {
    private let storage: any ShellKVStorage
    private let keyPrefix: String

    public init(storage: any ShellKVStorage = Shell.kvStorage, keyPrefix: String = "coreshell.swr.") {
        self.storage = storage
        self.keyPrefix = keyPrefix
    }

    public func load(
        key: String,
        fetcher: @escaping @Sendable () async throws -> Value
    ) -> AsyncThrowingStream<ShellSWREmission<Value>, Error> {
        let fullKey = keyPrefix + key
        let store = storage
        return AsyncThrowingStream { continuation in
            Task {
                let cached = store.get(Value.self, forKey: fullKey)
                if let cached {
                    continuation.yield(ShellSWREmission(value: cached, source: .cache))
                }
                do {
                    let fresh = try await fetcher()
                    store.set(fresh, forKey: fullKey)
                    if cached != fresh {
                        continuation.yield(ShellSWREmission(value: fresh, source: .network))
                    }
                    continuation.finish()
                } catch {
                    if cached != nil {
                        continuation.finish()
                    } else {
                        continuation.finish(throwing: error)
                    }
                }
            }
        }
    }
}

// MARK: - 3. ShellMockServer（本地规则化 HTTP Mock 引擎）

public struct ShellMockRouteRule: Equatable, Sendable {
    public let method: String
    public let pathContains: String
    public let statusCode: Int
    public let responseBody: Data
    public let delayMilliseconds: Int

    public init(
        method: String = "GET",
        pathContains: String,
        statusCode: Int = 200,
        responseBody: Data,
        delayMilliseconds: Int = 0
    ) {
        self.method = method.uppercased()
        self.pathContains = pathContains
        self.statusCode = statusCode
        self.responseBody = responseBody
        self.delayMilliseconds = max(0, delayMilliseconds)
    }
}

/// 基于 URLProtocol 的前端本地 Mock 引擎（无需等后端接口即可并行联调）
public final class ShellMockServer: @unchecked Sendable {
    public static let shared = ShellMockServer()

    private let lock = NSLock()
    private var rules: [ShellMockRouteRule] = []
    private var isEnabled = false

    public init() {}

    public func register(_ rule: ShellMockRouteRule) {
        lock.withLock {
            rules.removeAll { $0.method == rule.method && $0.pathContains == rule.pathContains }
            rules.append(rule)
        }
    }

    public func clearRules() {
        lock.withLock { rules.removeAll() }
    }

    public func setEnabled(_ enabled: Bool) {
        lock.withLock { isEnabled = enabled }
        if enabled {
            URLProtocol.registerClass(ShellMockURLProtocol.self)
        } else {
            URLProtocol.unregisterClass(ShellMockURLProtocol.self)
        }
    }

    public func match(request: URLRequest) -> ShellMockRouteRule? {
        let method = (request.httpMethod ?? "GET").uppercased()
        let path = request.url?.path ?? ""
        return lock.withLock {
            guard isEnabled else { return nil }
            return rules.first { $0.method == method && path.contains($0.pathContains) }
        }
    }
}

private final class ShellMockURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool {
        ShellMockServer.shared.match(request: request) != nil
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let rule = ShellMockServer.shared.match(request: request),
              let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        guard let response = HTTPURLResponse(
            url: url,
            statusCode: rule.statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: rule.responseBody)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
