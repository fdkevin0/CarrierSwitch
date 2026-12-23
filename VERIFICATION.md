# Verification

## 自动化验证矩阵

统一入口为 [`Scripts/test.sh`](Scripts/test.sh)，并在 [`.github/workflows/ci.yml`](.github/workflows/ci.yml) 中持续运行：

```bash
# 快速单元测试（WQAccess + iOS Simulator Unit Test Plan）
./Scripts/test.sh unit

# 全量验证（WQAccess + iOS Simulator Unit & UI Tests，覆盖 en + zh-Hans）
./Scripts/test.sh all

# 构建并校验三套 arm64 发行产物
./Scripts/build_ipa.sh
```

| 层级 | Test Plan / 命令 | 覆盖范围 |
| --- | --- | --- |
| Tier 1 — 访问层包测试 | `swift test --package-path Packages/WQAccess` | 路径规范化、不支持路径拒绝、`hotd0g` 基线状态与日志写入 |
| Tier 1 — 引擎与状态机单元测试 | `Unit.xctestplan`（iOS Simulator，Swift Testing） | 真实符号链接读写与回滚、锁前探测、自动解锁切换、按卡隔离、自动清理与手动备份保护、参数化非法输入校验、`BackupRecord` v2 反序列化兼容、iOS CoreTelephony 探测边界 |
| Tier 2 — 端到端 UI 测试 | `Full.xctestplan`（iOS Simulator，`en` + `zh-Hans`） | 直接点选目标切换与结果 Sheet、自动识别数据卡与切回快捷操作、锁定目录态切换与手动解锁、清理旧自动备份与左滑删除单条备份、无权限 `ContentUnavailableView` 与诊断页 `ShareLink` 导出 |
| Release 产物构建 | `./Scripts/build_ipa.sh` | arm64 Release 编译、`codesign --verify --deep --strict`、三套 Entitlements 断言与 `SHA256SUMS` |

## 真机边界说明

以下能力受 iOS 模拟器环境限制，仅在实体 iPhone 上具备完整行为：

- 真实 `CoreTelephony` 私有订阅上下文（模拟器无 CommCenter 服务）。
- 真实 `worse_query` / `hotd0g` 对 `/private/var/mobile/Library/Carrier Bundles/BundleLinks` 的沙盒授权。
- 重启设备后基带对目标 carrier bundle 的实际信号、VoLTE 与热点表现。
