import UIKit

/// 轻量级零反射 AutoLayout 链式 DSL
@MainActor
public struct ShellLayoutProxy {
    private let view: UIView

    internal init(view: UIView) {
        self.view = view
        self.view.translatesAutoresizingMaskIntoConstraints = false
    }

    @discardableResult
    public func pinEdges(to target: UIView, inset: CGFloat = 0) -> Self {
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: target.topAnchor, constant: inset),
            view.bottomAnchor.constraint(equalTo: target.bottomAnchor, constant: -inset),
            view.leadingAnchor.constraint(equalTo: target.leadingAnchor, constant: inset),
            view.trailingAnchor.constraint(equalTo: target.trailingAnchor, constant: -inset)
        ])
        return self
    }

    @discardableResult
    public func pinEdges(to guide: UILayoutGuide, inset: CGFloat = 0) -> Self {
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: guide.topAnchor, constant: inset),
            view.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -inset),
            view.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: inset),
            view.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -inset)
        ])
        return self
    }

    @discardableResult
    public func pinTopAndHorizontal(to guide: UILayoutGuide, inset: CGFloat = 0) -> Self {
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: guide.topAnchor, constant: inset),
            view.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: inset),
            view.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -inset)
        ])
        return self
    }

    @discardableResult
    public func size(
        width: CGFloat? = nil,
        height: CGFloat? = nil,
        priority: UILayoutPriority = UILayoutPriority(999)
    ) -> Self {
        if let width {
            let c = view.widthAnchor.constraint(equalToConstant: width)
            c.priority = priority
            c.isActive = true
        }
        if let height {
            let c = view.heightAnchor.constraint(equalToConstant: height)
            c.priority = priority
            c.isActive = true
        }
        return self
    }

    @discardableResult
    public func hugging(_ priority: UILayoutPriority, for axis: NSLayoutConstraint.Axis) -> Self {
        view.setContentHuggingPriority(priority, for: axis)
        return self
    }

    @discardableResult
    public func compressionResistance(_ priority: UILayoutPriority, for axis: NSLayoutConstraint.Axis) -> Self {
        view.setContentCompressionResistancePriority(priority, for: axis)
        return self
    }

    @discardableResult
    public func centerInSuperview() -> Self {
        guard let superview = view.superview else { return self }
        NSLayoutConstraint.activate([
            view.centerXAnchor.constraint(equalTo: superview.centerXAnchor),
            view.centerYAnchor.constraint(equalTo: superview.centerYAnchor)
        ])
        return self
    }
}

public extension UIView {
    @MainActor
    var shell: ShellLayoutProxy {
        ShellLayoutProxy(view: self)
    }
}
