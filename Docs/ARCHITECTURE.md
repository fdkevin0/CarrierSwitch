# Architecture

## 目录

| 路径 | 职责 |
| --- | --- |
| `CarrierSwitch/App/` | 原生 SwiftUI 界面（`NavigationStack` / `Form` / `List` / `ContentUnavailableView` / `ShareLink`）、视图辅助扩展 `ViewHelpers`、App 入口与独立的 `#if DEBUG` 测试夹具 `UITestHarness` |
| `CarrierSwitch/Shared/` | App 与 `CarrierSwitchUITests` 共享的无障碍标识符与启动环境契约（`AccessibilityID`、`UITestLaunch`） |
| `CarrierSwitch/Model/CarrierSwitchModel.swift` | `@Observable @MainActor` 状态机（`Activity`、`slotDetection`、串行执行调度、`AccessSnapshot` 离主线程采集、目标元数据定义与诊断导出） |
| `CarrierSwitch/Model/EnginePresentation.swift` | 领域模型与状态到 `Localizable.xcstrings` 文案、确认提示与诊断行（`diagnosticRows`）的呈现映射 |
| `CarrierSwitch/Engine/CarrierEngine.swift` | 纯 Swift POSIX 符号链接事务引擎（值类型 `POSIXPath`、`DirectoryMode`、强类型 `CarrierSlot`、`DirectoryAccess`、`LinkState`、`ResolvedTarget`、`BackupNaming`、实例绑定目录的检查/原子替换/恢复/回滚/删备份与目录权限管理） |
| `CarrierSwitch/Engine/CarrierTelephony.{h,m}` | 极简 Objective-C 桥接层，仅封装需要 ObjC Runtime / `@try/@catch` 的 CoreTelephony 私有订阅与描述符查询；纯 16 位十六进制 Service ID 解析留在 Swift 侧 |
| `CarrierSwitch/Localizable.xcstrings` | `en` / `zh-Hans` / `zh-Hant` 字符串目录 |
| `Packages/WQAccess/` | 独立本地 Swift Package，封装精简后的 WQ Files 沙盒授权原语（`worse_query` + `hotd0g`）与访问日志 |
| `Tests/EngineTests/` | 基于 Swift Testing 的 iOS Simulator 单元测试（`CarrierEngineTests`、`CarrierSwitchModelTests`、共享 `TestWorkspace`） |
| `Tests/UITests/` | 通过结构化启动环境驱动真实 `CarrierEngine` 的端到端 XCUITest |
| `Tests/TestPlans/` | Xcode Test Plans（`Unit.xctestplan`、`Full.xctestplan`，English 配置） |

## 读写与并发模型

- 路径规范化与合法性校验在边界值类型 `POSIXPath` 构造时一次性完成，权限位掩码与八进制格式化收口在 `DirectoryMode` 值类型中，`CarrierEngine` 实例绑定 `directory: POSIXPath`，读写全程复用 `dirfd`（`fstatat` / `readlinkat` / `renameatx_np` / `unlinkat`）。
- 所有文件系统、CoreTelephony 与 `WQAccess` 探测/重置操作都通过模型内部的串行 actor 执行，主线程视图渲染不直接触发同步 I/O 或 `wq_*` 查询。
- 前台刷新进行中收到的用户写操作会锁定发起时的 `CarrierSlot`，等待刷新完成后在同一槽位执行，避免自动选卡导致槽位漂移。
- `CarrierSwitchModel` 使用 iOS 17 原生 `@Observable` 与互斥 `Activity` 状态机；自动选卡状态仅存原始 `slotDetection`，显示文案实时从当前 `statusBySlot` 派生，切换运营商后自动保持最新；所有失败与警告通过统一 `model.alert` 通道呈现。

## 切换不变量

1. `canSwitch(to:)` 要求：文件访问就绪、所选链接是符号链接、目标不同于当前生效配置、当前 `activity == .idle`。目录已锁定（`0555`）时允许直接发起切换，事务引擎自动临时解锁并在完成后重新锁定。
2. 先在目录内创建新的临时符号链接，再以 `RENAME_EXCL` 备份原链接并启用新链接，最后通过 `readlinkat(dirfd, ...)` 回读校验；任一步失败都按 inode/dev 身份校验回滚。
3. 回读通过后清理该卡更早的自动备份，仅留最新一份；手工备份不动，清理失败只记结构化警告。
4. 引擎接口直接接受强类型 `CarrierSlot`、`POSIXPath` 与 `DirectoryMode`，备份命名与分类统一收口在 `BackupNaming`，目标路径匹配从 `CarrierTarget.metadata.paths` 派生。

## 访问层

`Packages/WQAccess` 作为本地 Swift Package 隔离编译，仅保留 `worse_query` + `hotd0g` 沙盒授权原语与访问日志，`wq_clear_grants` 释放已持有的沙盒扩展句柄，`wq_hotdog_reset` 清理内存连接、inode 缓存与持久化 carrier 书签。遵循 GPL-3.0-or-later，详见 `THIRD_PARTY_NOTICES.md` 与 `Packages/WQAccess/UPSTREAM.md`。

## 代码规范与测试边界

- `./Scripts/format.sh` / `./Scripts/format.sh --check`：基于 Swift 6 工具链内置 `swift format` 与仓库根目录 `.swift-format` 强制执行标准格式与 lint（禁用分号、单行多声明、强制解包等）。
- `./Scripts/test.sh unit`：运行 `Packages/WQAccess` Swift Testing 包测试 + `Unit.xctestplan`（iOS Simulator 单元测试，覆盖真实 `#if os(iOS)` 路径）。
- `./Scripts/test.sh all`：运行 `Packages/WQAccess` 包测试 + `Full.xctestplan`（iOS Simulator 单元测试 + 端到端 UI 冒烟测试）。
- `.github/workflows/ci.yml`：每次 push / PR 自动执行 `./Scripts/format.sh --check`、`./Scripts/test.sh all` 与通用 arm64 Release 构建。
