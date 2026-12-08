import CoreShell
import UIKit

/// 阅读器更多设置页（复刻原版 QSMoreSettingController：翻页方式、简繁转换、字体、6 种护眼主题、屏幕常亮、发音人、听书定时关闭）
@MainActor
public final class ZSReaderMoreSettingsViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private var settings: ZSReaderSettings
    private let speech: ShellSpeechSynthesizer
    private let repository: ZSShelfRepository
    private let onSettingsChange: @MainActor (ZSReaderSettings) -> Void
    private let tableView = UITableView(frame: .zero, style: .insetGrouped)

    private enum RowKind {
        case pageStyle
        case chineseScript
        case fontChoice
        case theme
        case keepAwake
        case speaker
        case sleepTimer
    }

    private let rows: [RowKind] = [.pageStyle, .chineseScript, .fontChoice, .theme, .keepAwake, .speaker, .sleepTimer]

    public init(
        settings: ZSReaderSettings,
        speech: ShellSpeechSynthesizer,
        repository: ZSShelfRepository = .shared,
        onSettingsChange: @escaping @MainActor (ZSReaderSettings) -> Void
    ) {
        self.settings = settings
        self.speech = speech
        self.repository = repository
        self.onSettingsChange = onSettingsChange
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "更多阅读设置"
        view.backgroundColor = ShellColor.bgCanvas.uiColor
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "完成", style: .done, target: self, action: #selector(didTapClose))

        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: ZhuiShuConstants.CellID.moreSetting)
        view.addSubview(tableView)
        tableView.shell.pinEdges(to: view)
    }

    @objc private func didTapClose() {
        dismiss(animated: true)
    }

    private func notifyAndReload() {
        onSettingsChange(settings)
        tableView.reloadData()
    }

    public func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { rows.count }

    public func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: ZhuiShuConstants.CellID.moreSetting, for: indexPath)
        var config = UIListContentConfiguration.valueCell()
        cell.accessoryView = nil
        cell.accessoryType = .disclosureIndicator

        switch rows[indexPath.row] {
        case .pageStyle:
            config.text = "翻页方式"
            config.secondaryText = settings.pageStyle.displayName
        case .chineseScript:
            config.text = "简繁转换"
            config.secondaryText = settings.chineseScript.displayName
        case .fontChoice:
            config.text = "阅读字体"
            config.secondaryText = settings.fontChoice.displayName
        case .theme:
            config.text = "护眼主题"
            config.secondaryText = settings.theme.displayName
        case .keepAwake:
            config.text = "阅读时保持屏幕常亮"
            let toggle = UISwitch()
            toggle.isOn = settings.keepScreenAwake
            toggle.addTarget(self, action: #selector(didToggleKeepAwake(_:)), for: .valueChanged)
            cell.accessoryView = toggle
            cell.accessoryType = .none
        case .speaker:
            config.text = "听书发音人"
            let voices = ShellSpeechSynthesizer.availableVoices()
            let currentName = voices.first(where: { $0.identifier == settings.voiceIdentifier })?.name
            config.secondaryText = currentName.or("系统默认中文")
        case .sleepTimer:
            config.text = "听书定时关闭"
            if let remain = speech.remainingSleepSeconds {
                config.secondaryText = "剩余 \(max(1, Int(ceil(remain / 60)))) 分钟"
            } else {
                config.secondaryText = "未开启"
            }
        }
        cell.contentConfiguration = config
        return cell
    }

    @objc private func didToggleKeepAwake(_ sender: UISwitch) {
        settings.keepScreenAwake = sender.isOn
        notifyAndReload()
    }

    public func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch rows[indexPath.row] {
        case .pageStyle:
            let sheet = UIAlertController(title: "选择翻页方式", message: nil, preferredStyle: .actionSheet)
            for item in ZSReaderPageStyle.allCases {
                sheet.addAction(UIAlertAction(title: item.displayName, style: .default) { [weak self] _ in
                    self?.settings.pageStyle = item
                    self?.notifyAndReload()
                })
            }
            sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
            present(sheet, animated: true)

        case .chineseScript:
            let sheet = UIAlertController(title: "简繁转换", message: "实时将正文与章节标题转为简体或繁体", preferredStyle: .actionSheet)
            for script in ShellChineseScript.allCases {
                sheet.addAction(UIAlertAction(title: script.displayName, style: .default) { [weak self] _ in
                    self?.settings.chineseScript = script
                    self?.notifyAndReload()
                })
            }
            sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
            present(sheet, animated: true)

        case .fontChoice:
            let sheet = UIAlertController(title: "选择阅读字体", message: nil, preferredStyle: .actionSheet)
            for font in ZSReaderFontChoice.allCases {
                sheet.addAction(UIAlertAction(title: font.displayName, style: .default) { [weak self] _ in
                    self?.settings.fontChoice = font
                    self?.notifyAndReload()
                })
            }
            sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
            present(sheet, animated: true)

        case .theme:
            let sheet = UIAlertController(title: "选择护眼主题", message: nil, preferredStyle: .actionSheet)
            for theme in ZSReaderTheme.allCases {
                sheet.addAction(UIAlertAction(title: theme.displayName, style: .default) { [weak self] _ in
                    self?.settings.theme = theme
                    self?.notifyAndReload()
                })
            }
            sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
            present(sheet, animated: true)

        case .keepAwake:
            break

        case .speaker:
            let picker = ZSSpeakerPickerViewController(selectedVoiceID: settings.voiceIdentifier) { [weak self] chosenID in
                self?.settings.voiceIdentifier = chosenID
                self?.notifyAndReload()
            }
            navigationController?.pushViewController(picker, animated: true)

        case .sleepTimer:
            let sheet = UIAlertController(title: "听书定时关闭", message: nil, preferredStyle: .actionSheet)
            let options: [(String, TimeInterval)] = [("关闭定时", 0), ("15 分钟后停止", 900), ("30 分钟后停止", 1800), ("60 分钟后停止", 3600)]
            for (label, seconds) in options {
                sheet.addAction(UIAlertAction(title: label, style: .default) { [weak self] _ in
                    guard let self else { return }
                    if seconds <= 0 {
                        self.speech.cancelSleepTimer()
                        Shell.hud.toast("已关闭听书定时", style: .info)
                    } else {
                        self.speech.scheduleSleepTimer(seconds: seconds) {
                            Shell.hud.toast("听书定时已到，已自动停止朗读", style: .info)
                        }
                        Shell.hud.toast("已开启\(label)", style: .success)
                    }
                    self.tableView.reloadData()
                })
            }
            sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
            present(sheet, animated: true)
        }
    }
}

/// 发音人选择页（复刻原版 ZSSpeakerViewController：列出系统中文发音人、支持点击试听并选中持久化）
@MainActor
public final class ZSSpeakerPickerViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private let voices: [ShellSpeechVoiceInfo]
    private var selectedVoiceID: String?
    private let onSelect: @MainActor (String?) -> Void
    private let previewSpeech = ShellSpeechSynthesizer()
    private let tableView = UITableView(frame: .zero, style: .insetGrouped)

    public init(selectedVoiceID: String?, onSelect: @escaping @MainActor (String?) -> Void) {
        self.voices = ShellSpeechSynthesizer.availableVoices()
        self.selectedVoiceID = selectedVoiceID
        self.onSelect = onSelect
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "选择听书发音人"
        view.backgroundColor = ShellColor.bgCanvas.uiColor
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: ZhuiShuConstants.CellID.speaker)
        view.addSubview(tableView)
        tableView.shell.pinEdges(to: view)
    }

    public override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        previewSpeech.stop()
    }

    public func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        voices.count + 1
    }

    public func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: ZhuiShuConstants.CellID.speaker, for: indexPath)
        var config = cell.defaultContentConfiguration()
        if indexPath.row == 0 {
            config.text = "系统默认中文"
            config.secondaryText = "自动匹配系统最佳语音"
            cell.accessoryType = (selectedVoiceID == nil) ? .checkmark : .none
        } else {
            let voice = voices[indexPath.row - 1]
            config.text = voice.name
            config.secondaryText = "\(voice.language) · 点击选中并试听"
            cell.accessoryType = (selectedVoiceID == voice.identifier) ? .checkmark : .none
        }
        config.image = UIImage(systemName: ZhuiShuConstants.Icons.speaker)
        config.imageProperties.tintColor = ZhuiShuPalette.brandRed
        cell.contentConfiguration = config
        return cell
    }

    public func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if indexPath.row == 0 {
            selectedVoiceID = nil
            previewSpeech.speak(text: "你好，我是追书神器默认朗读语音。", voiceIdentifier: nil)
        } else {
            let voice = voices[indexPath.row - 1]
            selectedVoiceID = voice.identifier
            previewSpeech.speak(text: "你好，我是\(voice.name)，欢迎使用追书神器听书。", voiceIdentifier: voice.identifier)
        }
        onSelect(selectedVoiceID)
        tableView.reloadData()
    }
}
