import UIKit

/// 仿微信风格表情键盘面板：
/// - 高性能 `UICollectionView` 8 列网格 + 分类区头标题（支持 240+ 表情零卡顿滚动）
/// - 自动维护并持久化「最近使用」分组（最多保留 16 个常用表情）
/// - 底部左侧横向分类快捷切换栏（滚动联动高亮，点击秒跳对应分组）
/// - 底部右侧退格删除键（支持点按与长按连续删除完整组合 Emoji）与发送键
@MainActor
public final class ShellChatEmojiPanelView: UIView {
    private static let recentStorageKey = "coreshell.chat.recent_emojis"
    private static let maxRecentCount = 16

    public var onSelectEmoji: (@MainActor (ShellChatEmojiItem) -> Void)?
    public var onDeleteBackward: (@MainActor () -> Void)?
    public var onSend: (@MainActor () -> Void)?

    private let baseCategories: [ShellChatEmojiCategory]
    private var recentSymbols: [String]
    private var displayedSections: [ShellChatEmojiCategory] = []
    private var activeCategoryIndex: Int = 0

    private let collectionView: UICollectionView
    private let bottomBar = UIView()
    private let categoryScrollView = UIScrollView()
    private let categoryStack = UIStackView()
    private var categoryButtons: [UIButton] = []
    private let deleteButton = UIButton(type: .system)
    private let sendButton = ShellButton("发送", variant: .primary)
    private nonisolated(unsafe) var deleteRepeatTimer: Timer?

    public init(categories: [ShellChatEmojiCategory] = ShellChatEmojiCategory.defaultCategories) {
        self.baseCategories = categories
        self.recentSymbols = UserDefaults.standard.stringArray(forKey: Self.recentStorageKey) ?? []

        let layout = UICollectionViewFlowLayout()
        layout.minimumInteritemSpacing = 2
        layout.minimumLineSpacing = 4
        layout.headerReferenceSize = CGSize(width: 0, height: 28)
        layout.sectionInset = UIEdgeInsets(top: 4, left: 10, bottom: 10, right: 10)
        self.collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)

        super.init(frame: .zero)
        backgroundColor = ShellColor.bgCanvas.uiColor
        rebuildSections()
        setupUI()
        rebuildCategoryTabs()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        deleteRepeatTimer?.invalidate()
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        if let layout = collectionView.collectionViewLayout as? UICollectionViewFlowLayout {
            let horizontalInset = layout.sectionInset.left + layout.sectionInset.right
            let available = collectionView.bounds.width - horizontalInset
            let columns: CGFloat = 8
            let spacing = layout.minimumInteritemSpacing
            let itemWidth = floor((available - spacing * (columns - 1)) / columns)
            if itemWidth > 24 && abs(layout.itemSize.width - itemWidth) > 0.5 {
                layout.itemSize = CGSize(width: itemWidth, height: 40)
            }
        }
    }

    public func setSendEnabled(_ enabled: Bool) {
        sendButton.isEnabled = enabled
        sendButton.alpha = enabled ? 1.0 : 0.45
    }

    /// 记录最近使用的表情并持久化
    public func recordRecentEmoji(_ symbol: String) {
        recentSymbols.removeAll { $0 == symbol }
        recentSymbols.insert(symbol, at: 0)
        if recentSymbols.count > Self.maxRecentCount {
            recentSymbols = Array(recentSymbols.prefix(Self.maxRecentCount))
        }
        UserDefaults.standard.set(recentSymbols, forKey: Self.recentStorageKey)

        let hadRecent = displayedSections.first?.id == "recent"
        rebuildSections()
        if hadRecent {
            collectionView.reloadSections(IndexSet(integer: 0))
        } else {
            collectionView.reloadData()
            rebuildCategoryTabs()
        }
    }

    // MARK: - 数据与分组搭建

    private func rebuildSections() {
        var sections: [ShellChatEmojiCategory] = []
        if !recentSymbols.isEmpty {
            sections.append(ShellChatEmojiCategory(
                id: "recent",
                title: "最近使用",
                iconSymbol: "🕒",
                items: recentSymbols.map { ShellChatEmojiItem(symbol: $0) }
            ))
        }
        sections.append(contentsOf: baseCategories)
        displayedSections = sections
        if activeCategoryIndex >= displayedSections.count {
            activeCategoryIndex = max(0, displayedSections.count - 1)
        }
    }

    private func rebuildCategoryTabs() {
        categoryButtons.forEach { $0.removeFromSuperview() }
        categoryButtons.removeAll()

        for (index, category) in displayedSections.enumerated() {
            let btn = UIButton(type: .system)
            btn.setTitle(category.iconSymbol, for: .normal)
            btn.titleLabel?.font = .systemFont(ofSize: 20)
            btn.accessibilityLabel = category.title
            btn.layer.cornerRadius = 8
            btn.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                btn.widthAnchor.constraint(equalToConstant: 36),
                btn.heightAnchor.constraint(equalToConstant: 34)
            ])
            btn.addAction(UIAction { [weak self] _ in
                self?.jumpToCategory(index)
            }, for: .touchUpInside)
            categoryStack.addArrangedSubview(btn)
            categoryButtons.append(btn)
        }
        updateActiveCategoryHighlight()
    }

    private func jumpToCategory(_ sectionIndex: Int) {
        guard displayedSections.indices.contains(sectionIndex) else { return }
        activeCategoryIndex = sectionIndex
        updateActiveCategoryHighlight()

        if !displayedSections[sectionIndex].items.isEmpty {
            let indexPath = IndexPath(item: 0, section: sectionIndex)
            if let headerAttrs = collectionView.layoutAttributesForSupplementaryElement(
                ofKind: UICollectionView.elementKindSectionHeader,
                at: indexPath
            ) {
                let targetY = min(
                    max(0, headerAttrs.frame.origin.y),
                    max(0, collectionView.contentSize.height - collectionView.bounds.height)
                )
                collectionView.setContentOffset(CGPoint(x: 0, y: targetY), animated: true)
            } else {
                collectionView.scrollToItem(at: indexPath, at: .top, animated: true)
            }
        }
    }

    private func updateActiveCategoryHighlight() {
        for (idx, btn) in categoryButtons.enumerated() {
            let isSelected = (idx == activeCategoryIndex)
            btn.backgroundColor = isSelected ? ShellColor.brandPrimary.uiColor.withAlphaComponent(0.16) : .clear
        }
    }

    // MARK: - 删除（支持点按 + 长按连删）

    @objc private func handleDeleteTap() {
        onDeleteBackward?()
    }

    @objc private func handleDeleteLongPress(_ gesture: UILongPressGestureRecognizer) {
        switch gesture.state {
        case .began:
            onDeleteBackward?()
            deleteRepeatTimer?.invalidate()
            deleteRepeatTimer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.onDeleteBackward?()
                }
            }
        case .ended, .cancelled, .failed:
            deleteRepeatTimer?.invalidate()
            deleteRepeatTimer = nil
        default:
            break
        }
    }

    // MARK: - UI 搭建

    private func setupUI() {
        collectionView.backgroundColor = ShellColor.bgCanvas.uiColor
        collectionView.showsVerticalScrollIndicator = true
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.register(EmojiGridCell.self, forCellWithReuseIdentifier: EmojiGridCell.reuseID)
        collectionView.register(
            EmojiSectionHeaderView.self,
            forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader,
            withReuseIdentifier: EmojiSectionHeaderView.reuseID
        )
        collectionView.translatesAutoresizingMaskIntoConstraints = false

        bottomBar.backgroundColor = ShellColor.bgSurface.uiColor
        bottomBar.translatesAutoresizingMaskIntoConstraints = false

        let topDivider = UIView()
        topDivider.backgroundColor = ShellColor.divider.uiColor
        topDivider.translatesAutoresizingMaskIntoConstraints = false
        bottomBar.addSubview(topDivider)

        categoryScrollView.showsHorizontalScrollIndicator = false
        categoryScrollView.translatesAutoresizingMaskIntoConstraints = false

        categoryStack.axis = .horizontal
        categoryStack.alignment = .center
        categoryStack.spacing = 4
        categoryStack.translatesAutoresizingMaskIntoConstraints = false
        categoryScrollView.addSubview(categoryStack)

        let deleteConfig = UIImage.SymbolConfiguration(pointSize: 18, weight: .medium)
        deleteButton.setImage(UIImage(systemName: "delete.left", withConfiguration: deleteConfig), for: .normal)
        deleteButton.tintColor = ShellColor.textPrimary.uiColor
        deleteButton.backgroundColor = ShellColor.bgCanvas.uiColor
        deleteButton.layer.cornerRadius = 8
        deleteButton.accessibilityLabel = "删除一个表情或字符"
        deleteButton.addTarget(self, action: #selector(handleDeleteTap), for: .touchUpInside)
        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleDeleteLongPress(_:)))
        longPress.minimumPressDuration = 0.35
        deleteButton.addGestureRecognizer(longPress)
        deleteButton.translatesAutoresizingMaskIntoConstraints = false

        sendButton.onTap { [weak self] in
            self?.onSend?()
        }
        sendButton.translatesAutoresizingMaskIntoConstraints = false

        bottomBar.addSubview(categoryScrollView)
        bottomBar.addSubview(deleteButton)
        bottomBar.addSubview(sendButton)

        addSubview(collectionView)
        addSubview(bottomBar)

        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: topAnchor),
            collectionView.leadingAnchor.constraint(equalTo: leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: bottomBar.topAnchor),

            bottomBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            bottomBar.trailingAnchor.constraint(equalTo: trailingAnchor),
            bottomBar.bottomAnchor.constraint(equalTo: bottomAnchor),
            bottomBar.heightAnchor.constraint(equalToConstant: 48),

            topDivider.topAnchor.constraint(equalTo: bottomBar.topAnchor),
            topDivider.leadingAnchor.constraint(equalTo: bottomBar.leadingAnchor),
            topDivider.trailingAnchor.constraint(equalTo: bottomBar.trailingAnchor),
            topDivider.heightAnchor.constraint(equalToConstant: 0.5),

            sendButton.trailingAnchor.constraint(equalTo: bottomBar.trailingAnchor, constant: -10),
            sendButton.centerYAnchor.constraint(equalTo: bottomBar.centerYAnchor),
            sendButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 56),
            sendButton.heightAnchor.constraint(equalToConstant: 34),

            deleteButton.trailingAnchor.constraint(equalTo: sendButton.leadingAnchor, constant: -8),
            deleteButton.centerYAnchor.constraint(equalTo: bottomBar.centerYAnchor),
            deleteButton.widthAnchor.constraint(equalToConstant: 44),
            deleteButton.heightAnchor.constraint(equalToConstant: 34),

            categoryScrollView.leadingAnchor.constraint(equalTo: bottomBar.leadingAnchor, constant: 8),
            categoryScrollView.trailingAnchor.constraint(equalTo: deleteButton.leadingAnchor, constant: -8),
            categoryScrollView.topAnchor.constraint(equalTo: bottomBar.topAnchor),
            categoryScrollView.bottomAnchor.constraint(equalTo: bottomBar.bottomAnchor),

            categoryStack.leadingAnchor.constraint(equalTo: categoryScrollView.contentLayoutGuide.leadingAnchor),
            categoryStack.trailingAnchor.constraint(equalTo: categoryScrollView.contentLayoutGuide.trailingAnchor),
            categoryStack.topAnchor.constraint(equalTo: categoryScrollView.contentLayoutGuide.topAnchor),
            categoryStack.bottomAnchor.constraint(equalTo: categoryScrollView.contentLayoutGuide.bottomAnchor),
            categoryStack.heightAnchor.constraint(equalTo: categoryScrollView.frameLayoutGuide.heightAnchor)
        ])
    }
}

extension ShellChatEmojiPanelView: UICollectionViewDataSource, UICollectionViewDelegate {
    public func numberOfSections(in collectionView: UICollectionView) -> Int {
        displayedSections.count
    }

    public func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        displayedSections[section].items.count
    }

    public func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        guard let cell = collectionView.dequeueReusableCell(
            withReuseIdentifier: EmojiGridCell.reuseID,
            for: indexPath
        ) as? EmojiGridCell else {
            return UICollectionViewCell()
        }
        let item = displayedSections[indexPath.section].items[indexPath.item]
        cell.configure(item: item)
        return cell
    }

    public func collectionView(
        _ collectionView: UICollectionView,
        viewForSupplementaryElementOfKind kind: String,
        at indexPath: IndexPath
    ) -> UICollectionReusableView {
        guard kind == UICollectionView.elementKindSectionHeader,
              let header = collectionView.dequeueReusableSupplementaryView(
                  ofKind: kind,
                  withReuseIdentifier: EmojiSectionHeaderView.reuseID,
                  for: indexPath
              ) as? EmojiSectionHeaderView else {
            return UICollectionReusableView()
        }
        header.titleLabel.text = displayedSections[indexPath.section].title
        return header
    }

    public func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        let item = displayedSections[indexPath.section].items[indexPath.item]
        onSelectEmoji?(item)
        if displayedSections[indexPath.section].id != "recent" {
            recordRecentEmoji(item.symbol)
        }
    }

    public func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard let topSection = collectionView.indexPathsForVisibleItems.map(\.section).min(),
              topSection != activeCategoryIndex,
              displayedSections.indices.contains(topSection) else {
            return
        }
        activeCategoryIndex = topSection
        updateActiveCategoryHighlight()
    }
}

@MainActor
private final class EmojiGridCell: UICollectionViewCell {
    static let reuseID = "ShellEmojiGridCell"

    private let symbolLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        symbolLabel.font = .systemFont(ofSize: 28)
        symbolLabel.textAlignment = .center
        symbolLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(symbolLabel)
        NSLayoutConstraint.activate([
            symbolLabel.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            symbolLabel.centerYAnchor.constraint(equalTo: contentView.centerYAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(item: ShellChatEmojiItem) {
        symbolLabel.text = item.symbol
        accessibilityLabel = item.accessibilityLabel
        isAccessibilityElement = true
        accessibilityTraits = .button
    }
}

@MainActor
private final class EmojiSectionHeaderView: UICollectionReusableView {
    static let reuseID = "ShellEmojiSectionHeaderView"

    let titleLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        titleLabel.font = .systemFont(ofSize: 12, weight: .medium)
        titleLabel.textColor = ShellColor.textSecondary.uiColor
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(titleLabel)
        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
