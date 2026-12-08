# CoreShell 内容展示组件接入指南（第一批）

本指南涵盖第一批三个通用 UIKit 组件：`ShellSectionHeader`、`ShellListRow`、`ShellBadge`，遵循**默认极简接入、局部插槽定制、高频边界契约内置**原则。

---

## 1. 默认样式接入（只填内容与动作）

```swift
// 区块标题
let header = ShellSectionHeader(title: "为你推荐", subtitle: "每日精选", actionTitle: "更多") {
    // 跳转推荐页
}

// 列表行（通知设置）
let row = ShellListRow(
    title: "通知设置",
    leading: .symbol("bell.badge"),
    accessory: .disclosure
) {
    // 跳转设置页
}

// 标记（计数 99+，零值自动隐藏，VoiceOver 自动朗读真实未截断数量）
let badge = ShellBadge(content: .count(128))
badge.attach(to: iconView)
```

---

## 2. 局部定制（无需继承，复用布局与无障碍契约）

### 同一 `ShellListRow` 实现“设置开关”

```swift
let toggleRow = ShellListRow(
    title: "夜间自动切换",
    subtitle: "跟随系统外观",
    leading: .symbol("moon.stars.fill"),
    accessory: .toggle(isOn: true) { isOn in
        // 仅触发一次开关回调，不会误触发整行点击
    }
)
```

### 同一 `ShellListRow` 实现“带状态标签的消息”

```swift
let statusBadge = ShellBadge(
    content: .text("即将过期"),
    style: ShellBadge.Style(backgroundColor: ShellColor.statusWarning.uiColor)
)
let messageRow = ShellListRow(
    title: "会员权益到期提醒",
    subtitle: "续费享 8 折",
    leading: .symbol("crown.fill"),
    accessory: .custom(statusBadge)
) {
    // 点击整行进入详情
}
```

### 替换 `ShellSectionHeader` 尾部视图

```swift
let customFilter = ShellBadge(content: .text("已筛选"))
header.setTrailingView(customFilter)
```

---

## 3. 内置行为契约

- **防误触**：`ShellListRow` 整行点击手势会自动忽略落在 `UISwitch` 或自定义 `UIControl` 子树上的触摸；开关切换与整行点击各触发一次独立回调。
- **不截断朗读**：`ShellBadge(content: .count(128, max: 99))` 视觉显示 `99+`，但 `accessibilityLabel` 保留真实数量 `"128条消息"`（可通过 `accessibilityFormat` 自定义）。
- **大字体与小屏防重叠**：`ShellSectionHeader` 与 `ShellListRow` 文本区支持多行换行，尾部按钮与附件保持 `.required` 抗压缩优先级与 `>= 44pt` 触控热区。
- **向后兼容**：`ShellShortcutGrid` 内部角标已升级为 `ShellBadge`，宿主原有的 `ShellHomeItem(badge: String?)` 调用无需任何修改。
