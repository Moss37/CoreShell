import CoreShell
import Foundation
import UIKit

// MARK: - 1. ShellWaterfallLayout（高性能双列/多列瀑布流布局）

@MainActor
public protocol ShellWaterfallLayoutDelegate: AnyObject {
    func waterfallLayout(_ layout: ShellWaterfallLayout, heightForItemAt indexPath: IndexPath, columnWidth: CGFloat) -> CGFloat
}

@MainActor
public final class ShellWaterfallLayout: UICollectionViewLayout {
    public weak var delegate: (any ShellWaterfallLayoutDelegate)?
    public var columnCount: Int = 2
    public var columnSpacing: CGFloat = 10
    public var rowSpacing: CGFloat = 10
    public var sectionInset: UIEdgeInsets = UIEdgeInsets(top: 10, left: 12, bottom: 16, right: 12)

    private var cache: [UICollectionViewLayoutAttributes] = []
    private var contentHeight: CGFloat = 0

    public override var collectionViewContentSize: CGSize {
        guard let collectionView else { return .zero }
        return CGSize(width: collectionView.bounds.width, height: contentHeight)
    }

    public override func prepare() {
        super.prepare()
        cache.removeAll()
        contentHeight = 0

        guard let collectionView, collectionView.numberOfSections > 0 else { return }
        let columns = max(1, columnCount)
        let totalWidth = collectionView.bounds.width - sectionInset.left - sectionInset.right
        guard totalWidth > 0 else { return }

        let colWidth = (totalWidth - CGFloat(columns - 1) * columnSpacing) / CGFloat(columns)
        var columnYOffsets = Array(repeating: sectionInset.top, count: columns)

        let itemCount = collectionView.numberOfItems(inSection: 0)
        for item in 0..<itemCount {
            let indexPath = IndexPath(item: item, section: 0)
            let shortestCol = columnYOffsets.enumerated().min(by: { $0.element < $1.element })?.offset ?? 0
            let height = delegate?.waterfallLayout(self, heightForItemAt: indexPath, columnWidth: colWidth) ?? 180
            let x = sectionInset.left + CGFloat(shortestCol) * (colWidth + columnSpacing)
            let y = columnYOffsets[shortestCol]

            let attrs = UICollectionViewLayoutAttributes(forCellWith: indexPath)
            attrs.frame = CGRect(x: x, y: y, width: colWidth, height: max(40, height))
            cache.append(attrs)

            columnYOffsets[shortestCol] = attrs.frame.maxY + rowSpacing
            contentHeight = max(contentHeight, attrs.frame.maxY + sectionInset.bottom)
        }
    }

    public override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        cache.filter { $0.frame.intersects(rect) }
    }

    public override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        cache.first { $0.indexPath == indexPath }
    }

    public override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
        guard let collectionView else { return false }
        return abs(newBounds.width - collectionView.bounds.width) > 0.5
    }
}

// MARK: - 2. ShellSegmentedPagerView（分段标签 + 横滑多页联动容器）

@MainActor
public final class ShellSegmentedPagerView: UIView, UIScrollViewDelegate {
    private let tabBarScroll = UIScrollView()
    private let tabStack = UIStackView()
    private let indicatorView = UIView()
    private let pageScroll = UIScrollView()

    private var tabButtons: [UIButton] = []
    private var pageViews: [UIView] = []
    private var indicatorLeading: NSLayoutConstraint?
    private var indicatorWidth: NSLayoutConstraint?

    public private(set) var selectedIndex: Int = 0
    public var onSelectPage: (@MainActor (Int) -> Void)?

    public override init(frame: CGRect) {
        super.init(frame: frame)
        setupUI()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setupUI() {
        tabBarScroll.showsHorizontalScrollIndicator = false
        tabBarScroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(tabBarScroll)

        tabStack.axis = .horizontal
        tabStack.spacing = ShellMetrics.lg
        tabStack.alignment = .center
        tabStack.translatesAutoresizingMaskIntoConstraints = false
        tabBarScroll.addSubview(tabStack)

        indicatorView.backgroundColor = ShellColor.brandPrimary.uiColor
        indicatorView.layer.cornerRadius = 1.5
        indicatorView.translatesAutoresizingMaskIntoConstraints = false
        tabBarScroll.addSubview(indicatorView)

        pageScroll.isPagingEnabled = true
        pageScroll.showsHorizontalScrollIndicator = false
        pageScroll.delegate = self
        pageScroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(pageScroll)

        NSLayoutConstraint.activate([
            tabBarScroll.topAnchor.constraint(equalTo: topAnchor),
            tabBarScroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            tabBarScroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            tabBarScroll.heightAnchor.constraint(equalToConstant: 44),

            tabStack.topAnchor.constraint(equalTo: tabBarScroll.topAnchor),
            tabStack.bottomAnchor.constraint(equalTo: tabBarScroll.bottomAnchor),
            tabStack.leadingAnchor.constraint(equalTo: tabBarScroll.leadingAnchor, constant: ShellMetrics.lg),
            tabStack.trailingAnchor.constraint(equalTo: tabBarScroll.trailingAnchor, constant: -ShellMetrics.lg),
            tabStack.heightAnchor.constraint(equalTo: tabBarScroll.heightAnchor),

            pageScroll.topAnchor.constraint(equalTo: tabBarScroll.bottomAnchor),
            pageScroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            pageScroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            pageScroll.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    public func configure(titles: [String], pages: [UIView]) {
        tabStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        pageScroll.subviews.forEach { $0.removeFromSuperview() }
        tabButtons.removeAll()
        pageViews = pages

        for (idx, title) in titles.enumerated() {
            let btn = UIButton(type: .system)
            btn.tag = idx
            btn.setTitle(title, for: .normal)
            btn.titleLabel?.font = .systemFont(ofSize: 15, weight: idx == 0 ? .semibold : .regular)
            btn.setTitleColor(idx == 0 ? ShellColor.brandPrimary.uiColor : ShellColor.textSecondary.uiColor, for: .normal)
            btn.addTarget(self, action: #selector(handleTabTap(_:)), for: .touchUpInside)
            tabStack.addArrangedSubview(btn)
            tabButtons.append(btn)
        }

        for page in pages {
            pageScroll.addSubview(page)
        }

        selectedIndex = 0
        setNeedsLayout()
        layoutIfNeeded()
        updateIndicator(animated: false)
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        let width = pageScroll.bounds.width
        let height = pageScroll.bounds.height
        guard width > 0, height > 0 else { return }
        pageScroll.contentSize = CGSize(width: width * CGFloat(pageViews.count), height: height)
        for (idx, page) in pageViews.enumerated() {
            page.frame = CGRect(x: CGFloat(idx) * width, y: 0, width: width, height: height)
        }
        updateIndicator(animated: false)
    }

    public func selectPage(at index: Int, animated: Bool = true) {
        guard index >= 0, index < tabButtons.count else { return }
        selectedIndex = index
        for (idx, btn) in tabButtons.enumerated() {
            let active = (idx == index)
            btn.titleLabel?.font = .systemFont(ofSize: 15, weight: active ? .semibold : .regular)
            btn.setTitleColor(active ? ShellColor.brandPrimary.uiColor : ShellColor.textSecondary.uiColor, for: .normal)
        }
        let targetX = CGFloat(index) * pageScroll.bounds.width
        pageScroll.setContentOffset(CGPoint(x: targetX, y: 0), animated: animated)
        updateIndicator(animated: animated)
        onSelectPage?(index)
    }

    @objc private func handleTabTap(_ sender: UIButton) {
        selectPage(at: sender.tag, animated: true)
    }

    public func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        guard scrollView === pageScroll, scrollView.bounds.width > 0 else { return }
        let idx = Int(round(scrollView.contentOffset.x / scrollView.bounds.width))
        if idx != selectedIndex {
            selectPage(at: idx, animated: false)
        }
    }

    private func updateIndicator(animated: Bool) {
        guard selectedIndex < tabButtons.count else { return }
        let btn = tabButtons[selectedIndex]
        let frame = btn.convert(btn.bounds, to: tabBarScroll)
        let targetFrame = CGRect(x: frame.minX, y: 41, width: max(20, frame.width), height: 3)
        if animated {
            UIView.animate(withDuration: 0.2) { self.indicatorView.frame = targetFrame }
        } else {
            indicatorView.frame = targetFrame
        }
    }
}

// MARK: - 3. ShellPhotoBrowserViewController（沉浸式大图浏览器：缩放与下拉关闭）

@MainActor
public final class ShellPhotoBrowserViewController: UIViewController, UIScrollViewDelegate {
    private let images: [UIImage]
    private var currentIndex: Int
    private let pagingScroll = UIScrollView()
    private let pageLabel = ShellLabel(style: .caption, color: .textOnBrand)

    public init(images: [UIImage], initialIndex: Int = 0) {
        self.images = images
        self.currentIndex = max(0, min(initialIndex, max(0, images.count - 1)))
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        pagingScroll.isPagingEnabled = true
        pagingScroll.showsHorizontalScrollIndicator = false
        pagingScroll.delegate = self
        view.addSubview(pagingScroll)
        pagingScroll.shell.pinEdges(to: view)

        pageLabel.textAlignment = .center
        pageLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(pageLabel)
        NSLayoutConstraint.activate([
            pageLabel.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: ShellMetrics.md),
            pageLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor)
        ])

        let closeBtn = UIButton(type: .system)
        closeBtn.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
        closeBtn.tintColor = .white
        closeBtn.translatesAutoresizingMaskIntoConstraints = false
        closeBtn.addTarget(self, action: #selector(closeSelf), for: .touchUpInside)
        view.addSubview(closeBtn)
        NSLayoutConstraint.activate([
            closeBtn.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: ShellMetrics.sm),
            closeBtn.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -ShellMetrics.lg),
            closeBtn.widthAnchor.constraint(equalToConstant: 36),
            closeBtn.heightAnchor.constraint(equalToConstant: 36)
        ])

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePullToDismiss(_:)))
        view.addGestureRecognizer(pan)
        updatePageIndicator()
    }

    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard pagingScroll.subviews.isEmpty, !images.isEmpty, pagingScroll.bounds.width > 0 else { return }
        let w = pagingScroll.bounds.width
        let h = pagingScroll.bounds.height
        pagingScroll.contentSize = CGSize(width: w * CGFloat(images.count), height: h)
        for (idx, img) in images.enumerated() {
            let zoomView = ZoomableImagePage(image: img)
            zoomView.frame = CGRect(x: CGFloat(idx) * w, y: 0, width: w, height: h)
            pagingScroll.addSubview(zoomView)
        }
        pagingScroll.setContentOffset(CGPoint(x: CGFloat(currentIndex) * w, y: 0), animated: false)
    }

    public func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        guard scrollView === pagingScroll, scrollView.bounds.width > 0 else { return }
        currentIndex = Int(round(scrollView.contentOffset.x / scrollView.bounds.width))
        updatePageIndicator()
    }

    private func updatePageIndicator() {
        pageLabel.text = images.isEmpty ? "0 / 0" : "\(currentIndex + 1) / \(images.count)"
    }

    @objc private func closeSelf() {
        dismiss(animated: true)
    }

    @objc private func handlePullToDismiss(_ gesture: UIPanGestureRecognizer) {
        let translation = gesture.translation(in: view)
        let progress = max(0, min(1, translation.y / 260))
        switch gesture.state {
        case .changed:
            if translation.y > 0 {
                let scale = max(0.75, 1.0 - progress * 0.25)
                pagingScroll.transform = CGAffineTransform(translationX: translation.x, y: translation.y).scaledBy(x: scale, y: scale)
                view.backgroundColor = UIColor.black.withAlphaComponent(1.0 - progress * 0.7)
            }
        case .ended, .cancelled:
            if translation.y > 120 {
                dismiss(animated: true)
            } else {
                UIView.animate(withDuration: 0.2) {
                    self.pagingScroll.transform = .identity
                    self.view.backgroundColor = .black
                }
            }
        default:
            break
        }
    }

    @MainActor
    private final class ZoomableImagePage: UIScrollView, UIScrollViewDelegate {
        private let imageView = UIImageView()

        init(image: UIImage) {
            super.init(frame: .zero)
            minimumZoomScale = 1.0
            maximumZoomScale = 3.0
            delegate = self
            imageView.image = image
            imageView.contentMode = .scaleAspectFit
            addSubview(imageView)

            let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap))
            doubleTap.numberOfTapsRequired = 2
            addGestureRecognizer(doubleTap)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func layoutSubviews() {
            super.layoutSubviews()
            if zoomScale == 1.0 {
                imageView.frame = bounds
            }
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

        @objc private func handleDoubleTap() {
            setZoomScale(zoomScale > 1.1 ? 1.0 : 2.2, animated: true)
        }
    }
}

// MARK: - 4. ShellExpandableTextView（富文本折叠展开与 #话题#/@用户 高亮）

@MainActor
public final class ShellExpandableTextView: UIView {
    private let textLabel = UILabel()
    private let toggleButton = UIButton(type: .system)

    public var collapsedLineCount: Int = 3 { didSet { applyState() } }
    public private(set) var isExpanded: Bool = false
    public var fullText: String = "" { didSet { applyState() } }
    public var onHighlightTap: (@MainActor (_ token: String) -> Void)?

    public override init(frame: CGRect) {
        super.init(frame: frame)
        let stack = ShellStack(axis: .vertical, spacing: 4)
        textLabel.font = ShellFont.body.uiFont
        textLabel.textColor = ShellColor.textPrimary.uiColor
        textLabel.adjustsFontForContentSizeCategory = true
        textLabel.isUserInteractionEnabled = true

        toggleButton.setTitle("展开全文", for: .normal)
        toggleButton.setTitleColor(ShellColor.brandPrimary.uiColor, for: .normal)
        toggleButton.titleLabel?.font = ShellFont.caption.uiFont
        toggleButton.contentHorizontalAlignment = .leading
        toggleButton.addTarget(self, action: #selector(toggleExpanded), for: .touchUpInside)

        stack.add([textLabel, toggleButton])
        addSubview(stack)
        stack.shell.pinEdges(to: self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 解析文本中的所有 #话题# 与 @用户 令牌
    public static func extractTokens(from text: String) -> [String] {
        let pattern = "(#[^#\\s]+#|@[\\p{L}\\p{N}_-]+)"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
            .map { ns.substring(with: $0.range) }
    }

    @objc public func toggleExpanded() {
        isExpanded.toggle()
        applyState()
    }

    private func applyState() {
        textLabel.numberOfLines = isExpanded ? 0 : collapsedLineCount
        let attributed = NSMutableAttributedString(
            string: fullText,
            attributes: [
                .font: ShellFont.body.uiFont,
                .foregroundColor: ShellColor.textPrimary.uiColor
            ]
        )
        let pattern = "(#[^#\\s]+#|@[\\p{L}\\p{N}_-]+|https?://\\S+)"
        if let regex = try? NSRegularExpression(pattern: pattern) {
            let ns = fullText as NSString
            for match in regex.matches(in: fullText, range: NSRange(location: 0, length: ns.length)) {
                attributed.addAttribute(.foregroundColor, value: ShellColor.brandPrimary.uiColor, range: match.range)
            }
        }
        textLabel.attributedText = attributed
        toggleButton.setTitle(isExpanded ? "收起" : "展开全文", for: .normal)
        toggleButton.isHidden = fullText.count < 40
    }
}

// MARK: - 5. ShellCommentSheetViewController（半屏多级评论抽屉）

public struct ShellCommentItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let author: String
    public let content: String
    public var likeCount: Int
    public var isLiked: Bool
    public var replies: [ShellCommentItem]

    public init(
        id: String = UUID().uuidString,
        author: String,
        content: String,
        likeCount: Int = 0,
        isLiked: Bool = false,
        replies: [ShellCommentItem] = []
    ) {
        self.id = id
        self.author = author
        self.content = content
        self.likeCount = likeCount
        self.isLiked = isLiked
        self.replies = replies
    }
}

@MainActor
public final class ShellCommentSheetViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private let tableView = UITableView(frame: .zero, style: .plain)
    private let inputField = UITextField()
    private let sendButton = ShellButton("发送", variant: .primary)
    public private(set) var comments: [ShellCommentItem]
    public var onSubmitComment: (@MainActor (_ text: String) -> Void)?

    public init(comments: [ShellCommentItem]) {
        self.comments = comments
        super.init(nibName: nil, bundle: nil)
        title = "评论 (\(comments.count))"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ShellColor.bgCanvas.uiColor

        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "CommentCell")
        tableView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(tableView)

        let inputBar = UIView()
        inputBar.backgroundColor = ShellColor.bgSurface.uiColor
        inputBar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(inputBar)

        inputField.placeholder = "说点什么..."
        inputField.borderStyle = .roundedRect
        inputField.translatesAutoresizingMaskIntoConstraints = false
        inputBar.addSubview(inputField)

        sendButton.translatesAutoresizingMaskIntoConstraints = false
        sendButton.onTap { [weak self] in
            self?.submitInput()
        }
        inputBar.addSubview(sendButton)

        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: inputBar.topAnchor),

            inputBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            inputBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            inputBar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            inputBar.heightAnchor.constraint(equalToConstant: 56),

            inputField.leadingAnchor.constraint(equalTo: inputBar.leadingAnchor, constant: ShellMetrics.md),
            inputField.centerYAnchor.constraint(equalTo: inputBar.centerYAnchor),
            inputField.trailingAnchor.constraint(equalTo: sendButton.leadingAnchor, constant: -ShellMetrics.sm),

            sendButton.trailingAnchor.constraint(equalTo: inputBar.trailingAnchor, constant: -ShellMetrics.md),
            sendButton.centerYAnchor.constraint(equalTo: inputBar.centerYAnchor),
            sendButton.widthAnchor.constraint(equalToConstant: 72)
        ])
    }

    @discardableResult
    public func appendComment(author: String = "我", text: String) -> ShellCommentItem {
        let item = ShellCommentItem(author: author, content: text)
        comments.insert(item, at: 0)
        title = "评论 (\(comments.count))"
        tableView.reloadData()
        return item
    }

    private func submitInput() {
        let text = (inputField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        _ = appendComment(text: text)
        inputField.text = nil
        onSubmitComment?(text)
    }

    public func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        comments.count
    }

    public func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "CommentCell", for: indexPath)
        let item = comments[indexPath.row]
        var config = cell.defaultContentConfiguration()
        config.text = "\(item.author)：\(item.content)"
        config.secondaryText = item.replies.isEmpty
            ? "♥ \(item.likeCount)"
            : "♥ \(item.likeCount) · \(item.replies.count) 条回复"
        cell.contentConfiguration = config
        return cell
    }
}

// MARK: - 6. ShellLikeButton & ShellInteractionStateStore（跨页点赞/收藏乐观更新中心）

public struct ShellInteractionState: Equatable, Sendable {
    public var isLiked: Bool
    public var likeCount: Int
    public var isBookmarked: Bool

    public init(isLiked: Bool = false, likeCount: Int = 0, isBookmarked: Bool = false) {
        self.isLiked = isLiked
        self.likeCount = max(0, likeCount)
        self.isBookmarked = isBookmarked
    }
}

/// 跨页面点赞/收藏/关注状态同步中心（支持乐观更新 + 失败自动回滚）
@MainActor
public final class ShellInteractionStateStore {
    public static let shared = ShellInteractionStateStore()

    private var states: [String: ShellInteractionState] = [:]
    private var observers: [UUID: @MainActor (_ itemID: String, _ state: ShellInteractionState) -> Void] = [:]

    public init() {}

    public func state(for itemID: String) -> ShellInteractionState {
        states[itemID] ?? ShellInteractionState()
    }

    public func seed(itemID: String, state: ShellInteractionState) {
        states[itemID] = state
    }

    @discardableResult
    public func observe(_ handler: @escaping @MainActor (_ itemID: String, _ state: ShellInteractionState) -> Void) -> UUID {
        let id = UUID()
        observers[id] = handler
        return id
    }

    public func removeObserver(_ id: UUID) {
        observers.removeValue(forKey: id)
    }

    /// 乐观切换点赞态：立即更新并广播给所有订阅页面；若远端提交失败则自动回滚
    public func toggleLike(
        itemID: String,
        remoteCommit: (@Sendable (_ nextLiked: Bool) async throws -> Void)? = nil
    ) async {
        let previous = state(for: itemID)
        var next = previous
        next.isLiked.toggle()
        next.likeCount = max(0, next.likeCount + (next.isLiked ? 1 : -1))
        apply(next, for: itemID)

        if let remoteCommit {
            do {
                try await remoteCommit(next.isLiked)
            } catch {
                apply(previous, for: itemID)
            }
        }
    }

    private func apply(_ state: ShellInteractionState, for itemID: String) {
        states[itemID] = state
        for observer in observers.values {
            observer(itemID, state)
        }
    }
}

@MainActor
public final class ShellLikeButton: UIButton {
    public private(set) var isLikedState: Bool = false
    public var onToggle: (@MainActor (Bool) -> Void)?

    public override init(frame: CGRect) {
        super.init(frame: frame)
        addTarget(self, action: #selector(handleTap), for: .touchUpInside)
        applyVisual(animated: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public func setLiked(_ liked: Bool, count: Int? = nil, animated: Bool = true) {
        isLikedState = liked
        if let count {
            setTitle(" \(count)", for: .normal)
        }
        applyVisual(animated: animated)
    }

    @objc private func handleTap() {
        isLikedState.toggle()
        ShellHaptics.trigger(.medium)
        applyVisual(animated: true)
        onToggle?(isLikedState)
    }

    private func applyVisual(animated: Bool) {
        let symbol = isLikedState ? "heart.fill" : "heart"
        setImage(UIImage(systemName: symbol), for: .normal)
        tintColor = isLikedState ? ShellColor.statusError.uiColor : ShellColor.textSecondary.uiColor
        setTitleColor(tintColor, for: .normal)

        guard animated else { return }
        transform = CGAffineTransform(scaleX: 0.78, y: 0.78)
        UIView.animate(withDuration: 0.35, delay: 0, usingSpringWithDamping: 0.45, initialSpringVelocity: 0.8) {
            self.transform = .identity
        }
    }
}
