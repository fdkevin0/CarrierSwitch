# Contributing

欢迎 issue 和 pull request。

## 先看这些

- [README.md](README.md)：使用限制、签名和兼容性
- [ROADMAP.md](ROADMAP.md)：当前范围与非目标
- [Docs/ARCHITECTURE.md](Docs/ARCHITECTURE.md)：模块边界与安全不变量
- [VERIFICATION.md](VERIFICATION.md)：分层测试矩阵、独立校验与 CI/发布架构
- [SECURITY.md](SECURITY.md)：不要公开发布凭据或个人设备标识

## 本地验证

需要 Xcode 27.x（工程文件 `CarrierSwitch.xcodeproj` 由 `xcrun xcodeproj` 维护，不依赖 XcodeGen）：

```bash
# 格式与严格 lint 检查
./Scripts/format.sh --check

# 快速单元测试（Packages/CarrierSwitchCore 原生 SwiftPM，26 项 @Test / 36 个用例，<0.1s）
./Scripts/test.sh unit

# 独立 IPA 校验脚本单元测试（Scripts/verify_ipa.py）
python3 -m unittest Tests/Scripts/test_verify_ipa.py

# iOS Simulator 单元测试 / 仅 UI 测试 / 全量测试（Unit + UI）
./Scripts/test.sh sim-unit
./Scripts/test.sh ui
./Scripts/test.sh all
```

如果修改了文件引擎、状态机、`CarrierTelephony` 或 `WQAccess` 逻辑，请同步补充 `Packages/CarrierSwitchCore/Tests/CarrierSwitchCoreTests/` 单元测试；若修改了打包或校验脚本，请补充 `Tests/Scripts/test_verify_ipa.py`；若修改了界面，请检查 `Docs/` 中的截图是否需要更新。

## 不要提交

- Apple 开发者证书、`.p12`、`.mobileprovision`、密码或 token
- 电话号码、ICCID、IMEI、序列号、设备 UDID 或未脱敏的完整日志
- carrier bundle / IPCC 文件，或从系统提取的 Apple 配置
- 构建产物（`dist/` 已被 `.gitignore` 排除，发布用 GitHub Releases）

## 合规

- 本项目以 GPL-3.0-or-later 发布，提交即表示同意以相同许可证发布。
- `Packages/WQAccess/` 是 WQ Files 的 GPL 访问层子集；改动时保留其版权声明并更新 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) 与 [Packages/WQAccess/UPSTREAM.md](Packages/WQAccess/UPSTREAM.md)。
- 不要加入绕过激活锁、监管限制、锁机或付费网络限制的功能。
- 保持小范围提交，说明测试结果与可能影响。
