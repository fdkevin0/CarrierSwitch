# Architecture

## 目录

| 路径 | 职责 |
| --- | --- |
| `CarrierSwitch/App/` | 原生 SwiftUI 界面（`NavigationStack` / `Form` / `List` / `ContentUnavailableView` / `ShareLink`）、App 入口与独立的 `#if DEBUG` 测试夹具 `UITestHarness` |
| `CarrierSwitch/Shared/` | App 与 `CarrierSwitchUITests` 共享的无障碍标识符与启动环境契约（`AccessibilityID`、`UITestLaunch`） |
| `CarrierSwitch/Model/CarrierSwitchModel.swift` | `@Observable @MainActor` 状态机、串行 `CarrierEngineActor`、单一真相目标定义与本地化文案格式化 |
| `CarrierSwitch/Engine/CarrierEngine.swift` | 纯 Swift POSIX 符号链接事务引擎（`DirectoryMode`、`CarrierSlot`、检查、切换、回滚、恢复、删备份、目录权限与锁前探测） |
| `CarrierSwitch/Engine/CarrierTelephony.{h,m}` | CoreTelephony 私有订阅/描述符探测，查当前蜂窝数据槽位 |
| `CarrierSwitch/Localizable.xcstrings` | `en` / `zh-Hans` / `zh-Hant` 字符串目录 |
| `Packages/WQAccess/` | 独立本地 Swift Package，封装精简后的 WQ Files 沙盒授权原语（`worse_query` + `hotd0g`）与日志 |
| `Tests/EngineTests/` | 基于 Swift Testing 的 iOS Simulator 单元测试（`CarrierEngineTests`、`CarrierSwitchModelTests`、共享 `TestWorkspace`） |
| `Tests/UITests/` | 通过结构化启动环境驱动真实 `CarrierEngine` 的多语言端到端 XCUITest |
| `Tests/TestPlans/` | Xcode Test Plans（`Unit.xctestplan`、`Full.xctestplan`） |

## 读写与并发模型

- 所有文件系统和 CoreTelephony 操作都通过 `CarrierEngineActor` 串行执行，消除读写竞态；前台刷新进行中收到的用户写操作会等待刷新完成再执行。
- 读取调用 `CarrierEngine.inspect`（卡 1 / 卡 2）与 `DataSlotDetection.system()`，全程只读。
- 写操作通过统一的 `CarrierEngine.mutate` 事务模板执行：按需临时解锁 `BundleLinks` → 持 `dirfd` 执行符号链接操作 → 失败恢复原模式 → 成功设置目标权限（首次锁 `0555` 前执行 `chmod` 探测）→ 返回最新 `WorkspaceStatus` 与结构化 `EngineError` / `EngineWarning`。
- `CarrierSwitchModel` 使用 iOS 17 原生 `@Observable`，不引入视图层颜色类型，诊断状态通过语义 `DiagnosticRow.Tone` 交由视图映射。

## 切换不变量

1. `canSwitch(to:)` 要求：文件访问就绪、所选链接是符号链接、目标不同于当前生效配置、当前无进行中的读写。目录已锁定（`0555`）时允许直接发起切换，事务引擎自动临时解锁并在完成后重新锁定。
2. 先在目录内创建新的临时符号链接，再以 `RENAME_EXCL` 备份原链接并启用新链接，最后回读校验；任一步失败都按 inode/dev 身份校验回滚。
3. 回读通过后清理该卡更早的自动备份，仅留最新一份；手工备份不动，清理失败只记结构化警告。
4. 引擎只接受 `CarrierSlot.allCases` 对应的 `Carrier1Bundle.bundle` / `Carrier2Bundle.bundle`，所有权限位集中定义在 `DirectoryMode`，目标路径匹配从 `CarrierTarget.spec.paths` 单一真相派生。

## 访问层

`Packages/WQAccess` 作为本地 Swift Package 隔离编译，仅保留 `worse_query` + `hotd0g` 沙盒授权原语与访问日志，遵循 GPL-3.0-or-later，详见 `THIRD_PARTY_NOTICES.md` 与 `Packages/WQAccess/UPSTREAM.md`。

## 测试边界

- `./Scripts/test.sh unit`：运行 `Packages/WQAccess` Swift Testing 包测试 + `Unit.xctestplan`（iOS Simulator 单元测试，覆盖真实 `#if os(iOS)` 路径）。
- `./Scripts/test.sh all`：运行 `Packages/WQAccess` 包测试 + `Full.xctestplan`（iOS Simulator 单元测试 + 英文 / 简体中文双语端到端 UI 测试）。
- `.github/workflows/ci.yml`：每次 push / PR 自动执行 `./Scripts/test.sh all` 与通用 arm64 Release 构建。
