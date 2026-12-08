# CoreShell Official SPM Adapters（纯 SwiftPM · 按需引入 · 统一版本锁定）

`CoreShell` 根包（`Package.swift`）始终保持 **0 外部第三方依赖**。所有国内主流三方 SDK 均以独立 Swift Package 的形式位于 `Adapters/` 目录，并由 [`sdk-versions.json`](./sdk-versions.json) 统一锁定官方兼容版本。

## 版本锁定矩阵

| 独立 SPM 子包 | 分发方式 | 锁定版本 | 提供能力 |
| --- | --- | --- | --- |
| `Adapters/CoreShellSensors` | 官方 SPM (`sensorsdata/sa-sdk-ios-spm`) | `5.0.12` (`exact`) | `ShellAnalyticsProvider` |
| `Adapters/CoreShellUMeng` | 官方 SPM (`umeng/umcommon-ios-spm`) | `7.7.0` (`exact`) | `ShellAnalyticsProvider` |
| `Adapters/CoreShellJPush` | 官方 SPM (`jpush/jcore-sdk` + `jpush/jpush-sdk`) | `5.6.0` + `6.3.0` (`exact`) | `ShellPushProvider` |
| `Adapters/CoreShellWeChat` | 官方 `.xcframework` `binaryTarget` | `2.1.0` | `ShellPayProvider` / `ShellAuthProvider` / `ShellShareProvider` |
| `Adapters/CoreShellAlipay` | 官方 `.xcframework` `binaryTarget` | `15.8.17` | `ShellPayProvider` |
| `Adapters/CoreShellOneClickAuth` | 官方 `.xcframework` `binaryTarget` | `3.2.0` | `ShellAuthProvider` |

## 宿主按需接入方式（XcodeGen / SwiftPM）

### 1. 默认零依赖接入（不引入任何三方 SDK）
宿主仅添加根包 `CoreShell` 即可，不会触发任何三方仓库下载。

### 2. 按需挂载官方 SPM 子包（以神策 + 极光为例）
```yaml
packages:
  CoreShell:
    path: ../../CoreShell
  CoreShellSensors:
    path: ../../CoreShell/Adapters/CoreShellSensors
  CoreShellJPush:
    path: ../../CoreShell/Adapters/CoreShellJPush
```

### 3. 挂载官方二进制 `.xcframework` 子包（微信 / 支付宝 / 一键登录）
支持两种方式（任选其一，无需修改 `Package.swift`）：
- **本地厂商目录**：将对应锁定版本的官方 `.xcframework` 放入 `Adapters/<AdapterName>/Vendor/<SDK>.xcframework`；
- **企业制品库环境变量**：设置 `CORESHELL_<SDK>_XCFRAMEWORK_URL` 与 `CORESHELL_<SDK>_XCFRAMEWORK_CHECKSUM`（SHA-256），SPM 自动以 `.binaryTarget(url:checksum:)` 校验下载。

## 校验所有子包与版本清单一致性

```bash
./Scripts/verify-adapters.sh
```
