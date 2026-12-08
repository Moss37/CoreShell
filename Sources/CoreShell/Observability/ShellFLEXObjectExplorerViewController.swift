#if DEBUG
import ObjectiveC.runtime
import UIKit

/// 仿 FLEX 对象属性实时检查与编辑器
/// 支持：几何/外观/文本属性实时修改、AutoLayout 约束开关与 constant 微调、Superview/Subviews/VC 钻取、ObjC Runtime 属性与 Ivar 反射
@MainActor
public final class ShellFLEXObjectExplorerViewController: UIViewController {
    private let targetObject: NSObject
    private let onDidMutate: (@MainActor () -> Void)?
    private let staticTable = ShellStaticTableView(style: .insetGrouped)

    public init(object: NSObject, onDidMutate: (@MainActor () -> Void)? = nil) {
        self.targetObject = object
        self.onDidMutate = onDidMutate
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = String(describing: type(of: targetObject))
        view.backgroundColor = ShellColor.bgCanvas.uiColor

        if navigationController?.viewControllers.first === self {
            navigationItem.leftBarButtonItem = UIBarButtonItem(title: "关闭", style: .plain, target: self, action: #selector(didTapClose))
        }
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "复制描述", style: .plain, target: self, action: #selector(didTapCopySummary))

        view.addSubview(staticTable)
        staticTable.shell.pinEdges(to: view)
        rebuildSections()
    }

    @objc private func didTapClose() {
        dismiss(animated: true)
    }

    @objc private func didTapCopySummary() {
        if let view = targetObject as? UIView {
            UIPasteboard.general.string = ShellViewDebugger.shared.inspect(view: view).formattedSummary
        } else {
            UIPasteboard.general.string = targetObject.debugDescription
        }
        Shell.hud.toast("对象检查信息已复制", style: .success)
    }

    private func notifyMutation() {
        onDidMutate?()
        rebuildSections()
    }

    private func rebuildSections() {
        var sections: [ShellTableSection] = []
        let pointerText = String(format: "%p", unsafeBitCast(targetObject, to: Int.self))
        let superClassName = class_getSuperclass(type(of: targetObject)).map { String(describing: $0) }.or("NSObject")

        // 1. 基本信息
        var overviewRows: [ShellTableRow] = [
            ShellTableRow(title: "类名", accessory: .value(String(describing: type(of: targetObject)), showDisclosure: false)),
            ShellTableRow(title: "父类", accessory: .value(superClassName, showDisclosure: false)),
            ShellTableRow(title: "内存地址", accessory: .value(pointerText, showDisclosure: false))
        ]
        if let view = targetObject as? UIView, let vc = view.shellFindViewController() {
            overviewRows.append(
                ShellTableRow(title: "所属 ViewController", subtitle: String(describing: type(of: vc)), accessory: .disclosure) { [weak self] in
                    self?.pushExplorer(for: vc)
                }
            )
        }
        sections.append(ShellTableSection(headerTitle: "对象概览", rows: overviewRows))

        // 2. UIView 实时编辑属性
        if let view = targetObject as? UIView {
            sections.append(makeViewGeometryAndAppearanceSection(for: view))
            if let specialized = makeSpecializedControlSection(for: view) {
                sections.append(specialized)
            }
            sections.append(makeConstraintsSection(for: view))
            sections.append(makeHierarchySection(for: view))
        }

        // 3. ObjC Runtime 反射（Properties & Ivars）
        sections.append(makeRuntimeSection(for: targetObject))

        staticTable.render(sections: sections)
    }

    // MARK: - UIView 几何与外观实时编辑

    private func makeViewGeometryAndAppearanceSection(for view: UIView) -> ShellTableSection {
        let f = view.frame
        let frameStr = String(format: "%.1f, %.1f, %.1f, %.1f", f.origin.x, f.origin.y, f.width, f.height)
        let bgHex = ShellViewDebugger.formatColorHex(view.backgroundColor)

        let rows: [ShellTableRow] = [
            ShellTableRow(title: "frame (x, y, w, h)", accessory: .value(frameStr, showDisclosure: true)) { [weak self] in
                self?.promptEditFrame(for: view)
            },
            ShellTableRow(title: "alpha", accessory: .value(String(format: "%.2f", view.alpha), showDisclosure: true)) { [weak self] in
                self?.promptEditFloat(title: "修改 Alpha (0.0 ~ 1.0)", current: view.alpha) { val in
                    view.alpha = val.clamped(to: 0...1)
                    self?.notifyMutation()
                }
            },
            ShellTableRow(title: "isHidden", accessory: .toggle(isOn: view.isHidden) { [weak self] isOn in
                view.isHidden = isOn
                self?.notifyMutation()
            }),
            ShellTableRow(title: "clipsToBounds", accessory: .toggle(isOn: view.clipsToBounds) { [weak self] isOn in
                view.clipsToBounds = isOn
                self?.notifyMutation()
            }),
            ShellTableRow(title: "isUserInteractionEnabled", accessory: .toggle(isOn: view.isUserInteractionEnabled) { [weak self] isOn in
                view.isUserInteractionEnabled = isOn
                self?.notifyMutation()
            }),
            ShellTableRow(title: "backgroundColor", accessory: .value(bgHex, showDisclosure: true)) { [weak self] in
                self?.promptEditColor(title: "修改背景色 (#RRGGBB 或 clear)") { color in
                    view.backgroundColor = color
                    self?.notifyMutation()
                }
            },
            ShellTableRow(title: "layer.cornerRadius", accessory: .value(String(format: "%.1f", view.layer.cornerRadius), showDisclosure: true)) { [weak self] in
                self?.promptEditFloat(title: "修改圆角半径", current: view.layer.cornerRadius) { val in
                    view.layer.cornerRadius = max(0, val)
                    self?.notifyMutation()
                }
            },
            ShellTableRow(title: "layer.borderWidth", accessory: .value(String(format: "%.1f", view.layer.borderWidth), showDisclosure: true)) { [weak self] in
                self?.promptEditFloat(title: "修改边框宽度", current: view.layer.borderWidth) { val in
                    view.layer.borderWidth = max(0, val)
                    if view.layer.borderColor == nil { view.layer.borderColor = UIColor.systemRed.cgColor }
                    self?.notifyMutation()
                }
            }
        ]
        return ShellTableSection(headerTitle: "实时编辑属性（点击修改立即生效）", rows: rows)
    }

    // MARK: - 控件专属属性

    private func makeSpecializedControlSection(for view: UIView) -> ShellTableSection? {
        if let label = view as? UILabel {
            return ShellTableSection(headerTitle: "UILabel 属性", rows: [
                ShellTableRow(title: "text", subtitle: label.text.or("<nil>"), accessory: .disclosure) { [weak self] in
                    self?.promptEditText(title: "修改 UILabel 文本", current: label.text.orEmpty) { text in
                        label.text = text
                        self?.notifyMutation()
                    }
                },
                ShellTableRow(title: "font.pointSize", accessory: .value(String(format: "%.1f", label.font.pointSize), showDisclosure: true)) { [weak self] in
                    self?.promptEditFloat(title: "修改字号", current: label.font.pointSize) { size in
                        label.font = label.font.withSize(size.clamped(to: 6...72))
                        self?.notifyMutation()
                    }
                },
                ShellTableRow(title: "numberOfLines", accessory: .value("\(label.numberOfLines)", showDisclosure: false))
            ])
        }
        if let button = view as? UIButton {
            return ShellTableSection(headerTitle: "UIButton 属性", rows: [
                ShellTableRow(title: "currentTitle", subtitle: button.currentTitle.or("<nil>"), accessory: .disclosure) { [weak self] in
                    self?.promptEditText(title: "修改按钮标题", current: button.currentTitle.orEmpty) { text in
                        button.setTitle(text, for: .normal)
                        self?.notifyMutation()
                    }
                },
                ShellTableRow(title: "isEnabled", accessory: .toggle(isOn: button.isEnabled) { [weak self] isOn in
                    button.isEnabled = isOn
                    self?.notifyMutation()
                })
            ])
        }
        if let imageView = view as? UIImageView {
            let sizeText = imageView.image.map { String(format: "%.0f × %.0f", $0.size.width, $0.size.height) }.or("无图片")
            return ShellTableSection(headerTitle: "UIImageView 属性", rows: [
                ShellTableRow(title: "image.size", accessory: .value(sizeText, showDisclosure: false)),
                ShellTableRow(title: "contentMode", accessory: .value("\(imageView.contentMode.rawValue)", showDisclosure: false))
            ])
        }
        return nil
    }

    // MARK: - AutoLayout 约束检查与动态修改

    private func makeConstraintsSection(for view: UIView) -> ShellTableSection {
        var related: [NSLayoutConstraint] = view.constraints
        if let superview = view.superview {
            for c in superview.constraints where (c.firstItem as? UIView) === view || (c.secondItem as? UIView) === view {
                if !related.contains(where: { $0 === c }) {
                    related.append(c)
                }
            }
        }
        if related.isEmpty {
            return ShellTableSection(headerTitle: "AutoLayout 约束 (0)", rows: [
                ShellTableRow(title: "无关联约束", accessory: .none)
            ])
        }
        let rows = related.prefix(20).map { constraint -> ShellTableRow in
            ShellTableRow(
                title: String(format: "constant = %.1f (priority %.0f)", constraint.constant, constraint.priority.rawValue),
                subtitle: constraint.description,
                accessory: .toggle(isOn: constraint.isActive) { [weak self] isOn in
                    constraint.isActive = isOn
                    view.superview?.layoutIfNeeded()
                    self?.notifyMutation()
                },
                onSelect: { [weak self] in
                    self?.promptEditFloat(title: "修改约束 constant", current: constraint.constant) { val in
                        constraint.constant = val
                        view.superview?.layoutIfNeeded()
                        self?.notifyMutation()
                    }
                }
            )
        }
        let ambiguousHint = view.hasAmbiguousLayout ? " ⚠️ 存在布局歧义" : ""
        return ShellTableSection(headerTitle: "AutoLayout 约束 (\(related.count))\(ambiguousHint)", rows: rows)
    }

    // MARK: - Superview / Subviews 钻取

    private func makeHierarchySection(for view: UIView) -> ShellTableSection {
        var rows: [ShellTableRow] = []
        if let superview = view.superview {
            rows.append(
                ShellTableRow(title: "↑ superview: \(String(describing: type(of: superview)))", subtitle: "点击向上钻取", accessory: .disclosure) { [weak self] in
                    self?.pushExplorer(for: superview)
                }
            )
        }
        for (idx, sub) in view.subviews.prefix(25).enumerated() {
            let f = sub.frame
            let subtitle = String(format: "(%.0f, %.0f, %.0f×%.0f)", f.origin.x, f.origin.y, f.width, f.height)
            rows.append(
                ShellTableRow(title: "↓ subview[\(idx)]: \(String(describing: type(of: sub)))", subtitle: subtitle, accessory: .disclosure) { [weak self] in
                    self?.pushExplorer(for: sub)
                }
            )
        }
        return ShellTableSection(headerTitle: "父子视图导航 (subviews: \(view.subviews.count))", rows: rows)
    }

    // MARK: - ObjC Runtime 反射（Properties & Ivars）

    private func makeRuntimeSection(for object: NSObject) -> ShellTableSection {
        let cls: AnyClass = type(of: object)
        var rows: [ShellTableRow] = []

        var propCount: UInt32 = 0
        if let propList = class_copyPropertyList(cls, &propCount) {
            defer { free(propList) }
            let limit = min(Int(propCount), 20)
            for i in 0..<limit {
                let name = String(cString: property_getName(propList[i]))
                let attrs = property_getAttributes(propList[i]).map { String(cString: $0) }.orEmpty
                rows.append(ShellTableRow(title: "@property \(name)", subtitle: attrs, accessory: .none))
            }
        }

        var ivarCount: UInt32 = 0
        if let ivarList = class_copyIvarList(cls, &ivarCount) {
            defer { free(ivarList) }
            let limit = min(Int(ivarCount), 15)
            for i in 0..<limit {
                if let cName = ivar_getName(ivarList[i]) {
                    let name = String(cString: cName)
                    let encoding = ivar_getTypeEncoding(ivarList[i]).map { String(cString: $0) }.orEmpty
                    rows.append(ShellTableRow(title: "ivar \(name)", subtitle: "type: \(encoding)", accessory: .none))
                }
            }
        }

        if rows.isEmpty {
            rows.append(ShellTableRow(title: "当前类无自定义 ObjC Runtime 属性", accessory: .none))
        }
        return ShellTableSection(headerTitle: "ObjC Runtime 反射 (Properties: \(propCount), Ivars: \(ivarCount))", rows: rows)
    }

    // MARK: - 实时编辑弹窗工具

    private func pushExplorer(for object: NSObject) {
        let next = ShellFLEXObjectExplorerViewController(object: object, onDidMutate: onDidMutate)
        navigationController?.pushViewController(next, animated: true)
    }

    private func promptEditFrame(for view: UIView) {
        let f = view.frame
        let alert = UIAlertController(title: "修改 Frame", message: "按 x, y, width, height 输入", preferredStyle: .alert)
        alert.addTextField { $0.placeholder = "x"; $0.text = String(format: "%.1f", f.origin.x); $0.keyboardType = .decimalPad }
        alert.addTextField { $0.placeholder = "y"; $0.text = String(format: "%.1f", f.origin.y); $0.keyboardType = .decimalPad }
        alert.addTextField { $0.placeholder = "width"; $0.text = String(format: "%.1f", f.width); $0.keyboardType = .decimalPad }
        alert.addTextField { $0.placeholder = "height"; $0.text = String(format: "%.1f", f.height); $0.keyboardType = .decimalPad }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "应用", style: .default) { [weak self] _ in
            let fields = alert.textFields.or([])
            let x = Double((fields[safe: 0]?.text).orEmpty).map(CGFloat.init).or(f.origin.x)
            let y = Double((fields[safe: 1]?.text).orEmpty).map(CGFloat.init).or(f.origin.y)
            let w = Double((fields[safe: 2]?.text).orEmpty).map(CGFloat.init).or(f.width)
            let h = Double((fields[safe: 3]?.text).orEmpty).map(CGFloat.init).or(f.height)
            view.frame = CGRect(x: x, y: y, width: max(0, w), height: max(0, h))
            self?.notifyMutation()
        })
        present(alert, animated: true)
    }

    private func promptEditFloat(title: String, current: CGFloat, onApply: @escaping @MainActor (CGFloat) -> Void) {
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .alert)
        alert.addTextField { $0.text = String(format: "%.2f", current); $0.keyboardType = .decimalPad }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "确定", style: .default) { _ in
            if let text = alert.textFields?.first?.text, let val = Double(text) {
                onApply(CGFloat(val))
            }
        })
        present(alert, animated: true)
    }

    private func promptEditText(title: String, current: String, onApply: @escaping @MainActor (String) -> Void) {
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .alert)
        alert.addTextField { $0.text = current }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "确定", style: .default) { _ in
            onApply((alert.textFields?.first?.text).orEmpty)
        })
        present(alert, animated: true)
    }

    private func promptEditColor(title: String, onApply: @escaping @MainActor (UIColor) -> Void) {
        let alert = UIAlertController(title: title, message: "示例：#FF3B30、#007AFF 或 clear", preferredStyle: .alert)
        alert.addTextField { $0.placeholder = "#FF3B30" }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "应用", style: .default) { _ in
            let raw = (alert.textFields?.first?.text).orEmpty.shell.trimmed.lowercased()
            if raw == "clear" {
                onApply(.clear)
            } else if !raw.isEmpty {
                onApply(UIColor(shellHex: raw))
            }
        })
        present(alert, animated: true)
    }
}
#endif
