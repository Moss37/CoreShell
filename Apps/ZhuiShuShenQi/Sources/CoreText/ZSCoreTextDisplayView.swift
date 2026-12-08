import CoreShell
import CoreText
import UIKit

/// 选区拖拽水滴光标手柄（替代原版 ZSTouchAnchorView，扩大热区并支持自定义强调色）
@MainActor
public final class ZSCoreTextSelectionHandle: UIView {
    public enum Side {
        case start
        case end
    }

    public let side: Side
    private let dotView = UIView()
    private let stemView = UIView()

    public init(side: Side, tintColor: UIColor = ZhuiShuPalette.brandRed) {
        self.side = side
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        dotView.backgroundColor = tintColor
        dotView.layer.cornerRadius = 5
        stemView.backgroundColor = tintColor
        addSubview(stemView)
        addSubview(dotView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func layoutSubviews() {
        super.layoutSubviews()
        let dotSize: CGFloat = 10
        let stemWidth: CGFloat = 2
        if side == .start {
            dotView.frame = CGRect(x: (bounds.width - dotSize) * 0.5, y: 0, width: dotSize, height: dotSize)
            stemView.frame = CGRect(x: (bounds.width - stemWidth) * 0.5, y: dotSize - 1, width: stemWidth, height: max(4, bounds.height - dotSize + 1))
        } else {
            stemView.frame = CGRect(x: (bounds.width - stemWidth) * 0.5, y: 0, width: stemWidth, height: max(4, bounds.height - dotSize + 1))
            dotView.frame = CGRect(x: (bounds.width - dotSize) * 0.5, y: bounds.height - dotSize, width: dotSize, height: dotSize)
        }
    }
}

/// 高性能 CoreText 富文本渲染与交互视图（完全重写原版 ZSDisplayView）
/// - 硬件级 CTFrameDraw 渲染 + 内嵌图片绘制 + 持久化划线高亮 + 活跃选区圆角底色
/// - O(L) 精确坐标命中测试（书籍 / 链接 / 图片）
/// - 长按划词 + 左右水滴手柄平滑拖拽（自动处理光标交叉反转）+ 悬浮操作条（复制 / 划线 / 朗读 / 取消）
@MainActor
public final class ZSCoreTextDisplayView: UIView {
    public private(set) var layout: ZSCoreTextLayout?
    public var isSelectionEnabled: Bool = true
    public var selectionFillColor: UIColor = ZhuiShuPalette.brandRed.withAlphaComponent(0.22)

    /// 持久化划线高亮区间
    public var highlights: [ZSCoreTextHighlight] = [] {
        didSet { setNeedsDisplay() }
    }

    /// 交互回调
    public var onTapBook: (@MainActor (ZSCoreTextBookToken) -> Void)?
    public var onTapLink: (@MainActor (ZSCoreTextLinkToken) -> Void)?
    public var onTapImage: (@MainActor (ZSCoreTextImageToken) -> Void)?
    public var onSelectionChanged: (@MainActor (NSRange, String) -> Void)?
    public var onCopySelection: (@MainActor (String) -> Void)?
    public var onHighlightSelection: (@MainActor (NSRange, String) -> Void)?
    public var onSpeakSelection: (@MainActor (String) -> Void)?

    public private(set) var selectedRange = NSRange(location: 0, length: 0)
    public var isSelecting: Bool { selectedRange.length > 0 }

    private var selectionRects: [CGRect] = []
    private var loadedImages: [String: UIImage] = [:]

    private let startHandle = ZSCoreTextSelectionHandle(side: .start)
    private let endHandle = ZSCoreTextSelectionHandle(side: .end)
    private let actionToolbar = UIStackView()

    private enum DraggingHandle {
        case none
        case start
        case end
    }

    private var draggingHandle: DraggingHandle = .none
    private var anchorCharacterIndex: Int = 0

    public override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        contentMode = .redraw

        startHandle.isHidden = true
        endHandle.isHidden = true
        addSubview(startHandle)
        addSubview(endHandle)

        setupActionToolbar()
        setupGestures()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 绑定排版结果并触发重绘
    public func applyLayout(_ newLayout: ZSCoreTextLayout) {
        clearSelection()
        layout = newLayout
        invalidateIntrinsicContentSize()
        setNeedsDisplay()
    }

    /// 异步图片下载完成后注入并局部重绘
    public func setImage(_ image: UIImage, forImageID id: String) {
        loadedImages[id] = image
        setNeedsDisplay()
    }

    /// 程序化高亮指定文本区间（例如听书当前朗读句）
    public func selectRange(_ range: NSRange, showToolbar: Bool = false) {
        guard let layout else { return }
        let clamped = NSIntersectionRange(range, NSRange(location: 0, length: layout.attributedText.length))
        selectedRange = clamped
        selectionRects = layout.selectionRects(for: clamped)
        updateHandlesAndToolbar(showToolbar: showToolbar && clamped.length > 0)
        setNeedsDisplay()
    }

    /// 清除当前选区与悬浮操作栏
    public func clearSelection() {
        selectedRange = NSRange(location: 0, length: 0)
        selectionRects = []
        draggingHandle = .none
        startHandle.isHidden = true
        endHandle.isHidden = true
        actionToolbar.isHidden = true
        setNeedsDisplay()
    }

    public override var intrinsicContentSize: CGSize {
        (layout?.contentSize).or(CGSize(width: UIView.noIntrinsicMetric, height: UIView.noIntrinsicMetric))
    }

    // MARK: - CoreText 绘制

    public override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext(), let layout else { return }

        // 1) 绘制持久化划线高亮（UIKit 坐标系）
        for highlight in highlights {
            let rects = layout.selectionRects(for: highlight.range)
            guard !rects.isEmpty else { continue }
            UIColor(shellHex: highlight.colorHex, alpha: 0.35).setFill()
            for r in rects {
                UIBezierPath(roundedRect: r.insetBy(dx: -1, dy: -1), cornerRadius: 3).fill()
            }
        }

        // 2) 绘制当前活跃选区背景
        if !selectionRects.isEmpty {
            selectionFillColor.setFill()
            for r in selectionRects {
                UIBezierPath(roundedRect: r.insetBy(dx: -1, dy: -1), cornerRadius: 3).fill()
            }
        }

        // 3) 翻转坐标系执行 CTFrameDraw
        context.saveGState()
        context.textMatrix = .identity
        context.translateBy(x: 0, y: layout.contentSize.height)
        context.scaleBy(x: 1.0, y: -1.0)
        CTFrameDraw(layout.ctFrame, context)
        context.restoreGState()

        // 4) 绘制内嵌图片（UIKit 坐标系，未加载时绘制优雅圆角占位）
        for token in layout.images {
            guard token.uiKitFrame.width > 1, token.uiKitFrame.height > 1 else { continue }
            if let img = loadedImages[token.id] {
                let clip = UIBezierPath(roundedRect: token.uiKitFrame, cornerRadius: 6)
                context.saveGState()
                clip.addClip()
                img.draw(in: token.uiKitFrame)
                context.restoreGState()
            } else {
                UIColor.secondarySystemFill.setFill()
                UIBezierPath(roundedRect: token.uiKitFrame, cornerRadius: 6).fill()
            }
        }
    }

    // MARK: - 手势与手柄拖拽

    private func setupGestures() {
        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        longPress.minimumPressDuration = 0.35
        addGestureRecognizer(longPress)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.cancelsTouchesInView = false
        addGestureRecognizer(tap)
    }

    private func setupActionToolbar() {
        actionToolbar.axis = .horizontal
        actionToolbar.spacing = 4
        actionToolbar.alignment = .fill
        actionToolbar.distribution = .fillEqually
        actionToolbar.backgroundColor = UIColor(white: 0.12, alpha: 0.94)
        actionToolbar.layer.cornerRadius = 8
        actionToolbar.isLayoutMarginsRelativeArrangement = true
        actionToolbar.layoutMargins = UIEdgeInsets(top: 6, left: 8, bottom: 6, right: 8)
        actionToolbar.isHidden = true

        let buttons: [(String, Selector)] = [
            ("复制", #selector(didTapCopy)),
            ("划线", #selector(didTapHighlight)),
            ("朗读", #selector(didTapSpeak)),
            ("取消", #selector(didTapCancelSelection))
        ]
        for (title, sel) in buttons {
            let btn = UIButton(type: .system)
            btn.setTitle(title, for: .normal)
            btn.setTitleColor(.white, for: .normal)
            btn.titleLabel?.font = .systemFont(ofSize: 13, weight: .medium)
            btn.addTarget(self, action: sel, for: .touchUpInside)
            actionToolbar.addArrangedSubview(btn)
        }
        addSubview(actionToolbar)
    }

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        let pt = gesture.location(in: self)
        if !actionToolbar.isHidden, actionToolbar.frame.contains(pt) {
            return
        }
        if isSelecting {
            clearSelection()
            return
        }
        guard let target = layout?.interactiveElement(at: pt) else { return }
        switch target {
        case let .book(book): onTapBook?(book)
        case let .link(link): onTapLink?(link)
        case let .image(img): onTapImage?(img)
        }
    }

    @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard isSelectionEnabled, let layout else { return }
        let pt = gesture.location(in: self)

        switch gesture.state {
        case .began:
            guard let charIdx = layout.characterIndex(at: pt) else { return }
            anchorCharacterIndex = charIdx
            let initialRange = layout.wordRange(around: charIdx)
            selectedRange = initialRange
            selectionRects = layout.selectionRects(for: initialRange)
            updateHandlesAndToolbar(showToolbar: false)
            setNeedsDisplay()
            let generator = UIImpactFeedbackGenerator(style: .light)
            generator.impactOccurred()

        case .changed:
            guard let currentIdx = layout.characterIndex(at: pt) else { return }
            let start = min(anchorCharacterIndex, currentIdx)
            let end = max(anchorCharacterIndex, currentIdx)
            let newRange = NSRange(location: start, length: max(1, end - start + 1))
            selectedRange = newRange
            selectionRects = layout.selectionRects(for: newRange)
            updateHandlesAndToolbar(showToolbar: false)
            setNeedsDisplay()

        case .ended:
            updateHandlesAndToolbar(showToolbar: isSelecting)
            if isSelecting {
                onSelectionChanged?(selectedRange, layout.substring(for: selectedRange))
            }

        default:
            break
        }
    }

    public override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard isSelectionEnabled, isSelecting, let pt = touches.first?.location(in: self) else {
            super.touchesBegan(touches, with: event)
            return
        }
        if !endHandle.isHidden, endHandle.frame.insetBy(dx: -24, dy: -24).contains(pt) {
            draggingHandle = .end
            anchorCharacterIndex = selectedRange.location
            actionToolbar.isHidden = true
            return
        }
        if !startHandle.isHidden, startHandle.frame.insetBy(dx: -24, dy: -24).contains(pt) {
            draggingHandle = .start
            anchorCharacterIndex = max(0, selectedRange.location + selectedRange.length - 1)
            actionToolbar.isHidden = true
            return
        }
        super.touchesBegan(touches, with: event)
    }

    public override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard draggingHandle != .none, let layout, let pt = touches.first?.location(in: self) else {
            super.touchesMoved(touches, with: event)
            return
        }
        guard let idx = layout.characterIndex(at: pt) else { return }
        let start = min(anchorCharacterIndex, idx)
        let end = max(anchorCharacterIndex, idx)
        selectedRange = NSRange(location: start, length: max(1, end - start + 1))
        selectionRects = layout.selectionRects(for: selectedRange)
        updateHandlesAndToolbar(showToolbar: false)
        setNeedsDisplay()
    }

    public override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        if draggingHandle != .none {
            draggingHandle = .none
            updateHandlesAndToolbar(showToolbar: isSelecting)
            if let layout, isSelecting {
                onSelectionChanged?(selectedRange, layout.substring(for: selectedRange))
            }
            return
        }
        super.touchesEnded(touches, with: event)
    }

    private func updateHandlesAndToolbar(showToolbar: Bool) {
        guard let firstRect = selectionRects.first, let lastRect = selectionRects.last else {
            startHandle.isHidden = true
            endHandle.isHidden = true
            actionToolbar.isHidden = true
            return
        }
        startHandle.isHidden = false
        endHandle.isHidden = false
        startHandle.frame = CGRect(x: firstRect.minX - 6, y: firstRect.minY - 8, width: 12, height: firstRect.height + 10)
        endHandle.frame = CGRect(x: lastRect.maxX - 6, y: lastRect.minY - 2, width: 12, height: lastRect.height + 10)

        guard showToolbar else {
            actionToolbar.isHidden = true
            return
        }
        let barWidth: CGFloat = 220
        let barHeight: CGFloat = 36
        let centerX = (firstRect.midX).clamped(to: (barWidth * 0.5 + 8)...max(barWidth * 0.5 + 8, bounds.width - barWidth * 0.5 - 8))
        let preferredY = firstRect.minY - barHeight - 12
        let barY = preferredY >= 4 ? preferredY : (lastRect.maxY + 12)
        actionToolbar.frame = CGRect(x: centerX - barWidth * 0.5, y: barY, width: barWidth, height: barHeight)
        actionToolbar.isHidden = false
        bringSubviewToFront(actionToolbar)
    }

    // MARK: - 选区菜单事件

    @objc private func didTapCopy() {
        guard let layout else { return }
        let text = layout.substring(for: selectedRange)
        UIPasteboard.general.string = text
        onCopySelection?(text)
        clearSelection()
    }

    @objc private func didTapHighlight() {
        guard let layout else { return }
        let range = selectedRange
        let text = layout.substring(for: range)
        highlights.append(ZSCoreTextHighlight(range: range))
        onHighlightSelection?(range, text)
        clearSelection()
    }

    @objc private func didTapSpeak() {
        guard let layout else { return }
        let text = layout.substring(for: selectedRange)
        onSpeakSelection?(text)
        clearSelection()
    }

    @objc private func didTapCancelSelection() {
        clearSelection()
    }
}
