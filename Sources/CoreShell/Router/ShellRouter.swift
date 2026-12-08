import UIKit

public protocol ShellRoute: Sendable {
    static var pathPattern: String { get }
    var path: String { get }
    var queryParameters: [String: String] { get }
}

public extension ShellRoute {
    var path: String { Self.pathPattern }
    var queryParameters: [String: String] { [:] }
}

public protocol ShellRoutable: UIViewController {
    static var routePath: String { get }
    @MainActor static func makeFromRoute(_ request: ShellRouteRequest) -> UIViewController?
}

public extension ShellRoutable {
    @MainActor static func makeFromRoute(_ request: ShellRouteRequest) -> UIViewController? {
        nil
    }
}

public enum ShellRoutePresentationStyle: Sendable, Equatable {
    case push
    case present
    case sheet
    case replace
    case popToRoot
}

public struct ShellRouteRequest: Sendable, Equatable {
    public let path: String
    public let pathParameters: [String: String]
    public let queryParameters: [String: String]
    public let style: ShellRoutePresentationStyle

    public init(
        path: String,
        pathParameters: [String: String] = [:],
        queryParameters: [String: String] = [:],
        style: ShellRoutePresentationStyle = .push
    ) {
        self.path = path
        self.pathParameters = pathParameters
        self.queryParameters = queryParameters
        self.style = style
    }
}

public enum ShellRouteDecision: Sendable {
    case proceed(ShellRouteRequest)
    case redirect(ShellRouteRequest, resumeOriginalOnSuccess: Bool)
    case reject(reason: String)
}

public protocol ShellRouteInterceptor: Sendable {
    var priority: Int { get }
    @MainActor func intercept(_ request: ShellRouteRequest) -> ShellRouteDecision
}

public protocol ShellRouterProtocol: Sendable {
    @MainActor func register(
        pattern: String,
        builder: @escaping @MainActor (ShellRouteRequest) -> UIViewController?
    )
    @MainActor func addInterceptor(_ interceptor: any ShellRouteInterceptor)
    @MainActor func setFallbackHandler(_ handler: @escaping @MainActor (ShellRouteRequest) -> Void)
    @MainActor @discardableResult func open(_ route: any ShellRoute, style: ShellRoutePresentationStyle) -> Bool
    @MainActor @discardableResult func open(path: String, params: [String: String], style: ShellRoutePresentationStyle) -> Bool
    @MainActor @discardableResult func open(url: URL, style: ShellRoutePresentationStyle) -> Bool
    @MainActor @discardableResult func open(url: URL, style: ShellRoutePresentationStyle, in window: UIWindow) -> Bool
    @MainActor func resumePendingRouteIfNeeded(in window: UIWindow)
    @MainActor func resumePendingRouteIfNeeded()
}

public extension ShellRouterProtocol {
    @MainActor @discardableResult
    func open(url: URL, style: ShellRoutePresentationStyle, in window: UIWindow) -> Bool {
        open(url: url, style: style)
    }

    @MainActor func resumePendingRouteIfNeeded(in window: UIWindow) {
        resumePendingRouteIfNeeded()
    }

    @MainActor @discardableResult
    func open(_ route: any ShellRoute, style: ShellRoutePresentationStyle = .push) -> Bool {
        open(path: route.path, params: route.queryParameters, style: style)
    }

    @MainActor @discardableResult
    func open(path: String, params: [String: String] = [:], style: ShellRoutePresentationStyle = .push) -> Bool {
        open(path: path, params: params, style: style)
    }
}

/// 支持强类型 + URI 占位符匹配（如 /user/:id）与拦截器链的路由器
public final class DefaultShellRouter: ShellRouterProtocol, @unchecked Sendable {
    private struct Entry {
        let patternSegments: [String]
        let builder: @MainActor (ShellRouteRequest) -> UIViewController?
    }

    private var entries: [Entry] = []
    private var interceptors: [any ShellRouteInterceptor] = []
    private var fallbackHandler: (@MainActor (ShellRouteRequest) -> Void)?
    private var pendingResumeRequest: ShellRouteRequest?
    private final class Pending {
        let request: ShellRouteRequest
        init(_ request: ShellRouteRequest) { self.request = request }
    }
    private let windowRequests = NSMapTable<UIWindow, Pending>.weakToStrongObjects()
    private weak var lastPendingWindow: UIWindow?
    private let presenter: (@MainActor (UIViewController, ShellRoutePresentationStyle) -> Void)?

    public init(
        presenter: (@MainActor (UIViewController, ShellRoutePresentationStyle) -> Void)? = nil
    ) {
        self.presenter = presenter
    }

    @MainActor
    public func register(
        pattern: String,
        builder: @escaping @MainActor (ShellRouteRequest) -> UIViewController?
    ) {
        let segments = Self.normalizeSegments(pattern)
        if entries.contains(where: { $0.patternSegments == segments }) {
            Shell.log.warning("Duplicate route pattern registered: '\(pattern)'", category: "Router")
        }
        entries.append(Entry(patternSegments: segments, builder: builder))
    }

    @MainActor
    public func addInterceptor(_ interceptor: any ShellRouteInterceptor) {
        interceptors.append(interceptor)
        interceptors.sort { $0.priority > $1.priority }
    }

    @MainActor
    public func setFallbackHandler(_ handler: @escaping @MainActor (ShellRouteRequest) -> Void) {
        fallbackHandler = handler
    }

    @MainActor @discardableResult
    public func open(_ route: any ShellRoute, style: ShellRoutePresentationStyle = .push) -> Bool {
        open(path: route.path, params: route.queryParameters, style: style)
    }

    @MainActor @discardableResult
    public func open(url: URL, style: ShellRoutePresentationStyle = .push) -> Bool {
        openURL(url, style: style, window: nil)
    }

    @MainActor @discardableResult
    public func open(url: URL, style: ShellRoutePresentationStyle, in window: UIWindow) -> Bool {
        openURL(url, style: style, window: window)
    }

    @MainActor
    private func openURL(_ url: URL, style: ShellRoutePresentationStyle, window: UIWindow?) -> Bool {
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        var params: [String: String] = [:]
        for item in (components?.queryItems).orEmpty {
            params[item.name] = item.value.orEmpty
        }
        let path: String
        if let host = components?.host, !host.isEmpty, url.scheme != "http", url.scheme != "https" {
            path = "/\(host)\((components?.path).orEmpty)"
        } else {
            path = (components?.path).or("/")
        }
        return openThroughPipeline(.init(path: path, queryParameters: params, style: style), redirectDepth: 0, visitedPaths: [], window: window)
    }

    /// 最大重定向跳转深度（防止拦截器链死循环）
    public static let maxRedirectDepth = 5

    @MainActor @discardableResult
    public func open(
        path: String,
        params: [String: String] = [:],
        style: ShellRoutePresentationStyle = .push
    ) -> Bool {
        let request = ShellRouteRequest(path: path, queryParameters: params, style: style)
        return openThroughPipeline(request, redirectDepth: 0, visitedPaths: [])
    }

    /// 登录等阻断流程结束后恢复原始路由（重新经过完整拦截器管线，确保角色/租户/会话等后续校验依然生效）
    @MainActor
    public func resumePendingRouteIfNeeded() {
        if let window = lastPendingWindow {
            resumePendingRouteIfNeeded(in: window)
            return
        }
        guard let pending = pendingResumeRequest else { return }
        pendingResumeRequest = nil
        _ = openThroughPipeline(pending, redirectDepth: 0, visitedPaths: [])
    }

    @MainActor
    public func resumePendingRouteIfNeeded(in window: UIWindow) {
        guard let pending = windowRequests.object(forKey: window) else { return }
        windowRequests.removeObject(forKey: window)
        if lastPendingWindow === window { lastPendingWindow = nil }
        _ = openThroughPipeline(pending.request, redirectDepth: 0, visitedPaths: [], window: window)
    }

    @MainActor
    private func openThroughPipeline(
        _ initialRequest: ShellRouteRequest,
        redirectDepth: Int,
        visitedPaths: Set<String>,
        window: UIWindow? = nil
    ) -> Bool {
        guard redirectDepth <= Self.maxRedirectDepth else {
            Shell.log.error("Router exceeded maxRedirectDepth (\(Self.maxRedirectDepth)) at '\(initialRequest.path)'", category: "Router")
            return false
        }

        let normalizedKey = Self.normalizeSegments(initialRequest.path).joined(separator: "/")
        if visitedPaths.contains(normalizedKey) {
            Shell.log.error("Router detected redirect cycle at '\(initialRequest.path)'", category: "Router")
            return false
        }

        var nextVisited = visitedPaths
        nextVisited.insert(normalizedKey)
        var currentRequest = initialRequest

        for interceptor in interceptors {
            switch interceptor.intercept(currentRequest) {
            case .proceed(let updated):
                currentRequest = updated
            case .redirect(let redirectRequest, let resumeOriginal):
                let previousLastWindow = lastPendingWindow
                let previousGlobalPending = pendingResumeRequest
                let previousWindowPending = window.flatMap { windowRequests.object(forKey: $0) }

                if resumeOriginal {
                    lastPendingWindow = window
                    if let window {
                        windowRequests.setObject(Pending(currentRequest), forKey: window)
                    } else {
                        pendingResumeRequest = currentRequest
                    }
                }

                let succeeded = openThroughPipeline(
                    redirectRequest,
                    redirectDepth: redirectDepth + 1,
                    visitedPaths: nextVisited,
                    window: window
                )

                if !succeeded, resumeOriginal {
                    lastPendingWindow = previousLastWindow
                    pendingResumeRequest = previousGlobalPending
                    if let window {
                        if let previousWindowPending {
                            windowRequests.setObject(previousWindowPending, forKey: window)
                        } else {
                            windowRequests.removeObject(forKey: window)
                        }
                    }
                }
                return succeeded
            case .reject:
                return false
            }
        }

        return dispatch(currentRequest, window: window)
    }

    @MainActor
    private func dispatch(_ request: ShellRouteRequest, window: UIWindow?) -> Bool {
        let targetSegments = Self.normalizeSegments(request.path)
        for entry in entries {
            if let pathParams = Self.match(pattern: entry.patternSegments, target: targetSegments) {
                let enriched = ShellRouteRequest(
                    path: request.path,
                    pathParameters: pathParams,
                    queryParameters: request.queryParameters,
                    style: request.style
                )
                if let vc = entry.builder(enriched) {
                    if let presenter {
                        presenter(vc, enriched.style)
                    } else {
                        guard let top = UIApplication.shellTopViewController(in: window ?? UIApplication.shellKeyWindow) else { return false }
                        Self.defaultPresent(vc, style: enriched.style, from: top)
                    }
                    return true
                }
            }
        }
        fallbackHandler?(request)
        return false
    }

    private static func normalizeSegments(_ path: String) -> [String] {
        path.split(separator: "/").map(String.init)
    }

    private static func match(pattern: [String], target: [String]) -> [String: String]? {
        guard pattern.count == target.count else { return nil }
        var params: [String: String] = [:]
        for (p, t) in zip(pattern, target) {
            if p.hasPrefix(":") {
                params[String(p.dropFirst())] = t
            } else if p != t {
                return nil
            }
        }
        return params
    }

    @MainActor
    private static func defaultPresent(_ vc: UIViewController, style: ShellRoutePresentationStyle, from top: UIViewController) {
        switch style {
        case .push:
            if let nav = top.navigationController {
                nav.pushViewController(vc, animated: true)
            } else {
                top.present(ShellNavigationController(rootViewController: vc), animated: true)
            }
        case .present:
            top.present(vc, animated: true)
        case .sheet:
            if let sheet = vc.sheetPresentationController {
                sheet.detents = [.medium(), .large()]
                sheet.prefersGrabberVisible = true
            }
            top.present(vc, animated: true)
        case .replace:
            if let nav = top.navigationController {
                var stack = nav.viewControllers
                if !stack.isEmpty { stack.removeLast() }
                stack.append(vc)
                nav.setViewControllers(stack, animated: true)
            } else {
                top.present(vc, animated: true)
            }
        case .popToRoot:
            top.navigationController?.popToRootViewController(animated: true)
        }
    }
}
