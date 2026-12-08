import CoreShell
import UIKit

/// 有声听书专区（基于 CoreShell.ShellSegmentedContainerView + ShellTableList 驱动，零样板布局与数据源代码）
@MainActor
public final class ZSVoiceBookListViewController: UIViewController {
    private let repository: ZSShelfRepository
    private let categories = ["全部", "玄幻奇幻", "仙侠悬疑", "都市科幻", "古言历史"]
    private let allAlbums = ZSCatalogSeedService.defaultAudioAlbums()
    private lazy var albumList = ShellTableList<ZSAudioAlbum>(style: .insetGrouped) { cell, album, _ in
        var config = cell.defaultContentConfiguration()
        config.text = album.title
        config.secondaryText = "演播：\(album.narrator) · \(album.playCountText) · 共 \(album.tracks.count) 集\n\(album.intro)"
        config.secondaryTextProperties.numberOfLines = 3
        config.image = UIImage(systemName: ZhuiShuConstants.Icons.headphones)
        config.imageProperties.tintColor = ZhuiShuPalette.color(fromHex: album.coverHexColor)
        cell.contentConfiguration = config
        cell.accessoryType = .disclosureIndicator
    }
    private lazy var container = ShellSegmentedContainerView(segments: categories, contentView: albumList)

    public init(repository: ZSShelfRepository = .shared) {
        self.repository = repository
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "有声听书"
        view.backgroundColor = ShellColor.bgCanvas.uiColor

        albumList.onSelectRow { [weak self] album, _ in
            guard let self else { return }
            let player = ZSVoicePlayerViewController(album: album, repository: self.repository)
            self.navigationController?.pushViewController(player, animated: true)
        }
        container.onSegmentChanged = { [weak self] idx in
            self?.filterAlbums(at: idx)
        }
        view.addSubview(container)
        container.shell.pinEdges(to: view)
        filterAlbums(at: 0)
    }

    private func filterAlbums(at idx: Int) {
        let filtered: [ZSAudioAlbum]
        if idx <= 0 {
            filtered = allAlbums
        } else {
            let category = categories[safe: idx].orEmpty
            filtered = allAlbums.filter { $0.category == category }
        }
        albumList.render(items: filtered, emptyTitle: "暂无该分类有声专辑")
    }
}

/// 有声书播放器（复刻原版 ZSVoicePlayerViewController：播放/暂停、上下集、倍速、定时关闭、发音人选择与剧集列表）
@MainActor
public final class ZSVoicePlayerViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private let album: ZSAudioAlbum
    private let repository: ZSShelfRepository
    private let speech = ShellSpeechSynthesizer()
    private var currentTrackIndex: Int = 0
    private var currentRate: Float = 0.5
    private var selectedVoiceID: String?

    private let coverCard = UIView()
    private let trackTitleLabel = UILabel()
    private let narratorLabel = UILabel()
    private let scriptPreviewLabel = UILabel()
    private let playButton = UIButton(type: .system)
    private let speedButton = UIButton(type: .system)
    private let timerButton = UIButton(type: .system)
    private let tableView = UITableView(frame: .zero, style: .insetGrouped)

    private let rateOptions: [(label: String, rate: Float)] = [
        ("0.8x", 0.42),
        ("1.0x", 0.50),
        ("1.25x", 0.56),
        ("1.5x", 0.62)
    ]
    private var rateIndex = 1

    public init(album: ZSAudioAlbum, repository: ZSShelfRepository = .shared) {
        self.album = album
        self.repository = repository
        self.selectedVoiceID = repository.readerSettings().voiceIdentifier
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = album.title
        view.backgroundColor = ShellColor.bgCanvas.uiColor

        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "发音人",
            style: .plain,
            target: self,
            action: #selector(didTapPickSpeaker)
        )

        setupLayout()
        setupSpeechCallbacks()
        refreshTrackUI()
    }

    public override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        speech.stop()
    }

    private func setupLayout() {
        coverCard.backgroundColor = ZhuiShuPalette.color(fromHex: album.coverHexColor)
        coverCard.layer.cornerRadius = 14
        coverCard.translatesAutoresizingMaskIntoConstraints = false

        let icon = UIImageView(image: UIImage(systemName: ZhuiShuConstants.Icons.headphones))
        icon.tintColor = .white
        icon.contentMode = .scaleAspectFit
        icon.translatesAutoresizingMaskIntoConstraints = false
        coverCard.addSubview(icon)
        NSLayoutConstraint.activate([
            icon.centerXAnchor.constraint(equalTo: coverCard.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: coverCard.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 44),
            icon.heightAnchor.constraint(equalToConstant: 44),
            coverCard.widthAnchor.constraint(equalToConstant: 88),
            coverCard.heightAnchor.constraint(equalToConstant: 88)
        ])

        trackTitleLabel.font = .boldSystemFont(ofSize: 18)
        trackTitleLabel.numberOfLines = 2
        narratorLabel.font = .systemFont(ofSize: 13)
        narratorLabel.textColor = .secondaryLabel
        scriptPreviewLabel.font = .systemFont(ofSize: 14)
        scriptPreviewLabel.textColor = .secondaryLabel
        scriptPreviewLabel.numberOfLines = 3

        let metaStack = ShellStack(axis: .vertical, spacing: 6, alignment: .fill)
            .add([trackTitleLabel, narratorLabel, scriptPreviewLabel])
        let headerRow = ShellStack(axis: .horizontal, spacing: 14, alignment: .top)
            .add([coverCard, metaStack])

        let prevBtn = makeControlButton("上一集", action: #selector(didTapPrev))
        playButton.setTitle("▶ 播放", for: .normal)
        playButton.titleLabel?.font = .boldSystemFont(ofSize: 15)
        playButton.backgroundColor = ZhuiShuPalette.brandRed
        playButton.setTitleColor(.white, for: .normal)
        playButton.layer.cornerRadius = 8
        playButton.addTarget(self, action: #selector(didTapPlayPause), for: .touchUpInside)
        let nextBtn = makeControlButton("下一集", action: #selector(didTapNext))

        speedButton.setTitle("语速 1.0x", for: .normal)
        speedButton.addTarget(self, action: #selector(didTapCycleSpeed), for: .touchUpInside)
        timerButton.setTitle("定时关闭", for: .normal)
        timerButton.addTarget(self, action: #selector(didTapSleepTimer), for: .touchUpInside)

        let controlRow = ShellStack(axis: .horizontal, spacing: 10, alignment: .fill, distribution: .fillEqually)
            .add([prevBtn, playButton, nextBtn])
        controlRow.heightAnchor.constraint(equalToConstant: 40).isActive = true

        let extraRow = ShellStack(axis: .horizontal, spacing: 10, alignment: .fill, distribution: .fillEqually)
            .add([speedButton, timerButton])

        let topPanel = ShellStack(axis: .vertical, spacing: 12, alignment: .fill)
            .add([headerRow, controlRow, extraRow])
        topPanel.translatesAutoresizingMaskIntoConstraints = false

        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: ZhuiShuConstants.CellID.audioTrack)
        tableView.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(topPanel)
        view.addSubview(tableView)
        NSLayoutConstraint.activate([
            topPanel.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            topPanel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            topPanel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),

            tableView.topAnchor.constraint(equalTo: topPanel.bottomAnchor, constant: 12),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    private func makeControlButton(_ title: String, action: Selector) -> UIButton {
        let btn = UIButton(type: .system)
        btn.setTitle(title, for: .normal)
        btn.backgroundColor = .secondarySystemBackground
        btn.layer.cornerRadius = 8
        btn.addTarget(self, action: action, for: .touchUpInside)
        return btn
    }

    private func setupSpeechCallbacks() {
        speech.onStateChange = { [weak self] state in
            switch state {
            case .idle: self?.playButton.setTitle("▶ 播放", for: .normal)
            case .speaking: self?.playButton.setTitle("❚❚ 暂停", for: .normal)
            case .paused: self?.playButton.setTitle("▶ 继续", for: .normal)
            }
        }
        speech.onDidFinishUtterance = { [weak self] in
            guard let self else { return }
            if self.currentTrackIndex + 1 < self.album.tracks.count {
                self.currentTrackIndex += 1
                self.refreshTrackUI()
                self.startPlayingCurrentTrack()
            } else {
                Shell.hud.toast("本专辑已播放完毕", style: .info)
            }
        }
    }

    private func refreshTrackUI() {
        guard currentTrackIndex < album.tracks.count else { return }
        let track = album.tracks[currentTrackIndex]
        trackTitleLabel.text = track.title
        narratorLabel.text = "演播：\(album.narrator) · 时长 \(track.durationText)"
        scriptPreviewLabel.text = track.scriptText
        tableView.reloadData()
    }

    private func startPlayingCurrentTrack() {
        guard currentTrackIndex < album.tracks.count else { return }
        let track = album.tracks[currentTrackIndex]
        speech.speak(
            text: "\(track.title)。\(track.scriptText)",
            voiceIdentifier: selectedVoiceID,
            rate: currentRate
        )
    }

    @objc private func didTapPlayPause() {
        switch speech.state {
        case .idle:
            startPlayingCurrentTrack()
        case .speaking:
            speech.pause()
        case .paused:
            speech.resume()
        }
    }

    @objc private func didTapPrev() {
        guard currentTrackIndex > 0 else {
            Shell.hud.toast("已是第一集", style: .info)
            return
        }
        currentTrackIndex -= 1
        refreshTrackUI()
        startPlayingCurrentTrack()
    }

    @objc private func didTapNext() {
        guard currentTrackIndex + 1 < album.tracks.count else {
            Shell.hud.toast("已是最后一集", style: .info)
            return
        }
        currentTrackIndex += 1
        refreshTrackUI()
        startPlayingCurrentTrack()
    }

    @objc private func didTapCycleSpeed() {
        rateIndex = (rateIndex + 1) % rateOptions.count
        let opt = rateOptions[rateIndex]
        currentRate = opt.rate
        speedButton.setTitle("语速 \(opt.label)", for: .normal)
        if speech.state == .speaking {
            startPlayingCurrentTrack()
        }
    }

    @objc private func didTapSleepTimer() {
        let sheet = UIAlertController(title: "听书定时关闭", message: nil, preferredStyle: .actionSheet)
        let presets: [(String, TimeInterval)] = [("关闭定时", 0), ("15 分钟", 900), ("30 分钟", 1800), ("60 分钟", 3600)]
        for (label, seconds) in presets {
            sheet.addAction(UIAlertAction(title: label, style: .default) { [weak self] _ in
                guard let self else { return }
                if seconds <= 0 {
                    self.speech.cancelSleepTimer()
                    self.timerButton.setTitle("定时关闭", for: .normal)
                } else {
                    self.speech.scheduleSleepTimer(seconds: seconds) { [weak self] in
                        self?.timerButton.setTitle("定时关闭", for: .normal)
                        Shell.hud.toast("定时结束，已暂停播放", style: .info)
                    }
                    self.timerButton.setTitle("定时 \(label)", for: .normal)
                }
            })
        }
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(sheet, animated: true)
    }

    @objc private func didTapPickSpeaker() {
        let picker = ZSSpeakerPickerViewController(selectedVoiceID: selectedVoiceID) { [weak self] chosen in
            guard let self else { return }
            self.selectedVoiceID = chosen
            var settings = self.repository.readerSettings()
            settings.voiceIdentifier = chosen
            self.repository.saveReaderSettings(settings)
        }
        navigationController?.pushViewController(picker, animated: true)
    }

    public func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        "剧集列表（共 \(album.tracks.count) 集）"
    }

    public func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        album.tracks.count
    }

    public func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: ZhuiShuConstants.CellID.audioTrack, for: indexPath)
        let track = album.tracks[indexPath.row]
        var config = cell.defaultContentConfiguration()
        config.text = track.title
        config.secondaryText = "时长 \(track.durationText)"
        cell.contentConfiguration = config
        cell.accessoryType = (indexPath.row == currentTrackIndex) ? .checkmark : .none
        return cell
    }

    public func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        currentTrackIndex = indexPath.row
        refreshTrackUI()
        startPlayingCurrentTrack()
    }
}

/// 内置网页书城 / 书源站点浏览器（复刻原版 ZSWebStoreViewController，基于 CoreShell.ShellWebViewController 构建）
@MainActor
public final class ZSWebStoreViewController: ShellWebViewController {
    private let repository: ZSShelfRepository

    public init(url: URL, title: String = "网页书城", repository: ZSShelfRepository = .shared) {
        self.repository = repository
        super.init(url: url, title: title)
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "切换站点",
            style: .plain,
            target: self,
            action: #selector(didTapSwitchSite)
        )
    }

    @objc private func didTapSwitchSite() {
        let sheet = UIAlertController(title: "切换书城 / 书源站点", message: nil, preferredStyle: .actionSheet)
        if let defaultURL = URL(string: ZhuiShuConstants.SourceDefaults.webStoreURLString) {
            sheet.addAction(UIAlertAction(title: "追书移动书城", style: .default) { [weak self] _ in
                self?.webView.load(URLRequest(url: defaultURL))
            })
        }
        for source in repository.bookSources() {
            if let hostURL = URL(string: source.host) {
                sheet.addAction(UIAlertAction(title: source.name, style: .default) { [weak self] _ in
                    self?.webView.load(URLRequest(url: hostURL))
                })
            }
        }
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(sheet, animated: true)
    }
}
