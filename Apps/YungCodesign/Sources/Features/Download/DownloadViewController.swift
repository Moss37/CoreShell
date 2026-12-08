import CoreShell
import UIKit
import UniformTypeIdentifiers

@MainActor
final class DownloadViewController: ShellViewController, UICollectionViewDelegate, UIDocumentPickerDelegate {
    private static let observationTaskKey = "yungcodesign.download.observe"
    private static let cellReuseIdentifier = "YungCodesign.DownloadTaskCell"

    private let downloadService: DownloadService
    private(set) var renderedItems: [DownloadTaskItem] = []
    private var listView: ShellListView<Int, DownloadTaskItem>!

    init(downloadService: DownloadService) {
        self.downloadService = downloadService
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Unsupported") }

    override func setupUI() {
        title = "Download"
        let addLinkButton = UIBarButtonItem(
            barButtonSystemItem: .add,
            target: self,
            action: #selector(promptAddDownload)
        )
        let qrImportButton = UIBarButtonItem(
            image: UIImage(systemName: "qrcode.viewfinder"),
            style: .plain,
            target: self,
            action: #selector(promptImportQRCodeImage)
        )
        navigationItem.rightBarButtonItems = [addLinkButton, qrImportButton]
        let list = ShellListView<Int, DownloadTaskItem> { [weak self] collectionView, indexPath, item in
            let cell = collectionView.dequeueReusableCell(
                withReuseIdentifier: Self.cellReuseIdentifier,
                for: indexPath
            ) as? UICollectionViewListCell ?? UICollectionViewListCell()
            self?.configureCell(cell, with: item)
            return cell
        }
        list.collectionView.register(UICollectionViewListCell.self, forCellWithReuseIdentifier: Self.cellReuseIdentifier)
        list.collectionView.delegate = self
        self.listView = list
        view.addSubview(list)
    }

    private func configureCell(_ cell: UICollectionViewListCell, with item: DownloadTaskItem) {
        var content = cell.defaultContentConfiguration()
        content.text = item.name

        switch item.status {
        case .queued:
            content.secondaryText = "等待下载 · \(item.sourceURL.absoluteString)"
            content.image = UIImage(systemName: "clock.arrow.circlepath")
            content.imageProperties.tintColor = ShellColor.textSecondary.uiColor

        case let .downloading(progress, bytesTransferred, totalBytes):
            let percentText = "\(Int((progress * 100).rounded()))%"
            let sizeDetail: String
            if totalBytes > 0 {
                let currentStr = ByteCountFormatter.string(fromByteCount: bytesTransferred, countStyle: .file)
                let totalStr = ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
                sizeDetail = "\(percentText) (\(currentStr) / \(totalStr))"
            } else if bytesTransferred > 0 {
                let currentStr = ByteCountFormatter.string(fromByteCount: bytesTransferred, countStyle: .file)
                sizeDetail = "已下载 \(currentStr)"
            } else {
                sizeDetail = percentText
            }
            content.secondaryText = "下载中 \(sizeDetail) · \(item.sourceURL.host ?? item.sourceURL.absoluteString)"
            content.image = UIImage(systemName: "arrow.down.circle")
            content.imageProperties.tintColor = ShellColor.brandPrimary.uiColor

        case .downloaded:
            content.secondaryText = "文件已下载，准备导入工作区..."
            content.image = UIImage(systemName: "arrow.down.doc.fill")
            content.imageProperties.tintColor = ShellColor.brandPrimary.uiColor

        case .importing:
            content.secondaryText = "文件已下载，正在校验并导入工作区..."
            content.image = UIImage(systemName: "tray.and.arrow.down.fill")
            content.imageProperties.tintColor = ShellColor.brandPrimary.uiColor

        case let .importFailed(_, message):
            content.secondaryText = "文件已下载，导入失败：\(message)（点击仅重试导入）"
            content.image = UIImage(systemName: "exclamationmark.arrow.circlepath")
            content.imageProperties.tintColor = ShellColor.statusWarning.uiColor

        case .completed:
            content.secondaryText = "下载完成，已导入未签名应用列表"
            content.image = UIImage(systemName: "checkmark.circle.fill")
            content.imageProperties.tintColor = ShellColor.statusSuccess.uiColor

        case let .failed(message):
            content.secondaryText = "下载失败：\(message)（点击重试下载）"
            content.image = UIImage(systemName: "exclamationmark.triangle.fill")
            content.imageProperties.tintColor = ShellColor.statusError.uiColor

        case .cancelled:
            content.secondaryText = "已取消（点击可重新下载）"
            content.image = UIImage(systemName: "xmark.circle")
            content.imageProperties.tintColor = ShellColor.textSecondary.uiColor
        }

        cell.contentConfiguration = content
        cell.accessories = makeAccessories(for: item)
    }

    override func setupConstraints() {
        listView.shell.pinEdges(to: view)
    }

    override func bindData() {
        render(items: downloadService.tasks)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        startObservingTransfers()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        stopObservingTransfers()
    }

    /// 启动页面级状态流订阅；重复进入页面自动重绑并立即同步服务最新任务进度
    func startObservingTransfers() {
        launchTask(key: Self.observationTaskKey) { [weak self] in
            guard let self else { return }
            await self.downloadService.refreshFromTransferService()
            let stream = self.downloadService.taskUpdates()
            for await items in stream {
                guard !Task.isCancelled else { break }
                self.render(items: items)
            }
        }
    }

    /// 页面不可见或退出时仅取消 UI 订阅，底层传输继续由服务托管执行
    func stopObservingTransfers() {
        cancelTask(key: Self.observationTaskKey)
    }

    private func render(items: [DownloadTaskItem]) {
        renderedItems = items
        if items.isEmpty {
            showState(.empty(title: "暂无下载任务，点击右上角 + 添加 IPA 链接"))
        } else {
            showState(.content)
            listView.apply(sections: [(0, items)], animatingDifferences: false)
        }
    }

    private func makeAccessories(for item: DownloadTaskItem) -> [UICellAccessory] {
        switch item.status {
        case .queued, .downloading:
            let cancelButton = UIButton(type: .system)
            cancelButton.setTitle("取消", for: .normal)
            cancelButton.setTitleColor(ShellColor.statusError.uiColor, for: .normal)
            cancelButton.titleLabel?.font = ShellFont.caption.font()
            cancelButton.addAction(UIAction { [weak self] _ in
                Task { @MainActor [weak self] in
                    await self?.downloadService.cancelDownload(id: item.id)
                }
            }, for: .touchUpInside)
            cancelButton.sizeToFit()
            return [.customView(configuration: .init(customView: cancelButton, placement: .trailing(displayed: .always)))]

        case .importFailed:
            let retryImportButton = UIButton(type: .system)
            retryImportButton.setTitle("重试导入", for: .normal)
            retryImportButton.setTitleColor(ShellColor.brandPrimary.uiColor, for: .normal)
            retryImportButton.titleLabel?.font = ShellFont.caption.font()
            retryImportButton.addAction(UIAction { [weak self] _ in
                Task { @MainActor [weak self] in
                    await self?.downloadService.retryImport(id: item.id)
                }
            }, for: .touchUpInside)
            retryImportButton.sizeToFit()
            return [.customView(configuration: .init(customView: retryImportButton, placement: .trailing(displayed: .always)))]

        case .failed, .cancelled:
            let retryButton = UIButton(type: .system)
            retryButton.setTitle("重试", for: .normal)
            retryButton.setTitleColor(ShellColor.brandPrimary.uiColor, for: .normal)
            retryButton.titleLabel?.font = ShellFont.caption.font()
            retryButton.addAction(UIAction { [weak self] _ in
                Task { @MainActor [weak self] in
                    await self?.downloadService.retryDownload(id: item.id)
                }
            }, for: .touchUpInside)
            retryButton.sizeToFit()
            return [.customView(configuration: .init(customView: retryButton, placement: .trailing(displayed: .always)))]

        case .downloaded, .importing, .completed:
            return []
        }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        guard indexPath.item < renderedItems.count else { return }
        let item = renderedItems[indexPath.item]

        if item.status.canRetry {
            Task { @MainActor [weak self] in
                await self?.downloadService.retryDownload(id: item.id)
            }
        } else if item.status == .queued || ({
            if case .downloading = item.status { return true }
            return false
        }()) {
            let sheet = UIAlertController(title: item.name, message: item.sourceURL.absoluteString, preferredStyle: .actionSheet)
            sheet.addAction(UIAlertAction(title: "取消下载", style: .destructive) { [weak self] _ in
                Task { @MainActor [weak self] in
                    await self?.downloadService.cancelDownload(id: item.id)
                }
            })
            sheet.addAction(UIAlertAction(title: "继续下载", style: .cancel))
            if let popover = sheet.popoverPresentationController {
                popover.sourceView = collectionView
                if let cell = collectionView.cellForItem(at: indexPath) {
                    popover.sourceRect = cell.bounds
                }
            }
            present(sheet, animated: true)
        }
    }

    @objc private func promptAddDownload() {
        let alert = UIAlertController(title: "新建 IPA 下载", message: "输入直链地址（.ipa / .tipa）", preferredStyle: .alert)
        alert.addTextField { $0.placeholder = "https://example.com/app.ipa" }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "下载", style: .default) { [weak self] _ in
            guard let text = alert.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let url = URL(string: text),
                  url.scheme?.lowercased().hasPrefix("http") == true else {
                Shell.hud.toast("请输入有效的 HTTP/HTTPS 链接", style: .warning)
                return
            }
            let name = url.deletingPathExtension().lastPathComponent
            self?.downloadService.enqueueDownload(
                name: name.nonEmpty ?? CodesignConstants.Defaults.remoteDownloadFallbackName,
                url: url
            )
        })
        present(alert, animated: true)
    }

    @objc private func promptImportQRCodeImage() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.image], asCopy: true)
        picker.delegate = self
        present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let firstURL = urls.first else { return }
        launchTask(key: "yungcodesign.download.qr_scan") { [weak self] in
            guard let self else { return }
            do {
                let data = try Data(contentsOf: firstURL)
                let ids = try await self.downloadService.enqueueDownloadsFromQRCodeImage(data)
                if ids.isEmpty {
                    Shell.hud.toast("未在图片中识别到有效的 HTTP/HTTPS 下载链接", style: .warning)
                } else {
                    Shell.hud.toast("已识别二维码并入队 \(ids.count) 个下载任务", style: .success)
                }
            } catch {
                Shell.hud.toast("二维码图片解析失败：\(error.localizedDescription)", style: .error)
            }
        }
    }
}
