import UIKit

public enum ShellToastStyle: Sendable {
    case info
    case success
    case warning
    case error
}

public protocol ShellHUDProtocol: Sendable {
    @MainActor func toast(_ message: String, style: ShellToastStyle, duration: TimeInterval)
    @MainActor func showLoading(_ message: String?)
    @MainActor func hideLoading()
    @MainActor func alert(title: String, message: String?, confirmTitle: String, onConfirm: (@MainActor () -> Void)?)
    @MainActor func sheet(_ viewController: UIViewController, detents: [UISheetPresentationController.Detent])
}

public extension ShellHUDProtocol {
    @MainActor func toast(_ message: String, style: ShellToastStyle = .info, duration: TimeInterval = 2.0) {
        toast(message, style: style, duration: duration)
    }

    @MainActor func showLoading(_ message: String? = nil) {
        showLoading(message)
    }

    @MainActor func sheet(
        _ viewController: UIViewController,
        detents: [UISheetPresentationController.Detent] = [.medium(), .large()]
    ) {
        sheet(viewController, detents: detents)
    }
}

public final class DefaultShellHUD: ShellHUDProtocol, @unchecked Sendable {
    @MainActor private var loadingCount = 0
    @MainActor private weak var loadingOverlay: UIView?
    @MainActor private weak var activeToastView: UIView?

    public init() {}

    @MainActor
    public func toast(_ message: String, style: ShellToastStyle = .info, duration: TimeInterval = 2.0) {
        guard let window = UIApplication.shellKeyWindow else { return }
        activeToastView?.removeFromSuperview()
        activeToastView = nil

        let label = UILabel()
        label.text = message
        label.font = ShellFont.body.font()
        label.textColor = .white
        label.numberOfLines = 0
        label.textAlignment = .center

        let container = UIView()
        container.backgroundColor = UIColor.black.withAlphaComponent(0.82)
        container.layer.cornerRadius = ShellMetrics.radiusMd
        container.alpha = 0
        container.translatesAutoresizingMaskIntoConstraints = false
        label.translatesAutoresizingMaskIntoConstraints = false

        container.addSubview(label)
        window.addSubview(container)
        activeToastView = container

        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: container.topAnchor, constant: ShellMetrics.sm),
            label.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -ShellMetrics.sm),
            label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: ShellMetrics.lg),
            label.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -ShellMetrics.lg),
            container.centerXAnchor.constraint(equalTo: window.centerXAnchor),
            container.bottomAnchor.constraint(equalTo: window.safeAreaLayoutGuide.bottomAnchor, constant: -ShellMetrics.xl),
            container.widthAnchor.constraint(lessThanOrEqualTo: window.widthAnchor, constant: -ShellMetrics.xl * 2)
        ])

        UIView.animate(withDuration: 0.2) { container.alpha = 1 }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
            UIView.animate(withDuration: 0.2, animations: { container.alpha = 0 }) { _ in
                container.removeFromSuperview()
            }
        }
    }

    @MainActor
    public func showLoading(_ message: String? = nil) {
        loadingCount += 1
        guard loadingOverlay == nil, let window = UIApplication.shellKeyWindow else { return }

        let overlay = UIView(frame: window.bounds)
        overlay.backgroundColor = UIColor.black.withAlphaComponent(0.25)
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]

        let indicator = UIActivityIndicatorView(style: .large)
        indicator.color = .white
        indicator.startAnimating()
        indicator.translatesAutoresizingMaskIntoConstraints = false
        overlay.addSubview(indicator)

        NSLayoutConstraint.activate([
            indicator.centerXAnchor.constraint(equalTo: overlay.centerXAnchor),
            indicator.centerYAnchor.constraint(equalTo: overlay.centerYAnchor)
        ])

        window.addSubview(overlay)
        loadingOverlay = overlay
    }

    @MainActor
    public func hideLoading() {
        loadingCount = max(0, loadingCount - 1)
        if loadingCount == 0 {
            loadingOverlay?.removeFromSuperview()
            loadingOverlay = nil
        }
    }

    @MainActor
    public func alert(title: String, message: String?, confirmTitle: String = ShellL10n.string(for: .confirm), onConfirm: (@MainActor () -> Void)? = nil) {
        guard let top = UIApplication.shellTopViewController else { return }
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: confirmTitle, style: .default) { _ in
            onConfirm?()
        })
        top.present(alert, animated: true)
    }

    @MainActor
    public func sheet(
        _ viewController: UIViewController,
        detents: [UISheetPresentationController.Detent] = [.medium(), .large()]
    ) {
        guard let top = UIApplication.shellTopViewController else { return }
        if let sheet = viewController.sheetPresentationController {
            sheet.detents = detents
            sheet.prefersGrabberVisible = true
        }
        top.present(viewController, animated: true)
    }
}

internal extension UIApplication {
    @MainActor
    static var shellKeyWindow: UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
    }

    @MainActor
    static var shellTopViewController: UIViewController? {
        shellTopViewController(in: shellKeyWindow)
    }

    @MainActor
    static func shellTopViewController(in window: UIWindow?) -> UIViewController? {
        var top = window?.rootViewController
        while let current = top {
            if let presented = current.presentedViewController {
                top = presented
            } else if let nav = current as? UINavigationController, let visible = nav.visibleViewController {
                top = visible
            } else if let tab = current as? UITabBarController, let selected = tab.selectedViewController {
                top = selected
            } else {
                break
            }
        }
        return top
    }
}
