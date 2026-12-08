import CoreShell
import UIKit

/// 追书社区（4 频道切换：综合讨论 / 书评区 / 书荒互助 / 关注动态，支持发帖、通知中心与帖子详情回复）
@MainActor
public final class ZSCommunityViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private let repository: ZSShelfRepository
    private let channelSegment = UISegmentedControl(items: ZSCommunityChannel.allCases.map(\.title))
    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private var selectedChannel: ZSCommunityChannel = .discussion
    private var posts: [ZSCommunityPost] = []

    public init(repository: ZSShelfRepository = .shared) {
        self.repository = repository
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "追书社区"
        view.backgroundColor = ShellColor.bgCanvas.uiColor

        navigationItem.leftBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: ZhuiShuConstants.Icons.bell),
            style: .plain,
            target: self,
            action: #selector(didTapNotifications)
        )
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "发帖",
            style: .plain,
            target: self,
            action: #selector(didTapCompose)
        )

        channelSegment.selectedSegmentIndex = 0
        channelSegment.addTarget(self, action: #selector(didChangeChannel), for: .valueChanged)
        channelSegment.translatesAutoresizingMaskIntoConstraints = false

        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: ZhuiShuConstants.CellID.post)
        tableView.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(channelSegment)
        view.addSubview(tableView)
        NSLayoutConstraint.activate([
            channelSegment.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            channelSegment.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            channelSegment.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),

            tableView.topAnchor.constraint(equalTo: channelSegment.bottomAnchor, constant: 8),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    public override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reloadPosts()
    }

    @objc private func didChangeChannel() {
        let all = ZSCommunityChannel.allCases
        selectedChannel = all[max(0, min(all.count - 1, channelSegment.selectedSegmentIndex))]
        reloadPosts()
    }

    private func reloadPosts() {
        posts = repository.communityPosts(channel: selectedChannel)
        let unread = repository.unreadNotificationCount()
        navigationItem.leftBarButtonItem?.tintColor = unread > 0 ? ZhuiShuPalette.brandRed : nil
        tableView.reloadData()
    }

    @objc private func didTapNotifications() {
        navigationController?.pushViewController(ZSNotificationViewController(repository: repository), animated: true)
    }

    @objc private func didTapCompose() {
        let compose = ZSComposePostViewController(defaultChannel: selectedChannel, repository: repository) { [weak self] in
            self?.reloadPosts()
        }
        present(UINavigationController(rootViewController: compose), animated: true)
    }

    public func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { posts.count }

    public func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: ZhuiShuConstants.CellID.post, for: indexPath)
        let post = posts[indexPath.row]
        var config = cell.defaultContentConfiguration()
        config.text = "[\(post.tag)] \(post.title)"
        let likeIcon = post.isLiked ? "❤️" : "👍"
        config.secondaryText = "\(post.author) · \(likeIcon) \(post.likeCount) · 💬 \(post.comments.count)\n\(post.body)"
        config.secondaryTextProperties.numberOfLines = 3
        config.secondaryTextProperties.color = .secondaryLabel
        cell.contentConfiguration = config
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    public func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let detail = ZSForumDetailViewController(postID: posts[indexPath.row].id, repository: repository)
        navigationController?.pushViewController(detail, animated: true)
    }
}

/// 社区帖子详情与评论回复页（支持点赞、关注作者与实时发表回复）
@MainActor
public final class ZSForumDetailViewController: UIViewController {
    private let postID: String
    private let repository: ZSShelfRepository
    private let scroll = ShellScrollStack(spacing: ShellMetrics.md)

    public init(postID: String, repository: ZSShelfRepository = .shared) {
        self.postID = postID
        self.repository = repository
        super.init(nibName: nil, bundle: nil)
        hidesBottomBarWhenPushed = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "帖子详情"
        view.backgroundColor = ShellColor.bgCanvas.uiColor
        view.addSubview(scroll)
        scroll.shell.pinEdges(to: view.safeAreaLayoutGuide)
        rebuild()
    }

    private func rebuild() {
        for v in scroll.arrangedSubviews { v.removeFromSuperview() }
        guard let post = repository.communityPosts().first(where: { $0.id == postID }) else { return }

        let titleLabel = UILabel()
        titleLabel.text = post.title
        titleLabel.font = .systemFont(ofSize: 20, weight: .bold)
        titleLabel.numberOfLines = 0

        let authorLabel = UILabel()
        authorLabel.text = "作者：\(post.author) · #\(post.tag)"
        authorLabel.font = .systemFont(ofSize: 13)
        authorLabel.textColor = .secondaryLabel

        let bodyDisplayView = ZSCoreTextDisplayView()
        let contentWidth = max(240, view.bounds.width - ShellMetrics.md * 2)
        let richStyle = ZSCoreTextStyle(fontSize: 15, lineSpacing: 7, paragraphSpacing: 8, alignment: .left)
        let richLayout = ZSCoreTextParser.parseAndBuildLayout(
            markup: post.body,
            maxWidth: contentWidth,
            style: richStyle,
            textColor: .label,
            accentColor: ZhuiShuPalette.brandRed
        )
        bodyDisplayView.applyLayout(richLayout)
        bodyDisplayView.heightAnchor.constraint(equalToConstant: richLayout.contentSize.height + 8).isActive = true
        bodyDisplayView.onTapBook = { [weak self] token in
            guard let self else { return }
            if let matched = ZSCatalogSeedService.defaultBooks().first(where: { $0.id == token.bookID || $0.title == token.title }) {
                self.navigationController?.pushViewController(ZSBookDetailViewController(book: matched, repository: self.repository), animated: true)
            } else {
                self.navigationController?.pushViewController(ZSSearchViewController(repository: self.repository, initialKeyword: token.title), animated: true)
            }
        }
        bodyDisplayView.onTapLink = { [weak self] link in
            guard let self else { return }
            if link.kind == .booklist {
                self.navigationController?.pushViewController(ZSTopicListViewController(repository: self.repository), animated: true)
            } else {
                Shell.hud.toast("打开链接：\(link.title)", style: .info)
            }
        }
        bodyDisplayView.onCopySelection = { _ in
            Shell.hud.toast("已复制选中文字", style: .success)
        }

        var likeCfg = UIButton.Configuration.tinted()
        likeCfg.title = post.isLiked ? "已点赞 (\(post.likeCount))" : "点赞 (\(post.likeCount))"
        let likeBtn = UIButton(configuration: likeCfg, primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            self.repository.toggleLikePost(postID: self.postID)
            self.rebuild()
        })

        let isFollowing = repository.isFollowing(author: post.author)
        var followCfg = UIButton.Configuration.tinted()
        followCfg.title = isFollowing ? "已关注作者" : "+ 关注作者"
        let followBtn = UIButton(configuration: followCfg, primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            let nowFollowing = self.repository.toggleFollow(author: post.author)
            Shell.hud.toast(nowFollowing ? "已关注 \(post.author)" : "已取消关注", style: .info)
            self.rebuild()
        })

        var replyCfg = UIButton.Configuration.filled()
        replyCfg.title = "回复"
        replyCfg.baseBackgroundColor = ZhuiShuPalette.brandRed
        let replyBtn = UIButton(configuration: replyCfg, primaryAction: UIAction { [weak self] _ in
            self?.presentReplyAlert()
        })

        let actionRow = ShellStack(axis: .horizontal, spacing: 8, alignment: .fill, distribution: .fillEqually)
            .add([likeBtn, followBtn, replyBtn])

        let commentHeader = UILabel()
        commentHeader.text = "全部评论 (\(post.comments.count))"
        commentHeader.font = .systemFont(ofSize: 16, weight: .semibold)

        scroll.add([titleLabel, authorLabel, bodyDisplayView, actionRow, commentHeader])

        if post.comments.isEmpty {
            let empty = UILabel()
            empty.text = "暂无评论，来发表第一条回复吧～"
            empty.font = .systemFont(ofSize: 13)
            empty.textColor = .secondaryLabel
            scroll.add(empty)
        } else {
            for comment in post.comments {
                let cLabel = UILabel()
                cLabel.numberOfLines = 0
                cLabel.font = .systemFont(ofSize: 14)
                cLabel.text = "\(comment.author)：\(comment.content)"
                scroll.add(cLabel)
            }
        }
    }

    private func presentReplyAlert() {
        let alert = UIAlertController(title: "发表评论", message: nil, preferredStyle: .alert)
        alert.addTextField { $0.placeholder = "输入回复内容..." }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "发送", style: .default) { [weak self] _ in
            guard let self,
                  let text = alert.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty else { return }
            self.repository.addComment(to: self.postID, content: text)
            Shell.hud.toast("回复成功", style: .success)
            self.rebuild()
        })
        present(alert, animated: true)
    }
}

/// 社区发布新帖页
@MainActor
public final class ZSComposePostViewController: UIViewController {
    private let defaultChannel: ZSCommunityChannel
    private let repository: ZSShelfRepository
    private let onPublished: @MainActor () -> Void

    private let titleField = UITextField()
    private let bodyTextView = UITextView()

    public init(defaultChannel: ZSCommunityChannel, repository: ZSShelfRepository = .shared, onPublished: @escaping @MainActor () -> Void) {
        self.defaultChannel = defaultChannel
        self.repository = repository
        self.onPublished = onPublished
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "发布到「\(defaultChannel.title)」"
        view.backgroundColor = ShellColor.bgCanvas.uiColor

        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "取消", style: .plain, target: self, action: #selector(didTapCancel))
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "发布", style: .done, target: self, action: #selector(didTapPublish))

        titleField.borderStyle = .roundedRect
        titleField.placeholder = "输入帖子标题..."

        bodyTextView.font = .systemFont(ofSize: 15)
        bodyTextView.layer.borderColor = ShellColor.divider.uiColor.cgColor
        bodyTextView.layer.borderWidth = 0.5
        bodyTextView.layer.cornerRadius = 8
        bodyTextView.heightAnchor.constraint(equalToConstant: 200).isActive = true

        let stack = ShellStack(axis: .vertical, spacing: ShellMetrics.md)
            .add([titleField, bodyTextView])
        view.addSubview(stack)
        stack.shell.pinTopAndHorizontal(to: view.safeAreaLayoutGuide, inset: ShellMetrics.lg)
    }

    @objc private func didTapCancel() { dismiss(animated: true) }

    @objc private func didTapPublish() {
        let postTitle = titleField.text.orEmpty.trimmingCharacters(in: .whitespacesAndNewlines)
        let postBody = bodyTextView.text.orEmpty.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !postTitle.isEmpty, !postBody.isEmpty else {
            Shell.hud.toast("标题和正文不能为空", style: .warning)
            return
        }
        repository.publishPost(title: postTitle, body: postBody, channel: defaultChannel, tag: defaultChannel.title)
        dismiss(animated: true) { [onPublished] in
            Shell.hud.toast("发布成功", style: .success)
            onPublished()
        }
    }
}

/// 通知中心（重要通知 / 互动消息 + 一键全部已读）
@MainActor
public final class ZSNotificationViewController: UIViewController, UITableViewDataSource {
    private let repository: ZSShelfRepository
    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private var items: [ZSNotificationItem] = []

    public init(repository: ZSShelfRepository = .shared) {
        self.repository = repository
        super.init(nibName: nil, bundle: nil)
        hidesBottomBarWhenPushed = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "消息通知"
        view.backgroundColor = ShellColor.bgCanvas.uiColor
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "全部已读", style: .plain, target: self, action: #selector(didTapMarkAllRead))

        items = repository.notifications()
        tableView.dataSource = self
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: ZhuiShuConstants.CellID.notification)
        view.addSubview(tableView)
        tableView.shell.pinEdges(to: view)
    }

    @objc private func didTapMarkAllRead() {
        repository.markAllNotificationsRead()
        items = repository.notifications()
        tableView.reloadData()
        Shell.hud.toast("全部通知已标记已读", style: .success)
    }

    public func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { items.count }

    public func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: ZhuiShuConstants.CellID.notification, for: indexPath)
        let item = items[indexPath.row]
        var config = cell.defaultContentConfiguration()
        config.text = (item.isRead ? "" : "● ") + item.title
        config.textProperties.color = item.isRead ? .secondaryLabel : .label
        config.secondaryText = item.detail
        config.secondaryTextProperties.numberOfLines = 2
        cell.contentConfiguration = config
        return cell
    }
}

/// 发现页（基于 CoreShell.ShellStaticTableView 声明式驱动，零 DataSource/Delegate 样板代码）
@MainActor
public final class ZSDiscoverViewController: UIViewController {
    private let repository: ZSShelfRepository
    private let staticTable = ShellStaticTableView(style: .insetGrouped)

    public init(repository: ZSShelfRepository = .shared) {
        self.repository = repository
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "发现"
        view.backgroundColor = ShellColor.bgCanvas.uiColor

        staticTable.defaultIconTintColor = ZhuiShuPalette.brandRed
        view.addSubview(staticTable)
        staticTable.shell.pinEdges(to: view)

        staticTable.render(sections: [
            ShellTableSection(rows: [
                ShellTableRow(title: "排行榜", subtitle: "男生榜 · 女生榜 · 口碑神作榜", systemImage: ZhuiShuConstants.Icons.trophy) { [weak self] in
                    guard let self else { return }
                    self.navigationController?.pushViewController(ZSRankingViewController(repository: self.repository), animated: true)
                },
                ShellTableRow(title: "主题书单", subtitle: "本周最热 · 精选书单一键全收", systemImage: ZhuiShuConstants.Icons.topic) { [weak self] in
                    guard let self else { return }
                    self.navigationController?.pushViewController(ZSTopicListViewController(repository: self.repository), animated: true)
                },
                ShellTableRow(title: "有声听书专区", subtitle: "热门有声书专辑 · 离线语音播放/倍速/定时关闭", systemImage: ZhuiShuConstants.Icons.headphones) { [weak self] in
                    guard let self else { return }
                    self.navigationController?.pushViewController(ZSVoiceBookListViewController(repository: self.repository), animated: true)
                },
                ShellTableRow(title: "网页书城 / 站点浏览", subtitle: "基于 CoreShell WebContainer 直达书城与书源站点", systemImage: ZhuiShuConstants.Icons.safari) { [weak self] in
                    guard let self, let url = URL(string: ZhuiShuConstants.SourceDefaults.webStoreURLString) else { return }
                    self.navigationController?.pushViewController(ZSWebStoreViewController(url: url, repository: self.repository), animated: true)
                },
                ShellTableRow(title: "随机看书", subtitle: "盲盒挑一本高分好书立刻开读", systemImage: ZhuiShuConstants.Icons.dice) { [weak self] in
                    guard let self, let randomBook = ZSCatalogSeedService.defaultBooks().randomElement() else { return }
                    self.navigationController?.pushViewController(ZSBookDetailViewController(book: randomBook, repository: self.repository), animated: true)
                },
                ShellTableRow(title: "自定义书源管理", subtitle: "添加、编辑、JSON 导入导出与规则验证", systemImage: ZhuiShuConstants.Icons.globe) { [weak self] in
                    guard let self else { return }
                    self.navigationController?.pushViewController(ZSSourcesViewController(repository: self.repository), animated: true)
                },
                ShellTableRow(title: "搜索全站书库", subtitle: "书城目录与全网书源双模式检索", systemImage: ZhuiShuConstants.Icons.search) { [weak self] in
                    guard let self else { return }
                    self.navigationController?.pushViewController(ZSSearchViewController(repository: self.repository), animated: true)
                }
            ])
        ])
    }
}
