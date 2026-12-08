import UIKit

/// 仿微信风格「＋」更多功能分页网格面板：
/// - 每页 4 列 × 2 行（最多 8 项），超过 8 项自动横向分页滚动并显示底部 `UIPageControl` 圆点指示器
/// - 微信经典圆角方块图标卡片 + 下方标题，支持自定义 `tileBuilder` 替换单项内容
@MainActor
public final class ShellChatMorePanelView: UIView, UIScrollViewDelegate {
    private let actions: [ShellChatComposerAction]
    private let tileBuilder: (@MainActor (ShellChatComposerAction) -> UIView)?
    private let onSelectAction: @MainActor (ShellChatComposerAction) -> Void

    private let scrollView = UIScrollView()
    private let pagesStack = UIStackView()
    private let pageControl = UIPageControl()
    private let itemsPerPage = 8

    public init(
        actions: [ShellChatComposerAction],
        tileBuilder: (@MainActor (ShellChatComposerAction) -> UIView)? = nil,
        onSelectAction: @escaping @MainActor (ShellChatComposerAction) -> Void
    ) {
        self.actions = actions
        self.tileBuilder = tileBuilder
        self.onSelectAction = onSelectAction
        super.init(frame: .zero)
        backgroundColor = ShellColor.bgCanvas.uiColor
        setupUI()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setupUI() {
        scrollView.isPagingEnabled = true
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.delegate = self
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        pagesStack.axis = .horizontal
        pagesStack.spacing = 0
        pagesStack.distribution = .fillEqually
        pagesStack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(pagesStack)

        let pageCount = max(1, Int(ceil(Double(actions.count) / Double(itemsPerPage))))
        for pageIndex in 0..<pageCount {
            let start = pageIndex * itemsPerPage
            let end = min(actions.count, start + itemsPerPage)
            let pageActions = start < end ? Array(actions[start..<end]) : []
            let pageView = makePageView(actions: pageActions)
            pagesStack.addArrangedSubview(pageView)
            pageView.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor).isActive = true
        }

        pageControl.numberOfPages = pageCount
        pageControl.currentPage = 0
        pageControl.isHidden = pageCount <= 1
        pageControl.currentPageIndicatorTintColor = ShellColor.brandPrimary.uiColor
        pageControl.pageIndicatorTintColor = ShellColor.textSecondary.uiColor.withAlphaComponent(0.3)
        pageControl.addTarget(self, action: #selector(handlePageControlChanged), for: .valueChanged)
        pageControl.translatesAutoresizingMaskIntoConstraints = false

        addSubview(scrollView)
        addSubview(pageControl)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: pageControl.topAnchor),

            pagesStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            pagesStack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            pagesStack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            pagesStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            pagesStack.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor),

            pageControl.centerXAnchor.constraint(equalTo: centerXAnchor),
            pageControl.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            pageControl.heightAnchor.constraint(equalToConstant: 24)
        ])
    }

    private func makePageView(actions pageActions: [ShellChatComposerAction]) -> UIView {
        let pageContainer = UIView()
        pageContainer.translatesAutoresizingMaskIntoConstraints = false

        let rowsStack = UIStackView()
        rowsStack.axis = .vertical
        rowsStack.spacing = 14
        rowsStack.distribution = .fillEqually
        rowsStack.translatesAutoresizingMaskIntoConstraints = false

        let columns = 4
        for rowIndex in 0..<2 {
            let row = UIStackView()
            row.axis = .horizontal
            row.spacing = 12
            row.distribution = .fillEqually
            for col in 0..<columns {
                let idx = rowIndex * columns + col
                if idx < pageActions.count {
                    row.addArrangedSubview(makeActionTile(pageActions[idx]))
                } else {
                    row.addArrangedSubview(UIView())
                }
            }
            rowsStack.addArrangedSubview(row)
        }

        pageContainer.addSubview(rowsStack)
        NSLayoutConstraint.activate([
            rowsStack.topAnchor.constraint(equalTo: pageContainer.topAnchor, constant: 16),
            rowsStack.leadingAnchor.constraint(equalTo: pageContainer.leadingAnchor, constant: 16),
            rowsStack.trailingAnchor.constraint(equalTo: pageContainer.trailingAnchor, constant: -16),
            rowsStack.bottomAnchor.constraint(equalTo: pageContainer.bottomAnchor, constant: -8)
        ])
        return pageContainer
    }

    private func makeActionTile(_ action: ShellChatComposerAction) -> UIView {
        let control = UIControl()
        control.isEnabled = action.isEnabled
        control.alpha = action.isEnabled ? 1.0 : 0.45
        control.accessibilityLabel = action.title
        control.accessibilityTraits = .button

        let inner: UIView
        if let custom = tileBuilder?(action) {
            inner = custom
        } else {
            let stack = UIStackView()
            stack.axis = .vertical
            stack.alignment = .center
            stack.spacing = 6

            let iconCard = UIView()
            iconCard.backgroundColor = ShellColor.bgSurface.uiColor
            iconCard.layer.cornerRadius = 14
            iconCard.translatesAutoresizingMaskIntoConstraints = false

            let symbolConfig = UIImage.SymbolConfiguration(pointSize: 22, weight: .medium)
            let icon = UIImageView(image: UIImage(systemName: action.systemImageName, withConfiguration: symbolConfig))
            icon.tintColor = Self.tintColor(for: action)
            icon.contentMode = .scaleAspectFit
            icon.translatesAutoresizingMaskIntoConstraints = false
            iconCard.addSubview(icon)

            NSLayoutConstraint.activate([
                iconCard.widthAnchor.constraint(equalToConstant: 56),
                iconCard.heightAnchor.constraint(equalToConstant: 56),
                icon.centerXAnchor.constraint(equalTo: iconCard.centerXAnchor),
                icon.centerYAnchor.constraint(equalTo: iconCard.centerYAnchor)
            ])

            let label = ShellLabel(style: .caption, color: .textSecondary)
            label.text = action.title
            label.textAlignment = .center

            stack.addArrangedSubview(iconCard)
            stack.addArrangedSubview(label)
            inner = stack
        }

        inner.isUserInteractionEnabled = false
        inner.translatesAutoresizingMaskIntoConstraints = false
        control.addSubview(inner)
        NSLayoutConstraint.activate([
            inner.centerXAnchor.constraint(equalTo: control.centerXAnchor),
            inner.centerYAnchor.constraint(equalTo: control.centerYAnchor),
            inner.topAnchor.constraint(greaterThanOrEqualTo: control.topAnchor),
            inner.bottomAnchor.constraint(lessThanOrEqualTo: control.bottomAnchor),
            control.heightAnchor.constraint(greaterThanOrEqualToConstant: 80)
        ])

        control.addAction(UIAction { [weak self] _ in
            self?.onSelectAction(action)
        }, for: .touchUpInside)
        return control
    }

    private static func tintColor(for action: ShellChatComposerAction) -> UIColor {
        switch action.id {
        case ShellChatComposerAction.redPacket.id:
            return .systemRed
        case ShellChatComposerAction.transfer.id, ShellChatComposerAction.favorites.id:
            return .systemOrange
        case ShellChatComposerAction.location.id, ShellChatComposerAction.voiceInput.id:
            return UIColor(red: 0.03, green: 0.76, blue: 0.38, alpha: 1.0)
        case ShellChatComposerAction.videoCall.id, ShellChatComposerAction.file.id:
            return .systemBlue
        case ShellChatComposerAction.music.id, ShellChatComposerAction.poll.id:
            return .systemIndigo
        default:
            return ShellColor.textPrimary.uiColor
        }
    }

    @objc private func handlePageControlChanged() {
        let x = CGFloat(pageControl.currentPage) * scrollView.bounds.width
        scrollView.setContentOffset(CGPoint(x: x, y: 0), animated: true)
    }

    public func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        let width = max(1, scrollView.bounds.width)
        pageControl.currentPage = Int(round(scrollView.contentOffset.x / width))
    }
}
