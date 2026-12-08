import CoreShell
import UIKit

@MainActor
final class TrollStoreManageViewController: ShellViewController, UICollectionViewDelegate {
    private enum Section: Int, Hashable, Sendable {
        case status
        case installedApps
    }

    private enum Item: Hashable, Sendable {
        case environment(title: String, detail: String)
        case app(TrollStoreInstalledApp)
    }

    private var installedApps: [TrollStoreInstalledApp] = []

    private lazy var listView: ShellListView<Section, Item> = {
        let registration = UICollectionView.CellRegistration<UICollectionViewListCell, Item> { cell, _, item in
            var content = cell.defaultContentConfiguration()
            switch item {
            case .environment(let title, let detail):
                content.text = title
                content.secondaryText = detail
                content.image = UIImage(systemName: "info.circle")
                cell.accessories = []
            case .app(let app):
                content.text = "\(app.displayName) (v\(app.version))"
                content.secondaryText = "\(app.bundleID)\n\(app.bundlePath)"
                content.image = UIImage(systemName: "app.badge.checkmark")
                content.imageProperties.tintColor = ShellColor.brandPrimary.uiColor
                cell.accessories = [.disclosureIndicator()]
            }
            cell.contentConfiguration = content
        }
        return ShellListView<Section, Item> { collectionView, indexPath, item in
            collectionView.dequeueConfiguredReusableCell(using: registration, for: indexPath, item: item)
        }
    }()

    override func setupUI() {
        title = "TrollStore 管理"
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "刷新注册",
            style: .plain,
            target: self,
            action: #selector(refreshRegistrations)
        )
        view.addSubview(listView)
        listView.collectionView.delegate = self
    }

    override func setupConstraints() {
        listView.shell.pinEdges(to: view)
    }

    override func bindData() {
        reloadAll()
    }

    private func reloadAll() {
        launchTask(key: "reload_trollstore") { [weak self] in
            guard let self, let tsService = Shell.container.resolve(TrollStoreService.self) else { return }
            let helperPath = await tsService.resolveRootHelperPath()
            let urlSchemeReady = TrollStoreService.isTrollStoreURLSchemeAvailable()
            let apps = await tsService.scanInstalledApps()
            self.installedApps = apps

            let envItems: [Item] = [
                .environment(
                    title: "RootHelper 状态",
                    detail: helperPath.or("未检测到（将自动使用 apple-magnifier:// 唤起模式）")
                ),
                .environment(
                    title: "URL Scheme (apple-magnifier://)",
                    detail: urlSchemeReady ? "可用" : "不可用（请在 TrollStore 设置中开启 URL Scheme）"
                ),
                .environment(
                    title: "容器路径与标记规范",
                    detail: "\(TrollStoreConstants.bundleContainersRoot) · 标记 \(TrollStoreConstants.activeMarker)"
                )
            ]

            let appItems = apps.map { Item.app($0) }
            self.listView.apply(sections: [
                (.status, envItems),
                (.installedApps, appItems)
            ])
        }
    }

    @objc private func refreshRegistrations() {
        launchTask(key: "refresh_ts_apps") { [weak self] in
            guard let self, let tsService = Shell.container.resolve(TrollStoreService.self) else { return }
            do {
                try await tsService.refreshAppRegistrations(rebuildAll: false)
                Shell.hud.toast("已执行 trollstorehelper refresh", style: .success)
                self.reloadAll()
            } catch {
                Shell.hud.toast(error.localizedDescription, style: .error)
            }
        }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        guard indexPath.section == Section.installedApps.rawValue,
              indexPath.item < installedApps.count else { return }
        presentAppActions(for: installedApps[indexPath.item])
    }

    private func presentAppActions(for app: TrollStoreInstalledApp) {
        let sheet = UIAlertController(title: app.displayName, message: app.bundleID, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: "卸载（installd 默认方式）", style: .destructive) { [weak self] _ in
            self?.uninstall(app: app, byPath: false, method: .installd)
        })
        sheet.addAction(UIAlertAction(title: "按路径卸载（custom 方式）", style: .destructive) { [weak self] _ in
            self?.uninstall(app: app, byPath: true, method: .custom)
        })
        sheet.addAction(UIAlertAction(title: "切换为 System 注册", style: .default) { [weak self] _ in
            self?.changeRegistration(app: app, state: .system)
        })
        sheet.addAction(UIAlertAction(title: "切换为 User 注册", style: .default) { [weak self] _ in
            self?.changeRegistration(app: app, state: .user)
        })
        sheet.addAction(UIAlertAction(title: "开启 JIT (apple-magnifier://)", style: .default) { _ in
            if let jitURL = TrollStoreURLBuilder.enableJITURL(forBundleID: app.bundleID) {
                UIApplication.shared.open(jitURL)
            }
        })
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(sheet, animated: true)
    }

    private func uninstall(app: TrollStoreInstalledApp, byPath: Bool, method: TrollStoreUninstallMethod) {
        launchTask(key: "uninstall_ts_app") { [weak self] in
            guard let self, let tsService = Shell.container.resolve(TrollStoreService.self) else { return }
            do {
                if byPath {
                    try await tsService.uninstallApp(bundlePath: app.bundlePath, method: method)
                } else {
                    try await tsService.uninstallApp(bundleID: app.bundleID, method: method)
                }
                Shell.hud.toast("已卸载：\(app.displayName)", style: .success)
                self.reloadAll()
            } catch {
                Shell.hud.toast("卸载失败：\(error.localizedDescription)", style: .error)
            }
        }
    }

    private func changeRegistration(app: TrollStoreInstalledApp, state: TrollStoreRegistrationState) {
        launchTask(key: "modify_reg") {
            guard let tsService = Shell.container.resolve(TrollStoreService.self) else { return }
            do {
                try await tsService.modifyRegistration(appBundlePath: app.bundlePath, to: state)
                Shell.hud.toast("已切换注册状态为 \(state.rawValue)", style: .success)
            } catch {
                Shell.hud.toast(error.localizedDescription, style: .error)
            }
        }
    }
}
