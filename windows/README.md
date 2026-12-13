# TaoScreen Windows

Windows 客户端首个实现面向 Windows Server 2022 Desktop Experience 和 Windows 11 x64，沿用 Mac 版的账号直连界面、设备列表和会话标签。客户端使用 Electron 和 Windows 原生键鼠桥接，可作为控制端或被控端。运行时固定版本见 [package.json](package.json)。

## 启动

在 Windows 安装 Node.js 24 后，从仓库根目录运行以下命令。

```powershell
Set-Location windows
npm install
npm start
```

使用以下命令构建 Windows x64 便携包。打包脚本校验 Electron 的官方 SHA-256。运行 `dist\TaoScreen-0.1.0-win-x64\TaoScreen.exe` 时保留同目录运行时文件。

```powershell
powershell -NoProfile -File .\scripts\package.ps1
```

打包也可通过 `-RuntimeZip` 和 `-Checksums` 使用已下载的官方 Windows x64 ZIP 和同一版本的 `SHASUMS256.txt`，可离线构建。MSIX、代码签名和自动更新属于发行阶段。当前目录下的 JavaScript 单元测试可通过 `npm test` 运行，无需安装 Electron。

## 账号直连

1. 在两台设备选择相同的 TaoScreen 服务，并登录同一个账号。官网服务可通过已配置的 OAuth 提供方登录，自托管服务也可开启邮箱密码。自托管 OAuth 回调使用 `taoscreen://auth/callback`。
2. 在被控设备开启远程桌面。控制端从同账号设备列表点击「连接」。
3. 在 Windows 被控端选择显示器，按需授权键鼠、系统声音、文本剪贴板和文件。观看授权与键鼠授权分开处理。通过 Windows 查看 Mac 时，沿用 Mac 被控端的授权设置。
4. 点击远程画面捕获键鼠。按 `Ctrl+Alt+Esc` 释放。使用「输入文字」提交本机输入法的文本。Windows 被控端收到临时输入序列后注入 Unicode，文本剪贴板单独授权。接收文件保存在 `下载/TaoScreen`，SHA-256 校验通过后才放入最终目录。

端口映射、免登录直连、无人值守、隐私屏、虚拟显示器和投放到指定远程窗口属于 [Windows 后续计划](../docs/windows-roadmap.md)。首次与真实 Mac 联调的步骤和通过标准也记录在该文档里。

账号设备会区分仅控制端和可被控端。邀请、媒体协商、首帧及控制通道独立计时。再次连接同一账号设备时，请求上次确认的画质。媒体断开后控制端尝试在原会话内重新协商，恢复期间暂停输入。

## 调试

| 现象 | 核对方式 |
| --- | --- |
| 列表搜不到设备 | 核对服务地址和账号一致，确认被控端已开启远程桌面。服务端支持设备角色时列表隐藏纯控制端。 |
| 经过授权仍无画面 | 检查 Windows 会话为活动桌面，先在云机执行屏幕回环测试，再检查是否具备可用的 TURN。 |
| 能看画面但键鼠无效 | 检查邀请时勾选了键鼠控制、远程画面已获取焦点，并用普通用户权限的记事本测试。UIPI 会限制低权限进程向高权限窗口注入输入。 |
| 画质选项不可用 | 等待被控端发送 `desktop-video.v1` 状态。实际分辨率受所选显示器、采集能力和链路约束。 |
| RDP 断开后共享结束 | 保留 Windows 活动交互会话或用 Vultr 网页控制台复现，记录进入了 `Console` 或 `RDP-Tcp` 会话。 |

Windows 屏幕回环测试可使用官方 Electron x64 运行时直接执行，生成的 JSON 位于 `%TEMP%\TaoScreen-Windows-Screen-Smoke.json`。

```powershell
& 'C:\path\to\electron.exe' "$PWD\tests\live-screen-smoke.cjs"
```

Windows Server 2022 的交互式控制台已通过屏幕回环测试，收到 968 × 592 视频和有序 `control` 消息。跨设备账号登录、Mac 双向会话和跨网 TURN 状态见 [远程实机验收](../docs/windows-roadmap.md#远程实机验收)。
