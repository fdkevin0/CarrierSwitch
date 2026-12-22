# Architecture

## 目录

| 路径 | 职责 |
| --- | --- |
| `CarrierSwitch/App/` | 原生 SwiftUI 界面（`NavigationStack` / `Form` / `List`）、App 入口与 `#if DEBUG` UI 测试夹具 |
| `CarrierSwitch/Model/CarrierSwitchModel.swift` | `@MainActor` 状态容器、串行 `CarrierEngineActor`、目标定义、本地化文案格式化 |
| `CarrierSwitch/Engine/CarrierEngine.swift` | 纯 Swift POSIX 符号链接事务引擎（检查、切换、回滚、恢复、删备份、目录权限与锁前探测） |
| `CarrierSwitch/Engine/CarrierTelephony.{h,m}` | CoreTelephony 私有订阅/描述符探测，查当前蜂窝数据槽位 |
| `CarrierSwitch/Localizable.xcstrings` | `en` / `zh-Hans` / `zh-Hant` 字符串目录 |
| `Packages/WQAccess/` | 独立本地 Swift Package，封装精简后的 WQ Files 沙盒授权原语（`worse_query` + `hotd0g`）与日志 |
| `Tests/EngineTests/` | macOS `CarrierSwitchTests` 单元测试（`CarrierEngineTests` + `CarrierSwitchModelTests`） |
| `Tests/UITests/` | 挂载临时目录运行真实 `CarrierEngine` 的核心端到端 XCUITest |

## 读写与并发模型

- 所有文件系统和 CoreTelephony 操作都通过 `CarrierEngineActor` 串行执行，彻底消除读写竞态；前台刷新进行中收到的用户写操作会等待刷新完成再执行，避免误丢点击。
- 读取调用 `CarrierEngine.inspect`（卡 1 / 卡 2）与 `DataSlotDetection.system()`，全程只读。
- 写操作通过统一的 `CarrierEngine.mutate` 事务模板执行：按需解锁 `BundleLinks` → 持 `dirfd` 执行符号链接操作 → 失败恢复原模式 → 成功设置目标权限（首次锁 `0555` 前执行 `chmod` 探测）→ 返回最新 `WorkspaceStatus` 与结构化 `EngineError` / `EngineWarning`。

## 切换不变量

1. `canSwitch` 要求：文件访问就绪、所选链接是符号链接、当前目标不是待切目标、目录未锁定（`(mode & 0222) != 0`）、当前无进行中的读写。
2. 先在目录内创建新的临时符号链接，再以 `RENAME_EXCL` 备份原链接并启用新链接，最后回读校验；任一步失败都按 inode/dev 身份校验回滚。
3. 回读通过后清理该卡更早的自动备份，仅留最新一份；手工备份不动，清理失败只记结构化警告。
4. 引擎只接受 `Carrier1Bundle.bundle` 和 `Carrier2Bundle.bundle`，只返回结构化错误码，所有面向用户的本地化文案由 `CarrierSwitchModel` 统一格式化。

## 目标解析

候选路径按 iOS 版本差异排序：

- CMCC：`46000` → `CMCC_cn.bundle`
- CMHK：`45412` → `CMCC_hk.bundle`
- CTM：`45501` → `CTM_mo.bundle`
- NonPublic：`NonPublicNetwork.bundle`

当 `/System/Library/Carrier Bundles/iPhone` 不可读时，保留候选顺序写入并在警告中标明 `EngineWarning.unverifiedTarget`。

## 访问层

`Packages/WQAccess` 作为本地 Swift Package 隔离编译，仅保留 `worse_query` + `hotd0g` 沙盒授权原语与访问日志（移除上游未使用的文件管理器、LaunchServices 解析器、SQLite 锁与扫描器模块），遵循 GPL-3.0-or-later，详见 `THIRD_PARTY_NOTICES.md` 与 `Packages/WQAccess/UPSTREAM.md`。

## 测试边界

- `swift test --package-path Packages/WQAccess`：验证本地包模块导入、路径规范化与基线状态。
- `xcodebuild test -scheme CarrierSwitchTests -destination 'platform=macOS'`：覆盖 `CarrierEngine`（真实符号链接、目录权限、候选解析、自动清理、删备份）与 `CarrierSwitchModel`（自动识别数据卡、目录锁、切换/恢复、备份清理与权限缺失状态机）。
- `Tests/UITests/CarrierSwitchUITests.swift`：通过 `CarrierSwitchApp` 的 `#if DEBUG` 夹具验证核心原生控件端到端接线。
