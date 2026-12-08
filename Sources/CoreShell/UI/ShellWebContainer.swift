import UIKit
import WebKit

public enum ShellWebCacheMode: Sendable {
    case `default`
    case reloadIgnoringCache
    case returnCacheDataElseLoad

    internal var urlCachePolicy: NSURLRequest.CachePolicy {
        switch self {
        case .default: return .useProtocolCachePolicy
        case .reloadIgnoringCache: return .reloadIgnoringLocalCacheData
        case .returnCacheDataElseLoad: return .returnCacheDataElseLoad
        }
    }
}

public struct ShellWebConfig: Sendable {
    public var allowsBackForwardNavigationGestures: Bool
    public var allowsInlineMediaPlayback: Bool
    public var enablesPullToRefresh: Bool
    public var cacheMode: ShellWebCacheMode
    public var allowedHosts: Set<String>?
    public var customUserAgentSuffix: String?
    public var enablesInspectorInDebug: Bool
    public var bridgePermissionPolicy: ShellJSBridgePermissionPolicy?

    public init(
        allowsBackForwardNavigationGestures: Bool = true,
        allowsInlineMediaPlayback: Bool = true,
        enablesPullToRefresh: Bool = false,
        cacheMode: ShellWebCacheMode = .default,
        allowedHosts: Set<String>? = nil,
        customUserAgentSuffix: String? = nil,
        enablesInspectorInDebug: Bool = true,
        bridgePermissionPolicy: ShellJSBridgePermissionPolicy? = nil
    ) {
        self.allowsBackForwardNavigationGestures = allowsBackForwardNavigationGestures
        self.allowsInlineMediaPlayback = allowsInlineMediaPlayback
        self.enablesPullToRefresh = enablesPullToRefresh
        self.cacheMode = cacheMode
        self.allowedHosts = allowedHosts.map { Set($0.map { $0.lowercased() }) }
        self.customUserAgentSuffix = customUserAgentSuffix
        self.enablesInspectorInDebug = enablesInspectorInDebug
        self.bridgePermissionPolicy = bridgePermissionPolicy
    }
}

public enum ShellWebLoadState: Equatable, Sendable {
    case idle
    case loading
    case finished
    case failed(message: String)
}

public typealias ShellJSBridgeHandler = @MainActor (_ params: [String: Any], _ reply: @escaping @MainActor (Result<Any, Error>) -> Void) -> Void

private final class WeakWebContainerScriptProxy: NSObject, WKScriptMessageHandler {
    private weak var target: ShellWebContainer?

    init(target: ShellWebContainer) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        Task { @MainActor [weak target] in
            target?.handleScriptMessage(message)
        }
    }
}

/// 企业级 Web 容器：内置配置边界、域名白名单、顶部进度条、下拉刷新、双向 JSBridge 与自动桥接脚本注入
@MainActor
public final class ShellWebContainer: NSObject, WKNavigationDelegate, WKUIDelegate {
    public let view: UIView
    public let webView: WKWebView

    private let config: ShellWebConfig
    private let progressView = UIProgressView(progressViewStyle: .bar)
    private let refreshControl = UIRefreshControl()
    private let userContentController: WKUserContentController

    private var bridgeHandlers: [String: ShellJSBridgeHandler] = [:]
    private nonisolated(unsafe) var progressObservation: NSKeyValueObservation?
    private nonisolated(unsafe) var titleObservation: NSKeyValueObservation?
    private nonisolated(unsafe) var urlObservation: NSKeyValueObservation?

    private var onTitleChange: (@MainActor (String?) -> Void)?
    private var onURLChange: (@MainActor (URL?) -> Void)?
    private var onLoadStateChange: (@MainActor (ShellWebLoadState) -> Void)?
    private var onExternalURL: (@MainActor (URL) -> Bool)?
    private var onProcessTerminated: (@MainActor () -> Void)?

    private var lastLoadedURL: URL?
    private var recentRecoveryTimestamps: [Date] = []
    private var isRecoveringFromProcessTermination = false
    private let maxRecoveriesWithinWindow: Int
    private let recoveryWindowSeconds: TimeInterval

    public nonisolated static let bridgeChannelName = "CoreShellBridge"

    public init(
        config: ShellWebConfig = ShellWebConfig(),
        maxRecoveriesWithinWindow: Int = 2,
        recoveryWindowSeconds: TimeInterval = 10.0
    ) {
        self.config = config
        self.maxRecoveriesWithinWindow = max(1, maxRecoveriesWithinWindow)
        self.recoveryWindowSeconds = max(1.0, recoveryWindowSeconds)
        self.view = UIView()

        let userContent = WKUserContentController()
        self.userContentController = userContent

        let configuration = WKWebViewConfiguration()
        configuration.userContentController = userContent
        configuration.allowsInlineMediaPlayback = config.allowsInlineMediaPlayback

        let wv = WKWebView(frame: .zero, configuration: configuration)
        wv.allowsBackForwardNavigationGestures = config.allowsBackForwardNavigationGestures
        if #available(iOS 16.4, *), config.enablesInspectorInDebug, Shell.config?.environment != .production {
            wv.isInspectable = true
        }
        self.webView = wv

        super.init()

        installBridgeScript(into: userContent)
        setupLayout()
        setupDelegatesAndObservers()
        applyUserAgentSuffixIfNeeded()
    }

    deinit {
        progressObservation?.invalidate()
        titleObservation?.invalidate()
        urlObservation?.invalidate()
        let controller = userContentController
        let channel = Self.bridgeChannelName
        Task { @MainActor in
            controller.removeAllUserScripts()
            controller.removeScriptMessageHandler(forName: channel)
        }
    }

    // MARK: - 链式事件与桥接注册

    @discardableResult
    public func onTitleChange(_ handler: @escaping @MainActor (String?) -> Void) -> Self {
        self.onTitleChange = handler
        return self
    }

    @discardableResult
    public func onURLChange(_ handler: @escaping @MainActor (URL?) -> Void) -> Self {
        self.onURLChange = handler
        return self
    }

    @discardableResult
    public func onLoadStateChange(_ handler: @escaping @MainActor (ShellWebLoadState) -> Void) -> Self {
        self.onLoadStateChange = handler
        return self
    }

    /// 拦截外部协议或非白名单域名；返回 true 表示外部已自行处理，false 表示允许继续加载
    @discardableResult
    public func onExternalURL(_ handler: @escaping @MainActor (URL) -> Bool) -> Self {
        self.onExternalURL = handler
        return self
    }

    /// Web 内容进程被系统回收或异常终止时回调
    @discardableResult
    public func onProcessTerminated(_ handler: @escaping @MainActor () -> Void) -> Self {
        self.onProcessTerminated = handler
        return self
    }

    @discardableResult
    public func registerBridge(action: String, handler: @escaping ShellJSBridgeHandler) -> Self {
        bridgeHandlers[action] = handler
        return self
    }

    @discardableResult
    public func unregisterBridge(action: String) -> Self {
        bridgeHandlers.removeValue(forKey: action)
        return self
    }

    // MARK: - 页面加载与导航控制

    public func load(url: URL) {
        lastLoadedURL = url
        recentRecoveryTimestamps.removeAll()
        isRecoveringFromProcessTermination = false

        if url.isFileURL {
            onLoadStateChange?(.loading)
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
            return
        }
        let request = URLRequest(url: url, cachePolicy: config.cacheMode.urlCachePolicy, timeoutInterval: 20)
        onLoadStateChange?(.loading)
        webView.load(request)
    }

    public func load(htmlString: String, baseURL: URL? = nil) {
        onLoadStateChange?(.loading)
        webView.loadHTMLString(htmlString, baseURL: baseURL)
    }

    public var canGoBack: Bool { webView.canGoBack }

    public func goBack() {
        if webView.canGoBack {
            webView.goBack()
        }
    }

    public func reload() {
        onLoadStateChange?(.loading)
        webView.reload()
    }

    // MARK: - Native -> JS 派发事件

    public func postEvent(name: String, payload: [String: Any] = [:]) {
        let envelope: [String: Any] = [
            "event": name,
            "payload": payload
        ]
        guard JSONSerialization.isValidJSONObject(envelope),
              let data = try? JSONSerialization.data(withJSONObject: envelope),
              let jsonStr = String(data: data, encoding: .utf8) else { return }

        let js = "window.CoreShellBridge && window.CoreShellBridge.dispatch(\(jsonStr));"
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    /// 策略判定辅助（亦便于单元测试直接校验白名单与外部协议分流规则）
    public func evaluateNavigationPolicy(for url: URL) -> WKNavigationActionPolicy {
        let scheme = (url.scheme?.lowercased()).orEmpty
        if scheme == "about" || scheme == "file" || scheme == "coreshell-offline" {
            return .allow
        }
        if scheme != "http" && scheme != "https" {
            _ = onExternalURL?(url)
            return .cancel
        }
        if let allowedHosts = config.allowedHosts,
           let host = url.host?.lowercased(),
           !allowedHosts.contains(host) {
            if onExternalURL?(url) == true {
                return .cancel
            }
            return .cancel
        }
        return .allow
    }

    // MARK: - 内部搭建与回调

    private func setupLayout() {
        view.backgroundColor = ShellColor.bgCanvas.uiColor
        progressView.tintColor = ShellColor.brandPrimary.uiColor
        progressView.trackTintColor = .clear
        progressView.progress = 0

        view.addSubview(webView)
        view.addSubview(progressView)

        webView.shell.pinEdges(to: view)
        progressView.shell
            .pinTopAndHorizontal(to: view.safeAreaLayoutGuide)
            .size(height: 2)

        if config.enablesPullToRefresh {
            refreshControl.addTarget(self, action: #selector(handlePullRefresh), for: .valueChanged)
            webView.scrollView.refreshControl = refreshControl
        }
    }

    private func setupDelegatesAndObservers() {
        webView.navigationDelegate = self
        webView.uiDelegate = self

        progressObservation = webView.observe(\.estimatedProgress, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let progress = Float(self.webView.estimatedProgress)
                self.progressView.isHidden = false
                self.progressView.setProgress(progress, animated: true)
                if progress >= 1.0 {
                    UIView.animate(withDuration: 0.2, delay: 0.15, options: .curveEaseOut) {
                        self.progressView.alpha = 0
                    } completion: { _ in
                        self.progressView.setProgress(0, animated: false)
                        self.progressView.alpha = 1
                        self.progressView.isHidden = true
                    }
                } else {
                    self.progressView.alpha = 1
                }
            }
        }

        titleObservation = webView.observe(\.title, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.onTitleChange?(self.webView.title)
            }
        }

        urlObservation = webView.observe(\.url, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.onURLChange?(self.webView.url)
            }
        }
    }

    private func applyUserAgentSuffixIfNeeded() {
        guard let suffix = config.customUserAgentSuffix, !suffix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        webView.evaluateJavaScript("navigator.userAgent") { [weak self] result, _ in
            let currentUA = result as? String
            Task { @MainActor [weak self] in
                guard let self, let currentUA else { return }
                self.webView.customUserAgent = "\(currentUA) \(suffix)"
            }
        }
    }

    @objc private func handlePullRefresh() {
        reload()
    }

    private func installBridgeScript(into userContent: WKUserContentController) {
        let proxy = WeakWebContainerScriptProxy(target: self)
        userContent.add(proxy, name: Self.bridgeChannelName)

        let script = WKUserScript(
            source: Self.bridgeBootstrapJS,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        )
        userContent.addUserScript(script)
    }

    fileprivate func handleScriptMessage(_ message: WKScriptMessage) {
        guard message.name == Self.bridgeChannelName,
              let body = message.body as? [String: Any],
              let action = body["action"] as? String else { return }

        let callbackID = body["callbackId"] as? String
        let params = (body["params"] as? [String: Any]).or([:])

        if let policy = config.bridgePermissionPolicy {
            let sourceHost = message.frameInfo.request.url?.host ?? webView.url?.host
            guard policy.isActionAllowed(action, forHost: sourceHost) else {
                if let callbackID {
                    sendBridgeError(callbackID: callbackID, message: "Permission denied for action: \(action)")
                }
                return
            }
        }

        guard let handler = bridgeHandlers[action] else {
            if let callbackID {
                sendBridgeError(callbackID: callbackID, message: "Unregistered action: \(action)")
            }
            return
        }

        handler(params) { [weak self] result in
            guard let self, let callbackID else { return }
            switch result {
            case let .success(value):
                self.sendBridgeSuccess(callbackID: callbackID, data: value)
            case let .failure(error):
                self.sendBridgeError(callbackID: callbackID, message: error.localizedDescription)
            }
        }
    }

    private func sendBridgeSuccess(callbackID: String, data value: Any) {
        let payload: [String: Any] = [
            "callbackId": callbackID,
            "ok": true,
            "data": value
        ]
        evaluateBridgeResolve(payload)
    }

    private func sendBridgeError(callbackID: String, message: String) {
        let payload: [String: Any] = [
            "callbackId": callbackID,
            "ok": false,
            "error": message
        ]
        evaluateBridgeResolve(payload)
    }

    private func evaluateBridgeResolve(_ payload: [String: Any]) {
        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(withJSONObject: payload),
              let jsonStr = String(data: data, encoding: .utf8) else { return }

        let js = "window.CoreShellBridge && window.CoreShellBridge.resolve(\(jsonStr));"
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    // MARK: - WKNavigationDelegate & WKUIDelegate

    public func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction
    ) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url else {
            return .cancel
        }
        let policy = evaluateNavigationPolicy(for: url)
        if policy == .allow, navigationAction.targetFrame?.isMainFrame == true {
            lastLoadedURL = url
        }
        return policy
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        refreshControl.endRefreshing()
        if let currentURL = webView.url {
            lastLoadedURL = currentURL
        }
        if isRecoveringFromProcessTermination {
            isRecoveringFromProcessTermination = false
            postEvent(
                name: "webProcessRecovered",
                payload: ["url": (webView.url?.absoluteString).orEmpty]
            )
        }
        onLoadStateChange?(.finished)
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        refreshControl.endRefreshing()
        isRecoveringFromProcessTermination = false
        onLoadStateChange?(.failed(message: error.localizedDescription))
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        refreshControl.endRefreshing()
        isRecoveringFromProcessTermination = false
        onLoadStateChange?(.failed(message: error.localizedDescription))
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        refreshControl.endRefreshing()
        onProcessTerminated?()

        let now = Date()
        recentRecoveryTimestamps = recentRecoveryTimestamps.filter {
            now.timeIntervalSince($0) <= recoveryWindowSeconds
        }

        guard recentRecoveryTimestamps.count < maxRecoveriesWithinWindow else {
            isRecoveringFromProcessTermination = false
            onLoadStateChange?(.failed(message: "页面渲染进程异常终止，请点击重试"))
            return
        }

        recentRecoveryTimestamps.append(now)
        isRecoveringFromProcessTermination = true
        onLoadStateChange?(.loading)

        if webView.url != nil {
            webView.reload()
        } else if let fallbackURL = lastLoadedURL {
            webView.load(URLRequest(url: fallbackURL))
        } else {
            isRecoveringFromProcessTermination = false
            onLoadStateChange?(.failed(message: "页面已终止且无可用恢复地址"))
        }
    }

    public func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
            if onExternalURL?(url) != true {
                webView.load(URLRequest(url: url))
            }
        }
        return nil
    }

    /// 文档开始阶段自动注入的双向桥接运行时脚本（挂载 window.CoreShellBridge，并兼容 window.CoreShellNative 别名）
    private static let bridgeBootstrapJS = """
    (function() {
        if (window.CoreShellBridge && window.CoreShellBridge.__installed) { return; }
        var callbacks = {};
        var listeners = {};
        var seq = 0;

        function nextId() {
            seq += 1;
            return "cb_" + Date.now() + "_" + seq;
        }

        window.CoreShellBridge = {
            __installed: true,
            invoke: function(action, params, callback) {
                var cbId = nextId();
                if (typeof callback === "function") {
                    callbacks[cbId] = callback;
                }
                var message = {
                    action: action,
                    params: params || {},
                    callbackId: cbId
                };
                if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(bridgeChannelName)) {
                    window.webkit.messageHandlers.\(bridgeChannelName).postMessage(message);
                } else if (typeof callback === "function") {
                    delete callbacks[cbId];
                    callback({ ok: false, error: "Native bridge unavailable" });
                }
            },
            resolve: function(response) {
                if (!response || !response.callbackId) { return; }
                var fn = callbacks[response.callbackId];
                if (typeof fn === "function") {
                    delete callbacks[response.callbackId];
                    fn(response);
                }
            },
            on: function(eventName, handler) {
                if (!listeners[eventName]) { listeners[eventName] = []; }
                listeners[eventName].push(handler);
            },
            off: function(eventName, handler) {
                if (!listeners[eventName]) { return; }
                if (!handler) {
                    delete listeners[eventName];
                    return;
                }
                listeners[eventName] = listeners[eventName].filter(function(item) { return item !== handler; });
            },
            dispatch: function(envelope) {
                if (!envelope || !envelope.event) { return; }
                var list = listeners[envelope.event] || [];
                for (var i = 0; i < list.length; i++) {
                    try { list[i](envelope.payload); } catch (e) {}
                }
            }
        };
        window.CoreShellNative = window.CoreShellBridge;
    })();
    """
}
