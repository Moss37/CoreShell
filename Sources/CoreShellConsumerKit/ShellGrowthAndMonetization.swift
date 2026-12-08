import CoreShell
import Foundation
import StoreKit
import UIKit

// MARK: - 1. ShellPopupCoordinator（全局弹窗优先级队列与频控中心）

public enum ShellPopupFrequency: Codable, Equatable, Sendable {
    case always
    case onceEver
    case oncePerSession
    case oncePerDay
    case cooldown(hours: Double)
}

@MainActor
public struct ShellPopupRequest {
    public let id: String
    public let priority: Int
    public let frequency: ShellPopupFrequency
    public let present: @MainActor (_ onDismiss: @escaping @MainActor () -> Void) -> Void

    public init(
        id: String,
        priority: Int,
        frequency: ShellPopupFrequency = .always,
        present: @escaping @MainActor (_ onDismiss: @escaping @MainActor () -> Void) -> Void
    ) {
        self.id = id
        self.priority = priority
        self.frequency = frequency
        self.present = present
    }
}

/// 全局弹窗优先级队列与频控调度器（避免首页多个运营/系统弹窗同时重叠打架）
@MainActor
public final class ShellPopupCoordinator {
    public static let shared = ShellPopupCoordinator()
    private static let storagePrefix = "coreshell.popup.last_shown."

    private let storage: any ShellKVStorage
    private let clock: any ShellClock
    private var queue: [ShellPopupRequest] = []
    private var sessionShownIDs: Set<String> = []
    public private(set) var activePopupID: String?

    public init(
        storage: any ShellKVStorage = Shell.kvStorage,
        clock: any ShellClock = SystemShellClock()
    ) {
        self.storage = storage
        self.clock = clock
    }

    /// 按优先级入队；若当前无正在展示的弹窗且满足频控策略则立即展示
    @discardableResult
    public func enqueue(_ request: ShellPopupRequest) -> Bool {
        guard canShow(id: request.id, frequency: request.frequency) else {
            return false
        }
        queue.removeAll { $0.id == request.id }
        queue.append(request)
        queue.sort { $0.priority > $1.priority }
        drainIfIdle()
        return true
    }

    public func canShow(id: String, frequency: ShellPopupFrequency) -> Bool {
        let now = clock.now
        let key = Self.storagePrefix + id
        switch frequency {
        case .always:
            return true
        case .onceEver:
            return storage.get(Date.self, forKey: key) == nil
        case .oncePerSession:
            return !sessionShownIDs.contains(id)
        case .oncePerDay:
            guard let last = storage.get(Date.self, forKey: key) else { return true }
            return !Calendar.current.isDate(last, inSameDayAs: now)
        case let .cooldown(hours):
            guard let last = storage.get(Date.self, forKey: key) else { return true }
            return now.timeIntervalSince(last) >= max(0, hours) * 3600
        }
    }

    public func pendingIDs() -> [String] {
        queue.map(\.id)
    }

    public func resetFrequency(for id: String) {
        sessionShownIDs.remove(id)
        storage.remove(forKey: Self.storagePrefix + id)
    }

    private func drainIfIdle() {
        guard activePopupID == nil, !queue.isEmpty else { return }
        let next = queue.removeFirst()
        guard canShow(id: next.id, frequency: next.frequency) else {
            drainIfIdle()
            return
        }
        activePopupID = next.id
        sessionShownIDs.insert(next.id)
        storage.set(clock.now, forKey: Self.storagePrefix + next.id)

        next.present { [weak self] in
            guard let self else { return }
            self.activePopupID = nil
            self.drainIfIdle()
        }
    }
}

// MARK: - 2. ShellIAPStoreManager（StoreKit 2 内购与订阅引擎）

public enum ShellIAPPurchaseOutcome: Equatable, Sendable {
    case purchased(productID: String, transactionID: UInt64)
    case pending
    case userCancelled
    case unverified(String)
}

public protocol ShellIAPReceiptVerifier: Sendable {
    func verify(productID: String, jwsRepresentation: String) async -> Bool
}

/// 基于 StoreKit 2 的零三方依赖内购与自动续期订阅管理器
@MainActor
public final class ShellIAPStoreManager {
    public static let shared = ShellIAPStoreManager()
    private static let entitlementsStorageKey = "coreshell.iap.entitlements"

    private let storage: any ShellKVStorage
    private var verifier: (any ShellIAPReceiptVerifier)?
    private nonisolated(unsafe) var updateListenerTask: Task<Void, Never>?

    public private(set) var products: [Product] = []
    public private(set) var activeEntitlementIDs: Set<String>

    public init(storage: any ShellKVStorage = Shell.kvStorage) {
        self.storage = storage
        let cached = storage.get([String].self, forKey: Self.entitlementsStorageKey) ?? []
        self.activeEntitlementIDs = Set(cached)
    }

    deinit {
        updateListenerTask?.cancel()
    }

    public func configure(verifier: (any ShellIAPReceiptVerifier)?) {
        self.verifier = verifier
    }

    /// 启动后台 Transaction.updates 监听（防止掉单与续订状态不同步）
    public func startTransactionObserver() {
        guard updateListenerTask == nil else { return }
        updateListenerTask = Task { [weak self] in
            for await verification in Transaction.updates {
                await self?.handleTransactionVerification(verification)
            }
        }
    }

    public func loadProducts(identifiers: Set<String>) async throws -> [Product] {
        let fetched = try await Product.products(for: identifiers)
        products = fetched.sorted { $0.price < $1.price }
        return products
    }

    public func purchase(_ product: Product) async throws -> ShellIAPPurchaseOutcome {
        let result = try await product.purchase()
        switch result {
        case let .success(verification):
            return await handleTransactionVerification(verification)
        case .userCancelled:
            return .userCancelled
        case .pending:
            return .pending
        @unknown default:
            return .userCancelled
        }
    }

    public func restorePurchases() async throws -> Set<String> {
        try await AppStore.sync()
        return await refreshCurrentEntitlements()
    }

    @discardableResult
    public func refreshCurrentEntitlements() async -> Set<String> {
        var active: Set<String> = []
        for await result in Transaction.currentEntitlements {
            if case let .verified(tx) = result, tx.revocationDate == nil {
                active.insert(tx.productID)
            }
        }
        activeEntitlementIDs = active
        storage.set(Array(active).sorted(), forKey: Self.entitlementsStorageKey)
        return active
    }

    public func hasEntitlement(_ productID: String) -> Bool {
        activeEntitlementIDs.contains(productID)
    }

    @discardableResult
    private func handleTransactionVerification(
        _ verification: VerificationResult<Transaction>
    ) async -> ShellIAPPurchaseOutcome {
        switch verification {
        case let .unverified(_, error):
            return .unverified(error.localizedDescription)
        case let .verified(transaction):
            if let verifier {
                let serverOK = await verifier.verify(
                    productID: transaction.productID,
                    jwsRepresentation: verification.jwsRepresentation
                )
                guard serverOK else {
                    return .unverified("Server receipt verification failed")
                }
            }
            activeEntitlementIDs.insert(transaction.productID)
            storage.set(Array(activeEntitlementIDs).sorted(), forKey: Self.entitlementsStorageKey)
            await transaction.finish()
            return .purchased(productID: transaction.productID, transactionID: transaction.id)
        }
    }
}

// MARK: - 3. ShellSplashAdCoordinator（开屏广告与倒计时跳过容器）

public struct ShellSplashAdItem: Equatable, Sendable {
    public let id: String
    public let title: String
    public let subtitle: String?
    public let image: UIImage?
    public let durationSeconds: Int
    public let targetURL: URL?

    public init(
        id: String,
        title: String,
        subtitle: String? = nil,
        image: UIImage? = nil,
        durationSeconds: Int = 3,
        targetURL: URL? = nil
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.image = image
        self.durationSeconds = max(1, durationSeconds)
        self.targetURL = targetURL
    }
}

@MainActor
public final class ShellSplashAdViewController: UIViewController {
    private let item: ShellSplashAdItem
    private let onFinish: @MainActor (_ tappedURL: URL?) -> Void
    private let skipButton = UIButton(type: .system)
    private var remainingSeconds: Int
    private nonisolated(unsafe) var timerTask: Task<Void, Never>?

    public init(item: ShellSplashAdItem, onFinish: @escaping @MainActor (_ tappedURL: URL?) -> Void) {
        self.item = item
        self.remainingSeconds = item.durationSeconds
        self.onFinish = onFinish
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        timerTask?.cancel()
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ShellColor.brandPrimary.uiColor

        if let image = item.image {
            let imageView = UIImageView(image: image)
            imageView.contentMode = .scaleAspectFill
            imageView.clipsToBounds = true
            view.addSubview(imageView)
            imageView.shell.pinEdges(to: view)
        }

        let contentStack = ShellStack(axis: .vertical, spacing: ShellMetrics.sm)
        let titleLabel = ShellLabel(style: .display, color: .textOnBrand)
        titleLabel.text = item.title
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 0
        contentStack.add(titleLabel)
        if let subtitle = item.subtitle {
            let sub = ShellLabel(style: .body, color: .textOnBrand)
            sub.text = subtitle
            sub.textAlignment = .center
            sub.numberOfLines = 0
            contentStack.add(sub)
        }
        view.addSubview(contentStack)
        contentStack.shell.centerInSuperview()
        NSLayoutConstraint.activate([
            contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: ShellMetrics.xl),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -ShellMetrics.xl)
        ])

        var skipConfig = UIButton.Configuration.filled()
        skipConfig.baseBackgroundColor = UIColor.black.withAlphaComponent(0.45)
        skipConfig.baseForegroundColor = .white
        skipConfig.cornerStyle = .capsule
        skipConfig.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12)
        skipButton.configuration = skipConfig
        skipButton.translatesAutoresizingMaskIntoConstraints = false
        skipButton.addTarget(self, action: #selector(didTapSkip), for: .touchUpInside)
        view.addSubview(skipButton)
        NSLayoutConstraint.activate([
            skipButton.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: ShellMetrics.md),
            skipButton.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -ShellMetrics.lg),
            skipButton.heightAnchor.constraint(equalToConstant: 32)
        ])
        updateSkipTitle()

        let tap = UITapGestureRecognizer(target: self, action: #selector(didTapAdBody))
        view.addGestureRecognizer(tap)
        startCountdown()
    }

    private func updateSkipTitle() {
        skipButton.setTitle("跳过 \(remainingSeconds)s", for: .normal)
    }

    private func startCountdown() {
        timerTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled, self.remainingSeconds > 0 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled else { return }
                self.remainingSeconds -= 1
                if self.remainingSeconds <= 0 {
                    self.finish(tappedURL: nil)
                } else {
                    self.updateSkipTitle()
                }
            }
        }
    }

    @objc private func didTapSkip() {
        finish(tappedURL: nil)
    }

    @objc private func didTapAdBody() {
        finish(tappedURL: item.targetURL)
    }

    private func finish(tappedURL: URL?) {
        timerTask?.cancel()
        timerTask = nil
        dismiss(animated: true) { [onFinish] in
            onFinish(tappedURL)
        }
    }
}

// MARK: - 4. ShellAppReviewPrompter（智能好评引导器）

public struct ShellReviewPromptConfig: Equatable, Sendable {
    public let minPositiveEvents: Int
    public let cooldownDays: Int

    public init(minPositiveEvents: Int = 3, cooldownDays: Int = 90) {
        self.minPositiveEvents = max(1, minPositiveEvents)
        self.cooldownDays = max(1, cooldownDays)
    }
}

@MainActor
public final class ShellAppReviewPrompter {
    private static let countKey = "coreshell.review.positive_count"
    private static let lastPromptKey = "coreshell.review.last_prompt_date"

    private let storage: any ShellKVStorage
    private let clock: any ShellClock
    private let config: ShellReviewPromptConfig

    public init(
        config: ShellReviewPromptConfig = ShellReviewPromptConfig(),
        storage: any ShellKVStorage = Shell.kvStorage,
        clock: any ShellClock = SystemShellClock()
    ) {
        self.config = config
        self.storage = storage
        self.clock = clock
    }

    /// 记录一次正向用户行为（如完成下单、发布成功、阅读完成），满足条件时自动触发系统评分弹窗
    @discardableResult
    public func recordPositiveEvent(autoPrompt: Bool = true) -> Bool {
        let count = (storage.get(Int.self, forKey: Self.countKey) ?? 0) + 1
        storage.set(count, forKey: Self.countKey)
        guard isEligibleToPrompt() else { return false }
        if autoPrompt {
            requestSystemReview()
        }
        return true
    }

    public func isEligibleToPrompt() -> Bool {
        let count = storage.get(Int.self, forKey: Self.countKey) ?? 0
        guard count >= config.minPositiveEvents else { return false }
        if let last = storage.get(Date.self, forKey: Self.lastPromptKey) {
            let cooldown = TimeInterval(config.cooldownDays) * 86_400
            if clock.now.timeIntervalSince(last) < cooldown {
                return false
            }
        }
        return true
    }

    public func requestSystemReview() {
        storage.set(clock.now, forKey: Self.lastPromptKey)
        if let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }) {
            if #available(iOS 18.0, *) {
                AppStore.requestReview(in: scene)
            } else {
                SKStoreReviewController.requestReview(in: scene)
            }
        }
    }
}

// MARK: - 5. ShellSharePosterGenerator（社交裂变海报生成器）

public struct ShellSharePosterSpec: Sendable {
    public let title: String
    public let subtitle: String
    public let authorName: String
    public let inviteCode: String?
    public let qrPayload: String
    public let accentColorHex: String

    public init(
        title: String,
        subtitle: String,
        authorName: String,
        inviteCode: String? = nil,
        qrPayload: String,
        accentColorHex: String = "#4F46E5"
    ) {
        self.title = title
        self.subtitle = subtitle
        self.authorName = authorName
        self.inviteCode = inviteCode
        self.qrPayload = qrPayload
        self.accentColorHex = accentColorHex
    }
}

@MainActor
public enum ShellSharePosterGenerator {
    /// 纯 UIKit 离屏渲染生成高清社交分享海报（内置二维码绘制）
    public static func render(spec: ShellSharePosterSpec, size: CGSize = CGSize(width: 750, height: 1120)) async -> UIImage {
        let qrImage = try? await ShellBarcodeProcessor.generateQRCode(payload: spec.qrPayload, sizePixels: 200)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { ctx in
            let bounds = CGRect(origin: .zero, size: size)
            let accent = UIColor(shellHex: spec.accentColorHex)

            // 背景渐变底色
            UIColor.systemBackground.setFill()
            ctx.fill(bounds)

            let headerRect = CGRect(x: 0, y: 0, width: size.width, height: size.height * 0.42)
            accent.setFill()
            ctx.fill(headerRect)

            // 白色内容卡片
            let cardRect = CGRect(x: 40, y: 120, width: size.width - 80, height: size.height - 200)
            let cardPath = UIBezierPath(roundedRect: cardRect, cornerRadius: 28)
            UIColor.secondarySystemBackground.setFill()
            cardPath.fill()

            let titleAttr: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 42, weight: .bold),
                .foregroundColor: UIColor.label
            ]
            NSString(string: spec.title).draw(
                in: CGRect(x: 76, y: 180, width: cardRect.width - 72, height: 160),
                withAttributes: titleAttr
            )

            let subAttr: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 28, weight: .regular),
                .foregroundColor: UIColor.secondaryLabel
            ]
            NSString(string: spec.subtitle).draw(
                in: CGRect(x: 76, y: 350, width: cardRect.width - 72, height: 220),
                withAttributes: subAttr
            )

            let footerY = cardRect.maxY - 240
            if let qrImage {
                qrImage.draw(in: CGRect(x: cardRect.maxX - 220, y: footerY, width: 180, height: 180))
            }

            let authorAttr: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 26, weight: .semibold),
                .foregroundColor: UIColor.label
            ]
            NSString(string: "来自：\(spec.authorName)").draw(
                at: CGPoint(x: 76, y: footerY + 24),
                withAttributes: authorAttr
            )

            if let invite = spec.inviteCode {
                let codeAttr: [NSAttributedString.Key: Any] = [
                    .font: UIFont.monospacedSystemFont(ofSize: 26, weight: .bold),
                    .foregroundColor: accent
                ]
                NSString(string: "邀请码：\(invite)").draw(
                    at: CGPoint(x: 76, y: footerY + 78),
                    withAttributes: codeAttr
                )
            }

            let hintAttr: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 22, weight: .regular),
                .foregroundColor: UIColor.secondaryLabel
            ]
            NSString(string: "长按识别二维码立即体验").draw(
                at: CGPoint(x: 76, y: footerY + 132),
                withAttributes: hintAttr
            )
        }
    }
}
