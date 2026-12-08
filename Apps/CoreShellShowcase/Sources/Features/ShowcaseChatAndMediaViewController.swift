import CoreShell
import UIKit

/// Tab 3：聊天输入 + 媒体附件网格 + M3U 解析与取帧演示
@MainActor
public final class ShowcaseChatAndMediaViewController: UIViewController, UITableViewDataSource {
    private let modeSegment = UISegmentedControl(items: ["聊天输入", "附件与M3U"])

    // 聊天模式区域
    private let chatContainer = UIView()
    private let messageTableView = UITableView(frame: .zero, style: .plain)
    public private(set) var chatComposer: ShellChatComposer!
    public private(set) var messages: [String] = [
        "欢迎体验 ShellChatComposer：支持文字多行、组合 Emoji 删除、按住说话与「＋」功能面板。"
    ]

    // 媒体与 M3U 区域
    private let mediaScroll = ShellScrollStack(spacing: ShellMetrics.md)
    public private(set) var attachmentGrid: ShellAttachmentGrid!
    private let m3uOutputLabel = ShellLabel(style: .caption, color: .textSecondary)

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "聊天与媒体能力"
        view.backgroundColor = ShellColor.bgCanvas.uiColor

        modeSegment.selectedSegmentIndex = 0
        modeSegment.addTarget(self, action: #selector(handleSegmentChanged), for: .valueChanged)
        modeSegment.translatesAutoresizingMaskIntoConstraints = false

        setupChatSection()
        setupMediaSection()

        view.addSubview(modeSegment)
        view.addSubview(chatContainer)
        view.addSubview(mediaScroll)

        mediaScroll.isHidden = true
        NSLayoutConstraint.activate([
            modeSegment.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: ShellMetrics.sm),
            modeSegment.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: ShellMetrics.md),
            modeSegment.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -ShellMetrics.md),

            chatContainer.topAnchor.constraint(equalTo: modeSegment.bottomAnchor, constant: ShellMetrics.sm),
            chatContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            chatContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            chatContainer.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),

            mediaScroll.topAnchor.constraint(equalTo: modeSegment.bottomAnchor, constant: ShellMetrics.sm),
            mediaScroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            mediaScroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            mediaScroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor)
        ])
    }

    private func setupChatSection() {
        chatContainer.translatesAutoresizingMaskIntoConstraints = false

        let sendCourseAction = ShellChatComposerAction(
            id: "showcase.send_course",
            title: "发课程",
            systemImageName: "book.fill"
        )
        let config = ShellChatComposerConfiguration(
            placeholder: "输入消息或切换语音/表情/更多...",
            actions: ShellChatComposerAction.defaultActions + [sendCourseAction]
        )
        chatComposer = ShellChatComposer(configuration: config)
        chatComposer.onEvent = { [weak self] event in
            self?.handleComposerEvent(event)
        }
        chatComposer.onKeyboardHeightChange = { [weak self] overlap, _ in
            if overlap > 0 {
                self?.scrollToLatestMessage(animated: false)
            }
        }

        messageTableView.dataSource = self
        messageTableView.keyboardDismissMode = .onDrag
        messageTableView.register(UITableViewCell.self, forCellReuseIdentifier: "MsgCell")
        messageTableView.translatesAutoresizingMaskIntoConstraints = false

        let dismissTap = UITapGestureRecognizer(target: self, action: #selector(handleDismissChatInput))
        dismissTap.cancelsTouchesInView = false
        messageTableView.addGestureRecognizer(dismissTap)

        chatContainer.addSubview(messageTableView)
        chatContainer.addSubview(chatComposer)
        NSLayoutConstraint.activate([
            messageTableView.topAnchor.constraint(equalTo: chatContainer.topAnchor),
            messageTableView.leadingAnchor.constraint(equalTo: chatContainer.leadingAnchor),
            messageTableView.trailingAnchor.constraint(equalTo: chatContainer.trailingAnchor),
            messageTableView.bottomAnchor.constraint(equalTo: chatComposer.topAnchor),

            chatComposer.leadingAnchor.constraint(equalTo: chatContainer.leadingAnchor),
            chatComposer.trailingAnchor.constraint(equalTo: chatContainer.trailingAnchor),
            chatComposer.bottomAnchor.constraint(equalTo: chatContainer.bottomAnchor)
        ])
    }

    private func setupMediaSection() {
        mediaScroll.translatesAutoresizingMaskIntoConstraints = false

        let gridHeader = ShellSectionHeader(
            title: "附件网格 ShellAttachmentGrid",
            subtitle: "预设：最多 3 个混合附件（含 1 个远程回显图，占配额）"
        )
        mediaScroll.add(gridHeader)

        let remoteSample = ShellMediaAttachment.remoteImage(
            id: "demo-remote-1",
            url: URL(string: "https://example.com/demo.jpg")!
        )
        attachmentGrid = ShellAttachmentGrid(
            rules: .mixed(maxTotal: 3, maxVideoDuration: 180),
            initialAttachments: [remoteSample]
        )
        attachmentGrid.onPreviewAttachment = { item, idx in
            Shell.hud.toast("预览第 \(idx + 1) 项（\(item.kind.rawValue)）", style: .info)
        }
        attachmentGrid.onAcquisitionFailure = { failure in
            Shell.hud.toast("采集状态：\(failure)", style: .warning)
        }

        let gridCard = ShellCard(spacing: ShellMetrics.sm)
        let switchRuleBtn = ShellButton("切换为“图1/视频1 + 限长3分钟”规则", variant: .secondary)
        switchRuleBtn.onTap { [weak self] in
            guard let self else { return }
            self.attachmentGrid.updateRules(.mixed(maxTotal: 2, maxImages: 1, maxVideos: 1, maxVideoDuration: 180))
            Shell.hud.toast("已切换为分类配额规则", style: .success)
        }
        gridCard.contentStack.add([attachmentGrid, switchRuleBtn])
        mediaScroll.add(gridCard)

        // M3U 纯解析器演示卡片
        let m3uCard = ShellCard(spacing: ShellMetrics.sm)
        let m3uTitle = ShellLabel(style: .title2, color: .textPrimary)
        m3uTitle.text = "M3U 频道目录解析器"
        m3uOutputLabel.numberOfLines = 0
        m3uOutputLabel.text = "点击下方按钮演示标准 M3U 解析、HTML 错误页拦截与 HLS 分片清单识别。"

        let parseValidBtn = ShellButton("解析标准 IPTV 清单", variant: .primary)
        parseValidBtn.onTap { [weak self] in
            self?.runValidM3UDemo()
        }
        let parseInvalidBtn = ShellButton("检测 HTML / HLS 分片拦截", variant: .secondary)
        parseInvalidBtn.onTap { [weak self] in
            self?.runInvalidM3UDemo()
        }
        m3uCard.contentStack.add([m3uTitle, m3uOutputLabel, parseValidBtn, parseInvalidBtn])
        mediaScroll.add(m3uCard)
    }

    private func handleComposerEvent(_ event: ShellChatComposerEvent) {
        switch event {
        case let .submitText(sub):
            appendMessage("文字：\(sub.text)")
        case let .submitVoice(note):
            appendMessage(String(format: "语音：%.1f 秒（%@）", note.duration, note.fileURL.lastPathComponent))
        case let .submitSticker(id, _):
            appendMessage("贴纸：\(id)")
        case let .triggerAction(action):
            switch action.id {
            case ShellChatComposerAction.photoLibrary.id:
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let res = await ShellMediaPicker.shared.pickFromLibrary(
                        from: self,
                        rules: .mixed(maxTotal: 9, maxVideoDuration: 180)
                    )
                    self.handleMediaPickResult(res, sourceLabel: "仿微信相册")
                }
            case ShellChatComposerAction.camera.id:
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let res = await ShellMediaPicker.shared.captureMedia(
                        from: self,
                        rules: .mixed(maxTotal: 1, maxVideoDuration: 60)
                    )
                    self.handleMediaPickResult(res, sourceLabel: "仿微信拍摄")
                }
            case ShellChatComposerAction.videoCall.id:
                appendMessage("[视频通话] 已发起高清音视频通话邀请")
            case ShellChatComposerAction.location.id:
                appendMessage("[位置] 北京市朝阳区 · 距你 120m")
            case ShellChatComposerAction.redPacket.id:
                appendMessage("[红包] 恭喜发财，大吉大利 🧧")
            case ShellChatComposerAction.transfer.id:
                appendMessage("[转账] ¥88.00 · 等待对方确认收款")
            case ShellChatComposerAction.voiceInput.id:
                chatComposer.controller.setMode(.voice)
                Shell.hud.toast("已切换至语音输入模式", style: .info)
            case ShellChatComposerAction.favorites.id:
                appendMessage("[收藏] 已分享收藏笔记：CoreShell 架构设计规范")
            case ShellChatComposerAction.file.id:
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let demoFiles = Self.makeShowcaseChatFiles()
                    let res = await ShellFilePicker.shared.pickFiles(
                        from: self,
                        maxSelectionCount: 5,
                        initialChatFiles: demoFiles
                    )
                    if case let .completed(files) = res, !files.isEmpty {
                        let summary = files.map { "\($0.fileName)(\($0.formattedSize))" }.joined(separator: "、")
                        self.appendMessage("[文件] 已发送 \(files.count) 个：\(summary)")
                    }
                }
            case ShellChatComposerAction.contactCard.id:
                appendMessage("[名片] 推荐联系人：CoreShell 技术支持")
            case ShellChatComposerAction.music.id:
                appendMessage("[音乐] 正在分享：晴天 - 周杰伦 🎵")
            case ShellChatComposerAction.poll.id:
                appendMessage("[群投票] 发起投票：下个版本优先优化哪项能力？")
            default:
                appendMessage("动作：\(action.title) [\(action.id)]")
            }
        case let .voiceError(error):
            Shell.hud.toast("语音状态：\(error)", style: .warning)
        case .modeChanged:
            break
        }
    }

    private func appendMessage(_ text: String) {
        messages.append(text)
        messageTableView.reloadData()
        scrollToLatestMessage(animated: true)
    }

    private func handleMediaPickResult(_ result: ShellMediaPickResult, sourceLabel: String) {
        switch result {
        case let .completed(merged):
            guard !merged.added.isEmpty else { return }
            let summary = merged.added.map { item -> String in
                item.kind == .video
                    ? "视频(\(item.preview.formattedDuration ?? "未知时长"))"
                    : "图片"
            }.joined(separator: "、")
            appendMessage("\(sourceLabel)：已获取 \(merged.added.count) 项（\(summary)）")
        case .cancelled:
            break
        case let .permissionDenied(kind):
            Shell.hud.toast("请在系统设置中开启「\(kind.displayName)」权限", style: .warning)
        case .hardwareUnavailable:
            Shell.hud.toast("当前设备无可用摄像头（请在真机体验自定义拍照与录像）", style: .warning)
        case let .interrupted(reason), let .failed(reason):
            Shell.hud.toast("\(sourceLabel)失败：\(reason)", style: .error)
        }
    }

    private func scrollToLatestMessage(animated: Bool) {
        guard !messages.isEmpty else { return }
        let lastRow = IndexPath(row: messages.count - 1, section: 0)
        messageTableView.scrollToRow(at: lastRow, at: .bottom, animated: animated)
    }

    @objc private func handleDismissChatInput() {
        chatComposer.dismissInput()
    }

    private static func makeShowcaseChatFiles() -> [ShellPickedFile] {
        let now = Date()
        let base = FileManager.default.temporaryDirectory
        return [
            ShellPickedFile(
                id: "demo-file-pdf",
                fileURL: base.appendingPathComponent("CoreShell_Architecture_v2.pdf"),
                fileName: "CoreShell_Architecture_v2.pdf",
                fileSizeBytes: 2_516_582,
                modifiedAt: now.addingTimeInterval(-600),
                sourceLabel: "聊天文件"
            ),
            ShellPickedFile(
                id: "demo-file-doc",
                fileURL: base.appendingPathComponent("产品交互评审纪要.docx"),
                fileName: "产品交互评审纪要.docx",
                fileSizeBytes: 348_160,
                modifiedAt: now.addingTimeInterval(-3600),
                sourceLabel: "聊天文件"
            ),
            ShellPickedFile(
                id: "demo-file-xls",
                fileURL: base.appendingPathComponent("Q4性能压测数据表.xlsx"),
                fileName: "Q4性能压测数据表.xlsx",
                fileSizeBytes: 1_126_400,
                modifiedAt: now.addingTimeInterval(-86_400),
                sourceLabel: "聊天文件"
            ),
            ShellPickedFile(
                id: "demo-file-ppt",
                fileURL: base.appendingPathComponent("iOS组件库升级路线图.pptx"),
                fileName: "iOS组件库升级路线图.pptx",
                fileSizeBytes: 5_872_025,
                modifiedAt: now.addingTimeInterval(-172_800),
                sourceLabel: "聊天文件"
            ),
            ShellPickedFile(
                id: "demo-file-zip",
                fileURL: base.appendingPathComponent("设计切图资源包.zip"),
                fileName: "设计切图资源包.zip",
                fileSizeBytes: 12_582_912,
                modifiedAt: now.addingTimeInterval(-259_200),
                sourceLabel: "聊天文件"
            )
        ]
    }

    private func runValidM3UDemo() {
        let sample = """
        #EXTM3U
        #EXTINF:-1 tvg-id="cctv1" group-title="央视",CCTV-1 综合
        streams/cctv1.m3u8
        #EXTINF:-1 tvg-id="hb1" group-title="卫视",湖北卫视
        streams/hb.m3u8
        """
        let base = URL(string: "https://iptv.example.com/list.m3u")!
        if let channels = try? ShellM3UParser.parse(sample, baseURL: base) {
            let lines = channels.map { "• [\($0.group ?? "未分组")] \($0.name) -> \($0.mediaURL.absoluteString)" }
            m3uOutputLabel.text = "解析成功（\(channels.count) 条）：\n" + lines.joined(separator: "\n")
        }
    }

    private func runInvalidM3UDemo() {
        var report: [String] = []
        do {
            _ = try ShellM3UParser.parse("<html><body>404 Not Found</body></html>")
        } catch {
            report.append("HTML 拦截：\(error)")
        }
        do {
            _ = try ShellM3UParser.parse("#EXTM3U\n#EXT-X-TARGETDURATION:6\nseg1.ts\n#EXT-X-ENDLIST")
        } catch {
            report.append("HLS 分片拦截：\(error)")
        }
        m3uOutputLabel.text = report.joined(separator: "\n")
    }

    @objc private func handleSegmentChanged() {
        let isChat = (modeSegment.selectedSegmentIndex == 0)
        if !isChat {
            chatComposer.dismissInput()
        }
        chatContainer.isHidden = !isChat
        mediaScroll.isHidden = isChat
    }

    public func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        messages.count
    }

    public func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "MsgCell", for: indexPath)
        var config = cell.defaultContentConfiguration()
        config.text = messages[indexPath.row]
        config.textProperties.numberOfLines = 0
        cell.contentConfiguration = config
        return cell
    }
}
