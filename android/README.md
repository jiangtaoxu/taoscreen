# TaoScreen 安卓控制端

TaoScreen 安卓 0.1 可在手机上连接同账号的 Mac。安卓最低支持 Android 8.0（API 26）。安卓客户端默认填入官方服务器，也可填写自托管的 HTTPS 服务根地址。

## 首版功能

| 场景 | 手机操作 |
| --- | --- |
| 连接 Mac | 检查服务器，根据服务配置使用 Google、GitHub 或邮箱登录。从同账号在线设备列表发起连接，等待 Mac 授权。 |
| 浏览桌面 | 观看 WebRTC 画面，切换横竖屏，双指缩放，放大后双指平移。点「适配」可回到整屏。 |
| 触屏 | 单击、双击、长按右键、单指拖动。画面未放大时，双指滑动模拟滚轮，双指轻点模拟右键。 |
| 触控板 | 单指滑动移动指针，轻点左键，长按或双指轻点右键，轻点后再次按下并移动可拖动。 |
| 仅观看 | 关闭手机端键鼠输入，仍可缩放和平移。Mac 仅授权观看或报告锁屏时，安卓端也会停用输入。 |
| 输入与快捷键 | 使用安卓输入法编辑文字后点「发送」。工具栏提供 Esc、Tab、方向键、复制、粘贴、选中全部、撤销、应用切换和调度中心等。 |
| 结束会话 | 点「结束」或返回键。切出应用导致远程页面进入后台时会结束会话，回来后可选择设备重新连接。 |

安卓复用 Go 服务的设备登录、审批和信令，以及 Mac 的控制数据通道。服务端启用 TURN 时客户端会读取相应配置。社交登录在系统浏览器完成，使用 PKCE 兑换，登录凭据使用 Android Keystore 加密存储。自托管服务启用社交登录时，回调 scheme 需设为 `taoscreen`。

此次服务端增加了桌面设备角色。升级后，同账号使用多台安卓时，列表会隐藏仅能发起连接的设备。旧服务按原协议返回在线设备，选择另一台安卓会收到仅支持控制端的提示。

## 迭代规划

参考网易 UU 远程的手机桌面和按键映射流程，TaoScreen 使用自己的布局和连接方式。 [网易 UU 远程手机控制指南](https://uuyc163.net/help/20241203/40220_1197649.html) · [按键映射说明](https://uuyc163.net/features/keyboard/index.html)

1. **移动办公基础**。账号直连、观看、键鼠、文字输入和快捷键已实现在首版。
2. **连接与画面体验**。接入现有免登录直连认证，完善网络切换、会话恢复、延迟与链路信息，再接入画质选择、系统声音和多显示器。
3. **扩展操作**。接入文件传输、双向剪贴板，评估外接键鼠、手柄和可配置虚拟键位。

## 构建

使用 JDK 17、Android SDK 36 与项目自带的 Gradle Wrapper。

```sh
cd android
./gradlew :app:assembleDebug :app:lintDebug
adb install -r app/build/outputs/apk/debug/app-debug.apk
```

## 模拟器联调

在本地启动仓库的 [Go 服务](../server/README.md)，启用测试注册和邮箱登录。以服务监听本机端口 `28080` 为例，用 `adb -s <模拟器序列号> reverse tcp:28080 tcp:28080`，然后在安卓调试包填 `http://127.0.0.1:28080`。正式包要求 HTTPS。

模拟器的 Wi-Fi 需要连通。ADB 反向端口用于账号和信令，画面和输入使用独立的 WebRTC 通道。

被控端可以是在该服务登录同账号并开启远程桌面的 Mac，也可以是以下 WebRTC 测试程序。测试程序用合成画面，并回执输入事件类型与坐标。在标准输入提供测试用密码，注册后用同一个账号登录安卓调试包。

```sh
python3 -m venv /tmp/taoscreen-android-venv
/tmp/taoscreen-android-venv/bin/pip install aiortc==1.13.0
/tmp/taoscreen-android-venv/bin/python android/tests/host.py \
  --email android-test@example.test --name '模拟被控端' --register
```

可另启动同账号的测试被控端，使用 `--view-only`、`--locked` 或 `--reject` 验证限制和错误状态。测试程序只适用于本机开发环境。

首轮联调使用 Android 15 和 16 模拟器、本地 Go 服务和 WebRTC 测试被控端，覆盖登录恢复、设备角色、画面、横竖屏、缩放、触屏键鼠、触控板、文字、快捷键、仅观看和退出会话。实机 Mac、真实 Google/GitHub 授权及跨网 TURN 连接留待实测。
