import Foundation

public enum ShellHTTPMethod: String, Sendable {
    case get = "GET"
    case head = "HEAD"
    case options = "OPTIONS"
    case post = "POST"
    case put = "PUT"
    case patch = "PATCH"
    case delete = "DELETE"
}

/// 端点幂等性与跨节点 Failover 策略
public enum ShellIdempotencyMode: Equatable, Sendable {
    /// 仅在安全只读方法（GET / HEAD / OPTIONS）下允许自动 Failover 重发
    case safeMethodOnly
    /// 明确允许在传输/网关故障时自动 Failover 重发（适合幂等查询或已带稳定幂等键的接口）
    case alwaysAllowFailover(idempotencyKey: String? = nil)
    /// 严格禁止任何自动 Failover 重发（适合下单、支付、扣款等关键写操作）
    case neverFailover(idempotencyKey: String? = nil)
}

public protocol ShellEndpoint: Sendable {
    var path: String { get }
    var method: ShellHTTPMethod { get }
    var query: [String: String] { get }
    var headers: [String: String] { get }
    var bodyData: Data? { get }
    var timeout: TimeInterval { get }
    var requiresAuth: Bool { get }
    var baseURLOverride: URL? { get }
    var idempotencyMode: ShellIdempotencyMode { get }
}

public extension ShellEndpoint {
    var query: [String: String] { [:] }
    var headers: [String: String] { [:] }
    var bodyData: Data? { nil }
    var timeout: TimeInterval { 30 }
    var requiresAuth: Bool { false }
    var baseURLOverride: URL? { nil }

    var idempotencyMode: ShellIdempotencyMode {
        switch method {
        case .get, .head, .options:
            return .safeMethodOnly
        case .post, .put, .patch, .delete:
            return .neverFailover()
        }
    }

    var canAutoFailover: Bool {
        guard baseURLOverride == nil else { return false }
        switch idempotencyMode {
        case .safeMethodOnly:
            switch method {
            case .get, .head, .options:
                return true
            case .post, .put, .patch, .delete:
                return false
            }
        case .alwaysAllowFailover:
            return true
        case .neverFailover:
            return false
        }
    }

    var resolvedIdempotencyKey: String? {
        switch idempotencyMode {
        case .safeMethodOnly:
            return nil
        case let .alwaysAllowFailover(key), let .neverFailover(key):
            return key
        }
    }

    /// 兼容旧调用方的语义别名
    var allowsIdempotentFailover: Bool {
        canAutoFailover
    }
}

/// 强类型端点协议：在编译期将接口与目标响应模型绑定，消除调用侧手动传 `T.self` 的错配风险
public protocol ShellTypedEndpoint: ShellEndpoint {
    associatedtype Response: Decodable & Sendable
}

/// 适用于 HTTP 204 No Content 或无业务体响应的空模型占位符
public struct ShellEmptyResponse: Decodable, Equatable, Sendable {
    public init() {}
}

public enum ShellError: Error, Equatable, LocalizedError, Sendable {
    case networkUnavailable
    case timeout
    case cancelled
    case unauthorized
    case business(code: Int, message: String)
    case server(statusCode: Int)
    case decoding(underlying: String)
    case sslPinningFailed
    case integrityCheckFailed(reason: String)
    case unknown(String)

    public var errorDescription: String? {
        switch self {
        case .networkUnavailable: return "网络不可用，请检查网络连接"
        case .timeout: return "请求超时，请稍后重试"
        case .cancelled: return "请求已取消"
        case .unauthorized: return "登录状态已失效，请重新登录"
        case .business(_, let message): return message
        case .server(let code): return "服务端异常 (\(code))"
        case .decoding(let detail): return "数据解析失败: \(detail)"
        case .sslPinningFailed: return "证书校验失败"
        case .integrityCheckFailed(let reason): return "文件完整性校验失败: \(reason)"
        case .unknown(let detail): return detail
        }
    }

    public static func from(_ error: Error) -> ShellError {
        if let shellError = error as? ShellError { return shellError }
        if error is CancellationError { return .cancelled }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .cancelled: return .cancelled
            case .timedOut: return .timeout
            case .notConnectedToInternet, .networkConnectionLost: return .networkUnavailable
            case .serverCertificateUntrusted, .secureConnectionFailed: return .sslPinningFailed
            default: return .unknown(urlError.localizedDescription)
            }
        }
        return .unknown(error.localizedDescription)
    }
}

// MARK: - 可插拔响应解包器

public struct ShellResponseEnvelope<T: Decodable>: Decodable {
    public let code: Int
    public let message: String?
    public let data: T?
}

public protocol ShellResponseDecoder: Sendable {
    func decode<T: Decodable>(_ type: T.Type, from data: Data, response: HTTPURLResponse) throws -> T
}

/// 标准业务信封解包器：{ code, message, data }
public struct StandardEnvelopeDecoder: ShellResponseDecoder {
    public let successCodes: Set<Int>

    public init(successCodes: Set<Int> = [0, 200]) {
        self.successCodes = successCodes
    }

    public func decode<T: Decodable>(_ type: T.Type, from data: Data, response: HTTPURLResponse) throws -> T {
        if (response.statusCode == 204 || data.isEmpty), let empty = ShellEmptyResponse() as? T {
            return empty
        }
        let decoder = JSONDecoder()
        let envelope: ShellResponseEnvelope<T>
        do {
            envelope = try decoder.decode(ShellResponseEnvelope<T>.self, from: data)
        } catch {
            throw ShellError.decoding(underlying: error.localizedDescription)
        }
        guard successCodes.contains(envelope.code) else {
            throw ShellError.business(code: envelope.code, message: envelope.message.or("业务处理失败"))
        }
        guard let payload = envelope.data else {
            throw ShellError.decoding(underlying: "Response envelope 'data' is null")
        }
        return payload
    }
}

/// 裸 JSON 解包器（适用于直接按 HTTP 状态码返回模型的 RESTful 后端）
public struct RawJSONDecoder: ShellResponseDecoder {
    public init() {}

    public func decode<T: Decodable>(_ type: T.Type, from data: Data, response: HTTPURLResponse) throws -> T {
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw ShellError.decoding(underlying: error.localizedDescription)
        }
    }
}

// MARK: - 拦截器与 Token 单飞刷新协调器

public protocol ShellRequestInterceptor: Sendable {
    func adapt(_ request: URLRequest, for endpoint: any ShellEndpoint) async throws -> URLRequest
}

public protocol ShellTokenProvider: Sendable {
    func currentAccessToken() async -> String?
    func refreshAccessToken() async throws -> String
    func didFailToRefreshSession() async
}

/// Actor 串行隔离的 Single-Flight 401 Token 刷新协调器
/// - 同一时刻仅允许 1 个刷新任务执行，其余 401 并发请求自动挂起等待同一结果
/// - 单个调用方取消不会误杀正在执行的共享刷新任务
public actor TokenRefreshCoordinator {
    private enum RefreshState {
        case idle
        case refreshing(Task<String, Error>)
    }

    private var state: RefreshState = .idle
    private let provider: any ShellTokenProvider

    public init(provider: any ShellTokenProvider) {
        self.provider = provider
    }

    /// 触发或复用正在进行的 Token 刷新；若传入 failedToken 且当前 Token 已被更新，则直接返回最新 Token
    public func refreshToken(ifCurrentTokenMatches failedToken: String?) async throws -> String {
        if case let .refreshing(existingTask) = state {
            let token = try await existingTask.value
            try Task.checkCancellation()
            return token
        }

        // 若当前 Token 已被其他并发请求刷新为新值，无需再次触发刷新
        if let latest = await provider.currentAccessToken(),
           let failedToken,
           !latest.isEmpty,
           latest != failedToken {
            return latest
        }

        // Actor 重入二次检查：await provider.currentAccessToken() 挂起期间可能已有其他请求启动了刷新
        if case let .refreshing(existingTask) = state {
            let token = try await existingTask.value
            try Task.checkCancellation()
            return token
        }

        let provider = self.provider
        let task = Task<String, Error> { [weak self] in
            do {
                let refreshed = try await provider.refreshAccessToken()
                await self?.clearRefreshingState()
                return refreshed
            } catch {
                await provider.didFailToRefreshSession()
                await self?.clearRefreshingState()
                throw ShellError.unauthorized
            }
        }

        state = .refreshing(task)
        let token = try await task.value
        try Task.checkCancellation()
        return token
    }

    /// 兼容旧调用方的别名入口
    public func refreshIfNeeded(expiredToken: String?) async throws -> String {
        try await refreshToken(ifCurrentTokenMatches: expiredToken)
    }

    private func clearRefreshingState() {
        state = .idle
    }
}

// MARK: - SSL Pinning & Transfer Progress

public protocol ShellTrustEvaluator: Sendable {
    func evaluate(serverTrust: SecTrust, forHost host: String) -> Bool
}

public struct ShellTransferProgress: Equatable, Sendable {
    public let bytesTransferred: Int64
    public let totalBytes: Int64

    public var fractionCompleted: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1.0, max(0.0, Double(bytesTransferred) / Double(totalBytes)))
    }

    public init(bytesTransferred: Int64, totalBytes: Int64) {
        self.bytesTransferred = bytesTransferred
        self.totalBytes = totalBytes
    }
}

private final class ShellSessionPinningDelegate: NSObject, URLSessionDelegate, @unchecked Sendable {
    private let evaluator: any ShellTrustEvaluator

    init(evaluator: any ShellTrustEvaluator) {
        self.evaluator = evaluator
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge
    ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else {
            return (.performDefaultHandling, nil)
        }
        let host = challenge.protectionSpace.host
        if evaluator.evaluate(serverTrust: trust, forHost: host) {
            return (.useCredential, URLCredential(trust: trust))
        }
        return (.cancelAuthenticationChallenge, nil)
    }
}

// MARK: - Network Client

public protocol ShellNetworkClient: Sendable {
    func request<T: Decodable & Sendable>(_ endpoint: any ShellEndpoint) async throws -> T
}

public extension ShellNetworkClient {
    /// 基于 `ShellTypedEndpoint` 的编译期强类型请求入口
    func request<E: ShellTypedEndpoint>(_ endpoint: E) async throws -> E.Response {
        try await request(endpoint)
    }

    /// 绑定当前会话代际执行请求：会话已终止时丢弃过期响应，遇到 `.unauthorized` 时自动触发统一会话清算
    func requestSessionBound<T: Decodable & Sendable>(
        _ endpoint: any ShellEndpoint,
        session: ShellSession = .shared,
        terminateOnUnauthorized: Bool = true
    ) async throws -> T {
        try await session.performSessionBound(terminateOnUnauthorized: terminateOnUnauthorized) {
            try await self.request(endpoint)
        }
    }
}

public final class DefaultShellNetworkClient: ShellNetworkClient, @unchecked Sendable {
    private let baseURL: URL
    private let session: URLSession
    private let pinningDelegate: ShellSessionPinningDelegate?
    private let responseDecoder: any ShellResponseDecoder
    private let interceptors: [any ShellRequestInterceptor]
    private let tokenCoordinator: TokenRefreshCoordinator?
    private let tokenProvider: (any ShellTokenProvider)?
    private let nodeSelector: ShellNodeSelector?
    private let logger: DefaultShellLogger

    public init(
        baseURL: URL,
        session: URLSession? = nil,
        trustEvaluator: (any ShellTrustEvaluator)? = nil,
        responseDecoder: any ShellResponseDecoder = StandardEnvelopeDecoder(),
        interceptors: [any ShellRequestInterceptor] = [],
        tokenProvider: (any ShellTokenProvider)? = nil,
        nodeSelector: ShellNodeSelector? = nil,
        logger: DefaultShellLogger = DefaultShellLogger()
    ) {
        self.baseURL = baseURL
        if let trustEvaluator {
            let delegate = ShellSessionPinningDelegate(evaluator: trustEvaluator)
            self.pinningDelegate = delegate
            self.session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
        } else {
            self.pinningDelegate = nil
            self.session = session.or(.shared)
        }
        self.responseDecoder = responseDecoder
        self.interceptors = interceptors
        self.tokenProvider = tokenProvider
        self.tokenCoordinator = tokenProvider.map { TokenRefreshCoordinator(provider: $0) }
        self.nodeSelector = nodeSelector
        self.logger = logger
    }

    public func request<T: Decodable & Sendable>(_ endpoint: any ShellEndpoint) async throws -> T {
        let canFailover = endpoint.canAutoFailover && nodeSelector != nil
        let activeBaseURL: URL
        if let explicitBase = endpoint.baseURLOverride {
            activeBaseURL = explicitBase
        } else if let nodeSelector {
            activeBaseURL = await nodeSelector.currentBaseURL(fallback: baseURL)
        } else {
            activeBaseURL = baseURL
        }

        do {
            return try await execute(endpoint, baseURL: activeBaseURL, retryAttempt: 0, overrideToken: nil)
        } catch let error as ShellError where canFailover && Self.isFailoverEligible(error) {
            if let nodeSelector, let nextBaseURL = await nodeSelector.failoverFrom(failedBaseURL: activeBaseURL) {
                return try await execute(endpoint, baseURL: nextBaseURL, retryAttempt: 0, overrideToken: nil)
            }
            throw error
        }
    }

    private static func isFailoverEligible(_ error: ShellError) -> Bool {
        switch error {
        case .networkUnavailable, .timeout:
            return true
        case .server(let statusCode):
            return (502...504).contains(statusCode)
        case .cancelled, .unauthorized, .business, .decoding, .sslPinningFailed, .integrityCheckFailed, .unknown:
            return false
        }
    }

    internal var transferDriver: URLSessionShellTransferDriver {
        URLSessionShellTransferDriver(session: session)
    }

    /// 内存有界流式下载文件并实时回调进度（64KB 分块落盘至临时文件、强制校验 HTTP 2xx、完成后原子替换目标文件，取消/失败自动清理临时文件）
    public func download(
        from url: URL,
        to destinationURL: URL
    ) -> AsyncThrowingStream<ShellTransferProgress, Error> {
        AsyncThrowingStream(bufferingPolicy: .bufferingNewest(8)) { continuation in
            let task = Task {
                let fm = FileManager.default
                let parentDir = destinationURL.deletingLastPathComponent()
                let tempURL = parentDir.appendingPathComponent(".\(UUID().uuidString).coreshell.part")
                var fileHandle: FileHandle?

                let cleanupTemp: () -> Void = {
                    try? fileHandle?.close()
                    fileHandle = nil
                    if fm.fileExists(atPath: tempURL.path) {
                        try? fm.removeItem(at: tempURL)
                    }
                }

                do {
                    let (asyncBytes, response) = try await session.bytes(from: url)
                    if let httpResponse = response as? HTTPURLResponse,
                       !(200..<300).contains(httpResponse.statusCode) {
                        throw ShellError.server(statusCode: httpResponse.statusCode)
                    }

                    try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
                    fm.createFile(atPath: tempURL.path, contents: nil)
                    let handle = try FileHandle(forWritingTo: tempURL)
                    fileHandle = handle

                    let totalBytes = response.expectedContentLength
                    let chunkThreshold = 65_536
                    var chunk = Data()
                    chunk.reserveCapacity(chunkThreshold)
                    var received: Int64 = 0

                    for try await byte in asyncBytes {
                        try Task.checkCancellation()
                        chunk.append(byte)
                        received += 1
                        if chunk.count >= chunkThreshold {
                            try handle.write(contentsOf: chunk)
                            chunk.removeAll(keepingCapacity: true)
                            continuation.yield(ShellTransferProgress(bytesTransferred: received, totalBytes: totalBytes))
                        }
                    }

                    try Task.checkCancellation()
                    if !chunk.isEmpty {
                        try handle.write(contentsOf: chunk)
                        chunk.removeAll(keepingCapacity: false)
                    }
                    try handle.close()
                    fileHandle = nil

                    if fm.fileExists(atPath: destinationURL.path) {
                        _ = try fm.replaceItemAt(destinationURL, withItemAt: tempURL)
                    } else {
                        try fm.moveItem(at: tempURL, to: destinationURL)
                    }

                    continuation.yield(ShellTransferProgress(bytesTransferred: received, totalBytes: max(totalBytes, received)))
                    continuation.finish()
                } catch {
                    cleanupTemp()
                    continuation.finish(throwing: ShellError.from(error))
                }
            }

            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    private enum SingleAttemptOutcome<T> {
        case value(T)
        case needsTokenRefresh(expiredToken: String?)
    }

    /// 统一执行入口：将 401 刷新重发与单次网络往返指标解耦（外层 401 尝试与重发尝试各自独立记账耗时，不再嵌套失真）
    private func execute<T: Decodable & Sendable>(
        _ endpoint: any ShellEndpoint,
        baseURL targetBaseURL: URL,
        retryAttempt: Int,
        overrideToken: String?
    ) async throws -> T {
        let firstOutcome: SingleAttemptOutcome<T> = try await performSingleAttempt(
            endpoint,
            baseURL: targetBaseURL,
            retryAttempt: retryAttempt,
            overrideToken: overrideToken
        )
        switch firstOutcome {
        case let .value(decoded):
            return decoded
        case let .needsTokenRefresh(expiredToken):
            guard let tokenCoordinator else {
                throw ShellError.unauthorized
            }
            let newToken = try await tokenCoordinator.refreshToken(ifCurrentTokenMatches: expiredToken)
            let retryOutcome: SingleAttemptOutcome<T> = try await performSingleAttempt(
                endpoint,
                baseURL: targetBaseURL,
                retryAttempt: retryAttempt + 1,
                overrideToken: newToken
            )
            switch retryOutcome {
            case let .value(decoded):
                return decoded
            case .needsTokenRefresh:
                throw ShellError.unauthorized
            }
        }
    }

    /// 单次网络往返的统一执行与收口点：
    /// - 在 `defer` 中使用 `CFAbsoluteTimeGetCurrent()` 精确计算单次尝试端到端耗时
    /// - 仅在 `#if DEBUG` 下异步上报 `ShellRequestTimingRecord` 与 `ShellNetworkErrorRecord`，零阻塞、Release 零开销
    private func performSingleAttempt<T: Decodable & Sendable>(
        _ endpoint: any ShellEndpoint,
        baseURL targetBaseURL: URL,
        retryAttempt: Int,
        overrideToken: String?
    ) async throws -> SingleAttemptOutcome<T> {
        let startedAt = CFAbsoluteTimeGetCurrent()
        var recordedStatusCode: Int?
        var succeeded = false
        #if DEBUG
        var failureRecord: ShellNetworkErrorRecord?
        var capturedCURL: String?
        #endif

        defer {
            let durationMs = max(0, (CFAbsoluteTimeGetCurrent() - startedAt) * 1000.0)
            logger.record(
                .networkRequestCompleted(
                    path: endpoint.path,
                    statusCode: recordedStatusCode,
                    durationMs: durationMs,
                    succeeded: succeeded
                )
            )
            #if DEBUG
            let timing = ShellRequestTimingRecord(
                method: endpoint.method.rawValue,
                endpointPath: endpoint.path,
                baseURL: targetBaseURL.absoluteString,
                durationMs: durationMs,
                statusCode: recordedStatusCode,
                succeeded: succeeded,
                curlCommand: capturedCURL
            )
            let errToRecord = failureRecord
            Task {
                await ShellNetworkDiagnosticsStore.shared.recordRequestTiming(timing)
                if let errToRecord {
                    await ShellNetworkDiagnosticsStore.shared.recordError(errToRecord)
                }
            }
            #endif
        }

        do {
            var urlRequest = try buildURLRequest(for: endpoint, baseURL: targetBaseURL)

            var usedToken: String?
            if endpoint.requiresAuth {
                let currentToken = await tokenProvider?.currentAccessToken()
                let candidateToken: String? = overrideToken != nil ? overrideToken : currentToken
                if let token = candidateToken, !token.isEmpty {
                    usedToken = token
                    urlRequest.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                }
            }

            for interceptor in interceptors {
                urlRequest = try await interceptor.adapt(urlRequest, for: endpoint)
            }

            #if DEBUG
            capturedCURL = ShellCURLBuilder.build(from: urlRequest)
            let faultOutcome = await ShellNetworkFaultInjector.shared.evaluate(for: endpoint.path)
            let data: Data
            let response: URLResponse
            switch faultOutcome {
            case .proceed:
                (data, response) = try await session.data(for: urlRequest)
            case let .throwError(injectedError):
                throw injectedError
            case let .syntheticResponse(statusCode, syntheticData):
                let requestURL = (urlRequest.url).or(targetBaseURL)
                let syntheticHTTP = HTTPURLResponse(
                    url: requestURL,
                    statusCode: statusCode,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/json", "X-CoreShell-Fault-Injected": "1"]
                )
                guard let syntheticHTTP else {
                    throw ShellError.unknown("Failed to synthesize HTTPURLResponse")
                }
                data = syntheticData
                response = syntheticHTTP
            }
            #else
            let (data, response) = try await session.data(for: urlRequest)
            #endif
            guard let httpResponse = response as? HTTPURLResponse else {
                let invalidErr = ShellError.unknown("Invalid HTTP response")
                #if DEBUG
                failureRecord = makeErrorRecord(endpoint: endpoint, baseURL: targetBaseURL, code: -1, message: invalidErr.localizedDescription)
                #endif
                throw invalidErr
            }

            recordedStatusCode = httpResponse.statusCode
            let elapsedMs = max(0, (CFAbsoluteTimeGetCurrent() - startedAt) * 1000.0)
            await ShellDebugPanel.shared.appendNetworkLog(
                "[\(endpoint.method.rawValue)] \(endpoint.path) -> \(httpResponse.statusCode) (\(Int(elapsedMs))ms)"
            )

            if httpResponse.statusCode == 401 {
                // 仅对 requiresAuth 的业务请求且最多重发 1 次；返回 .needsTokenRefresh 让本次 401 尝试先收口记账再刷新重发
                if endpoint.requiresAuth, retryAttempt == 0, tokenCoordinator != nil {
                    return .needsTokenRefresh(expiredToken: usedToken)
                }
                #if DEBUG
                failureRecord = makeErrorRecord(
                    endpoint: endpoint,
                    baseURL: targetBaseURL,
                    code: 401,
                    message: ShellError.unauthorized.localizedDescription
                )
                #endif
                throw ShellError.unauthorized
            }

            guard (200..<300).contains(httpResponse.statusCode) else {
                let serverErr = ShellError.server(statusCode: httpResponse.statusCode)
                #if DEBUG
                failureRecord = makeErrorRecord(
                    endpoint: endpoint,
                    baseURL: targetBaseURL,
                    code: httpResponse.statusCode,
                    message: serverErr.localizedDescription
                )
                #endif
                throw serverErr
            }

            let decoded = try responseDecoder.decode(T.self, from: data, response: httpResponse)
            succeeded = true
            return .value(decoded)
        } catch let shellError as ShellError {
            #if DEBUG
            if failureRecord == nil {
                failureRecord = makeErrorRecord(
                    endpoint: endpoint,
                    baseURL: targetBaseURL,
                    code: recordedStatusCode.or(-1),
                    message: shellError.localizedDescription
                )
            }
            #endif
            throw shellError
        } catch {
            let normalized = ShellError.from(error)
            #if DEBUG
            if failureRecord == nil {
                failureRecord = makeErrorRecord(
                    endpoint: endpoint,
                    baseURL: targetBaseURL,
                    code: (error as NSError).code,
                    message: normalized.localizedDescription
                )
            }
            #endif
            throw normalized
        }
    }

    #if DEBUG
    private func makeErrorRecord(
        endpoint: any ShellEndpoint,
        baseURL: URL,
        code: Int,
        message: String
    ) -> ShellNetworkErrorRecord {
        ShellNetworkErrorRecord(
            endpointPath: endpoint.path,
            baseURL: baseURL.absoluteString,
            code: code,
            message: message
        )
    }
    #endif

    private func buildURLRequest(for endpoint: any ShellEndpoint, baseURL targetBaseURL: URL) throws -> URLRequest {
        var components = URLComponents(url: targetBaseURL.appendingPathComponent(endpoint.path), resolvingAgainstBaseURL: true)
        if !endpoint.query.isEmpty {
            components?.queryItems = endpoint.query.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        guard let url = components?.url else {
            throw ShellError.unknown("Invalid URL for path: \(endpoint.path)")
        }
        var request = URLRequest(url: url, timeoutInterval: endpoint.timeout)
        request.httpMethod = endpoint.method.rawValue
        request.httpBody = endpoint.bodyData
        for (key, value) in endpoint.headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        if let idempotencyKey = endpoint.resolvedIdempotencyKey,
           !idempotencyKey.isEmpty,
           request.value(forHTTPHeaderField: "Idempotency-Key") == nil {
            request.setValue(idempotencyKey, forHTTPHeaderField: "Idempotency-Key")
        }
        return request
    }
}
