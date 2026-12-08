import CoreShell
import UIKit
import UserNotifications

/// 负责在前台展示本地/远程通知横幅与提示音，并响应通知点击事件
/// iOS 默认在前台静默拦截通知，必须注册 UNUserNotificationCenterDelegate 并在 willPresent 返回展示选项
public final class ShowcaseNotificationCenterDelegate: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    public static let shared = ShowcaseNotificationCenterDelegate()

    private override init() {
        super.init()
    }

    /// 安装为系统通知中心代理（仅在 .app 宿主环境且尚未设置代理时生效）
    public func installIfNeeded() {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let center = UNUserNotificationCenter.current()
        if center.delegate == nil {
            center.delegate = self
        }
    }

    /// 根据通知内容计算前台展示选项（便于单元测试直接验证）
    public func presentationOptions(for content: UNNotificationContent) -> UNNotificationPresentationOptions {
        var options: UNNotificationPresentationOptions = [.banner, .list, .badge]
        if content.sound != nil {
            options.insert(.sound)
        }
        return options
    }

    public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler(presentationOptions(for: notification.request.content))
    }

    public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let title = response.notification.request.content.title
        Task { @MainActor in
            Shell.hud.toast("已点击通知：\(title)", style: .info)
        }
        completionHandler()
    }
}

/// 应用内通知偏好设置模型（通过 ShellKVStorage 本地持久化）
public struct ShowcaseNotificationPreferences: Codable, Equatable, Sendable {
    public var receiveNewMessage: Bool
    public var soundEnabled: Bool
    public var vibrationEnabled: Bool
    public var quietHoursEnabled: Bool
    public var promotionEnabled: Bool

    public static let defaultValue = ShowcaseNotificationPreferences()

    public init(
        receiveNewMessage: Bool = true,
        soundEnabled: Bool = true,
        vibrationEnabled: Bool = true,
        quietHoursEnabled: Bool = false,
        promotionEnabled: Bool = true
    ) {
        self.receiveNewMessage = receiveNewMessage
        self.soundEnabled = soundEnabled
        self.vibrationEnabled = vibrationEnabled
        self.quietHoursEnabled = quietHoursEnabled
        self.promotionEnabled = promotionEnabled
    }
}

/// 通知设置页：
/// 1) 实时展示 iOS 系统通知授权状态及细粒度能力（横幅/提示音/角标），支持一键申请权限或跳转系统设置，并在返回前台时自动刷新
/// 2) 管理应用内通知偏好开关并持久化至 ShellKVStorage
/// 3) 支持发送本地测试通知（含前台弹窗代理）与一键恢复默认设置
@MainActor
public final class ShowcaseNotificationSettingsViewController: UIViewController {
    public static let preferencesStorageKey = "showcase.notification.preferences"

    public let staticTable = ShellStaticTableView(style: .insetGrouped)
    public private(set) var preferences: ShowcaseNotificationPreferences
    public private(set) var notificationDetails: ShellNotificationDetails?

    private let kvStorage: any ShellKVStorage
    private var permissionObservation: ShellPermissionObservation?

    public init(kvStorage: any ShellKVStorage = Shell.kvStorage) {
        self.kvStorage = kvStorage
        self.preferences = kvStorage.get(
            ShowcaseNotificationPreferences.self,
            forKey: Self.preferencesStorageKey
        ) ?? .defaultValue
        super.init(nibName: nil, bundle: nil)
        self.title = "通知设置"
        self.hidesBottomBarWhenPushed = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ShellColor.bgCanvas.uiColor
        ShowcaseNotificationCenterDelegate.shared.installIfNeeded()

        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "系统设置",
            style: .plain,
            target: self,
            action: #selector(didTapOpenSystemSettings)
        )

        view.addSubview(staticTable)
        staticTable.shell.pinEdges(to: view)

        renderTable()

        permissionObservation = ShellPermission.observeStatusChanges(for: [.notifications]) { [weak self] _, _, _ in
            self?.refreshSystemNotificationStatus()
        }
    }

    public override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshSystemNotificationStatus()
    }

    public func refreshSystemNotificationStatus() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.notificationDetails = await ShellPermission.notificationDetails()
            self.renderTable()
        }
    }

    public func updatePreferences(_ mutate: (inout ShowcaseNotificationPreferences) -> Void) {
        mutate(&preferences)
        kvStorage.set(preferences, forKey: Self.preferencesStorageKey)
        renderTable()
    }

    public func resetPreferences() {
        preferences = .defaultValue
        kvStorage.set(preferences, forKey: Self.preferencesStorageKey)
        renderTable()
        Shell.hud.toast("已恢复默认通知设置", style: .success)
    }

    @objc private func didTapOpenSystemSettings() {
        ShellPermission.openAppSettings()
    }

    private func handleSystemPermissionTap() {
        let status = notificationDetails?.status ?? .notDetermined
        if status == .unavailable {
            Shell.hud.toast("当前环境不支持系统通知权限", style: .warning)
            return
        }
        if status.canRequestDirectly {
            Task { @MainActor [weak self] in
                guard let self else { return }
                let result = await ShellPermission.ensure(
                    .notifications,
                    rationaleTitle: "开启消息通知",
                    rationaleMessage: "用于接收新消息提醒、权益到期提醒与互动回复通知。",
                    deniedMessage: "系统通知权限已关闭，请前往系统设置开启以接收重要提醒。",
                    from: self
                )
                self.notificationDetails = await ShellPermission.notificationDetails()
                self.renderTable()
                if result.isGranted {
                    Shell.hud.toast("系统通知权限已开启", style: .success)
                }
            }
            return
        }
        ShellPermission.openAppSettings()
    }

    private func sendLocalTestNotification() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            ShowcaseNotificationCenterDelegate.shared.installIfNeeded()

            let status = await ShellPermission.ensure(
                .notifications,
                rationaleTitle: "开启消息通知",
                rationaleMessage: "需要系统通知权限以发送本地测试通知。",
                deniedMessage: "请先在系统设置中开启通知权限，再发送测试通知。",
                from: self
            )
            let details = await ShellPermission.notificationDetails()
            self.notificationDetails = details
            self.renderTable()

            guard status.isGranted else {
                Shell.hud.toast("未获得通知权限，无法发送测试通知", style: .warning)
                return
            }

            let content = UNMutableNotificationContent()
            content.title = "CoreShell 通知测试"
            content.body = self.preferences.quietHoursEnabled
                ? "当前已开启夜间免打扰，测试通知通道工作正常。"
                : "本地测试通知发送成功，消息提醒已生效。"
            if self.preferences.soundEnabled {
                content.sound = .default
            }

            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)
            let request = UNNotificationRequest(
                identifier: "coreshell.showcase.test.\(UUID().uuidString)",
                content: content,
                trigger: trigger
            )

            do {
                try await UNUserNotificationCenter.current().add(request)
                if !details.alertEnabled {
                    Shell.hud.toast("已发送测试通知，但系统「横幅提醒」未开启，请前往系统设置开启", style: .warning)
                } else {
                    Shell.hud.toast("已预约测试通知（1 秒后弹出）", style: .success)
                }
            } catch {
                Shell.hud.toast("测试通知发送失败：\(error.localizedDescription)", style: .error)
            }
        }
    }

    private func renderTable() {
        let statusText = formattedStatusText(for: notificationDetails)
        let capabilityText: (Bool?) -> String = { enabled in
            guard let enabled else { return "查询中" }
            return enabled ? "已开启" : "未开启"
        }

        let systemSection = ShellTableSection(
            headerTitle: "系统通知权限",
            footerTitle: "系统级通知总开关、横幅与角标由 iOS 系统管理；从系统设置返回前台后会自动刷新状态。",
            rows: [
                ShellTableRow(
                    id: "system.permission",
                    title: "允许系统通知",
                    systemImage: "bell.badge.fill",
                    accessory: .value(statusText, showDisclosure: true)
                ) { [weak self] in
                    self?.handleSystemPermissionTap()
                },
                ShellTableRow(
                    id: "system.alert",
                    title: "横幅提醒",
                    systemImage: "rectangle.topthird.inset.filled",
                    accessory: .value(capabilityText(notificationDetails?.alertEnabled), showDisclosure: false)
                ),
                ShellTableRow(
                    id: "system.sound",
                    title: "系统提示音",
                    systemImage: "speaker.wave.2.fill",
                    accessory: .value(capabilityText(notificationDetails?.soundEnabled), showDisclosure: false)
                ),
                ShellTableRow(
                    id: "system.badge",
                    title: "桌面角标",
                    systemImage: "app.badge.fill",
                    accessory: .value(capabilityText(notificationDetails?.badgeEnabled), showDisclosure: false)
                )
            ]
        )

        let preferenceSection = ShellTableSection(
            headerTitle: "应用内通知偏好",
            footerTitle: "偏好设置自动保存至本地 ShellKVStorage。",
            rows: [
                ShellTableRow(
                    id: "pref.new_message",
                    title: "接收新消息提醒",
                    subtitle: "关闭后将静默接收应用内消息提醒",
                    systemImage: "message.badge.fill",
                    accessory: .toggle(isOn: preferences.receiveNewMessage) { [weak self] isOn in
                        self?.updatePreferences { $0.receiveNewMessage = isOn }
                        Shell.hud.toast(isOn ? "已开启新消息提醒" : "已关闭新消息提醒", style: .info)
                    }
                ),
                ShellTableRow(
                    id: "pref.sound",
                    title: "消息提示音",
                    subtitle: "收到新消息时播放提示音",
                    systemImage: "music.note",
                    accessory: .toggle(isOn: preferences.soundEnabled) { [weak self] isOn in
                        self?.updatePreferences { $0.soundEnabled = isOn }
                    }
                ),
                ShellTableRow(
                    id: "pref.vibration",
                    title: "震动反馈",
                    subtitle: "收到新消息时触发轻微震动",
                    systemImage: "iphone.radiowaves.left.and.right",
                    accessory: .toggle(isOn: preferences.vibrationEnabled) { [weak self] isOn in
                        self?.updatePreferences { $0.vibrationEnabled = isOn }
                    }
                ),
                ShellTableRow(
                    id: "pref.quiet_hours",
                    title: "夜间免打扰",
                    subtitle: "23:00 - 08:00 期间暂停非紧急提醒",
                    systemImage: "moon.zzz.fill",
                    accessory: .toggle(isOn: preferences.quietHoursEnabled) { [weak self] isOn in
                        self?.updatePreferences { $0.quietHoursEnabled = isOn }
                    }
                ),
                ShellTableRow(
                    id: "pref.promotion",
                    title: "权益与活动提醒",
                    subtitle: "会员到期、福利活动与版本更新通知",
                    systemImage: "crown.fill",
                    accessory: .toggle(isOn: preferences.promotionEnabled) { [weak self] isOn in
                        self?.updatePreferences { $0.promotionEnabled = isOn }
                    }
                )
            ]
        )

        let actionSection = ShellTableSection(
            headerTitle: "验证与管理",
            rows: [
                ShellTableRow(
                    id: "action.test_notification",
                    title: "发送本地测试通知",
                    subtitle: "1 秒后触发一条本地通知以验证通知通道",
                    systemImage: "paperplane.fill",
                    accessory: .disclosure
                ) { [weak self] in
                    self?.sendLocalTestNotification()
                },
                ShellTableRow(
                    id: "action.reset",
                    title: "恢复默认设置",
                    systemImage: "arrow.counterclockwise",
                    isDestructive: true,
                    accessory: .none
                ) { [weak self] in
                    self?.resetPreferences()
                }
            ]
        )

        staticTable.render(sections: [systemSection, preferenceSection, actionSection])
    }

    private func formattedStatusText(for details: ShellNotificationDetails?) -> String {
        guard let details else { return "查询中" }
        if details.isProvisional {
            return "静默临时通知"
        }
        return details.status.displayName
    }
}
