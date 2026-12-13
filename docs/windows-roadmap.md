# TaoScreen Windows 版实施计划

Windows 0.1 预览版已实现账号直连的控制端和被控端。界面沿用 Mac 的账号登录、远程桌面开关、同账号设备列表和连接标签。首轮实机目标为 Windows Server 2022 Desktop Experience x64。Windows 11 和 Windows Server 2025 进入各自的实机验收后再列入支持范围。

## 当前代码可复用的部分

| 现有实现 | Windows 接入方式 |
| --- | --- |
| [Go 桌面协议](../server/docs/remote-desktop.md) | 复用服务身份检查、账号与设备令牌、`/v1/desktop/config`、`/v1/desktop/peers`、`/v1/desktop/signal`、邀请授权和 ICE/TURN。关闭 Windows 桌面共享时，信令声明 `role=viewer`。 |
| [Android 首版](../android/README.md) | 参考现有跨平台账号接入，复用测试被控端的信令流程和控制消息样例。 |
| [macOS 输入协议](../macos/Sources/TaoScreen/Desktop/DesktopModels.swift) | 保留有序 `control` 数据通道、归一化屏幕坐标和现有事件边界。`key` 和 `flags` 沿用 macOS 定义。Windows 被控端转译键位和修饰键，并把临时 `clipboard` 后接 `⌘V` 的文本输入序列转为 Unicode 输入。 |
| [macOS WebRTC](../macos/Sources/TaoScreen/Desktop/DesktopRTC.swift) | 互通验证沿用现有 SDP、轨道和数据通道角色，先验证 VP8 软件编解码，再验证 H.264 协商与硬件路径。 |

## 实现和后续顺序

1. **验证桌面运行环境。** 云机的控制台会话已取得 Electron 屏幕帧，并收到了 WebRTC `control` 回执。后续在 RDP 会话重复测试，记录 RDP 断开与重连对采集的影响。先验收 720p / 15 fps，再记录 1080p / 30 fps 下的 CPU、内存、首帧时间和实际帧率。
2. **验收当前预览版。** Windows 端使用 Electron `desktopCapturer` 和 Chromium WebRTC，C# 桥接使用 Win32 `SendInput`，令牌通过 Electron `safeStorage` 保存。先在相同测试账号下跑通 Mac → Windows，再跑 Windows → Mac 和 Win → Win。每个方向依次测试仅观看、键鼠和中文输入，再验证系统音频、双向文本剪贴板与文件哈希。每次授权后测试结束、失焦释放和信令恢复。
3. **按 Mac 功能对齐。** 先补客户端语言切换、局域网 / Tailscale 临时密码与可信设备认证。然后验证端口映射、文件投放到目标窗口、锁屏与无人值守、隐私屏和虚拟显示器。无人值守方案需要定义服务和用户会话代理的授权边界，再验证会话隔离。便携包签名与自动更新随公开发行验证。

## 远程实机验收

| 验收项 | 当前结果 | 通过条件 |
| --- | --- | --- |
| 云机管理入口 | 网页控制台已进入 Windows Server 2022 交互桌面。Mac RDP 登录待验证。 | 分别从网站控制台和 Mac RDP 进入图形桌面，记录 `Console` 或 `RDP-Tcp` 会话。 |
| Windows 屏幕与输入 | 控制台回环得到 968 × 592 视频及 `control` 回执。独立 Win32 测试收到鼠标点击和中文。 | 用完整客户端在两种会话中观察窗口移动，控制记事本并录入中英文。测试锁屏、RDP 断开、多 DPI 和分辨率切换。 |
| Mac → Windows | 待部署完整客户端并联调。 | Mac 发起邀请，Windows 审批并共享。验证首帧、仅观看、键鼠、中文、声音、剪贴板、文件和正常结束。 |
| Windows → Mac | 待部署完整客户端并联调。 | Windows 发起邀请，Mac 审批并共享。验证相同能力，再模拟失焦、信令掉线恢复和令牌撤销。 |
| Android → Windows、Win → Win | 待联调。 | 使用同账号设备完成会话，验证授权、媒体和输入。在可用的跨网环境验证 TURN。 |

参考资料可查阅 [Microsoft DXGI Desktop Duplication](https://learn.microsoft.com/en-us/windows-hardware/drivers/display/desktop-duplication-api)、[SendInput](https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-sendinput)、[Windows 服务会话隔离](https://learn.microsoft.com/en-us/windows/win32/services/interactive-services)及 [.NET 的 Windows 支持版本](https://learn.microsoft.com/en-us/dotnet/core/install/windows#supported-versions)。
