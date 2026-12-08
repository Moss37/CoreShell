import Foundation

/// 候选服务端节点描述
public struct ShellEndpointNode: Hashable, Sendable {
    public let id: String
    public let baseURL: URL
    public let healthPath: String

    public init(id: String, baseURL: URL, healthPath: String = "/health") {
        self.id = id
        self.baseURL = baseURL
        self.healthPath = healthPath
    }

    public var healthURL: URL {
        baseURL.appendingPathComponent(healthPath)
    }
}

/// 单节点测速结果
public struct ShellNodeBenchmarkResult: Sendable {
    public let node: ShellEndpointNode
    public let pingResult: ShellPingResult

    public init(node: ShellEndpointNode, pingResult: ShellPingResult) {
        self.node = node
        self.pingResult = pingResult
    }

    public var latencyMs: Double {
        pingResult.latencyMs.or(.greatestFiniteMagnitude)
    }
}

/// 多节点并发测速、最优节点维护与故障自动切换协调器
/// - 使用 `withTaskGroup` 并发测速，避免串行等待叠加耗时
/// - 结合抖动容差（`jitterMarginMs`）与切换冷却窗口（`switchCooldownSeconds`）避免网络微抖动引发频繁切线
public actor ShellNodeSelector {
    private let pingService: any ShellPingService
    private var nodes: [ShellEndpointNode]
    private var activeNode: ShellEndpointNode?
    private var rankedNodes: [ShellEndpointNode]
    private var lastSwitchDate: Date?
    private let switchCooldownSeconds: TimeInterval
    private let jitterMarginMs: Double

    public init(
        nodes: [ShellEndpointNode],
        pingService: any ShellPingService = ShellHTTPPingService(),
        switchCooldownSeconds: TimeInterval = ShellConstants.Network.defaultNodeCooldownSeconds,
        jitterMarginMs: Double = ShellConstants.Network.defaultNodeJitterMarginMs
    ) {
        self.nodes = nodes
        self.pingService = pingService
        self.activeNode = nodes.first
        self.rankedNodes = nodes
        self.switchCooldownSeconds = max(0, switchCooldownSeconds)
        self.jitterMarginMs = max(0, jitterMarginMs)
    }

    public func updateNodes(_ newNodes: [ShellEndpointNode]) {
        self.nodes = newNodes
        if let current = activeNode, !newNodes.contains(current) {
            self.activeNode = newNodes.first
        } else if self.activeNode == nil {
            self.activeNode = newNodes.first
        }
        self.rankedNodes = newNodes
    }

    public func currentNode() -> ShellEndpointNode? {
        activeNode
    }

    public func currentBaseURL(fallback: URL) -> URL {
        (activeNode?.baseURL).or(fallback)
    }

    /// 并发对所有候选节点测速，过滤不可达节点并按 RTT 排序更新最优节点
    @discardableResult
    public func benchmarkAll(
        method: ShellHTTPMethod = .head,
        timeout: TimeInterval = 3.0
    ) async -> [ShellNodeBenchmarkResult] {
        guard !nodes.isEmpty else { return [] }

        let targetNodes = nodes
        let service = pingService

        let results: [ShellNodeBenchmarkResult] = await withTaskGroup(
            of: ShellNodeBenchmarkResult.self,
            returning: [ShellNodeBenchmarkResult].self
        ) { group in
            for node in targetNodes {
                group.addTask {
                    let ping = await service.pingOnce(
                        url: node.healthURL,
                        method: method,
                        timeout: timeout
                    )
                    return ShellNodeBenchmarkResult(node: node, pingResult: ping)
                }
            }

            var collected: [ShellNodeBenchmarkResult] = []
            for await item in group {
                collected.append(item)
            }
            return collected
        }

        let reachable = results
            .filter { $0.pingResult.isReachable && $0.pingResult.latencyMs != nil }
            .sorted { $0.latencyMs < $1.latencyMs }

        let unreachable = results.filter { !($0.pingResult.isReachable && $0.pingResult.latencyMs != nil) }
        self.rankedNodes = reachable.map(\.node) + unreachable.map(\.node)

        if let best = reachable.first {
            let currentResult = activeNode.flatMap { current in
                reachable.first { $0.node == current }
            }
            applyBestNodeIfNeeded(best: best, currentResult: currentResult)
        }

        let sorted = results.sorted { $0.latencyMs < $1.latencyMs }
        #if DEBUG
        await ShellNetworkDiagnosticsStore.shared.recordBenchmark(sorted)
        #endif
        return sorted
    }

    /// 请求遇到传输层/网关故障（超时、断网、502/503/504）时，切换到下一个候选节点并返回新的 baseURL
    public func failoverFrom(failedBaseURL: URL) -> URL? {
        let candidates = rankedNodes.isEmpty ? nodes : rankedNodes
        guard !candidates.isEmpty else { return nil }

        if let nextNode = candidates.first(where: { $0.baseURL != failedBaseURL }) {
            activeNode = nextNode
            lastSwitchDate = Date()
            return nextNode.baseURL
        }
        return nil
    }

    private func applyBestNodeIfNeeded(
        best: ShellNodeBenchmarkResult,
        currentResult: ShellNodeBenchmarkResult?
    ) {
        guard let current = activeNode else {
            activeNode = best.node
            lastSwitchDate = Date()
            return
        }

        if current == best.node {
            return
        }

        // 若当前活跃节点已不可达，无视冷却窗口与抖动容差立即切换至最佳可达节点
        guard let currentResult else {
            activeNode = best.node
            lastSwitchDate = Date()
            return
        }

        if let lastSwitch = lastSwitchDate,
           Date().timeIntervalSince(lastSwitch) < switchCooldownSeconds {
            return
        }

        // 仅当新节点延迟明显优于当前节点（超出抖动容差）时才切换，避免频繁建连
        if best.latencyMs + jitterMarginMs < currentResult.latencyMs {
            activeNode = best.node
            lastSwitchDate = Date()
        }
    }

    #if DEBUG
    /// 获取所有已配置的候选节点（仅 DEBUG 构建可用）
    public func availableNodes() -> [ShellEndpointNode] {
        nodes
    }

    /// 手动指定当前活跃节点并重置冷却计时（仅 DEBUG 构建可用）
    public func selectNode(_ target: ShellEndpointNode) {
        guard nodes.contains(target) else { return }
        activeNode = target
        lastSwitchDate = Date()
        rankedNodes = [target] + rankedNodes.filter { $0 != target }
    }
    #endif
}
