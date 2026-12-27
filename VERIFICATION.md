# Verification

## 自动化验证矩阵

统一入口为 [`Scripts/test.sh`](Scripts/test.sh)，并在 [`.github/workflows/ci.yml`](.github/workflows/ci.yml) 中分层执行：

```bash
# Swift 格式与严格 lint 检查
./Scripts/format.sh --check

# Tier 1：本地 SwiftPM 核心单元测试（26 项 @Test / 36 个用例，<0.1s）
./Scripts/test.sh unit

# Tier 1：独立 IPA 加密校验器单元测试（20 项 Mach-O/DER 夹具用例）
python3 -m unittest Tests/Scripts/test_verify_ipa.py

# Tier 1：iOS Simulator 单元测试（Unit.xctestplan -> CarrierSwitchCoreTests）
./Scripts/test.sh sim-unit

# Tier 2：仅运行 iOS Simulator 端到端 UI 测试（CarrierSwitchUITests）
./Scripts/test.sh ui

# Tier 2：iOS Simulator 全量验证（Full.xctestplan -> CarrierSwitchCoreTests + CarrierSwitchUITests）
./Scripts/test.sh all

# 打包并校验三套 arm64 发行产物（macOS 原生构建 + codesign；Linux 传入 --app-path 使用 rcodesign + plistlib）
./Scripts/build_ipa.sh
```

| 层级 | Test Plan / 命令 | 覆盖范围 |
| --- | --- | --- |
| Tier 1 — 核心包单元测试 | `./Scripts/test.sh unit`（`swift test --package-path Packages/CarrierSwitchCore`） | 26 项 Swift Testing `@Test`（36 个用例，<0.1s）：真实符号链接读写与回滚、锁前探测、自动解锁切换、按卡隔离、自动清理与手动备份保护、参数化非法输入校验、`BackupRecord` v2 反序列化兼容、`CarrierTelephony` 描述符遍历，以及 `WQAccess` 路径规范化与缓存重置 |
| Tier 1 — 校验器单元测试 | `python3 -m unittest Tests/Scripts/test_verify_ipa.py` | 20 项自包含 Mach-O/DER 夹具测试：覆盖 Fat/Thin Mach-O、CodeDirectory 页哈希、`CodeResources` 密封校验、XML/DER Entitlements 规范编码与三变体防篡改 |
| Tier 1 — Simulator 单元测试 | `./Scripts/test.sh sim-unit`（`Unit.xctestplan`，`CarrierSwitchCoreTests`） | 在 iOS Simulator 中运行核心单元测试，覆盖真实 `#if os(iOS)` 路径 |
| Tier 2 — 端到端 UI 测试 | `./Scripts/test.sh ui` / `./Scripts/test.sh all`（`Full.xctestplan`，iOS Simulator） | Ready 全链路（数据卡自动识别与切回、清理旧自动备份、左滑删除手动备份、点击恢复、锁定态切换与手动锁开关）、无权限 `ContentUnavailableView` 与诊断页 `ShareLink` / 重置缓存 |
| Release 产物打包与独立校验 | `./Scripts/build_ipa.sh` + `Scripts/verify_ipa.py` | 双 OS 打包（macOS 使用 `codesign` 与 `--verify --deep --strict`，Linux 通过 `--app-path` 使用 `rcodesign` + `python3 plistlib`）；两端统一由 `Scripts/verify_ipa.py` 独立验证 arm64 Mach-O、CodeDirectory、CoreEntitlements DER 与 `CodeResources` 完整性 |

## 分层 CI 与 SLSA Build L2 发布

- **分层 CI（[`.github/workflows/ci.yml`](.github/workflows/ci.yml)）**：
  - **Tier 1 快速门禁（`fast-gate`）**：每次 push / PR 运行在 `ubuntu-24.04-arm`，通过版本锁定的 `iDroid`/`ikernel` + SquashFS/OverlayFS 与 Xcode 27.3 执行格式检查、`test_verify_ipa.py`、`./Scripts/test.sh unit`、arm64 Release 编译，以及 Linux 侧 `build_ipa.sh --app-path` + `verify_ipa.py` 产物校验。
  - **Tier 2 全量模拟器 E2E（`simulator-e2e`）**：运行在 `xcode-27`，于 `main` 分支推送、夜间定时（nightly）或 PR 标记 `run-ui-tests` 时执行完整 `./Scripts/test.sh all`。
- **零信任最小权限发布（[`.github/workflows/release.yml`](.github/workflows/release.yml)）**：
  - **`build-and-verify` 作业**（`contents: read`，`xcode-27`）：执行 `./Scripts/format.sh --check`、`test_verify_ipa.py`、`./Scripts/test.sh all`、`./Scripts/build_ipa.sh` 并生成 `SHA256SUMS.txt`。
  - **`attest-and-publish` 作业**（`contents: write`、`id-token: write`、`attestations: write`）：复核产物摘要、通过 `actions/attest-build-provenance` 生成 SLSA Build L2 来源证明，并发布 GitHub Release。

## 真机边界说明

以下能力受 iOS 模拟器环境限制，仅在实体 iPhone 上具备完整行为：

- 真实 `CoreTelephony` 私有订阅上下文（模拟器无 CommCenter 服务）。
- 真实 `worse_query` / `hotd0g` 对 `/private/var/mobile/Library/Carrier Bundles/BundleLinks` 的沙盒授权。
- 重启设备后基带对目标 carrier bundle 的实际信号、VoLTE 与热点表现。
