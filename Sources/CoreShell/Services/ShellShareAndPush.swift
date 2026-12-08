import Foundation

// MARK: - Share Capability

public enum ShellShareChannel: Hashable, Sendable {
    case wechatSession
    case wechatTimeline
    case system
    case custom(String)
}

public struct ShellShareContent: Equatable, Sendable {
    public let title: String
    public let description: String?
    public let webpageURL: URL?
    public let thumbnailData: Data?

    public init(
        title: String,
        description: String? = nil,
        webpageURL: URL? = nil,
        thumbnailData: Data? = nil
    ) {
        self.title = title
        self.description = description
        self.webpageURL = webpageURL
        self.thumbnailData = thumbnailData
    }
}

@MainActor
public protocol ShellShareProvider: ShellServicePlugin {
    var supportedChannels: Set<ShellShareChannel> { get }
    func share(_ content: ShellShareContent, to channel: ShellShareChannel) async -> Bool
}

@MainActor
public enum ShellShare {
    public static func register(_ provider: any ShellShareProvider, in services: ShellServices = .shared) {
        services.shareProviders.removeAll { $0.identifier == provider.identifier }
        services.shareProviders.append(provider)
        services.register(plugin: provider)
    }

    public static func canShare(to channel: ShellShareChannel, in services: ShellServices = .shared) -> Bool {
        services.shareProviders.contains { $0.supportedChannels.contains(channel) }
    }

    @discardableResult
    public static func share(
        _ content: ShellShareContent,
        to channel: ShellShareChannel,
        in services: ShellServices = .shared
    ) async -> Bool {
        guard services.isPrivacyAgreed else { return false }
        guard let provider = services.shareProviders.first(where: {
            $0.supportedChannels.contains(channel) && services.isPluginActivated($0)
        }) else {
            return false
        }
        return await provider.share(content, to: channel)
    }
}

// MARK: - Push Capability

@MainActor
public protocol ShellPushProvider: ShellServicePlugin {
    func bindAlias(_ alias: String)
    func unbindAlias()
    func setTags(_ tags: Set<String>)
}

@MainActor
public enum ShellPush {
    public static func register(_ provider: any ShellPushProvider, in services: ShellServices = .shared) {
        services.pushProviders.removeAll { $0.identifier == provider.identifier }
        services.pushProviders.append(provider)
        services.register(plugin: provider)
    }

    public static func bindAlias(_ alias: String, in services: ShellServices = .shared) {
        guard services.isPrivacyAgreed else { return }
        for provider in services.pushProviders where services.isPluginActivated(provider) {
            provider.bindAlias(alias)
        }
    }

    public static func unbindAlias(in services: ShellServices = .shared) {
        guard services.isPrivacyAgreed else { return }
        for provider in services.pushProviders where services.isPluginActivated(provider) {
            provider.unbindAlias()
        }
    }

    public static func setTags(_ tags: Set<String>, in services: ShellServices = .shared) {
        guard services.isPrivacyAgreed else { return }
        for provider in services.pushProviders where services.isPluginActivated(provider) {
            provider.setTags(tags)
        }
    }
}
