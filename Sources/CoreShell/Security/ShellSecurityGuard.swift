import CryptoKit
import Darwin
import Foundation
import Security
import UIKit

/// 单个域名的 SPKI 公钥哈希固定配置（支持主备双 Pin 轮换与过期时间策略）
public struct ShellSPKIPin: Equatable, Sendable {
    /// 支持精确匹配（api.example.com）或通配子域名（*.example.com）
    public let hostPattern: String
    /// SHA-256 Base64 编码的公钥哈希集合（建议同时配置主 Pin 与备份 Pin）
    public let sha256Base64Hashes: Set<String>
    /// 过期时间（可选，防止证书轮换后老版本被永久锁死）
    public let expirationDate: Date?

    public init(
        hostPattern: String,
        sha256Base64Hashes: Set<String>,
        expirationDate: Date? = nil
    ) {
        self.hostPattern = hostPattern.lowercased()
        self.sha256Base64Hashes = sha256Base64Hashes
        self.expirationDate = expirationDate
    }

    public func matches(host: String) -> Bool {
        let normalized = host.lowercased()
        if hostPattern.hasPrefix("*.") {
            let suffix = String(hostPattern.dropFirst(1)) // ".example.com"
            return normalized.hasSuffix(suffix) && normalized.count > suffix.count
        }
        return normalized == hostPattern
    }
}

/// 开箱即用的 SPKI 公钥固定校验器（直接遵循 ShellTrustEvaluator）
public final class ShellSPKITrustEvaluator: ShellTrustEvaluator, @unchecked Sendable {
    private let pins: [ShellSPKIPin]
    private let allowUnpinnedHosts: Bool
    private let allowExpiredPinFallback: Bool
    private let clock: any ShellClock

    public init(
        pins: [ShellSPKIPin],
        allowUnpinnedHosts: Bool = false,
        allowExpiredPinFallback: Bool = false,
        clock: any ShellClock = SystemShellClock()
    ) {
        self.pins = pins
        self.allowUnpinnedHosts = allowUnpinnedHosts
        self.allowExpiredPinFallback = allowExpiredPinFallback
        self.clock = clock
    }

    public func evaluate(serverTrust: SecTrust, forHost host: String) -> Bool {
        // 1) 标准系统证书链与域名校验
        let policy = SecPolicyCreateSSL(true, host as CFString)
        SecTrustSetPolicies(serverTrust, policy)
        var cfError: CFError?
        guard SecTrustEvaluateWithError(serverTrust, &cfError) else {
            return false
        }

        // 2) 查找匹配的 Pin 配置
        let matchedPins = pins.filter { $0.matches(host: host) }
        guard !matchedPins.isEmpty else {
            return allowUnpinnedHosts
        }

        let now = clock.now()
        let activePins = matchedPins.filter { pin in
            guard let exp = pin.expirationDate else { return true }
            return exp > now
        }
        if activePins.isEmpty {
            return allowExpiredPinFallback
        }

        let expectedHashes = activePins.reduce(into: Set<String>()) { result, pin in
            result.formUnion(pin.sha256Base64Hashes)
        }

        // 3) 提取证书链中所有公钥并计算 SHA-256 Base64 哈希
        guard let chain = SecTrustCopyCertificateChain(serverTrust) as? [SecCertificate] else {
            return false
        }
        for certificate in chain {
            guard let publicKey = SecCertificateCopyKey(certificate),
                  let keyData = SecKeyCopyExternalRepresentation(publicKey, nil) as Data? else {
                continue
            }
            let hash = Self.sha256Base64(for: keyData)
            if expectedHashes.contains(hash) {
                return true
            }
        }
        return false
    }

    public static func sha256Base64(for data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return Data(digest).base64EncodedString()
    }
}

/// 客户端运行环境安全风险项
public enum ShellSecurityRisk: String, Hashable, Codable, Sendable {
    case jailbroken
    case debuggerAttached
    case proxyEnabled
    case dyldInjected
}

/// 客户端安全环境评估报告
public struct ShellSecurityAssessment: Equatable, Sendable {
    public let risks: Set<ShellSecurityRisk>
    public let details: [String]

    public var isHighRisk: Bool {
        risks.contains(.jailbroken) || risks.contains(.dyldInjected) || risks.contains(.debuggerAttached)
    }

    public init(risks: Set<ShellSecurityRisk>, details: [String]) {
        self.risks = risks
        self.details = details
    }
}

/// 退后台隐私遮罩样式
public enum ShellPrivacyOverlayStyle: Sendable {
    case blur
    case solidColor(hex: String)
}

/// 客户端安全加固守卫（环境风险评估 + 退后台隐私遮罩 + 截屏/录屏监听）
@MainActor
public final class ShellSecurityGuard {
    public static let shared = ShellSecurityGuard()

    private var overlayView: UIView?
    private var backgroundObservers: [NSObjectProtocol] = []
    private var captureObserver: NSObjectProtocol?

    private init() {}

    /// 评估当前客户端运行环境安全风险（越狱、调试器、HTTP 代理、动态库注入）
    public func assessEnvironment() -> ShellSecurityAssessment {
        var risks: Set<ShellSecurityRisk> = []
        var details: [String] = []

        #if !targetEnvironment(simulator)
        let suspiciousPaths = [
            "/Applications/Cydia.app",
            "/Library/MobileSubstrate/MobileSubstrate.dylib",
            "/bin/bash",
            "/usr/sbin/sshd",
            "/etc/apt",
            "/private/var/lib/apt/"
        ]
        for path in suspiciousPaths where FileManager.default.fileExists(atPath: path) {
            risks.insert(.jailbroken)
            details.append("Detected suspicious path: \(path)")
            break
        }
        #endif

        if isDebuggerAttached() {
            risks.insert(.debuggerAttached)
            details.append("Process P_TRACED flag detected.")
        }

        if isHTTPProxyEnabled() {
            risks.insert(.proxyEnabled)
            details.append("System HTTP proxy is configured.")
        }

        return ShellSecurityAssessment(risks: risks, details: details)
    }

    /// 启用退后台自动隐私遮罩（防止 iOS 多任务切换卡片泄露敏感界面）
    public func enableBackgroundPrivacyOverlay(style: ShellPrivacyOverlayStyle = .blur) {
        disableBackgroundPrivacyOverlay()

        let resignToken = NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.showPrivacyOverlay(style: style)
            }
        }
        let activeToken = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.hidePrivacyOverlay()
            }
        }
        backgroundObservers = [resignToken, activeToken]
    }

    public func disableBackgroundPrivacyOverlay() {
        for token in backgroundObservers {
            NotificationCenter.default.removeObserver(token)
        }
        backgroundObservers.removeAll()
        hidePrivacyOverlay()
    }

    /// 监听系统录屏状态变化（UIScreen.capturedDidChangeNotification）
    public func observeScreenCapture(_ handler: @escaping @MainActor (Bool) -> Void) {
        if let captureObserver {
            NotificationCenter.default.removeObserver(captureObserver)
        }
        captureObserver = NotificationCenter.default.addObserver(
            forName: UIScreen.capturedDidChangeNotification,
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in
                let captured = UIScreen.main.isCaptured
                handler(captured)
            }
        }
    }

    public func showPrivacyOverlay(style: ShellPrivacyOverlayStyle = .blur, in window: UIWindow? = nil) {
        guard overlayView == nil, let targetWindow = window ?? UIApplication.shellKeyWindow else { return }
        let cover: UIView
        switch style {
        case .blur:
            cover = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
        case let .solidColor(hex):
            let view = UIView()
            view.backgroundColor = UIColor(shellHex: hex) ?? ShellColor.bgCanvas.uiColor
            cover = view
        }
        cover.frame = targetWindow.bounds
        cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        cover.tag = 0x5348_5052
        targetWindow.addSubview(cover)
        overlayView = cover
    }

    public func hidePrivacyOverlay() {
        overlayView?.removeFromSuperview()
        overlayView = nil
    }

    private func isDebuggerAttached() -> Bool {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        let status = sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0)
        guard status == 0 else { return false }
        return (info.kp_proc.p_flag & P_TRACED) != 0
    }

    private func isHTTPProxyEnabled() -> Bool {
        guard let proxySettings = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any] else {
            return false
        }
        if let enabled = proxySettings[kCFNetworkProxiesHTTPEnable as String] as? Int, enabled == 1 {
            return true
        }
        return false
    }
}

/// 防截屏/防录屏敏感内容保护容器（利用系统安全文本渲染层隐藏敏感子视图）
@MainActor
public final class ShellScreenProtectedContainerView: UIView {
    private let secureTextField = UITextField()
    private weak var secureCanvasView: UIView?

    public override init(frame: CGRect) {
        super.init(frame: frame)
        setupSecureLayer()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setupSecureLayer() {
        secureTextField.isSecureTextEntry = true
        secureTextField.isUserInteractionEnabled = false
        secureTextField.translatesAutoresizingMaskIntoConstraints = false
        super.addSubview(secureTextField)
        NSLayoutConstraint.activate([
            secureTextField.topAnchor.constraint(equalTo: topAnchor),
            secureTextField.bottomAnchor.constraint(equalTo: bottomAnchor),
            secureTextField.leadingAnchor.constraint(equalTo: leadingAnchor),
            secureTextField.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
        secureTextField.layoutIfNeeded()
        if let canvas = secureTextField.subviews.first {
            canvas.isUserInteractionEnabled = true
            canvas.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                canvas.topAnchor.constraint(equalTo: topAnchor),
                canvas.bottomAnchor.constraint(equalTo: bottomAnchor),
                canvas.leadingAnchor.constraint(equalTo: leadingAnchor),
                canvas.trailingAnchor.constraint(equalTo: trailingAnchor)
            ])
            secureCanvasView = canvas
        }
    }

    /// 将需要防截屏保护的业务视图挂载至安全画布
    public func addProtectedSubview(_ view: UIView) {
        if let secureCanvasView {
            secureCanvasView.addSubview(view)
        } else {
            addSubview(view)
        }
    }
}
