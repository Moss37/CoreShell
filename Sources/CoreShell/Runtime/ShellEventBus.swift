import Foundation

public protocol ShellEvent: Sendable {}

/// 强类型并发安全事件总线（基于 AsyncStream，Task 取消时自动清理订阅，零内存泄漏）
public actor ShellEventBus {
    private struct Subscription {
        let id: UUID
        let deliver: @Sendable (any ShellEvent) -> Void
        let finish: @Sendable () -> Void
    }

    private var subscribers: [ObjectIdentifier: [UUID: Subscription]] = [:]

    public init() {}

    public func publish<Event: ShellEvent>(_ event: Event) {
        let key = ObjectIdentifier(Event.self)
        guard let bucket = subscribers[key] else { return }
        for subscription in bucket.values {
            subscription.deliver(event)
        }
    }

    public func subscribe<Event: ShellEvent>(_ type: Event.Type) -> AsyncStream<Event> {
        let key = ObjectIdentifier(type)
        let id = UUID()

        return AsyncStream { continuation in
            let subscription = Subscription(
                id: id,
                deliver: { raw in
                    if let typed = raw as? Event {
                        continuation.yield(typed)
                    }
                },
                finish: {
                    continuation.finish()
                }
            )
            subscribers[key, default: [:]][id] = subscription

            continuation.onTermination = { [weak self] _ in
                Task {
                    await self?.removeSubscriber(key: key, id: id)
                }
            }
        }
    }

    public func subscriberCount<Event: ShellEvent>(for type: Event.Type) -> Int {
        subscribers[ObjectIdentifier(type)].or([:]).count
    }

    private func removeSubscriber(key: ObjectIdentifier, id: UUID) {
        subscribers[key]?.removeValue(forKey: id)
        if subscribers[key]?.isEmpty == true {
            subscribers.removeValue(forKey: key)
        }
    }
}
