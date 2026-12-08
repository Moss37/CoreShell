import CoreShell
import UIKit

/// Tab 2：分页查询控制器 `ShellPagedQuery` + `ShellCollectionList` 分层错误演示
@MainActor
public final class ShowcasePagedListViewController: UIViewController {
    public struct FeedItem: Equatable, Sendable {
        public let id: String
        public let title: String
        public let subtitle: String
    }

    public final class FeedRowView: UIView {
        private let card = ShellCard(spacing: 4, insets: UIEdgeInsets(top: 10, left: 12, bottom: 10, right: 12))
        private let titleLabel = ShellLabel(style: .body, color: .textPrimary)
        private let subtitleLabel = ShellLabel(style: .caption, color: .textSecondary)

        public override init(frame: CGRect) {
            super.init(frame: frame)
            card.contentStack.add([titleLabel, subtitleLabel])
            addSubview(card)
            card.shell.pinEdges(to: self)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        public func render(_ item: FeedItem) {
            titleLabel.text = item.title
            subtitleLabel.text = item.subtitle
        }
    }

    private struct DemoFeedError: LocalizedError, Sendable {
        let message: String
        var errorDescription: String? { message }
    }

    private actor FaultConfig {
        var failRefreshOnce = false
        var failPage3Once = false
        var refreshBatch = 0

        func setFailRefreshOnce(_ value: Bool) { failRefreshOnce = value }
        func setFailPage3Once(_ value: Bool) { failPage3Once = value }
        func nextBatch() -> Int {
            refreshBatch += 1
            return refreshBatch
        }

        func consumeRefreshFailure() -> Bool {
            defer { failRefreshOnce = false }
            return failRefreshOnce
        }

        func consumePage3Failure() -> Bool {
            defer { failPage3Once = false }
            return failPage3Once
        }
    }

    /// 演示像 MJRefresh 一样继承 `ShellRefreshHeader` 完全自定义下拉刷新头（不调用 `super.prepare()`）
    public final class BrandRefreshHeader: ShellRefreshHeader {
        private let ringTrackLayer = CAShapeLayer()
        private let ringProgressLayer = CAShapeLayer()
        private let ringView = UIView()
        private let titleLabel = UILabel()

        public override func prepare() {
            backgroundColor = .clear
            ringView.translatesAutoresizingMaskIntoConstraints = false
            titleLabel.font = UIFont.systemFont(ofSize: 13, weight: .semibold)
            titleLabel.textColor = ShellColor.brandPrimary.uiColor

            ringTrackLayer.fillColor = UIColor.clear.cgColor
            ringTrackLayer.strokeColor = ShellColor.brandPrimary.uiColor.withAlphaComponent(0.2).cgColor
            ringTrackLayer.lineWidth = 2.5

            ringProgressLayer.fillColor = UIColor.clear.cgColor
            ringProgressLayer.strokeColor = ShellColor.brandPrimary.uiColor.cgColor
            ringProgressLayer.lineWidth = 2.5
            ringProgressLayer.lineCap = .round
            ringProgressLayer.strokeEnd = 0

            ringView.layer.addSublayer(ringTrackLayer)
            ringView.layer.addSublayer(ringProgressLayer)

            let stack = UIStackView(arrangedSubviews: [ringView, titleLabel])
            stack.axis = .horizontal
            stack.alignment = .center
            stack.spacing = 8
            stack.translatesAutoresizingMaskIntoConstraints = false
            addSubview(stack)

            NSLayoutConstraint.activate([
                ringView.widthAnchor.constraint(equalToConstant: 22),
                ringView.heightAnchor.constraint(equalToConstant: 22),
                stack.centerXAnchor.constraint(equalTo: centerXAnchor),
                stack.centerYAnchor.constraint(equalTo: centerYAnchor)
            ])
        }

        public override func placeSubviews() {
            super.placeSubviews()
            let path = UIBezierPath(
                arcCenter: CGPoint(x: 11, y: 11),
                radius: 9,
                startAngle: -.pi / 2,
                endAngle: .pi * 1.5,
                clockwise: true
            )
            ringTrackLayer.path = path.cgPath
            ringProgressLayer.path = path.cgPath
            ringTrackLayer.frame = ringView.bounds
            ringProgressLayer.frame = ringView.bounds
        }

        public override func pullingPercentDidChange(_ percent: CGFloat) {
            super.pullingPercentDidChange(percent)
            guard state != .refreshing else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            ringProgressLayer.strokeEnd = min(1.0, max(0.0, percent))
            CATransaction.commit()
        }

        public override func stateDidChange(from oldState: ShellRefreshState, to newState: ShellRefreshState, animated: Bool) {
            onStateChange?(oldState, newState)
            switch newState {
            case .idle:
                ringView.layer.removeAnimation(forKey: "brand.spin")
                titleLabel.text = "CoreShell · 下拉探索新内容"
            case .pulling:
                ringView.layer.removeAnimation(forKey: "brand.spin")
                ringProgressLayer.strokeEnd = 1.0
                titleLabel.text = "CoreShell · 松手立即刷新"
            case .refreshing:
                ringProgressLayer.strokeEnd = 0.78
                let spin = CABasicAnimation(keyPath: "transform.rotation.z")
                spin.fromValue = 0
                spin.toValue = CGFloat.pi * 2
                spin.duration = 0.8
                spin.repeatCount = .infinity
                ringView.layer.add(spin, forKey: "brand.spin")
                titleLabel.text = "CoreShell · 正在同步数据..."
            }
        }
    }

    /// 演示像 MJRefresh 一样继承 `ShellRefreshFooter` 完全自定义上拉加载尾
    public final class BrandRefreshFooter: ShellRefreshFooter {
        private let pill = UIView()
        private let spinner = UIActivityIndicatorView(style: .medium)
        private let captionLabel = UILabel()
        private let retryActionButton = ShellButton("点击重试", variant: .ghost)

        public override func prepare() {
            backgroundColor = .clear
            pill.backgroundColor = ShellColor.brandPrimary.uiColor.withAlphaComponent(0.08)
            pill.layer.cornerRadius = 15
            pill.translatesAutoresizingMaskIntoConstraints = false

            spinner.color = ShellColor.brandPrimary.uiColor
            spinner.hidesWhenStopped = true

            captionLabel.font = UIFont.systemFont(ofSize: 12, weight: .semibold)
            captionLabel.textColor = ShellColor.brandPrimary.uiColor

            retryActionButton.isHidden = true
            retryActionButton.onTap { [weak self] in
                self?.triggerRetry()
            }

            let row = UIStackView(arrangedSubviews: [spinner, captionLabel, retryActionButton])
            row.axis = .horizontal
            row.alignment = .center
            row.spacing = 6
            row.translatesAutoresizingMaskIntoConstraints = false

            pill.addSubview(row)
            addSubview(pill)
            NSLayoutConstraint.activate([
                pill.centerXAnchor.constraint(equalTo: centerXAnchor),
                pill.centerYAnchor.constraint(equalTo: centerYAnchor),
                pill.heightAnchor.constraint(equalToConstant: 30),
                row.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 14),
                row.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -14),
                row.centerYAnchor.constraint(equalTo: pill.centerYAnchor)
            ])
        }

        public override func stateDidChange(from oldState: ShellRefreshFooterState, to newState: ShellRefreshFooterState) {
            onStateChange?(oldState, newState)
            switch newState {
            case .idle:
                spinner.stopAnimating()
                retryActionButton.isHidden = true
                captionLabel.textColor = ShellColor.brandPrimary.uiColor
                captionLabel.text = "✦ 点击或上拉加载更多"
            case .refreshing:
                spinner.startAnimating()
                retryActionButton.isHidden = true
                captionLabel.textColor = ShellColor.brandPrimary.uiColor
                captionLabel.text = "✦ 正在拉取下一页..."
            case .noMoreData:
                spinner.stopAnimating()
                retryActionButton.isHidden = true
                captionLabel.textColor = ShellColor.textSecondary.uiColor
                captionLabel.text = "— 已全部加载完毕 —"
            case let .failed(message):
                spinner.stopAnimating()
                retryActionButton.isHidden = false
                captionLabel.textColor = ShellColor.statusError.uiColor
                captionLabel.text = message
            }
        }
    }

    /// 模拟网络请求耗时（默认 0.6s，便于完整观察下拉刷新悬停与分页加载过程）
    public var simulatedLatency: TimeInterval = 0.6
    public private(set) var isUsingCustomRefreshStyle = false
    private let faultConfig = FaultConfig()
    private let categorySegment = UISegmentedControl(items: ["推荐", "科技", "设计"])
    private let simulateControls = ShellStack(axis: .horizontal, spacing: ShellMetrics.sm)
    private lazy var toggleRefreshStyleButton = ShellButton("自定义样式", variant: .secondary)

    public private(set) var pagedQuery: ShellPagedQuery<String, FeedItem, Int>!
    public private(set) lazy var collectionList: ShellCollectionList<FeedItem, FeedRowView> = {
        ShellCollectionList<FeedItem, FeedRowView>(prefetchOffsetFromEnd: 0) { row, item, _ in
            row.render(item)
        }
        .emptyPlaceholder(title: "暂无内容", subtitle: "下拉或切换分类重试")
        .onSelect { item, _ in
            Shell.hud.toast("已选中：\(item.title)", style: .info)
        }
    }()

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "搜索与分页列表"
        view.backgroundColor = ShellColor.bgCanvas.uiColor

        let faultConfig = self.faultConfig
        let latency = self.simulatedLatency
        pagedQuery = ShellPagedQuery<String, FeedItem, Int> { category, cursor in
            let page = cursor ?? 1
            if latency > 0 {
                try? await Task.sleep(nanoseconds: UInt64(latency * 1_000_000_000))
            }
            if page == 1, await faultConfig.consumeRefreshFailure() {
                throw DemoFeedError(message: "模拟刷新失败：旧内容保留，点顶部重试恢复")
            }
            if page == 3, await faultConfig.consumePage3Failure() {
                throw DemoFeedError(message: "模拟第 3 页失败：前两页可读，点底部重试本页")
            }
            let batch = page == 1 ? await faultConfig.nextBatch() : nil
            let items = (1...6).map { idx in
                let globalIndex = (page - 1) * 6 + idx
                let batchHint = batch.map { " · 第 \($0) 次加载" } ?? ""
                return FeedItem(
                    id: "\(category)-\(globalIndex)",
                    title: "[\(category)] 第 \(page) 页 · 条目 #\(globalIndex)",
                    subtitle: "ShellPagedQuery + ShellCollectionList\(batchHint)"
                )
            }
            let nextCursor: Int? = page < 4 ? (page + 1) : nil
            return ShellPageResult(items: items, nextCursor: nextCursor)
        }

        setupUI()
        collectionList.bind(query: pagedQuery)
        pagedQuery.replace(query: "推荐")
    }

    private func setupUI() {
        categorySegment.selectedSegmentIndex = 0
        categorySegment.addTarget(self, action: #selector(handleCategoryChange), for: .valueChanged)
        categorySegment.translatesAutoresizingMaskIntoConstraints = false

        let failRefreshBtn = ShellButton("模拟刷新失败", variant: .secondary)
        failRefreshBtn.onTap { [weak self] in
            guard let self else { return }
            Task {
                await self.faultConfig.setFailRefreshOnce(true)
                await MainActor.run { _ = self.pagedQuery.refresh() }
            }
        }

        let failPage3Btn = ShellButton("模拟第3页失败", variant: .secondary)
        failPage3Btn.onTap { [weak self] in
            guard let self else { return }
            Task {
                await self.faultConfig.setFailPage3Once(true)
                await MainActor.run {
                    Shell.hud.toast("已开启：加载到第 3 页时将触发底部重试演示", style: .info)
                }
            }
        }

        toggleRefreshStyleButton.onTap { [weak self] in
            self?.toggleCustomRefreshStyle()
        }

        simulateControls.distribution(.fillEqually)
        simulateControls.add([failRefreshBtn, failPage3Btn, toggleRefreshStyleButton])

        view.addSubview(categorySegment)
        view.addSubview(simulateControls)
        view.addSubview(collectionList)

        NSLayoutConstraint.activate([
            categorySegment.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: ShellMetrics.sm),
            categorySegment.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: ShellMetrics.md),
            categorySegment.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -ShellMetrics.md),

            simulateControls.topAnchor.constraint(equalTo: categorySegment.bottomAnchor, constant: ShellMetrics.sm),
            simulateControls.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: ShellMetrics.md),
            simulateControls.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -ShellMetrics.md),

            collectionList.topAnchor.constraint(equalTo: simulateControls.bottomAnchor, constant: ShellMetrics.sm),
            collectionList.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionList.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionList.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor)
        ])
    }

    @objc private func handleCategoryChange() {
        let title = categorySegment.titleForSegment(at: categorySegment.selectedSegmentIndex) ?? "推荐"
        pagedQuery.replace(query: title)
    }

    public func toggleCustomRefreshStyle() {
        isUsingCustomRefreshStyle.toggle()
        if isUsingCustomRefreshStyle {
            collectionList.setRefreshHeader(BrandRefreshHeader(height: 58))
            collectionList.setRefreshFooterProvider { BrandRefreshFooter(height: 46) }
            toggleRefreshStyleButton.setTitle("经典样式", for: .normal)
            Shell.hud.toast("已切换为自定义品牌刷新头尾（继承重写）", style: .success)
        } else {
            collectionList.setRefreshHeader(ShellRefreshHeader())
            collectionList.setRefreshFooterProvider(nil)
            toggleRefreshStyleButton.setTitle("自定义样式", for: .normal)
            Shell.hud.toast("已恢复默认经典 MJRefresh 样式", style: .info)
        }
    }
}
