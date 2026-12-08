import CoreShell
import AuthenticationServices
import Foundation
import UIKit

// MARK: - 1. ShellPrivacyConsentSheet（多版本隐私协议合规弹窗）

public struct ShellPrivacyPolicyVersion: Codable, Equatable, Sendable {
    public let version: String
    public let title: String
    public let summary: String

    public init(version: String, title: String = "用户协议与隐私政策", summary: String) {
        self.version = version
        self.title = title
        self.summary = summary
    }
}

@MainActor
public final class ShellPrivacyConsentManager {
    public static let agreedVersionKey = "coreshell.privacy.agreed_version"

    private let storage: any ShellKVStorage

    public init(storage: any ShellKVStorage = Shell.kvStorage) {
        self.storage = storage
    }

    public func needsConsent(for policy: ShellPrivacyPolicyVersion) -> Bool {
        storage.get(String.self, forKey: Self.agreedVersionKey) != policy.version
    }

    public func markAgreed(policy: ShellPrivacyPolicyVersion) {
        storage.set(policy.version, forKey: Self.agreedVersionKey)
        ShellServices.shared.activateAfterPrivacyAgreed()
    }

    public func presentIfNeeded(
        policy: ShellPrivacyPolicyVersion,
        from presenter: UIViewController,
        onAgree: @escaping @MainActor () -> Void
    ) {
        guard needsConsent(for: policy) else {
            onAgree()
            return
        }
        let alert = UIAlertController(title: policy.title, message: policy.summary, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "暂不同意", style: .cancel))
        alert.addAction(UIAlertAction(title: "同意并继续", style: .default) { [weak self] _ in
            self?.markAgreed(policy: policy)
            onAgree()
        })
        presenter.present(alert, animated: true)
    }
}

// MARK: - 2. ShellLoginFlowViewController（C 端通用登录模板）

@MainActor
public final class ShellLoginFlowViewController: UIViewController {
    private let phoneField = UITextField()
    private let otpInput = ShellOTPCodeInputView(length: 6)
    private let countdownButton = ShellCountdownButton(idleTitle: "获取验证码")
    private let agreementSwitch = UISwitch()
    private let agreementRow = UIStackView()

    public var onRequestOTP: (@MainActor (_ phone: String) -> Void)?
    public var onLoginSuccess: (@MainActor (_ phone: String, _ code: String) -> Void)?

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "登录 / 注册"
        view.backgroundColor = ShellColor.bgCanvas.uiColor

        let stack = ShellStack(axis: .vertical, spacing: ShellMetrics.md)

        let heading = ShellLabel(style: .title1, color: .textPrimary)
        heading.text = "欢迎回来"

        phoneField.placeholder = "请输入 11 位手机号"
        phoneField.keyboardType = .phonePad
        phoneField.borderStyle = .roundedRect
        phoneField.heightAnchor.constraint(equalToConstant: 46).isActive = true

        countdownButton.addTarget(self, action: #selector(handleSendOTP), for: .touchUpInside)

        otpInput.onComplete = { [weak self] code in
            self?.attemptLogin(code: code)
        }

        agreementRow.axis = .horizontal
        agreementRow.spacing = 8
        agreementRow.alignment = .center
        let agreeLabel = ShellLabel(style: .caption, color: .textSecondary)
        agreeLabel.text = "我已阅读并同意《用户协议》与《隐私政策》"
        agreeLabel.numberOfLines = 0
        agreementRow.addArrangedSubview(agreementSwitch)
        agreementRow.addArrangedSubview(agreeLabel)

        let loginBtn = ShellButton("登录", variant: .primary)
        loginBtn.onTap { [weak self] in
            guard let self else { return }
            self.attemptLogin(code: self.otpInput.code)
        }

        stack.add([heading, phoneField, countdownButton, otpInput, agreementRow, loginBtn])
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: ShellMetrics.xl),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: ShellMetrics.lg),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -ShellMetrics.lg)
        ])
    }

    @objc private func handleSendOTP() {
        let phone = (phoneField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard phone.count >= 6 else {
            Shell.hud.toast("请输入有效手机号", style: .warning)
            return
        }
        countdownButton.start(seconds: 60)
        onRequestOTP?(phone)
        Shell.hud.toast("验证码已发送（演示验证码 123456）", style: .success)
    }

    private func attemptLogin(code: String) {
        guard agreementSwitch.isOn else {
            ShellHaptics.trigger(.warning)
            let anim = CAKeyframeAnimation(keyPath: "transform.translation.x")
            anim.values = [-8, 8, -5, 5, 0]
            anim.duration = 0.3
            agreementRow.layer.add(anim, forKey: "shake")
            Shell.hud.toast("请先勾选用户协议与隐私政策", style: .warning)
            return
        }
        guard code.count == otpInput.length else {
            otpInput.triggerErrorShake()
            return
        }
        let phone = (phoneField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        onLoginSuccess?(phone, code)
        Shell.hud.toast("登录成功", style: .success)
        dismiss(animated: true)
    }
}

// MARK: - 3. ShellCoachMarkOverlay（新手功能高亮气泡引导）

@MainActor
public final class ShellCoachMarkOverlay: UIView {
    private static let shownPrefix = "coreshell.coachmark.shown."

    private let cutoutRect: CGRect
    private let onDismiss: @MainActor () -> Void

    private init(frame: CGRect, cutoutRect: CGRect, message: String, onDismiss: @escaping @MainActor () -> Void) {
        self.cutoutRect = cutoutRect
        self.onDismiss = onDismiss
        super.init(frame: frame)

        let overlayPath = UIBezierPath(rect: bounds)
        let holePath = UIBezierPath(roundedRect: cutoutRect.insetBy(dx: -6, dy: -6), cornerRadius: 12)
        overlayPath.append(holePath)
        overlayPath.usesEvenOddFillRule = true

        let maskLayer = CAShapeLayer()
        maskLayer.path = overlayPath.cgPath
        maskLayer.fillRule = .evenOdd
        maskLayer.fillColor = UIColor.black.withAlphaComponent(0.62).cgColor
        layer.addSublayer(maskLayer)

        let bubble = ShellCard(spacing: ShellMetrics.xs)
        let label = ShellLabel(style: .body, color: .textPrimary)
        label.text = message
        label.numberOfLines = 0
        let okBtn = ShellButton("我知道了", variant: .primary)
        okBtn.onTap { [weak self] in
            self?.dismissOverlay()
        }
        bubble.contentStack.add([label, okBtn])
        addSubview(bubble)

        let showBelow = cutoutRect.maxY + 140 < bounds.height
        NSLayoutConstraint.activate([
            bubble.leadingAnchor.constraint(equalTo: leadingAnchor, constant: ShellMetrics.lg),
            bubble.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -ShellMetrics.lg),
            showBelow
                ? bubble.topAnchor.constraint(equalTo: topAnchor, constant: cutoutRect.maxY + 16)
                : bubble.bottomAnchor.constraint(equalTo: topAnchor, constant: max(120, cutoutRect.minY - 16))
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @discardableResult
    public static func showIfNeeded(
        key: String,
        targetView: UIView,
        message: String,
        in container: UIView,
        storage: any ShellKVStorage = Shell.kvStorage,
        force: Bool = false,
        onDismiss: @escaping @MainActor () -> Void = {}
    ) -> ShellCoachMarkOverlay? {
        let storageKey = shownPrefix + key
        if !force, storage.get(Bool.self, forKey: storageKey) == true {
            return nil
        }
        storage.set(true, forKey: storageKey)
        let rect = targetView.convert(targetView.bounds, to: container)
        let overlay = ShellCoachMarkOverlay(frame: container.bounds, cutoutRect: rect, message: message, onDismiss: onDismiss)
        container.addSubview(overlay)
        return overlay
    }

    private func dismissOverlay() {
        removeFromSuperview()
        onDismiss()
    }
}

// MARK: - 4. ShellCheckInCalendarView（每日连续签到激励组件）

@MainActor
public final class ShellCheckInCalendarView: UIView {
    private let streakLabel = ShellLabel(style: .title2, color: .textPrimary)
    private let daysStack = UIStackView()
    private let checkInButton = ShellButton("立即签到 +10 积分", variant: .primary)

    public private(set) var checkedDays: Int = 0
    public private(set) var isCheckedToday: Bool = false
    public var onCheckIn: (@MainActor (_ newStreak: Int) -> Void)?

    public override init(frame: CGRect) {
        super.init(frame: frame)
        let card = ShellCard(spacing: ShellMetrics.sm)
        daysStack.axis = .horizontal
        daysStack.spacing = 6
        daysStack.distribution = .fillEqually
        daysStack.heightAnchor.constraint(equalToConstant: 44).isActive = true

        checkInButton.onTap { [weak self] in
            self?.performCheckIn()
        }
        card.contentStack.add([streakLabel, daysStack, checkInButton])
        addSubview(card)
        card.shell.pinEdges(to: self)
        configure(streakDays: 2, isCheckedToday: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public func configure(streakDays: Int, isCheckedToday: Bool) {
        self.checkedDays = max(0, min(7, streakDays))
        self.isCheckedToday = isCheckedToday
        render()
    }

    public func performCheckIn() {
        guard !isCheckedToday else { return }
        ShellHaptics.trigger(.success)
        checkedDays = min(7, checkedDays + 1)
        isCheckedToday = true
        render()
        onCheckIn?(checkedDays)
    }

    private func render() {
        streakLabel.text = "已连续签到 \(checkedDays) / 7 天"
        daysStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for day in 1...7 {
            let pill = UILabel()
            pill.textAlignment = .center
            pill.font = ShellFont.caption.uiFont
            pill.layer.cornerRadius = 8
            pill.clipsToBounds = true
            let done = day <= checkedDays
            pill.text = done ? "✓\(day)" : "D\(day)"
            pill.backgroundColor = done ? ShellColor.brandPrimary.uiColor : ShellColor.bgCanvas.uiColor
            pill.textColor = done ? ShellColor.textOnBrand.uiColor : ShellColor.textSecondary.uiColor
            daysStack.addArrangedSubview(pill)
        }
        checkInButton.isEnabled = !isCheckedToday
        checkInButton.setTitle(isCheckedToday ? "今日已签到 ✓" : "立即签到 +10 积分", for: .normal)
    }
}
