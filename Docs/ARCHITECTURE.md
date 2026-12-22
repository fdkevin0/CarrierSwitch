# Architecture

## 目录

| 路径 | 职责 |
| --- | --- |
| `CarrierSwitch/App/ContentView.swift` | 原生 SwiftUI `Form` 主界面：卡槽、状态、目标选择、目录权限、备份与诊断入口 |
| `CarrierSwitch/Model/CarrierSwitchModel.swift` | `@MainActor` 状态容器、串行 `CarrierEngineActor`、目标定义、本地化文案格式化 |
| `CarrierSwitch/Localizable.xcstrings` | `en` / `zh-Hans` / `zh-Hant` 字符串目录 |
| `CarrierSwitch/Engine/CarrierEngine.swift` | 纯 Swift POSIX 符号链接事务引擎（检查、切换、回滚、恢复、删备份、目录权限） |
| `CarrierSwitch/Engine/CarrierTelephony.{h,m}` | CoreTelephony 私有订阅/描述符探测，查当前蜂窝数据槽位 |
| `Vendor/WQAccess/` | 精简后的 WQ Files 沙盒授权原语（仅保留 `worse_query` + `hotd0g` grant 与日志） |
| `Tests/EngineTests/` | 真实符号链接/目录权限的 macOS `CarrierSwitchTests` 单元测试（XCTest） |
| `Tests/UITests/` | 挂载临时目录运行真实 `CarrierEngine` 的 SwiftUI XCUITest |

## 读写与并发模型

- 所有文件系统和 CoreTelephony 操作都通过 `CarrierEngineActor` 串行执行，彻底消除读写竞态。
- 读取调用 `CSInspectWorkspace`（卡1/卡2）与 `CSDetectActiveDataSlot()`，全程只读。
- 写操作通过统一的 `CSRunDirectoryMutation` 事务模板执行：按需解锁 `BundleLinks` → 持 `dirfd` 执行符号链接操作 → 失败恢复原模式 → 成功设置目标权限 → 返回最新状态与结构化 `CSErrorCode` / `CSOperationWarning`。

## 切换不变量

1. `canSwitch` 要求：文件访问就绪、所选链接是符号链接、当前目标不是待切目标、目录未锁定（`(mode & 0222) != 0`）、当前无进行中的读写。
2. 先在目录内创建新的临时符号链接，再以 `RENAME_EXCL` 备份原链接并启用新链接，最后回读校验；任一步失败都按身份校验回滚。
3. 回读通过后清理该卡更早的自动备份，仅留最新一份；手工备份不动，清理失败只记结构化警告。
4. 引擎只接受 `Carrier1Bundle.bundle` 和 `Carrier2Bundle.bundle`，只返回错误码，所有面向用户的文案由 Swift 层统一格式化。

## 目标解析

候选路径按 iOS 版本差异排序：

- CMCC：`46000` → `CMCC_cn.bundle`
- CMHK：`45412` → `CMCC_hk.bundle`
- CTM：`45501` → `CTM_mo.bundle`
- NonPublic：`NonPublicNetwork.bundle`

当 `/System/Library/Carrier Bundles/iPhone` 不可读时，保留候选顺序写入并在警告中标明 `CSWarningUnverifiedTarget`。

## 访问层

`Vendor/WQAccess` 仅保留 `worse_query` + `hotd0g` 沙盒授权原语与访问日志（移除上游未使用的 LaunchServices 解析器、SQLite 家族锁、扫描器与文件管理器模块），遵循 GPL-3.0-or-later，详见 `THIRD_PARTY_NOTICES.md`。

## 测试边界

- 单元测试（`xcodebuild test -scheme CarrierSwitchTests -destination 'platform=macOS'`）同时覆盖 `CarrierEngine`（真实符号链接、目录权限、候选解析、自动清理、删备份、CoreTelephony 烟雾测试）与 `CarrierSwitchModel`（自动识别数据卡、目录锁、切换/恢复、备份清理与权限缺失状态机）。
- XCUITest（`Tests/UITests/CarrierSwitchUITests.swift`）在 `#if DEBUG` 下为 App 注入临时目录里的真实符号链接夹具，聚焦核心端到端 UI 接线验证。
