# TaoScreen 原生控制引擎

仅供仓库内的移动控制端使用。接口源文件为 [engine.dart](pigeons/engine.dart)。修改接口后在本目录运行以下命令，同时更新 Dart、Java 和 Swift 生成物。

```sh
flutter pub get
dart run pigeon --input pigeons/engine.dart
flutter analyze
```

Flutter 在对端接受邀请后调用 `DesktopEngine.open`，传递会话 ID、对端名称、控制授权和 ICE 配置。原生端创建只接收视频的收发器和有序的 `control` 数据通道。通过 `DesktopEvents` 交回 offer、ICE、连接及终止事件。Flutter 转发 answer 和 ICE，恢复期间调用 `pauseInput`，结束时调用 `close`。

- Android 的 DesktopActivity 负责控制页，DesktopCanvas 通过 EGL 渲染到 TextureView。底层 WebRTC 会话代码位于仓库根目录下的 `android/rtc`，旧预览版也使用该目录。
- iOS 的 DesktopController 管理全屏手势和工具栏，DesktopSession 管理 WebRTC 会话，MetalSink 将视频帧交给 RTCMTLVideoView。
- 输入坐标以实际视频矩形为基准归一化，缩放平移只改变本地视野。控制端使用仓库既有键码协议，Windows 的快捷键映射见 `windows/src/wire.mjs`。
- 输入队列达到 24 KiB 后跳过移动和滚动事件，达到 128 KiB 或发送失败时结束会话。切换模式、锁屏、断开及离开页面时释放输入。
- LinkMeter 每秒读取统计。单个活动 transport 的累计字节差除以采样时间差得到速率，当前选中候选对提供 RTT。链路切换后首个样本只建立基线。
