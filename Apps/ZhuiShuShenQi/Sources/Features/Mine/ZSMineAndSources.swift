import CoreShell
import UIKit

/// 我的页面（账号登录/修改昵称/金币追书券、每日签到、阅读历史续读、书源管理与新增编辑、清理缓存、手动上传日志、DEBUG 调试中心）
@MainActor
public final class ZSMineViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private let repository: ZSShelfRepository
    private let tableView = UITableView(frame: .zero, style: .insetGrouped)

    private struct MenuItem {
        let title: String
        let detail: String
        let action: @MainActor () -> Void
    }

    private var sections: [(title: String, items: [MenuItem])] = []

    public init(repository: ZSShelfRepository = .shared) {
        self.repository = repository
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "我的"
        view.backgroundColor = ShellColor.bgCanvas.uiColor

        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: ZhuiShuConstants.CellID.mine)
        view.addSubview(tableView)
        tableView.shell.pinEdges(to: view)
    }

    public override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        rebuildSections()
    }

    private func rebuildSections() {
        let user = repository.currentUser()
        let checkedIn = repository.hasCheckedInToday()
        let historyCount = repository.readHistory().count
        let bookmarkCount = repository.allBookmarks().count
        let sourceCount = repository.bookSources().count

        var accountItems: [MenuItem] = []
        if let user {
            accountItems.append(
                MenuItem(
                    title: user.nickname + (user.isVIP ? " [VIP]" : ""),
                    detail: "金币 \(user.goldenCoins) · 追书券 \(user.vouchers) · 点击改昵称"
                ) { [weak self] in
                    self?.promptEditNickname(current: user.nickname)
                }
            )
            accountItems.append(
                MenuItem(title: "我的账户 / VIP 与追书券", detail: user.isVIP ? "VIP 生效中 · 点击管理钱包" : "充值金币 / 开通 VIP / 复制 ID") { [weak self] in
                    guard let self else { return }
                    self.navigationController?.pushViewController(ZSUserAccountViewController(repository: self.repository), animated: true)
                }
            )
            accountItems.append(
                MenuItem(title: "退出登录", detail: "清除当前账号会话") { [weak self] in
                    self?.repository.logoutAccount()
                    Shell.hud.toast("已退出登录", style: .info)
                    self?.rebuildSections()
                }
            )
        } else {
            accountItems.append(
                MenuItem(title: "手机号登录", detail: "登录同步书架与领取签到金币") { [weak self] in
                    guard let self else { return }
                    let loginVC = ZSLoginViewController(repository: self.repository) { [weak self] in
                        self?.rebuildSections()
                    }
                    self.present(UINavigationController(rootViewController: loginVC), animated: true)
                }
            )
        }

        let tools: [MenuItem] = [
            MenuItem(title: "每日签到", detail: checkedIn ? "今日已签到 ✓" : "签到领 +20 金币") { [weak self] in
                guard let self else { return }
                let didSign = self.repository.performDailyCheckInIfNeeded()
                Shell.hud.toast(didSign ? "签到成功！金币 +20" : "今日已签到", style: .success)
                self.rebuildSections()
            },
            MenuItem(title: "阅读历史", detail: "\(historyCount) 条记录") { [weak self] in
                self?.showReadHistory()
            },
            MenuItem(title: "我的书签", detail: "共 \(bookmarkCount) 个书签") { [weak self] in
                self?.showAllBookmarks()
            },
            MenuItem(title: "书源管理与规则验证", detail: "\(sourceCount) 个书源") { [weak self] in
                guard let self else { return }
                self.navigationController?.pushViewController(ZSSourcesViewController(repository: self.repository), animated: true)
            },
            MenuItem(title: "消息通知中心", detail: "未读 \(repository.unreadNotificationCount()) 条") { [weak self] in
                guard let self else { return }
                self.navigationController?.pushViewController(ZSNotificationViewController(repository: self.repository), animated: true)
            }
        ]

        let darkEnabled = repository.isDarkModeEnabled()
        var systemItems: [MenuItem] = [
            MenuItem(title: "全局夜间模式", detail: darkEnabled ? "已开启（点击切换浅色）" : "已关闭（点击开启深色）") { [weak self] in
                guard let self else { return }
                let next = !self.repository.isDarkModeEnabled()
                self.repository.setDarkModeEnabled(next)
                self.applyGlobalDarkMode(next)
                Shell.hud.toast(next ? "已开启夜间模式" : "已切换浅色模式", style: .info)
                self.rebuildSections()
            },
            MenuItem(title: "意见反馈", detail: "已提交 \(repository.feedbackRecords().count) 条反馈") { [weak self] in
                self?.promptSubmitFeedback()
            },
            MenuItem(title: "切换阅读偏好引导", detail: "当前：\(repository.preferredGender().displayName)") { [weak self] in
                guard let self else { return }
                let onboarding = ZSOnboardingViewController(repository: self.repository) { [weak self] in
                    self?.rebuildSections()
                }
                self.present(onboarding, animated: true)
            },
            MenuItem(title: "清理章节缓存", detail: "释放本地离线空间") {
                Task { @MainActor in
                    await Shell.cache.clearAll()
                    Shell.hud.toast("缓存已清理", style: .success)
                }
            },
            MenuItem(title: "手动上传诊断日志", detail: "上传沙盒永久日志") { [weak self] in
                self?.promptManualLogUpload()
            }
        ]

        #if DEBUG
        systemItems.append(
            MenuItem(title: "CoreShell 调试中心 (DEBUG)", detail: "网络/视图/性能/日志/沙盒") { [weak self] in
                _ = ShellDebugHub.shared.present(from: self, animated: true)
            }
        )
        #endif

        sections = [
            ("个人账号", accountItems),
            ("阅读服务", tools),
            ("系统与诊断", systemItems)
        ]
        tableView.reloadData()
    }

    private func promptEditNickname(current: String) {
        let alert = UIAlertController(title: "修改昵称", message: nil, preferredStyle: .alert)
        alert.addTextField { $0.text = current }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "保存", style: .default) { [weak self] _ in
            guard let name = alert.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty else { return }
            self?.repository.updateNickname(name)
            Shell.hud.toast("昵称已更新", style: .success)
            self?.rebuildSections()
        })
        present(alert, animated: true)
    }

    private func showReadHistory() {
        let items = repository.readHistory()
        let summary = items.isEmpty
            ? "暂无阅读历史"
            : items.prefix(10).map { "• \($0.bookTitle) — \($0.chapterTitle)" }.joined(separator: "\n")
        let alert = UIAlertController(title: "最近阅读历史", message: summary, preferredStyle: .alert)
        if !items.isEmpty {
            alert.addAction(UIAlertAction(title: "清空历史", style: .destructive) { [weak self] _ in
                self?.repository.clearReadHistory()
                Shell.hud.toast("阅读历史已清空", style: .info)
                self?.rebuildSections()
            })
        }
        alert.addAction(UIAlertAction(title: "知道了", style: .cancel))
        present(alert, animated: true)
    }

    private func applyGlobalDarkMode(_ enabled: Bool) {
        let style: UIUserInterfaceStyle = enabled ? .dark : .light
        for scene in UIApplication.shared.connectedScenes {
            if let windowScene = scene as? UIWindowScene {
                for window in windowScene.windows {
                    window.overrideUserInterfaceStyle = style
                }
            }
        }
    }

    private func promptSubmitFeedback() {
        let alert = UIAlertController(title: "意见反馈", message: "告诉我们您希望改进的功能或遇到的问题", preferredStyle: .alert)
        alert.addTextField { $0.placeholder = "请输入反馈内容..." }
        alert.addTextField { $0.placeholder = "联系方式（可选）" }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "提交", style: .default) { [weak self] _ in
            guard let self,
                  let content = alert.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !content.isEmpty else {
                Shell.hud.toast("请输入反馈内容", style: .warning)
                return
            }
            let contact = (alert.textFields?.last?.text).orEmpty.trimmingCharacters(in: .whitespacesAndNewlines)
            self.repository.submitFeedback(content: content, contact: contact)
            Shell.log.info("User feedback submitted: \(content)", category: ZhuiShuConstants.App.logCategory)
            Shell.hud.toast("感谢反馈，已记录到诊断日志", style: .success)
            self.rebuildSections()
        })
        present(alert, animated: true)
    }

    private func showAllBookmarks() {
        let items = repository.allBookmarks()
        let summary = items.isEmpty
            ? "暂无书签，在阅读器顶部点击「☆书签」即可添加"
            : items.prefix(10).map { "• \($0.chapterTitle) (第\($0.pageIndex + 1)页): \($0.excerpt)" }.joined(separator: "\n")
        Shell.hud.alert(title: "全部书签", message: summary, confirmTitle: "知道了", onConfirm: nil)
    }

    private func promptManualLogUpload() {
        let alert = UIAlertController(
            title: "手动上传沙盒日志",
            message: "请输入接收日志的上传地址（POST multipart/form-data）",
            preferredStyle: .alert
        )
        alert.addTextField { tf in
            tf.placeholder = ZhuiShuConstants.SourceDefaults.logUploadPlaceholderURL
            tf.keyboardType = .URL
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "上传", style: .default) { _ in
            guard let raw = alert.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let url = URL(string: raw),
                  url.scheme != nil else {
                Shell.hud.toast("请输入有效的 URL", style: .warning)
                return
            }
            Task { @MainActor in
                Shell.hud.showLoading("上传日志中...")
                defer { Shell.hud.hideLoading() }
                do {
                    let result = try await Shell.logUploader.uploadAllLogs(to: url)
                    Shell.hud.toast("上传成功（\(result.byteSize) B）", style: .success)
                } catch {
                    Shell.hud.toast("上传失败：\(error.localizedDescription)", style: .error)
                }
            }
        })
        present(alert, animated: true)
    }

    public func numberOfSections(in tableView: UITableView) -> Int { sections.count }
    public func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? { sections[section].title }
    public func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { sections[section].items.count }

    public func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: ZhuiShuConstants.CellID.mine, for: indexPath)
        let item = sections[indexPath.section].items[indexPath.row]
        var config = cell.defaultContentConfiguration()
        config.text = item.title
        config.secondaryText = item.detail
        cell.contentConfiguration = config
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    public func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        sections[indexPath.section].items[indexPath.row].action()
    }
}

/// 手机号验证码登录页（基于 CoreShell.ShellValidationRule 校验）
@MainActor
public final class ZSLoginViewController: UIViewController {
    private let repository: ZSShelfRepository
    private let onLoggedIn: @MainActor () -> Void
    private let phoneField = UITextField()
    private let codeField = UITextField()

    public init(repository: ZSShelfRepository = .shared, onLoggedIn: @escaping @MainActor () -> Void) {
        self.repository = repository
        self.onLoggedIn = onLoggedIn
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "手机号登录"
        view.backgroundColor = ShellColor.bgCanvas.uiColor
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "取消", style: .plain, target: self, action: #selector(didTapCancel))

        phoneField.borderStyle = .roundedRect
        phoneField.placeholder = "请输入 11 位手机号"
        phoneField.keyboardType = .phonePad

        codeField.borderStyle = .roundedRect
        codeField.placeholder = "验证码（测试可输入 123456）"
        codeField.keyboardType = .numberPad

        var sendCfg = UIButton.Configuration.tinted()
        sendCfg.title = "获取验证码"
        let sendBtn = UIButton(configuration: sendCfg, primaryAction: UIAction { [weak self] _ in
            self?.codeField.text = ZhuiShuConstants.Limits.defaultMockVerifyCode
            Shell.hud.toast("验证码已发送：\(ZhuiShuConstants.Limits.defaultMockVerifyCode)", style: .success)
        })

        var loginCfg = UIButton.Configuration.filled()
        loginCfg.title = "登录"
        loginCfg.baseBackgroundColor = ZhuiShuPalette.brandRed
        let loginBtn = UIButton(configuration: loginCfg, primaryAction: UIAction { [weak self] _ in
            self?.didTapLogin()
        })

        let stack = ShellStack(axis: .vertical, spacing: ShellMetrics.md)
            .add([phoneField, codeField, sendBtn, loginBtn])
        view.addSubview(stack)
        stack.shell.pinTopAndHorizontal(to: view.safeAreaLayoutGuide, inset: ShellMetrics.lg)
    }

    @objc private func didTapCancel() { dismiss(animated: true) }

    private func didTapLogin() {
        let phone = phoneField.text.orEmpty.trimmingCharacters(in: .whitespacesAndNewlines)
        if let errMsg = ShellValidationRule.phoneCN().validate(phone) {
            Shell.hud.toast(errMsg, style: .warning)
            return
        }
        let code = codeField.text.orEmpty.trimmingCharacters(in: .whitespacesAndNewlines)
        guard code.count >= ZhuiShuConstants.Limits.minVerifyCodeLength else {
            Shell.hud.toast("请输入 4~6 位验证码", style: .warning)
            return
        }
        _ = repository.login(mobile: phone)
        dismiss(animated: true) { [onLoggedIn] in
            Shell.hud.toast("登录成功！", style: .success)
            onLoggedIn()
        }
    }
}

/// 书源列表管理页（支持新增自定义书源、左滑删除及进入逐条规则验证页）
@MainActor
public final class ZSSourcesViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private let repository: ZSShelfRepository
    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private var sources: [ZSBookSourceRule] = []

    public init(repository: ZSShelfRepository = .shared) {
        self.repository = repository
        super.init(nibName: nil, bundle: nil)
        hidesBottomBarWhenPushed = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "自定义书源"
        view.backgroundColor = ShellColor.bgCanvas.uiColor

        let addItem = UIBarButtonItem(title: "新增", style: .plain, target: self, action: #selector(didTapAddSource))
        let moreItem = UIBarButtonItem(title: "导入/导出", style: .plain, target: self, action: #selector(didTapMoreSourceActions))
        navigationItem.rightBarButtonItems = [addItem, moreItem]

        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: ZhuiShuConstants.CellID.source)
        view.addSubview(tableView)
        tableView.shell.pinEdges(to: view)
    }

    public override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        sources = repository.bookSources()
        tableView.reloadData()
    }

    @objc private func didTapAddSource() {
        let addVC = ZSAddSourceViewController(editingRule: nil, repository: repository)
        navigationController?.pushViewController(addVC, animated: true)
    }

    @objc private func didTapMoreSourceActions() {
        let sheet = UIAlertController(title: "书源批量工具", message: nil, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: "导出全部书源 JSON（复制）", style: .default) { [weak self] _ in
            guard let self else { return }
            UIPasteboard.general.string = self.repository.exportBookSourcesJSON()
            Shell.hud.toast("已复制 \(self.sources.count) 个书源 JSON", style: .success)
        })
        sheet.addAction(UIAlertAction(title: "从剪贴板导入书源 JSON", style: .default) { [weak self] _ in
            guard let self else { return }
            let raw = UIPasteboard.general.string.orEmpty
            do {
                let count = try self.repository.importBookSourcesJSON(raw)
                self.sources = self.repository.bookSources()
                self.tableView.reloadData()
                Shell.hud.toast("成功导入 \(count) 个书源", style: .success)
            } catch {
                Shell.hud.toast("导入失败：\(error.localizedDescription)", style: .error)
            }
        })
        sheet.addAction(UIAlertAction(title: "打开网页书城查看站点", style: .default) { [weak self] _ in
            guard let self, let url = URL(string: ZhuiShuConstants.SourceDefaults.webStoreURLString) else { return }
            self.navigationController?.pushViewController(ZSWebStoreViewController(url: url, repository: self.repository), animated: true)
        })
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(sheet, animated: true)
    }

    public func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { sources.count }

    public func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: ZhuiShuConstants.CellID.source, for: indexPath)
        let source = sources[indexPath.row]
        var config = cell.defaultContentConfiguration()
        config.text = source.name
        config.secondaryText = "\(source.host) · 编码: \(source.searchEncoding.rawValue.uppercased())"
        cell.contentConfiguration = config
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    public func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let verifyVC = ZSSourceVerifyViewController(rule: sources[indexPath.row], repository: repository)
        navigationController?.pushViewController(verifyVC, animated: true)
    }

    public func tableView(_ tableView: UITableView, commit editingStyle: UITableViewCell.EditingStyle, forRowAt indexPath: IndexPath) {
        guard editingStyle == .delete else { return }
        let removed = sources[indexPath.row]
        repository.removeBookSource(id: removed.id)
        sources.remove(at: indexPath.row)
        tableView.deleteRows(at: [indexPath], with: .automatic)
    }
}

/// 新增 / 编辑自定义书源页（完整表单 + 一键跳转规则验证 + 保存）
@MainActor
public final class ZSAddSourceViewController: UIViewController {
    private let editingRule: ZSBookSourceRule?
    private let repository: ZSShelfRepository

    private let nameField = UITextField()
    private let hostField = UITextField()
    private let searchURLField = UITextField()
    private let encodingSegment = UISegmentedControl(items: ["UTF-8", "GBK"])
    private let bookNameRuleField = UITextField()
    private let bookAuthorRuleField = UITextField()
    private let bookUrlRuleField = UITextField()
    private let contentRuleField = UITextField()
    private let contentRemoveField = UITextField()

    public init(editingRule: ZSBookSourceRule?, repository: ZSShelfRepository = .shared) {
        self.editingRule = editingRule
        self.repository = repository
        super.init(nibName: nil, bundle: nil)
        hidesBottomBarWhenPushed = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = editingRule == nil ? "新增自定义书源" : "编辑书源"
        view.backgroundColor = ShellColor.bgCanvas.uiColor

        let scroll = ShellScrollStack(spacing: ShellMetrics.sm)
        view.addSubview(scroll)
        scroll.shell.pinEdges(to: view.safeAreaLayoutGuide)

        configureField(nameField, placeholder: "书源名称（如：新笔趣阁）", text: editingRule?.name)
        configureField(hostField, placeholder: "站点 Host（如：https://www.boquge.com/）", text: editingRule?.host)
        configureField(searchURLField, placeholder: "搜索 URL（含 %@ 占位符）", text: editingRule?.searchUrl)
        encodingSegment.selectedSegmentIndex = (editingRule?.searchEncoding == .gbk) ? 1 : 0
        configureField(bookNameRuleField, placeholder: "bookName 规则（如 @.col-xs-3 a@0@）", text: editingRule?.bookNameRule)
        configureField(bookAuthorRuleField, placeholder: "bookAuthor 规则（如 @.col-xs-2@0@）", text: editingRule?.bookAuthorRule)
        configureField(bookUrlRuleField, placeholder: "bookUrl 规则（如 @.col-xs-3 a@0@abs:href）", text: editingRule?.bookUrlRule)
        configureField(contentRuleField, placeholder: "content 正文规则（如 @div#txtContent@0@）", text: editingRule?.contentRule)
        configureField(contentRemoveField, placeholder: "contentRemove 过滤词（| 分隔，可选）", text: editingRule?.contentRemove)

        var verifyCfg = UIButton.Configuration.tinted()
        verifyCfg.title = "先去验证规则"
        let verifyBtn = UIButton(configuration: verifyCfg, primaryAction: UIAction { [weak self] _ in
            guard let self, let rule = self.buildRule() else { return }
            self.navigationController?.pushViewController(ZSSourceVerifyViewController(rule: rule, repository: self.repository), animated: true)
        })

        var saveCfg = UIButton.Configuration.filled()
        saveCfg.title = "保存书源"
        saveCfg.baseBackgroundColor = ZhuiShuPalette.brandRed
        let saveBtn = UIButton(configuration: saveCfg, primaryAction: UIAction { [weak self] _ in
            guard let self, let rule = self.buildRule() else { return }
            self.repository.saveBookSource(rule)
            Shell.hud.toast("书源「\(rule.name)」已保存", style: .success)
            self.navigationController?.popViewController(animated: true)
        })

        let btnRow = ShellStack(axis: .horizontal, spacing: ShellMetrics.md, alignment: .fill, distribution: .fillEqually)
            .add([verifyBtn, saveBtn])

        scroll.add([
            nameField, hostField, searchURLField, encodingSegment,
            bookNameRuleField, bookAuthorRuleField, bookUrlRuleField,
            contentRuleField, contentRemoveField, btnRow
        ])
    }

    private func configureField(_ field: UITextField, placeholder: String, text: String?) {
        field.borderStyle = .roundedRect
        field.font = .systemFont(ofSize: 13)
        field.placeholder = placeholder
        field.text = text
        field.autocapitalizationType = .none
    }

    private func buildRule() -> ZSBookSourceRule? {
        let name = nameField.text.orEmpty.trimmingCharacters(in: .whitespacesAndNewlines)
        let host = hostField.text.orEmpty.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !host.isEmpty else {
            Shell.hud.toast("请至少填写书源名称与站点 Host", style: .warning)
            return nil
        }
        return ZSBookSourceRule(
            id: (editingRule?.id).or(UUID().uuidString),
            name: name,
            host: host,
            searchUrl: searchURLField.text.nonEmpty(or: "\(host)search?q=%@"),
            searchEncoding: encodingSegment.selectedSegmentIndex == 1 ? .gbk : .utf8,
            booksSelector: ZhuiShuConstants.SourceDefaults.booksSelector,
            bookNameRule: bookNameRuleField.text.nonEmpty(or: ZhuiShuConstants.SourceDefaults.bookNameRule),
            bookAuthorRule: bookAuthorRuleField.text.nonEmpty(or: ZhuiShuConstants.SourceDefaults.bookAuthorRule),
            bookUrlRule: bookUrlRuleField.text.nonEmpty(or: ZhuiShuConstants.SourceDefaults.bookUrlRule),
            bookLastChapterRule: ZhuiShuConstants.SourceDefaults.bookLastChapterRule,
            chaptersSelector: ZhuiShuConstants.SourceDefaults.chaptersSelector,
            contentRule: contentRuleField.text.nonEmpty(or: ZhuiShuConstants.SourceDefaults.contentRule),
            contentRemove: contentRemoveField.text.orEmpty
        )
    }
}

/// 书源规则逐条验证页（复刻原项目 ZSRegularVerifyViewController 与 addSource.md 流程）
@MainActor
public final class ZSSourceVerifyViewController: UIViewController {
    private let rule: ZSBookSourceRule
    private let repository: ZSShelfRepository
    private let sampleTextView = UITextView()
    private let resultTextView = UITextView()

    public init(rule: ZSBookSourceRule, repository: ZSShelfRepository = .shared) {
        self.rule = rule
        self.repository = repository
        super.init(nibName: nil, bundle: nil)
        hidesBottomBarWhenPushed = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "规则验证 · \(rule.name)"
        view.backgroundColor = ShellColor.bgCanvas.uiColor

        let scroll = ShellScrollStack(spacing: ShellMetrics.md)
        view.addSubview(scroll)
        scroll.shell.pinEdges(to: view.safeAreaLayoutGuide)

        sampleTextView.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        sampleTextView.layer.borderColor = ShellColor.divider.uiColor.cgColor
        sampleTextView.layer.borderWidth = 0.5
        sampleTextView.layer.cornerRadius = 8
        sampleTextView.heightAnchor.constraint(equalToConstant: 140).isActive = true
        sampleTextView.text = ZhuiShuConstants.SourceDefaults.sampleVerifyHTML

        resultTextView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        resultTextView.isEditable = false
        resultTextView.layer.borderColor = ShellColor.divider.uiColor.cgColor
        resultTextView.layer.borderWidth = 0.5
        resultTextView.layer.cornerRadius = 8
        resultTextView.heightAnchor.constraint(equalToConstant: 180).isActive = true

        var verifyConfig = UIButton.Configuration.filled()
        verifyConfig.title = "逐条验证规则"
        verifyConfig.baseBackgroundColor = ZhuiShuPalette.brandRed
        let verifyBtn = UIButton(configuration: verifyConfig, primaryAction: UIAction { [weak self] _ in
            self?.runVerification()
        })

        scroll.add([sampleTextView, verifyBtn, resultTextView])
        runVerification()
    }

    private func runVerification() {
        let steps = ZSSourceRuleParser.verify(rule: rule, sampleHTML: sampleTextView.text.orEmpty)
        let lines = steps.map { step in
            let icon = step.passed ? "✅" : "❌"
            return "\(icon) \(step.fieldName) [\(step.ruleExpression)]\n   -> \(step.matchedValue.or("<未匹配>"))"
        }
        resultTextView.text = lines.joined(separator: "\n\n")
    }
}

/// 我的账户 / VIP 与追书券钱包页（基于 CoreShell.ShellStaticTableView 声明式驱动）
@MainActor
public final class ZSUserAccountViewController: UIViewController {
    private let repository: ZSShelfRepository
    private let staticTable = ShellStaticTableView(style: .insetGrouped)

    public init(repository: ZSShelfRepository = .shared) {
        self.repository = repository
        super.init(nibName: nil, bundle: nil)
        hidesBottomBarWhenPushed = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "我的账户与追书券"
        view.backgroundColor = ShellColor.bgCanvas.uiColor
        staticTable.defaultIconTintColor = ZhuiShuPalette.brandRed
        view.addSubview(staticTable)
        staticTable.shell.pinEdges(to: view)
        rebuildRows()
    }

    private func rebuildRows() {
        guard let user = repository.currentUser() else {
            staticTable.render(sections: [], emptyTitle: "请先登录查看账户信息")
            return
        }
        staticTable.render(sections: [
            ShellTableSection(headerTitle: "账户资产与权益", rows: [
                ShellTableRow(title: "我的 ID（点击复制）", subtitle: user.userID) {
                    UIPasteboard.general.string = user.userID
                    Shell.hud.toast("已复制用户 ID", style: .success)
                },
                ShellTableRow(title: "追书金币余额", subtitle: "\(user.goldenCoins) 金币 · 点击模拟充值 +100") { [weak self] in
                    _ = self?.repository.rechargeAccount(coins: 100, vouchers: 0)
                    Shell.hud.toast("充值成功！金币 +100", style: .success)
                    self?.rebuildRows()
                },
                ShellTableRow(title: "追书券余额", subtitle: "\(user.vouchers) 券 · 点击领取福利 +50") { [weak self] in
                    _ = self?.repository.rechargeAccount(coins: 0, vouchers: 50)
                    Shell.hud.toast("领取成功！追书券 +50", style: .success)
                    self?.rebuildRows()
                },
                ShellTableRow(
                    title: "VIP 会员状态",
                    subtitle: user.isVIP ? "已开通（免广告阅读）" : "未开通，开启体验免广告",
                    accessory: .toggle(isOn: user.isVIP) { [weak self] _ in
                        if let updated = self?.repository.toggleVIPStatus() {
                            Shell.hud.toast(updated.isVIP ? "已开通追书 VIP！" : "已关闭 VIP 体验", style: .success)
                        }
                        self?.rebuildRows()
                    }
                )
            ])
        ])
    }
}
