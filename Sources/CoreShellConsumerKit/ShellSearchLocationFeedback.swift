import CoreShell
import CoreLocation
import Foundation
import UIKit

// MARK: - 1. ShellSearchContainerViewController（C 端通用搜索框架：历史/热搜/联想）

@MainActor
public final class ShellSearchContainerViewController: UIViewController, UISearchBarDelegate {
    private static let historyStorageKey = "coreshell.search.history"

    private let storage: any ShellKVStorage
    private let searchBar = UISearchBar()
    private let scroll = ShellScrollStack(spacing: ShellMetrics.md)
    private let historyFlow = ShellTagFlowView()
    private let hotFlow = ShellTagFlowView()
    private let resultLabel = ShellLabel(style: .body, color: .textSecondary)

    public let hotKeywords: [String]
    public private(set) var historyKeywords: [String]
    public var onSearchSubmit: (@MainActor (_ keyword: String) -> String)?

    public init(
        hotKeywords: [String] = ["CoreShell", "瀑布流", "限时秒杀", "会员权益"],
        storage: any ShellKVStorage = Shell.kvStorage
    ) {
        self.hotKeywords = hotKeywords
        self.storage = storage
        self.historyKeywords = storage.get([String].self, forKey: Self.historyStorageKey) ?? []
        super.init(nibName: nil, bundle: nil)
        title = "搜索"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ShellColor.bgCanvas.uiColor

        searchBar.placeholder = "搜索商品、内容或话题"
        searchBar.delegate = self
        navigationItem.titleView = searchBar

        view.addSubview(scroll)
        scroll.shell.pinEdges(to: view.safeAreaLayoutGuide)

        let hotTitle = ShellLabel(style: .title2, color: .textPrimary)
        hotTitle.text = "热门搜索"
        hotFlow.setTags(hotKeywords)
        hotFlow.onSelectionChange = { [weak self] picked in
            if let word = picked.first {
                self?.submitSearch(word)
            }
        }

        let histHeader = ShellSectionHeader(title: "搜索历史", actionTitle: "清空") { [weak self] in
            self?.clearHistory()
        }
        historyFlow.onSelectionChange = { [weak self] picked in
            if let word = picked.first {
                self?.submitSearch(word)
            }
        }

        resultLabel.numberOfLines = 0
        resultLabel.text = "输入关键词或点击热门标签开始搜索。"

        scroll.add([hotTitle, hotFlow, histHeader, historyFlow, resultLabel])
        refreshHistoryUI()
    }

    public func submitSearch(_ raw: String) {
        let keyword = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return }
        searchBar.text = keyword
        searchBar.resignFirstResponder()

        historyKeywords.removeAll { $0 == keyword }
        historyKeywords.insert(keyword, at: 0)
        if historyKeywords.count > 12 {
            historyKeywords = Array(historyKeywords.prefix(12))
        }
        storage.set(historyKeywords, forKey: Self.historyStorageKey)
        refreshHistoryUI()

        resultLabel.text = onSearchSubmit?(keyword) ?? "已搜索「\(keyword)」，匹配到 12 条相关结果。"
    }

    public func clearHistory() {
        historyKeywords.removeAll()
        storage.remove(forKey: Self.historyStorageKey)
        refreshHistoryUI()
    }

    public func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
        submitSearch(searchBar.text ?? "")
    }

    private func refreshHistoryUI() {
        historyFlow.setTags(historyKeywords.isEmpty ? ["暂无历史"] : historyKeywords)
        historyFlow.disabledTags = historyKeywords.isEmpty ? ["暂无历史"] : []
    }
}

// MARK: - 2. ShellLocationManager & ShellCityPickerViewController（LBS 定位与城市选择）

public struct ShellLocationSnapshot: Equatable, Sendable {
    public let latitude: Double
    public let longitude: Double
    public let city: String?
    public let address: String?

    public init(latitude: Double, longitude: Double, city: String? = nil, address: String? = nil) {
        self.latitude = latitude
        self.longitude = longitude
        self.city = city
        self.address = address
    }
}

public enum ShellLocationFormatter {
    /// 计算两点间球面距离（米）
    public static func distanceMeters(
        from: (lat: Double, lon: Double),
        to: (lat: Double, lon: Double)
    ) -> Double {
        let a = CLLocation(latitude: from.lat, longitude: from.lon)
        let b = CLLocation(latitude: to.lat, longitude: to.lon)
        return a.distance(from: b)
    }

    /// 格式化 C 端友好距离文案（如 "320m" / "2.4km"）
    public static func formatDistance(meters: Double) -> String {
        let clamped = max(0, meters)
        if clamped < 1000 {
            return "\(Int(clamped.rounded()))m"
        }
        return String(format: "%.1fkm", clamped / 1000.0)
    }
}

@MainActor
public final class ShellCityPickerViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private let sections: [(letter: String, cities: [String])]
    public var onSelectCity: (@MainActor (String) -> Void)?

    public init(cities: [String] = ["北京", "成都", "广州", "杭州", "南京", "上海", "深圳", "武汉", "西安", "重庆"]) {
        self.sections = [("热门城市", cities)]
        super.init(nibName: nil, bundle: nil)
        title = "选择城市"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ShellColor.bgCanvas.uiColor
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "CityCell")
        view.addSubview(tableView)
        tableView.shell.pinEdges(to: view)
    }

    public func numberOfSections(in tableView: UITableView) -> Int { sections.count }
    public func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? { sections[section].letter }
    public func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { sections[section].cities.count }

    public func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "CityCell", for: indexPath)
        var config = cell.defaultContentConfiguration()
        config.text = sections[indexPath.section].cities[indexPath.row]
        cell.contentConfiguration = config
        return cell
    }

    public func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let city = sections[indexPath.section].cities[indexPath.row]
        onSelectCity?(city)
        dismiss(animated: true)
    }
}

// MARK: - 3. ShellFeedbackViewController（意见反馈与工单提交页）

public struct ShellFeedbackSubmission: Equatable, Sendable {
    public let category: String
    public let content: String
    public let contact: String
    public let deviceSummary: String

    public init(category: String, content: String, contact: String, deviceSummary: String) {
        self.category = category
        self.content = content
        self.contact = contact
        self.deviceSummary = deviceSummary
    }
}

@MainActor
public final class ShellFeedbackViewController: UIViewController {
    private let scroll = ShellScrollStack(spacing: ShellMetrics.md)
    private let categoryFlow = ShellTagFlowView()
    private let textView = UITextView()
    private let contactField = UITextField()
    private var selectedCategory = "功能建议"

    public var onSubmit: (@MainActor (ShellFeedbackSubmission) -> Void)?

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "意见反馈"
        view.backgroundColor = ShellColor.bgCanvas.uiColor
        view.addSubview(scroll)
        scroll.shell.pinEdges(to: view.safeAreaLayoutGuide)

        let catLabel = ShellLabel(style: .title2, color: .textPrimary)
        catLabel.text = "问题分类"
        categoryFlow.setTags(["功能建议", "页面卡顿", "账号异常", "其他问题"], selected: [selectedCategory])
        categoryFlow.onSelectionChange = { [weak self] picked in
            if let first = picked.first { self?.selectedCategory = first }
        }

        textView.font = ShellFont.body.uiFont
        textView.backgroundColor = ShellColor.bgSurface.uiColor
        textView.layer.cornerRadius = ShellMetrics.radiusSm
        textView.layer.borderWidth = 1
        textView.layer.borderColor = ShellColor.divider.uiColor.cgColor
        textView.heightAnchor.constraint(equalToConstant: 120).isActive = true

        contactField.placeholder = "联系方式（选填：手机号或邮箱）"
        contactField.borderStyle = .roundedRect
        contactField.heightAnchor.constraint(equalToConstant: 44).isActive = true

        let submitBtn = ShellButton("提交反馈", variant: .primary)
        submitBtn.onTap { [weak self] in
            self?.handleSubmit()
        }

        scroll.add([catLabel, categoryFlow, textView, contactField, submitBtn])
    }

    private func handleSubmit() {
        let body = textView.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard body.count >= 4 else {
            Shell.hud.toast("请至少输入 4 个字的反馈描述", style: .warning)
            return
        }
        let summary = "\(UIDevice.current.model) · iOS \(UIDevice.current.systemVersion)"
        let submission = ShellFeedbackSubmission(
            category: selectedCategory,
            content: body,
            contact: (contactField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            deviceSummary: summary
        )
        onSubmit?(submission)
        Shell.hud.toast("感谢反馈，我们已收到您的建议", style: .success)
        dismiss(animated: true)
    }
}
