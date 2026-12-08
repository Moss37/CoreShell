import CoreShell
import UIKit

@MainActor
final class AppStoreViewController: ShellViewController, UICollectionViewDelegate {
    private let downloadService: DownloadService
    private var catalog: [StoreAppItem] = [
        StoreAppItem(
            id: "demo-1",
            name: "CoreShell Demo App",
            bundleIdentifier: "com.enterprise.coreshell.demo",
            version: "2.0.0",
            summary: "基于 CoreShell 纯 UIKit 底座构建的示例安装包",
            downloadURL: URL(string: "https://example.com/packages/CoreShellDemo.ipa")!,
            iconURL: nil
        ),
        StoreAppItem(
            id: "demo-2",
            name: "Enterprise QA Helper",
            bundleIdentifier: "com.enterprise.qa.helper",
            version: "1.4.2",
            summary: "企业内测调试与抓包辅助工具",
            downloadURL: URL(string: "https://example.com/packages/QAHelper.ipa")!,
            iconURL: nil
        )
    ]

    private lazy var listView: ShellListView<Int, StoreAppItem> = {
        let registration = UICollectionView.CellRegistration<UICollectionViewListCell, StoreAppItem> { cell, _, item in
            var content = cell.defaultContentConfiguration()
            content.text = "\(item.name) (v\(item.version))"
            content.secondaryText = "\(item.bundleIdentifier)\n\(item.summary)"
            content.image = UIImage(systemName: "arrow.down.app")
            content.imageProperties.tintColor = ShellColor.brandPrimary.uiColor
            cell.contentConfiguration = content
            cell.accessories = [.disclosureIndicator()]
        }
        return ShellListView<Int, StoreAppItem> { collectionView, indexPath, item in
            collectionView.dequeueConfiguredReusableCell(using: registration, for: indexPath, item: item)
        }
    }()

    init(downloadService: DownloadService) {
        self.downloadService = downloadService
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Unsupported") }

    override func setupUI() {
        title = "AppStore"
        view.addSubview(listView)
        listView.collectionView.delegate = self
    }

    override func setupConstraints() {
        listView.shell.pinEdges(to: view)
    }

    override func bindData() {
        listView.apply(sections: [(0, catalog)], animatingDifferences: false)
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        let item = catalog[indexPath.item]
        downloadService.enqueueDownload(name: item.name, url: item.downloadURL)
        Shell.hud.toast("已加入下载队列：\(item.name)", style: .info)
    }
}
