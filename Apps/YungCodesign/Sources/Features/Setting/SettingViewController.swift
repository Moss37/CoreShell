import CoreShell
import UIKit
import WebKit

// MARK: - Setting Home

@MainActor
final class SettingViewController: ShellViewController, UICollectionViewDelegate {
    private enum Row: Hashable, Sendable {
        case deviceUDID(String)
        case trollStoreManager
        case certificateManager
        case fileBrowser
        case debugPanel
        case appVersion(String)
    }

    @ShellDefault(key: CodesignConstants.Storage.udidDefaultKey, defaultValue: CodesignConstants.Defaults.udidPlaceholder)
    private var deviceUDID: String

    private var rows: [Row] = []

    private lazy var listView: ShellListView<Int, Row> = {
        let registration = UICollectionView.CellRegistration<UICollectionViewListCell, Row> { cell, _, row in
            var content = cell.defaultContentConfiguration()
            switch row {
            case .deviceUDID(let udid):
                content.text = "Device UDID"
                content.secondaryText = udid
                content.image = UIImage(systemName: "iphone")
                cell.accessories = [.disclosureIndicator()]
            case .trollStoreManager:
                content.text = "TrollStore 应用管理"
                content.secondaryText = "按 _TrollStore 规范安装、卸载、刷新注册与开启 JIT"
                content.image = UIImage(systemName: "flame.fill")
                content.imageProperties.tintColor = ShellColor.brandPrimary.uiColor
                cell.accessories = [.disclosureIndicator()]
            case .certificateManager:
                content.text = "Certificate Manager"
                content.secondaryText = "管理 .p12 证书与 .mobileprovision 描述文件"
                content.image = UIImage(systemName: "checkmark.shield")
                cell.accessories = [.disclosureIndicator()]
            case .fileBrowser:
                content.text = "File Browse"
                content.secondaryText = "浏览应用沙盒与签名工作区文件"
                content.image = UIImage(systemName: "folder")
                cell.accessories = [.disclosureIndicator()]
            case .debugPanel:
                content.text = "CoreShell Debug Panel"
                content.secondaryText = "查看实时网络日志（仅非生产环境启用）"
                content.image = UIImage(systemName: "ladybug")
                cell.accessories = [.disclosureIndicator()]
            case .appVersion(let version):
                content.text = version
                content.textProperties.alignment = .center
                content.textProperties.color = ShellColor.textSecondary.uiColor
                cell.accessories = []
            }
            cell.contentConfiguration = content
        }
        return ShellListView<Int, Row> { collectionView, indexPath, item in
            collectionView.dequeueConfiguredReusableCell(using: registration, for: indexPath, item: item)
        }
    }()

    override func setupUI() {
        title = "Setting"
        view.addSubview(listView)
        listView.collectionView.delegate = self
    }

    override func setupConstraints() {
        listView.shell.pinEdges(to: view)
    }

    override func bindData() {
        reloadRows()
    }

    private func reloadRows() {
        let version = Bundle.main.shell.shortVersion(default: CodesignConstants.Defaults.appVersion)
        let build = Bundle.main.shell.buildVersion(default: CodesignConstants.Defaults.buildVersion)
        rows = [
            .deviceUDID(deviceUDID),
            .trollStoreManager,
            .certificateManager,
            .fileBrowser,
            .debugPanel,
            .appVersion("YungCodesign for CoreShell v\(version) (\(build))")
        ]
        listView.apply(sections: [(0, rows)], animatingDifferences: false)
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        switch rows[indexPath.item] {
        case .deviceUDID:
            promptSetUDID()
        case .trollStoreManager:
            Shell.router.open(TrollStoreManageRoute(), style: .push)
        case .certificateManager:
            Shell.router.open(CertificateManageRoute(), style: .push)
        case .fileBrowser:
            let root = (Shell.container.resolve(WorkspacePaths.self)?.rootURL.path).or(NSHomeDirectory())
            Shell.router.open(FileBrowserRoute(directoryPath: root), style: .push)
        case .debugPanel:
            ShellDebugPanel.shared.present(from: self)
        case .appVersion:
            break
        }
    }

    private func promptSetUDID() {
        let alert = UIAlertController(title: "配置 Device UDID", message: "可手动填入或通过 mobileconfig 回调写入", preferredStyle: .alert)
        alert.addTextField { [weak self] field in
            field.placeholder = "00008110-..."
            field.text = self?.deviceUDID
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "保存", style: .default) { [weak self] _ in
            if let text = alert.textFields?.first?.text, !text.isEmpty {
                self?.deviceUDID = text
                self?.reloadRows()
                Shell.hud.toast("UDID 已保存", style: .success)
            }
        })
        present(alert, animated: true)
    }
}

// MARK: - Certificate Management

@MainActor
final class CertificateManageViewController: ShellViewController, UICollectionViewDelegate {
    private struct CertRow: Hashable, Sendable {
        let item: CertificateFileItem
        let isSelected: Bool
    }

    private var certificates: [CertificateFileItem] = []
    private var selectedID: String?

    private lazy var listView: ShellListView<Int, CertRow> = {
        let registration = UICollectionView.CellRegistration<UICollectionViewListCell, CertRow> { cell, _, row in
            var content = cell.defaultContentConfiguration()
            content.text = row.item.certificate.commonName
            content.secondaryText = "\(row.item.fileName) · \(ByteCountFormatter.string(fromByteCount: row.item.fileSize, countStyle: .file))"
            content.image = UIImage(systemName: "key.fill")
            content.imageProperties.tintColor = ShellColor.brandPrimary.uiColor
            cell.contentConfiguration = content
            cell.accessories = row.isSelected ? [.checkmark()] : []
        }
        return ShellListView<Int, CertRow> { collectionView, indexPath, row in
            collectionView.dequeueConfiguredReusableCell(using: registration, for: indexPath, item: row)
        }
    }()

    override func setupUI() {
        title = "Certificate Manage"
        view.addSubview(listView)
        listView.collectionView.delegate = self
    }

    override func setupConstraints() {
        listView.shell.pinEdges(to: view)
    }

    override func bindData() {
        launchTask(key: "load_certs") { [weak self] in
            guard let self, let certService = Shell.container.resolve(CertificateService.self) else { return }
            await certService.reloadAll()
            self.certificates = await certService.certificateFiles
            self.selectedID = await certService.selectedCertificate?.id

            if self.certificates.isEmpty {
                self.showState(.empty(title: "暂无证书，请在 File 页导入 .p12 证书"))
            } else {
                self.showState(.content)
                self.applySnapshot(animated: true)
            }
        }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        let item = certificates[indexPath.item]
        launchTask(key: "select_cert") { [weak self] in
            guard let self, let certService = Shell.container.resolve(CertificateService.self) else { return }
            await certService.selectCertificate(item)
            self.selectedID = item.id
            self.applySnapshot(animated: false)
            Shell.hud.toast("已切换默认证书：\(item.certificate.commonName)", style: .success)
        }
    }

    private func applySnapshot(animated: Bool) {
        let rows = certificates.map { CertRow(item: $0, isSelected: $0.id == selectedID) }
        listView.apply(sections: [(0, rows)], animatingDifferences: animated)
    }
}

// MARK: - Sandbox File Browser & Preview

@MainActor
final class FileBrowserViewController: ShellViewController, UICollectionViewDelegate {
    private let directoryPath: String
    private var entries: [FileBrowserEntry] = []

    private lazy var listView: ShellListView<Int, FileBrowserEntry> = {
        let registration = UICollectionView.CellRegistration<UICollectionViewListCell, FileBrowserEntry> { cell, _, item in
            var content = cell.defaultContentConfiguration()
            content.text = item.name
            content.secondaryText = item.isDirectory
                ? "文件夹"
                : ByteCountFormatter.string(fromByteCount: item.fileSize, countStyle: .file)
            content.image = UIImage(systemName: item.isDirectory ? "folder.fill" : "doc")
            content.imageProperties.tintColor = item.isDirectory ? ShellColor.brandPrimary.uiColor : ShellColor.textSecondary.uiColor
            cell.contentConfiguration = content
            cell.accessories = [.disclosureIndicator()]
        }
        return ShellListView<Int, FileBrowserEntry> { collectionView, indexPath, item in
            collectionView.dequeueConfiguredReusableCell(using: registration, for: indexPath, item: item)
        }
    }()

    init(directoryPath: String) {
        self.directoryPath = directoryPath
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Unsupported") }

    override func setupUI() {
        title = URL(fileURLWithPath: directoryPath).lastPathComponent
        view.addSubview(listView)
        listView.collectionView.delegate = self
    }

    override func setupConstraints() {
        listView.shell.pinEdges(to: view)
    }

    override func bindData() {
        let dirURL = URL(fileURLWithPath: directoryPath, isDirectory: true)
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey]
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: dirURL,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        )).orEmpty

        entries = urls
            .map { url -> FileBrowserEntry in
                let values = try? url.resourceValues(forKeys: Set(keys))
                let isDir = (values?.isDirectory).orFalse
                let size = Int64((values?.fileSize).orZero)
                return FileBrowserEntry(
                    name: url.lastPathComponent,
                    fullPath: url.path,
                    isDirectory: isDir,
                    fileSize: size,
                    fileType: SignFileType.detect(fileName: url.lastPathComponent)
                )
            }
            .sorted { lhs, rhs in
                if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }

        if entries.isEmpty {
            showState(.empty(title: "空目录"))
        } else {
            showState(.content)
            listView.apply(sections: [(0, entries)], animatingDifferences: false)
        }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        let entry = entries[indexPath.item]
        if entry.isDirectory {
            Shell.router.open(FileBrowserRoute(directoryPath: entry.fullPath), style: .push)
        } else {
            Shell.router.open(FilePreviewRoute(filePath: entry.fullPath), style: .push)
        }
    }
}

@MainActor
final class FilePreviewViewController: ShellViewController {
    private let filePath: String
    private let webView = WKWebView()

    init(filePath: String) {
        self.filePath = filePath
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Unsupported") }

    override func setupUI() {
        let url = URL(fileURLWithPath: filePath)
        title = url.lastPathComponent
        view.addSubview(webView)
        webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    }

    override func setupConstraints() {
        webView.shell.pinEdges(to: view.safeAreaLayoutGuide)
    }
}
