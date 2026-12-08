#if DEBUG
import UIKit

/// 仿 FLEX 悬浮交互式视图调试覆盖层
/// - 顶部可拖动悬浮工具条：select（点选）/ move（拖拽改坐标）/ views（层级树）/ 线框 / 标尺 / 关闭
/// - 选中视图自动绘制边框 + 到父视图的四边距离标尺线与 pt 数值
/// - 底部选中视图简介条：点击直接弹出对象属性实时编辑器（ShellFLEXObjectExplorerViewController）
@MainActor
public final class ShellFLEXExplorerOverlay: UIView {
    public enum Mode: Equatable, Sendable {
        case select
        case move
        case passthrough
    }

    private weak var targetWindow: UIWindow?
    private weak var debugger: ShellViewDebugger?

    public private(set) var mode: Mode = .select
    public private(set) weak var selectedView: UIView?
    public private(set) var viewsAtSelectedPoint: [UIView] = []
    private var savedOriginalFrame: CGRect?

    // 视觉高亮与父级四边间距指示器
    private let selectedBox = UIView()
    private let superviewBox = UIView()
    private let spacingLayer = CAShapeLayer()
    private let topDistLabel = UILabel()
    private let leftDistLabel = UILabel()
    private let bottomDistLabel = UILabel()
    private let rightDistLabel = UILabel()

    // 仿 FLEX 可拖拽悬浮工具条 + 选中视图详情条
    private let toolbarContainer = UIView()
    private let buttonRow = UIStackView()
    private let selectButton = UIButton(type: .system)
    private let moveButton = UIButton(type: .system)
    private let viewsButton = UIButton(type: .system)
    private let wireframeButton = UIButton(type: .system)
    private let rulerButton = UIButton(type: .system)
    private let closeButton = UIButton(type: .system)

    private let detailBar = UIButton(type: .system)
    private let undoMoveButton = UIButton(type: .system)

    private var toolbarTopConstraint: NSLayoutConstraint?
    private var moveDragStartPoint: CGPoint = .zero
    private var moveDragStartOrigin: CGPoint = .zero

    public init(targetWindow: UIWindow, debugger: ShellViewDebugger) {
        self.targetWindow = targetWindow
        self.debugger = debugger
        super.init(frame: targetWindow.bounds)
        setupUI()
        updateModeButtons()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: - Hit Testing（透传模式下仅拦截悬浮工具条，不阻断原 App 操作）

    public override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if toolbarContainer.frame.contains(point) {
            return super.hitTest(point, with: event)
        }
        if mode == .passthrough {
            return nil
        }
        return super.hitTest(point, with: event)
    }

    // MARK: - 公开状态更新接口

    public func select(view: UIView, overlappingViews: [UIView]? = nil) {
        selectedView = view
        savedOriginalFrame = view.frame
        if let overlappingViews {
            viewsAtSelectedPoint = overlappingViews
        }
        refreshSelectionVisuals()
    }

    public func refreshSelectionVisuals() {
        guard let view = selectedView, view.window != nil else {
            selectedBox.isHidden = true
            superviewBox.isHidden = true
            spacingLayer.path = nil
            hideDistanceLabels()
            detailBar.isHidden = true
            undoMoveButton.isHidden = true
            return
        }

        let rect = view.convert(view.bounds, to: self)
        selectedBox.frame = rect
        selectedBox.isHidden = false

        if let parent = view.superview {
            let parentRect = parent.convert(parent.bounds, to: self)
            superviewBox.frame = parentRect
            superviewBox.isHidden = false
            drawSpacingGuides(childRect: rect, parentRect: parentRect)
        } else {
            superviewBox.isHidden = true
            spacingLayer.path = nil
            hideDistanceLabels()
        }

        let clsName = String(describing: type(of: view))
        let f = view.frame
        let summary = String(format: "%@ (%.0f, %.0f, %.0f×%.0f)  详情 ›", clsName, f.origin.x, f.origin.y, f.width, f.height)
        detailBar.setTitle(summary, for: .normal)
        detailBar.isHidden = false
        undoMoveButton.isHidden = (mode != .move)
    }

    public func setMode(_ newMode: Mode) {
        mode = newMode
        updateModeButtons()
        refreshSelectionVisuals()
    }

    // MARK: - UI 搭建

    private func setupUI() {
        backgroundColor = .clear

        superviewBox.isUserInteractionEnabled = false
        superviewBox.layer.borderColor = UIColor.systemOrange.withAlphaComponent(0.75).cgColor
        superviewBox.layer.borderWidth = 1
        superviewBox.layer.lineDashPatternIfAvailable()
        superviewBox.isHidden = true
        addSubview(superviewBox)

        selectedBox.isUserInteractionEnabled = false
        selectedBox.backgroundColor = UIColor.systemBlue.withAlphaComponent(0.16)
        selectedBox.layer.borderColor = UIColor.systemBlue.cgColor
        selectedBox.layer.borderWidth = 1.5
        selectedBox.isHidden = true
        addSubview(selectedBox)

        spacingLayer.strokeColor = UIColor.systemRed.cgColor
        spacingLayer.lineWidth = 1.0
        spacingLayer.lineDashPattern = [3, 2]
        spacingLayer.fillColor = nil
        layer.addSublayer(spacingLayer)

        for label in [topDistLabel, leftDistLabel, bottomDistLabel, rightDistLabel] {
            label.font = .monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
            label.textColor = .white
            label.backgroundColor = UIColor.systemRed.withAlphaComponent(0.88)
            label.textAlignment = .center
            label.layer.cornerRadius = 3
            label.layer.masksToBounds = true
            label.isHidden = true
            label.isUserInteractionEnabled = false
            addSubview(label)
        }

        // 悬浮工具条容器（支持上下拖拽挪位）
        toolbarContainer.backgroundColor = UIColor.systemBackground.withAlphaComponent(0.96)
        toolbarContainer.layer.cornerRadius = 12
        toolbarContainer.layer.shadowColor = UIColor.black.cgColor
        toolbarContainer.layer.shadowOpacity = 0.22
        toolbarContainer.layer.shadowOffset = CGSize(width: 0, height: 3)
        toolbarContainer.layer.shadowRadius = 8
        toolbarContainer.layer.borderWidth = 0.5
        toolbarContainer.layer.borderColor = UIColor.separator.cgColor
        toolbarContainer.translatesAutoresizingMaskIntoConstraints = false

        configureToolbarButton(selectButton, title: "select", systemImage: "hand.point.up.left", action: #selector(didTapSelectMode))
        configureToolbarButton(moveButton, title: "move", systemImage: "arrow.up.and.down.and.arrow.left.and.right", action: #selector(didTapMoveMode))
        configureToolbarButton(viewsButton, title: "views", systemImage: "square.3.layers.3d", action: #selector(didTapViewsHierarchy))
        configureToolbarButton(wireframeButton, title: "线框", systemImage: "square.dashed", action: #selector(didTapWireframe))
        configureToolbarButton(rulerButton, title: "标尺", systemImage: "ruler", action: #selector(didTapRuler))
        configureToolbarButton(closeButton, title: "关闭", systemImage: "xmark.circle", action: #selector(didTapClose))
        closeButton.tintColor = .systemRed

        buttonRow.axis = .horizontal
        buttonRow.distribution = .fillEqually
        buttonRow.spacing = 2
        for btn in [selectButton, moveButton, viewsButton, wireframeButton, rulerButton, closeButton] {
            buttonRow.addArrangedSubview(btn)
        }

        var detailCfg = UIButton.Configuration.filled()
        detailCfg.baseBackgroundColor = UIColor.secondarySystemBackground
        detailCfg.baseForegroundColor = .label
        detailCfg.cornerStyle = .small
        detailCfg.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 8, bottom: 5, trailing: 8)
        detailCfg.titleLineBreakMode = .byTruncatingMiddle
        detailCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = UIFont.monospacedSystemFont(ofSize: 11, weight: .medium)
            return out
        }
        detailBar.configuration = detailCfg
        detailBar.contentHorizontalAlignment = .left
        detailBar.isHidden = true
        detailBar.addTarget(self, action: #selector(didTapInspectSelected), for: .touchUpInside)

        undoMoveButton.setTitle("撤销移动 (还原原 Frame)", for: .normal)
        undoMoveButton.titleLabel?.font = .systemFont(ofSize: 11, weight: .semibold)
        undoMoveButton.setTitleColor(.systemOrange, for: .normal)
        undoMoveButton.isHidden = true
        undoMoveButton.addTarget(self, action: #selector(didTapUndoMove), for: .touchUpInside)

        let stack = ShellStack(axis: .vertical, spacing: 6, alignment: .fill)
            .add([buttonRow, detailBar, undoMoveButton])
        toolbarContainer.addSubview(stack)
        stack.shell.pinEdges(to: toolbarContainer, inset: 8)
        addSubview(toolbarContainer)

        let topConstraint = toolbarContainer.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: 8)
        toolbarTopConstraint = topConstraint
        NSLayoutConstraint.activate([
            topConstraint,
            toolbarContainer.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            toolbarContainer.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10)
        ])

        // 拖动工具条自身上下挪位
        let toolbarPan = UIPanGestureRecognizer(target: self, action: #selector(handleToolbarDrag(_:)))
        toolbarContainer.addGestureRecognizer(toolbarPan)

        // 画布点击选视图 / 拖拽移动视图
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleCanvasTap(_:)))
        tap.cancelsTouchesInView = false
        addGestureRecognizer(tap)

        let movePan = UIPanGestureRecognizer(target: self, action: #selector(handleViewMovePan(_:)))
        movePan.cancelsTouchesInView = false
        addGestureRecognizer(movePan)
    }

    private func configureToolbarButton(_ button: UIButton, title: String, systemImage: String, action: Selector) {
        var config = UIButton.Configuration.plain()
        config.title = title
        config.image = UIImage(systemName: systemImage)
        config.imagePlacement = .top
        config.imagePadding = 2
        config.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 2, bottom: 4, trailing: 2)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = UIFont.systemFont(ofSize: 10, weight: .medium)
            return out
        }
        button.configuration = config
        button.addTarget(self, action: action, for: .touchUpInside)
    }

    private func updateModeButtons() {
        selectButton.tintColor = (mode == .select) ? .systemBlue : .secondaryLabel
        moveButton.tintColor = (mode == .move) ? .systemOrange : .secondaryLabel
        let wireOn = (debugger?.isWireframeEnabled).orFalse
        wireframeButton.tintColor = wireOn ? .systemGreen : .secondaryLabel
        viewsButton.tintColor = .label
        rulerButton.tintColor = .label
    }

    // MARK: - 间距标尺绘制

    private func drawSpacingGuides(childRect: CGRect, parentRect: CGRect) {
        let path = UIBezierPath()
        let midX = childRect.midX
        let midY = childRect.midY

        let topDist = max(0, childRect.minY - parentRect.minY)
        let leftDist = max(0, childRect.minX - parentRect.minX)
        let bottomDist = max(0, parentRect.maxY - childRect.maxY)
        let rightDist = max(0, parentRect.maxX - childRect.maxX)

        if topDist > 1 {
            path.move(to: CGPoint(x: midX, y: parentRect.minY))
            path.addLine(to: CGPoint(x: midX, y: childRect.minY))
            placeDistLabel(topDistLabel, value: topDist, center: CGPoint(x: midX, y: (parentRect.minY + childRect.minY) * 0.5))
        } else {
            topDistLabel.isHidden = true
        }

        if bottomDist > 1 {
            path.move(to: CGPoint(x: midX, y: childRect.maxY))
            path.addLine(to: CGPoint(x: midX, y: parentRect.maxY))
            placeDistLabel(bottomDistLabel, value: bottomDist, center: CGPoint(x: midX, y: (childRect.maxY + parentRect.maxY) * 0.5))
        } else {
            bottomDistLabel.isHidden = true
        }

        if leftDist > 1 {
            path.move(to: CGPoint(x: parentRect.minX, y: midY))
            path.addLine(to: CGPoint(x: childRect.minX, y: midY))
            placeDistLabel(leftDistLabel, value: leftDist, center: CGPoint(x: (parentRect.minX + childRect.minX) * 0.5, y: midY))
        } else {
            leftDistLabel.isHidden = true
        }

        if rightDist > 1 {
            path.move(to: CGPoint(x: childRect.maxX, y: midY))
            path.addLine(to: CGPoint(x: parentRect.maxX, y: midY))
            placeDistLabel(rightDistLabel, value: rightDist, center: CGPoint(x: (childRect.maxX + parentRect.maxX) * 0.5, y: midY))
        } else {
            rightDistLabel.isHidden = true
        }

        spacingLayer.path = path.cgPath
    }

    private func placeDistLabel(_ label: UILabel, value: CGFloat, center: CGPoint) {
        label.text = String(format: "%.0f", value)
        label.sizeToFit()
        let size = CGSize(width: label.bounds.width + 6, height: label.bounds.height + 2)
        label.frame = CGRect(x: center.x - size.width * 0.5, y: center.y - size.height * 0.5, width: size.width, height: size.height)
        label.isHidden = false
    }

    private func hideDistanceLabels() {
        for label in [topDistLabel, leftDistLabel, bottomDistLabel, rightDistLabel] {
            label.isHidden = true
        }
    }

    // MARK: - 手势交互

    @objc private func handleToolbarDrag(_ gesture: UIPanGestureRecognizer) {
        guard let topConstraint = toolbarTopConstraint else { return }
        let translation = gesture.translation(in: self)
        let maxTop = max(20, bounds.height - safeAreaInsets.top - safeAreaInsets.bottom - toolbarContainer.bounds.height - 16)
        topConstraint.constant = (topConstraint.constant + translation.y).clamped(to: 4...maxTop)
        gesture.setTranslation(.zero, in: self)
    }

    @objc private func handleCanvasTap(_ gesture: UITapGestureRecognizer) {
        let point = gesture.location(in: self)
        if toolbarContainer.frame.contains(point) { return }
        guard mode == .select || mode == .move, let targetWindow else { return }

        let allMatches = collectViews(at: point, in: targetWindow)
        if let deepest = allMatches.last {
            select(view: deepest, overlappingViews: allMatches)
        }
    }

    @objc private func handleViewMovePan(_ gesture: UIPanGestureRecognizer) {
        guard mode == .move, let view = selectedView else { return }
        let point = gesture.location(in: self)
        if toolbarContainer.frame.contains(point) && gesture.state == .began { return }

        switch gesture.state {
        case .began:
            moveDragStartPoint = point
            moveDragStartOrigin = view.frame.origin
            if savedOriginalFrame == nil {
                savedOriginalFrame = view.frame
            }
        case .changed:
            let dx = point.x - moveDragStartPoint.x
            let dy = point.y - moveDragStartPoint.y
            var frame = view.frame
            frame.origin = CGPoint(x: (moveDragStartOrigin.x + dx).rounded(), y: (moveDragStartOrigin.y + dy).rounded())
            view.frame = frame
            refreshSelectionVisuals()
        default:
            break
        }
    }

    /// 收集命中指定坐标的所有可见视图（从根到最深叶节点有序排列，供 FLEX 重叠视图筛选）
    public func collectViews(at point: CGPoint, in container: UIView) -> [UIView] {
        var result: [UIView] = []
        collectViewsRecursive(at: point, in: container, into: &result)
        return result
    }

    private func collectViewsRecursive(at point: CGPoint, in container: UIView, into result: inout [UIView]) {
        for subview in container.subviews {
            if subview === self || subview is ShellScreenRulerOverlay || subview is ShellDebugFloatingButton { continue }
            if subview.isHidden || subview.alpha < 0.01 { continue }
            let localPoint = container.convert(point, to: subview)
            if subview.bounds.contains(localPoint) {
                result.append(subview)
                collectViewsRecursive(at: localPoint, in: subview, into: &result)
            }
        }
    }

    // MARK: - 工具条按钮事件

    @objc private func didTapSelectMode() {
        setMode(mode == .select ? .passthrough : .select)
        if mode == .passthrough {
            Shell.hud.toast("透传模式：可正常操作页面，再点 select 恢复选视图", style: .info)
        }
    }

    @objc private func didTapMoveMode() {
        guard selectedView != nil else {
            Shell.hud.toast("请先在 select 模式点击选中一个视图", style: .warning)
            return
        }
        setMode(mode == .move ? .select : .move)
        if mode == .move {
            Shell.hud.toast("拖拽屏幕可实时移动选中视图位置", style: .info)
        }
    }

    @objc private func didTapUndoMove() {
        guard let view = selectedView, let orig = savedOriginalFrame else { return }
        view.frame = orig
        refreshSelectionVisuals()
        Shell.hud.toast("已还原原始 Frame", style: .success)
    }

    @objc private func didTapViewsHierarchy() {
        guard let targetWindow, let presenter = UIApplication.shellTopViewController else { return }
        let hierarchyVC = ShellFLEXHierarchyViewController(
            rootView: targetWindow,
            overlappingViews: viewsAtSelectedPoint,
            selectedView: selectedView
        ) { [weak self] picked in
            self?.select(view: picked)
        }
        let nav = UINavigationController(rootViewController: hierarchyVC)
        nav.modalPresentationStyle = .pageSheet
        presenter.present(nav, animated: true)
    }

    @objc private func didTapInspectSelected() {
        guard let view = selectedView, let presenter = UIApplication.shellTopViewController else { return }
        let explorer = ShellFLEXObjectExplorerViewController(object: view) { [weak self] in
            self?.refreshSelectionVisuals()
        }
        let nav = UINavigationController(rootViewController: explorer)
        nav.modalPresentationStyle = .pageSheet
        presenter.present(nav, animated: true)
    }

    @objc private func didTapWireframe() {
        guard let debugger else { return }
        debugger.setWireframeEnabled(!debugger.isWireframeEnabled, in: targetWindow)
        updateModeButtons()
    }

    @objc private func didTapRuler() {
        debugger?.showRulerOverlay(in: targetWindow)
    }

    @objc private func didTapClose() {
        debugger?.hideFLEXExplorer()
    }
}

private extension CALayer {
    func lineDashPatternIfAvailable() {
        // 占位辅助，保持 CALayer 扩展整洁
    }
}
#endif
