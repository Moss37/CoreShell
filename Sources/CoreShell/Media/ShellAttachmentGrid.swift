import UIKit

/// 可直接嵌入表单的媒体附件网格组件：
/// - 统一管理“已有远程/本地附件 + 本次新增”、数量配额、添加格显隐、删除、预览与视频时长角标
/// - 开放单元格、添加格与角标三个局部插槽；页面传入附件与规则即可直接使用
@MainActor
public final class ShellAttachmentGrid: UIView {
    public struct Configuration: Sendable {
        public var columns: Int
        public var spacing: CGFloat
        public var itemHeight: CGFloat
        public var cornerRadius: CGFloat
        public var showsCountSummary: Bool
        public var photoCaptureOptions: ShellPhotoCaptureOptions
        public var videoCaptureOptions: ShellVideoCaptureOptions?

        public init(
            columns: Int = 3,
            spacing: CGFloat = ShellMetrics.sm,
            itemHeight: CGFloat = 96,
            cornerRadius: CGFloat = ShellMetrics.radiusSm,
            showsCountSummary: Bool = true,
            photoCaptureOptions: ShellPhotoCaptureOptions = .default,
            videoCaptureOptions: ShellVideoCaptureOptions? = nil
        ) {
            self.columns = min(6, max(1, columns))
            self.spacing = max(0, spacing)
            self.itemHeight = max(56, itemHeight)
            self.cornerRadius = max(0, cornerRadius)
            self.showsCountSummary = showsCountSummary
            self.photoCaptureOptions = photoCaptureOptions
            self.videoCaptureOptions = videoCaptureOptions
        }

        public static let `default` = Configuration()
    }

    public private(set) var rules: ShellMediaSelectionRules
    public private(set) var attachments: [ShellMediaAttachment] = []
    public let picker: ShellMediaPicker
    public let configuration: Configuration

    /// 供测试或宿主观测当前是否显示“添加”入口以及数量提示文案
    public private(set) var isAddTileVisible = true
    public var countSummaryText: String? { summaryLabel.text }

    public var onAttachmentsChanged: (@MainActor ([ShellMediaAttachment]) -> Void)?
    public var onPreviewAttachment: (@MainActor (ShellMediaAttachment, Int) -> Void)?
    public var onRejectedAttachments: (@MainActor ([(attachment: ShellMediaAttachment, reason: ShellMediaRejectionReason)]) -> Void)?
    public var onAcquisitionFailure: (@MainActor (ShellMediaPickResult) -> Void)?

    /// 局部自定义插槽：开放附件单元格、添加格与角标渲染
    public var customCellBuilder: (@MainActor (ShellMediaAttachment) -> UIView)? {
        didSet { rebuildGrid() }
    }
    public var customAddTileBuilder: (@MainActor () -> UIView)? {
        didSet { rebuildGrid() }
    }
    public var customBadgeBuilder: (@MainActor (ShellMediaAttachment) -> UIView?)? {
        didSet { rebuildGrid() }
    }

    private let imagePipeline: ShellImagePipeline
    private let rootStack = UIStackView()
    private let summaryLabel = ShellLabel(style: .caption, color: .textSecondary)
    private let rowsStack = UIStackView()

    public init(
        rules: ShellMediaSelectionRules,
        initialAttachments: [ShellMediaAttachment] = [],
        configuration: Configuration = .default,
        picker: ShellMediaPicker = .shared,
        imagePipeline: ShellImagePipeline = .shared
    ) {
        self.rules = rules
        self.configuration = configuration
        self.picker = picker
        self.imagePipeline = imagePipeline
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        setupLayout()
        setAttachments(initialAttachments, notify: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: - 数据与规则操作

    public func setAttachments(_ newAttachments: [ShellMediaAttachment], notify: Bool = true) {
        let evaluated = ShellMediaQuotaEvaluator.merge(
            existing: [],
            incoming: newAttachments,
            rules: rules
        )
        attachments = evaluated.attachments
        rebuildGrid()
        if !evaluated.rejected.isEmpty {
            onRejectedAttachments?(evaluated.rejected)
        }
        if notify {
            onAttachmentsChanged?(attachments)
        }
    }

    public func updateRules(_ newRules: ShellMediaSelectionRules) {
        self.rules = newRules
        rebuildGrid()
    }

    public func remainingQuota() -> ShellMediaRemainingQuota {
        ShellMediaQuotaEvaluator.remainingQuota(existing: attachments, rules: rules)
    }

    public func removeAttachment(id: String) {
        guard let idx = attachments.firstIndex(where: { $0.id == id }) else { return }
        let removed = attachments.remove(at: idx)
        picker.fileStore.cleanupOwnedFiles(for: [removed])
        rebuildGrid()
        onAttachmentsChanged?(attachments)
    }

    // MARK: - 选择与拍摄入口（可直接调用，也由添加格默认菜单驱动）

    @discardableResult
    public func addFromPhotoLibrary(from presenter: UIViewController) async -> ShellMediaPickResult {
        let result = await picker.pickFromLibrary(from: presenter, existing: attachments, rules: rules)
        applyPickResult(result)
        return result
    }

    @discardableResult
    public func addByPhotoCapture(
        from presenter: UIViewController,
        options: ShellPhotoCaptureOptions? = nil
    ) async -> ShellMediaPickResult {
        let result = await picker.capturePhoto(
            from: presenter,
            existing: attachments,
            rules: rules,
            options: options ?? configuration.photoCaptureOptions
        )
        applyPickResult(result)
        return result
    }

    @discardableResult
    public func addByVideoCapture(
        from presenter: UIViewController,
        options: ShellVideoCaptureOptions? = nil
    ) async -> ShellMediaPickResult {
        let resolved = options ?? configuration.videoCaptureOptions ?? ShellVideoCaptureOptions(
            maxDuration: rules.maxVideoDuration ?? 180
        )
        let result = await picker.captureVideo(
            from: presenter,
            existing: attachments,
            rules: rules,
            options: resolved
        )
        applyPickResult(result)
        return result
    }

    private func applyPickResult(_ result: ShellMediaPickResult) {
        switch result {
        case let .completed(merged):
            let changed = (merged.attachments != attachments)
            attachments = merged.attachments
            rebuildGrid()
            if !merged.rejected.isEmpty {
                onRejectedAttachments?(merged.rejected)
            }
            if changed {
                onAttachmentsChanged?(attachments)
            }
        case .cancelled:
            // 取消保留原选择，不修改 attachments
            break
        case .permissionDenied, .hardwareUnavailable, .interrupted, .failed:
            onAcquisitionFailure?(result)
        }
    }

    // MARK: - 内部布局与渲染

    private func setupLayout() {
        rootStack.axis = .vertical
        rootStack.spacing = ShellMetrics.sm
        rootStack.alignment = .fill
        rootStack.translatesAutoresizingMaskIntoConstraints = false

        summaryLabel.isHidden = !configuration.showsCountSummary

        rowsStack.axis = .vertical
        rowsStack.spacing = configuration.spacing
        rowsStack.alignment = .fill

        rootStack.addArrangedSubview(summaryLabel)
        rootStack.addArrangedSubview(rowsStack)

        addSubview(rootStack)
        NSLayoutConstraint.activate([
            rootStack.topAnchor.constraint(equalTo: topAnchor),
            rootStack.leadingAnchor.constraint(equalTo: leadingAnchor),
            rootStack.trailingAnchor.constraint(equalTo: trailingAnchor),
            rootStack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    private func rebuildGrid() {
        rowsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }

        let quota = remainingQuota()
        isAddTileVisible = quota.canAddAny
        summaryLabel.text = makeSummaryText()
        summaryLabel.isHidden = !configuration.showsCountSummary

        var tiles: [UIView] = attachments.enumerated().map { index, item in
            makeAttachmentTile(item, index: index)
        }
        if isAddTileVisible {
            tiles.append(makeAddTile())
        }

        let columns = configuration.columns
        for start in stride(from: 0, to: tiles.count, by: columns) {
            let row = UIStackView()
            row.axis = .horizontal
            row.distribution = .fillEqually
            row.spacing = configuration.spacing
            for col in 0..<columns {
                let idx = start + col
                if idx < tiles.count {
                    row.addArrangedSubview(tiles[idx])
                } else {
                    let spacer = UIView()
                    spacer.isUserInteractionEnabled = false
                    row.addArrangedSubview(spacer)
                }
            }
            rowsStack.addArrangedSubview(row)
        }
    }

    private func makeSummaryText() -> String {
        if let maxImages = rules.maxImageCount, let maxVideos = rules.maxVideoCount, maxImages > 0, maxVideos > 0 {
            let imgCount = attachments.filter { $0.kind == .image }.count
            let vidCount = attachments.filter { $0.kind == .video }.count
            return "图片 \(imgCount)/\(maxImages) · 视频 \(vidCount)/\(maxVideos)"
        }
        return "已选 \(attachments.count)/\(rules.maxTotalCount)"
    }

    private func makeAttachmentTile(_ attachment: ShellMediaAttachment, index: Int) -> UIView {
        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.heightAnchor.constraint(equalToConstant: configuration.itemHeight).isActive = true
        container.layer.cornerRadius = configuration.cornerRadius
        container.clipsToBounds = true
        container.backgroundColor = ShellColor.bgSurface.uiColor

        let contentView = customCellBuilder?(attachment) ?? makeDefaultAttachmentContent(attachment)
        contentView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(contentView)
        NSLayoutConstraint.activate([
            contentView.topAnchor.constraint(equalTo: container.topAnchor),
            contentView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            contentView.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])

        // 预览点击按钮（置于底层覆盖内容，删除按钮在其上方避免误触）
        let previewButton = UIButton(type: .custom)
        previewButton.translatesAutoresizingMaskIntoConstraints = false
        previewButton.accessibilityLabel = attachment.kind == .video ? "预览第\(index + 1)个视频附件" : "预览第\(index + 1)个图片附件"
        previewButton.addAction(UIAction { [weak self] _ in
            self?.onPreviewAttachment?(attachment, index)
        }, for: .touchUpInside)
        container.addSubview(previewButton)
        NSLayoutConstraint.activate([
            previewButton.topAnchor.constraint(equalTo: container.topAnchor),
            previewButton.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            previewButton.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            previewButton.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])

        // 自定义角标或默认视频时长角标
        if let badgeView = customBadgeBuilder?(attachment) ?? makeDefaultBadge(for: attachment) {
            badgeView.translatesAutoresizingMaskIntoConstraints = false
            badgeView.isUserInteractionEnabled = false
            container.addSubview(badgeView)
            NSLayoutConstraint.activate([
                badgeView.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 6),
                badgeView.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -6)
            ])
        }

        // 右上角删除按钮
        let deleteButton = UIButton(type: .system)
        deleteButton.translatesAutoresizingMaskIntoConstraints = false
        deleteButton.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
        deleteButton.tintColor = UIColor.black.withAlphaComponent(0.7)
        deleteButton.backgroundColor = UIColor.white.withAlphaComponent(0.9)
        deleteButton.layer.cornerRadius = 14
        deleteButton.accessibilityLabel = "删除第\(index + 1)个附件"
        deleteButton.addAction(UIAction { [weak self] _ in
            self?.removeAttachment(id: attachment.id)
        }, for: .touchUpInside)
        container.addSubview(deleteButton)
        NSLayoutConstraint.activate([
            deleteButton.topAnchor.constraint(equalTo: container.topAnchor, constant: 4),
            deleteButton.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -4),
            deleteButton.widthAnchor.constraint(equalToConstant: 28),
            deleteButton.heightAnchor.constraint(equalToConstant: 28)
        ])

        return container
    }

    private func makeDefaultAttachmentContent(_ attachment: ShellMediaAttachment) -> UIView {
        let imageView = ShellImageView(contentMode: .scaleAspectFill, pipeline: imagePipeline)
        imageView.backgroundColor = ShellColor.divider.uiColor.withAlphaComponent(0.3)

        if let thumbURL = attachment.preview.thumbnailURL {
            if thumbURL.isFileURL, let localImage = UIImage(contentsOfFile: thumbURL.path) {
                imageView.image = localImage
            } else if !thumbURL.isFileURL {
                imageView.setImage(url: thumbURL, placeholder: UIImage(systemName: attachment.kind == .video ? "video.fill" : "photo"))
            } else {
                imageView.image = UIImage(systemName: attachment.kind == .video ? "video.fill" : "photo")
            }
        } else if let localURL = attachment.localFileURL, attachment.kind == .image, let img = UIImage(contentsOfFile: localURL.path) {
            imageView.image = img
        } else {
            imageView.contentMode = .center
            imageView.image = UIImage(systemName: attachment.kind == .video ? "video.fill" : "photo")
            imageView.tintColor = ShellColor.textSecondary.uiColor
        }
        return imageView
    }

    private func makeDefaultBadge(for attachment: ShellMediaAttachment) -> UIView? {
        guard attachment.kind == .video else { return nil }
        let text = attachment.preview.formattedDuration ?? "视频"
        return ShellBadge(
            content: .text(text),
            style: ShellBadge.Style(
                backgroundColor: UIColor.black.withAlphaComponent(0.65),
                textColor: .white
            )
        )
    }

    private func makeAddTile() -> UIView {
        let container = UIControl()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.heightAnchor.constraint(equalToConstant: configuration.itemHeight).isActive = true
        container.layer.cornerRadius = configuration.cornerRadius
        container.layer.borderWidth = 1
        container.layer.borderColor = ShellColor.divider.uiColor.cgColor
        container.backgroundColor = ShellColor.bgSurface.uiColor
        container.accessibilityLabel = "添加附件"
        container.accessibilityTraits = .button

        let inner = customAddTileBuilder?() ?? makeDefaultAddContent()
        inner.isUserInteractionEnabled = false
        inner.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(inner)
        NSLayoutConstraint.activate([
            inner.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            inner.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            inner.leadingAnchor.constraint(greaterThanOrEqualTo: container.leadingAnchor, constant: 4),
            inner.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -4)
        ])

        container.addAction(UIAction { [weak self] _ in
            self?.presentDefaultAddActionSheet()
        }, for: .touchUpInside)
        return container
    }

    private func makeDefaultAddContent() -> UIView {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 4

        let plus = UIImageView(image: UIImage(systemName: "plus"))
        plus.tintColor = ShellColor.textSecondary.uiColor
        let label = ShellLabel(style: .caption, color: .textSecondary)
        label.text = "添加"
        stack.addArrangedSubview(plus)
        stack.addArrangedSubview(label)
        return stack
    }

    private func presentDefaultAddActionSheet() {
        guard let presenter = findNearestViewController() else { return }
        let quota = remainingQuota()
        guard quota.canAddAny else { return }

        let sheet = UIAlertController(title: nil, message: nil, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: "从相册选择", style: .default) { [weak self, weak presenter] _ in
            guard let self, let presenter else { return }
            Task { @MainActor in _ = await self.addFromPhotoLibrary(from: presenter) }
        })
        if quota.images > 0 {
            sheet.addAction(UIAlertAction(title: "拍照", style: .default) { [weak self, weak presenter] _ in
                guard let self, let presenter else { return }
                Task { @MainActor in _ = await self.addByPhotoCapture(from: presenter) }
            })
        }
        if quota.videos > 0 {
            sheet.addAction(UIAlertAction(title: "拍摄视频", style: .default) { [weak self, weak presenter] _ in
                guard let self, let presenter else { return }
                Task { @MainActor in _ = await self.addByVideoCapture(from: presenter) }
            })
        }
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        presenter.present(sheet, animated: true)
    }

    private func findNearestViewController() -> UIViewController? {
        var responder: UIResponder? = next
        while let current = responder {
            if let vc = current as? UIViewController {
                return vc
            }
            responder = current.next
        }
        return nil
    }
}
