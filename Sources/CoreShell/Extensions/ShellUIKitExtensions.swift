import UIKit

// MARK: - UIColor

public extension UIColor {
    /// 支持 `#RGB`、`#RRGGBB`、`#RRGGBBAA`（可省略 `#`）十六进制颜色初始化
    convenience init(shellHex hex: String, alpha: CGFloat = 1.0) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var intVal: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&intVal)

        let r: CGFloat
        let g: CGFloat
        let b: CGFloat
        let a: CGFloat

        switch cleaned.count {
        case 3:
            r = CGFloat((intVal >> 8) & 0xF) / 15.0
            g = CGFloat((intVal >> 4) & 0xF) / 15.0
            b = CGFloat(intVal & 0xF) / 15.0
            a = alpha
        case 6:
            r = CGFloat((intVal >> 16) & 0xFF) / 255.0
            g = CGFloat((intVal >> 8) & 0xFF) / 255.0
            b = CGFloat(intVal & 0xFF) / 255.0
            a = alpha
        case 8:
            r = CGFloat((intVal >> 24) & 0xFF) / 255.0
            g = CGFloat((intVal >> 16) & 0xFF) / 255.0
            b = CGFloat((intVal >> 8) & 0xFF) / 255.0
            a = CGFloat(intVal & 0xFF) / 255.0
        default:
            r = 0; g = 0; b = 0; a = alpha
        }
        self.init(red: r, green: g, blue: b, alpha: a)
    }

    /// 快捷创建适配浅色/深色模式的动态颜色
    static func shellDynamic(light: UIColor, dark: UIColor) -> UIColor {
        UIColor { traits in
            traits.userInterfaceStyle == .dark ? dark : light
        }
    }

    /// 输出十六进制颜色字符串（如 `#A70B0B`）
    func shellHexString(includeAlpha: Bool = false) -> String {
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        guard getRed(&r, green: &g, blue: &b, alpha: &a) else {
            return includeAlpha ? "#000000FF" : "#000000"
        }
        let ri = Int((r * 255.0).rounded()).clamped(to: 0...255)
        let gi = Int((g * 255.0).rounded()).clamped(to: 0...255)
        let bi = Int((b * 255.0).rounded()).clamped(to: 0...255)
        let ai = Int((a * 255.0).rounded()).clamped(to: 0...255)
        if includeAlpha {
            return String(format: "#%02X%02X%02X%02X", ri, gi, bi, ai)
        }
        return String(format: "#%02X%02X%02X", ri, gi, bi)
    }

    /// 生成指定尺寸的纯色图片（常用于按钮高亮背景或占位图）
    func shellImage(size: CGSize = CGSize(width: 1, height: 1)) -> UIImage {
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { ctx in
            setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
        }
    }
}

// MARK: - UIImage (.shell 命名空间)

public struct ShellImageProxy: Sendable {
    private let image: UIImage

    internal init(_ image: UIImage) {
        self.image = image
    }

    /// 缩放到指定精确尺寸
    public func resized(to targetSize: CGSize) -> UIImage {
        guard targetSize.width > 0, targetSize.height > 0 else { return image }
        let renderer = UIGraphicsImageRenderer(size: targetSize)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
    }

    /// 按比例缩放至不超过最大边长
    public func scaledToFit(maxDimension: CGFloat) -> UIImage {
        guard maxDimension > 0 else { return image }
        let maxSide = max(image.size.width, image.size.height)
        guard maxSide > maxDimension else { return image }
        let ratio = maxDimension / maxSide
        let newSize = CGSize(width: (image.size.width * ratio).rounded(), height: (image.size.height * ratio).rounded())
        return resized(to: newSize)
    }

    /// 生成圆角裁剪图片
    public func rounded(cornerRadius: CGFloat) -> UIImage {
        let rect = CGRect(origin: .zero, size: image.size)
        let renderer = UIGraphicsImageRenderer(size: image.size)
        return renderer.image { _ in
            UIBezierPath(roundedRect: rect, cornerRadius: cornerRadius).addClip()
            image.draw(in: rect)
        }
    }

    /// 二分压缩 JPEG 至目标字节数上限以内
    public func compressedJPEGData(maxBytes: Int, minQuality: CGFloat = 0.1) -> Data? {
        guard maxBytes > 0 else { return image.jpegData(compressionQuality: minQuality) }
        var low = minQuality.clamped(to: 0.05...1.0)
        var high: CGFloat = 1.0
        var bestData = image.jpegData(compressionQuality: high)
        if let first = bestData, first.count <= maxBytes {
            return first
        }
        for _ in 0..<6 {
            let mid = (low + high) * 0.5
            guard let candidate = image.jpegData(compressionQuality: mid) else { break }
            if candidate.count <= maxBytes {
                bestData = candidate
                low = mid
            } else {
                high = mid
            }
        }
        return bestData
    }

    /// 对模板图标着色
    public func tinted(with color: UIColor) -> UIImage {
        image.withTintColor(color, renderingMode: .alwaysOriginal)
    }
}

public extension UIImage {
    var shell: ShellImageProxy { ShellImageProxy(self) }
}

// MARK: - UIView 扩展（补充常用样式、快照与视图层级工具）

public extension UIView {
    /// 批量添加子视图
    @MainActor
    func shellAddSubviews(_ views: UIView...) {
        for subview in views {
            addSubview(subview)
        }
    }

    /// 移除全部子视图
    @MainActor
    func shellRemoveAllSubviews() {
        for subview in subviews {
            subview.removeFromSuperview()
        }
    }

    /// 设置圆角（支持指定任意角落）
    @MainActor
    func shellRoundCorners(_ corners: UIRectCorner = .allCorners, radius: CGFloat) {
        layer.cornerRadius = radius
        layer.masksToBounds = true
        var masked: CACornerMask = []
        if corners.contains(.topLeft) { masked.insert(.layerMinXMinYCorner) }
        if corners.contains(.topRight) { masked.insert(.layerMaxXMinYCorner) }
        if corners.contains(.bottomLeft) { masked.insert(.layerMinXMaxYCorner) }
        if corners.contains(.bottomRight) { masked.insert(.layerMaxXMaxYCorner) }
        layer.maskedCorners = masked
    }

    /// 快捷设置边框
    @MainActor
    func shellApplyBorder(color: UIColor, width: CGFloat = 1.0) {
        layer.borderColor = color.cgColor
        layer.borderWidth = width
    }

    /// 快捷设置阴影
    @MainActor
    func shellApplyShadow(
        color: UIColor = .black,
        opacity: Float = 0.12,
        offset: CGSize = CGSize(width: 0, height: 2),
        radius: CGFloat = 6
    ) {
        layer.shadowColor = color.cgColor
        layer.shadowOpacity = opacity
        layer.shadowOffset = offset
        layer.shadowRadius = radius
        layer.masksToBounds = false
    }

    /// 截取当前视图为 UIImage
    @MainActor
    func shellSnapshotImage() -> UIImage {
        let renderer = UIGraphicsImageRenderer(bounds: bounds)
        return renderer.image { ctx in
            layer.render(in: ctx.cgContext)
        }
    }

    /// 沿响应者链查找所属 UIViewController
    @MainActor
    func shellFindViewController() -> UIViewController? {
        var responder: UIResponder? = next
        while let current = responder {
            if let vc = current as? UIViewController {
                return vc
            }
            responder = current.next
        }
        return nil
    }
}

// MARK: - UIViewController (.shell 命名空间)

@MainActor
public struct ShellViewControllerProxy {
    private let vc: UIViewController

    internal init(_ vc: UIViewController) {
        self.vc = vc
    }

    /// 递归查找当前最顶层可见控制器（穿透 UINavigationController / UITabBarController / presentedViewController）
    public var topMostViewController: UIViewController {
        if let presented = vc.presentedViewController {
            return presented.shell.topMostViewController
        }
        if let nav = vc as? UINavigationController, let visible = nav.visibleViewController {
            return visible.shell.topMostViewController
        }
        if let tab = vc as? UITabBarController, let selected = tab.selectedViewController {
            return selected.shell.topMostViewController
        }
        return vc
    }

    /// 安全嵌入子控制器到容器视图（自动管理生命周期与边缘约束）
    public func embed(_ child: UIViewController, in containerView: UIView) {
        vc.addChild(child)
        containerView.addSubview(child.view)
        child.view.shell.pinEdges(to: containerView)
        child.didMove(toParent: vc)
    }

    /// 安全从父控制器移除自身
    public func removeFromParentController() {
        guard vc.parent != nil else { return }
        vc.willMove(toParent: nil)
        vc.view.removeFromSuperview()
        vc.removeFromParent()
    }

    /// 点击空白处自动收起键盘（不拦截按钮/列表点击）
    public func dismissKeyboardOnTap() {
        let tap = UITapGestureRecognizer(target: vc, action: #selector(UIViewController.shell_endEditingOnTap))
        tap.cancelsTouchesInView = false
        vc.view.addGestureRecognizer(tap)
    }
}

public extension UIViewController {
    @MainActor
    var shell: ShellViewControllerProxy { ShellViewControllerProxy(self) }

    @objc internal func shell_endEditingOnTap() {
        view.endEditing(true)
    }
}

// MARK: - UITableView / UICollectionView 类型安全 Cell 注册与复用

public extension UITableView {
    @MainActor
    func shellRegister<T: UITableViewCell>(_ cellType: T.Type) {
        register(cellType, forCellReuseIdentifier: String(describing: cellType))
    }

    @MainActor
    func shellDequeue<T: UITableViewCell>(_ cellType: T.Type, for indexPath: IndexPath) -> T {
        let identifier = String(describing: cellType)
        guard let cell = dequeueReusableCell(withIdentifier: identifier, for: indexPath) as? T else {
            fatalError("Failed to dequeue \(identifier). Did you call tableView.shellRegister(\(identifier).self)?")
        }
        return cell
    }
}

public extension UICollectionView {
    @MainActor
    func shellRegister<T: UICollectionViewCell>(_ cellType: T.Type) {
        register(cellType, forCellWithReuseIdentifier: String(describing: cellType))
    }

    @MainActor
    func shellDequeue<T: UICollectionViewCell>(_ cellType: T.Type, for indexPath: IndexPath) -> T {
        let identifier = String(describing: cellType)
        guard let cell = dequeueReusableCell(withReuseIdentifier: identifier, for: indexPath) as? T else {
            fatalError("Failed to dequeue \(identifier). Did you call collectionView.shellRegister(\(identifier).self)?")
        }
        return cell
    }
}
