import CoreShell
import UIKit

// MARK: - Application Container (未签名 / 已签名 分段切换)

@MainActor
final class ApplicationContainerViewController: ShellViewController {
    private lazy var segment: UISegmentedControl = {
        let control = UISegmentedControl(items: ["未签名", "已签名"])
        control.selectedSegmentIndex = 0
        control.addTarget(self, action: #selector(segmentChanged), for: .valueChanged)
        return control
    }()

    private lazy var unsignedVC = ApplicationListViewController(isSigned: false)
    private lazy var signedVC = ApplicationListViewController(isSigned: true)
    private weak var activeChild: ApplicationListViewController?

    override func setupUI() {
        navigationItem.titleView = segment
        switchTo(unsignedVC)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        activeChild?.reloadApps()
    }

    @objc private func segmentChanged() {
        switchTo(segment.selectedSegmentIndex == 0 ? unsignedVC : signedVC)
    }

    private func switchTo(_ target: ApplicationListViewController) {
        if let current = activeChild {
            current.willMove(toParent: nil)
            current.view.removeFromSuperview()
            current.removeFromParent()
        }
        addChild(target)
        view.addSubview(target.view)
        target.view.shell.pinEdges(to: view)
        target.didMove(toParent: self)
        activeChild = target
        target.reloadApps()
    }
}

// MARK: - Application List (基于 CoreShell ShellListView DiffableDataSource)

@MainActor
final class ApplicationListViewController: ShellViewController, UICollectionViewDelegate {
    private let isSigned: Bool
    private var currentApps: [ApplicationFileItem] = []
    private let refreshControl = UIRefreshControl()

    private lazy var listView: ShellListView<Int, ApplicationFileItem> = {
        let registration = UICollectionView.CellRegistration<UICollectionViewListCell, ApplicationFileItem> { cell, _, item in
            var content = cell.defaultContentConfiguration()
            content.text = item.bundleName.isEmpty ? item.fileName : item.bundleName
            content.secondaryText = "\(item.bundleIdentifier) · v\(item.bundleVersion) · \(item.formattedSize)"
            content.image = UIImage(systemName: item.isResigned ? "checkmark.seal.fill" : "shippingbox")
            content.imageProperties.tintColor = item.isResigned ? ShellColor.statusSuccess.uiColor : ShellColor.brandPrimary.uiColor
            cell.contentConfiguration = content
            cell.accessories = [.disclosureIndicator()]
        }

        return ShellListView<Int, ApplicationFileItem> { collectionView, indexPath, item in
            collectionView.dequeueConfiguredReusableCell(using: registration, for: indexPath, item: item)
        }
    }()

    init(isSigned: Bool) {
        self.isSigned = isSigned
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Unsupported") }

    override func setupUI() {
        view.addSubview(listView)
        listView.collectionView.delegate = self
        refreshControl.addTarget(self, action: #selector(handleRefresh), for: .valueChanged)
        listView.collectionView.refreshControl = refreshControl
    }

    override func setupConstraints() {
        listView.shell.pinEdges(to: view)
    }

    @objc private func handleRefresh() {
        reloadApps()
    }

    func reloadApps() {
        launchTask(key: "reload_apps") { [weak self] in
            guard let self, let appService = Shell.container.resolve(ApplicationService.self) else { return }
            await appService.reloadAll()
            let apps = self.isSigned ? await appService.signedApps : await appService.unsignedApps
            self.currentApps = apps
            self.refreshControl.endRefreshing()

            if apps.isEmpty {
                self.showState(.empty(title: self.isSigned ? "暂无已签名应用" : "暂无未签名应用，可在 File 页导入"))
            } else {
                self.showState(.content)
                self.listView.apply(sections: [(0, apps)])
            }
        }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        guard indexPath.item < currentApps.count else { return }
        presentActions(for: currentApps[indexPath.item])
    }

    private func presentActions(for app: ApplicationFileItem) {
        let sheet = UIAlertController(title: app.bundleName, message: app.bundleIdentifier, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: "通过 TrollStore 安装", style: .default) { [weak self] _ in
            self?.installViaTrollStore(app: app, force: false)
        })
        sheet.addAction(UIAlertAction(title: "签名", style: .default) { _ in
            Shell.router.open(CodesignRoute(appID: app.id), style: .push)
        })
        sheet.addAction(UIAlertAction(title: "生成安装描述并安装", style: .default) { [weak self] _ in
            self?.triggerOTAInstall(for: app)
        })
        sheet.addAction(UIAlertAction(title: "分享 IPA", style: .default) { [weak self] _ in
            let activity = UIActivityViewController(activityItems: [URL(fileURLWithPath: app.filePath)], applicationActivities: nil)
            self?.present(activity, animated: true)
        })
        sheet.addAction(UIAlertAction(title: "删除", style: .destructive) { [weak self] _ in
            self?.deleteApp(app)
        })
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(sheet, animated: true)
    }

    private func installViaTrollStore(app: ApplicationFileItem, force: Bool) {
        launchTask(key: "trollstore_install") { [weak self] in
            guard let self, let tsService = Shell.container.resolve(TrollStoreService.self) else { return }
            Shell.hud.showLoading("正在通过 TrollStore 安装...")
            defer { Shell.hud.hideLoading() }

            do {
                let outcome = try await tsService.installPackage(at: app.filePath, method: .custom, force: force)
                switch outcome {
                case .installedDirectly:
                    Shell.hud.toast("TrollStore 安装成功：\(app.bundleName)", style: .success)
                case .installedWithWarning(let warning):
                    Shell.hud.toast(warning.localizedDescription, style: .warning)
                case .handedOffViaURLScheme(let schemeURL):
                    UIApplication.shared.open(schemeURL) { opened in
                        Task { @MainActor in
                            if opened {
                                Shell.hud.toast("已唤起 TrollStore 安装", style: .info)
                            } else {
                                Shell.hud.toast("未能唤起 TrollStore，请确认已开启 URL Scheme", style: .error)
                            }
                        }
                    }
                }
            } catch let error as TrollStoreError where error.canRetryWithForce && !force {
                let alert = UIAlertController(
                    title: "Bundle ID 冲突 (171)",
                    message: error.localizedDescription,
                    preferredStyle: .alert
                )
                alert.addAction(UIAlertAction(title: "取消", style: .cancel))
                alert.addAction(UIAlertAction(title: "强制安装", style: .destructive) { [weak self] _ in
                    self?.installViaTrollStore(app: app, force: true)
                })
                self.present(alert, animated: true)
            } catch {
                Shell.hud.toast("TrollStore 安装失败：\(error.localizedDescription)", style: .error)
            }
        }
    }

    private func triggerOTAInstall(for app: ApplicationFileItem) {
        launchTask(key: "ota_install") { [weak self] in
            guard let self, let service = Shell.container.resolve(CodesignService.self) else { return }
            do {
                let otaQR = try await service.generateOTAInstallQRCode(for: app)
                Shell.hud.toast("已生成 OTA Manifest: \(otaQR.manifestFileName)", style: .success)
                let previewVC = OTAQRCodePreviewViewController(
                    appTitle: app.bundleName,
                    installURLString: otaQR.installURL.absoluteString,
                    qrImage: otaQR.qrImage
                )
                Shell.hud.sheet(previewVC, detents: [.medium(), .large()])
            } catch {
                Shell.hud.toast("生成 OTA 二维码失败：\(error.localizedDescription)", style: .error)
            }
        }
    }

    private func deleteApp(_ app: ApplicationFileItem) {
        launchTask(key: "delete_app") { [weak self] in
            guard let self, let appService = Shell.container.resolve(ApplicationService.self) else { return }
            try? await appService.delete(app)
            self.reloadApps()
        }
    }
}

// MARK: - CodeSign Configuration & Execution Page

@MainActor
final class CodeSignViewController: ShellViewController {
    private let appID: String
    private var appItem: ApplicationFileItem?

    private let scrollView = UIScrollView()
    private let formCard = ShellCard()
    private let nameInput = ShellInput(title: "App 名称", placeholder: "输入重签名后的应用名称")
    private let bundleIDInput = ShellInput(title: "Bundle Identifier", placeholder: "com.company.app")
    private let versionInput = ShellInput(title: "版本号", placeholder: "1.0.0")
    private let outputInput = ShellInput(title: "输出 IPA 文件名", placeholder: "DemoApp_signed")
    private let certLabel = ShellLabel(style: .body, color: .textSecondary)
    private let installSwitchRow = UIStackView()
    private let installSwitch = UISwitch()
    private let signButton = ShellButton("立即签名", variant: .primary)

    init(appID: String) {
        self.appID = appID
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Unsupported") }

    override func setupUI() {
        title = "应用签名"
        view.addSubview(scrollView)
        scrollView.addSubview(formCard)

        let switchLabel = ShellLabel(style: .body, color: .textPrimary)
        switchLabel.text = "签名后生成安装 Manifest"
        installSwitchRow.axis = .horizontal
        installSwitchRow.alignment = .center
        installSwitchRow.addArrangedSubview(switchLabel)
        installSwitchRow.addArrangedSubview(installSwitch)

        formCard.addArrangedSubviews([
            nameInput,
            bundleIDInput,
            versionInput,
            outputInput,
            certLabel,
            installSwitchRow,
            signButton
        ])

        signButton.onTap { [weak self] in
            self?.performSign()
        }
    }

    override func setupConstraints() {
        scrollView.shell.pinEdges(to: view.safeAreaLayoutGuide)
        formCard.shell.pinTopAndHorizontal(to: scrollView.frameLayoutGuide, inset: ShellMetrics.lg)
        NSLayoutConstraint.activate([
            formCard.bottomAnchor.constraint(lessThanOrEqualTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -ShellMetrics.lg)
        ])
    }

    override func bindData() {
        launchTask(key: "load_sign_context") { [weak self] in
            guard let self else { return }
            let appService = Shell.container.resolve(ApplicationService.self)
            let certService = Shell.container.resolve(CertificateService.self)
            guard let app = await appService?.app(byID: self.appID) else {
                self.showState(.empty(title: "未找到待签名应用"))
                return
            }
            self.appItem = app
            self.title = app.bundleName
            self.nameInput.textField.text = app.bundleName
            self.bundleIDInput.textField.text = app.bundleIdentifier
            self.versionInput.textField.text = app.bundleVersion
            self.outputInput.textField.text = "\(app.dirName)_\(app.bundleVersion)_\(Int(Date().timeIntervalSince1970))"

            let selectedCert = await certService?.selectedCertificate
            self.certLabel.text = "当前证书：\((selectedCert?.certificate.commonName).or("未选择（将使用本地占位签名）"))"
        }
    }

    private func performSign() {
        guard let appItem, let service = Shell.container.resolve(CodesignService.self) else { return }
        let options = CodesignOptions(
            bundleName: nameInput.textField.text.nonEmpty(or: appItem.bundleName),
            bundleIdentifier: bundleIDInput.textField.text.nonEmpty(or: appItem.bundleIdentifier),
            bundleVersion: versionInput.textField.text.nonEmpty(or: appItem.bundleVersion),
            outputFileName: outputInput.textField.text.nonEmpty(or: appItem.dirName),
            installAfterSign: installSwitch.isOn
        )

        signButton.isLoading = true
        launchTask(key: "execute_sign") { [weak self] in
            guard let self else { return }
            defer { self.signButton.isLoading = false }
            do {
                let signed = try await service.performSign(app: appItem, options: options)
                if options.installAfterSign {
                    _ = try await service.generateOTAManifest(for: signed)
                }
                Shell.hud.toast("签名成功：\(signed.fileName)", style: .success)
                self.navigationController?.popViewController(animated: true)
            } catch {
                Shell.hud.toast("签名失败：\(error.localizedDescription)", style: .error)
            }
        }
    }
}

// MARK: - OTA Install QR Code Card Preview (Pure UIKit + Auto Layout)

@MainActor
final class OTAQRCodePreviewViewController: ShellViewController {
    private let appTitle: String
    private let installURLString: String
    private let qrImage: UIImage

    private let card = ShellCard()
    private let headingLabel = ShellLabel(style: .title2, color: .textPrimary)
    private let qrImageView = UIImageView()
    private let urlLabel = ShellLabel(style: .caption, color: .textSecondary)
    private let shareButton = ShellButton("分享二维码图片", variant: .primary)

    init(appTitle: String, installURLString: String, qrImage: UIImage) {
        self.appTitle = appTitle
        self.installURLString = installURLString
        self.qrImage = qrImage
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Unsupported") }

    override func setupUI() {
        headingLabel.text = "\(appTitle) · 扫码 OTA 安装"
        headingLabel.textAlignment = .center

        qrImageView.image = qrImage
        qrImageView.contentMode = .scaleAspectFit
        qrImageView.layer.magnificationFilter = .nearest
        qrImageView.translatesAutoresizingMaskIntoConstraints = false

        urlLabel.text = installURLString
        urlLabel.numberOfLines = 0
        urlLabel.textAlignment = .center

        view.addSubview(card)
        card.addArrangedSubviews([headingLabel, qrImageView, urlLabel, shareButton])

        shareButton.onTap { [weak self] in
            guard let self else { return }
            let activity = UIActivityViewController(activityItems: [self.qrImage, self.installURLString], applicationActivities: nil)
            self.present(activity, animated: true)
        }
    }

    override func setupConstraints() {
        card.shell.pinTopAndHorizontal(to: view.safeAreaLayoutGuide, inset: ShellMetrics.lg)
        NSLayoutConstraint.activate([
            qrImageView.heightAnchor.constraint(equalToConstant: 220)
        ])
    }
}
