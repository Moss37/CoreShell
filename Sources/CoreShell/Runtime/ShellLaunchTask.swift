import Foundation

public enum ShellLaunchPhase: Int, Comparable, CaseIterable, Sendable {
    /// 首屏渲染前完成（无隐私合规风险的基础配置、主题、路由）
    case preConsentCritical = 0
    /// 首屏渲染后异步执行（无隐私合规风险的预热任务）
    case preConsentDeferred = 1
    /// 用户明确同意隐私政策后才允许触发（埋点、推送、崩溃监控、设备指纹等）
    case postConsent = 2

    public static func < (lhs: ShellLaunchPhase, rhs: ShellLaunchPhase) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

public enum ShellLaunchTaskState: Equatable, Sendable {
    case pending
    case running
    case succeeded
    case failed(String)
}

public struct ShellLaunchContext: Sendable {
    public let config: ShellConfig
    public let container: ShellContainer

    public init(config: ShellConfig, container: ShellContainer) {
        self.config = config
        self.container = container
    }
}

public protocol ShellLaunchTask: Sendable {
    static var identifier: String { get }
    var phase: ShellLaunchPhase { get }
    var dependencies: [String] { get }
    var timeout: TimeInterval { get }
    func execute(context: ShellLaunchContext) async throws
}

public extension ShellLaunchTask {
    var dependencies: [String] { [] }
    var timeout: TimeInterval { 5.0 }
}

public enum ShellLaunchSchedulerError: Error, Equatable, LocalizedError, Sendable {
    case duplicateIdentifier(String)
    case cyclicDependency([String])
    case missingDependency(task: String, dependency: String)
    case invalidPhaseDependency(task: String, taskPhase: ShellLaunchPhase, dependency: String, dependencyPhase: ShellLaunchPhase)
    case unsatisfiedCrossPhaseDependency(task: String, dependency: String)
    case taskTimeout(String)

    public var errorDescription: String? {
        switch self {
        case .duplicateIdentifier(let id):
            return "Duplicate launch task identifier: '\(id)'"
        case .cyclicDependency(let cycle):
            return "Cyclic launch task dependency detected: \(cycle.joined(separator: " -> "))"
        case let .missingDependency(task, dependency):
            return "Launch task '\(task)' depends on missing task '\(dependency)'"
        case let .invalidPhaseDependency(task, taskPhase, dependency, dependencyPhase):
            return "Launch task '\(task)' (\(taskPhase)) cannot depend on later-phase task '\(dependency)' (\(dependencyPhase))"
        case let .unsatisfiedCrossPhaseDependency(task, dependency):
            return "Launch task '\(task)' requires prerequisite '\(dependency)' to succeed first"
        case .taskTimeout(let id):
            return "Launch task '\(id)' timed out"
        }
    }
}

/// 支持隐私合规门禁、跨阶段方向校验、单飞并发去重与 DAG 依赖编排的启动任务调度器
public actor ShellLaunchScheduler {
    private static let consentStorageKey = "coreshell.runtime.privacy_consent_granted"

    private var tasks: [String: any ShellLaunchTask] = [:]
    private var taskStates: [String: ShellLaunchTaskState] = [:]
    private var inFlightTasks: [String: Task<Void, Error>] = [:]
    private var duplicateIdentifiers: [String] = []
    private var duplicateIdentifierSet: Set<String> = []
    private var isConsentGranted: Bool
    private let kvStorage: any ShellKVStorage
    private let logger: DefaultShellLogger
    private let clock: any ShellClock

    public init(
        kvStorage: any ShellKVStorage,
        logger: DefaultShellLogger = DefaultShellLogger(),
        clock: any ShellClock = SystemShellClock()
    ) {
        self.kvStorage = kvStorage
        self.logger = logger
        self.clock = clock
        self.isConsentGranted = kvStorage.get(Bool.self, forKey: Self.consentStorageKey).orFalse
    }

    /// 注册启动任务；若 identifier 重复则拒绝覆盖并记录冲突，后续阶段调度将被阻断以防止关键任务被静默跳过
    @discardableResult
    public func register(_ task: any ShellLaunchTask) -> Bool {
        let id = type(of: task).identifier
        if tasks[id] != nil {
            if duplicateIdentifierSet.insert(id).inserted {
                duplicateIdentifiers.append(id)
            }
            logger.error("Duplicate launch task identifier rejected: '\(id)'", category: "Runtime")
            return false
        }
        tasks[id] = task
        taskStates[id] = .pending
        return true
    }

    /// 严格注册启动任务，重复 identifier 直接抛出 `.duplicateIdentifier`
    public func registerStrict(_ task: any ShellLaunchTask) throws {
        let id = type(of: task).identifier
        if tasks[id] != nil {
            throw ShellLaunchSchedulerError.duplicateIdentifier(id)
        }
        tasks[id] = task
        taskStates[id] = .pending
    }

    public func hasPrivacyConsent() -> Bool {
        isConsentGranted
    }

    public func state(for identifier: String) -> ShellLaunchTaskState {
        taskStates[identifier].or(.pending)
    }

    public func executedTaskIdentifiers() -> Set<String> {
        Set(taskStates.compactMap { key, state in
            state == .succeeded ? key : nil
        })
    }

    /// 按拓扑排序返回指定阶段的执行顺序，并校验重复标识冲突与跨阶段依赖方向（禁止早阶段依赖晚阶段）
    public func resolveExecutionOrder(for phase: ShellLaunchPhase) throws -> [any ShellLaunchTask] {
        if let firstConflict = duplicateIdentifiers.first {
            throw ShellLaunchSchedulerError.duplicateIdentifier(firstConflict)
        }
        let phaseTasks = tasks.values.filter { $0.phase == phase }
        let phaseMap = Dictionary(uniqueKeysWithValues: phaseTasks.map { (type(of: $0).identifier, $0) })

        var inDegree: [String: Int] = [:]
        var adjacency: [String: [String]] = [:]

        for task in phaseTasks {
            let id = type(of: task).identifier
            inDegree[id] = inDegree[id].orZero
            for dep in task.dependencies {
                if phaseMap[dep] != nil {
                    adjacency[dep, default: []].append(id)
                    inDegree[id, default: 0] += 1
                } else if let depTask = tasks[dep] {
                    if depTask.phase > phase {
                        throw ShellLaunchSchedulerError.invalidPhaseDependency(
                            task: id,
                            taskPhase: phase,
                            dependency: dep,
                            dependencyPhase: depTask.phase
                        )
                    }
                } else if taskStates[dep] != .succeeded {
                    throw ShellLaunchSchedulerError.missingDependency(task: id, dependency: dep)
                }
            }
        }

        var queue = inDegree.filter { $0.value == 0 }.map(\.key).sorted()
        var ordered: [any ShellLaunchTask] = []

        while !queue.isEmpty {
            let current = queue.removeFirst()
            if let task = phaseMap[current] {
                ordered.append(task)
            }
            for neighbor in adjacency[current].orEmpty.sorted() {
                inDegree[neighbor, default: 0] -= 1
                if inDegree[neighbor] == 0 {
                    queue.append(neighbor)
                }
            }
        }

        if ordered.count != phaseTasks.count {
            let remaining = inDegree.filter { $0.value > 0 }.map(\.key).sorted()
            throw ShellLaunchSchedulerError.cyclicDependency(remaining)
        }

        return ordered
    }

    /// 执行指定阶段：同任务并发重入自动合并到同一个 in-flight Task，且强制校验跨阶段依赖已成功完成
    public func run(phase: ShellLaunchPhase, context: ShellLaunchContext) async throws {
        if phase == .postConsent && context.config.privacyConsentRequired && !isConsentGranted {
            logger.info("Privacy consent not granted; deferring postConsent tasks.", category: "Runtime")
            return
        }

        let ordered = try resolveExecutionOrder(for: phase)
        for task in ordered {
            let id = type(of: task).identifier
            if taskStates[id] == .succeeded { continue }

            // 校验跨阶段依赖必须已经成功执行（禁止依赖未完成或失败时放行）
            for dep in task.dependencies {
                if let depTask = tasks[dep], depTask.phase < phase {
                    if let runningDep = inFlightTasks[dep] {
                        try await runningDep.value
                    }
                    if taskStates[dep] != .succeeded {
                        throw ShellLaunchSchedulerError.unsatisfiedCrossPhaseDependency(task: id, dependency: dep)
                    }
                }
            }

            try await executeSingleFlight(task: task, id: id, context: context)
        }
    }

    /// 用户点击同意隐私协议后调用，立即解锁并调度全部 postConsent 任务
    public func grantPrivacyConsent(context: ShellLaunchContext) async throws {
        isConsentGranted = true
        kvStorage.set(true, forKey: Self.consentStorageKey)
        try await run(phase: .postConsent, context: context)
    }

    private func commitTaskResult(id: String, succeeded: Bool, errorMessage: String?) {
        inFlightTasks.removeValue(forKey: id)
        if succeeded {
            taskStates[id] = .succeeded
        } else {
            taskStates[id] = .failed(errorMessage.or("Unknown error"))
        }
    }

    private func executeSingleFlight(
        task: any ShellLaunchTask,
        id: String,
        context: ShellLaunchContext
    ) async throws {
        if let existing = inFlightTasks[id] {
            try await existing.value
            return
        }

        taskStates[id] = .running
        let loggerCopy = logger
        let clockCopy = clock
        let timeoutSeconds = task.timeout

        // 共享任务在返回前主动提交终态到 actor，确保任何跨阶段等待 `runningDep.value` 的调用方恢复时立即可见 `.succeeded`
        let work = Task<Void, Error> { [weak self] in
            let start = clockCopy.now
            do {
                try await Self.runWithTimeout(seconds: timeoutSeconds, identifier: id, clock: clockCopy) {
                    try await task.execute(context: context)
                }
                let durationMs = clockCopy.now.timeIntervalSince(start) * 1000
                loggerCopy.record(.launchTaskCompleted(identifier: id, durationMs: durationMs, succeeded: true))
                await self?.commitTaskResult(id: id, succeeded: true, errorMessage: nil)
            } catch {
                let durationMs = clockCopy.now.timeIntervalSince(start) * 1000
                loggerCopy.record(.launchTaskCompleted(identifier: id, durationMs: durationMs, succeeded: false))
                loggerCopy.error("Launch task '\(id)' failed: \(error.localizedDescription)", category: "Runtime")
                await self?.commitTaskResult(id: id, succeeded: false, errorMessage: error.localizedDescription)
                throw error
            }
        }

        inFlightTasks[id] = work
        try await work.value
    }

    private static func runWithTimeout(
        seconds: TimeInterval,
        identifier: String,
        clock: any ShellClock,
        operation: @escaping @Sendable () async throws -> Void
    ) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                try await operation()
            }
            group.addTask {
                try await clock.sleep(seconds: max(0.01, seconds))
                throw ShellLaunchSchedulerError.taskTimeout(identifier)
            }
            if let _ = try await group.next() {
                group.cancelAll()
            }
        }
    }
}
