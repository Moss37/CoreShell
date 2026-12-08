import CoreShell
import UIKit
import UniformTypeIdentifiers

/// 书架页（全部/本地书架切换、长按菜单置顶/缓存/换源/详情、批量管理多选删除、导入本地 TXT 与首次引导）
@MainActor
public final class ZSBookshelfViewController: UIViewController, UITableViewDataSource, UITableViewDelegate, UIDocumentPickerDelegate {
    private let repository: ZSShelfRepository
    private let filterSegment = UISegmentedControl(items: ["全部书架", "本地书架"])
    private let tableView = UITableView(frame: .zero, style: .plain)
    private let refreshControl = UIRefreshControl()
    private var displayedBooks: [ZSBook] = []
    private var hasPresentedOnboarding = false

    public init(repository: ZSShelfRepository = .shared) {
        self.repository = repository
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ShellColor.bgCanvas.uiColor

        filterSegment.selectedSegmentIndex = 0
        filterSegment.addTarget(self, action: #selector(reloadShelf), for: .valueChanged)
        navigationItem.titleView = filterSegment

        let importItem = UIBarButtonItem(title: "导入TXT", style: .plain, target: self, action: #selector(didTapImportLocalTXT))
        let editItem = UIBarButtonItem(title: "管理", style: .plain, target: self, action: #selector(didTapToggleEdit))
        navigationItem.leftBarButtonItems = [importItem, editItem]

        let searchItem = UIBarButtonItem(barButtonSystemItem: .search, target: self, action: #selector(didTapSearch))
        let sortItem = UIBarButtonItem(image: UIImage(systemName: ZhuiShuConstants.Icons.sort), style: .plain, target: self, action: #selector(didTapSort))
        navigationItem.rightBarButtonItems = [searchItem, sortItem]

        tableView.dataSource = self
        tableView.delegate = self
        tableView.allowsMultipleSelectionDuringEditing = true
        tableView.rowHeight = ZhuiShuConstants.Reader.shelfRowHeight
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: ZhuiShuConstants.CellID.shelfBook)
        refreshControl.addTarget(self, action: #selector(handlePullRefresh), for: .valueChanged)
        tableView.refreshControl = refreshControl

        view.addSubview(tableView)
        tableView.shell.pinEdges(to: view)
    }

    public override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reloadShelf()
    }

    public override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !hasPresentedOnboarding && !repository.hasCompletedOnboarding() {
            hasPresentedOnboarding = true
            let onboarding = ZSOnboardingViewController(repository: repository) { [weak self] in
                self?.reloadShelf()
            }
            onboarding.modalPresentationStyle = .fullScreen
            present(onboarding, animated: true)
        }
    }

    @objc private func reloadShelf() {
        let all = repository.shelfBooks()
        if filterSegment.selectedSegmentIndex == 1 {
            displayedBooks = all.filter(\.isLocalBook)
        } else {
            displayedBooks = all
        }
        tableView.reloadData()
    }

    @objc private func didTapToggleEdit() {
        if tableView.isEditing {
            if let selected = tableView.indexPathsForSelectedRows, !selected.isEmpty {
                let ids = Set(selected.map { displayedBooks[$0.row].id })
                repository.removeMultipleFromShelf(bookIDs: ids)
                Shell.hud.toast("已批量移除 \(ids.count) 本书", style: .success)
            }
            tableView.setEditing(false, animated: true)
            navigationItem.leftBarButtonItems?[1].title = "管理"
            reloadShelf()
        } else {
            tableView.setEditing(true, animated: true)
            navigationItem.leftBarButtonItems?[1].title = "完成/删除"
        }
    }

    @objc private func handlePullRefresh() {
        reloadShelf()
        refreshControl.endRefreshing()
        Shell.hud.toast("书架已同步最新章节", style: .success)
    }

    @objc private func didTapSearch() {
        navigationController?.pushViewController(ZSSearchViewController(repository: repository), animated: true)
    }

    @objc private func didTapSort() {
        let current = repository.shelfSortOrder()
        let sheet = UIAlertController(title: "书架排序方式", message: "当前：\(current.displayName)", preferredStyle: .actionSheet)
        for order in ZSShelfSortOrder.allCases {
            let prefix = (order == current) ? "✓ " : ""
            sheet.addAction(UIAlertAction(title: prefix + order.displayName, style: .default) { [weak self] _ in
                self?.repository.saveShelfSortOrder(order)
                self?.reloadShelf()
                Shell.hud.toast("已切换为\(order.displayName)", style: .info)
            })
        }
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(sheet, animated: true)
    }

    @objc private func didTapImportLocalTXT() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.plainText])
        picker.delegate = self
        present(picker, animated: true)
    }

    public func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let fileURL = urls.first else { return }
        do {
            let book = try repository.importLocalTXT(fileURL: fileURL)
            reloadShelf()
            Shell.hud.toast("已导入《\(book.title)》（\(book.chapters.count) 章）", style: .success)
        } catch {
            Shell.hud.toast("导入失败：\(error.localizedDescription)", style: .error)
        }
    }

    // MARK: - UITableViewDataSource & Delegate

    public func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        displayedBooks.count
    }

    public func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: ZhuiShuConstants.CellID.shelfBook, for: indexPath)
        let book = displayedBooks[indexPath.row]
        var config = cell.defaultContentConfiguration()
        config.text = (book.isPinned ? "📌 " : "") + book.title
        config.secondaryText = "\(book.author) · 最新：\(book.latestChapterTitle)（第\(book.currentChapterIndex + 1)章）"
        config.secondaryTextProperties.color = .secondaryLabel
        config.secondaryTextProperties.numberOfLines = 1
        config.image = UIImage(systemName: book.isLocalBook ? ZhuiShuConstants.Icons.localDoc : ZhuiShuConstants.Icons.bookClosed)
        config.imageProperties.tintColor = ZhuiShuPalette.color(fromHex: book.coverHexColor)
        cell.contentConfiguration = config
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    public func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        if tableView.isEditing { return }
        tableView.deselectRow(at: indexPath, animated: true)
        let reader = ZSReaderViewController(book: displayedBooks[indexPath.row], repository: repository)
        navigationController?.pushViewController(reader, animated: true)
    }

    public func tableView(
        _ tableView: UITableView,
        contextMenuConfigurationForRowAt indexPath: IndexPath,
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        let book = displayedBooks[indexPath.row]
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            let pinAction = UIAction(
                title: book.isPinned ? "取消置顶" : "置顶书籍",
                image: UIImage(systemName: ZhuiShuConstants.Icons.pin)
            ) { _ in
                self?.repository.togglePin(bookID: book.id)
                self?.reloadShelf()
            }
            let detailAction = UIAction(title: "书籍详情", image: UIImage(systemName: ZhuiShuConstants.Icons.info)) { _ in
                guard let self else { return }
                self.navigationController?.pushViewController(ZSBookDetailViewController(book: book, repository: self.repository), animated: true)
            }
            let cacheAction = UIAction(title: "离线缓存全本", image: UIImage(systemName: ZhuiShuConstants.Icons.download)) { _ in
                Task { @MainActor in
                    guard let self else { return }
                    let progress = await self.repository.cacheChaptersOffline(for: book)
                    Shell.hud.toast("已缓存 \(progress.completed)/\(progress.total) 章", style: .success)
                }
            }
            let deleteAction = UIAction(title: "移出书架", image: UIImage(systemName: ZhuiShuConstants.Icons.trash), attributes: .destructive) { _ in
                self?.repository.removeFromShelf(bookID: book.id)
                self?.reloadShelf()
            }
            return UIMenu(title: book.title, children: [pinAction, detailAction, cacheAction, deleteAction])
        }
    }

    public func tableView(
        _ tableView: UITableView,
        commit editingStyle: UITableViewCell.EditingStyle,
        forRowAt indexPath: IndexPath
    ) {
        guard editingStyle == .delete else { return }
        let removed = displayedBooks[indexPath.row]
        repository.removeFromShelf(bookID: removed.id)
        displayedBooks.remove(at: indexPath.row)
        tableView.deleteRows(at: [indexPath], with: .automatic)
        Shell.hud.toast("已移除《\(removed.title)》", style: .info)
    }
}
