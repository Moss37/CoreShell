import QuickLook
import UIKit
import UniformTypeIdentifiers

/// 文件类型分类（用于仿微信彩色文档图标与分类筛选）
public enum ShellFileCategory: String, CaseIterable, Equatable, Hashable, Sendable {
    case all = "全部"
    case document = "文档"
    case pdf = "PDF"
    case spreadsheet = "表格"
    case presentation = "演示"
    case archive = "压缩包"
    case media = "音视频"
    case image = "图片"
    case other = "其他"

    public static func classify(fileExtension: String) -> ShellFileCategory {
        switch fileExtension.lowercased() {
        case "pdf":
            return .pdf
        case "doc", "docx", "txt", "md", "rtf", "pages":
            return .document
        case "xls", "xlsx", "csv", "numbers":
            return .spreadsheet
        case "ppt", "pptx", "key":
            return .presentation
        case "zip", "rar", "7z", "tar", "gz", "ipa", "tipa":
            return .archive
        case "mp3", "wav", "m4a", "aac", "flac", "mp4", "mov", "mkv", "m3u", "m3u8":
            return .media
        case "jpg", "jpeg", "png", "gif", "heic", "webp", "svg":
            return .image
        default:
            return .other
        }
    }

    public var badgeText: String {
        switch self {
        case .all: return "ALL"
        case .document: return "DOC"
        case .pdf: return "PDF"
        case .spreadsheet: return "XLS"
        case .presentation: return "PPT"
        case .archive: return "ZIP"
        case .media: return "AV"
        case .image: return "IMG"
        case .other: return "FILE"
        }
    }

    public var badgeColor: UIColor {
        switch self {
        case .all, .other: return UIColor.systemGray
        case .document: return UIColor.systemBlue
        case .pdf: return UIColor.systemRed
        case .spreadsheet: return UIColor(red: 0.03, green: 0.70, blue: 0.35, alpha: 1.0)
        case .presentation: return UIColor.systemOrange
        case .archive: return UIColor.systemPurple
        case .media: return UIColor.systemTeal
        case .image: return UIColor.systemIndigo
        }
    }
}

/// 统一文件选择结果模型
public struct ShellPickedFile: Identifiable, Equatable, Sendable {
    public let id: String
    public let fileURL: URL
    public let fileName: String
    public let fileExtension: String
    public let fileSizeBytes: Int64
    public let modifiedAt: Date?
    public let sourceLabel: String
    public let ownsTemporaryFile: Bool

    public var category: ShellFileCategory {
        ShellFileCategory.classify(fileExtension: fileExtension)
    }

    public var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: max(0, fileSizeBytes), countStyle: .file)
    }

    public init(
        id: String? = nil,
        fileURL: URL,
        fileName: String? = nil,
        fileSizeBytes: Int64? = nil,
        modifiedAt: Date? = nil,
        sourceLabel: String = "本地文件",
        ownsTemporaryFile: Bool = false
    ) {
        self.id = id ?? fileURL.standardizedFileURL.path
        self.fileURL = fileURL
        let resolvedName = fileName ?? fileURL.lastPathComponent
        self.fileName = resolvedName
        self.fileExtension = (resolvedName as NSString).pathExtension.lowercased()

        if let fileSizeBytes {
            self.fileSizeBytes = max(0, fileSizeBytes)
        } else {
            let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
            self.fileSizeBytes = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        }

        if let modifiedAt {
            self.modifiedAt = modifiedAt
        } else {
            let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
            self.modifiedAt = attrs?[.modificationDate] as? Date
        }

        self.sourceLabel = sourceLabel
        self.ownsTemporaryFile = ownsTemporaryFile
    }
}

/// 文件选择统一返回结果
public enum ShellFilePickResult: Equatable, Sendable {
    case completed([ShellPickedFile])
    case cancelled
    case failed(String)
}

/// 文件选择器统一门面
@MainActor
public final class ShellFilePicker {
    public static let shared = ShellFilePicker()

    public let fileStore: ShellMediaFileStore

    public init(fileStore: ShellMediaFileStore = .shared) {
        self.fileStore = fileStore
    }

    /// 弹出仿微信文件选择器（支持聊天文件、沙盒本地文档、以及跳转 iPhone「文件」App / iCloud Drive 导入真实文件）
    public func pickFiles(
        from presenter: UIViewController,
        maxSelectionCount: Int = 9,
        allowedContentTypes: [UTType] = [.item],
        initialChatFiles: [ShellPickedFile] = []
    ) async -> ShellFilePickResult {
        await withCheckedContinuation { continuation in
            let pickerVC = ShellWeChatFilePickerViewController(
                maxSelectionCount: maxSelectionCount,
                allowedContentTypes: allowedContentTypes,
                initialChatFiles: initialChatFiles,
                fileStore: fileStore
            ) { result in
                continuation.resume(returning: result)
            }
            presenter.present(pickerVC, animated: true)
        }
    }
}

/// 仿微信文件选择器控制器：
/// - 顶部导航栏：取消按钮 + 居中来源切换胶囊（聊天文件 / 本地文档 / 手机文件与 iCloud）
/// - 搜索栏 + 横向分类筛选胶囊（全部 / 文档 / PDF / 表格 / 演示 / 压缩包 / 音视频 / 图片）
/// - 微信绿圆形多选框 + 彩色文档类型图标 + 大小/时间/来源副标题 + 快捷预览
/// - 底部已选数量与总大小统计 + 微信绿「发送(N)」按钮
@MainActor
public final class ShellWeChatFilePickerViewController: UIViewController {
    private enum FileSource: Int, CaseIterable {
        case chatFiles
        case localDocuments
        case systemFiles

        var title: String {
            switch self {
            case .chatFiles: return "聊天文件"
            case .localDocuments: return "本地文档"
            case .systemFiles: return "手机文件 / iCloud..."
            }
        }

        var subtitle: String {
            switch self {
            case .chatFiles: return "当前会话或应用内接收的文件"
            case .localDocuments: return "自动扫描应用 Documents 与暂存目录"
            case .systemFiles: return "从 iPhone「文件」App 或 iCloud Drive 选择"
            }
        }
    }

    public let maxSelectionCount: Int
    private let allowedContentTypes: [UTType]
    private let initialChatFiles: [ShellPickedFile]
    private let fileStore: ShellMediaFileStore
    private let completion: @MainActor (ShellFilePickResult) -> Void

    private let wechatGreen = UIColor(red: 0.03, green: 0.76, blue: 0.38, alpha: 1.0)
    private var currentSource: FileSource = .chatFiles
    private var selectedCategory: ShellFileCategory = .all
    private var searchKeyword: String = ""
    private var isSourceDrawerOpen = false
    private var didFinish = false

    private var allSourceFiles: [ShellPickedFile] = []
    public private(set) var filteredFiles: [ShellPickedFile] = []
    private var selectedFileIDs: [String] = []
    private var selectedFilesByID: [String: ShellPickedFile] = [:]
    private var previewURL: URL?

    // UI
    private let topBar = UIView()
    private let cancelButton = UIButton(type: .system)
    private let sourceSwitchButton = UIButton(type: .system)
    private let systemImportButton = UIButton(type: .system)

    private let searchBar = UISearchBar()
    private let categoryScrollView = UIScrollView()
    private let categoryStack = UIStackView()
    private var categoryButtons: [(category: ShellFileCategory, button: UIButton)] = []

    private let tableView = UITableView(frame: .zero, style: .plain)
    private let emptyStack = UIStackView()
    private let emptyLabel = UILabel()
    private let emptyImportButton = ShellButton("从手机文件 / iCloud 选择", variant: .secondary)

    private let bottomBar = UIView()
    private let summaryLabel = UILabel()
    private let sendButton = UIButton(type: .system)

    private let sourceDrawerBackdrop = UIView()
    private let sourceTableView = UITableView(frame: .zero, style: .plain)
    private var sourceDrawerHeightConstraint: NSLayoutConstraint!

    public init(
        maxSelectionCount: Int = 9,
        allowedContentTypes: [UTType] = [.item],
        initialChatFiles: [ShellPickedFile] = [],
        fileStore: ShellMediaFileStore = .shared,
        completion: @escaping @MainActor (ShellFilePickResult) -> Void
    ) {
        self.maxSelectionCount = max(1, maxSelectionCount)
        self.allowedContentTypes = allowedContentTypes.isEmpty ? [.item] : allowedContentTypes
        self.initialChatFiles = initialChatFiles
        self.fileStore = fileStore
        self.completion = completion
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ShellColor.bgCanvas.uiColor
        setupUI()
        loadFiles(for: initialChatFiles.isEmpty ? .localDocuments : .chatFiles)
    }

    // MARK: - 公开可控方法（便于单测与宿主联动）

    public var selectedFiles: [ShellPickedFile] {
        selectedFileIDs.compactMap { selectedFilesByID[$0] }
    }

    public func applySearch(keyword: String) {
        searchKeyword = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        rebuildFilteredFiles()
    }

    public func selectCategory(_ category: ShellFileCategory) {
        selectedCategory = category
        updateCategoryHighlights()
        rebuildFilteredFiles()
    }

    @discardableResult
    public func toggleSelection(for file: ShellPickedFile) -> Bool {
        if let idx = selectedFileIDs.firstIndex(of: file.id) {
            selectedFileIDs.remove(at: idx)
            selectedFilesByID.removeValue(forKey: file.id)
            updateBottomBar()
            tableView.reloadData()
            return true
        }
        guard selectedFileIDs.count < maxSelectionCount else {
            Shell.hud.toast("最多只能选择 \(maxSelectionCount) 个文件", style: .warning)
            return false
        }
        selectedFileIDs.append(file.id)
        selectedFilesByID[file.id] = file
        updateBottomBar()
        tableView.reloadData()
        return true
    }

    // MARK: - 数据源加载与过滤

    private func loadFiles(for source: FileSource) {
        if source == .systemFiles {
            presentSystemDocumentPicker()
            return
        }
        currentSource = source
        updateSourceSwitchTitle()
        switch source {
        case .chatFiles:
            allSourceFiles = initialChatFiles
        case .localDocuments:
            allSourceFiles = Self.scanLocalSandboxFiles(fileStore: fileStore)
        case .systemFiles:
            break
        }
        rebuildFilteredFiles()
        sourceTableView.reloadData()
    }

    private func rebuildFilteredFiles() {
        filteredFiles = allSourceFiles.filter { file in
            let matchesCategory = (selectedCategory == .all) || (file.category == selectedCategory)
            let matchesKeyword = searchKeyword.isEmpty
                || file.fileName.localizedCaseInsensitiveContains(searchKeyword)
                || file.fileExtension.localizedCaseInsensitiveContains(searchKeyword)
            return matchesCategory && matchesKeyword
        }
        emptyStack.isHidden = !filteredFiles.isEmpty
        emptyLabel.text = searchKeyword.isEmpty
            ? "当前目录暂无文件"
            : "未找到包含“\(searchKeyword)”的文件"
        tableView.reloadData()
        updateBottomBar()
    }

    private static func scanLocalSandboxFiles(fileStore: ShellMediaFileStore) -> [ShellPickedFile] {
        let fm = FileManager.default
        var directories: [(url: URL, label: String)] = []
        if let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first {
            directories.append((docs, "文档目录"))
        }
        directories.append((fileStore.stagingDirectoryURL, "最近暂存"))

        var collected: [ShellPickedFile] = []
        var seenPaths: Set<String> = []
        for (dirURL, label) in directories {
            guard let items = try? fm.contentsOfDirectory(
                at: dirURL,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for url in items {
                let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey])
                guard values?.isRegularFile == true else { continue }
                let key = url.standardizedFileURL.path
                guard seenPaths.insert(key).inserted else { continue }
                collected.append(ShellPickedFile(
                    fileURL: url,
                    fileSizeBytes: Int64(values?.fileSize ?? 0),
                    modifiedAt: values?.contentModificationDate,
                    sourceLabel: label,
                    ownsTemporaryFile: false
                ))
            }
        }
        return collected.sorted { ($0.modifiedAt ?? .distantPast) > ($1.modifiedAt ?? .distantPast) }
    }

    // MARK: - 拉起手机文件 / iCloud Drive

    @objc private func presentSystemDocumentPicker() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: allowedContentTypes, asCopy: false)
        picker.allowsMultipleSelection = (maxSelectionCount > 1)
        picker.delegate = self
        present(picker, animated: true)
    }

    // MARK: - 顶部来源切换抽屉

    @objc private func handleSourceSwitchTap() {
        setSourceDrawer(open: !isSourceDrawerOpen)
    }

    @objc private func handleDrawerBackdropTap() {
        setSourceDrawer(open: false)
    }

    private func setSourceDrawer(open: Bool) {
        isSourceDrawerOpen = open
        updateSourceSwitchTitle()
        if open {
            sourceDrawerBackdrop.isHidden = false
            sourceDrawerBackdrop.alpha = 0
        }
        sourceDrawerHeightConstraint.constant = open ? CGFloat(FileSource.allCases.count * 62) : 0
        UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseOut]) {
            self.sourceDrawerBackdrop.alpha = open ? 1 : 0
            self.view.layoutIfNeeded()
        } completion: { _ in
            if !open {
                self.sourceDrawerBackdrop.isHidden = true
            }
        }
    }

    private func updateSourceSwitchTitle() {
        let arrow = isSourceDrawerOpen ? " ▴" : " ▾"
        sourceSwitchButton.setTitle(currentSource.title + arrow, for: .normal)
    }

    private func updateCategoryHighlights() {
        for pair in categoryButtons {
            let isSelected = (pair.category == selectedCategory)
            pair.button.backgroundColor = isSelected ? wechatGreen.withAlphaComponent(0.14) : ShellColor.bgSurface.uiColor
            pair.button.setTitleColor(isSelected ? wechatGreen : ShellColor.textSecondary.uiColor, for: .normal)
            pair.button.layer.borderColor = isSelected ? wechatGreen.cgColor : ShellColor.divider.uiColor.cgColor
        }
    }

    private func updateBottomBar() {
        let files = selectedFiles
        let count = files.count
        let totalBytes = files.reduce(Int64(0)) { $0 + $1.fileSizeBytes }
        if count > 0 {
            let formatted = ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
            summaryLabel.text = "已选 \(count)/\(maxSelectionCount) 个 · 共 \(formatted)"
            summaryLabel.textColor = ShellColor.textPrimary.uiColor
        } else {
            summaryLabel.text = "请选择要发送的文件"
            summaryLabel.textColor = ShellColor.textSecondary.uiColor
        }

        sendButton.isEnabled = count > 0
        sendButton.backgroundColor = count > 0 ? wechatGreen : ShellColor.divider.uiColor
        sendButton.setTitleColor(count > 0 ? .white : ShellColor.textSecondary.uiColor, for: .normal)
        sendButton.setTitle(count > 0 ? "发送(\(count))" : "发送", for: .normal)
    }

    @objc private func handleCancelTap() {
        finish(with: .cancelled)
    }

    @objc private func handleSendTap() {
        let files = selectedFiles
        guard !files.isEmpty else { return }
        finish(with: .completed(files))
    }

    private func finish(with result: ShellFilePickResult) {
        guard !didFinish else { return }
        didFinish = true
        dismiss(animated: true) { [completion] in
            completion(result)
        }
    }

    private func previewFile(_ file: ShellPickedFile) {
        guard FileManager.default.fileExists(atPath: file.fileURL.path) else {
            Shell.hud.toast("示例文件（\(file.fileName) · \(file.formattedSize)）", style: .info)
            return
        }
        previewURL = file.fileURL
        let ql = QLPreviewController()
        ql.dataSource = self
        present(ql, animated: true)
    }

    // MARK: - UI 搭建

    private func setupUI() {
        // 顶部栏
        topBar.backgroundColor = ShellColor.bgSurface.uiColor
        topBar.translatesAutoresizingMaskIntoConstraints = false

        cancelButton.setTitle("取消", for: .normal)
        cancelButton.setTitleColor(ShellColor.textPrimary.uiColor, for: .normal)
        cancelButton.titleLabel?.font = .systemFont(ofSize: 16)
        cancelButton.addTarget(self, action: #selector(handleCancelTap), for: .touchUpInside)
        cancelButton.translatesAutoresizingMaskIntoConstraints = false

        sourceSwitchButton.setTitle("聊天文件 ▾", for: .normal)
        sourceSwitchButton.setTitleColor(ShellColor.textPrimary.uiColor, for: .normal)
        sourceSwitchButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
        sourceSwitchButton.backgroundColor = ShellColor.bgCanvas.uiColor
        sourceSwitchButton.layer.cornerRadius = 15
        sourceSwitchButton.contentEdgeInsets = UIEdgeInsets(top: 5, left: 14, bottom: 5, right: 14)
        sourceSwitchButton.addTarget(self, action: #selector(handleSourceSwitchTap), for: .touchUpInside)
        sourceSwitchButton.translatesAutoresizingMaskIntoConstraints = false

        systemImportButton.setImage(UIImage(systemName: "folder.badge.plus"), for: .normal)
        systemImportButton.tintColor = wechatGreen
        systemImportButton.accessibilityLabel = "从手机文件或 iCloud 导入"
        systemImportButton.addTarget(self, action: #selector(presentSystemDocumentPicker), for: .touchUpInside)
        systemImportButton.translatesAutoresizingMaskIntoConstraints = false

        topBar.addSubview(cancelButton)
        topBar.addSubview(sourceSwitchButton)
        topBar.addSubview(systemImportButton)

        // 搜索栏
        searchBar.placeholder = "搜索文件名或扩展名"
        searchBar.searchBarStyle = .minimal
        searchBar.delegate = self
        searchBar.translatesAutoresizingMaskIntoConstraints = false

        // 分类筛选胶囊栏
        categoryScrollView.showsHorizontalScrollIndicator = false
        categoryScrollView.translatesAutoresizingMaskIntoConstraints = false
        categoryStack.axis = .horizontal
        categoryStack.spacing = 8
        categoryStack.alignment = .center
        categoryStack.translatesAutoresizingMaskIntoConstraints = false
        categoryScrollView.addSubview(categoryStack)

        for category in ShellFileCategory.allCases where category != .other {
            let btn = UIButton(type: .system)
            btn.setTitle(category.rawValue, for: .normal)
            btn.titleLabel?.font = .systemFont(ofSize: 13, weight: .medium)
            btn.layer.cornerRadius = 14
            btn.layer.borderWidth = 0.8
            btn.contentEdgeInsets = UIEdgeInsets(top: 5, left: 12, bottom: 5, right: 12)
            btn.addAction(UIAction { [weak self] _ in
                self?.selectCategory(category)
            }, for: .touchUpInside)
            categoryStack.addArrangedSubview(btn)
            categoryButtons.append((category, btn))
        }
        updateCategoryHighlights()

        // 文件列表
        tableView.backgroundColor = ShellColor.bgCanvas.uiColor
        tableView.rowHeight = 68
        tableView.keyboardDismissMode = .onDrag
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(WeChatFileRowCell.self, forCellReuseIdentifier: WeChatFileRowCell.reuseID)
        tableView.translatesAutoresizingMaskIntoConstraints = false

        // 空状态
        emptyStack.axis = .vertical
        emptyStack.alignment = .center
        emptyStack.spacing = 12
        emptyStack.isHidden = true
        emptyStack.translatesAutoresizingMaskIntoConstraints = false
        emptyLabel.font = .systemFont(ofSize: 15)
        emptyLabel.textColor = ShellColor.textSecondary.uiColor
        emptyImportButton.onTap { [weak self] in
            self?.presentSystemDocumentPicker()
        }
        emptyStack.addArrangedSubview(emptyLabel)
        emptyStack.addArrangedSubview(emptyImportButton)

        // 底部发送栏
        bottomBar.backgroundColor = ShellColor.bgSurface.uiColor
        bottomBar.translatesAutoresizingMaskIntoConstraints = false
        let bottomDivider = UIView()
        bottomDivider.backgroundColor = ShellColor.divider.uiColor
        bottomDivider.translatesAutoresizingMaskIntoConstraints = false
        bottomBar.addSubview(bottomDivider)

        summaryLabel.font = .systemFont(ofSize: 13, weight: .medium)
        summaryLabel.translatesAutoresizingMaskIntoConstraints = false

        sendButton.setTitle("发送", for: .normal)
        sendButton.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        sendButton.layer.cornerRadius = 6
        sendButton.contentEdgeInsets = UIEdgeInsets(top: 7, left: 16, bottom: 7, right: 16)
        sendButton.addTarget(self, action: #selector(handleSendTap), for: .touchUpInside)
        sendButton.translatesAutoresizingMaskIntoConstraints = false

        bottomBar.addSubview(summaryLabel)
        bottomBar.addSubview(sendButton)

        // 来源切换抽屉
        sourceDrawerBackdrop.backgroundColor = UIColor.black.withAlphaComponent(0.35)
        sourceDrawerBackdrop.isHidden = true
        sourceDrawerBackdrop.translatesAutoresizingMaskIntoConstraints = false
        let backdropTap = UITapGestureRecognizer(target: self, action: #selector(handleDrawerBackdropTap))
        backdropTap.cancelsTouchesInView = false
        sourceDrawerBackdrop.addGestureRecognizer(backdropTap)

        sourceTableView.backgroundColor = ShellColor.bgSurface.uiColor
        sourceTableView.rowHeight = 62
        sourceTableView.isScrollEnabled = false
        sourceTableView.dataSource = self
        sourceTableView.delegate = self
        sourceTableView.register(UITableViewCell.self, forCellReuseIdentifier: "SourceRowCell")
        sourceTableView.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(searchBar)
        view.addSubview(categoryScrollView)
        view.addSubview(tableView)
        view.addSubview(emptyStack)
        view.addSubview(bottomBar)
        view.addSubview(topBar)
        view.addSubview(sourceDrawerBackdrop)
        view.addSubview(sourceTableView)

        sourceDrawerHeightConstraint = sourceTableView.heightAnchor.constraint(equalToConstant: 0)

        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: view.topAnchor),
            topBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            topBar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 48),

            cancelButton.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 16),
            cancelButton.bottomAnchor.constraint(equalTo: topBar.bottomAnchor, constant: -10),

            sourceSwitchButton.centerXAnchor.constraint(equalTo: topBar.centerXAnchor),
            sourceSwitchButton.centerYAnchor.constraint(equalTo: cancelButton.centerYAnchor),

            systemImportButton.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -16),
            systemImportButton.centerYAnchor.constraint(equalTo: cancelButton.centerYAnchor),
            systemImportButton.widthAnchor.constraint(equalToConstant: 36),
            systemImportButton.heightAnchor.constraint(equalToConstant: 36),

            searchBar.topAnchor.constraint(equalTo: topBar.bottomAnchor, constant: 4),
            searchBar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            searchBar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),

            categoryScrollView.topAnchor.constraint(equalTo: searchBar.bottomAnchor, constant: 2),
            categoryScrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            categoryScrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            categoryScrollView.heightAnchor.constraint(equalToConstant: 38),

            categoryStack.leadingAnchor.constraint(equalTo: categoryScrollView.contentLayoutGuide.leadingAnchor, constant: 14),
            categoryStack.trailingAnchor.constraint(equalTo: categoryScrollView.contentLayoutGuide.trailingAnchor, constant: -14),
            categoryStack.topAnchor.constraint(equalTo: categoryScrollView.contentLayoutGuide.topAnchor),
            categoryStack.bottomAnchor.constraint(equalTo: categoryScrollView.contentLayoutGuide.bottomAnchor),
            categoryStack.heightAnchor.constraint(equalTo: categoryScrollView.frameLayoutGuide.heightAnchor),

            bottomBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bottomBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bottomBar.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            bottomBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -54),

            bottomDivider.topAnchor.constraint(equalTo: bottomBar.topAnchor),
            bottomDivider.leadingAnchor.constraint(equalTo: bottomBar.leadingAnchor),
            bottomDivider.trailingAnchor.constraint(equalTo: bottomBar.trailingAnchor),
            bottomDivider.heightAnchor.constraint(equalToConstant: 0.5),

            summaryLabel.leadingAnchor.constraint(equalTo: bottomBar.leadingAnchor, constant: 16),
            summaryLabel.topAnchor.constraint(equalTo: bottomBar.topAnchor, constant: 18),

            sendButton.trailingAnchor.constraint(equalTo: bottomBar.trailingAnchor, constant: -16),
            sendButton.centerYAnchor.constraint(equalTo: summaryLabel.centerYAnchor),

            tableView.topAnchor.constraint(equalTo: categoryScrollView.bottomAnchor, constant: 6),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: bottomBar.topAnchor),

            emptyStack.centerXAnchor.constraint(equalTo: tableView.centerXAnchor),
            emptyStack.centerYAnchor.constraint(equalTo: tableView.centerYAnchor),

            sourceDrawerBackdrop.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            sourceDrawerBackdrop.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            sourceDrawerBackdrop.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            sourceDrawerBackdrop.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            sourceTableView.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            sourceTableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            sourceTableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            sourceDrawerHeightConstraint
        ])

        updateBottomBar()
    }
}

// MARK: - UITableViewDataSource & Delegate

extension ShellWeChatFilePickerViewController: UITableViewDataSource, UITableViewDelegate {
    public func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if tableView === sourceTableView {
            return FileSource.allCases.count
        }
        return filteredFiles.count
    }

    public func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if tableView === sourceTableView {
            let cell = tableView.dequeueReusableCell(withIdentifier: "SourceRowCell", for: indexPath)
            let source = FileSource.allCases[indexPath.row]
            var config = cell.defaultContentConfiguration()
            config.text = source.title
            config.secondaryText = source.subtitle
            config.secondaryTextProperties.color = ShellColor.textSecondary.uiColor
            cell.contentConfiguration = config
            cell.accessoryType = (source == currentSource) ? .checkmark : .none
            cell.tintColor = wechatGreen
            return cell
        }

        guard let cell = tableView.dequeueReusableCell(
            withIdentifier: WeChatFileRowCell.reuseID,
            for: indexPath
        ) as? WeChatFileRowCell else {
            return UITableViewCell()
        }
        let file = filteredFiles[indexPath.row]
        let isSelected = selectedFileIDs.contains(file.id)
        cell.configure(file: file, isSelected: isSelected, accentColor: wechatGreen) { [weak self] in
            self?.previewFile(file)
        }
        return cell
    }

    public func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if tableView === sourceTableView {
            let source = FileSource.allCases[indexPath.row]
            setSourceDrawer(open: false)
            loadFiles(for: source)
            return
        }
        guard filteredFiles.indices.contains(indexPath.row) else { return }
        toggleSelection(for: filteredFiles[indexPath.row])
    }
}

// MARK: - UISearchBarDelegate, UIDocumentPickerDelegate, QLPreviewControllerDataSource

extension ShellWeChatFilePickerViewController: UISearchBarDelegate, UIDocumentPickerDelegate, QLPreviewControllerDataSource {
    public func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
        applySearch(keyword: searchText)
    }

    public func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
        searchBar.resignFirstResponder()
    }

    public func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        var imported: [ShellPickedFile] = []
        for url in urls {
            let accessed = url.startAccessingSecurityScopedResource()
            defer {
                if accessed { url.stopAccessingSecurityScopedResource() }
            }
            let ext = url.pathExtension.isEmpty ? "dat" : url.pathExtension
            if let stagedURL = try? fileStore.stageTemporaryCopy(from: url, preferredExtension: ext) {
                let picked = ShellPickedFile(
                    fileURL: stagedURL,
                    fileName: url.lastPathComponent,
                    sourceLabel: "手机文件",
                    ownsTemporaryFile: true
                )
                imported.append(picked)
            }
        }
        guard !imported.isEmpty else {
            Shell.hud.toast("未能导入所选文件", style: .error)
            return
        }
        // 将外部导入的文件加入当前列表并自动选中，方便确认发送
        for file in imported.reversed() {
            allSourceFiles.removeAll { $0.id == file.id }
            allSourceFiles.insert(file, at: 0)
            if selectedFileIDs.count < maxSelectionCount, !selectedFileIDs.contains(file.id) {
                selectedFileIDs.append(file.id)
                selectedFilesByID[file.id] = file
            }
        }
        selectedCategory = .all
        updateCategoryHighlights()
        rebuildFilteredFiles()
        Shell.hud.toast("已导入 \(imported.count) 个文件，点击右下角发送", style: .success)
    }

    public func numberOfPreviewItems(in controller: QLPreviewController) -> Int {
        previewURL == nil ? 0 : 1
    }

    public func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem {
        (previewURL ?? URL(fileURLWithPath: "/")) as NSURL
    }
}

// MARK: - 仿微信文件行 Cell

@MainActor
private final class WeChatFileRowCell: UITableViewCell {
    static let reuseID = "WeChatFileRowCell"

    private let checkCircle = UIImageView()
    private let typeBadge = UILabel()
    private let nameLabel = UILabel()
    private let metaLabel = UILabel()
    private let previewButton = UIButton(type: .system)
    private var onPreview: (@MainActor () -> Void)?

    private static let dateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "MM-dd HH:mm"
        return df
    }()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = ShellColor.bgSurface.uiColor

        checkCircle.contentMode = .scaleAspectFit
        checkCircle.translatesAutoresizingMaskIntoConstraints = false

        typeBadge.font = .systemFont(ofSize: 11, weight: .bold)
        typeBadge.textColor = .white
        typeBadge.textAlignment = .center
        typeBadge.layer.cornerRadius = 8
        typeBadge.layer.masksToBounds = true
        typeBadge.translatesAutoresizingMaskIntoConstraints = false

        nameLabel.font = .systemFont(ofSize: 15, weight: .medium)
        nameLabel.textColor = ShellColor.textPrimary.uiColor
        nameLabel.numberOfLines = 1
        nameLabel.lineBreakMode = .byTruncatingMiddle
        nameLabel.translatesAutoresizingMaskIntoConstraints = false

        metaLabel.font = .systemFont(ofSize: 12)
        metaLabel.textColor = ShellColor.textSecondary.uiColor
        metaLabel.translatesAutoresizingMaskIntoConstraints = false

        previewButton.setImage(UIImage(systemName: "eye"), for: .normal)
        previewButton.tintColor = ShellColor.textSecondary.uiColor
        previewButton.accessibilityLabel = "预览文件"
        previewButton.addTarget(self, action: #selector(handlePreviewTap), for: .touchUpInside)
        previewButton.translatesAutoresizingMaskIntoConstraints = false

        contentView.addSubview(checkCircle)
        contentView.addSubview(typeBadge)
        contentView.addSubview(nameLabel)
        contentView.addSubview(metaLabel)
        contentView.addSubview(previewButton)

        NSLayoutConstraint.activate([
            checkCircle.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 14),
            checkCircle.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            checkCircle.widthAnchor.constraint(equalToConstant: 24),
            checkCircle.heightAnchor.constraint(equalToConstant: 24),

            typeBadge.leadingAnchor.constraint(equalTo: checkCircle.trailingAnchor, constant: 12),
            typeBadge.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            typeBadge.widthAnchor.constraint(equalToConstant: 42),
            typeBadge.heightAnchor.constraint(equalToConstant: 42),

            previewButton.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -12),
            previewButton.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            previewButton.widthAnchor.constraint(equalToConstant: 36),
            previewButton.heightAnchor.constraint(equalToConstant: 36),

            nameLabel.leadingAnchor.constraint(equalTo: typeBadge.trailingAnchor, constant: 12),
            nameLabel.trailingAnchor.constraint(equalTo: previewButton.leadingAnchor, constant: -8),
            nameLabel.topAnchor.constraint(equalTo: typeBadge.topAnchor, constant: 2),

            metaLabel.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            metaLabel.trailingAnchor.constraint(equalTo: nameLabel.trailingAnchor),
            metaLabel.bottomAnchor.constraint(equalTo: typeBadge.bottomAnchor, constant: -2)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(
        file: ShellPickedFile,
        isSelected: Bool,
        accentColor: UIColor,
        onPreview: @escaping @MainActor () -> Void
    ) {
        self.onPreview = onPreview
        let symbol = isSelected ? "checkmark.circle.fill" : "circle"
        checkCircle.image = UIImage(systemName: symbol)
        checkCircle.tintColor = isSelected ? accentColor : ShellColor.textSecondary.uiColor.withAlphaComponent(0.5)

        typeBadge.text = file.category.badgeText
        typeBadge.backgroundColor = file.category.badgeColor
        nameLabel.text = file.fileName

        var parts = [file.formattedSize, file.sourceLabel]
        if let date = file.modifiedAt {
            parts.append(Self.dateFormatter.string(from: date))
        }
        metaLabel.text = parts.joined(separator: " · ")
    }

    @objc private func handlePreviewTap() {
        onPreview?()
    }
}
