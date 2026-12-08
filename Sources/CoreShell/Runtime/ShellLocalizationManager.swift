import Foundation
import UIKit

/// 支持的运行时语言配置（支持跟随系统、预设语种与任意自定义 BCP-47 语种代码）
public enum ShellLanguage: Equatable, Hashable, Codable, Sendable {
    case system
    case zhHans
    case en
    case ja
    case ar
    case custom(String)

    public var code: String? {
        switch self {
        case .system: return nil
        case .zhHans: return "zh-Hans"
        case .en: return "en"
        case .ja: return "ja"
        case .ar: return "ar"
        case let .custom(raw): return raw
        }
    }

    public var isRightToLeft: Bool {
        guard let code else {
            return Locale.characterDirection(forLanguage: Locale.preferredLanguages.first ?? "en") == .rightToLeft
        }
        return Locale.characterDirection(forLanguage: code) == .rightToLeft
    }
}

/// 运行时语言切换事件（业务侧可订阅重建根视图栈或刷新界面）
public struct ShellLanguageDidChangeEvent: ShellEvent {
    public let previousLanguage: ShellLanguage
    public let currentLanguage: ShellLanguage
    public let isRightToLeft: Bool

    public init(previousLanguage: ShellLanguage, currentLanguage: ShellLanguage, isRightToLeft: Bool) {
        self.previousLanguage = previousLanguage
        self.currentLanguage = currentLanguage
        self.isRightToLeft = isRightToLeft
    }
}

/// 企业级国际化与运行时语言热切换管理器
/// 优先级：远程/动态注册文案包 > 指定语言 Bundle / Localizable.xcstrings > 内置回退文案
public final class ShellLocalizationManager: @unchecked Sendable {
    public static let shared = ShellLocalizationManager()
    public static let storageKey = "coreshell.l10n.selected_language"

    private let lock = NSLock()
    private let storage: any ShellKVStorage
    private let eventBus: ShellEventBus
    private var selectedLanguage: ShellLanguage
    /// [languageCode: [key: localizedString]]
    private var dynamicPacks: [String: [String: String]] = [:]

    public init(
        storage: any ShellKVStorage = Shell.kvStorage,
        eventBus: ShellEventBus = Shell.events
    ) {
        self.storage = storage
        self.eventBus = eventBus
        self.selectedLanguage = storage.get(ShellLanguage.self, forKey: Self.storageKey) ?? .system
    }

    public var currentLanguage: ShellLanguage {
        lock.withLock { selectedLanguage }
    }

    public var isRightToLeft: Bool {
        currentLanguage.isRightToLeft
    }

    /// 运行时热切换语言（自动更新 RTL 语义方向并广播 ShellLanguageDidChangeEvent）
    @MainActor
    public func setLanguage(_ language: ShellLanguage) {
        let previous = lock.withLock { selectedLanguage }
        guard previous != language else { return }

        lock.withLock { selectedLanguage = language }
        storage.set(language, forKey: Self.storageKey)

        let rtl = language.isRightToLeft
        UIView.appearance().semanticContentAttribute = rtl ? .forceRightToLeft : .forceLeftToRight
        let bus = eventBus
        Task {
            await bus.publish(ShellLanguageDidChangeEvent(
                previousLanguage: previous,
                currentLanguage: language,
                isRightToLeft: rtl
            ))
        }
    }

    /// 注入远程或业务动态多语言文案包（支持免发版热更新文案）
    public func registerStringPack(_ pack: [String: String], for language: ShellLanguage) {
        let key = language.code ?? "default"
        lock.withLock {
            var existing = dynamicPacks[key] ?? [:]
            for (k, v) in pack {
                existing[k] = v
            }
            dynamicPacks[key] = existing
        }
    }

    /// 读取本地化字符串（支持格式化参数）
    public func localized(
        _ key: String,
        defaultValue: String? = nil,
        bundle: Bundle = .coreShell,
        arguments: [CVarArg] = []
    ) -> String {
        let lang = currentLanguage
        let langCode = lang.code ?? Locale.preferredLanguages.first ?? "zh-Hans"

        let template: String = lock.withLock {
            if let hit = dynamicPacks[langCode]?[key] {
                return hit
            }
            if let shortCode = langCode.split(separator: "-").first.map(String.init),
               let hit = dynamicPacks[shortCode]?[key] {
                return hit
            }
            if let code = lang.code,
               let lprojPath = bundle.path(forResource: code, ofType: "lproj"),
               let langBundle = Bundle(path: lprojPath) {
                let candidate = langBundle.localizedString(forKey: key, value: nil, table: nil)
                if candidate != key {
                    return candidate
                }
            }
            let bundleValue = bundle.localizedString(forKey: key, value: defaultValue ?? key, table: nil)
            if bundleValue != key {
                return bundleValue
            }
            return defaultValue ?? ShellL10n.string(forKey: key)
        }

        guard !arguments.isEmpty else { return template }
        return String(format: template, locale: Locale(identifier: langCode), arguments: arguments)
    }
}
