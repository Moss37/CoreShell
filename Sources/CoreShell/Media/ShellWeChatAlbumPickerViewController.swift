@preconcurrency import AVFoundation
@preconcurrency import Photos
import PhotosUI
import UIKit

/// 仿微信自定义相册选择器：
/// - 顶部相册切换胶囊（下拉选择相册分组）+ 取消按钮
/// - 4 列紧凑网格 + 右上角微信绿序号圆标（取消自动重排）+ 视频时长角标 + 配额满自动暗色遮罩
/// - 底部预览按钮（支持双击缩放与左右滑动全屏预览）、原图开关、微信绿“发送(N)”按钮
/// - 兼容 iOS 14+ 部分照片权限（`limited`）提示条
@MainActor
public final class ShellWeChatAlbumPickerViewController: UIViewController {
    public struct AlbumGroup {
        public let title: String
        public let collection: PHAssetCollection
        public let fetchResult: PHFetchResult<PHAsset>
    }

    private let rules: ShellMediaSelectionRules
    private let existingAttachments: [ShellMediaAttachment]
    private let fileStore: ShellMediaFileStore
    private let completion: @MainActor (ShellMediaDriverOutcome) -> Void

    private let wechatGreen = UIColor(red: 0.03, green: 0.76, blue: 0.38, alpha: 1.0)
    private let canvasBg = UIColor(red: 0.11, green: 0.11, blue: 0.12, alpha: 1.0)
    private let barBg = UIColor(red: 0.15, green: 0.15, blue: 0.16, alpha: 0.96)

    private let topBar = UIView()
    private let cancelButton = UIButton(type: .system)
    private let albumSwitchButton = UIButton(type: .system)
    private let limitedBanner = UIView()
    private let collectionView: UICollectionView
    private let bottomBar = UIView()
    private let previewButton = UIButton(type: .system)
    private let originalButton = UIButton(type: .system)
    private let sendButton = UIButton(type: .system)
    private let emptyLabel = UILabel()
    private let exportOverlay = UIView()
    private let exportSpinner = UIActivityIndicatorView(style: .large)

    private let albumDrawerBackdrop = UIView()
    private let albumTableView = UITableView(frame: .zero, style: .plain)
    private var albumDrawerHeightConstraint: NSLayoutConstraint!
    private var limitedBannerHeightConstraint: NSLayoutConstraint!

    private let imageManager = PHCachingImageManager()
    private var albums: [AlbumGroup] = []
    private var currentAlbumIndex: Int = 0
    private var currentAssets: [PHAsset] = []
    private var selectedAssetIDs: [String] = []
    private var selectedAssetsByID: [String: PHAsset] = [:]
    private var isOriginalSelected = false
    private var isAlbumDrawerOpen = false
    private var didFinish = false

    private var existingImageCount: Int {
        existingAttachments.filter { $0.kind == .image }.count
    }

    private var existingVideoCount: Int {
        existingAttachments.filter { $0.kind == .video }.count
    }

    public init(
        rules: ShellMediaSelectionRules,
        existing: [ShellMediaAttachment] = [],
        fileStore: ShellMediaFileStore = .shared,
        completion: @escaping @MainActor (ShellMediaDriverOutcome) -> Void
    ) {
        self.rules = rules
        self.existingAttachments = existing
        self.fileStore = fileStore
        self.completion = completion

        let layout = UICollectionViewFlowLayout()
        layout.minimumInteritemSpacing = 2
        layout.minimumLineSpacing = 2
        self.collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)

        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = canvasBg
        setupUI()
        loadPhotoAlbums()
    }

    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if let layout = collectionView.collectionViewLayout as? UICollectionViewFlowLayout {
            let columns: CGFloat = 4
            let spacing: CGFloat = 2
            let side = floor((collectionView.bounds.width - spacing * (columns - 1)) / columns)
            if side > 0 && abs(layout.itemSize.width - side) > 0.5 {
                layout.itemSize = CGSize(width: side, height: side)
            }
        }
    }

    // MARK: - 公开状态（供预览页与单测读取）

    internal var selectedAssets: [PHAsset] {
        selectedAssetIDs.compactMap { selectedAssetsByID[$0] }
    }

    internal func selectionIndex(for asset: PHAsset) -> Int? {
        selectedAssetIDs.firstIndex(of: asset.localIdentifier)
    }

    // MARK: - 加载相册与资源

    private func loadPhotoAlbums() {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        limitedBannerHeightConstraint.constant = (status == .limited) ? 38 : 0
        limitedBanner.isHidden = (status != .limited)

        let fetchOptions = PHFetchOptions()
        fetchOptions.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]

        let quota = ShellMediaQuotaEvaluator.remainingQuota(existing: existingAttachments, rules: rules)
        if quota.images > 0 && quota.videos == 0 {
            fetchOptions.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
        } else if quota.videos > 0 && quota.images == 0 {
            fetchOptions.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.video.rawValue)
        } else {
            fetchOptions.predicate = NSPredicate(
                format: "mediaType == %d OR mediaType == %d",
                PHAssetMediaType.image.rawValue,
                PHAssetMediaType.video.rawValue
            )
        }

        var loadedAlbums: [AlbumGroup] = []
        let smartSubtypes: [PHAssetCollectionSubtype] = [
            .smartAlbumUserLibrary,
            .smartAlbumFavorites,
            .smartAlbumVideos,
            .smartAlbumScreenshots
        ]
        for subtype in smartSubtypes {
            let collections = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: subtype, options: nil)
            collections.enumerateObjects { collection, _, _ in
                let result = PHAsset.fetchAssets(in: collection, options: fetchOptions)
                if result.count > 0 || subtype == .smartAlbumUserLibrary {
                    loadedAlbums.append(AlbumGroup(
                        title: collection.localizedTitle ?? "最近项目",
                        collection: collection,
                        fetchResult: result
                    ))
                }
            }
        }

        let userCollections = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: nil)
        userCollections.enumerateObjects { collection, _, _ in
            let result = PHAsset.fetchAssets(in: collection, options: fetchOptions)
            if result.count > 0 {
                loadedAlbums.append(AlbumGroup(
                    title: collection.localizedTitle ?? "相册",
                    collection: collection,
                    fetchResult: result
                ))
            }
        }

        albums = loadedAlbums
        selectAlbum(at: 0)
        albumTableView.reloadData()
    }

    private func selectAlbum(at index: Int) {
        guard albums.indices.contains(index) else {
            currentAssets = []
            emptyLabel.isHidden = false
            updateAlbumSwitchTitle("最近项目")
            collectionView.reloadData()
            return
        }
        currentAlbumIndex = index
        let album = albums[index]
        var list: [PHAsset] = []
        list.reserveCapacity(album.fetchResult.count)
        album.fetchResult.enumerateObjects { asset, _, _ in
            list.append(asset)
        }
        currentAssets = list
        emptyLabel.isHidden = !list.isEmpty
        updateAlbumSwitchTitle(album.title)
        collectionView.reloadData()
        updateBottomBar()
    }

    // MARK: - 选中与配额校验

    private func canSelect(asset: PHAsset) -> (allowed: Bool, reason: String?) {
        if selectionIndex(for: asset) != nil {
            return (true, nil)
        }
        let kind: ShellMediaKind = (asset.mediaType == .video) ? .video : .image
        if kind == .video, let maxDur = rules.maxVideoDuration, asset.duration > maxDur + 0.5 {
            let maxMin = Int(maxDur / 60)
            return (false, "视频时长不能超过 \(maxMin > 0 ? "\(maxMin) 分钟" : "\(Int(maxDur)) 秒")")
        }

        let totalSelected = existingAttachments.count + selectedAssetIDs.count
        if totalSelected >= rules.maxTotalCount {
            return (false, "最多只能选择 \(rules.maxTotalCount) 项")
        }

        if kind == .image, let maxImg = rules.maxImageCount {
            let currentImg = existingImageCount + selectedAssets.filter { $0.mediaType == .image }.count
            if currentImg >= maxImg {
                return (false, "最多只能选择 \(maxImg) 张图片")
            }
        }
        if kind == .video, let maxVid = rules.maxVideoCount {
            let currentVid = existingVideoCount + selectedAssets.filter { $0.mediaType == .video }.count
            if currentVid >= maxVid {
                return (false, "最多只能选择 \(maxVid) 个视频")
            }
        }
        return (true, nil)
    }

    @discardableResult
    internal func toggleSelection(for asset: PHAsset) -> Bool {
        let id = asset.localIdentifier
        if let idx = selectedAssetIDs.firstIndex(of: id) {
            selectedAssetIDs.remove(at: idx)
            selectedAssetsByID.removeValue(forKey: id)
            refreshVisibleCellsAndBottomBar()
            return true
        }

        let check = canSelect(asset: asset)
        guard check.allowed else {
            if let reason = check.reason {
                Shell.hud.toast(reason, style: .warning)
            }
            return false
        }

        selectedAssetIDs.append(id)
        selectedAssetsByID[id] = asset
        refreshVisibleCellsAndBottomBar()
        return true
    }

    private func refreshVisibleCellsAndBottomBar() {
        for cell in collectionView.visibleCells {
            guard let mediaCell = cell as? WeChatAssetGridCell,
                  let indexPath = collectionView.indexPath(for: cell),
                  currentAssets.indices.contains(indexPath.item) else { continue }
            let asset = currentAssets[indexPath.item]
            let idx = selectionIndex(for: asset)
            let selectable = (idx != nil) || canSelect(asset: asset).allowed
            mediaCell.updateSelection(number: idx.map { $0 + 1 }, isDimmed: !selectable, accentColor: wechatGreen)
        }
        updateBottomBar()
    }

    private func updateBottomBar() {
        let count = selectedAssetIDs.count
        previewButton.isEnabled = count > 0
        previewButton.alpha = count > 0 ? 1.0 : 0.4

        sendButton.isEnabled = count > 0
        sendButton.backgroundColor = count > 0 ? wechatGreen : UIColor(white: 0.25, alpha: 1.0)
        sendButton.setTitleColor(count > 0 ? .white : UIColor(white: 0.55, alpha: 1.0), for: .normal)
        sendButton.setTitle(count > 0 ? "发送(\(count))" : "发送", for: .normal)
    }

    // MARK: - 导出并确认

    @objc private func handleCancelTap() {
        finish(with: .cancelled())
    }

    @objc private func handleOriginalToggle() {
        isOriginalSelected.toggle()
        let symbol = isOriginalSelected ? "checkmark.circle.fill" : "circle"
        originalButton.setImage(UIImage(systemName: symbol), for: .normal)
        originalButton.tintColor = isOriginalSelected ? wechatGreen : UIColor(white: 0.85, alpha: 1.0)
    }

    @objc private func handlePreviewTap() {
        let assets = selectedAssets
        guard !assets.isEmpty else { return }
        openPreview(assets: assets, initialIndex: 0)
    }

    @objc private func handleSendTap() {
        let assets = selectedAssets
        guard !assets.isEmpty, !didFinish else { return }

        exportOverlay.isHidden = false
        exportSpinner.startAnimating()
        view.isUserInteractionEnabled = false

        let fileStore = self.fileStore
        let useOriginal = self.isOriginalSelected
        Task { @MainActor [weak self] in
            var exported: [ShellMediaAttachment] = []
            for asset in assets {
                if let attachment = await Self.exportAsset(asset, useOriginal: useOriginal, fileStore: fileStore) {
                    exported.append(attachment)
                }
            }
            guard let self else { return }
            self.exportSpinner.stopAnimating()
            self.exportOverlay.isHidden = true
            self.view.isUserInteractionEnabled = true

            if exported.isEmpty {
                self.finish(with: .failed("未能导出所选照片或视频"))
            } else {
                self.finish(with: .picked(exported))
            }
        }
    }

    private func finish(with outcome: ShellMediaDriverOutcome) {
        guard !didFinish else { return }
        didFinish = true
        dismiss(animated: true) { [completion] in
            completion(outcome)
        }
    }

    private func openPreview(assets: [PHAsset], initialIndex: Int) {
        let previewVC = ShellWeChatMediaPreviewViewController(
            assets: assets,
            initialIndex: initialIndex,
            selectionNumberProvider: { [weak self] asset in
                self?.selectionIndex(for: asset).map { $0 + 1 }
            },
            selectedCountProvider: { [weak self] in
                self?.selectedAssetIDs.count ?? 0
            },
            onToggleSelect: { [weak self] asset in
                self?.toggleSelection(for: asset) ?? false
            },
            onConfirmSend: { [weak self] in
                self?.handleSendTap()
            }
        )
        present(previewVC, animated: true)
    }

    // MARK: - 相册抽屉切换

    @objc private func handleAlbumSwitchTap() {
        setAlbumDrawer(open: !isAlbumDrawerOpen)
    }

    @objc private func handleDrawerBackdropTap() {
        setAlbumDrawer(open: false)
    }

    private func setAlbumDrawer(open: Bool) {
        guard !albums.isEmpty else { return }
        isAlbumDrawerOpen = open
        updateAlbumSwitchTitle(albums[safe: currentAlbumIndex]?.title ?? "最近项目")
        let targetHeight: CGFloat = open ? min(360, CGFloat(albums.count) * 64) : 0
        if open {
            albumDrawerBackdrop.isHidden = false
            albumDrawerBackdrop.alpha = 0
        }
        albumDrawerHeightConstraint.constant = targetHeight
        UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseOut]) {
            self.albumDrawerBackdrop.alpha = open ? 1 : 0
            self.view.layoutIfNeeded()
        } completion: { _ in
            if !open {
                self.albumDrawerBackdrop.isHidden = true
            }
        }
    }

    private func updateAlbumSwitchTitle(_ title: String) {
        let arrow = isAlbumDrawerOpen ? " ▴" : " ▾"
        albumSwitchButton.setTitle(title + arrow, for: .normal)
    }

    @objc private func handleManageLimitedPhotos() {
        PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: self)
    }

    // MARK: - PHAsset 导出至 ShellMediaFileStore

    private static func exportAsset(
        _ asset: PHAsset,
        useOriginal: Bool,
        fileStore: ShellMediaFileStore
    ) async -> ShellMediaAttachment? {
        if asset.mediaType == .video {
            return await exportVideoAsset(asset, fileStore: fileStore)
        }
        return await exportImageAsset(asset, useOriginal: useOriginal, fileStore: fileStore)
    }

    private static func exportImageAsset(
        _ asset: PHAsset,
        useOriginal: Bool,
        fileStore: ShellMediaFileStore
    ) async -> ShellMediaAttachment? {
        await withCheckedContinuation { continuation in
            let options = PHImageRequestOptions()
            options.isNetworkAccessAllowed = true
            options.deliveryMode = .highQualityFormat
            options.version = .current
            options.resizeMode = useOriginal ? .none : .fast

            let targetSize = useOriginal
                ? PHImageManagerMaximumSize
                : CGSize(width: 2048, height: 2048)

            var resumed = false
            PHImageManager.default().requestImage(
                for: asset,
                targetSize: targetSize,
                contentMode: .aspectFit,
                options: options
            ) { image, info in
                let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                if isDegraded { return }
                guard !resumed else { return }
                resumed = true

                guard let image else {
                    continuation.resume(returning: nil as ShellMediaAttachment?)
                    return
                }
                let quality: CGFloat = useOriginal ? 0.96 : 0.85
                guard let jpegData = image.jpegData(compressionQuality: quality),
                      let url = try? fileStore.writeTemporaryData(jpegData, fileExtension: "jpg") else {
                    continuation.resume(returning: nil as ShellMediaAttachment?)
                    return
                }
                let pixelSize = CGSize(
                    width: image.size.width * image.scale,
                    height: image.size.height * image.scale
                )
                let attachment = ShellMediaAttachment.localImage(
                    id: asset.localIdentifier,
                    fileURL: url,
                    source: .photoLibrary(assetIdentifier: asset.localIdentifier),
                    pixelSize: pixelSize,
                    ownsTemporaryFile: true
                )
                continuation.resume(returning: attachment)
            }
        }
    }

    private static func exportVideoAsset(
        _ asset: PHAsset,
        fileStore: ShellMediaFileStore
    ) async -> ShellMediaAttachment? {
        let stagedURL: URL? = await withCheckedContinuation { continuation in
            let options = PHVideoRequestOptions()
            options.isNetworkAccessAllowed = true
            options.deliveryMode = .highQualityFormat
            PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { avAsset, _, _ in
                guard let avAsset else {
                    continuation.resume(returning: nil as URL?)
                    return
                }
                if let urlAsset = avAsset as? AVURLAsset {
                    let ext = urlAsset.url.pathExtension.isEmpty ? "mov" : urlAsset.url.pathExtension
                    let copied = try? fileStore.stageTemporaryCopy(from: urlAsset.url, preferredExtension: ext)
                    continuation.resume(returning: copied)
                    return
                }
                guard let exportSession = AVAssetExportSession(asset: avAsset, presetName: AVAssetExportPresetMediumQuality) else {
                    continuation.resume(returning: nil as URL?)
                    return
                }
                let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mp4")
                exportSession.outputURL = tempURL
                exportSession.outputFileType = .mp4
                exportSession.exportAsynchronously {
                    guard exportSession.status == .completed else {
                        try? FileManager.default.removeItem(at: tempURL)
                        continuation.resume(returning: nil as URL?)
                        return
                    }
                    let copied = try? fileStore.stageTemporaryCopy(from: tempURL, preferredExtension: "mp4")
                    try? FileManager.default.removeItem(at: tempURL)
                    continuation.resume(returning: copied)
                }
            }
        }
        guard let fileURL = stagedURL else { return nil }

        let meta = await ShellVideoMetadataExtractor.extract(from: fileURL, fileStore: fileStore)
        return ShellMediaAttachment.localVideo(
            id: asset.localIdentifier,
            fileURL: fileURL,
            thumbnailURL: meta.thumbnailURL,
            durationSeconds: meta.durationSeconds ?? asset.duration,
            pixelSize: meta.pixelSize,
            source: .photoLibrary(assetIdentifier: asset.localIdentifier),
            ownsTemporaryFile: true
        )
    }

    // MARK: - UI 搭建

    private func setupUI() {
        // 顶部栏
        topBar.backgroundColor = barBg
        topBar.translatesAutoresizingMaskIntoConstraints = false

        cancelButton.setTitle("取消", for: .normal)
        cancelButton.setTitleColor(.white, for: .normal)
        cancelButton.titleLabel?.font = .systemFont(ofSize: 16, weight: .regular)
        cancelButton.addTarget(self, action: #selector(handleCancelTap), for: .touchUpInside)
        cancelButton.translatesAutoresizingMaskIntoConstraints = false

        albumSwitchButton.setTitle("最近项目 ▾", for: .normal)
        albumSwitchButton.setTitleColor(.white, for: .normal)
        albumSwitchButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
        albumSwitchButton.backgroundColor = UIColor(white: 0.24, alpha: 1.0)
        albumSwitchButton.layer.cornerRadius = 15
        albumSwitchButton.contentEdgeInsets = UIEdgeInsets(top: 5, left: 14, bottom: 5, right: 14)
        albumSwitchButton.addTarget(self, action: #selector(handleAlbumSwitchTap), for: .touchUpInside)
        albumSwitchButton.translatesAutoresizingMaskIntoConstraints = false

        topBar.addSubview(cancelButton)
        topBar.addSubview(albumSwitchButton)

        // 部分照片权限提示条
        limitedBanner.backgroundColor = UIColor(white: 0.18, alpha: 1.0)
        limitedBanner.isHidden = true
        limitedBanner.translatesAutoresizingMaskIntoConstraints = false
        let limitedLabel = UILabel()
        limitedLabel.text = "仅访问部分照片"
        limitedLabel.font = .systemFont(ofSize: 13)
        limitedLabel.textColor = UIColor(white: 0.8, alpha: 1.0)
        limitedLabel.translatesAutoresizingMaskIntoConstraints = false
        let manageBtn = UIButton(type: .system)
        manageBtn.setTitle("管理更多 >", for: .normal)
        manageBtn.setTitleColor(wechatGreen, for: .normal)
        manageBtn.titleLabel?.font = .systemFont(ofSize: 13, weight: .medium)
        manageBtn.addTarget(self, action: #selector(handleManageLimitedPhotos), for: .touchUpInside)
        manageBtn.translatesAutoresizingMaskIntoConstraints = false
        limitedBanner.addSubview(limitedLabel)
        limitedBanner.addSubview(manageBtn)

        // 4 列网格
        collectionView.backgroundColor = canvasBg
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.register(WeChatAssetGridCell.self, forCellWithReuseIdentifier: WeChatAssetGridCell.reuseID)
        collectionView.translatesAutoresizingMaskIntoConstraints = false

        emptyLabel.text = "当前相册暂无可选照片或视频"
        emptyLabel.textColor = UIColor(white: 0.6, alpha: 1.0)
        emptyLabel.font = .systemFont(ofSize: 15)
        emptyLabel.isHidden = true
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false

        // 底部栏
        bottomBar.backgroundColor = barBg
        bottomBar.translatesAutoresizingMaskIntoConstraints = false

        previewButton.setTitle("预览", for: .normal)
        previewButton.setTitleColor(.white, for: .normal)
        previewButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .medium)
        previewButton.addTarget(self, action: #selector(handlePreviewTap), for: .touchUpInside)
        previewButton.translatesAutoresizingMaskIntoConstraints = false

        originalButton.setTitle(" 原图", for: .normal)
        originalButton.setImage(UIImage(systemName: "circle"), for: .normal)
        originalButton.tintColor = UIColor(white: 0.85, alpha: 1.0)
        originalButton.setTitleColor(.white, for: .normal)
        originalButton.titleLabel?.font = .systemFont(ofSize: 14)
        originalButton.addTarget(self, action: #selector(handleOriginalToggle), for: .touchUpInside)
        originalButton.translatesAutoresizingMaskIntoConstraints = false

        sendButton.setTitle("发送", for: .normal)
        sendButton.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        sendButton.layer.cornerRadius = 6
        sendButton.contentEdgeInsets = UIEdgeInsets(top: 6, left: 14, bottom: 6, right: 14)
        sendButton.addTarget(self, action: #selector(handleSendTap), for: .touchUpInside)
        sendButton.translatesAutoresizingMaskIntoConstraints = false

        bottomBar.addSubview(previewButton)
        bottomBar.addSubview(originalButton)
        bottomBar.addSubview(sendButton)

        // 相册切换抽屉
        albumDrawerBackdrop.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        albumDrawerBackdrop.isHidden = true
        albumDrawerBackdrop.translatesAutoresizingMaskIntoConstraints = false
        let backdropTap = UITapGestureRecognizer(target: self, action: #selector(handleDrawerBackdropTap))
        backdropTap.cancelsTouchesInView = false
        albumDrawerBackdrop.addGestureRecognizer(backdropTap)

        albumTableView.backgroundColor = UIColor(red: 0.16, green: 0.16, blue: 0.17, alpha: 1.0)
        albumTableView.separatorColor = UIColor(white: 0.25, alpha: 1.0)
        albumTableView.rowHeight = 64
        albumTableView.dataSource = self
        albumTableView.delegate = self
        albumTableView.register(WeChatAlbumRowCell.self, forCellReuseIdentifier: WeChatAlbumRowCell.reuseID)
        albumTableView.translatesAutoresizingMaskIntoConstraints = false

        // 导出加载遮罩
        exportOverlay.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        exportOverlay.isHidden = true
        exportOverlay.translatesAutoresizingMaskIntoConstraints = false
        exportSpinner.color = .white
        exportSpinner.translatesAutoresizingMaskIntoConstraints = false
        exportOverlay.addSubview(exportSpinner)

        view.addSubview(collectionView)
        view.addSubview(emptyLabel)
        view.addSubview(limitedBanner)
        view.addSubview(topBar)
        view.addSubview(bottomBar)
        view.addSubview(albumDrawerBackdrop)
        view.addSubview(albumTableView)
        view.addSubview(exportOverlay)

        limitedBannerHeightConstraint = limitedBanner.heightAnchor.constraint(equalToConstant: 0)
        albumDrawerHeightConstraint = albumTableView.heightAnchor.constraint(equalToConstant: 0)

        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: view.topAnchor),
            topBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            topBar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 48),

            cancelButton.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 16),
            cancelButton.bottomAnchor.constraint(equalTo: topBar.bottomAnchor, constant: -10),

            albumSwitchButton.centerXAnchor.constraint(equalTo: topBar.centerXAnchor),
            albumSwitchButton.centerYAnchor.constraint(equalTo: cancelButton.centerYAnchor),

            limitedBanner.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            limitedBanner.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            limitedBanner.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            limitedBannerHeightConstraint,

            limitedLabel.leadingAnchor.constraint(equalTo: limitedBanner.leadingAnchor, constant: 14),
            limitedLabel.centerYAnchor.constraint(equalTo: limitedBanner.centerYAnchor),
            manageBtn.trailingAnchor.constraint(equalTo: limitedBanner.trailingAnchor, constant: -14),
            manageBtn.centerYAnchor.constraint(equalTo: limitedBanner.centerYAnchor),

            bottomBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bottomBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bottomBar.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            bottomBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -52),

            previewButton.leadingAnchor.constraint(equalTo: bottomBar.leadingAnchor, constant: 16),
            previewButton.topAnchor.constraint(equalTo: bottomBar.topAnchor, constant: 12),

            originalButton.centerXAnchor.constraint(equalTo: bottomBar.centerXAnchor),
            originalButton.centerYAnchor.constraint(equalTo: previewButton.centerYAnchor),

            sendButton.trailingAnchor.constraint(equalTo: bottomBar.trailingAnchor, constant: -16),
            sendButton.centerYAnchor.constraint(equalTo: previewButton.centerYAnchor),

            collectionView.topAnchor.constraint(equalTo: limitedBanner.bottomAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: bottomBar.topAnchor),

            emptyLabel.centerXAnchor.constraint(equalTo: collectionView.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: collectionView.centerYAnchor),

            albumDrawerBackdrop.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            albumDrawerBackdrop.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            albumDrawerBackdrop.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            albumDrawerBackdrop.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            albumTableView.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            albumTableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            albumTableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            albumDrawerHeightConstraint,

            exportOverlay.topAnchor.constraint(equalTo: view.topAnchor),
            exportOverlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            exportOverlay.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            exportOverlay.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            exportSpinner.centerXAnchor.constraint(equalTo: exportOverlay.centerXAnchor),
            exportSpinner.centerYAnchor.constraint(equalTo: exportOverlay.centerYAnchor)
        ])

        updateBottomBar()
    }
}

// MARK: - UICollectionViewDataSource & Delegate

extension ShellWeChatAlbumPickerViewController: UICollectionViewDataSource, UICollectionViewDelegate {
    public func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        currentAssets.count
    }

    public func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        guard let cell = collectionView.dequeueReusableCell(
            withReuseIdentifier: WeChatAssetGridCell.reuseID,
            for: indexPath
        ) as? WeChatAssetGridCell else {
            return UICollectionViewCell()
        }
        let asset = currentAssets[indexPath.item]
        let idx = selectionIndex(for: asset)
        let selectable = (idx != nil) || canSelect(asset: asset).allowed
        cell.configure(
            asset: asset,
            imageManager: imageManager,
            selectionNumber: idx.map { $0 + 1 },
            isDimmed: !selectable,
            accentColor: wechatGreen
        ) { [weak self] in
            self?.toggleSelection(for: asset)
        }
        return cell
    }

    public func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard currentAssets.indices.contains(indexPath.item) else { return }
        openPreview(assets: currentAssets, initialIndex: indexPath.item)
    }
}

// MARK: - 相册列表下拉选择

extension ShellWeChatAlbumPickerViewController: UITableViewDataSource, UITableViewDelegate {
    public func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        albums.count
    }

    public func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let cell = tableView.dequeueReusableCell(
            withIdentifier: WeChatAlbumRowCell.reuseID,
            for: indexPath
        ) as? WeChatAlbumRowCell else {
            return UITableViewCell()
        }
        let album = albums[indexPath.row]
        cell.configure(
            album: album,
            isSelected: indexPath.row == currentAlbumIndex,
            imageManager: imageManager,
            accentColor: wechatGreen
        )
        return cell
    }

    public func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        selectAlbum(at: indexPath.row)
        setAlbumDrawer(open: false)
        tableView.reloadData()
    }
}

// MARK: - 仿微信网格 Cell

@MainActor
private final class WeChatAssetGridCell: UICollectionViewCell {
    static let reuseID = "WeChatAssetGridCell"

    private let imageView = UIImageView()
    private let videoGradient = UIView()
    private let durationLabel = UILabel()
    private let dimmedOverlay = UIView()
    private let checkButton = UIButton(type: .custom)
    private let badgeCircle = UILabel()

    private var representedAssetID: String?
    private var requestID: PHImageRequestID = PHInvalidImageRequestID
    private var onToggleSelect: (@MainActor () -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.clipsToBounds = true
        contentView.backgroundColor = UIColor(white: 0.18, alpha: 1.0)

        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.translatesAutoresizingMaskIntoConstraints = false

        videoGradient.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        videoGradient.isHidden = true
        videoGradient.translatesAutoresizingMaskIntoConstraints = false

        durationLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        durationLabel.textColor = .white
        durationLabel.translatesAutoresizingMaskIntoConstraints = false
        videoGradient.addSubview(durationLabel)

        dimmedOverlay.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        dimmedOverlay.isUserInteractionEnabled = false
        dimmedOverlay.isHidden = true
        dimmedOverlay.translatesAutoresizingMaskIntoConstraints = false

        badgeCircle.font = .monospacedDigitSystemFont(ofSize: 12, weight: .bold)
        badgeCircle.textAlignment = .center
        badgeCircle.layer.cornerRadius = 11
        badgeCircle.layer.masksToBounds = true
        badgeCircle.layer.borderWidth = 1.5
        badgeCircle.isUserInteractionEnabled = false
        badgeCircle.translatesAutoresizingMaskIntoConstraints = false

        checkButton.addTarget(self, action: #selector(handleCheckTap), for: .touchUpInside)
        checkButton.translatesAutoresizingMaskIntoConstraints = false
        checkButton.addSubview(badgeCircle)

        contentView.addSubview(imageView)
        contentView.addSubview(videoGradient)
        contentView.addSubview(dimmedOverlay)
        contentView.addSubview(checkButton)

        NSLayoutConstraint.activate([
            imageView.topAnchor.constraint(equalTo: contentView.topAnchor),
            imageView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            imageView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

            videoGradient.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            videoGradient.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            videoGradient.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            videoGradient.heightAnchor.constraint(equalToConstant: 22),

            durationLabel.trailingAnchor.constraint(equalTo: videoGradient.trailingAnchor, constant: -5),
            durationLabel.centerYAnchor.constraint(equalTo: videoGradient.centerYAnchor),

            dimmedOverlay.topAnchor.constraint(equalTo: contentView.topAnchor),
            dimmedOverlay.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            dimmedOverlay.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            dimmedOverlay.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

            checkButton.topAnchor.constraint(equalTo: contentView.topAnchor),
            checkButton.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            checkButton.widthAnchor.constraint(equalToConstant: 40),
            checkButton.heightAnchor.constraint(equalToConstant: 40),

            badgeCircle.topAnchor.constraint(equalTo: checkButton.topAnchor, constant: 6),
            badgeCircle.trailingAnchor.constraint(equalTo: checkButton.trailingAnchor, constant: -6),
            badgeCircle.widthAnchor.constraint(equalToConstant: 22),
            badgeCircle.heightAnchor.constraint(equalToConstant: 22)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func prepareForReuse() {
        super.prepareForReuse()
        if requestID != PHInvalidImageRequestID {
            PHImageManager.default().cancelImageRequest(requestID)
            requestID = PHInvalidImageRequestID
        }
        representedAssetID = nil
        imageView.image = nil
    }

    func configure(
        asset: PHAsset,
        imageManager: PHCachingImageManager,
        selectionNumber: Int?,
        isDimmed: Bool,
        accentColor: UIColor,
        onToggleSelect: @escaping @MainActor () -> Void
    ) {
        representedAssetID = asset.localIdentifier
        self.onToggleSelect = onToggleSelect

        if asset.mediaType == .video {
            videoGradient.isHidden = false
            let secs = Int(asset.duration.rounded())
            durationLabel.text = String(format: "▶ %02d:%02d", secs / 60, secs % 60)
        } else {
            videoGradient.isHidden = true
        }

        updateSelection(number: selectionNumber, isDimmed: isDimmed, accentColor: accentColor)

        let scale = UIScreen.main.scale
        let targetSize = CGSize(width: max(80, bounds.width) * scale, height: max(80, bounds.height) * scale)
        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true

        let expectedID = asset.localIdentifier
        requestID = imageManager.requestImage(
            for: asset,
            targetSize: targetSize,
            contentMode: .aspectFill,
            options: options
        ) { [weak self] image, _ in
            guard let self, self.representedAssetID == expectedID, let image else { return }
            self.imageView.image = image
        }
    }

    func updateSelection(number: Int?, isDimmed: Bool, accentColor: UIColor) {
        dimmedOverlay.isHidden = !isDimmed
        if let number {
            badgeCircle.text = "\(number)"
            badgeCircle.textColor = .white
            badgeCircle.backgroundColor = accentColor
            badgeCircle.layer.borderColor = accentColor.cgColor
        } else {
            badgeCircle.text = nil
            badgeCircle.backgroundColor = UIColor.black.withAlphaComponent(0.28)
            badgeCircle.layer.borderColor = UIColor.white.withAlphaComponent(0.9).cgColor
        }
    }

    @objc private func handleCheckTap() {
        onToggleSelect?()
    }
}

// MARK: - 相册分组列表 Cell

@MainActor
private final class WeChatAlbumRowCell: UITableViewCell {
    static let reuseID = "WeChatAlbumRowCell"

    private let coverView = UIImageView()
    private let nameLabel = UILabel()
    private let countLabel = UILabel()
    private let checkmarkView = UIImageView(image: UIImage(systemName: "checkmark"))

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = UIColor(red: 0.16, green: 0.16, blue: 0.17, alpha: 1.0)
        selectedBackgroundView = UIView()
        selectedBackgroundView?.backgroundColor = UIColor(white: 0.24, alpha: 1.0)

        coverView.contentMode = .scaleAspectFill
        coverView.clipsToBounds = true
        coverView.layer.cornerRadius = 4
        coverView.backgroundColor = UIColor(white: 0.25, alpha: 1.0)
        coverView.translatesAutoresizingMaskIntoConstraints = false

        nameLabel.font = .systemFont(ofSize: 15, weight: .medium)
        nameLabel.textColor = .white
        nameLabel.translatesAutoresizingMaskIntoConstraints = false

        countLabel.font = .systemFont(ofSize: 13)
        countLabel.textColor = UIColor(white: 0.6, alpha: 1.0)
        countLabel.translatesAutoresizingMaskIntoConstraints = false

        checkmarkView.translatesAutoresizingMaskIntoConstraints = false

        contentView.addSubview(coverView)
        contentView.addSubview(nameLabel)
        contentView.addSubview(countLabel)
        contentView.addSubview(checkmarkView)

        NSLayoutConstraint.activate([
            coverView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 14),
            coverView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            coverView.widthAnchor.constraint(equalToConstant: 48),
            coverView.heightAnchor.constraint(equalToConstant: 48),

            nameLabel.leadingAnchor.constraint(equalTo: coverView.trailingAnchor, constant: 12),
            nameLabel.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),

            countLabel.leadingAnchor.constraint(equalTo: nameLabel.trailingAnchor, constant: 8),
            countLabel.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),

            checkmarkView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            checkmarkView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(
        album: ShellWeChatAlbumPickerViewController.AlbumGroup,
        isSelected: Bool,
        imageManager: PHCachingImageManager,
        accentColor: UIColor
    ) {
        nameLabel.text = album.title
        countLabel.text = "(\(album.fetchResult.count))"
        checkmarkView.isHidden = !isSelected
        checkmarkView.tintColor = accentColor
        coverView.image = nil

        if let first = album.fetchResult.firstObject {
            imageManager.requestImage(
                for: first,
                targetSize: CGSize(width: 96, height: 96),
                contentMode: .aspectFill,
                options: nil
            ) { [weak self] image, _ in
                self?.coverView.image = image
            }
        }
    }
}

// MARK: - 仿微信全屏大图与视频预览器

@MainActor
public final class ShellWeChatMediaPreviewViewController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegate {
    private let assets: [PHAsset]
    private var currentIndex: Int
    private let selectionNumberProvider: @MainActor (PHAsset) -> Int?
    private let selectedCountProvider: @MainActor () -> Int
    private let onToggleSelect: @MainActor (PHAsset) -> Bool
    private let onConfirmSend: @MainActor () -> Void

    private let wechatGreen = UIColor(red: 0.03, green: 0.76, blue: 0.38, alpha: 1.0)
    private let collectionView: UICollectionView
    private let topBar = UIView()
    private let backButton = UIButton(type: .system)
    private let indexLabel = UILabel()
    private let selectButton = UIButton(type: .custom)
    private let bottomBar = UIView()
    private let sendButton = UIButton(type: .system)
    private var barsHidden = false
    private var didScrollInitial = false

    public init(
        assets: [PHAsset],
        initialIndex: Int,
        selectionNumberProvider: @escaping @MainActor (PHAsset) -> Int?,
        selectedCountProvider: @escaping @MainActor () -> Int,
        onToggleSelect: @escaping @MainActor (PHAsset) -> Bool,
        onConfirmSend: @escaping @MainActor () -> Void
    ) {
        self.assets = assets
        self.currentIndex = min(max(0, initialIndex), max(0, assets.count - 1))
        self.selectionNumberProvider = selectionNumberProvider
        self.selectedCountProvider = selectedCountProvider
        self.onToggleSelect = onToggleSelect
        self.onConfirmSend = onConfirmSend

        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.minimumLineSpacing = 0
        layout.minimumInteritemSpacing = 0
        self.collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)

        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        setupUI()
        updateBarState()
    }

    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if let layout = collectionView.collectionViewLayout as? UICollectionViewFlowLayout,
           collectionView.bounds.width > 0 {
            if layout.itemSize != collectionView.bounds.size {
                layout.itemSize = collectionView.bounds.size
            }
            if !didScrollInitial && assets.indices.contains(currentIndex) {
                didScrollInitial = true
                collectionView.scrollToItem(
                    at: IndexPath(item: currentIndex, section: 0),
                    at: .centeredHorizontally,
                    animated: false
                )
            }
        }
    }

    private func setupUI() {
        collectionView.backgroundColor = .black
        collectionView.isPagingEnabled = true
        collectionView.showsHorizontalScrollIndicator = false
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.register(WeChatPreviewPageCell.self, forCellWithReuseIdentifier: WeChatPreviewPageCell.reuseID)
        collectionView.translatesAutoresizingMaskIntoConstraints = false

        topBar.backgroundColor = UIColor(white: 0.1, alpha: 0.85)
        topBar.translatesAutoresizingMaskIntoConstraints = false

        backButton.setImage(UIImage(systemName: "chevron.left"), for: .normal)
        backButton.tintColor = .white
        backButton.addTarget(self, action: #selector(handleBack), for: .touchUpInside)
        backButton.translatesAutoresizingMaskIntoConstraints = false

        indexLabel.font = .monospacedDigitSystemFont(ofSize: 15, weight: .medium)
        indexLabel.textColor = .white
        indexLabel.translatesAutoresizingMaskIntoConstraints = false

        selectButton.titleLabel?.font = .monospacedDigitSystemFont(ofSize: 13, weight: .bold)
        selectButton.layer.cornerRadius = 13
        selectButton.layer.borderWidth = 1.5
        selectButton.addTarget(self, action: #selector(handleToggleSelect), for: .touchUpInside)
        selectButton.translatesAutoresizingMaskIntoConstraints = false

        topBar.addSubview(backButton)
        topBar.addSubview(indexLabel)
        topBar.addSubview(selectButton)

        bottomBar.backgroundColor = UIColor(white: 0.1, alpha: 0.85)
        bottomBar.translatesAutoresizingMaskIntoConstraints = false

        sendButton.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        sendButton.layer.cornerRadius = 6
        sendButton.contentEdgeInsets = UIEdgeInsets(top: 6, left: 14, bottom: 6, right: 14)
        sendButton.addTarget(self, action: #selector(handleSend), for: .touchUpInside)
        sendButton.translatesAutoresizingMaskIntoConstraints = false
        bottomBar.addSubview(sendButton)

        view.addSubview(collectionView)
        view.addSubview(topBar)
        view.addSubview(bottomBar)

        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            topBar.topAnchor.constraint(equalTo: view.topAnchor),
            topBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            topBar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 48),

            backButton.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 12),
            backButton.bottomAnchor.constraint(equalTo: topBar.bottomAnchor, constant: -8),
            backButton.widthAnchor.constraint(equalToConstant: 36),
            backButton.heightAnchor.constraint(equalToConstant: 36),

            indexLabel.centerXAnchor.constraint(equalTo: topBar.centerXAnchor),
            indexLabel.centerYAnchor.constraint(equalTo: backButton.centerYAnchor),

            selectButton.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -16),
            selectButton.centerYAnchor.constraint(equalTo: backButton.centerYAnchor),
            selectButton.widthAnchor.constraint(equalToConstant: 26),
            selectButton.heightAnchor.constraint(equalToConstant: 26),

            bottomBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bottomBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bottomBar.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            bottomBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -52),

            sendButton.trailingAnchor.constraint(equalTo: bottomBar.trailingAnchor, constant: -16),
            sendButton.topAnchor.constraint(equalTo: bottomBar.topAnchor, constant: 10)
        ])
    }

    private func updateBarState() {
        guard assets.indices.contains(currentIndex) else { return }
        let asset = assets[currentIndex]
        indexLabel.text = "\(currentIndex + 1)/\(assets.count)"

        if let number = selectionNumberProvider(asset) {
            selectButton.setTitle("\(number)", for: .normal)
            selectButton.setTitleColor(.white, for: .normal)
            selectButton.backgroundColor = wechatGreen
            selectButton.layer.borderColor = wechatGreen.cgColor
        } else {
            selectButton.setTitle(nil, for: .normal)
            selectButton.backgroundColor = UIColor.black.withAlphaComponent(0.35)
            selectButton.layer.borderColor = UIColor.white.cgColor
        }

        let total = selectedCountProvider()
        sendButton.isEnabled = total > 0
        sendButton.backgroundColor = total > 0 ? wechatGreen : UIColor(white: 0.25, alpha: 1.0)
        sendButton.setTitleColor(total > 0 ? .white : UIColor(white: 0.55, alpha: 1.0), for: .normal)
        sendButton.setTitle(total > 0 ? "发送(\(total))" : "发送", for: .normal)
    }

    @objc private func handleBack() {
        dismiss(animated: true)
    }

    @objc private func handleToggleSelect() {
        guard assets.indices.contains(currentIndex) else { return }
        _ = onToggleSelect(assets[currentIndex])
        updateBarState()
    }

    @objc private func handleSend() {
        dismiss(animated: false) { [onConfirmSend] in
            onConfirmSend()
        }
    }

    public func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        assets.count
    }

    public func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        guard let cell = collectionView.dequeueReusableCell(
            withReuseIdentifier: WeChatPreviewPageCell.reuseID,
            for: indexPath
        ) as? WeChatPreviewPageCell else {
            return UICollectionViewCell()
        }
        cell.configure(asset: assets[indexPath.item]) { [weak self] in
            guard let self else { return }
            self.barsHidden.toggle()
            UIView.animate(withDuration: 0.2) {
                self.topBar.alpha = self.barsHidden ? 0 : 1
                self.bottomBar.alpha = self.barsHidden ? 0 : 1
            }
        }
        return cell
    }

    public func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        let width = max(1, scrollView.bounds.width)
        let page = Int(round(scrollView.contentOffset.x / width))
        currentIndex = min(max(0, page), max(0, assets.count - 1))
        updateBarState()
    }
}

@MainActor
private final class WeChatPreviewPageCell: UICollectionViewCell, UIScrollViewDelegate {
    static let reuseID = "WeChatPreviewPageCell"

    private let scrollView = UIScrollView()
    private let imageView = UIImageView()
    private let playButton = UIButton(type: .system)
    private var playerLayer: AVPlayerLayer?
    private var player: AVPlayer?
    private var currentAsset: PHAsset?
    private var onSingleTap: (@MainActor () -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        scrollView.delegate = self
        scrollView.minimumZoomScale = 1.0
        scrollView.maximumZoomScale = 3.0
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        imageView.contentMode = .scaleAspectFit
        imageView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(imageView)

        let config = UIImage.SymbolConfiguration(pointSize: 54, weight: .regular)
        playButton.setImage(UIImage(systemName: "play.circle.fill", withConfiguration: config), for: .normal)
        playButton.tintColor = UIColor.white.withAlphaComponent(0.9)
        playButton.isHidden = true
        playButton.addTarget(self, action: #selector(handlePlayVideo), for: .touchUpInside)
        playButton.translatesAutoresizingMaskIntoConstraints = false

        contentView.addSubview(scrollView)
        contentView.addSubview(playButton)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: contentView.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

            imageView.widthAnchor.constraint(equalTo: scrollView.widthAnchor),
            imageView.heightAnchor.constraint(equalTo: scrollView.heightAnchor),
            imageView.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            imageView.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),

            playButton.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            playButton.centerYAnchor.constraint(equalTo: contentView.centerYAnchor)
        ])

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        let singleTap = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap))
        singleTap.require(toFail: doubleTap)
        scrollView.addGestureRecognizer(doubleTap)
        scrollView.addGestureRecognizer(singleTap)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func prepareForReuse() {
        super.prepareForReuse()
        stopVideo()
        scrollView.setZoomScale(1.0, animated: false)
        imageView.image = nil
        currentAsset = nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        playerLayer?.frame = contentView.bounds
    }

    func configure(asset: PHAsset, onSingleTap: @escaping @MainActor () -> Void) {
        self.currentAsset = asset
        self.onSingleTap = onSingleTap
        stopVideo()
        playButton.isHidden = (asset.mediaType != .video)

        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .opportunistic
        let scale = UIScreen.main.scale
        let target = CGSize(width: UIScreen.main.bounds.width * scale, height: UIScreen.main.bounds.height * scale)

        PHImageManager.default().requestImage(
            for: asset,
            targetSize: target,
            contentMode: .aspectFit,
            options: options
        ) { [weak self] image, _ in
            guard let self, self.currentAsset?.localIdentifier == asset.localIdentifier else { return }
            self.imageView.image = image
        }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        imageView
    }

    @objc private func handleSingleTap() {
        onSingleTap?()
    }

    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        if scrollView.zoomScale > 1.05 {
            scrollView.setZoomScale(1.0, animated: true)
        } else {
            let point = gesture.location(in: imageView)
            let rect = CGRect(x: point.x - 60, y: point.y - 60, width: 120, height: 120)
            scrollView.zoom(to: rect, animated: true)
        }
    }

    @objc private func handlePlayVideo() {
        guard let asset = currentAsset, asset.mediaType == .video else { return }
        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = true
        PHImageManager.default().requestPlayerItem(forVideo: asset, options: options) { [weak self] item, _ in
            Task { @MainActor [weak self] in
                guard let self, let item else { return }
                let player = AVPlayer(playerItem: item)
                let layer = AVPlayerLayer(player: player)
                layer.videoGravity = .resizeAspect
                layer.frame = self.contentView.bounds
                self.contentView.layer.insertSublayer(layer, below: self.playButton.layer)
                self.player = player
                self.playerLayer = layer
                self.playButton.isHidden = true
                player.play()
            }
        }
    }

    private func stopVideo() {
        player?.pause()
        player = nil
        playerLayer?.removeFromSuperlayer()
        playerLayer = nil
    }
}
