import UIKit
import WebKit

/// 防止 WKUserContentController 强引用导致页面内存泄漏的弱代理
private final class WeakScriptMessageProxy: NSObject, WKScriptMessageHandler {
    private weak var target: (any WKScriptMessageHandler)?

    init(target: any WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}

/// 标准化 H5 容器：内置顶部加载进度条、自动同步标题、异常重试状态页及防泄漏 JS-Native 桥接
@MainActor
open class ShellWebViewController: ShellViewController, WKNavigationDelegate, WKScriptMessageHandler {
    public let initialURL: URL
    public private(set) var webView: WKWebView!
    private let progressView = UIProgressView(progressViewStyle: .bar)
    private nonisolated(unsafe) var progressObservation: NSKeyValueObservation?
    private nonisolated(unsafe) var titleObservation: NSKeyValueObservation?
    private var bridgeHandlers: [String: @MainActor (Any) -> Void] = [:]
    private let userContentController = WKUserContentController()

    public init(url: URL, title: String? = nil) {
        self.initialURL = url
        super.init(nibName: nil, bundle: nil)
        self.title = title
    }

    @available(*, unavailable)
    required public init?(coder: NSCoder) { fatalError("Unsupported") }

    deinit {
        progressObservation?.invalidate()
        titleObservation?.invalidate()
    }

    /// 注册 JS-Native 桥接处理器（H5 调用 `window.webkit.messageHandlers.<name>.postMessage(body)`）
    public func registerBridgeHandler(named name: String, handler: @escaping @MainActor (Any) -> Void) {
        if bridgeHandlers[name] == nil {
            userContentController.add(WeakScriptMessageProxy(target: self), name: name)
        }
        bridgeHandlers[name] = handler
    }

    open override func setupUI() {
        let config = WKWebViewConfiguration()
        config.userContentController = userContentController
        config.allowsInlineMediaPlayback = true

        webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        view.addSubview(webView)

        progressView.tintColor = ShellColor.brandPrimary.uiColor
        progressView.trackTintColor = .clear
        progressView.progress = 0
        view.addSubview(progressView)

        observeWebView()
    }

    open override func setupConstraints() {
        webView.shell.pinEdges(to: view.safeAreaLayoutGuide)
        progressView.shell
            .pinTopAndHorizontal(to: view.safeAreaLayoutGuide)
            .size(height: 2)
    }

    open override func bindData() {
        loadInitialURL()
    }

    open override func applyTheme(_ theme: ShellTheme) {
        super.applyTheme(theme)
        progressView.tintColor = theme.brandPrimary
    }

    public func loadInitialURL() {
        showState(.content)
        if initialURL.isFileURL {
            webView.loadFileURL(initialURL, allowingReadAccessTo: initialURL.deletingLastPathComponent())
        } else {
            webView.load(URLRequest(url: initialURL))
        }
    }

    private func observeWebView() {
        progressObservation = webView.observe(\.estimatedProgress, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let progress = Float(self.webView.estimatedProgress)
                self.progressView.isHidden = false
                self.progressView.setProgress(progress, animated: true)
                if progress >= 1.0 {
                    UIView.animate(withDuration: 0.25, animations: {
                        self.progressView.alpha = 0
                    }) { _ in
                        self.progressView.isHidden = true
                        self.progressView.alpha = 1
                        self.progressView.setProgress(0, animated: false)
                    }
                }
            }
        }

        titleObservation = webView.observe(\.title, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self, let pageTitle = self.webView.title, !pageTitle.isEmpty else { return }
                if self.title.nonEmptyOrEmpty.isEmpty {
                    self.title = pageTitle
                }
            }
        }
    }

    // MARK: - WKNavigationDelegate

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let shellError = ShellError.from(error)
        guard shellError != .cancelled else { return }
        showState(.error(shellError) { [weak self] in
            self?.loadInitialURL()
        })
    }

    // MARK: - WKScriptMessageHandler

    public func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        bridgeHandlers[message.name]?(message.body)
    }
}
