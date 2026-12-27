# CarrierSwitch

[![CI](https://github.com/fdkevin0/CarrierSwitch/actions/workflows/ci.yml/badge.svg)](https://github.com/fdkevin0/CarrierSwitch/actions/workflows/ci.yml)
[![License: GPL-3.0-or-later](https://img.shields.io/badge/license-GPL--3.0--or--later-blue.svg)](LICENSE)
[![Latest release](https://img.shields.io/github/v/release/fdkevin0/CarrierSwitch?label=release)](https://github.com/fdkevin0/CarrierSwitch/releases)

原生 iOS 系统工具：选择**卡 1 或卡 2**，自动备份 `BundleLinks` 中对应的 `CarrierNBundle.bundle` 符号链接，切换指向 **CMCC、CMHK、CTM** 或 **NonPublicNetwork**，回读校验，并可选将 `BundleLinks` 目录锁为 `0555`。重启 iPhone 后生效。

支持 **English / 简体中文 / 繁體中文**。

| 浅色模式 | 深色模式 | 需要文件访问权限 |
| --- | --- | --- |
| ![主界面浅色](Docs/home.png) | ![主界面深色](Docs/home-dark.png) | ![需要权限](Docs/needs-access.png) |

> 这不是 Apple 官方支持的做法，也不是越狱工具。它不提供 carrier bundle 文件，只修改设备上已有的符号链接。修改系统配置存在风险，请先阅读[兼容性与限制](#兼容性与限制)。

## 下载

构建产物统一发布在 [GitHub Releases](https://github.com/fdkevin0/CarrierSwitch/releases/latest)：

| 文件 | 用途 | 安装方式 |
| --- | --- | --- |
| [CarrierSwitch.ipa](https://github.com/fdkevin0/CarrierSwitch/releases/latest/download/CarrierSwitch.ipa) | 双通道版（App Group：`worse_query` 优先，`hotd0g` 回退） | 用 AltStore / SideStore / Sideloadly 等保留 App Group 权限重签安装 |
| [CarrierSwitch-hotd0g-only.ipa](https://github.com/fdkevin0/CarrierSwitch/releases/latest/download/CarrierSwitch-hotd0g-only.ipa) | 无 App Group 备选版（仅 `hotd0g`） | 签名工具无法授权 App Group 时使用 |
| [CarrierSwitch-trollstore.tipa](https://github.com/fdkevin0/CarrierSwitch/releases/latest/download/CarrierSwitch-trollstore.tipa) | TrollStore 版（`no-sandbox` 直写） | 通过 TrollStore 安装，勿用于普通自签 |

最低系统要求：**iOS 17.0**（arm64），Bundle ID `com.fdkevin.carrierswitch`。校验值见 Releases 中的 `SHA256SUMS.txt`（附 SLSA Build L2 来源证明，可通过 `gh attestation verify` 校验）。

## 访问机制：worse_query + hotd0g

访问层以本地 Swift Package（`Packages/WQAccess`）形式集成自 WQ Files 的裁剪子集：

| 版本 | 签名 Entitlement | 访问顺序 |
| --- | --- | --- |
| `CarrierSwitch.ipa` | `com.apple.security.application-groups` = `group.com.fdkevin.carrierswitch` | 优先 `worse_query`，不可用或失败时自动回退 `hotd0g` |
| `CarrierSwitch-hotd0g-only.ipa` | 无 App Group | 仅使用 `hotd0g` |
| `CarrierSwitch-trollstore.tipa` | `no-sandbox` / `platform-application` | 直接读写，无需中转 |

依据 WQ Files 公开说明，`worse_query` 适用于 iOS 26.0–26.7.3 与 iOS 27.0–27.3 beta 1；iOS 27.3 beta 2+ 起自动回退至 `hotd0g`。若提示需要文件访问权限，按提示选择「我的 iPhone」中的任意普通文件夹作为 `hotd0g` 中转目录（不会修改其中文件）。点击右上角信息图标可进入「诊断」查看通道状态与日志。

## 切换目标

App 按顺序查找 `/System/Library/Carrier Bundles/iPhone/` 下首个存在的候选路径：

| 目标 | 代码 | 候选路径 |
| --- | --- | --- |
| 中国移动（CMCC） | `46000` | `46000`、`CMCC_cn.bundle` |
| CMHK | `45412` | `45412`、`CMCC_hk.bundle` |
| CTM | `45501` | `45501`、`CTM_mo.bundle` |
| NonPublicNetwork | 通用 | `NonPublicNetwork.bundle` |

高通基带建议优先选择 `NonPublicNetwork`。

## 使用步骤

1. 在系统「设置 → 蜂窝网络 → 蜂窝数据」中选好当前数据卡。
2. 打开 CarrierSwitch，App 会自动识别当前蜂窝数据卡；也可通过顶部**卡 1 / 卡 2** 分段栏手动切换。
3. 在「运营商配置」中，当前生效项带有蓝色勾选标记；直接轻点目标配置并在弹窗中确认即可切换（若目录处于 `0555` 锁定状态，会自动临时解锁并在切换后重新锁定）。
4. 看到结果弹窗后**重启 iPhone** 使新配置生效。

## 备份与安全保护

* **按卡槽隔离，仅留最新自动备份**：每次切换前把当前符号链接重命名为 `CarrierNBundle.bundle.carrierswitch-….bak`，新链接回读校验通过后再清理该卡更早的自动备份。手动备份不会被自动删除。
* **原生列表管理**：进入「全部备份」后，轻点备份或右滑即可恢复，左滑或点击「编辑」可删除单条备份，支持一键清理旧自动备份。
* **安全边界**：当前路径非符号链接时拒绝修改；命名冲突时拒绝覆盖；锁定 `0555` 前执行 `chmod` 探测以降低无法解锁风险；写入后回读校验，失败自动按 inode 身份回滚；无网络请求与遥测。
* **若锁在 `0555` 后无法解锁**：在文件管理器中将 `/private/var/mobile/Library/Carrier Bundles/BundleLinks` 权限改回 `0755` 后再操作。

## 兼容性与限制

* 只修改所选卡槽的 `CarrierNBundle.bundle` 符号链接，不触碰另一张卡与 `OperatorNBundle.bundle`，不自动修改蜂窝数据线路或重启手机。
* 标准版签名器需确保 `application-identifier` 与实际安装的 Bundle ID 一致，否则 `hotd0g` 的 XPC 服务可能拒绝连接。
* 不保证在所有 iOS 版本、基带或运营商组合下的信号、VoLTE 或热点表现。有锁机、监管设备或无法承担无服务风险的设备请勿使用。

## 从源码构建与测试

需要 Xcode 27.x（Linux 下可传入 `--app-path` 使用 `rcodesign` + `python3` 重打包与校验）：

```bash
# 1. 快速单元测试（Packages/CarrierSwitchCore 原生 SwiftPM，26 项 @Test / 36 个用例，<0.1s）
./Scripts/test.sh unit

# 2. 独立 IPA 校验器单元测试（Scripts/verify_ipa.py）
python3 -m unittest Tests/Scripts/test_verify_ipa.py

# 3. iOS Simulator 测试（支持 sim-unit / ui / all）
./Scripts/test.sh all

# 4. 打包并独立校验三套 arm64 产物到 dist/
./Scripts/build_ipa.sh
```

## 目录结构

* `CarrierSwitch/App/`：SwiftUI 原生界面、App 入口与 `#if DEBUG` 测试夹具
* `CarrierSwitch/Shared/`：App 与 UI 测试共享的无障碍标识符与启动契约
* `CarrierSwitch/Localizable.xcstrings`：App UI 层 `en` / `zh-Hans` / `zh-Hant` 本地化字符串目录
* `Packages/CarrierSwitchCore/`：核心本地 Swift Package（`CarrierTelephony`、POSIX 符号链接事务引擎、`@Observable` 状态机、Core `.xcstrings` 与 26 项 Swift Testing 单元测试）
* `Packages/WQAccess/`：本地 Swift Package（精简版 `worse_query` + `hotd0g` 访问层）
* `Tests/`：端到端 XCUITest（`UITests/`）、校验器单元测试（`Scripts/test_verify_ipa.py`）与 Xcode Test Plans（`TestPlans/`）
* `Scripts/`：格式检查（`format.sh`）、统一测试入口（`test.sh`）、双 OS 打包脚本（`build_ipa.sh`）、Mach-O/DER 独立校验器（`verify_ipa.py`）与 CI 辅助脚本（`ci/`）
* `Docs/`：架构文档与截图

## 项目文档

* [Docs/ARCHITECTURE.md](Docs/ARCHITECTURE.md)
* [ROADMAP.md](ROADMAP.md)
* [CHANGELOG.md](CHANGELOG.md)
* [CONTRIBUTING.md](CONTRIBUTING.md)
* [SECURITY.md](SECURITY.md)
* [VERIFICATION.md](VERIFICATION.md)
* [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)

## 许可证

本分支基于上游 [campsv/CarrierSwitch](https://github.com/campsv/CarrierSwitch) 维护，以 **GPL-3.0-or-later** 发布，详见 [LICENSE](LICENSE) 与 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。与 Apple、CMHK、中国移动、CTM 均无关联。
