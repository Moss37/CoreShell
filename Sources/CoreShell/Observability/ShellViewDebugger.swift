#if DEBUG
import Foundation
import UIKit

/// 单个视图的检查快照（用于点击拾取浮卡与剪贴板导出）
public struct ShellViewInspectionSnapshot: Equatable, Sendable {
    public let className: String
    public let ownerViewController: String?
    public let frameText: String
    public let boundsText: String
    public let alpha: CGFloat
    public let isHidden: Bool
    public let clipsToBounds: Bool
    public let accessibilityIdentifier: String?
    public let backgroundColorHex: String
    public let hasAmbiguousLayout: Bool
    public let constraintDescriptions: [String]

    public var formattedSummary: String {
        var lines: [String] = [
            "类名: \(className)",
            "所属 VC: \(ownerViewController.or("-"))",
            "Frame: \(frameText)",
            "Bounds: \(boundsText)",
            "Alpha: \(String(format: "%.2f", alpha)) | Hidden: \(isHidden) | Clips: \(clipsToBounds)",
            "背景色: \(backgroundColorHex) | ID: \(accessibilityIdentifier.or("-"))",
            "歧义布局: \(hasAmbiguousLayout ? "⚠️ 是 (AMBIGUOUS)" : "正常")"
        ]
        if !constraintDescriptions.isEmpty {
            lines.append("激活约束 (\(constraintDescriptions.count)):")
            for item in constraintDescriptions.prefix(6) {
                lines.append("  • \(item)")
            }
        }
        return lines.joined(separator: "\n")
    }
}

/// 屏幕取色采样结果
public struct ShellColorSample: Equatable, Sendable {
    public let hex: String
    public let red: Int
    public let green: Int
    public let blue: Int
    public let alpha: Double

    public var formattedText: String {
        "\(hex)  RGB(\(red), \(green), \(blue))"
    }
}

private final class SavedBorderBox: NSObject {
    let borderWidth: CGFloat
    let borderColor: CGColor?

    init(borderWidth: CGFloat, borderColor: CGColor?) {
        self.borderWidth = borderWidth
        self.borderColor = borderColor
    }
}

/// 纯 UIKit 视图调试引擎（线框透视 / 点击拾取与属性微调 / 屏幕标尺 / 取色吸管 / 层级树 / 歧义约束扫描 / 暗黑切换）
@MainActor
public final class ShellViewDebugger {
    public static let shared = ShellViewDebugger()

    private let savedBorders = NSMapTable<UIView, SavedBorderBox>.weakToStrongObjects()
    public private(set) var isWireframeEnabled = false

    private weak var activeInspectorOverlay: ShellViewInspectorOverlay?
    private weak var activeRulerOverlay: ShellScreenRulerOverlay?
    private weak var activeFLEXOverlay: ShellFLEXExplorerOverlay?
    public var isFLEXExplorerVisible: Bool { activeFLEXOverlay != nil }

    private static let depthColors: [UIColor] = [
        .systemRed, .systemBlue, .systemGreen, .systemOrange, .systemPurple, .systemTeal, .systemPink
    ]

    public init() {}

    // MARK: - 1. 线框边框透视（无损还原）

    public func setWireframeEnabled(_ enabled: Bool, in rootView: UIView? = nil) {
        let targetRoot = rootView.orOptional(UIApplication.shellKeyWindow)
        guard let targetRoot else {
            isWireframeEnabled = enabled
            return
        }

        if enabled {
            applyWireframe(to: targetRoot, depth: 0)
            isWireframeEnabled = true
        } else {
            restoreWireframe(from: targetRoot)
            isWireframeEnabled = false
        }
    }

    private func applyWireframe(to view: UIView, depth: Int) {
        if view is ShellFLEXExplorerOverlay || view is ShellViewInspectorOverlay || view is ShellScreenRulerOverlay {
            return
        }
        if savedBorders.object(forKey: view) == nil {
            savedBorders.setObject(
                SavedBorderBox(borderWidth: view.layer.borderWidth, borderColor: view.layer.borderColor),
                forKey: view
            )
        }
        let color = Self.depthColors[depth % Self.depthColors.count]
        view.layer.borderWidth = 1.0 / max(1.0, UIScreen.main.scale)
        view.layer.borderColor = color.withAlphaComponent(0.75).cgColor

        for subview in view.subviews {
            applyWireframe(to: subview, depth: depth + 1)
        }
    }

    private func restoreWireframe(from view: UIView) {
        if let saved = savedBorders.object(forKey: view) {
            view.layer.borderWidth = saved.borderWidth
            view.layer.borderColor = saved.borderColor
            savedBorders.removeObject(forKey: view)
        }
        for subview in view.subviews {
            restoreWireframe(from: subview)
        }
    }

    // MARK: - 2. 视图检查、层级树与歧义约束扫描

    public func inspect(view: UIView) -> ShellViewInspectionSnapshot {
        let className = String(describing: type(of: view))
        let ownerVC = findOwningViewController(of: view).map { String(describing: type(of: $0)) }
        let frameText = Self.formatRect(view.frame)
        let boundsText = Self.formatRect(view.bounds)
        let bgHex = Self.formatColorHex(view.backgroundColor)
        let activeConstraints = view.constraints.filter(\.isActive).map { $0.description }

        return ShellViewInspectionSnapshot(
            className: className,
            ownerViewController: ownerVC,
            frameText: frameText,
            boundsText: boundsText,
            alpha: view.alpha,
            isHidden: view.isHidden,
            clipsToBounds: view.clipsToBounds,
            accessibilityIdentifier: view.accessibilityIdentifier,
            backgroundColorHex: bgHex,
            hasAmbiguousLayout: view.hasAmbiguousLayout,
            constraintDescriptions: activeConstraints
        )
    }

    public func dumpHierarchy(from rootView: UIView? = nil, filter: String? = nil) -> String {
        guard let targetRoot = rootView.orOptional(UIApplication.shellKeyWindow) else {
            return "未找到可用根视图"
        }
        let keyword = (filter?.trimmingCharacters(in: .whitespacesAndNewlines)).orEmpty.lowercased()
        var lines: [String] = []
        collectHierarchy(view: targetRoot, depth: 0, keyword: keyword, into: &lines)
        return lines.isEmpty ? "无匹配视图节点" : lines.joined(separator: "\n")
    }

    public func findAmbiguousViews(in rootView: UIView? = nil) -> [UIView] {
        guard let targetRoot = rootView.orOptional(UIApplication.shellKeyWindow) else { return [] }
        var result: [UIView] = []
        collectAmbiguous(view: targetRoot, into: &result)
        return result
    }

    private func collectHierarchy(view: UIView, depth: Int, keyword: String, into lines: inout [String]) {
        if view is ShellFLEXExplorerOverlay || view is ShellViewInspectorOverlay || view is ShellScreenRulerOverlay {
            return
        }
        let indent = String(repeating: "  ", count: depth)
        let name = String(describing: type(of: view))
        let idPart = view.accessibilityIdentifier.map { " #\($0)" }.orEmpty
        let hiddenPart = view.isHidden ? " [hidden]" : ""
        let ambiguousPart = view.hasAmbiguousLayout ? " [AMBIGUOUS]" : ""
        let line = "\(indent)\(name)\(idPart) \(Self.formatRect(view.frame))\(hiddenPart)\(ambiguousPart)"

        if keyword.isEmpty || line.lowercased().contains(keyword) {
            lines.append(line)
        }
        for subview in view.subviews {
            collectHierarchy(view: subview, depth: depth + 1, keyword: keyword, into: &lines)
        }
    }

    private func collectAmbiguous(view: UIView, into result: inout [UIView]) {
        if view is ShellFLEXExplorerOverlay || view is ShellViewInspectorOverlay || view is ShellScreenRulerOverlay {
            return
        }
        if view.hasAmbiguousLayout {
            result.append(view)
        }
        for subview in view.subviews {
            collectAmbiguous(view: subview, into: &result)
        }
    }

    // MARK: - 3. 暗黑/浅色模式实时切换

    public func setInterfaceStyle(_ style: UIUserInterfaceStyle, in window: UIWindow? = nil) {
        let target = window.orOptional(UIApplication.shellKeyWindow)
        target?.overrideUserInterfaceStyle = style
    }

    // MARK: - 4. 像素取色采样

    public func sampleColor(at point: CGPoint, in view: UIView) -> ShellColorSample {
        var pixel: [UInt8] = [0, 0, 0, 0]
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        if let ctx = CGContext(
            data: &pixel,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo.rawValue
        ) {
            ctx.translateBy(x: -point.x, y: -point.y)
            view.layer.render(in: ctx)
        }
        let r = Int(pixel[0])
        let g = Int(pixel[1])
        let b = Int(pixel[2])
        let a = Double(pixel[3]) / 255.0
        let hex = String(format: "#%02X%02X%02X", r, g, b)
        return ShellColorSample(hex: hex, red: r, green: g, blue: b, alpha: a)
    }

    // MARK: - 5. FLEX 交互式视图调试条、点击拾取检查器 & 屏幕标尺开关

    /// 开启仿 FLEX 悬浮交互式视图调试条（支持 select / move / views 层级树 / 属性实时编辑 / Runtime 反射 / 线框 / 标尺）
    public func showFLEXExplorer(in window: UIWindow? = nil) {
        guard let targetWindow = window.orOptional(UIApplication.shellKeyWindow) else { return }
        hideInspectorOverlay()
        hideRulerOverlay()
        hideFLEXExplorer()

        let overlay = ShellFLEXExplorerOverlay(targetWindow: targetWindow, debugger: self)
        overlay.frame = targetWindow.bounds
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        targetWindow.addSubview(overlay)
        activeFLEXOverlay = overlay
    }

    public func hideFLEXExplorer() {
        activeFLEXOverlay?.removeFromSuperview()
        activeFLEXOverlay = nil
    }

    public func showInspectorOverlay(in window: UIWindow? = nil) {
        guard let targetWindow = window.orOptional(UIApplication.shellKeyWindow) else { return }
        hideFLEXExplorer()
        hideInspectorOverlay()
        hideRulerOverlay()

        let overlay = ShellViewInspectorOverlay(targetWindow: targetWindow, debugger: self)
        overlay.frame = targetWindow.bounds
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        targetWindow.addSubview(overlay)
        activeInspectorOverlay = overlay
    }

    public func hideInspectorOverlay() {
        activeInspectorOverlay?.removeFromSuperview()
        activeInspectorOverlay = nil
    }

    public func showRulerOverlay(in window: UIWindow? = nil) {
        guard let targetWindow = window.orOptional(UIApplication.shellKeyWindow) else { return }
        hideInspectorOverlay()
        hideRulerOverlay()

        let overlay = ShellScreenRulerOverlay(targetWindow: targetWindow, debugger: self)
        overlay.frame = targetWindow.bounds
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        targetWindow.addSubview(overlay)
        activeRulerOverlay = overlay
    }

    public func hideRulerOverlay() {
        activeRulerOverlay?.removeFromSuperview()
        activeRulerOverlay = nil
    }

    // MARK: - 格式化辅助

    public static func formatColorHex(_ color: UIColor?) -> String {
        guard let color else { return "clear" }
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        guard color.getRed(&r, green: &g, blue: &b, alpha: &a) else {
            return color.description
        }
        if a == 0 { return "clear" }
        return String(format: "#%02X%02X%02X (%.0f%%)", Int(r * 255), Int(g * 255), Int(b * 255), a * 100)
    }

    private static func formatRect(_ rect: CGRect) -> String {
        String(format: "(%.1f, %.1f, %.1f × %.1f)", rect.origin.x, rect.origin.y, rect.size.width, rect.size.height)
    }

    private func findOwningViewController(of view: UIView) -> UIViewController? {
        var responder: UIResponder? = view.next
        while let current = responder {
            if let vc = current as? UIViewController {
                return vc
            }
            responder = current.next
        }
        return nil
    }
}

/// 交互式点击拾取检查器浮层（高亮选中视图 + 实时微调 isHidden / alpha + 复制详情）
@MainActor
public final class ShellViewInspectorOverlay: UIView {
    private weak var targetWindow: UIWindow?
    private weak var debugger: ShellViewDebugger?
    private weak var selectedView: UIView?

    private let highlightBox = UIView()
    private let cardView = UIView()
    private let infoLabel = UILabel()
    private let toggleAlphaButton = UIButton(type: .system)
    private let toggleHiddenButton = UIButton(type: .system)
    private let copyButton = UIButton(type: .system)
    private let closeButton = UIButton(type: .system)
    private var latestSummary = ""

    public init(targetWindow: UIWindow, debugger: ShellViewDebugger) {
        self.targetWindow = targetWindow
        self.debugger = debugger
        super.init(frame: targetWindow.bounds)
        setupUI()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setupUI() {
        backgroundColor = UIColor.black.withAlphaComponent(0.08)

        highlightBox.isUserInteractionEnabled = false
        highlightBox.backgroundColor = UIColor.systemBlue.withAlphaComponent(0.18)
        highlightBox.layer.borderColor = UIColor.systemBlue.cgColor
        highlightBox.layer.borderWidth = 2
        highlightBox.isHidden = true
        addSubview(highlightBox)

        cardView.backgroundColor = UIColor.systemBackground.withAlphaComponent(0.95)
        cardView.layer.cornerRadius = ShellMetrics.radiusLg
        cardView.layer.shadowColor = UIColor.black.cgColor
        cardView.layer.shadowOpacity = 0.2
        cardView.layer.shadowRadius = 10
        cardView.translatesAutoresizingMaskIntoConstraints = false

        infoLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        infoLabel.textColor = .label
        infoLabel.numberOfLines = 0
        infoLabel.text = "点击屏幕任意控件以检查视图属性与 AutoLayout 约束"

        toggleAlphaButton.setTitle("Alpha 0.5", for: .normal)
        toggleAlphaButton.addTarget(self, action: #selector(didTapToggleAlpha), for: .touchUpInside)

        toggleHiddenButton.setTitle("隐藏/显示", for: .normal)
        toggleHiddenButton.addTarget(self, action: #selector(didTapToggleHidden), for: .touchUpInside)

        copyButton.setTitle("复制", for: .normal)
        copyButton.addTarget(self, action: #selector(didTapCopy), for: .touchUpInside)

        closeButton.setTitle("退出", for: .normal)
        closeButton.setTitleColor(.systemRed, for: .normal)
        closeButton.addTarget(self, action: #selector(didTapClose), for: .touchUpInside)

        let actions = ShellStack(axis: .horizontal, spacing: ShellMetrics.xs, alignment: .fill, distribution: .fillEqually)
            .add([toggleAlphaButton, toggleHiddenButton, copyButton, closeButton])

        let content = ShellStack(axis: .vertical, spacing: ShellMetrics.sm, alignment: .fill)
            .add([infoLabel, actions])

        cardView.addSubview(content)
        content.shell.pinEdges(to: cardView, inset: ShellMetrics.md)

        addSubview(cardView)
        NSLayoutConstraint.activate([
            cardView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: ShellMetrics.md),
            cardView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -ShellMetrics.md),
            cardView.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor, constant: -ShellMetrics.md)
        ])

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.cancelsTouchesInView = false
        addGestureRecognizer(tap)
    }

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        let point = gesture.location(in: self)
        if cardView.frame.contains(point) { return }
        guard let targetWindow, let debugger else { return }

        if let picked = findDeepestView(at: point, in: targetWindow) {
            selectedView = picked
            let converted = picked.convert(picked.bounds, to: self)
            highlightBox.frame = converted
            highlightBox.isHidden = false
            let snap = debugger.inspect(view: picked)
            latestSummary = snap.formattedSummary
            infoLabel.text = latestSummary
        }
    }

    private func findDeepestView(at point: CGPoint, in container: UIView) -> UIView? {
        for subview in container.subviews.reversed() {
            if subview === self || subview.isHidden || subview.alpha < 0.01 { continue }
            let localPoint = container.convert(point, to: subview)
            if subview.bounds.contains(localPoint) {
                if let deeper = findDeepestView(at: localPoint, in: subview) {
                    return deeper
                }
                return subview
            }
        }
        return nil
    }

    @objc private func didTapToggleAlpha() {
        guard let selectedView, let debugger else { return }
        selectedView.alpha = selectedView.alpha > 0.75 ? 0.5 : 1.0
        latestSummary = debugger.inspect(view: selectedView).formattedSummary
        infoLabel.text = latestSummary
    }

    @objc private func didTapToggleHidden() {
        guard let selectedView, let debugger else { return }
        selectedView.isHidden.toggle()
        latestSummary = debugger.inspect(view: selectedView).formattedSummary
        infoLabel.text = latestSummary
    }

    @objc private func didTapCopy() {
        guard !latestSummary.isEmpty else { return }
        UIPasteboard.general.string = latestSummary
        Shell.hud.toast("视图详情已复制", style: .success)
    }

    @objc private func didTapClose() {
        debugger?.hideInspectorOverlay()
    }
}

/// 屏幕标尺与取色吸管浮层（支持拖动双点测距与实时像素取色）
@MainActor
public final class ShellScreenRulerOverlay: UIView {
    private weak var targetWindow: UIWindow?
    private weak var debugger: ShellViewDebugger?

    private let crosshairH = UIView()
    private let crosshairV = UIView()
    private let anchorDot = UIView()
    private let readoutBar = UIView()
    private let readoutLabel = UILabel()
    private let markAnchorButton = UIButton(type: .system)
    private let copyColorButton = UIButton(type: .system)
    private let closeButton = UIButton(type: .system)

    private var currentPoint = CGPoint(x: 160, y: 280)
    private var rulerAnchorPoint: CGPoint?
    private var latestColorHex = ""

    public init(targetWindow: UIWindow, debugger: ShellViewDebugger) {
        self.targetWindow = targetWindow
        self.debugger = debugger
        super.init(frame: targetWindow.bounds)
        setupUI()
        updateCrosshair(to: CGPoint(x: bounds.midX, y: bounds.midY))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setupUI() {
        backgroundColor = .clear

        crosshairH.backgroundColor = UIColor.systemRed.withAlphaComponent(0.8)
        crosshairH.isUserInteractionEnabled = false
        crosshairV.backgroundColor = UIColor.systemRed.withAlphaComponent(0.8)
        crosshairV.isUserInteractionEnabled = false

        anchorDot.backgroundColor = .systemGreen
        anchorDot.layer.cornerRadius = 5
        anchorDot.frame = CGRect(x: 0, y: 0, width: 10, height: 10)
        anchorDot.isHidden = true
        anchorDot.isUserInteractionEnabled = false

        addSubview(crosshairH)
        addSubview(crosshairV)
        addSubview(anchorDot)

        readoutBar.backgroundColor = UIColor.black.withAlphaComponent(0.85)
        readoutBar.layer.cornerRadius = ShellMetrics.radiusMd
        readoutBar.translatesAutoresizingMaskIntoConstraints = false

        readoutLabel.font = .monospacedSystemFont(ofSize: 11, weight: .medium)
        readoutLabel.textColor = .white
        readoutLabel.numberOfLines = 2

        markAnchorButton.setTitle("定锚点", for: .normal)
        markAnchorButton.tintColor = .systemGreen
        markAnchorButton.addTarget(self, action: #selector(didTapAnchor), for: .touchUpInside)

        copyColorButton.setTitle("复制色值", for: .normal)
        copyColorButton.tintColor = .systemCyan
        copyColorButton.addTarget(self, action: #selector(didTapCopyColor), for: .touchUpInside)

        closeButton.setTitle("关闭", for: .normal)
        closeButton.tintColor = .systemRed
        closeButton.addTarget(self, action: #selector(didTapClose), for: .touchUpInside)

        let btnRow = ShellStack(axis: .horizontal, spacing: ShellMetrics.xs, alignment: .fill, distribution: .fillEqually)
            .add([markAnchorButton, copyColorButton, closeButton])

        let stack = ShellStack(axis: .vertical, spacing: ShellMetrics.xs, alignment: .fill)
            .add([readoutLabel, btnRow])

        readoutBar.addSubview(stack)
        stack.shell.pinEdges(to: readoutBar, inset: ShellMetrics.sm)
        addSubview(readoutBar)

        NSLayoutConstraint.activate([
            readoutBar.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: ShellMetrics.sm),
            readoutBar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: ShellMetrics.md),
            readoutBar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -ShellMetrics.md)
        ])

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        addGestureRecognizer(pan)
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        let point = gesture.location(in: self)
        if readoutBar.frame.contains(point) { return }
        updateCrosshair(to: point)
    }

    private func updateCrosshair(to point: CGPoint) {
        currentPoint = point
        crosshairH.frame = CGRect(x: 0, y: point.y, width: bounds.width, height: 1)
        crosshairV.frame = CGRect(x: point.x, y: 0, width: 1, height: bounds.height)

        let colorText: String
        if let targetWindow, let debugger {
            isHidden = true
            let sample = debugger.sampleColor(at: point, in: targetWindow)
            isHidden = false
            latestColorHex = sample.hex
            colorText = sample.formattedText
        } else {
            colorText = "-"
        }

        if let anchor = rulerAnchorPoint {
            let dx = abs(point.x - anchor.x)
            let dy = abs(point.y - anchor.y)
            readoutLabel.text = String(
                format: "坐标:(%.0f, %.0f)  Δx:%.1f  Δy:%.1f pt\n取色: %@",
                point.x, point.y, dx, dy, colorText
            )
        } else {
            readoutLabel.text = String(
                format: "坐标:(%.0f, %.0f)（拖动十字准星测距/取色）\n取色: %@",
                point.x, point.y, colorText
            )
        }
    }

    @objc private func didTapAnchor() {
        rulerAnchorPoint = currentPoint
        anchorDot.center = currentPoint
        anchorDot.isHidden = false
        updateCrosshair(to: currentPoint)
    }

    @objc private func didTapCopyColor() {
        guard !latestColorHex.isEmpty else { return }
        UIPasteboard.general.string = latestColorHex
        Shell.hud.toast("已复制色值 \(latestColorHex)", style: .success)
    }

    @objc private func didTapClose() {
        debugger?.hideRulerOverlay()
    }
}
#endif
