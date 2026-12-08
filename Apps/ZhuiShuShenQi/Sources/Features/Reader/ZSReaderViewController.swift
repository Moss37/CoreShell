import CoreShell
import UIKit

/// 单页文本渲染控制器（基于重写的高性能 ZSCoreTextDisplayView 承载每一页 CoreText 排版与长按选词交互）
@MainActor
final class ZSReaderPageViewController: UIViewController {
    let pageIndex: Int
    let totalPages: Int
    let chapterTitle: String
    let pageText: String
    let settings: ZSReaderSettings
    var onSpeakSelection: (@MainActor (String) -> Void)?

    private let headerLabel = UILabel()
    let displayView = ZSCoreTextDisplayView()
    private let footerLabel = UILabel()
    private var lastLaidOutWidth: CGFloat = 0

    init(
        pageIndex: Int,
        totalPages: Int,
        chapterTitle: String,
        pageText: String,
        settings: ZSReaderSettings
    ) {
        self.pageIndex = pageIndex
        self.totalPages = totalPages
        self.chapterTitle = chapterTitle
        self.pageText = pageText
        self.settings = settings
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = settings.theme.backgroundColor

        headerLabel.font = .systemFont(ofSize: 12, weight: .regular)
        headerLabel.textColor = settings.theme.textColor.withAlphaComponent(0.6)
        headerLabel.text = chapterTitle

        displayView.onCopySelection = { _ in
            Shell.hud.toast("已复制选中内容", style: .success)
        }
        displayView.onHighlightSelection = { _, _ in
            Shell.hud.toast("已添加划线高亮", style: .success)
        }
        displayView.onSpeakSelection = { [weak self] text in
            self?.onSpeakSelection?(text)
        }

        footerLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        footerLabel.textColor = settings.theme.textColor.withAlphaComponent(0.6)
        footerLabel.textAlignment = .right
        footerLabel.text = "\(pageIndex + 1) / \(max(1, totalPages))"

        headerLabel.translatesAutoresizingMaskIntoConstraints = false
        displayView.translatesAutoresizingMaskIntoConstraints = false
        footerLabel.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(headerLabel)
        view.addSubview(displayView)
        view.addSubview(footerLabel)

        NSLayoutConstraint.activate([
            headerLabel.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            headerLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            headerLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),

            displayView.topAnchor.constraint(equalTo: headerLabel.bottomAnchor, constant: 12),
            displayView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            displayView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            displayView.bottomAnchor.constraint(equalTo: footerLabel.topAnchor, constant: -12),

            footerLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            footerLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            footerLabel.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -8)
        ])
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let width = displayView.bounds.width
        guard width > 20, abs(width - lastLaidOutWidth) > 0.5 else { return }
        lastLaidOutWidth = width
        let style = ZSCoreTextStyle(
            fontSize: settings.fontSize,
            fontName: settings.fontChoice.fontName,
            lineSpacing: settings.lineSpacing,
            paragraphSpacing: 12
        )
        let layout = ZSCoreTextParser.buildPlainTextLayout(
            text: pageText,
            maxWidth: width,
            maxHeight: max(120, displayView.bounds.height),
            style: style,
            textColor: settings.theme.textColor
        )
        displayView.applyLayout(layout)
    }
}

/// 追书神器专业级阅读器：
/// - 4 种翻页模式：仿真（pageCurl）/ 左右平移（scroll）/ 上下连续滚动（verticalScroll）/ 无动画（none）
/// - 屏幕亮度滑块（ShellScreenBrightness 退出自动还原系统亮度）
/// - 自动阅读定时翻页、章节进度滑块、书签收藏、目录/书签双 Tab、阅读内换源、字体/行距/4 主题、听书语速调节、离线缓存
@MainActor
public final class ZSReaderViewController: UIViewController, UIPageViewControllerDataSource, UIPageViewControllerDelegate {
    private var book: ZSBook
    private let repository: ZSShelfRepository
    private let speech = ShellSpeechSynthesizer()
    private let brightnessController = ShellScreenBrightness()

    private var settings: ZSReaderSettings
    private var currentChapterIndex: Int
    private var currentPageIndex: Int
    private var pages: [ShellTextPage] = []

    private var pageViewController: UIPageViewController?
    private let verticalScrollView = UIScrollView()
    private let verticalTextLabel = UILabel()

    private let topBar = UIView()
    private let bottomBar = UIView()
    private let titleLabel = UILabel()
    private let bookmarkButton = UIButton(type: .system)
    private let speechButton = UIButton(type: .system)
    private let autoReadButton = UIButton(type: .system)
    private let chapterSlider = UISlider()
    private let brightnessSlider = UISlider()

    private var isBarsVisible = false
    private nonisolated(unsafe) var autoReadTask: Task<Void, Never>?

    public init(book: ZSBook, repository: ZSShelfRepository = .shared) {
        self.book = book
        self.repository = repository
        self.settings = repository.readerSettings()
        self.currentChapterIndex = max(0, min(book.currentChapterIndex, max(0, book.chapters.count - 1)))
        self.currentPageIndex = max(0, book.currentPageIndex)
        super.init(nibName: nil, bundle: nil)
        hidesBottomBarWhenPushed = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        autoReadTask?.cancel()
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = settings.theme.backgroundColor

        setupVerticalScrollContainer()
        setupBars()
        setupGesture()
        setupSpeechCallbacks()
        rebuildReaderCanvas()
        loadCurrentChapter(resetPageTo: currentPageIndex)
    }

    public override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(true, animated: animated)
        UIApplication.shared.isIdleTimerDisabled = settings.keepScreenAwake
    }

    public override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopAutoReading()
        speech.stop()
        brightnessController.restoreSystemBrightness()
        UIApplication.shared.isIdleTimerDisabled = false
        navigationController?.setNavigationBarHidden(false, animated: animated)
        saveProgress()
    }

    // MARK: - 画布构建（横向翻页 vs 上下滚动连续阅读）

    private func setupVerticalScrollContainer() {
        verticalScrollView.translatesAutoresizingMaskIntoConstraints = false
        verticalScrollView.alwaysBounceVertical = true
        verticalScrollView.isHidden = true

        verticalTextLabel.numberOfLines = 0
        verticalTextLabel.translatesAutoresizingMaskIntoConstraints = false
        verticalScrollView.addSubview(verticalTextLabel)
        view.addSubview(verticalScrollView)

        NSLayoutConstraint.activate([
            verticalScrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            verticalScrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            verticalScrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            verticalScrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),

            verticalTextLabel.topAnchor.constraint(equalTo: verticalScrollView.contentLayoutGuide.topAnchor, constant: 20),
            verticalTextLabel.leadingAnchor.constraint(equalTo: verticalScrollView.frameLayoutGuide.leadingAnchor, constant: 20),
            verticalTextLabel.trailingAnchor.constraint(equalTo: verticalScrollView.frameLayoutGuide.trailingAnchor, constant: -20),
            verticalTextLabel.bottomAnchor.constraint(equalTo: verticalScrollView.contentLayoutGuide.bottomAnchor, constant: -40)
        ])
    }

    private func rebuildReaderCanvas() {
        pageViewController?.willMove(toParent: nil)
        pageViewController?.view.removeFromSuperview()
        pageViewController?.removeFromParent()
        pageViewController = nil

        if settings.pageStyle == .verticalScroll {
            verticalScrollView.isHidden = false
            verticalScrollView.backgroundColor = settings.theme.backgroundColor
            return
        }

        verticalScrollView.isHidden = true
        let transitionStyle: UIPageViewController.TransitionStyle = (settings.pageStyle == .pageCurl) ? .pageCurl : .scroll
        let pvc = UIPageViewController(transitionStyle: transitionStyle, navigationOrientation: .horizontal)
        pvc.dataSource = self
        pvc.delegate = self

        addChild(pvc)
        view.insertSubview(pvc.view, at: 0)
        pvc.view.shell.pinEdges(to: view)
        pvc.didMove(toParent: self)
        pageViewController = pvc
    }

    private func loadCurrentChapter(resetPageTo targetPage: Int) {
        guard !book.chapters.isEmpty else { return }
        let safeChapterIdx = max(0, min(currentChapterIndex, book.chapters.count - 1))
        currentChapterIndex = safeChapterIdx
        let chapter = book.chapters[safeChapterIdx]
        let displayTitle = ShellChineseConverter.convert(chapter.title, to: settings.chineseScript)
        titleLabel.text = "\(book.title) · \(displayTitle)"
        chapterSlider.maximumValue = Float(max(0, book.chapters.count - 1))
        chapterSlider.value = Float(safeChapterIdx)

        let rawText = ShellChineseConverter.convert(chapter.content.or("（本章节暂无正文内容）"), to: settings.chineseScript)
        let typography = ShellTextTypography(
            fontSize: settings.fontSize,
            lineSpacing: settings.lineSpacing,
            fontName: settings.fontChoice.fontName
        )

        if settings.pageStyle == .verticalScroll {
            verticalScrollView.backgroundColor = settings.theme.backgroundColor
            let header = "\(displayTitle)\n\n\(rawText)"
            verticalTextLabel.attributedText = NSAttributedString(
                string: header,
                attributes: typography.makeAttributes(textColor: settings.theme.textColor)
            )
            verticalScrollView.setContentOffset(.zero, animated: false)
            pages = [ShellTextPage(pageIndex: 0, range: NSRange(location: 0, length: (rawText as NSString).length), text: rawText)]
            currentPageIndex = 0
            updateBookmarkIcon()
            saveProgress()
            return
        }

        let pageSize = CGSize(
            width: max(ZhuiShuConstants.Reader.minPageWidth, view.bounds.width - ZhuiShuConstants.Reader.horizontalPadding * 2),
            height: max(ZhuiShuConstants.Reader.minPageHeight, view.bounds.height - ZhuiShuConstants.Reader.verticalChromeHeight)
        )
        pages = ShellTextPaginator.paginate(
            text: rawText,
            containerSize: pageSize,
            typography: typography,
            textColor: settings.theme.textColor
        )
        if pages.isEmpty {
            pages = [ShellTextPage(pageIndex: 0, range: NSRange(location: 0, length: 0), text: rawText)]
        }

        currentPageIndex = max(0, min(targetPage, pages.count - 1))
        showPage(at: currentPageIndex, direction: .forward, animated: false)
        updateBookmarkIcon()
        saveProgress()
    }

    private func makePageVC(at index: Int) -> ZSReaderPageViewController? {
        guard index >= 0, index < pages.count, currentChapterIndex < book.chapters.count else { return nil }
        let chapter = book.chapters[currentChapterIndex]
        let displayTitle = ShellChineseConverter.convert(chapter.title, to: settings.chineseScript)
        let vc = ZSReaderPageViewController(
            pageIndex: index,
            totalPages: pages.count,
            chapterTitle: displayTitle,
            pageText: pages[index].text,
            settings: settings
        )
        vc.onSpeakSelection = { [weak self] selectedText in
            guard let self else { return }
            self.speech.speak(
                text: selectedText,
                voiceIdentifier: self.settings.voiceIdentifier,
                rate: self.settings.speechRate
            )
            Shell.hud.toast("正在朗读选中内容", style: .info)
        }
        return vc
    }

    private func showPage(at index: Int, direction: UIPageViewController.NavigationDirection, animated: Bool) {
        guard let vc = makePageVC(at: index) else { return }
        let shouldAnimate = animated && settings.pageStyle != .none
        pageViewController?.setViewControllers([vc], direction: direction, animated: shouldAnimate)
    }

    private func updateBookmarkIcon() {
        let bookmarked = repository.hasBookmark(bookID: book.id, chapterIndex: currentChapterIndex, pageIndex: currentPageIndex)
        bookmarkButton.setTitle(bookmarked ? "★书签" : "☆书签", for: .normal)
    }

    private func saveProgress() {
        guard currentChapterIndex < book.chapters.count else { return }
        let title = book.chapters[currentChapterIndex].title
        repository.updateReadingProgress(
            bookID: book.id,
            chapterIndex: currentChapterIndex,
            pageIndex: currentPageIndex,
            chapterTitle: title
        )
    }

    // MARK: - UIPageViewControllerDataSource & Delegate

    public func pageViewController(_ pageViewController: UIPageViewController, viewControllerBefore viewController: UIViewController) -> UIViewController? {
        guard let pageVC = viewController as? ZSReaderPageViewController else { return nil }
        return makePageVC(at: pageVC.pageIndex - 1)
    }

    public func pageViewController(_ pageViewController: UIPageViewController, viewControllerAfter viewController: UIViewController) -> UIViewController? {
        guard let pageVC = viewController as? ZSReaderPageViewController else { return nil }
        return makePageVC(at: pageVC.pageIndex + 1)
    }

    public func pageViewController(
        _ pageViewController: UIPageViewController,
        didFinishAnimating finished: Bool,
        previousViewControllers: [UIViewController],
        transitionCompleted completed: Bool
    ) {
        guard completed, let current = pageViewController.viewControllers?.first as? ZSReaderPageViewController else { return }
        currentPageIndex = current.pageIndex
        updateBookmarkIcon()
        saveProgress()
    }

    // MARK: - 顶部与底部专业工具栏

    private func setupBars() {
        topBar.backgroundColor = UIColor.black.withAlphaComponent(0.88)
        topBar.translatesAutoresizingMaskIntoConstraints = false
        topBar.alpha = 0
        topBar.isHidden = true

        let backBtn = makeBarButton("返回", action: #selector(didTapBack))
        let sourceBtn = makeBarButton("换源", action: #selector(didTapSwitchSource))
        bookmarkButton.setTitle("☆书签", for: .normal)
        bookmarkButton.tintColor = .systemYellow
        bookmarkButton.titleLabel?.font = .systemFont(ofSize: 13, weight: .medium)
        bookmarkButton.addTarget(self, action: #selector(didTapToggleBookmark), for: .touchUpInside)
        let cacheBtn = makeBarButton("缓存", action: #selector(didTapCacheOffline))

        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .white
        titleLabel.textAlignment = .center
        titleLabel.lineBreakMode = .byTruncatingTail

        let topStack = ShellStack(axis: .horizontal, spacing: 8, alignment: .center)
            .add([backBtn, titleLabel, sourceBtn, bookmarkButton, cacheBtn])
        topBar.addSubview(topStack)
        topStack.shell.pinEdges(to: topBar, inset: 12)

        bottomBar.backgroundColor = UIColor.black.withAlphaComponent(0.90)
        bottomBar.translatesAutoresizingMaskIntoConstraints = false
        bottomBar.alpha = 0
        bottomBar.isHidden = true

        chapterSlider.minimumValue = 0
        chapterSlider.maximumValue = Float(max(0, book.chapters.count - 1))
        chapterSlider.tintColor = ZhuiShuPalette.brandRed
        chapterSlider.isContinuous = false
        chapterSlider.addTarget(self, action: #selector(didSlideChapter), for: .valueChanged)

        brightnessSlider.minimumValue = ZhuiShuConstants.Reader.minBrightness
        brightnessSlider.maximumValue = ZhuiShuConstants.Reader.maxBrightness
        brightnessSlider.value = Float(brightnessController.currentBrightness)
        brightnessSlider.tintColor = .systemYellow
        brightnessSlider.addTarget(self, action: #selector(didSlideBrightness), for: .valueChanged)

        let brightLabel = UILabel()
        brightLabel.text = "亮度"
        brightLabel.font = .systemFont(ofSize: 12)
        brightLabel.textColor = .lightGray

        let brightRow = ShellStack(axis: .horizontal, spacing: 10, alignment: .center)
            .add([brightLabel, brightnessSlider])

        let catalogBtn = makeBarButton("目录/书签", action: #selector(didTapCatalog))
        speechButton.setTitle("听书", for: .normal)
        speechButton.tintColor = .white
        speechButton.titleLabel?.font = .systemFont(ofSize: 13, weight: .medium)
        speechButton.addTarget(self, action: #selector(didTapSpeech), for: .touchUpInside)

        autoReadButton.setTitle("自动阅读", for: .normal)
        autoReadButton.tintColor = .white
        autoReadButton.titleLabel?.font = .systemFont(ofSize: 13, weight: .medium)
        autoReadButton.addTarget(self, action: #selector(didTapToggleAutoRead), for: .touchUpInside)

        let nightBtn = makeBarButton("主题", action: #selector(didTapCycleTheme))

        let fontMinus = makeBarButton("A-", action: #selector(didTapFontDecrease))
        let fontPlus = makeBarButton("A+", action: #selector(didTapFontIncrease))
        let fontFamilyBtn = makeBarButton("字体", action: #selector(didTapCycleFont))
        let styleBtn = makeBarButton("翻页", action: #selector(didTapCyclePageStyle))
        let moreBtn = makeBarButton("更多设置", action: #selector(didTapMoreSettings))

        let row1 = ShellStack(axis: .horizontal, spacing: 6, alignment: .fill, distribution: .fillEqually)
            .add([catalogBtn, speechButton, autoReadButton, nightBtn])
        let row2 = ShellStack(axis: .horizontal, spacing: 6, alignment: .fill, distribution: .fillEqually)
            .add([fontMinus, fontPlus, fontFamilyBtn, styleBtn, moreBtn])

        let bottomStack = ShellStack(axis: .vertical, spacing: 10, alignment: .fill)
            .add([chapterSlider, brightRow, row1, row2])
        bottomBar.addSubview(bottomStack)
        bottomStack.shell.pinEdges(to: bottomBar, inset: 14)

        view.addSubview(topBar)
        view.addSubview(bottomBar)

        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            topBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            bottomBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bottomBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bottomBar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor)
        ])
    }

    private func makeBarButton(_ title: String, action: Selector) -> UIButton {
        let btn = UIButton(type: .system)
        btn.setTitle(title, for: .normal)
        btn.tintColor = .white
        btn.titleLabel?.font = .systemFont(ofSize: 13, weight: .medium)
        btn.addTarget(self, action: action, for: .touchUpInside)
        return btn
    }

    private func setupGesture() {
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleScreenTap(_:)))
        tap.cancelsTouchesInView = false
        view.addGestureRecognizer(tap)
    }

    private func setupSpeechCallbacks() {
        speech.onStateChange = { [weak self] state in
            switch state {
            case .idle: self?.speechButton.setTitle("听书", for: .normal)
            case .speaking: self?.speechButton.setTitle("暂停听书", for: .normal)
            case .paused: self?.speechButton.setTitle("继续听书", for: .normal)
            }
        }
        speech.onDidFinishUtterance = { [weak self] in
            self?.advanceToNextPageOrChapter()
        }
    }

    @objc private func handleScreenTap(_ gesture: UITapGestureRecognizer) {
        if let activePage = pageViewController?.viewControllers?.first as? ZSReaderPageViewController,
           activePage.displayView.isSelecting {
            return
        }
        let pt = gesture.location(in: view)
        if isBarsVisible, topBar.frame.contains(pt) || bottomBar.frame.contains(pt) {
            return
        }
        if settings.pageStyle == .verticalScroll {
            toggleBars()
            return
        }
        let width = view.bounds.width
        if pt.x < width * ZhuiShuConstants.Reader.leftTapRatio {
            if currentPageIndex > 0 {
                currentPageIndex -= 1
                showPage(at: currentPageIndex, direction: .reverse, animated: true)
                updateBookmarkIcon()
                saveProgress()
            } else if currentChapterIndex > 0 {
                currentChapterIndex -= 1
                loadCurrentChapter(resetPageTo: 0)
            }
        } else if pt.x > width * ZhuiShuConstants.Reader.rightTapRatio {
            advanceToNextPageOrChapter()
        } else {
            toggleBars()
        }
    }

    private func advanceToNextPageOrChapter() {
        if currentPageIndex + 1 < pages.count {
            currentPageIndex += 1
            showPage(at: currentPageIndex, direction: .forward, animated: true)
            updateBookmarkIcon()
            saveProgress()
        } else if currentChapterIndex + 1 < book.chapters.count {
            currentChapterIndex += 1
            loadCurrentChapter(resetPageTo: 0)
        } else {
            stopAutoReading()
            Shell.hud.toast("已是最后一页", style: .info)
        }
    }

    private func toggleBars() {
        isBarsVisible.toggle()
        if isBarsVisible {
            topBar.isHidden = false
            bottomBar.isHidden = false
        }
        UIView.animate(withDuration: ZhuiShuConstants.Reader.barAnimationDuration, animations: {
            self.topBar.alpha = self.isBarsVisible ? 1 : 0
            self.bottomBar.alpha = self.isBarsVisible ? 1 : 0
        }) { _ in
            if !self.isBarsVisible {
                self.topBar.isHidden = true
                self.bottomBar.isHidden = true
            }
        }
    }

    // MARK: - 自动阅读与交互事件

    private func stopAutoReading() {
        autoReadTask?.cancel()
        autoReadTask = nil
        autoReadButton.setTitle("自动阅读", for: .normal)
    }

    @objc private func didTapToggleAutoRead() {
        if autoReadTask != nil {
            stopAutoReading()
            Shell.hud.toast("已停止自动阅读", style: .info)
            return
        }
        autoReadButton.setTitle("停止自动", for: .normal)
        let intervalNs = UInt64(max(ZhuiShuConstants.Reader.minAutoTurnSeconds, settings.autoTurnIntervalSeconds) * 1_000_000_000)
        Shell.hud.toast("开启自动翻页（每 \(Int(settings.autoTurnIntervalSeconds)) 秒）", style: .success)
        autoReadTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: intervalNs)
                guard let self, !Task.isCancelled else { break }
                self.advanceToNextPageOrChapter()
            }
        }
    }

    @objc private func didSlideChapter() {
        let targetIndex = Int(round(chapterSlider.value))
        guard targetIndex != currentChapterIndex, targetIndex >= 0, targetIndex < book.chapters.count else { return }
        currentChapterIndex = targetIndex
        loadCurrentChapter(resetPageTo: 0)
    }

    @objc private func didSlideBrightness() {
        brightnessController.setBrightness(CGFloat(brightnessSlider.value))
    }

    @objc private func didTapToggleBookmark() {
        guard currentChapterIndex < book.chapters.count, currentPageIndex < pages.count else { return }
        let added = repository.toggleBookmark(
            bookID: book.id,
            chapterIndex: currentChapterIndex,
            pageIndex: currentPageIndex,
            chapterTitle: book.chapters[currentChapterIndex].title,
            excerpt: pages[currentPageIndex].text
        )
        updateBookmarkIcon()
        Shell.hud.toast(added ? "已添加书签" : "已移除书签", style: .success)
    }

    @objc private func didTapSwitchSource() {
        let switcher = ZSSourceSwitchViewController(book: book, repository: repository) { [weak self] selectedSource in
            guard let self else { return }
            self.repository.switchBookSource(bookID: self.book.id, to: selectedSource)
            self.book.sourceID = selectedSource.id
            Shell.hud.toast("已切换书源：\(selectedSource.name)", style: .success)
        }
        present(UINavigationController(rootViewController: switcher), animated: true)
    }

    @objc private func didTapBack() {
        navigationController?.popViewController(animated: true)
    }

    @objc private func didTapCacheOffline() {
        Shell.hud.showLoading("正在缓存全本...")
        Task { @MainActor [weak self] in
            guard let self else { return }
            let progress = await self.repository.cacheChaptersOffline(for: self.book)
            Shell.hud.hideLoading()
            Shell.hud.toast("已缓存 \(progress.completed)/\(progress.total) 章", style: .success)
        }
    }

    @objc private func didTapCatalog() {
        let catalogVC = ZSCatalogViewController(
            bookID: book.id,
            sourceID: book.sourceID ?? "default-source",
            bookTitle: book.title,
            chapters: book.chapters,
            selectedIndex: currentChapterIndex,
            repository: repository
        ) { [weak self] chosenChapter, chosenPage in
            self?.currentChapterIndex = chosenChapter
            self?.loadCurrentChapter(resetPageTo: chosenPage)
        }
        present(UINavigationController(rootViewController: catalogVC), animated: true)
    }

    @objc private func didTapSpeech() {
        switch speech.state {
        case .idle:
            guard currentPageIndex < pages.count else { return }
            speech.speak(
                text: pages[currentPageIndex].text,
                voiceIdentifier: settings.voiceIdentifier,
                rate: settings.speechRate
            )
        case .speaking:
            speech.pause()
        case .paused:
            speech.resume()
        }
    }

    @objc private func didTapMoreSettings() {
        let moreVC = ZSReaderMoreSettingsViewController(
            settings: settings,
            speech: speech,
            repository: repository
        ) { [weak self] updated in
            guard let self else { return }
            let styleChanged = self.settings.pageStyle != updated.pageStyle
            self.settings = updated
            self.repository.saveReaderSettings(updated)
            UIApplication.shared.isIdleTimerDisabled = updated.keepScreenAwake
            self.view.backgroundColor = updated.theme.backgroundColor
            if styleChanged {
                self.rebuildReaderCanvas()
            }
            self.loadCurrentChapter(resetPageTo: self.currentPageIndex)
        }
        present(UINavigationController(rootViewController: moreVC), animated: true)
    }

    @objc private func didTapFontDecrease() {
        settings.fontSize = max(ZhuiShuConstants.Reader.minFontSize, settings.fontSize - ZhuiShuConstants.Reader.fontStep)
        repository.saveReaderSettings(settings)
        loadCurrentChapter(resetPageTo: currentPageIndex)
    }

    @objc private func didTapFontIncrease() {
        settings.fontSize = min(ZhuiShuConstants.Reader.maxFontSize, settings.fontSize + ZhuiShuConstants.Reader.fontStep)
        repository.saveReaderSettings(settings)
        loadCurrentChapter(resetPageTo: currentPageIndex)
    }

    @objc private func didTapCycleFont() {
        let all = ZSReaderFontChoice.allCases
        let idx = all.firstIndex(of: settings.fontChoice).orZero
        settings.fontChoice = all[(idx + 1) % all.count]
        repository.saveReaderSettings(settings)
        loadCurrentChapter(resetPageTo: currentPageIndex)
        Shell.hud.toast("字体：\(settings.fontChoice.displayName)", style: .info)
    }

    @objc private func didTapCycleTheme() {
        let all = ZSReaderTheme.allCases
        let idx = all.firstIndex(of: settings.theme).orZero
        settings.theme = all[(idx + 1) % all.count]
        repository.saveReaderSettings(settings)
        view.backgroundColor = settings.theme.backgroundColor
        loadCurrentChapter(resetPageTo: currentPageIndex)
        Shell.hud.toast("阅读主题：\(settings.theme.displayName)", style: .info)
    }

    @objc private func didTapCyclePageStyle() {
        let all = ZSReaderPageStyle.allCases
        let idx = all.firstIndex(of: settings.pageStyle).orZero
        settings.pageStyle = all[(idx + 1) % all.count]
        repository.saveReaderSettings(settings)
        rebuildReaderCanvas()
        loadCurrentChapter(resetPageTo: currentPageIndex)
        Shell.hud.toast("翻页模式：\(settings.pageStyle.displayName)", style: .info)
    }
}

/// 章节目录行视图（供 `ShellCollectionList` 渲染）
@MainActor
public final class ZSCatalogChapterRowView: UIView {
    private let titleLabel = ShellLabel(style: .body, color: .textPrimary)
    private let checkImageView = UIImageView()

    public override init(frame: CGRect) {
        super.init(frame: frame)
        titleLabel.numberOfLines = 1
        checkImageView.image = UIImage(systemName: "checkmark")
        checkImageView.tintColor = ZhuiShuPalette.brandRed
        checkImageView.contentMode = .scaleAspectFit
        checkImageView.translatesAutoresizingMaskIntoConstraints = false
        checkImageView.widthAnchor.constraint(equalToConstant: 18).isActive = true

        let row = ShellStack(axis: .horizontal, spacing: ShellMetrics.sm, alignment: .center)
        row.add([titleLabel, checkImageView])
        addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public func render(chapter: ZSChapter, isSelected: Bool) {
        titleLabel.text = chapter.title
        titleLabel.textColor = isSelected ? ZhuiShuPalette.brandRed : ShellColor.textPrimary.uiColor
        checkImageView.isHidden = !isSelected
    }
}

/// 目录 + 书签双 Tab 弹窗（章节目录接入 `ZSCatalogController` + `ShellCollectionList`，支持离线缓存优先与失败保留重试）
@MainActor
public final class ZSCatalogViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private let bookID: String
    private var sourceID: String
    private let bookTitle: String
    private let selectedIndex: Int
    private let repository: ZSShelfRepository
    private let onSelect: @MainActor (Int, Int) -> Void

    public let catalogController: ZSCatalogController
    public private(set) lazy var chapterList: ShellCollectionList<ZSChapter, ZSCatalogChapterRowView> = {
        ShellCollectionList<ZSChapter, ZSCatalogChapterRowView>(
            layout: ShellCollectionList<ZSChapter, ZSCatalogChapterRowView>.makeVerticalListLayout(
                estimatedHeight: 48,
                spacing: 0,
                insets: .zero
            )
        ) { [weak self] row, chapter, indexPath in
            row.render(chapter: chapter, isSelected: indexPath.item == (self?.selectedIndex ?? -1))
        }
        .emptyPlaceholder(title: "暂无章节目录", subtitle: "下拉或点击重试重新拉取")
        .enablePullToRefresh { [weak self] in
            self?.catalogController.retry()
        }
        .onSelect { [weak self] _, indexPath in
            self?.handleSelectChapter(at: indexPath.item)
        }
    }()

    private let segment = UISegmentedControl(items: ["章节目录", "我的书签"])
    private let bookmarkTableView = UITableView(frame: .zero, style: .plain)
    private var bookmarks: [ZSBookmark] = []

    public init(
        bookID: String,
        sourceID: String = "default-source",
        bookTitle: String,
        chapters: [ZSChapter] = [],
        selectedIndex: Int = 0,
        repository: ZSShelfRepository = .shared,
        catalogController: ZSCatalogController? = nil,
        onSelect: @escaping @MainActor (Int, Int) -> Void
    ) {
        self.bookID = bookID
        self.sourceID = sourceID
        self.bookTitle = bookTitle
        self.selectedIndex = selectedIndex
        self.repository = repository
        self.onSelect = onSelect
        self.catalogController = catalogController ?? ZSCatalogController(
            remoteFetcher: ZSDefaultCatalogRemoteFetcher(fallbackChapters: chapters)
        )
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ShellColor.bgCanvas.uiColor
        segment.selectedSegmentIndex = 0
        segment.addTarget(self, action: #selector(didChangeTab), for: .valueChanged)
        navigationItem.titleView = segment
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "关闭", style: .done, target: self, action: #selector(didTapClose))

        bookmarks = repository.bookmarks(for: bookID)
        bookmarkTableView.dataSource = self
        bookmarkTableView.delegate = self
        bookmarkTableView.register(UITableViewCell.self, forCellReuseIdentifier: ZhuiShuConstants.CellID.catalog)
        bookmarkTableView.isHidden = true

        view.addSubview(chapterList)
        view.addSubview(bookmarkTableView)
        chapterList.shell.pinEdges(to: view.safeAreaLayoutGuide)
        bookmarkTableView.shell.pinEdges(to: view.safeAreaLayoutGuide)

        catalogController.onStateChange = { [weak self] snapshot in
            self?.renderCatalog(snapshot)
        }
        _ = catalogController.open(bookID: bookID, sourceID: sourceID)
    }

    @discardableResult
    public func switchSource(to newSourceID: String, forceRefresh: Bool = false) -> Task<Void, Never>? {
        self.sourceID = newSourceID
        return catalogController.switchSource(to: newSourceID, forceRefresh: forceRefresh)
    }

    public func handleSelectChapter(at index: Int) {
        guard index >= 0, index < chapterList.currentItems.count else { return }
        if presentingViewController != nil {
            dismiss(animated: true) { [onSelect] in onSelect(index, 0) }
        } else {
            onSelect(index, 0)
        }
    }

    private func renderCatalog(_ snapshot: ZSCatalogSnapshot) {
        if snapshot.chapters != chapterList.currentItems {
            chapterList.reload(items: snapshot.chapters, hasMore: false)
        }
        if snapshot.isLoadingInitial && snapshot.chapters.isEmpty {
            chapterList.setState(.loading)
        } else if let errorMessage = snapshot.errorMessage {
            // 有离线缓存时保留列表可读并显示顶部刷新失败轻提示；无缓存时显示居中可重试错误
            chapterList.setState(.error(message: errorMessage))
        } else if snapshot.chapters.isEmpty && !snapshot.isRefreshing {
            chapterList.setState(.empty(title: "暂无章节目录", subtitle: "下拉或点击重试重新拉取"))
        } else {
            chapterList.setState(.loaded)
        }
    }

    @objc private func didChangeTab() {
        let showingChapters = (segment.selectedSegmentIndex == 0)
        chapterList.isHidden = !showingChapters
        bookmarkTableView.isHidden = showingChapters
        if !showingChapters {
            bookmarks = repository.bookmarks(for: bookID)
            bookmarkTableView.reloadData()
        }
    }

    @objc private func didTapClose() {
        dismiss(animated: true)
    }

    public func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        bookmarks.count
    }

    public func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: ZhuiShuConstants.CellID.catalog, for: indexPath)
        var config = cell.defaultContentConfiguration()
        let bm = bookmarks[indexPath.row]
        config.text = "\(bm.chapterTitle)（第\(bm.pageIndex + 1)页）"
        config.secondaryText = bm.excerpt
        config.secondaryTextProperties.numberOfLines = 1
        cell.accessoryType = .disclosureIndicator
        cell.contentConfiguration = config
        return cell
    }

    public func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        let bm = bookmarks[indexPath.row]
        if presentingViewController != nil {
            dismiss(animated: true) { [onSelect] in onSelect(bm.chapterIndex, bm.pageIndex) }
        } else {
            onSelect(bm.chapterIndex, bm.pageIndex)
        }
    }
}

/// 阅读内换源列表页
@MainActor
final class ZSSourceSwitchViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private let book: ZSBook
    private let repository: ZSShelfRepository
    private let onSelectSource: @MainActor (ZSBookSourceRule) -> Void
    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private var sources: [ZSBookSourceRule] = []

    init(book: ZSBook, repository: ZSShelfRepository, onSelectSource: @escaping @MainActor (ZSBookSourceRule) -> Void) {
        self.book = book
        self.repository = repository
        self.onSelectSource = onSelectSource
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "换源 · \(book.title)"
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "关闭", style: .done, target: self, action: #selector(didTapClose))
        sources = repository.bookSources()
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: ZhuiShuConstants.CellID.switchSource)
        view.addSubview(tableView)
        tableView.shell.pinEdges(to: view)
    }

    @objc private func didTapClose() {
        dismiss(animated: true)
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { sources.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: ZhuiShuConstants.CellID.switchSource, for: indexPath)
        let source = sources[indexPath.row]
        var config = cell.defaultContentConfiguration()
        config.text = source.name
        config.secondaryText = "\(source.host) · 最新：\(book.latestChapterTitle)"
        cell.contentConfiguration = config
        cell.accessoryType = (source.id == book.sourceID) ? .checkmark : .none
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        let selected = sources[indexPath.row]
        dismiss(animated: true) { [onSelectSource] in onSelectSource(selected) }
    }
}
