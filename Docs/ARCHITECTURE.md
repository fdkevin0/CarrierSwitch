# Architecture

## 目录

| 路径 | 职责 |
| --- | --- |
| `CarrierSwitch/App/` | 原生 SwiftUI 界面（`NavigationStack` / `Form` / `List` / `ContentUnavailableView` / `ShareLink`）、视图辅助扩展 `ViewHelpers`、App 入口与独立的 `#if DEBUG` 测试夹具 `UITestHarness` |
| `CarrierSwitch/Shared/` | App 与 `CarrierSwitchUITests` 共享的无障碍标识符与启动环境契约（`AccessibilityID`、`UITestLaunch`） |
| `CarrierSwitch/Localizable.xcstrings` | App UI 层 `en` / `zh-Hans` / `zh-Hant` 语义化 Key 字符串目录 |
| `Packages/CarrierSwitchCore/` | 核心本地 Swift Package，包含 `CarrierTelephony`（极简 ObjC CoreTelephony 私有订阅与描述符查询模块，无需 bridging header）、`CarrierSwitchCore`（`EngineTypes`、`CarrierEngine`、`CarrierSwitchModel`、`EnginePresentation` 与核心 `Resources/Localizable.xcstrings`）及全部 26 项 Swift Testing `@Test`（36 个用例，`CarrierEngineTests`、`CarrierSwitchModelTests`、`WQAccessTests`、共享 `TestWorkspace`） |
| `Packages/WQAccess/` | 独立本地 Swift Package，封装精简后的 WQ Files 沙盒授权原语（`worse_query` + `hotd0g`）与访问日志 |
| `Tests/UITests/` | 通过结构化启动环境驱动真实 `CarrierEngine` 的端到端 XCUITest |
| `Tests/Scripts/` | Python 单元测试（`test_verify_ipa.py`，自包含 Mach-O/DER 夹具验证 `Scripts/verify_ipa.py`） |
| `Tests/TestPlans/` | Xcode Test Plans（`Unit.xctestplan`、`Full.xctestplan`，English 配置） |
| `Scripts/` | 格式化与 lint（`format.sh`）、统一测试入口（`test.sh`）、双平台打包脚本（`build_ipa.sh`）、独立 Mach-O/DER 校验器（`verify_ipa.py`）与 CI 辅助脚本（`ci/`） |

## 读写与并发模型

- 路径规范化与合法性校验在边界值类型 `POSIXPath` 构造时一次性完成，权限位掩码与八进制格式化收口在 `DirectoryMode` 值类型中，`CarrierEngine` 实例绑定 `directory: POSIXPath` 与可注入的 `AccessGrant` seam；POSIX 原语全部返回显式 `Result<T, Int32>` 而非依赖全局 `errno`，读写与权限更新全程复用单个 `dirfd`（`fstat` / `fdopendir` / `fstatat` / `readlinkat` / `renameatx_np` / `unlinkat` / `fchmod`）。
- 所有文件系统、CoreTelephony 与 `WQAccess` 探测/重置操作都通过模型内部的串行 actor 执行，主线程视图渲染不直接触发同步 I/O 或 `wq_*` 查询；写操作结束后同步重检两个槽位，保持跨槽位状态一致。
- 前台刷新进行中收到的用户写操作会锁定发起时的 `CarrierSlot`，等待刷新完成后在同一槽位执行，避免自动选卡导致槽位漂移。
- `CarrierSwitchModel` 使用 iOS 17 原生 `@Observable` 与互斥 `Activity` 状态机；自动选卡状态仅存原始 `slotDetection`，显示文案实时从当前 `statusBySlot` 派生，切换运营商后自动保持最新；所有失败与警告通过统一 `model.alert` 通道呈现。

## 切换不变量

1. `canSwitch(to:)` 要求：文件访问就绪、所选链接是符号链接、目标不同于当前生效配置、当前 `activity == .idle`。目录已锁定（`0555`）时允许直接发起切换，事务引擎自动临时解锁并在完成后重新锁定。
2. 先在目录内创建新的临时符号链接，再以 `RENAME_EXCL` 备份原链接并启用新链接，最后通过 `readlinkat(dirfd, ...)` 回读校验；任一步失败都按 inode/dev 身份校验回滚。
3. 回读通过后清理该卡更早的自动备份，仅留最新一份；手工备份不动，清理失败只记结构化警告。
4. 引擎接口直接接受强类型 `CarrierSlot`、`POSIXPath` 与 `DirectoryMode`，并返回操作专属的 `EngineOutcome<SwitchSuccess / RestoreSuccess / DirectoryMode / DeleteSuccess>`；备份命名与分类统一收口在 `BackupNaming`，目标路径匹配从 `CarrierTarget.defaultPaths` 派生。

## 访问层

`Packages/WQAccess` 作为本地 Swift Package 隔离编译，仅保留 `worse_query` + `hotd0g` 沙盒授权原语与访问日志，`wq_clear_grants` 释放已持有的沙盒扩展句柄，`wq_hotdog_reset` 清理内存连接、inode 缓存与持久化 carrier 书签。遵循 GPL-3.0-or-later，详见 `THIRD_PARTY_NOTICES.md` 与 `Packages/WQAccess/UPSTREAM.md`。

## 代码规范、测试与 CI / 发布架构

- `./Scripts/format.sh` / `./Scripts/format.sh --check`：基于 Swift 6 工具链内置 `swift format` 与仓库根目录 `.swift-format` 强制执行标准格式与严格 lint（覆盖 `CarrierSwitch/`、`Tests/`、`Packages/CarrierSwitchCore/` 与 `Packages/WQAccess/Package.swift`）。
- `./Scripts/test.sh` 统一测试入口（详见 [VERIFICATION.md](../VERIFICATION.md)）：
  - `unit`：通过 `swift test --package-path Packages/CarrierSwitchCore` 运行全部 26 项 Swift Testing `@Test`（36 个用例，<0.1s），覆盖 `CarrierEngine`、`CarrierSwitchModel`、`CarrierTelephony` 与 `WQAccess`。
  - `sim-unit`：运行 `Unit.xctestplan`（iOS Simulator 上的 `CarrierSwitchCoreTests`，覆盖 `#if os(iOS)` 路径）。
  - `ui`：运行 `Full.xctestplan` 中仅 `CarrierSwitchUITests` 的端到端 UI 测试。
  - `all`：运行 `Full.xctestplan`（iOS Simulator 完整执行 `CarrierSwitchCoreTests` + `CarrierSwitchUITests`）。
- 双 OS 打包与独立校验：
  - `./Scripts/build_ipa.sh`：macOS 下原生构建 arm64 Release 并使用 `codesign` 签名与 `--verify --deep --strict` 校验；Linux 下通过 `--app-path` / `PREBUILT_APP_PATH` 接收预构建 `.app`，使用 `rcodesign` 与 `python3 plistlib` 完成三变体打包；两端最终统一调用 `Scripts/verify_ipa.py`。
  - `Scripts/verify_ipa.py`（配套单元测试 `Tests/Scripts/test_verify_ipa.py`）：仅依赖 Python 3 标准库，独立验证 Mach-O / `LC_CODE_SIGNATURE`、CodeDirectory 页哈希、XML 与 CoreEntitlements ASN.1 DER 规范编码及 `CodeResources` 完整性。
- `.github/workflows/ci.yml`：分层 CI——Tier 1 快速门禁（`fast-gate`）在 `ubuntu-24.04-arm` 上通过版本锁定的 `iDroid`/`ikernel` + SquashFS/OverlayFS 与 Xcode 27.3 执行格式检查、`test_verify_ipa.py`、`./Scripts/test.sh unit`、arm64 Release 编译及 Linux 侧 `build_ipa.sh` + `verify_ipa.py`；Tier 2 完整 iOS 模拟器 E2E（`simulator-e2e`）在 `xcode-27` 上于 `main` 推送、nightly 定时或 `run-ui-tests` 标签触发。
- `.github/workflows/release.yml`：零信任最小权限 SLSA Build L2 分离发布——`build-and-verify`（`contents: read`，`xcode-27`）完成测试、打包与 `SHA256SUMS.txt` 生成；`attest-and-publish`（`contents: write`、`id-token: write`、`attestations: write`）校验摘要、通过 `actions/attest-build-provenance` 生成构建来源证明并发布 GitHub Release。
