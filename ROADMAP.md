# CarrierSwitch Roadmap

## 定位

CarrierSwitch 是一个给双卡 iPhone 用的 Carrier Bundle 符号链接切换工具：在设备已有的 `46000` / `45412` / `45501` / `NonPublicNetwork.bundle` 之间切换 `Carrier1Bundle.bundle` 或 `Carrier2Bundle.bundle` 的指向。

它不是运营商解锁工具，不提供 carrier bundle 文件，不保证信号、数据、VoLTE 或热点，也不自动重启手机。

## 设计原则

1. **只碰该碰的**：只改所选卡槽的 `CarrierNBundle.bundle` 链接，以及 `BundleLinks` 的权限位。
2. **先备份，后修改**：保存原符号链接，写入后回读校验；失败按 inode 身份校验回滚。
3. **失败就停下**：目标/链接无效、权限不足或名字冲突都拒绝操作，不猜测。
4. **权限默认收紧**：支持 `BundleLinks` 目录权限开关（`0755` / `0555`）与切换后自动锁定，锁前执行可改权探测。
5. **本地优先**：不联网、不上传诊断、不做遥测。
6. **保留上游信用**：worse_query、hotd0g、WQ Files 的来源和 GPL 声明保留在 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

## 当前能力

- 原生 SwiftUI 界面（`NavigationStack` / `Form` / `Picker` / `Toggle` / `LabeledContent`），支持英文、简体中文、繁體中文
- 卡 1 / 卡 2 独立切换，CMCC / CMHK / CTM / NonPublic 四个目标
- 当前蜂窝数据卡自动识别，失败时回退手动
- `BundleLinks` 允许写入开关与切换后自动锁定（`0555`）
- 按卡槽隔离的自动备份（仅保留最新一份）、恢复、手动备份保护、单独删除与批量清理
- 本地 Swift Package `Packages/WQAccess`（`worse_query` 优先、`hotd0g` 回退）以及无沙盒 TrollStore 变体
- 诊断页（环境状态、访问日志与一键复制）

## 后续方向

1. **真机兼容性矩阵**：按 iPhone 型号、iOS 版本、worse_query / hotd0g 路线记录成功与失败，不收集个人设备标识。
2. **诊断脱敏提示**：导出或复制诊断信息时提醒检查敏感字段。
3. **持续维护 `Packages/WQAccess` 上游同步**：跟进新 iOS 版本的 `worse_query` / `hotd0g` 兼容变更。

## 非目标

- 不提供或分发 Apple 的 carrier bundle / IPCC 文件
- 不尝试绕过锁机、激活锁、监管机构限制或运营商限制
- 不自动修改系统“蜂窝数据”线路，不自动重启
- 不做任意路径编辑器，不触碰同卡槽的 `OperatorNBundle.bundle`
- 不承诺任何速度、信号或网络质量改善

## 版本与发布

- 语义化版本：`MAJOR.MINOR.PATCH`，Xcode project 另带 build number，发布 tag 为 `vX.Y.Z`。
- GitHub Release 附件：`CarrierSwitch.ipa`、`CarrierSwitch-hotd0g-only.ipa`、`CarrierSwitch-trollstore.tipa`、`SHA256SUMS.txt`。
- 发版前运行 `swift test --package-path Packages/WQAccess`、`CarrierSwitchTests` 单元测试、`CarrierSwitchUITests` 与 Release arm64 构建校验。
