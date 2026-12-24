# Skydive iPad 中文适配版

**非官方社区衍生项目 · iPadOS / iOS 27 · Swift 6 / SwiftUI / WebRTC / Rust**

将原本面向 iPhone 的 Skydive iOS 社区客户端适配到 iPad，提供简体中文界面、语音会话、可见屏幕控制及本地诊断。仅支持用户本人已授权、已配对的设备和具备相应服务权限的账户。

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

这些是实现的变更，不代表所有设备与在线服务均验证通过。0.30.0 (90) 的原开发快照于 2026-12-25 完成 Mac 全套自动化验证；公开源码因替换第三方视觉资源与移除私人文档，尚未单独完成 Mac 再构建。真实 iPad 上的画中画、键盘、图片提交及转写仍需验收。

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

开始会话会共享可见屏幕与麦克风；请主动确认、监督设备动作，处理敏感内容前暂停。不记录或公开登录令牌、照片、配对码、语音和私人诊断。发送图片或文字、选择会话等操作须获得明确用户授权；拒绝、不确定或权限不足时停止。系统的权限、服务授权和使用限额均须遵守。

## 许可证

源代码沿用 [Apache License 2.0](LICENSE)。第三方库各自适用原许可证；保留原版权、专利、商标与署名通知。先前第三方图像不在开源代码授权范围，本公开快照用独立原创几何图标替换，不声明拥有 Skydive 或 ChatGPT 商标。
