import CoreShell
import Foundation
import UIKit

// MARK: - 1. ShellBottomSheetController（高颜值自适应半屏浮层）

@MainActor
public final class ShellBottomSheetController: UIViewController {
    private let contentController: UIViewController
    private let preferredHeight: CGFloat

    public init(contentViewController: UIViewController, preferredHeight: CGFloat = 420) {
        self.contentController = contentViewController
        self.preferredHeight = max(220, preferredHeight)
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .pageSheet
        if let sheet = sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
            sheet.preferredCornerRadius = 20
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ShellColor.bgCanvas.uiColor
        addChild(contentController)
        view.addSubview(contentController.view)
        contentController.view.shell.pinEdges(to: view)
        contentController.didMove(toParent: self)
    }
}

// MARK: - 2. ShellSKUPickerSheet（多规格 SKU 库存联动选择器）

public struct ShellSKUVariant: Equatable, Sendable {
    public let skuID: String
    /// 如 ["颜色": "曜石黑", "容量": "256GB"]
    public let attributes: [String: String]
    public let priceYuan: Double
    public let stock: Int

    public init(skuID: String, attributes: [String: String], priceYuan: Double, stock: Int) {
        self.skuID = skuID
        self.attributes = attributes
        self.priceYuan = priceYuan
        self.stock = max(0, stock)
    }
}

/// SKU 多维规格库存联动引擎（纯逻辑可单测，驱动 UI 缺货置灰与价格匹配）
public struct ShellSKUMatrixEngine: Sendable {
    public let dimensions: [String]
    public let variants: [ShellSKUVariant]

    public init(dimensions: [String], variants: [ShellSKUVariant]) {
        self.dimensions = dimensions
        self.variants = variants
    }

    /// 判断在当前已选规格下，某个维度的候选值是否仍有库存组合可选
    public func isOptionAvailable(dimension: String, value: String, currentSelection: [String: String]) -> Bool {
        var candidate = currentSelection
        candidate[dimension] = value
        return variants.contains { variant in
            guard variant.stock > 0 else { return false }
            return candidate.allSatisfy { k, v in variant.attributes[k] == v }
        }
    }

    public func matchedVariant(for selection: [String: String]) -> ShellSKUVariant? {
        guard selection.count == dimensions.count else { return nil }
        return variants.first { variant in
            variant.stock > 0 && dimensions.allSatisfy { variant.attributes[$0] == selection[$0] }
        }
    }
}

@MainActor
public final class ShellSKUPickerViewController: UIViewController {
    private let engine: ShellSKUMatrixEngine
    private let priceLabel = ShellLabel(style: .title1, color: .statusError)
    private let stockLabel = ShellLabel(style: .caption, color: .textSecondary)
    private let scroll = ShellScrollStack(spacing: ShellMetrics.md)
    public private(set) var selection: [String: String] = [:]
    public var onConfirm: (@MainActor (ShellSKUVariant) -> Void)?

    public init(engine: ShellSKUMatrixEngine) {
        self.engine = engine
        super.init(nibName: nil, bundle: nil)
        title = "选择商品规格"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ShellColor.bgCanvas.uiColor
        view.addSubview(scroll)
        scroll.shell.pinEdges(to: view.safeAreaLayoutGuide)
        rebuildUI()
    }

    private func rebuildUI() {
        scroll.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if let matched = engine.matchedVariant(for: selection) {
            priceLabel.text = String(format: "¥ %.2f", matched.priceYuan)
            stockLabel.text = "库存：\(matched.stock) 件 · SKU: \(matched.skuID)"
        } else {
            let minPrice = engine.variants.map(\.priceYuan).min() ?? 0
            priceLabel.text = String(format: "¥ %.2f 起", minPrice)
            stockLabel.text = "请选择完整规格"
        }
        scroll.add(priceLabel)
        scroll.add(stockLabel)

        for dim in engine.dimensions {
            let dimTitle = ShellLabel(style: .title2, color: .textPrimary)
            dimTitle.text = dim
            scroll.add(dimTitle)

            let options = Array(Set(engine.variants.compactMap { $0.attributes[dim] })).sorted()
            let row = ShellTagFlowView()
            row.setTags(options, selected: selection[dim].map { [$0] } ?? [])
            row.disabledTags = Set(options.filter {
                !engine.isOptionAvailable(dimension: dim, value: $0, currentSelection: selection)
            })
            row.onSelectionChange = { [weak self] picked in
                guard let self else { return }
                self.selection[dim] = picked.first
                self.rebuildUI()
            }
            scroll.add(row)
        }

        let confirmBtn = ShellButton("确认规格", variant: .primary)
        confirmBtn.onTap { [weak self] in
            guard let self, let matched = self.engine.matchedVariant(for: self.selection) else {
                Shell.hud.toast("请先选择有货的完整规格", style: .warning)
                return
            }
            self.onConfirm?(matched)
            self.dismiss(animated: true)
        }
        scroll.add(confirmBtn)
    }
}

// MARK: - 3. ShellOTPCodeInputView（短信验证码 / 6 位密码框）

@MainActor
public final class ShellOTPCodeInputView: UIView, UITextFieldDelegate {
    public let length: Int
    public private(set) var code: String = ""
    public var onComplete: (@MainActor (String) -> Void)?

    private let hiddenField = UITextField()
    private var boxes: [UILabel] = []

    public init(length: Int = 6) {
        self.length = max(4, min(8, length))
        super.init(frame: .zero)
        setupUI()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setupUI() {
        hiddenField.keyboardType = .numberPad
        hiddenField.textContentType = .oneTimeCode
        hiddenField.delegate = self
        hiddenField.alpha = 0.01
        hiddenField.addTarget(self, action: #selector(textDidChange), for: .editingChanged)
        addSubview(hiddenField)
        hiddenField.shell.pinEdges(to: self)

        let stack = UIStackView()
        stack.axis = .horizontal
        stack.spacing = 8
        stack.distribution = .fillEqually
        stack.isUserInteractionEnabled = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        stack.shell.pinEdges(to: self)

        for _ in 0..<length {
            let box = UILabel()
            box.textAlignment = .center
            box.font = .monospacedDigitSystemFont(ofSize: 22, weight: .bold)
            box.textColor = ShellColor.textPrimary.uiColor
            box.backgroundColor = ShellColor.bgSurface.uiColor
            box.layer.cornerRadius = ShellMetrics.radiusSm
            box.layer.borderWidth = 1.5
            box.layer.borderColor = ShellColor.divider.uiColor.cgColor
            box.clipsToBounds = true
            stack.addArrangedSubview(box)
            boxes.append(box)
        }
        heightAnchor.constraint(equalToConstant: 52).isActive = true

        let tap = UITapGestureRecognizer(target: self, action: #selector(focusInput))
        addGestureRecognizer(tap)
    }

    @objc public func focusInput() {
        hiddenField.becomeFirstResponder()
    }

    public func setCode(_ raw: String) {
        let digits = String(raw.filter(\.isNumber).prefix(length))
        code = digits
        hiddenField.text = digits
        renderBoxes()
        if digits.count == length {
            onComplete?(digits)
        }
    }

    public func triggerErrorShake() {
        ShellHaptics.trigger(.error)
        let anim = CAKeyframeAnimation(keyPath: "transform.translation.x")
        anim.values = [-8, 8, -6, 6, -3, 3, 0]
        anim.duration = 0.35
        layer.add(anim, forKey: "shake")
    }

    @objc private func textDidChange() {
        setCode(hiddenField.text ?? "")
    }

    private func renderBoxes() {
        let chars = Array(code)
        for (idx, box) in boxes.enumerated() {
            if idx < chars.count {
                box.text = String(chars[idx])
                box.layer.borderColor = ShellColor.brandPrimary.uiColor.cgColor
            } else {
                box.text = nil
                box.layer.borderColor = (idx == chars.count ? ShellColor.brandPrimary : ShellColor.divider).uiColor.cgColor
            }
        }
    }
}

// MARK: - 4. ShellCountdownButton（跨退后台精准时间戳倒计时按钮）

@MainActor
public final class ShellCountdownButton: UIButton {
    private let idleTitle: String
    private let clock: any ShellClock
    private var deadline: Date?
    private nonisolated(unsafe) var tickTask: Task<Void, Never>?

    public var isCountingDown: Bool { remainingSeconds > 0 }
    public var remainingSeconds: Int {
        guard let deadline else { return 0 }
        return max(0, Int(ceil(deadline.timeIntervalSince(clock.now))))
    }

    public init(idleTitle: String = "获取验证码", clock: any ShellClock = SystemShellClock()) {
        self.idleTitle = idleTitle
        self.clock = clock
        super.init(frame: .zero)
        setTitle(idleTitle, for: .normal)
        titleLabel?.font = .monospacedDigitSystemFont(ofSize: 14, weight: .medium)
        setTitleColor(ShellColor.brandPrimary.uiColor, for: .normal)
        setTitleColor(ShellColor.textSecondary.uiColor, for: .disabled)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        tickTask?.cancel()
    }

    public func start(seconds: Int) {
        deadline = clock.now.addingTimeInterval(TimeInterval(max(1, seconds)))
        refreshDisplay()
        tickTask?.cancel()
        tickTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled, self.remainingSeconds > 0 {
                try? await Task.sleep(nanoseconds: 500_000_000)
                self.refreshDisplay()
            }
        }
    }

    public func reset() {
        tickTask?.cancel()
        tickTask = nil
        deadline = nil
        refreshDisplay()
    }

    private func refreshDisplay() {
        let left = remainingSeconds
        if left > 0 {
            isEnabled = false
            setTitle("\(left)s 后重发", for: .normal)
        } else {
            isEnabled = true
            setTitle(idleTitle, for: .normal)
        }
    }
}

// MARK: - 5. ShellRatingStarView & ShellTagFlowView（星级评分与流式标签）

@MainActor
public final class ShellRatingStarView: UIView {
    public private(set) var rating: Double = 5.0
    public var onRatingChange: (@MainActor (Double) -> Void)?
    private var starViews: [UIImageView] = []

    public override init(frame: CGRect) {
        super.init(frame: frame)
        let stack = UIStackView()
        stack.axis = .horizontal
        stack.spacing = 6
        stack.distribution = .fillEqually
        addSubview(stack)
        stack.shell.pinEdges(to: self)

        for idx in 1...5 {
            let iv = UIImageView()
            iv.contentMode = .scaleAspectFit
            iv.tintColor = ShellColor.statusWarning.uiColor
            iv.tag = idx
            iv.isUserInteractionEnabled = true
            iv.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleStarTap(_:))))
            stack.addArrangedSubview(iv)
            starViews.append(iv)
        }
        heightAnchor.constraint(equalToConstant: 28).isActive = true
        setRating(5.0)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public func setRating(_ value: Double) {
        rating = max(0, min(5, (value * 2).rounded() / 2))
        for (idx, iv) in starViews.enumerated() {
            let threshold = Double(idx + 1)
            if rating >= threshold {
                iv.image = UIImage(systemName: "star.fill")
            } else if rating >= threshold - 0.5 {
                iv.image = UIImage(systemName: "star.leadinghalf.filled")
            } else {
                iv.image = UIImage(systemName: "star")
            }
        }
    }

    @objc private func handleStarTap(_ gesture: UITapGestureRecognizer) {
        guard let tag = gesture.view?.tag else { return }
        ShellHaptics.trigger(.selection)
        setRating(Double(tag))
        onRatingChange?(rating)
    }
}

@MainActor
public final class ShellTagFlowView: UIView {
    public var allowsMultipleSelection: Bool = false
    public var horizontalSpacing: CGFloat = 8 { didSet { setNeedsLayout() } }
    public var verticalSpacing: CGFloat = 8 { didSet { setNeedsLayout() } }
    public var disabledTags: Set<String> = [] { didSet { renderTags() } }
    public private(set) var tags: [String] = []
    public private(set) var selectedTags: Set<String> = []
    public var onSelectionChange: (@MainActor ([String]) -> Void)?

    private var tagButtons: [UIButton] = []
    private var cachedHeight: CGFloat = 32

    public override init(frame: CGRect) {
        super.init(frame: frame)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: cachedHeight)
    }

    public func setTags(_ items: [String], selected: [String] = []) {
        tags = items
        selectedTags = Set(selected)
        renderTags()
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        let maxWidth = bounds.width > 0 ? bounds.width : 320
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0

        for btn in tagButtons {
            let size = btn.sizeThatFits(CGSize(width: maxWidth, height: .greatestFiniteMagnitude))
            let itemW = min(maxWidth, max(40, size.width))
            let itemH = max(28, size.height)
            if x > 0 && x + itemW > maxWidth {
                x = 0
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            btn.frame = CGRect(x: x, y: y, width: itemW, height: itemH)
            x += itemW + horizontalSpacing
            rowHeight = max(rowHeight, itemH)
        }

        let totalHeight = tagButtons.isEmpty ? 0 : (y + rowHeight)
        if abs(cachedHeight - totalHeight) > 0.5 {
            cachedHeight = totalHeight
            invalidateIntrinsicContentSize()
        }
    }

    private func renderTags() {
        tagButtons.forEach { $0.removeFromSuperview() }
        tagButtons.removeAll()
        for tag in tags {
            var config = UIButton.Configuration.filled()
            config.title = tag
            config.cornerStyle = .capsule
            config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12)
            config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var out = incoming
                out.font = ShellFont.caption.uiFont
                return out
            }
            let isDisabled = disabledTags.contains(tag)
            let isSelected = selectedTags.contains(tag)
            config.baseBackgroundColor = isSelected ? ShellColor.brandPrimary.uiColor : ShellColor.bgSurface.uiColor
            config.baseForegroundColor = isDisabled
                ? ShellColor.divider.uiColor
                : (isSelected ? ShellColor.textOnBrand.uiColor : ShellColor.textPrimary.uiColor)

            let btn = UIButton(configuration: config)
            btn.isEnabled = !isDisabled
            btn.addAction(UIAction { [weak self] _ in
                self?.toggle(tag: tag)
            }, for: .touchUpInside)
            addSubview(btn)
            tagButtons.append(btn)
        }
        setNeedsLayout()
        layoutIfNeeded()
    }

    private func toggle(tag: String) {
        guard !disabledTags.contains(tag) else { return }
        ShellHaptics.trigger(.selection)
        if allowsMultipleSelection {
            if selectedTags.contains(tag) {
                selectedTags.remove(tag)
            } else {
                selectedTags.insert(tag)
            }
        } else {
            selectedTags = selectedTags.contains(tag) ? [] : [tag]
        }
        renderTags()
        onSelectionChange?(tags.filter { selectedTags.contains($0) })
    }
}

// MARK: - 6. ShellSkeletonView（通用骨架屏与 Shimmer 流光动效）

@MainActor
public final class ShellSkeletonView: UIView {
    private let shimmerLayer = CAGradientLayer()

    public override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = ShellColor.divider.uiColor.withAlphaComponent(0.4)
        layer.cornerRadius = ShellMetrics.radiusSm
        clipsToBounds = true

        shimmerLayer.colors = [
            UIColor.clear.cgColor,
            UIColor.white.withAlphaComponent(0.35).cgColor,
            UIColor.clear.cgColor
        ]
        shimmerLayer.startPoint = CGPoint(x: 0, y: 0.5)
        shimmerLayer.endPoint = CGPoint(x: 1, y: 0.5)
        shimmerLayer.locations = [0.0, 0.5, 1.0]
        layer.addSublayer(shimmerLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func layoutSubviews() {
        super.layoutSubviews()
        shimmerLayer.frame = bounds
    }

    public func startShimmering() {
        let anim = CABasicAnimation(keyPath: "locations")
        anim.fromValue = [-1.0, -0.5, 0.0]
        anim.toValue = [1.0, 1.5, 2.0]
        anim.duration = 1.2
        anim.repeatCount = .infinity
        shimmerLayer.add(anim, forKey: "shimmer")
    }

    public func stopShimmering() {
        shimmerLayer.removeAnimation(forKey: "shimmer")
    }
}
