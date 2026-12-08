import CoreShell
import UIKit
import UniformTypeIdentifiers

@MainActor
final class FileViewController: ShellViewController, UIDocumentPickerDelegate {
    private let importCard = ShellCard()
    private let titleLabel = ShellLabel(style: .title1, color: .textPrimary)
    private let descLabel = ShellLabel(style: .body, color: .textSecondary)
    private let importButton = ShellButton("导入 IPA / P12 / MobileProvision", variant: .primary)
    private let browseButton = ShellButton("浏览沙盒文件目录", variant: .secondary)

    override func setupUI() {
        title = "File"
        titleLabel.text = "文件导入与沙盒管理"
        descLabel.text = "支持从“文件”导入 .ipa 安装包、.p12 证书与 .mobileprovision 描述文件，自动归类至对应工作区。"
        descLabel.numberOfLines = 0

        view.addSubview(importCard)
        importCard.addArrangedSubviews([titleLabel, descLabel, importButton, browseButton])

        importButton.onTap { [weak self] in
            self?.presentDocumentPicker()
        }

        browseButton.onTap {
            let root = (Shell.container.resolve(WorkspacePaths.self)?.rootURL.path).or(NSHomeDirectory())
            Shell.router.open(FileBrowserRoute(directoryPath: root), style: .push)
        }
    }

    override func setupConstraints() {
        importCard.shell.pinTopAndHorizontal(to: view.safeAreaLayoutGuide, inset: ShellMetrics.lg)
    }

    private func presentDocumentPicker() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.data, .item], asCopy: true)
        picker.delegate = self
        picker.allowsMultipleSelection = false
        present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        let fileType = SignFileType.detect(fileName: url.lastPathComponent)

        launchTask(key: "import_file") {
            do {
                switch fileType {
                case .application:
                    if let appService = Shell.container.resolve(ApplicationService.self) {
                        _ = try await appService.importIPA(from: url)
                        Shell.hud.toast("已导入应用：\(url.lastPathComponent)", style: .success)
                    }
                case .certificate, .mobileprovision:
                    if let certService = Shell.container.resolve(CertificateService.self) {
                        try await certService.importFile(from: url)
                        Shell.hud.toast("已导入证书/描述文件：\(url.lastPathComponent)", style: .success)
                    }
                default:
                    if let paths = Shell.container.resolve(WorkspacePaths.self) {
                        let dest = paths.rootURL.appendingPathComponent(url.lastPathComponent)
                        try? FileManager.default.removeItem(at: dest)
                        try FileManager.default.copyItem(at: url, to: dest)
                        Shell.hud.toast("已保存至 Documents：\(url.lastPathComponent)", style: .info)
                    }
                }
            } catch {
                Shell.hud.toast("导入失败：\(error.localizedDescription)", style: .error)
            }
        }
    }
}
