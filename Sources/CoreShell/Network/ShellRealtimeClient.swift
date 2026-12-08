import Foundation

/// 实时长连接状态机
public enum ShellRealtimeState: Equatable, Sendable {
    case disconnected
    case connecting
    case connected
    case reconnecting(attempt: Int)
    case suspended
}

/// WebSocket 收发消息模型
public enum ShellRealtimeMessage: Equatable, Sendable {
    case text(String)
    case data(Data)
}

/// WebSocket 连接配置
public struct ShellRealtimeConfig: Equatable, Sendable {
    public let url: URL
    public let headers: [String: String]
    public let heartbeatIntervalSeconds: TimeInterval
    public let baseReconnectDelaySeconds: TimeInterval
    public let maxReconnectDelaySeconds: TimeInterval
    public let maxReconnectAttempts: Int

    public init(
        url: URL,
        headers: [String: String] = [:],
        heartbeatIntervalSeconds: TimeInterval = 25,
        baseReconnectDelaySeconds: TimeInterval = 1.0,
        maxReconnectDelaySeconds: TimeInterval = 30.0,
        maxReconnectAttempts: Int = 8
    ) {
        self.url = url
        self.headers = headers
        self.heartbeatIntervalSeconds = max(5, heartbeatIntervalSeconds)
        self.baseReconnectDelaySeconds = max(0.5, baseReconnectDelaySeconds)
        self.maxReconnectDelaySeconds = max(baseReconnectDelaySeconds, maxReconnectDelaySeconds)
        self.maxReconnectAttempts = max(0, maxReconnectAttempts)
    }
}

/// 基于 URLSessionWebSocketTask 的托管长连接客户端（支持心跳保活、指数退避重连、前后台挂起/恢复与多路 AsyncStream 广播）
public actor ShellRealtimeClient {
    public let config: ShellRealtimeConfig
    public private(set) var state: ShellRealtimeState = .disconnected

    private let session: URLSession
    private nonisolated(unsafe) var webSocketTask: URLSessionWebSocketTask?
    private var receiveLoopTask: Task<Void, Never>?
    private var heartbeatTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var reconnectAttempt = 0
    private var isManuallyClosed = false

    private var messageContinuations: [UUID: AsyncStream<ShellRealtimeMessage>.Continuation] = [:]
    private var stateContinuations: [UUID: AsyncStream<ShellRealtimeState>.Continuation] = [:]

    public init(config: ShellRealtimeConfig, session: URLSession = .shared) {
        self.config = config
        self.session = session
    }

    deinit {
        receiveLoopTask?.cancel()
        heartbeatTask?.cancel()
        reconnectTask?.cancel()
        webSocketTask?.cancel(with: .goingAway, reason: nil)
    }

    public func messages() -> AsyncStream<ShellRealtimeMessage> {
        let id = UUID()
        return AsyncStream { continuation in
            messageContinuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeMessageContinuation(id: id) }
            }
        }
    }

    public func stateChanges() -> AsyncStream<ShellRealtimeState> {
        let id = UUID()
        return AsyncStream { continuation in
            stateContinuations[id] = continuation
            continuation.yield(state)
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeStateContinuation(id: id) }
            }
        }
    }

    public func connect() {
        isManuallyClosed = false
        reconnectTask?.cancel()
        reconnectTask = nil
        openSocket()
    }

    public func disconnect() {
        isManuallyClosed = true
        teardownSocket()
        transition(to: .disconnected)
    }

    /// 退后台时挂起连接，节省电量和后台配额
    public func suspendForBackground() {
        guard state != .disconnected else { return }
        teardownSocket()
        transition(to: .suspended)
    }

    /// 返回前台时自动恢复连接
    public func resumeFromBackground() {
        guard state == .suspended, !isManuallyClosed else { return }
        reconnectAttempt = 0
        openSocket()
    }

    public func send(_ message: ShellRealtimeMessage) async throws {
        guard let task = webSocketTask else {
            throw ShellError.networkUnavailable
        }
        switch message {
        case let .text(str):
            try await task.send(.string(str))
        case let .data(raw):
            try await task.send(.data(raw))
        }
    }

    /// 计算第 N 次重连的指数退避延迟（秒）
    public func reconnectDelay(forAttempt attempt: Int) -> TimeInterval {
        let exponent = max(0, attempt - 1)
        let raw = config.baseReconnectDelaySeconds * pow(2.0, Double(exponent))
        return min(config.maxReconnectDelaySeconds, raw)
    }

    // MARK: - Private

    private func openSocket() {
        teardownSocket()
        transition(to: reconnectAttempt == 0 ? .connecting : .reconnecting(attempt: reconnectAttempt))

        var request = URLRequest(url: config.url)
        for (key, value) in config.headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        let task = session.webSocketTask(with: request)
        self.webSocketTask = task
        task.resume()

        reconnectAttempt = 0
        transition(to: .connected)
        startReceiveLoop(for: task)
        startHeartbeat(for: task)
    }

    private func startReceiveLoop(for task: URLSessionWebSocketTask) {
        receiveLoopTask?.cancel()
        receiveLoopTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let incoming = try await task.receive()
                    switch incoming {
                    case let .string(text):
                        await self?.broadcast(.text(text))
                    case let .data(data):
                        await self?.broadcast(.data(data))
                    @unknown default:
                        break
                    }
                } catch {
                    await self?.handleDisconnectError()
                    break
                }
            }
        }
    }

    private func startHeartbeat(for task: URLSessionWebSocketTask) {
        heartbeatTask?.cancel()
        let intervalNs = UInt64(config.heartbeatIntervalSeconds * 1_000_000_000)
        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: intervalNs)
                guard !Task.isCancelled else { break }
                let failed = await withCheckedContinuation { continuation in
                    task.sendPing { error in
                        continuation.resume(returning: error != nil)
                    }
                }
                if failed {
                    await self?.handleDisconnectError()
                    break
                }
            }
        }
    }

    private func handleDisconnectError() {
        guard !isManuallyClosed, state != .suspended else { return }
        teardownSocket()

        reconnectAttempt += 1
        guard reconnectAttempt <= config.maxReconnectAttempts else {
            transition(to: .disconnected)
            return
        }
        let delay = reconnectDelay(forAttempt: reconnectAttempt)
        transition(to: .reconnecting(attempt: reconnectAttempt))
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.openSocket()
        }
    }

    private func teardownSocket() {
        receiveLoopTask?.cancel()
        receiveLoopTask = nil
        heartbeatTask?.cancel()
        heartbeatTask = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        webSocketTask?.cancel(with: .normalClosure, reason: nil)
        webSocketTask = nil
    }

    private func transition(to newState: ShellRealtimeState) {
        guard state != newState else { return }
        state = newState
        for continuation in stateContinuations.values {
            continuation.yield(newState)
        }
    }

    private func broadcast(_ message: ShellRealtimeMessage) {
        for continuation in messageContinuations.values {
            continuation.yield(message)
        }
    }

    private func removeMessageContinuation(id: UUID) {
        messageContinuations.removeValue(forKey: id)
    }

    private func removeStateContinuation(id: UUID) {
        stateContinuations.removeValue(forKey: id)
    }
}

// MARK: - Server-Sent Events (SSE) 流式解析器

/// 标准 Server-Sent Events 事件模型（适用于 AI 流式输出与服务端单向推送）
public struct ShellSSEEvent: Equatable, Sendable {
    public let id: String?
    public let event: String?
    public let data: String
    public let retryMilliseconds: Int?

    public init(id: String? = nil, event: String? = nil, data: String, retryMilliseconds: Int? = nil) {
        self.id = id
        self.event = event
        self.data = data
        self.retryMilliseconds = retryMilliseconds
    }
}

/// 增量 UTF-8 SSE 解析器（支持跨分片粘包/半包、多行 data 拼接与注释忽略）
public struct ShellSSEParser: Sendable {
    private var buffer = ""
    private var currentID: String?
    private var currentEvent: String?
    private var dataLines: [String] = []
    private var currentRetry: Int?

    public init() {}

    public mutating func feed(_ chunk: String) -> [ShellSSEEvent] {
        buffer.append(chunk.replacingOccurrences(of: "\r\n", with: "\n"))
        var events: [ShellSSEEvent] = []

        while let newlineIndex = buffer.firstIndex(of: "\n") {
            let line = String(buffer[..<newlineIndex])
            buffer.removeSubrange(...newlineIndex)

            if line.isEmpty {
                if !dataLines.isEmpty {
                    events.append(ShellSSEEvent(
                        id: currentID,
                        event: currentEvent,
                        data: dataLines.joined(separator: "\n"),
                        retryMilliseconds: currentRetry
                    ))
                }
                currentEvent = nil
                dataLines.removeAll()
                currentRetry = nil
                continue
            }

            if line.hasPrefix(":") { continue }

            let field: String
            let value: String
            if let colon = line.firstIndex(of: ":") {
                field = String(line[..<colon])
                var rawVal = String(line[line.index(after: colon)...])
                if rawVal.hasPrefix(" ") {
                    rawVal.removeFirst()
                }
                value = rawVal
            } else {
                field = line
                value = ""
            }

            switch field {
            case "id":
                currentID = value
            case "event":
                currentEvent = value
            case "data":
                dataLines.append(value)
            case "retry":
                currentRetry = Int(value)
            default:
                break
            }
        }
        return events
    }
}
