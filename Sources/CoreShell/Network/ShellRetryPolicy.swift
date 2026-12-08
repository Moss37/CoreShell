import Foundation

/// 指数退避网络/异步操作重试策略
public struct ShellRetryPolicy: Equatable, Sendable {
    public let maxRetries: Int
    public let baseDelay: TimeInterval
    public let maxDelay: TimeInterval
    public let retryableStatusCodes: Set<Int>

    public init(
        maxRetries: Int = 2,
        baseDelay: TimeInterval = 0.5,
        maxDelay: TimeInterval = 8.0,
        retryableStatusCodes: Set<Int> = [408, 429, 500, 502, 503, 504]
    ) {
        self.maxRetries = max(0, maxRetries)
        self.baseDelay = max(0, baseDelay)
        self.maxDelay = max(baseDelay, maxDelay)
        self.retryableStatusCodes = retryableStatusCodes
    }

    public static let none = ShellRetryPolicy(maxRetries: 0, baseDelay: 0, maxDelay: 0)
    public static let standard = ShellRetryPolicy()

    public func delay(forAttempt attempt: Int) -> TimeInterval {
        guard attempt > 0 else { return 0 }
        let exponential = baseDelay * pow(2.0, Double(attempt - 1))
        return min(maxDelay, exponential)
    }

    public func shouldRetry(error: ShellError, attempt: Int) -> Bool {
        guard attempt <= maxRetries else { return false }
        switch error {
        case .timeout, .networkUnavailable:
            return true
        case .server(let code):
            return retryableStatusCodes.contains(code)
        default:
            return false
        }
    }
}

public enum ShellRetryExecutor {
    public static func run<T: Sendable>(
        policy: ShellRetryPolicy = .standard,
        clock: any ShellClock = SystemShellClock(),
        operation: @Sendable () async throws -> T
    ) async throws -> T {
        var attempt = 0
        while true {
            do {
                try Task.checkCancellation()
                return try await operation()
            } catch {
                let shellError = ShellError.from(error)
                attempt += 1
                guard policy.shouldRetry(error: shellError, attempt: attempt) else {
                    throw shellError
                }
                let delaySeconds = policy.delay(forAttempt: attempt)
                if delaySeconds > 0 {
                    try await clock.sleep(seconds: delaySeconds)
                }
            }
        }
    }
}

/// 开箱即用的 HMAC-SHA256 请求防篡改签名拦截器（自动注入 X-Timestamp / X-Nonce / X-Signature）
public struct ShellHMACSigningInterceptor: ShellRequestInterceptor {
    private let secretKey: String
    private let timestampProvider: @Sendable () -> Int
    private let nonceProvider: @Sendable () -> String

    public init(
        secretKey: String,
        timestampProvider: @escaping @Sendable () -> Int = { Int(Date().timeIntervalSince1970) },
        nonceProvider: @escaping @Sendable () -> String = { UUID().uuidString }
    ) {
        self.secretKey = secretKey
        self.timestampProvider = timestampProvider
        self.nonceProvider = nonceProvider
    }

    public func adapt(_ request: URLRequest, for endpoint: any ShellEndpoint) async throws -> URLRequest {
        var signed = request
        let timestamp = String(timestampProvider())
        let nonce = nonceProvider()
        let bodyHash = ShellCrypto.sha256Hex(request.httpBody.orEmpty)
        let canonical = "\(endpoint.method.rawValue)\n\(endpoint.path)\n\(timestamp)\n\(nonce)\n\(bodyHash)"
        let signature = ShellCrypto.hmacSHA256Hex(message: canonical, secret: secretKey)

        signed.setValue(timestamp, forHTTPHeaderField: "X-Timestamp")
        signed.setValue(nonce, forHTTPHeaderField: "X-Nonce")
        signed.setValue(signature, forHTTPHeaderField: "X-Signature")
        return signed
    }
}
