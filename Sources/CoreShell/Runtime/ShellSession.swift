import Foundation
import UIKit

/// 会话失效/终止原因
public enum ShellSessionInvalidationReason: Equatable, Sendable {
    case manualLogout
    case tokenRefreshFailed
    case serverUnauthorized
}

/// 需要随会话结束重置内存态的模块协议（统一在主线程回调）
@MainActor
public protocol ShellSessionResettable: AnyObject {
    func resetForSessionTermination()
}

/// 会话终止广播事件（通过 `Shell.events` 派发给松耦合订阅方）
public struct ShellSessionTerminatedEvent: ShellEvent {
    public let reason: ShellSessionInvalidationReason
    public let expiredGeneration: UInt64
    public let newGeneration: UInt64

    public init(
        reason: ShellSessionInvalidationReason,
        expiredGeneration: UInt64,
        newGeneration: UInt64
    ) {
        self.reason = reason
        self.expiredGeneration = expiredGeneration
        self.newGeneration = newGeneration
    }
}

/// 全局会话生命周期协调器：
/// 统一收口「递增代际 + 取消进行中请求 -> 清理敏感凭证与用户态缓存 -> 重置路由栈切回登录页 -> 通知模块重置」
public final class ShellSession: @unchecked Sendable {
    public static let shared = ShellSession()

    private let lock = NSLock()
    private var currentGeneration: UInt64 = 1
    private var activeTasks: [UInt64: Set<Task<Void, Never>>] = [:]
    private var resettableTargets: [WeakResettableBox] = []

    private var loginViewControllerProvider: (@MainActor () -> UIViewController)?
    private var isHandlingTermination = false

    private var keychainStorage: (any ShellKeychainStorage)?
    private var userCache: ShellDiskCache
    private var hudOverride: (any ShellHUDProtocol)?
    private var eventBus: ShellEventBus?
    private var credentialKeys: [String]

    public init(
        keychain: (any ShellKeychainStorage)? = nil,
        userCache: ShellDiskCache = ShellDiskCache(directoryName: ShellConstants.Storage.defaultUserCacheDirectory),
        hud: (any ShellHUDProtocol)? = nil,
        eventBus: ShellEventBus? = nil,
        credentialKeys: [String] = ShellConstants.Storage.defaultCredentialKeys
    ) {
        self.keychainStorage = keychain
        self.userCache = userCache
        self.hudOverride = hud
        self.eventBus = eventBus
        self.credentialKeys = credentialKeys
    }

    /// 配置用户态缓存命名空间与需要清理的 Keychain 凭证 Key（不影响全局配置缓存）
    public func configure(
        userCache: ShellDiskCache? = nil,
        credentialKeys: [String]? = nil
    ) {
        lock.withLock {
            if let userCache {
                self.userCache = userCache
            }
            if let credentialKeys {
                self.credentialKeys = credentialKeys
            }
        }
    }

    /// 注册登录页构造器（由 App 启动或认证模块注入）
    public func registerLoginViewController(_ provider: @escaping @MainActor () -> UIViewController) {
        lock.withLock {
            loginViewControllerProvider = provider
        }
    }

    /// 注册需要随会话结束清理的模块/状态对象（弱引用持有，避免内存泄漏）
    public func registerResettable(_ target: any ShellSessionResettable) {
        lock.withLock {
            resettableTargets.removeAll { $0.value == nil }
            if !resettableTargets.contains(where: { $0.value === target }) {
                resettableTargets.append(WeakResettableBox(value: target))
            }
        }
    }

    /// 获取当前会话代际 ID（用于绑定请求生命周期与校验响应有效性）
    public func activeGeneration() -> UInt64 {
        lock.withLock { currentGeneration }
    }

    /// 校验某个请求代际是否仍然有效
    public func isGenerationValid(_ generation: UInt64) -> Bool {
        lock.withLock { currentGeneration == generation }
    }

    /// 将请求任务纳入当前会话管理；若代际已过期则立即取消
    public func track(task: Task<Void, Never>, for generation: UInt64) {
        let shouldCancelImmediately: Bool = lock.withLock {
            guard generation == currentGeneration else {
                return true
            }
            activeTasks[generation, default: []].insert(task)
            return false
        }
        if shouldCancelImmediately {
            task.cancel()
        }
    }

    /// 主动退出登录快捷入口
    public func logout() {
        terminate(reason: .manualLogout)
    }

    /// 统一会话终止清算入口：支持并发重入保护
    /// - Returns: 若本次调用实际执行了清算返回 `true`，若因已有并发清算进行中而被合并忽略返回 `false`
    @discardableResult
    public func terminate(reason: ShellSessionInvalidationReason) -> Bool {
        let snapshot: TerminationSnapshot? = lock.withLock {
            if isHandlingTermination {
                return nil
            }
            isHandlingTermination = true

            let expiredGeneration = currentGeneration
            currentGeneration &+= 1
            let newGeneration = currentGeneration

            var tasksToCancel = activeTasks.removeValue(forKey: expiredGeneration).or([])
            for remaining in activeTasks.values {
                tasksToCancel.formUnion(remaining)
            }
            activeTasks.removeAll()

            resettableTargets.removeAll { $0.value == nil }
            let targets = resettableTargets.compactMap { $0.value }

            return TerminationSnapshot(
                expiredGeneration: expiredGeneration,
                newGeneration: newGeneration,
                tasksToCancel: tasksToCancel,
                targets: targets,
                loginProvider: loginViewControllerProvider,
                keychain: keychainStorage,
                userCache: userCache,
                hud: hudOverride,
                eventBus: eventBus,
                credentialKeys: credentialKeys
            )
        }

        guard let snapshot else { return false }

        // 1. 取消当前会话所有进行中的请求任务
        for task in snapshot.tasksToCancel {
            task.cancel()
        }

        // 2. 异步清理敏感凭证与用户态缓存，并回到主线程完成状态重置、切登录页与事件广播
        Task { [weak self] in
            defer {
                self?.finishTermination()
            }

            let keychain = snapshot.keychain.or(Shell.keychain)
            for key in snapshot.credentialKeys {
                try? keychain.remove(forKey: key)
            }
            await snapshot.userCache.clearAll()

            await MainActor.run {
                for target in snapshot.targets {
                    target.resetForSessionTermination()
                }

                let hud = snapshot.hud.or(Shell.hud)
                hud.hideLoading()

                if let loginVC = snapshot.loginProvider?() {
                    let nav = UINavigationController(rootViewController: loginVC)
                    nav.modalPresentationStyle = .fullScreen
                    if let window = UIApplication.shellKeyWindow {
                        window.rootViewController?.dismiss(animated: false)
                        window.rootViewController = nav
                        window.makeKeyAndVisible()
                        UIView.transition(
                            with: window,
                            duration: 0.25,
                            options: .transitionCrossDissolve,
                            animations: nil
                        )
                    }
                }

                switch reason {
                case .manualLogout:
                    break
                case .tokenRefreshFailed, .serverUnauthorized:
                    hud.toast("登录状态已过期，请重新登录", style: .warning, duration: 2.0)
                }
            }

            let bus = snapshot.eventBus.or(Shell.events)
            await bus.publish(
                ShellSessionTerminatedEvent(
                    reason: reason,
                    expiredGeneration: snapshot.expiredGeneration,
                    newGeneration: snapshot.newGeneration
                )
            )
        }

        return true
    }

    private func finishTermination() {
        lock.withLock {
            isHandlingTermination = false
        }
    }

    /// 执行绑定当前会话代际的异步操作：
    /// - 若请求返回时会话代际已变化，自动丢弃过期响应并抛出 `ShellError.cancelled`
    /// - 若底层抛出 `ShellError.unauthorized`，自动触发统一会话终止清算
    public func performSessionBound<T: Sendable>(
        terminateOnUnauthorized: Bool = true,
        operation: @Sendable () async throws -> T
    ) async throws -> T {
        let requestGeneration = activeGeneration()

        do {
            let result = try await operation()
            try Task.checkCancellation()
            guard isGenerationValid(requestGeneration) else {
                throw ShellError.cancelled
            }
            return result
        } catch let shellError as ShellError where shellError == .unauthorized {
            if terminateOnUnauthorized, isGenerationValid(requestGeneration) {
                terminate(reason: .tokenRefreshFailed)
            }
            throw shellError
        }
    }
}

private struct WeakResettableBox {
    weak var value: (any ShellSessionResettable)?
}

private struct TerminationSnapshot: @unchecked Sendable {
    let expiredGeneration: UInt64
    let newGeneration: UInt64
    let tasksToCancel: Set<Task<Void, Never>>
    let targets: [any ShellSessionResettable]
    let loginProvider: (@MainActor () -> UIViewController)?
    let keychain: (any ShellKeychainStorage)?
    let userCache: ShellDiskCache
    let hud: (any ShellHUDProtocol)?
    let eventBus: ShellEventBus?
    let credentialKeys: [String]
}
