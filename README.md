# CoreShell

一套面向企业级多 App 矩阵的 **纯 UIKit 闭源底座标准设计**（iOS 15.0+ · Swift 6 Strict Concurrency Ready · 单一 `CoreShell.xcframework` 分发 · 零外部第三方依赖暴露）。

## 核心文档

- **[CoreShell 企业级纯 UIKit 闭源底座标准架构设计规范（v2.0）](./docs/CoreShell-Architecture-Spec.md)**：涵盖六大逻辑子系统规范、闭源 Module Stability 与隐私合规标准、Swift 6 并发安全接入示例、可测试性规范、CI/CD 交付体系与版本治理。

## 六大逻辑子系统概览

| 子系统 | 核心定位 |
| --- | --- |
| **`CoreShellRuntime`** | `UIScene` 零样板内部托管、隐私合规启动门禁（`preConsent`/`postConsent`）、DAG 启动任务编排、服务容器（`ShellContainer`） |
| **`CoreShellUI`** | 语义化 Design Tokens、`UIFontMetrics` 动态字体、`@MainActor` 自动取消任务基类、Diffable 列表与防 OOM 图片组件 |
| **`CoreShellRouter`** | 强类型 `ShellRoute` + URI 双轨路由、拦截器链（Auth Guard 自动续跳）、H5 降级与全局 `ShellHUD` 调度 |
| **`CoreShellNetwork`** | 强类型 `async/await` 客户端、`actor` 单飞 401 Token 刷新、可插拔响应解包器与 SSL Pinning |
| **`CoreShellStorage`** | 命名空间写穿 `@ShellDefault`、Keychain 普通/生物识别异步分级存储、TTL/LRU 防 iCloud 备份磁盘缓存 |
| **`CoreShellObservability`** | `OSLog` 脱敏日志、冷启动/网络指标钩子、研发期 `ShellDebugPanel`（生产态硬锁闭） |

## 快速开始

### 1. 运行 iOS 模拟器单元测试

```bash
xcodebuild test -scheme CoreShell-Package -destination 'platform=iOS Simulator,name=iPhone 16'
```

### 2. 构建闭源 `CoreShell.xcframework`（含 Module Stability 与隐私清单）

```bash
./Scripts/build-xcframework.sh
# 若需正式签名分发，传入签名证书标识：
# CODESIGN_IDENTITY="Apple Distribution: Your Company" ./Scripts/build-xcframework.sh
```

### 3. 一键生成标准业务 App 工程

```bash
./Scaffolding/create-app.sh DemoApp ../DemoApp com.company
```

### 4. 运行标杆示范 App（`Apps/YungCodesign`）

基于 `CoreShell` 零第三方 Pod 重写的企业级签名工具示范工程：

```bash
cd Apps/YungCodesign && xcodegen generate
xcodebuild test -project YungCodesign.xcodeproj -scheme YungCodesign -destination 'platform=iOS Simulator,name=iPhone 16'
```

### 图像处理

以像素指定目标尺寸（每边 1–4096）。`.fit` 保持比例并完整显示，`.centerCrop` 居中裁剪到精确尺寸。两者都处理首帧并校正 EXIF 方向。远程图片可以直接交给 `ShellImageView`，本地图片可从编码数据导出。

```swift
if let cover = ShellImageTransform(width: 240, height: 320, resize: .centerCrop) {
    imageView.setImage(url: coverURL, placeholder: placeholder, transform: cover)
    let jpeg = try await ShellImageProcessor.encode(originalData, transform: cover,
                                                    format: .jpeg(quality: 0.85))
}
```

`grayscale: true` 输出灰度图。PNG 保留透明度，JPEG 在白色背景上合成。显示以图像像素为单位，需要按屏幕倍率准备尺寸。

### 首页组件：Banner 与金刚位

在主线程创建组件，将它们加入已有的纵向 UIStackView 并约束栈的宽度即可。Banner 默认高度 160pt，金刚位默认四列、高度随行数和内容计算。每项使用唯一且稳定的 id，点击后由宿主决定导航行为。

```swift
let banner = ShellBannerView()
banner.setItems([
    .init(id: "featured", title: "本周精选", artwork: .image(UIImage(named: "featured") ?? UIImage())),
    .init(id: "new", title: "新品上市", artwork: .symbol("sparkles"))
])
let grid = ShellShortcutGrid()
grid.setItems([
    .init(id: "favorites", title: "收藏", artwork: .symbol("star")),
    .init(id: "inbox", title: "消息", artwork: .symbol("envelope"), badge: "3")
])
grid.onSelect = { item in print(item.id) }
banner.onSelect = grid.onSelect
stack.addArrangedSubview(banner)
stack.addArrangedSubview(grid)
```

远程图片使用 `.remote(url, placeholder: image)`，两个组件均支持注入 `ShellImagePipeline`。更新数据时再次调用 `setItems`；Banner 会按 id 保留当前项。自动轮播默认关闭，在配置中设置 `autoAdvanceInterval` 即可开启，宿主也可用 `isAutoAdvancePaused` 暂停。

需要品牌样式时，可只改配置，也可完全替换每项视图。下面是五列自定义入口；Banner 同样接受 `content` 闭包。自定义内容负责布局和视觉，组件负责整项点击与可访问性。内容视图应提供固有高度或完整的垂直约束；可通过条目的 `accessibilityLabel` 覆盖朗读文案。

```swift
var layout = ShellShortcutGrid.Configuration()
layout.columns = 5
layout.rowSpacing = 16
let brandedGrid = ShellShortcutGrid(configuration: layout) { item in
    let label = ShellLabel(style: .body, color: .brandPrimary)
    label.textAlignment = .center
    label.text = item.title
    return label
}
```
