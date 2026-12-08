import CoreShell
import UIKit

/// 书城精选页（男/女频切换、排行榜、主题书单、分类频道与热门追更榜）
@MainActor
public final class ZSBookStoreViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private let repository: ZSShelfRepository
    private let genderSegment = UISegmentedControl(items: ["男生频", "女生频"])
    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private var selectedGender: ZSGenderPreference
    private var channelBooks: [ZSBook] = []

    public init(repository: ZSShelfRepository = .shared) {
        self.repository = repository
        self.selectedGender = repository.preferredGender()
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ShellColor.bgCanvas.uiColor

        genderSegment.selectedSegmentIndex = selectedGender == .male ? 0 : 1
        genderSegment.addTarget(self, action: #selector(didChangeGender), for: .valueChanged)
        navigationItem.titleView = genderSegment
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .search, target: self, action: #selector(didTapSearch))

        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: ZhuiShuConstants.CellID.storeBook)
        view.addSubview(tableView)
        tableView.shell.pinEdges(to: view)
        reloadChannelData()
    }

    @objc private func didChangeGender() {
        selectedGender = genderSegment.selectedSegmentIndex == 0 ? .male : .female
        reloadChannelData()
    }

    private func reloadChannelData() {
        channelBooks = ZSCatalogSeedService.defaultBooks().filter { $0.gender == selectedGender }
        tableView.reloadData()
    }

    @objc private func didTapSearch() {
        navigationController?.pushViewController(ZSSearchViewController(repository: repository), animated: true)
    }

    public func numberOfSections(in tableView: UITableView) -> Int { 3 }

    public func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch section {
        case 0: return "快捷入口"
        case 1: return "\(selectedGender.displayName)热门追更"
        default: return "\(selectedGender.displayName)分类频道"
        }
    }

    public func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch section {
        case 0: return 2
        case 1: return channelBooks.count
        default:
            return selectedGender == .male ? ZSCatalogSeedService.maleCategories.count : ZSCatalogSeedService.femaleCategories.count
        }
    }

    public func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: ZhuiShuConstants.CellID.storeBook, for: indexPath)
        var config = cell.defaultContentConfiguration()
        switch indexPath.section {
        case 0:
            if indexPath.row == 0 {
                config.text = "追书排行榜"
                config.secondaryText = "热搜榜 · 口碑神作榜 · 完结精品榜"
                config.image = UIImage(systemName: ZhuiShuConstants.Icons.trophy)
            } else {
                config.text = "主题书单"
                config.secondaryText = "老书虫精选书单 · 一键全收书架"
                config.image = UIImage(systemName: ZhuiShuConstants.Icons.topic)
            }
            config.imageProperties.tintColor = ZhuiShuPalette.brandRed
        case 1:
            let book = channelBooks[indexPath.row]
            config.text = book.title
            config.secondaryText = "\(book.author) · \(book.category) · ⭐ \(book.ratingScore) · \(book.wordCountText)"
            config.image = UIImage(systemName: ZhuiShuConstants.Icons.book)
            config.imageProperties.tintColor = ZhuiShuPalette.color(fromHex: book.coverHexColor)
        default:
            let cats = selectedGender == .male ? ZSCatalogSeedService.maleCategories : ZSCatalogSeedService.femaleCategories
            let cat = cats[indexPath.row]
            config.text = cat.name
            config.secondaryText = cat.countText
            config.image = UIImage(systemName: ZhuiShuConstants.Icons.category)
            config.imageProperties.tintColor = ZhuiShuPalette.brandRed
        }
        cell.contentConfiguration = config
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    public func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch indexPath.section {
        case 0:
            if indexPath.row == 0 {
                navigationController?.pushViewController(ZSRankingViewController(repository: repository), animated: true)
            } else {
                navigationController?.pushViewController(ZSTopicListViewController(repository: repository), animated: true)
            }
        case 1:
            navigationController?.pushViewController(ZSBookDetailViewController(book: channelBooks[indexPath.row], repository: repository), animated: true)
        default:
            let cats = selectedGender == .male ? ZSCatalogSeedService.maleCategories : ZSCatalogSeedService.femaleCategories
            let name = cats[indexPath.row].name
            navigationController?.pushViewController(ZSCategoryDetailViewController(categoryName: name, repository: repository), animated: true)
        }
    }
}

/// 书城搜索范围
public enum ZSSearchScope: Int, Equatable, Sendable {
    case store = 0
    case bookSources = 1
}

/// 书城搜索查询条件（由 `ShellPagedQuery` 统一管理代际与分页）
public struct ZSSearchQuery: Equatable, Sendable {
    public let keyword: String
    public let scope: ZSSearchScope

    public init(keyword: String, scope: ZSSearchScope) {
        self.keyword = keyword
        self.scope = scope
    }
}

/// 书城/全网书源统一搜索结果条目
public struct ZSSearchResultItem: Equatable, Sendable {
    public let id: String
    public let book: ZSBook
    public let sourceName: String?
    public let sourceEncoding: String?

    public init(book: ZSBook, sourceName: String? = nil, sourceEncoding: String? = nil) {
        self.id = sourceName.map { "\($0)::\(book.id)" } ?? book.id
        self.book = book
        self.sourceName = sourceName
        self.sourceEncoding = sourceEncoding
    }
}

/// 搜索页当前展示模式（公开供测试断言）
public enum ZSSearchDisplayMode: Equatable, Sendable {
    case idle
    case suggestions(query: String, items: [String])
    case results(ZSSearchQuery)
}

/// 可注入的书城搜索数据源（生产默认使用本地书库 + `ZSApiService`，测试可注入可控乱序/分页失败实现）
public protocol ZSSearchDataSource: Sendable {
    func autoComplete(query: String, scope: ZSSearchScope) async -> [String]
    func search(query: ZSSearchQuery, cursor: Int?) async throws -> ShellPageResult<ZSSearchResultItem, Int>
}

/// 追书神器默认搜索数据源
public struct ZSDefaultSearchDataSource: ZSSearchDataSource {
    private let repository: ZSShelfRepository
    private let allBooks: [ZSBook]
    private let pageSize: Int

    public init(
        repository: ZSShelfRepository = .shared,
        allBooks: [ZSBook] = ZSCatalogSeedService.defaultBooks(),
        pageSize: Int = 20
    ) {
        self.repository = repository
        self.allBooks = allBooks
        self.pageSize = max(1, pageSize)
    }

    public func autoComplete(query: String, scope: ZSSearchScope) async -> [String] {
        await ZSApiService.shared.autoComplete(query: query)
    }

    public func search(query: ZSSearchQuery, cursor: Int?) async throws -> ShellPageResult<ZSSearchResultItem, Int> {
        let lower = query.keyword.lowercased()
        let allItems: [ZSSearchResultItem]
        switch query.scope {
        case .store:
            allItems = allBooks
                .filter { book in
                    book.title.lowercased().contains(lower)
                        || book.author.lowercased().contains(lower)
                        || book.category.lowercased().contains(lower)
                        || book.tags.contains(where: { $0.lowercased().contains(lower) })
                }
                .map { ZSSearchResultItem(book: $0) }
        case .bookSources:
            allItems = repository.searchAcrossBookSources(keyword: query.keyword).map { hit in
                ZSSearchResultItem(
                    book: hit.book,
                    sourceName: hit.source.name,
                    sourceEncoding: hit.source.searchEncoding.rawValue.uppercased()
                )
            }
        }

        let offset = max(0, cursor ?? 0)
        guard offset < allItems.count else {
            return ShellPageResult(items: [], nextCursor: nil)
        }
        let end = min(offset + pageSize, allItems.count)
        let slice = Array(allItems[offset..<end])
        let nextCursor = end < allItems.count ? end : nil
        return ShellPageResult(items: slice, nextCursor: nextCursor)
    }
}

/// 搜索结果单元格视图（供 `ShellCollectionList` 渲染）
@MainActor
public final class ZSSearchResultRowView: UIView {
    private let card = ShellCard(
        spacing: 4,
        insets: UIEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
    )
    private let titleLabel = ShellLabel(style: .body, color: .textPrimary)
    private let detailLabel = ShellLabel(style: .caption, color: .textSecondary)

    public override init(frame: CGRect) {
        super.init(frame: frame)
        titleLabel.numberOfLines = 1
        detailLabel.numberOfLines = 2
        card.contentStack.add([titleLabel, detailLabel])
        addSubview(card)
        card.shell.pinEdges(to: self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public func render(_ item: ZSSearchResultItem) {
        if let sourceName = item.sourceName {
            titleLabel.text = "[\(sourceName)] \(item.book.title)"
            detailLabel.text = "\(item.book.author) · 编码: \(item.sourceEncoding ?? "UTF-8")"
        } else {
            titleLabel.text = item.book.title
            detailLabel.text = "\(item.book.author) · \(item.book.category) · ⭐ \(item.book.ratingScore)"
        }
    }
}

/// 搜索页（统一查询状态 + 防过期联想补全 + `ShellPagedQuery` 分页结果列表 + 热门推荐 + 可清空搜索历史）
@MainActor
public final class ZSSearchViewController: UIViewController, UISearchBarDelegate, UITableViewDataSource, UITableViewDelegate {
    private let repository: ZSShelfRepository
    private let dataSource: any ZSSearchDataSource
    private let searchBar = UISearchBar()
    private let scopeSegment = UISegmentedControl(items: ["书城书库", "全网书源"])
    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private let debouncer: ShellDebouncer

    public let pagedQuery: ShellPagedQuery<ZSSearchQuery, ZSSearchResultItem, Int>
    public private(set) lazy var resultList: ShellCollectionList<ZSSearchResultItem, ZSSearchResultRowView> = {
        ShellCollectionList<ZSSearchResultItem, ZSSearchResultRowView>(
            layout: ShellCollectionList<ZSSearchResultItem, ZSSearchResultRowView>.makeVerticalListLayout(
                estimatedHeight: 72,
                spacing: ShellMetrics.sm,
                insets: NSDirectionalEdgeInsets(top: ShellMetrics.sm, leading: ShellMetrics.md, bottom: ShellMetrics.md, trailing: ShellMetrics.md)
            ),
            prefetchOffsetFromEnd: 2
        ) { row, item, _ in
            row.render(item)
        }
        .emptyPlaceholder(title: "未找到相关书籍", subtitle: "尝试更换关键词或切换全网书源")
        .onSelect { [weak self] item, _ in
            guard let self else { return }
            self.navigationController?.pushViewController(
                ZSBookDetailViewController(book: item.book, repository: self.repository),
                animated: true
            )
        }
    }()

    public private(set) var displayMode: ZSSearchDisplayMode = .idle
    private var currentInputKeyword: String = ""
    private var currentScope: ZSSearchScope = .store
    private var isSearchSubmitted = false
    private var isAwaitingSuggestion = false
    private var suggestionRequestID: UInt64 = 0
    private var suggestionTask: Task<Void, Never>?
    private var history: [String] = []

    public init(
        repository: ZSShelfRepository = .shared,
        initialKeyword: String? = nil,
        dataSource: (any ZSSearchDataSource)? = nil,
        debounceDelay: TimeInterval = ZhuiShuConstants.Limits.searchDebounceSeconds
    ) {
        let resolvedDataSource = dataSource ?? ZSDefaultSearchDataSource(repository: repository)
        self.repository = repository
        self.dataSource = resolvedDataSource
        self.debouncer = ShellDebouncer(delay: debounceDelay)
        self.pagedQuery = ShellPagedQuery { query, cursor in
            try await resolvedDataSource.search(query: query, cursor: cursor)
        }
        super.init(nibName: nil, bundle: nil)
        hidesBottomBarWhenPushed = true
        if let initialKeyword, !initialKeyword.isEmpty {
            searchBar.text = initialKeyword
            currentInputKeyword = initialKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    deinit {
        suggestionTask?.cancel()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ShellColor.bgCanvas.uiColor

        searchBar.placeholder = "输入书名、作者或分类..."
        searchBar.delegate = self
        navigationItem.titleView = searchBar
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "清空历史", style: .plain, target: self, action: #selector(didTapClearHistory))

        scopeSegment.selectedSegmentIndex = currentScope.rawValue
        scopeSegment.addTarget(self, action: #selector(didChangeScope), for: .valueChanged)
        scopeSegment.translatesAutoresizingMaskIntoConstraints = false

        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: ZhuiShuConstants.CellID.search)
        tableView.translatesAutoresizingMaskIntoConstraints = false

        resultList.bind(query: pagedQuery)
        resultList.isHidden = true

        view.addSubview(scopeSegment)
        view.addSubview(tableView)
        view.addSubview(resultList)
        NSLayoutConstraint.activate([
            scopeSegment.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            scopeSegment.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            scopeSegment.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),

            tableView.topAnchor.constraint(equalTo: scopeSegment.bottomAnchor, constant: 8),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            resultList.topAnchor.constraint(equalTo: scopeSegment.bottomAnchor, constant: 8),
            resultList.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            resultList.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            resultList.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        history = repository.searchHistory()
        if let initial = searchBar.text, !initial.isEmpty {
            submitSearch(keyword: initial)
        } else {
            applyDisplayMode(.idle)
        }
    }

    // MARK: - 公开交互入口（供 UI 事件与确定性测试复用）

    public func updateSearchText(_ text: String) {
        searchBar.text = text
        handleInputChange(text)
    }

    public func selectScope(_ scope: ZSSearchScope) {
        scopeSegment.selectedSegmentIndex = scope.rawValue
        handleScopeChange(scope)
    }

    @discardableResult
    public func submitSearch(keyword: String) -> Task<Void, Never>? {
        invalidateSuggestions()
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        currentInputKeyword = trimmed
        searchBar.text = keyword

        guard !trimmed.isEmpty else {
            isSearchSubmitted = false
            pagedQuery.reset()
            history = repository.searchHistory()
            applyDisplayMode(.idle)
            return nil
        }

        isSearchSubmitted = true
        repository.recordSearchKeyword(trimmed)
        history = repository.searchHistory()

        let query = ZSSearchQuery(keyword: trimmed, scope: currentScope)
        applyDisplayMode(.results(query))
        return pagedQuery.replace(query: query)
    }

    @objc private func didChangeScope() {
        let nextScope = ZSSearchScope(rawValue: scopeSegment.selectedSegmentIndex) ?? .store
        handleScopeChange(nextScope)
    }

    @objc private func didTapClearHistory() {
        repository.clearSearchHistory()
        history = []
        if case .idle = displayMode {
            tableView.reloadData()
        }
        Shell.hud.toast("搜索历史已清空", style: .info)
    }

    // MARK: - 统一失效与调度规则

    private func invalidateSuggestions() {
        debouncer.cancel()
        suggestionTask?.cancel()
        suggestionTask = nil
        isAwaitingSuggestion = false
        suggestionRequestID &+= 1
    }

    private func handleScopeChange(_ nextScope: ZSSearchScope) {
        guard nextScope != currentScope else { return }
        currentScope = nextScope
        invalidateSuggestions()

        let keyword = searchBar.text.orEmpty.trimmingCharacters(in: .whitespacesAndNewlines)
        currentInputKeyword = keyword
        guard !keyword.isEmpty else {
            isSearchSubmitted = false
            pagedQuery.reset()
            applyDisplayMode(.idle)
            return
        }

        if isSearchSubmitted {
            _ = submitSearch(keyword: keyword)
        } else {
            scheduleSuggestions(for: keyword, scope: nextScope)
        }
    }

    private func handleInputChange(_ searchText: String) {
        invalidateSuggestions()
        isSearchSubmitted = false
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        currentInputKeyword = trimmed

        if trimmed.isEmpty {
            pagedQuery.reset()
            history = repository.searchHistory()
            applyDisplayMode(.idle)
            return
        }

        scheduleSuggestions(for: trimmed, scope: currentScope)
    }

    private func scheduleSuggestions(for keyword: String, scope: ZSSearchScope) {
        let requestID = suggestionRequestID
        isAwaitingSuggestion = true

        debouncer.schedule { [weak self] in
            guard let self, self.isSuggestionRequestValid(requestID: requestID, keyword: keyword, scope: scope) else {
                return
            }
            let dataSource = self.dataSource
            self.suggestionTask = Task { @MainActor [weak self] in
                let suggestions = await dataSource.autoComplete(query: keyword, scope: scope)
                guard let self,
                      !Task.isCancelled,
                      self.isSuggestionRequestValid(requestID: requestID, keyword: keyword, scope: scope) else {
                    return
                }
                self.isAwaitingSuggestion = false
                self.suggestionTask = nil
                self.applyDisplayMode(.suggestions(query: keyword, items: suggestions))
            }
        }
    }

    private func isSuggestionRequestValid(requestID: UInt64, keyword: String, scope: ZSSearchScope) -> Bool {
        guard isAwaitingSuggestion,
              !isSearchSubmitted,
              requestID == suggestionRequestID,
              currentInputKeyword == keyword,
              currentScope == scope else {
            return false
        }
        return true
    }

    private func applyDisplayMode(_ mode: ZSSearchDisplayMode) {
        displayMode = mode
        switch mode {
        case .idle, .suggestions:
            resultList.isHidden = true
            tableView.isHidden = false
            tableView.reloadData()
        case .results:
            tableView.isHidden = true
            resultList.isHidden = false
        }
    }

    // MARK: - UISearchBarDelegate

    public func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
        searchBar.resignFirstResponder()
        _ = submitSearch(keyword: searchBar.text.orEmpty)
    }

    public func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
        handleInputChange(searchText)
    }

    // MARK: - UITableViewDataSource & Delegate（仅服务 .idle 与 .suggestions 模式）

    public func numberOfSections(in tableView: UITableView) -> Int {
        switch displayMode {
        case .idle: return 2
        case .suggestions: return 1
        case .results: return 0
        }
    }

    public func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch displayMode {
        case .idle: return section == 0 ? "热门推荐" : "搜索历史"
        case let .suggestions(_, list): return "联想建议 (\(list.count))"
        case .results: return nil
        }
    }

    public func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch displayMode {
        case .idle:
            return section == 0 ? ZSCatalogSeedService.hotSearchWords.count : history.count
        case let .suggestions(_, list):
            return list.count
        case .results:
            return 0
        }
    }

    public func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: ZhuiShuConstants.CellID.search, for: indexPath)
        var config = cell.defaultContentConfiguration()
        switch displayMode {
        case .idle:
            if indexPath.section == 0 {
                config.text = ZSCatalogSeedService.hotSearchWords[indexPath.row]
                config.image = UIImage(systemName: ZhuiShuConstants.Icons.store)
                config.imageProperties.tintColor = ZhuiShuPalette.brandRed
            } else {
                config.text = history[indexPath.row]
                config.image = UIImage(systemName: ZhuiShuConstants.Icons.clock)
            }
        case let .suggestions(_, list):
            config.text = list[indexPath.row]
            config.image = UIImage(systemName: ZhuiShuConstants.Icons.search)
        case .results:
            break
        }
        cell.contentConfiguration = config
        return cell
    }

    public func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch displayMode {
        case .idle:
            let word = indexPath.section == 0 ? ZSCatalogSeedService.hotSearchWords[indexPath.row] : history[indexPath.row]
            _ = submitSearch(keyword: word)
        case let .suggestions(_, list):
            let word = list[indexPath.row]
            _ = submitSearch(keyword: word)
        case .results:
            break
        }
    }
}

/// 书籍详情页（书籍信息卡片 + 加入书架/开始阅读 + 热门书评/发表书评 + 同类推荐）
@MainActor
public final class ZSBookDetailViewController: UIViewController {
    private let book: ZSBook
    private let repository: ZSShelfRepository
    private let scroll = ShellScrollStack(spacing: ShellMetrics.md)
    private let shelfButton = UIButton(type: .system)

    public init(book: ZSBook, repository: ZSShelfRepository = .shared) {
        self.book = book
        self.repository = repository
        super.init(nibName: nil, bundle: nil)
        hidesBottomBarWhenPushed = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "书籍详情"
        view.backgroundColor = ShellColor.bgCanvas.uiColor
        view.addSubview(scroll)
        scroll.shell.pinEdges(to: view.safeAreaLayoutGuide)
        rebuildContent()
    }

    private func rebuildContent() {
        for subview in scroll.arrangedSubviews { subview.removeFromSuperview() }

        let titleLabel = UILabel()
        titleLabel.text = book.title
        titleLabel.font = .systemFont(ofSize: 22, weight: .bold)

        let metaLabel = UILabel()
        metaLabel.text = "\(book.author) · \(book.category) · \(book.wordCountText) · ⭐ \(book.ratingScore) · \(book.isCompleted ? "已完结" : "连载中")"
        metaLabel.font = .systemFont(ofSize: 13)
        metaLabel.textColor = .secondaryLabel
        metaLabel.numberOfLines = 0

        let summaryLabel = UILabel()
        summaryLabel.text = book.summary
        summaryLabel.font = .systemFont(ofSize: 15)
        summaryLabel.numberOfLines = 0

        updateShelfButtonTitle()
        shelfButton.removeTarget(nil, action: nil, for: .allEvents)
        shelfButton.addTarget(self, action: #selector(didTapToggleShelf), for: .touchUpInside)

        var readConfig = UIButton.Configuration.filled()
        readConfig.title = "立即阅读"
        readConfig.baseBackgroundColor = ZhuiShuPalette.brandRed
        let readButton = UIButton(configuration: readConfig, primaryAction: UIAction { [weak self] _ in
            self?.didTapStartReading()
        })

        let btnRow = ShellStack(axis: .horizontal, spacing: ShellMetrics.md, alignment: .fill, distribution: .fillEqually)
            .add([shelfButton, readButton])

        scroll.add([titleLabel, metaLabel, btnRow, summaryLabel])

        // 可点击标签 Chips（点击按标签搜索同类好书）
        if !book.tags.isEmpty {
            let tagButtons = book.tags.prefix(4).map { tag -> UIButton in
                var cfg = UIButton.Configuration.tinted()
                cfg.title = "#\(tag)"
                cfg.cornerStyle = .capsule
                return UIButton(configuration: cfg, primaryAction: UIAction { [weak self] _ in
                    guard let self else { return }
                    let searchVC = ZSSearchViewController(repository: self.repository, initialKeyword: tag)
                    self.navigationController?.pushViewController(searchVC, animated: true)
                })
            }
            let tagRow = ShellStack(axis: .horizontal, spacing: 8, alignment: .fill, distribution: .fillProportionally)
                .add(tagButtons)
            scroll.add(tagRow)
        }

        // 热门书评区 + 发表书评按钮
        let reviewHeader = UILabel()
        let reviews = repository.reviews(for: book.id)
        reviewHeader.text = "热门书评 (\(reviews.count))"
        reviewHeader.font = .systemFont(ofSize: 16, weight: .semibold)

        var writeReviewConfig = UIButton.Configuration.tinted()
        writeReviewConfig.title = "写书评"
        let writeReviewBtn = UIButton(configuration: writeReviewConfig, primaryAction: UIAction { [weak self] _ in
            self?.presentWriteReviewAlert()
        })

        let reviewHeaderRow = ShellStack(axis: .horizontal, spacing: 8, alignment: .center)
            .add([reviewHeader, writeReviewBtn])
        scroll.add(reviewHeaderRow)

        if reviews.isEmpty {
            let emptyLabel = UILabel()
            emptyLabel.text = "暂无书评，快来抢沙发吧～"
            emptyLabel.font = .systemFont(ofSize: 13)
            emptyLabel.textColor = .secondaryLabel
            scroll.add(emptyLabel)
        } else {
            for rev in reviews.prefix(5) {
                let stars = String(repeating: "★", count: rev.rating)
                let label = UILabel()
                label.numberOfLines = 0
                label.font = .systemFont(ofSize: 13)
                label.text = "\(rev.author) \(stars)\n\(rev.content)"
                scroll.add(label)
            }
        }

        // 包含本书的推荐书单
        let matchedTopics = ZSCatalogSeedService.themeTopics().filter { $0.bookIDs.contains(book.id) }
        if !matchedTopics.isEmpty {
            let topicHeader = UILabel()
            topicHeader.text = "包含本书的推荐书单"
            topicHeader.font = .systemFont(ofSize: 16, weight: .semibold)
            scroll.add(topicHeader)

            for topic in matchedTopics {
                var cfg = UIButton.Configuration.tinted()
                cfg.title = "📚 \(topic.title)（\(topic.collectorCount) 人收藏）"
                let btn = UIButton(configuration: cfg, primaryAction: UIAction { [weak self] _ in
                    guard let self else { return }
                    self.navigationController?.pushViewController(ZSTopicDetailViewController(topic: topic, repository: self.repository), animated: true)
                })
                scroll.add(btn)
            }
        }

        // 你可能感兴趣
        let related = ZSCatalogSeedService.defaultBooks().filter { $0.id != book.id }.prefix(3)
        if !related.isEmpty {
            let relatedHeader = UILabel()
            relatedHeader.text = "你可能感兴趣"
            relatedHeader.font = .systemFont(ofSize: 16, weight: .semibold)
            scroll.add(relatedHeader)

            for item in related {
                var cfg = UIButton.Configuration.gray()
                cfg.title = "\(item.title) — \(item.author) (⭐ \(item.ratingScore))"
                let btn = UIButton(configuration: cfg, primaryAction: UIAction { [weak self] _ in
                    guard let self else { return }
                    self.navigationController?.pushViewController(ZSBookDetailViewController(book: item, repository: self.repository), animated: true)
                })
                scroll.add(btn)
            }
        }
    }

    private func presentWriteReviewAlert() {
        let alert = UIAlertController(title: "发表书评", message: "评价《\(book.title)》", preferredStyle: .alert)
        alert.addTextField { $0.placeholder = "评分 1~5（默认 5）"; $0.keyboardType = .numberPad; $0.text = "5" }
        alert.addTextField { $0.placeholder = "写下你的读后感..." }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "发布", style: .default) { [weak self] _ in
            guard let self else { return }
            let scoreText = (alert.textFields?.first?.text).or("5")
            let rawScore = Int(scoreText).or(5)
            let score = max(1, min(5, rawScore))
            guard let text = alert.textFields?.last?.text?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty else { return }
            self.repository.addReview(bookID: self.book.id, rating: score, content: text)
            Shell.hud.toast("书评已发布（\(score) 星）", style: .success)
            self.rebuildContent()
        })
        present(alert, animated: true)
    }

    private func updateShelfButtonTitle() {
        let inShelf = repository.isInShelf(bookID: book.id)
        var config = UIButton.Configuration.tinted()
        config.title = inShelf ? "已在书架（移除）" : "加入书架"
        shelfButton.configuration = config
    }

    @objc private func didTapToggleShelf() {
        if repository.isInShelf(bookID: book.id) {
            repository.removeFromShelf(bookID: book.id)
            Shell.hud.toast("已从书架移除", style: .info)
        } else {
            repository.addToShelf(book)
            Shell.hud.toast("已加入书架", style: .success)
        }
        updateShelfButtonTitle()
    }

    private func didTapStartReading() {
        if !repository.isInShelf(bookID: book.id) {
            repository.addToShelf(book)
            updateShelfButtonTitle()
        }
        navigationController?.pushViewController(ZSReaderViewController(book: book, repository: repository), animated: true)
    }
}
