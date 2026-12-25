# Skydive iPad 中文适配版

**非官方社区衍生项目 · iPadOS / iOS 27 · Swift 6 / SwiftUI / WebRTC / Rust**

> **真机测试环境：iPad Pro（2024，M4）｜iPadOS 27.2.1。其他设备型号及 iOS / iPadOS 版本均未经本项目实测，兼容性不作保证。**

将原本面向 iPhone 的 Skydive iOS 社区客户端适配到 iPad，提供简体中文界面、语音会话、可见屏幕控制及本地诊断。仅支持用户本人已授权、已配对的设备和具备相应服务权限的账户。

## 📦 当前公测版：0.30.0 (90)

**[⬇️ 直接下载 IPA（ARM64，9.74 MB）](https://github.com/rubtuk/skydive-ipad-zh/releases/download/v0.30.0-ipad.90/Skydive-iPad-ZH-90-public.ipa)** · [SHA-256 校验文件](https://github.com/rubtuk/skydive-ipad-zh/releases/download/v0.30.0-ipad.90/SHA256SUMS.txt) · [版本发布记录](https://github.com/rubtuk/skydive-ipad-zh/releases/tag/v0.30.0-ipad.90)

未签名 IPA，需自行签名；自动化回归测试已通过，仍处于公测阶段。请先阅读下方教程。

[🛠️ 安装与使用教程](#usage) · [🔀 功能与改动](#相比上游的主要改动) · [📖 真机验收](Docs/iPad-ZH.md)

> 本项目与 OpenAI、Apple、微信、Google 等无隶属或合作关系。不是官方 Skydive 应用。实验性功能可能随系统或服务变化而失效。本仓库提供源码；公开版不包含原 ChatGPT 应用的第三方图像、图标或个人 IPA。

## 原作者和上游

- 原始 iOS 客户端：[JuanQuenga/skydive-ios](https://github.com/JuanQuenga/skydive-ios)，维护者 **JuanQuenga**。
- 中文汉化及外部回环改造：[wznyun/skydive-ios](https://github.com/wznyun/skydive-ios)，作者 **wznyun**；本项目基于其 `e08ee0d9a1d5be81bbca144b2b02b9d2ee6ab5ff` 版本继续适配。
- 基础 SDK：[Raynan00/cell-use](https://github.com/Raynan00/cell-use)，原始版权：**Raynan Wuyep and cell-use contributors**。
- 依赖：[DeviceHub iOS](https://github.com/JaviSoto/device-hub-ios)、[idevice](https://github.com/jkcoxson/idevice)、[WebRTC](https://github.com/stasel/WebRTC)、[Freefall 协议文档](https://github.com/colonelpanic8/freefall/blob/main/docs/protocol.md)。
- 本 iPad 适配、回归测试与维护：**[rubtuk](https://github.com/rubtuk)**。AI 辅助开发，不将上游成果冒称原创。感谢全部上游贡献者。

原作者的 [LICENSE](LICENSE)、[NOTICE](NOTICE)、[第三方授权说明](THIRD_PARTY_NOTICES.md) 保留；详见 [修改文件清单](MODIFICATIONS.md)。

## 相比上游的主要改动

| 功能 | 改动 |
|---|---|
| iPad 原生适配 | 支持 iPad 与 iPhone；横屏、竖屏及四种方向的截图和 HID 统一坐标映射；旋转后等待新帧 |
| 高清控制 | 720 / 1080 / 1440 三档，iPad 默认 1440；等比例显示、小目标定位、码率诊断、异常降档和点击反馈 |
| 稳定性 | 处理返回桌面后的会话与截图恢复、DVT 分片、大截图和触控通道生命周期 |
| 中文交互 | 保留上游汉化；中文输入、候选词反馈、键盘释放，避免远程输入后系统键盘无法弹出 |
| 悬浮对话 | 画中画首帧/状态机、重复开启及关闭、隐私预览、会话暂停和清理；增加脱敏诊断 |
| 中文转写 | 可选本机语音识别，修复授权回调线程隔离问题；拒绝及不支持时安全退回 |
| 图文发送 | 微信单图预览；用户选定的 Gemini / ChatGPT 图片编辑草稿，明确确认和新画面验证后单次提交；保留各平台权限与确认要求 |
| 会话和诊断 | 最近回复、隐藏预览、可选会话摘要和用量，区分截图、服务、输入和连接问题 |
| 构建和回归 | ARM64 Universal IPA，完整 Swift / Rust / iPad 模拟器 OCR / 几何、会话、隐私回归；Mac Vision 特定运行环境失败时严格执行模拟器回退 |

这些是实现的变更，不代表所有设备与在线服务均验证通过。0.30.0 (90) 公开源码及独立绘制几何图标于 2026-12-25 完成 Mac mini M2 全套自动化验证（含 iPad A16 模拟器精确 OCR）；[公开公测 IPA](https://github.com/rubtuk/skydive-ipad-zh/releases/tag/v0.30.0-ipad.90) 已发布。上述真机环境不代表本公测包所有功能均已通过实机验收，画中画、键盘、图片提交及转写仍须逐项验证。

<a id="usage"></a>

## 🛠️ 使用方式

### 1️⃣ 下载 IPA

点击 [直接下载 0.30.0 (90) IPA](https://github.com/rubtuk/skydive-ipad-zh/releases/download/v0.30.0-ipad.90/Skydive-iPad-ZH-90-public.ipa) 与 [SHA-256 校验文件](https://github.com/rubtuk/skydive-ipad-zh/releases/download/v0.30.0-ipad.90/SHA256SUMS.txt)。无需另行打开 Releases；其他版本见 [Release 历史](https://github.com/rubtuk/skydive-ipad-zh/releases)。

> 建议使用上述已实测的 iPad Pro（2024，M4）及 iPadOS 27.2.1；其他设备或版本未经实测，可能存在兼容性问题。需要具有 Skydive 服务权限的 ChatGPT 账户。仅有 Plus 订阅不保证一定具备该功能。

### 2️⃣ 签名安装（二选一）

| 方式 | 工具示例 | 说明 |
|:--|:--|:--|
| 🆓 免费 Apple ID 自签 | SideStore / Sideloadly / iLoader X | 导入 IPA，用自己的 Apple ID 签名；免费签名通常需要每 7 天续签 |
| 🔐 证书签名 | 全能签 / 轻松签 | 导入自己的有效 P12 证书与对应描述文件，再签名安装 |

未签名 IPA 无法直接安装。首次安装按系统提示信任自己的开发者证书，进入 **设置 → 隐私与安全性 → 开发者模式** 开启并重启。若是升级，建议使用原证书、同一团队与原 Bundle ID 覆盖安装，尽量保留配对记录。不要向任何人提供证书密码。

如开发者服务未准备好，按 [设备准备说明](Docs/setup.md) 使用兼容当前系统的 Xcode 完成准备。

### 3️⃣ 开启外部回环 VPN（三选一）

本版本沿用汉化版的外部回环方案，不自带 VPN 扩展。必须先打通本机设备服务路由。

| 方案 | 操作 |
|:--|:--|
| 🚀 小火箭（Shadowrocket） | 设置 → 其他 → 包含路由，添加 `10.7.0.1/32`，保存并重新连接 |
| 🔁 [LocalDevVPN](https://apps.apple.com/us/app/localdevvpn/id6755608044) | 启动 VPN；默认测试配置：设备 IP 为 `10.7.0.1/32`，隧道 IP 为 `10.7.1.1/32` |
| 🧩 其他支持本机回环的工具 | 配置设备服务的本地回环路由；按实际配置填写设备 IP |

同一时间通常只能启用一个系统 VPN。Skydive 的设备地址默认填写 **`10.7.0.1`**，不是隧道 IP `10.7.1.1`。

### 4️⃣ 首次配对

1. 保持 iPad / iPhone 解锁、Wi-Fi 开启，允许 Skydive 使用本地网络。
2. 打开 Skydive → 设备设置 / 设备控制与配对管理 → **开始配对**，等待六位配对码出现。
3. 打开系统 **设置 → 隐私与安全性 → 开发者模式 → 与 Skydive 配对**，输入六位配对码。
4. 尽快返回 Skydive，等待设备连接，确认截图和触控通道就绪。配对成功后通常无需每次重配。

### 5️⃣ 登录和开始使用

1. 在 Skydive 登录有对应服务权限的 ChatGPT 账户，通过官方登录页面完成授权。
2. 点击开始会话，按提示同意屏幕与麦克风共享；等待显示正在聆听、截图与触控就绪。
3. 用普通话说出操作，例如“打开设置”“打开计算器并输入 123”“打开地图”。监督每一步，涉及发送信息或图片时明确核对目标和内容。
4. iPad 可在设置中切换 720 / 1080 / 1440 清晰度；使用悬浮对话、隐藏预览与本机中文转写。遇到连接问题先查看诊断；不需要时点击暂停或停止共享。

更多步骤及限制见 [iPad 真机验收](Docs/iPad-ZH.md)。

## 从源码构建

需要 macOS、Xcode 27.2、Git、Python 3、XcodeGen、ripgrep 和 Rust（rustup）。

```sh
git clone https://github.com/rubtuk/skydive-ipad-zh.git
cd skydive-ipad-zh
cp Config/Local.xcconfig.example Config/Local.xcconfig
bash Scripts/build-macos.sh
```

设置自己的开发团队与 Bundle ID，按照 Apple 官方开发、配对与签名流程，在自己拥有或明确获授权的设备上测试。脚本获取固定依赖并执行回归，生成未签名 IPA。详见 [iPad 安装与真机清单](Docs/iPad-ZH.md) 和 [底层 SDK 文档](Docs/README.md)。不提供已签名包、证书、私人构建历史或破解服务限制的承诺。

## 隐私与安全

开始会话会共享可见屏幕与麦克风；请主动确认、监督设备动作，处理敏感内容前暂停。登录会话由系统 Keychain 保存；不要将登录令牌、照片、配对码、语音和私人诊断写入公开日志或提交到仓库。发送图片或文字、选择会话等操作须获得明确用户授权；拒绝、不确定或权限不足时停止。系统的权限、服务授权和使用限额均须遵守。

## 许可证

源代码沿用 [Apache License 2.0](LICENSE)。第三方库各自适用原许可证；保留原版权、专利、商标与署名通知。先前第三方图像不在开源代码授权范围，本公开快照用独立绘制的原创几何图标替换，新绘制的图标随本仓库按 Apache-2.0 发布。Skydive 和 ChatGPT 等名称仅用于说明项目来源与兼容性，不声明拥有相关商标。
