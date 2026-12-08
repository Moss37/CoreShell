#if DEBUG
import Foundation

/// DEBUG 网络故障注入与 Mock 模式
public enum ShellNetworkFaultMode: Equatable, Sendable {
    case none
    case addedLatency(ms: Int)
    case forceTimeout
    case forceStatusCode(Int)
    case mockResponse(statusCode: Int, jsonBody: String)

    public var displayName: String {
        switch self {
        case .none:
            return "正常"
        case let .addedLatency(ms):
            return "弱网 +\(ms)ms"
        case .forceTimeout:
            return "模拟超时"
        case let .forceStatusCode(code):
            return "模拟 HTTP \(code)"
        case let .mockResponse(code, _):
            return "Mock JSON (\(code))"
        }
    }
}

/// 故障注入规则配置（支持按 pathPrefix 精准命中）
public struct ShellNetworkFaultRule: Equatable, Sendable {
    public let mode: ShellNetworkFaultMode
    public let pathPrefix: String?

    public init(mode: ShellNetworkFaultMode, pathPrefix: String? = nil) {
        self.mode = mode
        if let pathPrefix, !pathPrefix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            self.pathPrefix = pathPrefix
        } else {
            self.pathPrefix = nil
        }
    }

    public func matches(path: String) -> Bool {
        guard mode != .none else { return false }
        guard let prefix = pathPrefix else { return true }
        return path.hasPrefix(prefix)
    }
}

/// 网络故障拦截结果
public enum ShellFaultInjectionOutcome: Sendable {
    case proceed
    case syntheticResponse(statusCode: Int, data: Data)
    case throwError(ShellError)
}

/// 线程安全的 DEBUG 网络故障注入与 Mock 控制器
public actor ShellNetworkFaultInjector {
    public static let shared = ShellNetworkFaultInjector()

    private var activeRule: ShellNetworkFaultRule = ShellNetworkFaultRule(mode: .none)

    public init() {}

    public func setRule(_ rule: ShellNetworkFaultRule) {
        self.activeRule = rule
    }

    public func setMode(_ mode: ShellNetworkFaultMode, pathPrefix: String? = nil) {
        self.activeRule = ShellNetworkFaultRule(mode: mode, pathPrefix: pathPrefix)
    }

    public func currentRule() -> ShellNetworkFaultRule {
        activeRule
    }

    public func reset() {
        activeRule = ShellNetworkFaultRule(mode: .none)
    }

    /// 在实际网络发包前执行故障/Mock 判定
    public func evaluate(for path: String) async -> ShellFaultInjectionOutcome {
        guard activeRule.matches(path: path) else { return .proceed }

        switch activeRule.mode {
        case .none:
            return .proceed
        case let .addedLatency(ms):
            if ms > 0 {
                try? await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000)
            }
            return .proceed
        case .forceTimeout:
            return .throwError(.timeout)
        case let .forceStatusCode(code):
            return .syntheticResponse(statusCode: code, data: Data())
        case let .mockResponse(statusCode, jsonBody):
            return .syntheticResponse(statusCode: statusCode, data: Data(jsonBody.utf8))
        }
    }
}

/// 将 URLRequest 导出为可直接复制到终端执行的 cURL 命令
public enum ShellCURLBuilder {
    public static func build(from request: URLRequest) -> String {
        let method = (request.httpMethod).or("GET")
        let urlString = (request.url?.absoluteString).orEmpty
        var parts: [String] = ["curl -X \(method)"]

        if let headers = request.allHTTPHeaderFields {
            for key in headers.keys.sorted() {
                if let value = headers[key] {
                    let safeValue = key.lowercased() == "authorization" ? "Bearer <REDACTED>" : value
                    let escaped = safeValue.replacingOccurrences(of: "'", with: "'\\''")
                    parts.append("-H '\(key): \(escaped)'")
                }
            }
        }

        if let body = request.httpBody, !body.isEmpty,
           let bodyText = String(data: body, encoding: .utf8) {
            let escaped = bodyText.replacingOccurrences(of: "'", with: "'\\''")
            parts.append("-d '\(escaped)'")
        }

        parts.append("'\(urlString)'")
        return parts.joined(separator: " \\\n  ")
    }
}
#endif
