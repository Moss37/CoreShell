# CoreShell 企业级纯 UIKit 闭源底座标准架构设计规范

> **版本**：v2.0（优化升级版）  
> **适用范围**：企业级多 App 矩阵纯 UIKit 客户端统一研发底座  
> **技术基线**：iOS 15.0+ · Xcode 16+ · Swift 5.10 / Swift 6 Strict Concurrency Ready · 零第三方外部依赖暴露

---

## 一、架构总览与技术基线

### 1.1 设计原则

`CoreShell` 是一套面向企业级多产品线研发的 **纯 UIKit 闭源底座 SDK**。它将 App 启动编排、视觉设计系统、页面路由、网络通信、分级存储与可观测性收敛为标准化基础设施，对外编译为不可修改的单一二进制 `CoreShell.xcframework`。业务团队基于统一脚手架新建或接入工程后，即可按统一规范高效交付业务功能，无需重复编写底层样板代码。

核心设计遵循五项原则：

1. **闭源保护与稳定边界**：所有底层实现严格限定为 `internal` / `private`，仅通过显式定义的 `public` API、`open` 基类与协议契约对外开放；开启 Swift Module Stability，保障跨 Xcode 版本二进制兼容。
2. **原生合规与现代演进**：完全拥抱 `UIScene` 生命周期、Swift 6 并发安全（`@MainActor` / `Sendable` / 结构化取消）、`CompositionalLayout + DiffableDataSource` 与 App Store 隐私清单规范。
3. **零传递依赖污染**：底座内部仅依赖 Apple 官方系统框架（`Foundation`、`UIKit`、`Security`、`CryptoKit`、`LocalAuthentication`、`OSLog`、`ImageIO`），严禁对外暴露或静态链接未隔离的第三方库，杜绝符号冲突与包体积膨胀。
4. **可替换与可测试**：所有核心子系统均采用“协议契约 + 服务容器（`ShellContainer`）”设计，默认提供简洁门面入口（`Shell.network` / `Shell.router` / `Shell.hud`），单元测试中可零侵入替换为 Mock 实现。
5. **合规优先与默认安全**：内建隐私协议同意前/后启动门禁（适配 PIPL / GDPR）、敏感凭证 Keychain 分级保护、缓存防 iCloud 备份标记及日志脱敏机制。

### 1.2 分层架构与六大逻辑子系统

为避免多 `.xcframework` 之间使用 `@_exported import` 带来的 Module Stability（`.swiftinterface`）隐患，**对外仅分发单一聚合二进制 `CoreShell.xcframework`（业务侧统一 `import CoreShell`）**；源码内部严格按 6 大逻辑子系统通过目录与访问边界隔离：

```mermaid
flowchart TD
    App["业务 App 层 (纯业务页面 / 模型 / 路由注册 / 服务实现)"]

    subgraph CoreShell["CoreShell.xcframework (单一闭源二进制 · 零外部依赖)"]
        direction TB
        Facade["统一门面与服务容器 (Shell / ShellContainer)"]

        subgraph Subsystems["六大逻辑子系统"]
            Runtime["CoreShellRuntime · 生命周期 / UIScene / 合规启动编排"]
            UI["CoreShellUI · Design Tokens / 基类 / 组件 / Diffable 列表"]
            Router["CoreShellRouter · 双轨路由 / 拦截器链 / ShellHUD"]
            Network["CoreShellNetwork · async-await 客户端 / Actor 401 刷新 / 解码器"]
            Storage["CoreShellStorage · KV / Keychain / 生物识别 / LRU 磁盘缓存"]
            Obs["CoreShellObservability · OSLog 脱敏日志 / 指标打点 / Debug 面板"]
        end
    end

    Apple["Apple 系统框架 (UIKit / Foundation / Security / CryptoKit / OSLog / ImageIO)"]

    App --> Facade
    Facade --> Runtime
    Facade --> UI
    Facade --> Router
    Facade --> Network
    Facade --> Storage
    Facade --> Obs

    UI --> Obs
    Router --> UI
    Router --> Obs
    Network --> Storage
    Network --> Obs
    Runtime --> Router
    Runtime --> Network
    Runtime --> Storage
    Runtime --> Obs

    Runtime --> Apple
    UI --> Apple
    Network --> Apple
    Storage --> Apple
    Obs --> Apple
```

| 逻辑子系统 | 核心职责 | 屏蔽的原生繁琐细节 | 对外开放程度 |
| --- | --- | --- | --- |
| **`CoreShellRuntime`** | App/Scene 生命周期托管、合规门禁启动编排、环境配置、轻量 DI 容器 | `AppDelegate` 臃肿逻辑、`SceneDelegate` 窗口挂载、SDK 初始化依赖排序、隐私合规拦截 | `open` 代理基类 + `public` 协议与容器 |
| **`CoreShellUI`** | 语义化 Theme/Tokens、动态字体、基类控制器、现代组件库、布局 DSL、内置多语言 | Storyboard/XIB、`NSLayoutConstraint` 样板、暗黑模式与多皮肤热切换、异步任务泄漏、列表 DataSource 样板 | `open` 页面/导航基类 + `public` 组件与 DSL |
| **`CoreShellRouter`** | 强类型路由与 URI 双轨跳转、拦截器链、DeepLink/Universal Link、全局 HUD/Sheet 调度 | 页面强耦合 `import`、Push/Present 堆栈判断、登录态拦截续跳、顶层 Window 查找 | `public` 协议、路由器与 `ShellHUD` |
| **`CoreShellNetwork`** | 强类型 `async/await` 请求、可插拔响应解包、Actor 单飞 401 刷新、错误归一化、SSL Pinning | `URLSession` 配置、并发重复刷新、Task 取消联动、异构后端信封解析、状态码映射 | `public` 协议、客户端与 `ShellError` |
| **`CoreShellStorage`** | 类型安全 KV 存储、Keychain 普通/生物识别凭证分级存储、TTL/LRU 磁盘缓存 | `UserDefaults` 硬编码 Key 与频繁序列化、`Security` C API、生物识别主线程阻塞、iCloud 拒审风险 | `public` 属性包装器与异步存储管理器 |
| **`CoreShellObservability`** | 分级脱敏日志、启动与接口性能指标钩子、研发期悬浮 Debug 面板 | 散落 `print`、敏感信息明文泄漏、抓包配置繁琐、线上问题无上下文追溯 | `public` 日志/指标接口（Debug 面板仅非生产态生效） |

---

## 二、闭源安全与 ABI / Module Stability 规范

闭源二进制 SDK 在企业多 App 协同中最大的痛点是 **Xcode 升级导致编译失败** 与 **App Store 审核合规问题**。本规范将以下工程配置作为不可妥协的强制标准：

### 2.1 编译与模块稳定性标准

- **Module Stability**：构建 Release XCFramework 时必须强制开启：
  - `BUILD_LIBRARY_FOR_DISTRIBUTION = YES`
  - `SKIP_INSTALL = NO`
  - `ENABLE_LIBRARY_EVOLUTION = YES`（Swift 演进模式）
- **禁止暴露 `@_exported import`**：所有子系统合并编译为单一模块 `CoreShell`，防止 `.swiftinterface` 中出现非稳定模块重导出错误。
- **访问控制矩阵**：
  - `open`：仅限业务必须继承的基类（`ShellAppDelegate`、`ShellViewController`、`ShellNavigationController`、`ShellCard` 等）。
  - `public`：协议、值类型配置、组件 API、错误枚举、设计系统 Token。
  - `internal` / `private`：全部具体实现、加密细节、路由表内核、拦截器调度引擎、内部资源访问器。
  - 所有暴露的 `public struct` 若需演进，需显式提供 `public init(...)`，避免依赖编译器合成构造器破坏二进制兼容。
- **资源封装**：底座内置图标、多语言文案（`Localizable.xcstrings`）及字体配置统一打包在 `CoreShell.framework` 内部资源束中，通过内部 `Bundle.coreShell` 读取，业务侧无权篡改。

### 2.2 App Store 合规与代码签名

- **隐私清单（`PrivacyInfo.xcprivacy`）**：必须内置于 `CoreShell.xcframework` 的每个平台切片中，完整声明底座调用的 Required Reason API：
  - `NSPrivacyAccessedAPICategoryUserDefaults` -> 原因码 `CA92.1`（App 内数据读写）
  - `NSPrivacyAccessedAPICategoryFileTimestamp` -> 原因码 `C617.1`（磁盘缓存 TTL/LRU 淘汰判断）
  - `NSPrivacyAccessedAPICategoryDiskSpace` -> 原因码 `E174.1`（大文件缓存写入前空间检查）
- **XCFramework 代码签名**：CI 产出后必须使用企业 Apple Distribution 证书执行 `codesign --timestamp -v --sign "<Identity>" CoreShell.xcframework`，确保 Xcode 15+ 校验通过且防止二进制被篡改。
- **符号表（dSYM）归档**：每次发版同步归档全架构 `.dSYM` 文件并上传至企业崩溃分析平台，支持闭源堆栈还原，但不随公开 SDK 包下发源码路径（开启 `-debug-prefix-map` 擦除构建机绝对路径）。

---

## 三、六大子系统详细标准规范

### 3.1 启动与生命周期标准（`CoreShellRuntime`）

#### 1. UIScene 零样板托管机制

业务工程 **无需编写任何 `SceneDelegate.swift`**，同时 100% 符合 Apple 现代 `UIScene` 生命周期规范：

- `CoreShellRuntime` 内置 `final class ShellSceneDelegate: UIResponder, UIWindowSceneDelegate`。
- `ShellAppDelegate` 默认实现 `application(_:configurationForConnecting:options:)`，自动返回绑定 `ShellSceneDelegate` 的 `UISceneConfiguration`（配合模板预设的 `UIApplicationSceneManifest`）。
- 窗口创建、根控制器挂载、DeepLink / Universal Link 转发、前后台切换事件分发全部由 `ShellSceneDelegate` 内部闭环完成。

#### 2. 配置分层（`ShellConfig`）

区分 **不可变启动配置** 与 **环境配置**，推荐敏感配置（如 AppKey）由 `.xcconfig` / `Info.plist` 注入，避免硬编码：

- `appName: String`、`environment: ShellEnvironment`（`.dev` / `.staging` / `.production`）
- `baseURL: URL`、`theme: ShellTheme`
- `logLevel: ShellLogLevel`（`.debug` / `.info` / `.warning` / `.error` / `.none`）
- `responseDecoder: any ShellResponseDecoder`（允许不同业务线对接不同后端响应信封）
- `privacyConsentRequired: Bool`（是否启用隐私合规启动门禁）

#### 3. 合规门禁与 DAG 启动任务编排（`ShellLaunchTask`）

针对企业 App 合规要求（如 PIPL / GDPR 要求用户同意隐私政策前不得初始化采集设备信息的第三方 SDK），将启动任务划分为三个阶段，并支持依赖声明与超时兜底：

```swift
public enum ShellLaunchPhase: Sendable {
    /// 首屏渲染前同步/阻塞完成（仅限无合规风险的基础配置、本地主题、路由注册）
    case preConsentCritical
    /// 首屏渲染后异步执行（无合规风险的预热任务）
    case preConsentDeferred
    /// 用户明确同意隐私协议后才允许触发（埋点、推送、崩溃监控、设备指纹 SDK 等）
    case postConsent
}

public protocol ShellLaunchTask: Sendable {
    static var identifier: String { get }
    var phase: ShellLaunchPhase { get }
    var dependencies: [String] { get }
    var timeout: Duration { get }
    func execute(context: ShellLaunchContext) async throws
}
```

- 引擎内部按拓扑排序（DAG）调度同阶段任务，自动检测循环依赖并记录每个任务的耗时指标上报至 `CoreShellObservability`。
- 当用户首次点击“同意隐私政策”后，业务侧仅需调用 `Shell.runtime.grantPrivacyConsent()`，底座自动持久化状态并立即调度全部 `postConsent` 任务；后续冷启动自动放行。

#### 4. 轻量服务容器（`ShellContainer`）

提供协议驱动的依赖注册与解析能力，支撑跨业务模块无 UI 通信及单元测试 Mock 替换：

```swift
// 注册与获取
Shell.container.register(AuthServiceProtocol.self, scope: .singleton) { DefaultAuthService() }
let auth = Shell.container.resolve(AuthServiceProtocol.self)

// 测试环境覆盖内置基础设施
Shell.override(network: MockNetworkClient(), storage: InMemoryStorage())
```

---

### 3.2 UI 规范与组件体系（`CoreShellUI`）

所有 UI 类型与方法均标注 `@MainActor`，通过语义化 Token 锁定跨 App 视觉一致性，**禁止业务代码直接硬编码十六进制色值或零散字体**。

#### 1. Design Tokens（设计变量标准）

- **色彩系统（`ShellColor`）**：全量语义化动态 `UIColor`（支持浅色/深色模式自动适配及多品牌换肤）：
  - 品牌色：`brandPrimary`、`brandPrimaryPressed`、`brandSurface`
  - 背景色：`bgCanvas`（页面底色）、`bgSurface`（卡片/浮层底色）、`bgElevated`（弹窗底色）
  - 文本色：`textPrimary`、`textSecondary`、`textTertiary`、`textOnBrand`
  - 边框与状态：`divider`、`borderDefault`、`statusSuccess`、`statusWarning`、`statusError`、`statusInfo`
- **动态排版（`ShellFont`）**：基于 `UIFontMetrics` 支持系统 Dynamic Type（动态字体缩放），同时支持配置最大缩放上限防止极端字号撑破布局：
  - `display`（基准 28pt Bold，`.largeTitle` 度量）
  - `title1`（基准 20pt Semibold，`.title2` 度量）
  - `title2`（基准 17pt Semibold，`.headline` 度量）
  - `body`（基准 15pt Regular，`.body` 度量）
  - `caption`（基准 12pt Regular，`.caption1` 度量）
  - `mono`（等宽数字体 `monospacedDigitSystemFont`，用于金额/倒计时防抖动）
- **间距、圆角与层级（`ShellMetrics`）**：
  - 4pt 基准网格：`xs (4)`、`sm (8)`、`md (12)`、`lg (16)`、`xl (24)`、`xxl (32)`
  - 圆角分级：`radiusSm (6)`、`radiusMd (12)`、`radiusLg (16)`、`radiusPill (999)`
  - 阴影分级：`elevationNone`、`elevationCard`、`elevationFloating`
- **运行时主题热切换**：支持 `.system` / `.light` / `.dark` 及品牌主题包切换，内部兼容 iOS 17+ `registerForTraitChanges` 与 iOS 15–16 `traitCollectionDidChange`。

#### 2. 页面与容器基类（`@MainActor` + 自动生命周期安全）

- **`ShellViewController`**：
  - 标准化模板生命周期方法：`setupUI()` -> `setupConstraints()` -> `bindData()`，由底座在 `viewDidLoad()` 按序调用。
  - **内置托管异步任务（`launchTask`）**：提供 `launchTask(key:priority:operation:)` 方法，自动持有任务句柄并在 `deinit` 时统一取消（支持同 `key` 重复触发自动取消前序请求，彻底消除页面销毁后强引用或脏数据回调问题）。
  - **标准状态视图机**：`showState(.loading)`、`showState(.empty(icon:title:action:))`、`showState(.error(ShellError, retry:))`、`showState(.content)`，支持全局自定义占位视图工厂。
  - **键盘避让与导航栏风格**：声明式配置 `navigationBarStyle`（`.standard` / `.transparent` / `.glass` / `.hidden`）及自动安全区处理。
- **`ShellNavigationController`**：统一返回图标、全屏边缘侧滑返回手势（自动处理与 `UIScrollView` 手势冲突）、以及页面间独立导航栏样式平滑过渡。

#### 3. 标准化组件矩阵

所有基础组件均支持无障碍标识（`accessibilityIdentifier`）与简洁链式配置：

| 组件 | 核心能力 |
| --- | --- |
| **`ShellButton`** | 内置 `primary` / `secondary` / `ghost` / `danger` 四种变体；自带 Loading 指示器切换、防连击节流（默认 500ms）与触觉反馈（Haptics） |
| **`ShellCard`** | 内置标准圆角、边框、阴影、内边距、内部垂直/水平 `UIStackView` 容器与按压缩放/高亮反馈 |
| **`ShellLabel`** | 绑定 `ShellFont` 与 `ShellColor` 语义 Token，内置行高（LineHeight）自动对齐与动态字体响应 |
| **`ShellInput`** | 封装标题、输入框、清除按钮、密码显隐切换、字数统计、正则/自定义校验器与错误态红框提示 |
| **`ShellListView<Section, Item>`** | 基于 `UICollectionView` + `UICollectionViewCompositionalLayout` + `UICollectionViewDiffableDataSource` 的强类型泛型列表；内置下拉刷新、上拉分页加载、骨架屏（Skeleton）与自适应高度 Cell |
| **`ShellImageView`** | 零第三方依赖的异步图片组件：基于 `URLSession` + `ImageIO` 按目标尺寸下采样防 OOM，支持内存/磁盘二级缓存、占位图与渐显动画 |
| **`ShellLayout`** | 轻量级 AutoLayout 链式 DSL（如 `card.shell.pinTopAndHorizontal(to: view.safeAreaLayoutGuide, inset: .lg)`），零运行时反射开销 |

#### 4. 内置多语言（`ShellL10n`）

底座内部所有默认文案（如“加载中”、“网络异常，点击重试”、“取消/确定”）均打包在内部多语言束中（默认提供简体中文与英文），并暴露 `ShellL10n.registerOverride(...)` 允许业务 App 覆盖或扩展其他语种。

---

### 3.3 路由与全局交互标准（`CoreShellRouter`）

彻底解耦业务模块间的直接 `import`，同时兼顾 **编译期类型安全** 与 **外部动态链路（DeepLink / Universal Link / Push）**。

#### 1. 双轨路由设计（强类型 + URI 模式匹配）

- **App 内跳转推荐强类型协议 `ShellRoute`**：避免手写路径字符串拼写错误与字典参数强转崩溃：
  ```swift
  public protocol ShellRoute: Sendable {
      static var pathPattern: String { get } // 如 "/user/:id/edit"
      var queryParameters: [String: String] { get }
  }
  ```
- **外部唤起兼容统一 URI 协议**：`app://module/page?id=123&source=push` 或 `https://example.com/user/123`（Universal Link），内部路由匹配树自动解析路径占位符（`:id`）与 Query 参数。
- **确定性注册机制**：严禁在启动期使用 `objc_getClassList` 全量扫描（影响冷启动耗时且对纯 Swift 类型不可靠）。要求各业务模块在 `ShellModule.registerRoutes(to:)` 中显式注册目标页面，支持注册冲突启动期断言告警（仅 `dev` 环境）。

#### 2. 路由拦截器链（Middleware）与降级策略

路由分发前依次经过优先级排序的拦截器链（`ShellRouteInterceptor`），典型场景包括 **登录态守卫（Auth Guard）**、权限校验、灰度开关与页面埋点：

```mermaid
sequenceDiagram
    autonumber
    actor User as 业务调用方
    participant Router as ShellRouter
    participant Auth as AuthGuardInterceptor
    participant Login as LoginViewController
    participant Target as 目标页面 (EditProfileVC)

    User->>Router: open(UserEditRoute(source: "profile"))
    Router->>Auth: intercept(request)
    alt 已登录
        Auth-->>Router: .proceed(request)
        Router->>Target: 实例化并 Push/Present
    else 未登录
        Auth-->>Router: .redirect(LoginRoute, resumeOriginalOnSuccess: true)
        Router->>Login: Present 登录页
        Login-->>Router: 登录成功回调
        Router->>Target: 自动恢复并打开原目标页面
    end
```

- **展示方式与异步结果**：支持 `.push`、`.present`、`.sheet(detents:)`（原生 `UISheetPresentationController`）、`.replace`、`.popToRoot`，并支持 `async` 等待目标页回传结果。
- **404 与 H5 降级**：未匹配到原生页面时，自动回调全局 `fallbackHandler`（可统一降级至内置 WebView 页面或提示版本升级）。

#### 3. 全局交互调度（`ShellHUD`）

业务层无需手动传递 `UIViewController`，底座自动定位当前活跃 `UIWindowScene` 的顶层窗口安全展示：
- `Shell.hud.toast(_:style:duration:)`（支持队列防重叠）
- `Shell.hud.showLoading(_:)` / `Shell.hud.hideLoading()`（引用计数防提前关闭）
- `Shell.hud.alert(title:message:actions:)`
- `Shell.hud.sheet(content:detents:)`

---

### 3.4 网络层标准（`CoreShellNetwork`）

基于 `URLSession` + Swift Concurrency 构建，所有接口严格满足 `Sendable` 约束。

#### 1. 强类型接口与可插拔响应解包

- **`ShellEndpoint`**：声明 `path`、`method`、`query`、`body`（支持 `Encodable` / Multipart 表单）、`headers`、`timeout`、`requiresAuth`、`cachePolicy`。
- **`ShellResponseDecoder`（解耦后端信封）**：默认提供标准信封解包 `{ code: Int, message: String, data: T? }`，同时允许业务在 `ShellConfig` 中注入自定义解码器（例如适配 RESTful HTTP 状态码直接返回裸 JSON 的后端服务）。
- **结构化取消与进度流**：业务侧 `Task.cancel()` 自动联动取消底层 `URLSessionTask`；上传/下载接口提供 `AsyncThrowingStream<ShellTransferProgress, Error>`。

#### 2. 基于 Actor 的 401 Single-Flight Token 刷新机制

当多个并发请求同时遭遇 `401 Unauthorized` 时，通过内部 `actor TokenRefreshCoordinator` 保证全 App 仅触发一次 Refresh Token 请求，其余请求自动挂起等待新 Token 后无感重发：

```mermaid
sequenceDiagram
    autonumber
    participant ReqA as 并发请求 A
    participant ReqB as 并发请求 B
    participant Client as ShellNetworkClient
    participant Coord as TokenRefreshCoordinator (Actor)
    participant Server as 认证服务端

    par 并发发起请求
        ReqA->>Client: request(API.profile)
        ReqB->>Client: request(API.orders)
    end

    Client-->>Client: A 与 B 均收到 HTTP 401
    ReqA->>Coord: refreshIfNeeded(expiredToken)
    ReqB->>Coord: refreshIfNeeded(expiredToken)

    Note over Coord: Actor 串行隔离：仅触发 1 次刷新，挂起 B 等待同一 Task
    Coord->>Server: POST /auth/refresh
    alt 刷新成功
        Server-->>Coord: 返回 newAccessToken
        Coord-->>ReqA: 返回 newAccessToken
        Coord-->>ReqB: 返回 newAccessToken
        par 无感重试 (单次上限防死循环)
            ReqA->>Client: 携带新 Token 重发
            ReqB->>Client: 携带新 Token 重发
        end
    else 刷新失败 (RefreshToken 过期)
        Server-->>Coord: 401 / Refresh Failed
        Coord-->>Client: 广播 SessionExpired 事件 (清理凭证并跳转登录)
        Coord-->>ReqA: 抛出 ShellError.unauthorized
        Coord-->>ReqB: 抛出 ShellError.unauthorized
    end
```

#### 3. 统一错误归一化（`ShellError`）与安全传输

- **标准错误枚举**：`.networkUnavailable`、`.timeout`、`.cancelled`、`.unauthorized`、`.business(code: Int, message: String)`、`.server(statusCode: Int)`、`.decoding(underlying: String)`、`.sslPinningFailed`。
- **安全与拦截器链**：内置 `ShellRequestInterceptor` 支持统一注入设备/版本头、签名防篡改、Auth Token；提供 `ShellTrustEvaluator` 协议支持公钥/证书固定（SSL Pinning）。

---

### 3.5 存储层标准（`CoreShellStorage`）

严格按 **数据敏感度、读写频率与生命周期** 三级隔离，杜绝散落的 `UserDefaults.standard` 调用。

| 存储层级 | 对外 API | 适用场景 | 工程安全保障 |
| --- | --- | --- | --- |
| **L1：普通配置** | `@ShellDefault(key:defaultValue:suite:)` | 用户偏好、非敏感缓存展示、引导标记 | 强制命名空间前缀（如 `user.last_nickname`）；内置线程安全内存写穿缓存（避免每次读取反复 JSON 反序列化）；支持 `AppGroup` 与 Widget 共享 |
| **L2：敏感凭证** | `Shell.keychain`（同步普通凭证 / `async` 生物识别凭证） | AccessToken、RefreshToken、支付密钥 | 明确区分访问控制：普通凭证默认 `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`；**涉及 FaceID/TouchID 的凭证强制使用 `async throws` API（内部使用 `LAContext`）**，严禁通过同步属性包装器阻塞主线程；支持 `kSecAttrAccessGroup` 实现企业多 App SSO |
| **L3：磁盘缓存** | `Shell.cache`（`actor` 异步接口） | 图片、接口离线缓存、临时下载文件 | 支持 TTL 过期与 LRU 容量上限自动淘汰；缓存目录创建时强制设置 `isExcludedFromBackup = true`（防止 iCloud 备份过大导致 App Store 拒审）；自动监听 `UIApplication.didReceiveMemoryWarningNotification` 清理内存层；支持版本 Schema 迁移钩子 |

---

### 3.6 可观测性与研发调试标准（`CoreShellObservability`）

为解决闭源 SDK“黑盒难排查”的问题，底座内置轻量可观测子系统：

- **统一日志门面（`Shell.log`）**：底层封装 Apple `OSLog.Logger`（按子系统与分类标记），强制使用隐私插值规范（Token、手机号等默认 `.private` 脱敏），生产环境按 `ShellConfig.logLevel` 自动过滤。
- **性能与事件钩子（`ShellTelemetryDelegate`）**：对外吐出冷启动各任务耗时、网络请求耗时/错误率、页面首帧耗时等结构化指标，业务侧可一行桥接至企业内部 APM / 埋点平台。
- **研发期调试面板（`ShellDebugPanel`）**：仅当 `environment != .production` 时允许通过摇一摇或悬浮球唤起，支持查看实时网络抓包日志（一键导出 cURL）、动态切换环境、查看/清理 `@ShellDefault` 与缓存、模拟路由跳转。**生产环境下功能硬锁闭**。

---

## 四、业务侧标准接入示例（Swift 6 并发安全版）

新建工程通过 SPM 或脚手架接入 `CoreShell.xcframework` 后，业务侧代码极度精简且天然具备并发安全与可测试性：

```swift
import UIKit
import CoreShell

// 1. 极简入口：无需编写 SceneDelegate，底座内部全自动托管 UIScene 生命周期
@main
final class AppDelegate: ShellAppDelegate {
    override func configureShell() -> ShellConfig {
        ShellConfig(
            appName: "DemoApp",
            environment: .production,
            baseURL: URL(string: "https://api.example.com")!,
            theme: .brand(primary: UIColor(red: 0.086, green: 0.467, blue: 1.0, alpha: 1.0)),
            privacyConsentRequired: true
        )
    }

    override func registerModules(in registry: ShellModuleRegistry) {
        registry.register(UserModule()) // 显式注册路由、启动任务与业务服务
    }

    override func rootViewController() -> UIViewController {
        ShellNavigationController(rootViewController: ProfileViewController())
    }
}

// 2. 强类型路由、模型与接口定义
struct UserEditRoute: ShellRoute {
    static var pathPattern: String { "/user/edit" }
    let source: String
    var queryParameters: [String: String] { ["source": source] }
}

struct UserProfile: Codable, Sendable {
    let id: String
    let nickname: String
    let avatarURL: URL?
}

enum UserAPI: ShellEndpoint {
    case fetchProfile
    var path: String { "/v1/user/profile" }
    var method: ShellHTTPMethod { .get }
    var requiresAuth: Bool { true }
}

// 3. 业务页面开发（@MainActor 隔离、托管异步任务防泄漏、依赖可注入）
@MainActor
final class ProfileViewController: ShellViewController, ShellRoutable {
    static var routePath: String { "/user/profile" }

    @ShellDefault(key: "user.last_nickname", defaultValue: "未登录")
    private var cachedNickname: String

    private let network: any ShellNetworkClient
    private let router: any ShellRouterProtocol

    private let card = ShellCard()
    private let avatarView = ShellImageView(cornerRadius: ShellMetrics.radiusPill)
    private let nameLabel = ShellLabel(style: .title1, color: .textPrimary)
    private let editButton = ShellButton("编辑资料", variant: .primary)

    init(
        network: any ShellNetworkClient = Shell.network,
        router: any ShellRouterProtocol = Shell.router
    ) {
        self.network = network
        self.router = router
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("Unsupported") }

    override func setupUI() {
        title = "个人中心"
        nameLabel.text = cachedNickname

        view.addSubview(card)
        card.addArrangedSubviews([avatarView, nameLabel, editButton])

        editButton.onTap { [weak self] in
            self?.router.open(UserEditRoute(source: "profile"), style: .push)
        }
    }

    override func setupConstraints() {
        avatarView.shell.size(width: 64, height: 64)
        card.shell.pinTopAndHorizontal(to: view.safeAreaLayoutGuide, inset: ShellMetrics.lg)
    }

    override func bindData() {
        showState(.loading)
        // 托管任务：页面销毁或同 key 重入时自动取消底层网络请求，避免强引用与脏刷新
        launchTask(key: "fetch_profile") { [weak self] in
            guard let self else { return }
            do {
                let profile: UserProfile = try await self.network.request(UserAPI.fetchProfile)
                self.cachedNickname = profile.nickname
                self.nameLabel.text = profile.nickname
                self.avatarView.setImage(url: profile.avatarURL)
                self.showState(.content)
            } catch let error as ShellError where error == .cancelled {
                return
            } catch {
                self.showState(.error(ShellError.from(error)) { [weak self] in
                    self?.bindData()
                })
            }
        }
    }
}
```

---

## 五、可测试性与 Mock 规范

底座提供配套的测试辅助能力（可作为独立轻量测试模块 `CoreShellTesting` 或协议默认桩提供），保证业务侧 ViewModel / Controller 逻辑可在无网络、无真机环境下执行快速单元测试：

- **网络 Mock**：实现 `ShellNetworkClient` 协议的 `MockNetworkClient`，支持按 `ShellEndpoint` 预设成功模型、延迟或指定 `ShellError`（如模拟 `401` 触发刷新流程）。
- **存储隔离**：测试时注入 `InMemoryStorage` 与 `InMemoryKeychain`，避免污染宿主机的 `UserDefaults` 与系统 Keychain。
- **路由断言**：注入 `SpyRouter`，记录 `openedRoutes` 序列，直接断言点击按钮是否触发了预期的 `UserEditRoute(source: "profile")`。

```swift
// 单元测试示例（Swift Testing / XCTest 均适用）
@MainActor
func testProfileLoadsAndUpdatesNickname() async throws {
    let mockNetwork = MockNetworkClient()
    mockNetwork.stub(UserAPI.fetchProfile, response: UserProfile(id: "1", nickname: "Alice", avatarURL: nil))
    let spyRouter = SpyRouter()

    let vc = ProfileViewController(network: mockNetwork, router: spyRouter)
    vc.loadViewIfNeeded()
    await vc.waitForTasks()

    #expect(vc.renderedNickname == "Alice")
}
```

---

## 六、闭源工程化构建与分发体系

为避免原始 `.xctemplate` 随 Xcode 升级失效、手动替换 `.xcframework` 易出错的问题，企业级交付采用 **“自动化 CI 构建 + 包管理器分发 + CLI/XcodeGen 脚手架”** 三位一体方案。

### 6.1 自动化构建流水线

```mermaid
flowchart LR
    Src["CoreShell 闭源源码仓"] --> Lint["SwiftLint + Strict Concurrency 检查"]
    Lint --> Test["单元测试 + UI 快照测试"]
    Test --> Archive["xcodebuild archive (iphoneos arm64 + iphonesimulator arm64/x86_64)"]
    Archive --> Pack["xcodebuild -create-xcframework (含 PrivacyInfo.xcprivacy)"]
    Pack --> Sign["Apple Distribution 签名 + 校验"]
    Sign --> Diff["Public API Diff 兼容检查"]
    Diff --> Release["发布产物 (SPM binaryTarget / Podspec / dSYM 归档)"]
```

### 6.2 推荐分发方式（SPM 优先，兼容 CocoaPods）

在企业私有分发仓库中仅暴露二进制清单（无源码）：

```swift
// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CoreShell",
    platforms: [.iOS(.v15)],
    products: [
        .library(name: "CoreShell", targets: ["CoreShell"])
    ],
    targets: [
        .binaryTarget(
            name: "CoreShell",
            url: "https://artifacts.company.internal/ios/CoreShell/2.0.0/CoreShell.xcframework.zip",
            checksum: "<sha256-checksum>"
        )
    ]
)
```

### 6.3 交付目录结构

```text
CoreShell-Release/
├── Package.swift                      # SPM 二进制分发清单（推荐业务侧直接依赖，升级只需改版本号）
├── CoreShell.podspec                  # CocoaPods 兼容分发清单（vendored_frameworks）
├── SDK/
│   ├── CoreShell.xcframework          # 已签名、含 Module Stability 与 PrivacyInfo.xcprivacy 的闭源二进制
│   └── CoreShell-dSYMs.zip            # 符号表归档（仅上传崩溃分析平台，不集成至 App）
├── Scaffolding/
│   ├── project.yml                    # XcodeGen 标准工程模板（禁用 Storyboard、自动配置 UIScene 与 SPM 依赖）
│   ├── Sources/
│   │   ├── AppDelegate.swift          # 预置 ShellAppDelegate 模板
│   │   ├── UserModule.swift           # 预置路由与启动任务注册示例
│   │   └── HomeViewController.swift   # 预置标准化页面模板
│   └── create-app.sh                  # 一键脚手架脚本：输入 AppName/BundleID 自动生成标准 Xcode 工程
└── Templates/                         # 可选：兼容习惯 Xcode UI 新建工程的团队
    ├── CoreShell App.xctemplate/
    └── install-template.sh
```

---

## 七、版本治理与升级规范

1. **语义化版本（SemVer `MAJOR.MINOR.PATCH`）**：
   - `PATCH`：内部 Bug 修复与性能优化，100% 二进制与源码兼容，业务侧无感升级。
   - `MINOR`：新增组件、API 或可选能力，保持向后兼容。
   - `MAJOR`：破坏性 API 变更，必须提前至少 **2 个 Minor 周期** 标记 `@available(*, deprecated, renamed: "...")` 并附带迁移指南。
2. **Public API 门禁**：CI 每次发布前对比上一版本 `.swiftinterface`，若检测到未授权的破坏性符号删除或签名变更，自动阻断发布。
3. **变更日志与灰度验证**：每个版本产出 `CHANGELOG.md`，先在内部标杆示范 App（Canary App）完成冒烟测试后再推送全公司业务线。

---

## 八、附录：初版到新版核心演进对照

| 关注点 | 初版方案 | 优化后新版方案（v2.0） | 核心工程收益 |
| --- | --- | --- | --- |
| **生命周期** | 移除 `SceneDelegate`，仅留 `AppDelegate` | 业务侧依然零 `SceneDelegate`，由底座内部托管 `ShellSceneDelegate` | 彻底规避 iOS 18+ 废弃警告，完整保留 Universal Link 与系统多窗口能力 |
| **闭源打包** | 5 个子模块聚合导出 `CoreShell` | 单一合并 `CoreShell.xcframework` + Module Stability + 隐私清单 + 代码签名 | 规避 `@_exported import` 稳定性风险，直接满足 App Store 审核要求 |
| **启动编排** | `critical` / `deferred` 两级 | 引入 `preConsent` / `postConsent` 合规门禁 + DAG 依赖 + 超时监控 | 天然满足国内 PIPL 与 GDPR 隐私合规，启动性能可观测 |
| **架构解耦与测试** | 全静态单例调用 | 协议化接口 + `ShellContainer` 服务容器 + 便捷门面 `Shell.*` | 保持调用简洁的同时，业务代码 100% 可单测、可 Mock |
| **UI 并发与能力** | 裸 `Task` 存在泄漏风险；固定字号 | `@MainActor` + 托管 `launchTask` 自动取消；`UIFontMetrics` 动态字体；Diffable 列表 + 下采样 `ShellImageView` | 消除页面销毁后内存泄漏与 OOM，符合现代 UIKit 最佳实践 |
| **路由机制** | 字符串路径 + 弱类型字典 | 强类型 `ShellRoute` + URI 双轨 + 拦截器链（Auth Guard 自动续跳）+ 显式注册 | 编译期拦截传参错误，覆盖登录拦截、DeepLink 与 H5 降级 |
| **网络刷新** | 概念性描述 401 重试 | `actor TokenRefreshCoordinator` 单飞刷新 + 可插拔 `ShellResponseDecoder` + 取消联动 | 根治并发 401 风暴与死循环重试，兼容多业务线异构后端 |
| **存储安全** | `@ShellKeychain` 同步支持生物识别 | 拆分普通凭证与 `async` 生物识别接口；写穿缓存；强制 `isExcludedFromBackup` | 避免 FaceID 阻塞主线程与 iCloud 备份拒审风险 |
| **工程交付** | 裸 `.xcframework` + `.xctemplate` | 增加 `CoreShellObservability`；升级为 SPM/CocoaPods + XcodeGen 脚手架 + CI 流水线 | 存量 App 一行版本升级，研发期排障高效可控 |
