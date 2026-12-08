import CoreShell
import UIKit

/// Tab 4：存储诊断、图像处理/二维码、隐私合规服务总线、权限与简繁转换实验室
@MainActor
public final class ShowcaseInfraViewController: UIViewController {
    private let scroll = ShellScrollStack(spacing: ShellMetrics.md)
    private let storageResultLabel = ShellLabel(style: .caption, color: .textSecondary)
    private let qrImageView = UIImageView()
    private let qrResultLabel = ShellLabel(style: .caption, color: .textSecondary)
    private let serviceStatusLabel = ShellLabel(style: .caption, color: .textSecondary)

    private let demoCache = ShellDiskCache(directoryName: "ShowcaseDemoCache", maxBytes: 1024 * 1024)

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "架构与存储实验室"
        view.backgroundColor = ShellColor.bgCanvas.uiColor

        view.addSubview(scroll)
        scroll.shell.pinEdges(to: view.safeAreaLayoutGuide)

        setupStorageCard()
        setupImageAndQRCard()
        setupServicesAndUtilityCard()
    }

    private func setupStorageCard() {
        let card = ShellCard(spacing: ShellMetrics.sm)
        let title = ShellLabel(style: .title2, color: .textPrimary)
        title.text = "可验证存储与健康诊断"
        storageResultLabel.numberOfLines = 0
        storageResultLabel.text = "点击执行 ShellDiskCache.setStrict / readStrict 与 diagnostics() 健康快照。"

        let runBtn = ShellButton("执行严格写入与健康诊断", variant: .primary)
        runBtn.onTap { [weak self] in
            self?.runStorageDemo()
        }
        card.contentStack.add([title, storageResultLabel, runBtn])
        scroll.add(card)
    }

    private func setupImageAndQRCard() {
        let card = ShellCard(spacing: ShellMetrics.sm)
        let title = ShellLabel(style: .title2, color: .textPrimary)
        title.text = "图像处理与二维码引擎"

        qrImageView.contentMode = .scaleAspectFit
        qrImageView.backgroundColor = ShellColor.bgCanvas.uiColor
        qrImageView.layer.cornerRadius = ShellMetrics.radiusSm
        qrImageView.clipsToBounds = true
        qrImageView.translatesAutoresizingMaskIntoConstraints = false
        qrImageView.heightAnchor.constraint(equalToConstant: 140).isActive = true

        qrResultLabel.numberOfLines = 0
        qrResultLabel.text = "点击生成 CoreShell 二维码并立即执行离线识别校验。"

        let qrBtn = ShellButton("生成并识别二维码", variant: .primary)
        qrBtn.onTap { [weak self] in
            self?.runQRDemo()
        }
        card.contentStack.add([title, qrImageView, qrResultLabel, qrBtn])
        scroll.add(card)
    }

    private func setupServicesAndUtilityCard() {
        let card = ShellCard(spacing: ShellMetrics.sm)
        let title = ShellLabel(style: .title2, color: .textPrimary)
        title.text = "隐私合规总线与基础工具"
        serviceStatusLabel.numberOfLines = 0
        refreshServiceStatus()

        let agreeBtn = ShellButton("同意《隐私政策》并激活 ShellServices", variant: .primary)
        agreeBtn.onTap { [weak self] in
            ShellServices.shared.activateAfterPrivacyAgreed()
            self?.refreshServiceStatus()
            Shell.hud.toast("三方服务总线已合规激活", style: .success)
        }

        let convertBtn = ShellButton("简繁互转与麦克风权限查询", variant: .secondary)
        convertBtn.onTap { [weak self] in
            Task { @MainActor [weak self] in
                let traditional = ShellChineseConverter.convert("核心框架全功能演示", to: .traditional)
                let micStatus = await ShellPermission.status(for: .microphone)
                self?.serviceStatusLabel.text = "繁体：\(traditional)\n麦克风权限状态：\(micStatus)"
            }
        }

        card.contentStack.add([title, serviceStatusLabel, agreeBtn, convertBtn])
        scroll.add(card)
    }

    public func runStorageDemo() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let payload = Data("CoreShell Verified Payload".utf8)
                try await demoCache.setStrict(payload, forKey: "showcase_key", ttl: 300)
                let readBack = try await demoCache.readStrict(forKey: "showcase_key")
                let diag = await demoCache.diagnostics()
                let text = readBack.flatMap { String(data: $0, encoding: .utf8) } ?? "nil"
                storageResultLabel.text = "读回：\(text)\n索引状态：\(diag.indexStatus)\n读失败：\(diag.readFailureCount) · 写失败：\(diag.writeFailureCount)"
            } catch {
                storageResultLabel.text = "存储错误：\(error)"
            }
        }
    }

    public func runQRDemo() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let image = try await ShellBarcodeProcessor.generateQRCode(
                    payload: "https://coreshell.dev/showcase",
                    sizePixels: 240
                )
                qrImageView.image = image
                let decoded = try await ShellBarcodeProcessor.detectQRCodes(in: image)
                qrResultLabel.text = "离线识别结果：\(decoded.joined(separator: ", "))"
            } catch {
                qrResultLabel.text = "二维码处理失败：\(error.localizedDescription)"
            }
        }
    }

    private func refreshServiceStatus() {
        let agreed = ShellServices.shared.isPrivacyAgreed
        serviceStatusLabel.text = "ShellServices 隐私授权状态：\(agreed ? "已同意并激活" : "未同意（拦截三方初始化）")"
    }
}
