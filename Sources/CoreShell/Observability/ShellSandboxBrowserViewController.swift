#if DEBUG
import Foundation
import UIKit

/// 沙盒文件条目模型
public struct ShellSandboxFileItem: Equatable, Sendable {
    public let name: String
    public let url: URL
    public let isDirectory: Bool
    public let byteSize: Int64
    public let modifiedAt: Date?

    public init(name: String, url: URL, isDirectory: Bool, byteSize: Int64, modifiedAt: Date?) {
        self.name = name
        self.url = url
        self.isDirectory = isDirectory
        self.byteSize = byteSize
        self.modifiedAt = modifiedAt
    }

    public var formattedSize: String {
        Self.formatBytes(byteSize)
    }

    public static func formatBytes(_ bytes: Int64) -> String {
        if bytes < 1024 {
            return "\(bytes) B"
        }
        let kb = Double(bytes) / 1024.0
        if kb < 1024.0 {
            return String(format: "%.1f KB", kb)
        }
        let mb = kb / 1024.0
        if mb < 1024.0 {
            return String(format: "%.2f MB", mb)
        }
        return String(format: "%.2f GB", mb / 1024.0)
    }

    public static func listItems(in directoryURL: URL) -> [ShellSandboxFileItem] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        guard let urls = try? fm.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        return urls.map { fileURL in
            let values = try? fileURL.resourceValues(forKeys: Set(keys))
            let isDir = (values?.isDirectory).orFalse
            let size = Int64((values?.fileSize).orZero)
            return ShellSandboxFileItem(
                name: fileURL.lastPathComponent,
                url: fileURL,
                isDirectory: isDir,
                byteSize: size,
                modifiedAt: values?.contentModificationDate
            )
        }
        .sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory {
                return lhs.isDirectory
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }
}

/// DEBUG 专用 App 沙盒文件浏览器（支持递归目录浏览、文本/JSON/Plist/图片预览、分享导出与左滑删除）
@MainActor
public final class ShellSandboxBrowserViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    public let directoryURL: URL
    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    public private(set) var items: [ShellSandboxFileItem] = []

    public init(directoryURL: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)) {
        self.directoryURL = directoryURL
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ShellColor.bgCanvas.uiColor
        title = directoryURL.lastPathComponent.isEmpty ? "沙盒根目录" : directoryURL.lastPathComponent

        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "刷新",
            style: .plain,
            target: self,
            action: #selector(reloadDirectory)
        )

        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "SandboxCell")
        view.addSubview(tableView)
        tableView.shell.pinEdges(to: view)

        reloadDirectory()
    }

    @objc public func reloadDirectory() {
        items = ShellSandboxFileItem.listItems(in: directoryURL)
        tableView.reloadData()
    }

    // MARK: - UITableViewDataSource

    public func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        items.count
    }

    public func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "SandboxCell", for: indexPath)
        let item = items[indexPath.row]

        var config = cell.defaultContentConfiguration()
        config.text = item.isDirectory ? "📁 \(item.name)" : "📄 \(item.name)"
        if item.isDirectory {
            config.secondaryText = "目录"
            cell.accessoryType = .disclosureIndicator
        } else {
            config.secondaryText = item.formattedSize
            cell.accessoryType = .detailButton
        }
        cell.contentConfiguration = config
        return cell
    }

    // MARK: - UITableViewDelegate

    public func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let item = items[indexPath.row]
        if item.isDirectory {
            let next = ShellSandboxBrowserViewController(directoryURL: item.url)
            navigationController?.pushViewController(next, animated: true)
        } else {
            let preview = ShellSandboxFilePreviewViewController(fileURL: item.url)
            navigationController?.pushViewController(preview, animated: true)
        }
    }

    public func tableView(
        _ tableView: UITableView,
        commit editingStyle: UITableViewCell.EditingStyle,
        forRowAt indexPath: IndexPath
    ) {
        guard editingStyle == .delete else { return }
        let item = items[indexPath.row]
        do {
            try FileManager.default.removeItem(at: item.url)
            items.remove(at: indexPath.row)
            tableView.deleteRows(at: [indexPath], with: .automatic)
            Shell.hud.toast("已删除 \(item.name)", style: .success)
        } catch {
            Shell.hud.toast("删除失败：\(error.localizedDescription)", style: .error)
        }
    }
}

/// 沙盒文件内置预览页（支持 JSON 美化、Plist、纯文本、图片预览与系统分享导出）
@MainActor
public final class ShellSandboxFilePreviewViewController: UIViewController {
    private let fileURL: URL
    private let textView = UITextView()
    private let imageView = UIImageView()

    public init(fileURL: URL) {
        self.fileURL = fileURL
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ShellColor.bgCanvas.uiColor
        title = fileURL.lastPathComponent

        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "导出",
            style: .plain,
            target: self,
            action: #selector(didTapShare)
        )

        loadPreview()
    }

    private func loadPreview() {
        guard let data = try? Data(contentsOf: fileURL) else {
            showText("无法读取文件内容")
            return
        }

        let ext = fileURL.pathExtension.lowercased()
        if ["png", "jpg", "jpeg", "webp", "heic"].contains(ext), let image = UIImage(data: data) {
            imageView.image = image
            imageView.contentMode = .scaleAspectFit
            view.addSubview(imageView)
            imageView.shell.pinEdges(to: view.safeAreaLayoutGuide, inset: ShellMetrics.md)
            return
        }

        if ext == "json",
           let jsonObj = try? JSONSerialization.jsonObject(with: data),
           let prettyData = try? JSONSerialization.data(withJSONObject: jsonObj, options: [.prettyPrinted, .sortedKeys]),
           let prettyText = String(data: prettyData, encoding: .utf8) {
            showText(prettyText)
            return
        }

        if ext == "plist",
           let plistObj = try? PropertyListSerialization.propertyList(from: data, format: nil) {
            showText(String(describing: plistObj))
            return
        }

        if let text = String(data: data, encoding: .utf8) {
            showText(text)
            return
        }

        let hexPreview = data.prefix(512).map { String(format: "%02X", $0) }.joined(separator: " ")
        showText("二进制文件（共 \(ShellSandboxFileItem.formatBytes(Int64(data.count)))）\n\n前 512 字节十六进制：\n\(hexPreview)")
    }

    private func showText(_ text: String) {
        textView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.textColor = ShellColor.textPrimary.uiColor
        textView.backgroundColor = ShellColor.bgSurface.uiColor
        textView.isEditable = false
        textView.text = text
        view.addSubview(textView)
        textView.shell.pinEdges(to: view.safeAreaLayoutGuide, inset: ShellMetrics.sm)
    }

    @objc private func didTapShare() {
        let activity = UIActivityViewController(activityItems: [fileURL], applicationActivities: nil)
        if let popover = activity.popoverPresentationController {
            popover.barButtonItem = navigationItem.rightBarButtonItem
        }
        present(activity, animated: true)
    }
}
#endif
