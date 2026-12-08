import CoreShell
import UIKit

/// 排行榜总览页（男生榜 / 女生榜）
@MainActor
public final class ZSRankingViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private let repository: ZSShelfRepository
    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private let maleRanks = ZSCatalogSeedService.rankings().filter { $0.gender == .male }
    private let femaleRanks = ZSCatalogSeedService.rankings().filter { $0.gender == .female }

    public init(repository: ZSShelfRepository = .shared) {
        self.repository = repository
        super.init(nibName: nil, bundle: nil)
        hidesBottomBarWhenPushed = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "排行榜"
        view.backgroundColor = ShellColor.bgCanvas.uiColor
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: ZhuiShuConstants.CellID.rank)
        view.addSubview(tableView)
        tableView.shell.pinEdges(to: view)
    }

    public func numberOfSections(in tableView: UITableView) -> Int { 2 }
    public func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? { section == 0 ? "男生榜" : "女生榜" }
    public func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { section == 0 ? maleRanks.count : femaleRanks.count }

    public func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: ZhuiShuConstants.CellID.rank, for: indexPath)
        let rank = indexPath.section == 0 ? maleRanks[indexPath.row] : femaleRanks[indexPath.row]
        var config = cell.defaultContentConfiguration()
        config.text = rank.title
        config.secondaryText = rank.subtitle
        config.image = UIImage(systemName: ZhuiShuConstants.Icons.trophy)
        config.imageProperties.tintColor = ZhuiShuPalette.brandRed
        cell.contentConfiguration = config
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    public func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let rank = indexPath.section == 0 ? maleRanks[indexPath.row] : femaleRanks[indexPath.row]
        navigationController?.pushViewController(ZSRankDetailViewController(ranking: rank, repository: repository), animated: true)
    }
}

/// 榜单详情列表页
@MainActor
public final class ZSRankDetailViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private let ranking: ZSRankingCategory
    private let repository: ZSShelfRepository
    private let tableView = UITableView(frame: .zero, style: .plain)
    private let books: [ZSBook]

    public init(ranking: ZSRankingCategory, repository: ZSShelfRepository = .shared) {
        self.ranking = ranking
        self.repository = repository
        self.books = ranking.bookIDs.compactMap { ZSCatalogSeedService.bookByID($0) }
        super.init(nibName: nil, bundle: nil)
        hidesBottomBarWhenPushed = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = ranking.title
        view.backgroundColor = ShellColor.bgCanvas.uiColor
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: ZhuiShuConstants.CellID.rankBook)
        view.addSubview(tableView)
        tableView.shell.pinEdges(to: view)
    }

    public func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { books.count }

    public func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: ZhuiShuConstants.CellID.rankBook, for: indexPath)
        let book = books[indexPath.row]
        var config = cell.defaultContentConfiguration()
        config.text = "No.\(indexPath.row + 1)  \(book.title)"
        config.secondaryText = "\(book.author) · \(book.category) · ⭐ \(book.ratingScore) · \(book.wordCountText)"
        cell.contentConfiguration = config
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    public func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        navigationController?.pushViewController(ZSBookDetailViewController(book: books[indexPath.row], repository: repository), animated: true)
    }
}

/// 分类书库详情页（支持全部 / 完结 / 高分筛选）
@MainActor
public final class ZSCategoryDetailViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private let categoryName: String
    private let repository: ZSShelfRepository
    private let segment = UISegmentedControl(items: ["热门", "完结", "高分"])
    private let tableView = UITableView(frame: .zero, style: .plain)
    private var displayedBooks: [ZSBook] = []

    public init(categoryName: String, repository: ZSShelfRepository = .shared) {
        self.categoryName = categoryName
        self.repository = repository
        super.init(nibName: nil, bundle: nil)
        hidesBottomBarWhenPushed = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = categoryName
        view.backgroundColor = ShellColor.bgCanvas.uiColor

        segment.selectedSegmentIndex = 0
        segment.addTarget(self, action: #selector(applyFilter), for: .valueChanged)
        segment.translatesAutoresizingMaskIntoConstraints = false

        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: ZhuiShuConstants.CellID.categoryBook)
        tableView.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(segment)
        view.addSubview(tableView)
        NSLayoutConstraint.activate([
            segment.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            segment.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            segment.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),

            tableView.topAnchor.constraint(equalTo: segment.bottomAnchor, constant: 8),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        applyFilter()
    }

    @objc private func applyFilter() {
        let base = ZSCatalogSeedService.defaultBooks().filter { $0.category == categoryName }
        let pool = base.isEmpty ? ZSCatalogSeedService.defaultBooks() : base
        switch segment.selectedSegmentIndex {
        case 1:
            displayedBooks = pool.filter(\.isCompleted)
        case 2:
            displayedBooks = pool.sorted { $0.ratingScore > $1.ratingScore }
        default:
            displayedBooks = pool.sorted { $0.followerCount > $1.followerCount }
        }
        tableView.reloadData()
    }

    public func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { displayedBooks.count }

    public func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: ZhuiShuConstants.CellID.categoryBook, for: indexPath)
        let book = displayedBooks[indexPath.row]
        var config = cell.defaultContentConfiguration()
        config.text = book.title
        config.secondaryText = "\(book.author) · \(book.isCompleted ? "完结" : "连载") · ⭐ \(book.ratingScore)"
        cell.contentConfiguration = config
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    public func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        navigationController?.pushViewController(ZSBookDetailViewController(book: displayedBooks[indexPath.row], repository: repository), animated: true)
    }
}

/// 主题书单列表页与书单详情页
@MainActor
public final class ZSTopicListViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private let repository: ZSShelfRepository
    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private let topics = ZSCatalogSeedService.themeTopics()

    public init(repository: ZSShelfRepository = .shared) {
        self.repository = repository
        super.init(nibName: nil, bundle: nil)
        hidesBottomBarWhenPushed = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "主题书单"
        view.backgroundColor = ShellColor.bgCanvas.uiColor
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: ZhuiShuConstants.CellID.topic)
        view.addSubview(tableView)
        tableView.shell.pinEdges(to: view)
    }

    public func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { topics.count }

    public func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: ZhuiShuConstants.CellID.topic, for: indexPath)
        let topic = topics[indexPath.row]
        var config = cell.defaultContentConfiguration()
        config.text = "[\(topic.tag)] \(topic.title)"
        config.secondaryText = "书单主：\(topic.curator) · \(topic.bookIDs.count) 本书 · \(topic.collectorCount) 人收藏"
        config.secondaryTextProperties.numberOfLines = 2
        cell.contentConfiguration = config
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    public func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        navigationController?.pushViewController(ZSTopicDetailViewController(topic: topics[indexPath.row], repository: repository), animated: true)
    }
}

@MainActor
public final class ZSTopicDetailViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private let topic: ZSThemeTopic
    private let repository: ZSShelfRepository
    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private let books: [ZSBook]

    public init(topic: ZSThemeTopic, repository: ZSShelfRepository = .shared) {
        self.topic = topic
        self.repository = repository
        self.books = topic.bookIDs.compactMap { ZSCatalogSeedService.bookByID($0) }
        super.init(nibName: nil, bundle: nil)
        hidesBottomBarWhenPushed = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "书单详情"
        view.backgroundColor = ShellColor.bgCanvas.uiColor
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "一键全收", style: .plain, target: self, action: #selector(didTapCollectAll))

        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: ZhuiShuConstants.CellID.topicBook)
        view.addSubview(tableView)
        tableView.shell.pinEdges(to: view)
    }

    @objc private func didTapCollectAll() {
        for book in books {
            repository.addToShelf(book)
        }
        Shell.hud.toast("已将书单中 \(books.count) 本书全部加入书架", style: .success)
    }

    public func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        "\(topic.title)\n\(topic.description)"
    }

    public func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { books.count }

    public func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: ZhuiShuConstants.CellID.topicBook, for: indexPath)
        let book = books[indexPath.row]
        var config = cell.defaultContentConfiguration()
        config.text = book.title
        config.secondaryText = "\(book.author) · \(book.summary)"
        config.secondaryTextProperties.numberOfLines = 2
        cell.contentConfiguration = config
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    public func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        navigationController?.pushViewController(ZSBookDetailViewController(book: books[indexPath.row], repository: repository), animated: true)
    }
}
