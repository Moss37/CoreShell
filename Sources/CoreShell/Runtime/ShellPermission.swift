import AppTrackingTransparency
import AVFoundation
import Contacts
import CoreBluetooth
import CoreLocation
import CoreMotion
import EventKit
import Intents
import LocalAuthentication
import MediaPlayer
import Network
import Photos
import PhotosUI
import Speech
import UIKit
import UserNotifications

/// 统一 iOS 系统权限类型（覆盖 19 种高频系统权限）
public enum ShellPermissionKind: String, CaseIterable, Hashable, Sendable {
    case notifications
    case camera
    case microphone
    case photoLibrary
    case photoLibraryAddOnly
    case locationWhenInUse
    case locationAlways
    case contacts
    case calendar
    case calendarWriteOnly
    case reminders
    case speechRecognition
    case mediaLibrary
    case motion
    case siri
    case focusStatus
    case tracking
    case bluetooth
    case localNetwork
    case biometrics

    /// 权限中文展示名（用于引导弹窗、权限管理中心与去设置提示）
    public var displayName: String {
        switch self {
        case .notifications: return "消息通知"
        case .camera: return "相机"
        case .microphone: return "麦克风"
        case .photoLibrary: return "相册读写"
        case .photoLibraryAddOnly: return "保存图片到相册"
        case .locationWhenInUse: return "定位（使用期间）"
        case .locationAlways: return "定位（始终允许）"
        case .contacts: return "通讯录"
        case .calendar: return "日历（完整访问）"
        case .calendarWriteOnly: return "日历（仅写入）"
        case .reminders: return "提醒事项"
        case .speechRecognition: return "语音识别"
        case .mediaLibrary: return "媒体与 Apple Music"
        case .motion: return "运动与健身"
        case .siri: return "Siri"
        case .focusStatus: return "专注模式状态"
        case .tracking: return "跨应用跟踪 (ATT)"
        case .bluetooth: return "蓝牙"
        case .localNetwork: return "局域网访问"
        case .biometrics: return "面容 / 触控 ID"
        }
    }

    /// 建议 SF Symbol 图标名（供权限管理中心与自定义弹窗使用）
    public var systemImageName: String {
        switch self {
        case .notifications: return "bell.badge"
        case .camera: return "camera"
        case .microphone: return "mic"
        case .photoLibrary, .photoLibraryAddOnly: return "photo.on.rectangle"
        case .locationWhenInUse, .locationAlways: return "location"
        case .contacts: return "person.crop.circle"
        case .calendar, .calendarWriteOnly: return "calendar"
        case .reminders: return "checklist"
        case .speechRecognition: return "waveform"
        case .mediaLibrary: return "music.note"
        case .motion: return "figure.walk"
        case .siri: return "sparkles"
        case .focusStatus: return "moon.circle"
        case .tracking: return "hand.raised"
        case .bluetooth: return "dot.radiowaves.left.and.right"
        case .localNetwork: return "network"
        case .biometrics: return "faceid"
        }
    }

    /// 对应宿主 App `Info.plist` 必须声明的隐私描述 Key（`notifications` 无需 Info.plist Key）
    public var requiredInfoPlistKey: String? {
        switch self {
        case .notifications: return nil
        case .camera: return "NSCameraUsageDescription"
        case .microphone: return "NSMicrophoneUsageDescription"
        case .photoLibrary: return "NSPhotoLibraryUsageDescription"
        case .photoLibraryAddOnly: return "NSPhotoLibraryAddUsageDescription"
        case .locationWhenInUse: return "NSLocationWhenInUseUsageDescription"
        case .locationAlways: return "NSLocationAlwaysAndWhenInUseUsageDescription"
        case .contacts: return "NSContactsUsageDescription"
        case .calendar: return "NSCalendarsUsageDescription"
        case .calendarWriteOnly: return "NSCalendarsWriteOnlyAccessUsageDescription"
        case .reminders: return "NSRemindersUsageDescription"
        case .speechRecognition: return "NSSpeechRecognitionUsageDescription"
        case .mediaLibrary: return "NSAppleMusicUsageDescription"
        case .motion: return "NSMotionUsageDescription"
        case .siri: return "NSSiriUsageDescription"
        case .focusStatus: return "NSFocusStatusUsageDescription"
        case .tracking: return "NSUserTrackingUsageDescription"
        case .bluetooth: return "NSBluetoothAlwaysUsageDescription"
        case .localNetwork: return "NSLocalNetworkUsageDescription"
        case .biometrics: return "NSFaceIDUsageDescription"
        }
    }

    /// 检查宿主 Bundle 的 `Info.plist` 是否已配置对应的隐私用途说明（避免直接申请触发系统 TCC 崩溃）
    public func hasInfoPlistUsageDescription(in bundle: Bundle = .main) -> Bool {
        guard let key = requiredInfoPlistKey else { return true }
        return !bundle.shell.string(forInfoKey: key).isEmpty
    }
}

/// 统一权限授权状态
public enum ShellPermissionStatus: String, Equatable, Hashable, Sendable {
    case notDetermined
    case authorized
    case limited
    case denied
    case restricted
    case unavailable

    /// 是否可视为已具备使用权限（包含相册 `.limited`、日历仅写入等）
    public var isGranted: Bool {
        self == .authorized || self == .limited
    }

    /// 是否可直接弹窗向系统申请
    public var canRequestDirectly: Bool {
        self == .notDetermined
    }

    /// 是否需要引导用户前往「系统设置」手动开启
    public var needsSettingsRedirect: Bool {
        self == .denied || self == .restricted
    }

    public var displayName: String {
        switch self {
        case .notDetermined: return "未询问"
        case .authorized: return "已授权"
        case .limited: return "部分授权"
        case .denied: return "已拒绝"
        case .restricted: return "受限制"
        case .unavailable: return "不可用"
        }
    }
}

/// 定位精度状态（区分精确位置与模糊位置）
public enum ShellLocationAccuracy: String, Equatable, Sendable {
    case full
    case reduced
    case unknown
}

/// 通知细粒度权限详情
public struct ShellNotificationDetails: Equatable, Sendable {
    public let status: ShellPermissionStatus
    public let isProvisional: Bool
    public let alertEnabled: Bool
    public let soundEnabled: Bool
    public let badgeEnabled: Bool
}

/// 权限引导弹窗文案模型（支持业务按权限类型或单次调用自定义）
public struct ShellPermissionPromptCopy: Equatable, Sendable {
    public var title: String
    public var message: String
    public var confirmTitle: String
    public var cancelTitle: String

    public init(
        title: String,
        message: String,
        confirmTitle: String,
        cancelTitle: String
    ) {
        self.title = title
        self.message = message
        self.confirmTitle = confirmTitle
        self.cancelTitle = cancelTitle
    }
}

/// 单个权限的前置说明与被拒引导默认文案组合
public struct ShellPermissionPromptConfig: Equatable, Sendable {
    public var rationale: ShellPermissionPromptCopy?
    public var deniedGuide: ShellPermissionPromptCopy?

    public init(
        rationale: ShellPermissionPromptCopy? = nil,
        deniedGuide: ShellPermissionPromptCopy? = nil
    ) {
        self.rationale = rationale
        self.deniedGuide = deniedGuide
    }
}

/// 业务自定义扩展权限协议（用于接入 HealthKit / HomeKit / 业务自定义隐私同意项，不强制 CoreShell 静态链接敏感系统库）
public protocol ShellCustomPermissionHandler: Sendable {
    var identifier: String { get }
    var displayName: String { get }
    func currentStatus() async -> ShellPermissionStatus
    func requestPermission() async -> ShellPermissionStatus
}

/// 自定义权限弹窗呈现协议（业务可替换为品牌化底部 Sheet、卡片弹窗或 SwiftUI 弹窗）
@MainActor
public protocol ShellPermissionPresenter: AnyObject {
    func presentRationale(
        for kind: ShellPermissionKind,
        copy: ShellPermissionPromptCopy,
        from presenter: UIViewController
    ) async -> Bool

    func presentDeniedGuide(
        for kind: ShellPermissionKind,
        copy: ShellPermissionPromptCopy,
        from presenter: UIViewController
    ) async -> Bool
}

/// 默认系统 UIAlertController 权限弹窗呈现器
@MainActor
public final class DefaultShellPermissionPresenter: ShellPermissionPresenter {
    public init() {}

    public func presentRationale(
        for kind: ShellPermissionKind,
        copy: ShellPermissionPromptCopy,
        from presenter: UIViewController
    ) async -> Bool {
        await presentAlert(copy: copy, from: presenter)
    }

    public func presentDeniedGuide(
        for kind: ShellPermissionKind,
        copy: ShellPermissionPromptCopy,
        from presenter: UIViewController
    ) async -> Bool {
        await presentAlert(copy: copy, from: presenter)
    }

    private func presentAlert(copy: ShellPermissionPromptCopy, from presenter: UIViewController) async -> Bool {
        await withCheckedContinuation { cont in
            let alert = UIAlertController(title: copy.title, message: copy.message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: copy.cancelTitle, style: .cancel) { _ in
                cont.resume(returning: false)
            })
            alert.addAction(UIAlertAction(title: copy.confirmTitle, style: .default) { _ in
                cont.resume(returning: true)
            })
            presenter.present(alert, animated: true)
        }
    }
}

/// 权限状态变更监听凭证（释放或调用 `cancel()` 自动停止监听）
@MainActor
public final class ShellPermissionObservation {
    private nonisolated(unsafe) var task: Task<Void, Never>?

    internal init(task: Task<Void, Never>) {
        self.task = task
    }

    public func cancel() {
        task?.cancel()
        task = nil
    }

    deinit {
        task?.cancel()
    }
}

// MARK: - 内部桥接器（CoreLocation / CoreBluetooth）

@MainActor
private final class ShellLocationPermissionBridge: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var continuation: CheckedContinuation<CLAuthorizationStatus, Never>?

    func request(always: Bool) async -> CLAuthorizationStatus {
        let current = manager.authorizationStatus
        if !always && (current == .authorizedWhenInUse || current == .authorizedAlways) {
            return current
        }
        if always && current == .authorizedAlways {
            return current
        }
        if current == .denied || current == .restricted {
            return current
        }

        manager.delegate = self
        return await withCheckedContinuation { cont in
            self.continuation = cont
            if always {
                self.manager.requestAlwaysAuthorization()
            } else {
                self.manager.requestWhenInUseAuthorization()
            }
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor [weak self] in
            guard let self, let cont = self.continuation else { return }
            if status == .notDetermined { return }
            self.continuation = nil
            self.manager.delegate = nil
            cont.resume(returning: status)
        }
    }
}

@MainActor
private final class ShellBluetoothPermissionBridge: NSObject, CBCentralManagerDelegate {
    private var central: CBCentralManager?
    private var continuation: CheckedContinuation<CBManagerAuthorization, Never>?

    func request() async -> CBManagerAuthorization {
        let current = CBManager.authorization
        if current != .notDetermined {
            return current
        }
        return await withCheckedContinuation { cont in
            self.continuation = cont
            self.central = CBCentralManager(delegate: self, queue: nil, options: [CBCentralManagerOptionShowPowerAlertKey: false])
        }
    }

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let auth = CBManager.authorization
        Task { @MainActor [weak self] in
            guard let self, let cont = self.continuation else { return }
            self.continuation = nil
            self.central?.delegate = nil
            self.central = nil
            cont.resume(returning: auth)
        }
    }
}

/// 局域网访问权限探测桥接器（基于 Apple TN3179 推荐方案：NWListener + NWBrowser 探测 PolicyDenied `-65570` 与本地服务发现）
private final class ShellLocalNetworkPermissionProbe: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.coreshell.permission.localnetwork")
    private let lock = NSLock()
    private var finished = false
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var continuation: CheckedContinuation<ShellPermissionStatus, Never>?

    func probe(serviceType: String, timeoutSeconds: TimeInterval) async -> ShellPermissionStatus {
        await withCheckedContinuation { cont in
            lock.lock()
            self.continuation = cont
            lock.unlock()

            let uniqueName = "cs-lnp-\(UUID().uuidString.prefix(8))"
            let tcpParams = NWParameters.tcp
            tcpParams.includePeerToPeer = true

            if let newListener = try? NWListener(using: tcpParams) {
                newListener.service = NWListener.Service(name: uniqueName, type: serviceType)
                newListener.newConnectionHandler = { conn in conn.cancel() }
                newListener.start(queue: queue)
                lock.lock()
                self.listener = newListener
                lock.unlock()
            }

            let browseParams = NWParameters()
            browseParams.includePeerToPeer = true
            let newBrowser = NWBrowser(for: .bonjour(type: serviceType, domain: nil), using: browseParams)

            newBrowser.stateUpdateHandler = { [weak self] state in
                switch state {
                case let .waiting(error), let .failed(error):
                    if case let .dns(dnsCode) = error, dnsCode == DNSServiceErrorType(kDNSServiceErr_PolicyDenied) {
                        self?.finish(with: .denied)
                    }
                default:
                    break
                }
            }

            newBrowser.browseResultsChangedHandler = { [weak self] results, _ in
                if !results.isEmpty {
                    self?.finish(with: .authorized)
                }
            }

            lock.lock()
            self.browser = newBrowser
            lock.unlock()
            newBrowser.start(queue: queue)

            let safeTimeout = max(0.5, timeoutSeconds)
            queue.asyncAfter(deadline: .now() + safeTimeout) { [weak self] in
                self?.finish(with: .denied)
            }
        }
    }

    private func finish(with status: ShellPermissionStatus) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        let cont = continuation
        continuation = nil
        let activeBrowser = browser
        let activeListener = listener
        browser = nil
        listener = nil
        lock.unlock()

        activeBrowser?.stateUpdateHandler = nil
        activeBrowser?.browseResultsChangedHandler = nil
        activeBrowser?.cancel()
        activeListener?.cancel()
        cont?.resume(returning: status)
    }
}

/// 统一 iOS 系统权限查询、申请、监听、设置回跳复检与可扩展自定义权限门面
public enum ShellPermission {
    /// 全局可替换的权限弹窗呈现器（默认系统 UIAlertController）
    @MainActor
    public static var presenter: any ShellPermissionPresenter = DefaultShellPermissionPresenter()

    /// 全局按权限类型自定义默认文案
    @MainActor
    public static var promptConfigProvider: (@MainActor (ShellPermissionKind) -> ShellPermissionPromptConfig?)?

    @MainActor
    private static var customHandlers: [String: any ShellCustomPermissionHandler] = [:]

    @MainActor
    private static var inFlightKinds: Set<ShellPermissionKind> = []

    /// 局域网权限探测使用的 Bonjour 服务类型（宿主需在 Info.plist 的 `NSBonjourServices` 中声明同类型，默认 `_lnp._tcp`）
    @MainActor
    public static var localNetworkBonjourServiceType: String = "_lnp._tcp"

    /// 局域网权限最近一次探测结果缓存（iOS 无静默查询 API，未探测前返回 `.notDetermined`）
    @MainActor
    private static var cachedLocalNetworkStatus: ShellPermissionStatus = .notDetermined

    // MARK: - 自定义扩展权限注册（如 HealthKit / HomeKit / 业务隐私同意）

    @MainActor
    public static func registerCustomHandler(_ handler: any ShellCustomPermissionHandler) {
        customHandlers[handler.identifier] = handler
    }

    @MainActor
    public static func unregisterCustomHandler(identifier: String) {
        customHandlers.removeValue(forKey: identifier)
    }

    @MainActor
    public static func customStatus(identifier: String) async -> ShellPermissionStatus {
        guard let handler = customHandlers[identifier] else { return .unavailable }
        return await handler.currentStatus()
    }

    @discardableResult
    @MainActor
    public static func requestCustom(identifier: String) async -> ShellPermissionStatus {
        guard let handler = customHandlers[identifier] else { return .unavailable }
        return await handler.requestPermission()
    }

    // MARK: - 文案解析（单次调用参数 > 全局配置 > 框架默认）

    @MainActor
    public static func resolvedRationaleCopy(
        for kind: ShellPermissionKind,
        title: String? = nil,
        message: String? = nil
    ) -> ShellPermissionPromptCopy? {
        let configured = promptConfigProvider?(kind)?.rationale
        let resolvedMessage = message.nonEmpty(or: (configured?.message).orEmpty)
        guard !resolvedMessage.isEmpty else { return nil }
        return ShellPermissionPromptCopy(
            title: title.nonEmpty(or: (configured?.title).or("需要开启\(kind.displayName)权限")),
            message: resolvedMessage,
            confirmTitle: (configured?.confirmTitle).or("继续授权"),
            cancelTitle: (configured?.cancelTitle).or("暂不")
        )
    }

    @MainActor
    public static func resolvedDeniedCopy(
        for kind: ShellPermissionKind,
        message: String? = nil
    ) -> ShellPermissionPromptCopy {
        let configured = promptConfigProvider?(kind)?.deniedGuide
        let fallbackMessage = "「\(kind.displayName)」权限当前处于未开启状态，请前往系统设置中开启后重试。"
        return ShellPermissionPromptCopy(
            title: (configured?.title).or("未获得\(kind.displayName)权限"),
            message: message.nonEmpty(or: (configured?.message).or(fallbackMessage)),
            confirmTitle: (configured?.confirmTitle).or("前往设置"),
            cancelTitle: (configured?.cancelTitle).or("取消")
        )
    }

    private static var isRunningInsideAppBundle: Bool {
        Bundle.main.bundlePath.hasSuffix(".app")
    }

    // MARK: - 1. 单项状态查询

    public static func status(for kind: ShellPermissionKind) async -> ShellPermissionStatus {
        switch kind {
        case .notifications:
            guard isRunningInsideAppBundle else { return .unavailable }
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            return mapNotificationStatus(settings.authorizationStatus)

        case .camera:
            return mapAVStatus(AVCaptureDevice.authorizationStatus(for: .video))

        case .microphone:
            return mapAVStatus(AVCaptureDevice.authorizationStatus(for: .audio))

        case .photoLibrary:
            return mapPhotoStatus(PHPhotoLibrary.authorizationStatus(for: .readWrite))

        case .photoLibraryAddOnly:
            return mapPhotoStatus(PHPhotoLibrary.authorizationStatus(for: .addOnly))

        case .locationWhenInUse:
            return await MainActor.run {
                mapLocationStatus(CLLocationManager().authorizationStatus, requiresAlways: false)
            }

        case .locationAlways:
            return await MainActor.run {
                mapLocationStatus(CLLocationManager().authorizationStatus, requiresAlways: true)
            }

        case .contacts:
            return mapContactsStatus(CNContactStore.authorizationStatus(for: .contacts))

        case .calendar:
            return mapEventStatus(EKEventStore.authorizationStatus(for: .event), writeOnlyAccepted: false)

        case .calendarWriteOnly:
            return mapEventStatus(EKEventStore.authorizationStatus(for: .event), writeOnlyAccepted: true)

        case .reminders:
            return mapEventStatus(EKEventStore.authorizationStatus(for: .reminder), writeOnlyAccepted: false)

        case .speechRecognition:
            return mapSpeechStatus(SFSpeechRecognizer.authorizationStatus())

        case .mediaLibrary:
            return mapMediaLibraryStatus(MPMediaLibrary.authorizationStatus())

        case .motion:
            guard CMMotionActivityManager.isActivityAvailable() else { return .unavailable }
            return mapMotionStatus(CMMotionActivityManager.authorizationStatus())

        case .siri:
            guard isRunningInsideAppBundle, kind.hasInfoPlistUsageDescription() else { return .unavailable }
            return mapSiriStatus(INPreferences.siriAuthorizationStatus())

        case .focusStatus:
            guard isRunningInsideAppBundle, kind.hasInfoPlistUsageDescription() else { return .unavailable }
            return mapFocusStatus(INFocusStatusCenter.default.authorizationStatus)

        case .tracking:
            return mapTrackingStatus(ATTrackingManager.trackingAuthorizationStatus)

        case .bluetooth:
            return mapBluetoothStatus(CBManager.authorization)

        case .localNetwork:
            guard isRunningInsideAppBundle else { return .unavailable }
            return await MainActor.run { cachedLocalNetworkStatus }

        case .biometrics:
            return evaluateBiometricsAvailability()
        }
    }

    // MARK: - 2. 细分能力：定位精度 / 通知详情 / 相册部分授权选图

    /// 查询当前定位精度（精确位置 vs 模糊位置）
    @MainActor
    public static func locationAccuracyStatus() -> ShellLocationAccuracy {
        switch CLLocationManager().accuracyAuthorization {
        case .fullAccuracy: return .full
        case .reducedAccuracy: return .reduced
        @unknown default: return .unknown
        }
    }

    /// 当用户仅授予模糊定位时，临时申请一次精确定位（`purposeKey` 对应 Info.plist 中 `NSLocationTemporaryUsageDescriptionDictionary` 的键）
    @discardableResult
    @MainActor
    public static func requestTemporaryFullAccuracyLocation(purposeKey: String) async -> ShellLocationAccuracy {
        let manager = CLLocationManager()
        if manager.accuracyAuthorization == .fullAccuracy { return .full }
        try? await manager.requestTemporaryFullAccuracyAuthorization(withPurposeKey: purposeKey)
        return locationAccuracyStatus()
    }

    /// 查询通知的详细子开关状态（横幅/声音/角标/静默临时通知）
    public static func notificationDetails() async -> ShellNotificationDetails {
        guard isRunningInsideAppBundle else {
            return ShellNotificationDetails(status: .unavailable, isProvisional: false, alertEnabled: false, soundEnabled: false, badgeEnabled: false)
        }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        return ShellNotificationDetails(
            status: mapNotificationStatus(settings.authorizationStatus),
            isProvisional: settings.authorizationStatus == .provisional,
            alertEnabled: settings.alertSetting == .enabled,
            soundEnabled: settings.soundSetting == .enabled,
            badgeEnabled: settings.badgeSetting == .enabled
        )
    }

    /// 使用自定义 `UNAuthorizationOptions` 申请通知权限（如 `.provisional`、`.criticalAlert`）
    @discardableResult
    public static func requestNotifications(options: UNAuthorizationOptions) async -> ShellPermissionStatus {
        let granted = (try? await UNUserNotificationCenter.current().requestAuthorization(options: options)).orFalse
        if granted { return .authorized }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        return mapNotificationStatus(settings.authorizationStatus)
    }

    /// 当相册处于 `.limited` 部分授权时，拉起系统选图面板让用户增删可访问照片
    @MainActor
    public static func presentLimitedLibraryPicker(from viewController: UIViewController? = nil) {
        guard let host = viewController.orOptional(UIApplication.shellTopViewController) else { return }
        PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: host)
    }

    /// 主动触发并探测局域网访问权限（宿主需在 Info.plist 声明 `NSLocalNetworkUsageDescription` 与 `NSBonjourServices`）
    @discardableResult
    public static func requestLocalNetwork(
        bonjourType: String? = nil,
        timeoutSeconds: TimeInterval = 3.0
    ) async -> ShellPermissionStatus {
        guard isRunningInsideAppBundle else { return .unavailable }
        let serviceType = await MainActor.run { bonjourType.or(localNetworkBonjourServiceType) }
        let result = await ShellLocalNetworkPermissionProbe().probe(serviceType: serviceType, timeoutSeconds: timeoutSeconds)
        await MainActor.run { cachedLocalNetworkStatus = result }
        return result
    }

    // MARK: - 3. 单项权限申请（内置单飞防重入保护）

    @discardableResult
    public static func request(_ kind: ShellPermissionKind) async -> ShellPermissionStatus {
        let canProceed = await MainActor.run { () -> Bool in
            if inFlightKinds.contains(kind) { return false }
            inFlightKinds.insert(kind)
            return true
        }
        guard canProceed else {
            return await status(for: kind)
        }
        defer {
            Task { @MainActor in inFlightKinds.remove(kind) }
        }

        #if DEBUG
        if !kind.hasInfoPlistUsageDescription() {
            let key = kind.requiredInfoPlistKey.or("")
            Shell.log.warning("请求权限 [\(kind.displayName)] 前未在 Info.plist 检测到 \(key)", category: "Permission")
        }
        #endif

        switch kind {
        case .notifications:
            return await requestNotifications(options: [.alert, .badge, .sound])

        case .camera:
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            return granted ? .authorized : .denied

        case .microphone:
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            return granted ? .authorized : .denied

        case .photoLibrary:
            return mapPhotoStatus(await PHPhotoLibrary.requestAuthorization(for: .readWrite))

        case .photoLibraryAddOnly:
            return mapPhotoStatus(await PHPhotoLibrary.requestAuthorization(for: .addOnly))

        case .locationWhenInUse:
            let raw = await MainActor.run { ShellLocationPermissionBridge() }.request(always: false)
            return mapLocationStatus(raw, requiresAlways: false)

        case .locationAlways:
            let raw = await MainActor.run { ShellLocationPermissionBridge() }.request(always: true)
            return mapLocationStatus(raw, requiresAlways: true)

        case .contacts:
            let store = CNContactStore()
            let granted = (try? await store.requestAccess(for: .contacts)).orFalse
            return granted ? .authorized : mapContactsStatus(CNContactStore.authorizationStatus(for: .contacts))

        case .calendar:
            let store = EKEventStore()
            if #available(iOS 17.0, *) {
                let granted = (try? await store.requestFullAccessToEvents()).orFalse
                return granted ? .authorized : mapEventStatus(EKEventStore.authorizationStatus(for: .event), writeOnlyAccepted: false)
            } else {
                let granted = await withCheckedContinuation { cont in
                    store.requestAccess(to: .event) { ok, _ in cont.resume(returning: ok) }
                }
                return granted ? .authorized : mapEventStatus(EKEventStore.authorizationStatus(for: .event), writeOnlyAccepted: false)
            }

        case .calendarWriteOnly:
            let store = EKEventStore()
            if #available(iOS 17.0, *) {
                let granted = (try? await store.requestWriteOnlyAccessToEvents()).orFalse
                return granted ? .authorized : mapEventStatus(EKEventStore.authorizationStatus(for: .event), writeOnlyAccepted: true)
            } else {
                let granted = await withCheckedContinuation { cont in
                    store.requestAccess(to: .event) { ok, _ in cont.resume(returning: ok) }
                }
                return granted ? .authorized : mapEventStatus(EKEventStore.authorizationStatus(for: .event), writeOnlyAccepted: true)
            }

        case .reminders:
            let store = EKEventStore()
            if #available(iOS 17.0, *) {
                let granted = (try? await store.requestFullAccessToReminders()).orFalse
                return granted ? .authorized : mapEventStatus(EKEventStore.authorizationStatus(for: .reminder), writeOnlyAccepted: false)
            } else {
                let granted = await withCheckedContinuation { cont in
                    store.requestAccess(to: .reminder) { ok, _ in cont.resume(returning: ok) }
                }
                return granted ? .authorized : mapEventStatus(EKEventStore.authorizationStatus(for: .reminder), writeOnlyAccepted: false)
            }

        case .speechRecognition:
            let raw = await withCheckedContinuation { cont in
                SFSpeechRecognizer.requestAuthorization { auth in
                    cont.resume(returning: auth)
                }
            }
            return mapSpeechStatus(raw)

        case .mediaLibrary:
            let raw = await withCheckedContinuation { cont in
                MPMediaLibrary.requestAuthorization { auth in
                    cont.resume(returning: auth)
                }
            }
            return mapMediaLibraryStatus(raw)

        case .motion:
            guard CMMotionActivityManager.isActivityAvailable() else { return .unavailable }
            let manager = CMMotionActivityManager()
            let now = Date()
            return await withCheckedContinuation { cont in
                manager.queryActivityStarting(from: now.addingTimeInterval(-60), to: now, to: .main) { _, error in
                    if error != nil {
                        cont.resume(returning: mapMotionStatus(CMMotionActivityManager.authorizationStatus()))
                    } else {
                        cont.resume(returning: .authorized)
                    }
                }
            }

        case .siri:
            let raw = await withCheckedContinuation { cont in
                INPreferences.requestSiriAuthorization { auth in
                    cont.resume(returning: auth)
                }
            }
            return mapSiriStatus(raw)

        case .focusStatus:
            let raw = await withCheckedContinuation { cont in
                INFocusStatusCenter.default.requestAuthorization { auth in
                    cont.resume(returning: auth)
                }
            }
            return mapFocusStatus(raw)

        case .tracking:
            let raw = await ATTrackingManager.requestTrackingAuthorization()
            return mapTrackingStatus(raw)

        case .bluetooth:
            let raw = await MainActor.run { ShellBluetoothPermissionBridge() }.request()
            return mapBluetoothStatus(raw)

        case .localNetwork:
            return await requestLocalNetwork()

        case .biometrics:
            return await requestBiometrics()
        }
    }

    // MARK: - 4. 批量查询、批量申请与前台回跳状态监听

    public static func statuses(for kinds: [ShellPermissionKind]) async -> [ShellPermissionKind: ShellPermissionStatus] {
        var result: [ShellPermissionKind: ShellPermissionStatus] = [:]
        for kind in kinds {
            result[kind] = await status(for: kind)
        }
        return result
    }

    @discardableResult
    public static func requestAll(_ kinds: [ShellPermissionKind]) async -> [ShellPermissionKind: ShellPermissionStatus] {
        var result: [ShellPermissionKind: ShellPermissionStatus] = [:]
        for kind in kinds {
            result[kind] = await request(kind)
        }
        return result
    }

    /// 监听指定权限集合的状态变化（每次 App 从系统设置返回前台自动比对，仅在状态实际变化时触发回调）
    @MainActor
    public static func observeStatusChanges(
        for kinds: [ShellPermissionKind],
        onChange: @escaping @MainActor (_ kind: ShellPermissionKind, _ old: ShellPermissionStatus, _ new: ShellPermissionStatus) -> Void
    ) -> ShellPermissionObservation {
        let task = Task { @MainActor in
            var snapshot = await statuses(for: kinds)
            for await _ in NotificationCenter.default.notifications(named: UIApplication.didBecomeActiveNotification) {
                guard !Task.isCancelled else { break }
                let latest = await statuses(for: kinds)
                for kind in kinds {
                    if let newStatus = latest[kind], let oldStatus = snapshot[kind], newStatus != oldStatus {
                        onChange(kind, oldStatus, newStatus)
                    }
                }
                snapshot = latest
            }
        }
        return ShellPermissionObservation(task: task)
    }

    /// 跳转到系统设置并挂起等待用户返回 App 前台后自动复检最新权限状态
    @MainActor
    public static func openAppSettingsAndRecheck(for kind: ShellPermissionKind) async -> ShellPermissionStatus {
        openAppSettings()
        for await _ in NotificationCenter.default.notifications(named: UIApplication.didBecomeActiveNotification) {
            break
        }
        if kind == .localNetwork {
            return await requestLocalNetwork()
        }
        return await status(for: kind)
    }

    // MARK: - 5. 一站式权限保障

    @discardableResult
    @MainActor
    public static func ensure(
        _ kind: ShellPermissionKind,
        rationaleTitle: String? = nil,
        rationaleMessage: String? = nil,
        deniedMessage: String? = nil,
        autoPromptSettings: Bool = true,
        from hostController: UIViewController? = nil
    ) async -> ShellPermissionStatus {
        let current = await status(for: kind)
        if current.isGranted {
            return current
        }

        let hostVC = hostController.orOptional(UIApplication.shellTopViewController)

        if current.canRequestDirectly {
            if let copy = resolvedRationaleCopy(for: kind, title: rationaleTitle, message: rationaleMessage),
               let hostVC {
                let proceed = await presenter.presentRationale(for: kind, copy: copy, from: hostVC)
                guard proceed else { return .notDetermined }
            }
            let after = await request(kind)
            if after.needsSettingsRedirect && autoPromptSettings, let hostVC {
                let deniedCopy = resolvedDeniedCopy(for: kind, message: deniedMessage)
                if await presenter.presentDeniedGuide(for: kind, copy: deniedCopy, from: hostVC) {
                    openAppSettings()
                }
            }
            return after
        }

        if current.needsSettingsRedirect && autoPromptSettings, let hostVC {
            let deniedCopy = resolvedDeniedCopy(for: kind, message: deniedMessage)
            if await presenter.presentDeniedGuide(for: kind, copy: deniedCopy, from: hostVC) {
                openAppSettings()
            }
        }
        return current
    }

    @MainActor
    public static func openAppSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString),
              UIApplication.shared.canOpenURL(url) else { return }
        UIApplication.shared.open(url)
    }

    // MARK: - 私有状态映射

    private static func evaluateBiometricsAvailability() -> ShellPermissionStatus {
        let context = LAContext()
        var error: NSError?
        if context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) {
            return .authorized
        }
        if let laError = error as? LAError {
            switch laError.code {
            case .biometryNotEnrolled, .biometryNotAvailable, .passcodeNotSet:
                return .unavailable
            case .biometryLockout:
                return .restricted
            default:
                return .denied
            }
        }
        return .unavailable
    }

    private static func requestBiometrics() async -> ShellPermissionStatus {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else {
            return evaluateBiometricsAvailability()
        }
        do {
            let ok = try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: "验证身份以继续操作")
            return ok ? .authorized : .denied
        } catch {
            return .denied
        }
    }

    private static func mapNotificationStatus(_ status: UNAuthorizationStatus) -> ShellPermissionStatus {
        switch status {
        case .notDetermined: return .notDetermined
        case .authorized, .provisional, .ephemeral: return .authorized
        case .denied: return .denied
        @unknown default: return .denied
        }
    }

    private static func mapAVStatus(_ status: AVAuthorizationStatus) -> ShellPermissionStatus {
        switch status {
        case .notDetermined: return .notDetermined
        case .authorized: return .authorized
        case .denied: return .denied
        case .restricted: return .restricted
        @unknown default: return .denied
        }
    }

    private static func mapPhotoStatus(_ status: PHAuthorizationStatus) -> ShellPermissionStatus {
        switch status {
        case .notDetermined: return .notDetermined
        case .authorized: return .authorized
        case .limited: return .limited
        case .denied: return .denied
        case .restricted: return .restricted
        @unknown default: return .denied
        }
    }

    private static func mapLocationStatus(_ status: CLAuthorizationStatus, requiresAlways: Bool) -> ShellPermissionStatus {
        switch status {
        case .notDetermined: return .notDetermined
        case .authorizedAlways: return .authorized
        case .authorizedWhenInUse: return requiresAlways ? .limited : .authorized
        case .denied: return .denied
        case .restricted: return .restricted
        @unknown default: return .denied
        }
    }

    private static func mapContactsStatus(_ status: CNAuthorizationStatus) -> ShellPermissionStatus {
        switch status {
        case .notDetermined: return .notDetermined
        case .authorized: return .authorized
        case .limited: return .limited
        case .denied: return .denied
        case .restricted: return .restricted
        @unknown default: return .denied
        }
    }

    private static func mapEventStatus(_ status: EKAuthorizationStatus, writeOnlyAccepted: Bool) -> ShellPermissionStatus {
        switch status {
        case .notDetermined: return .notDetermined
        case .authorized, .fullAccess: return .authorized
        case .writeOnly: return writeOnlyAccepted ? .authorized : .limited
        case .denied: return .denied
        case .restricted: return .restricted
        @unknown default: return .denied
        }
    }

    private static func mapSpeechStatus(_ status: SFSpeechRecognizerAuthorizationStatus) -> ShellPermissionStatus {
        switch status {
        case .notDetermined: return .notDetermined
        case .authorized: return .authorized
        case .denied: return .denied
        case .restricted: return .restricted
        @unknown default: return .denied
        }
    }

    private static func mapMediaLibraryStatus(_ status: MPMediaLibraryAuthorizationStatus) -> ShellPermissionStatus {
        switch status {
        case .notDetermined: return .notDetermined
        case .authorized: return .authorized
        case .denied: return .denied
        case .restricted: return .restricted
        @unknown default: return .denied
        }
    }

    private static func mapMotionStatus(_ status: CMAuthorizationStatus) -> ShellPermissionStatus {
        switch status {
        case .notDetermined: return .notDetermined
        case .authorized: return .authorized
        case .denied: return .denied
        case .restricted: return .restricted
        @unknown default: return .denied
        }
    }

    private static func mapSiriStatus(_ status: INSiriAuthorizationStatus) -> ShellPermissionStatus {
        switch status {
        case .notDetermined: return .notDetermined
        case .authorized: return .authorized
        case .denied: return .denied
        case .restricted: return .restricted
        @unknown default: return .denied
        }
    }

    private static func mapFocusStatus(_ status: INFocusStatusAuthorizationStatus) -> ShellPermissionStatus {
        switch status {
        case .notDetermined: return .notDetermined
        case .authorized: return .authorized
        case .denied: return .denied
        case .restricted: return .restricted
        @unknown default: return .denied
        }
    }

    private static func mapTrackingStatus(_ status: ATTrackingManager.AuthorizationStatus) -> ShellPermissionStatus {
        switch status {
        case .notDetermined: return .notDetermined
        case .authorized: return .authorized
        case .denied: return .denied
        case .restricted: return .restricted
        @unknown default: return .denied
        }
    }

    private static func mapBluetoothStatus(_ status: CBManagerAuthorization) -> ShellPermissionStatus {
        switch status {
        case .notDetermined: return .notDetermined
        case .allowedAlways: return .authorized
        case .denied: return .denied
        case .restricted: return .restricted
        @unknown default: return .denied
        }
    }
}
