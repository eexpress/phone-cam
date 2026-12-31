# Changelog

## [0.3.1] - 2026-12-31

- 项目整体更名为 **phone-kit**：仓库/目录、meson project、RPM/DEB 包名、可执行文件 `phone-kit`、App ID `io.github.eexpress.PhoneKit`、desktop 与图标文件名、udev 规则 `70-phone-kit-uinput.rules` 全部统一。
- 虚拟设备内部名改为 `phone_kit_in` / `phone_kit_out`，声音设置里显示为「虚拟麦克风（phone-kit）」「虚拟耳机（phone-kit）」；启动时顺带清理历史遗留的 `f45mic` / `phone_cam_mic` / `phone_cam_mic_in` / `phone_cam_mic_out` 模块。
- 调试环境变量改为 `PHONE_KIT_PRINT_URL` / `PHONE_KIT_DEBUG`；录音、拍照、录像文件名前缀改为 `phone-kit-*`。
- RPM 声明 `Provides/Obsoletes: phone-cam-mic`，升级时自动替换旧包。
- README 截图换成两张（电脑扫码窗口、手机四模式），修正文件名拼写。

## [0.3.0] - 2026-12-31

- 新增 `src/virtual_ear.vala`：虚拟耳机从 `main.vala` 独立成类，结构与 `virtual_mic` / `virtual_pad` 一致。
- 耳机模式连入时自动把默认输出切到「虚拟耳机」，断开或切换模式时自动切回原设备；启动时不抢占默认输出。
- 麦克风模式连入即设为默认输入、断开即恢复，去掉电脑页面上的勾选项；手机麦克风页新增「静音」勾选项（取消静音后恢复发送与电平）。
- 手机页面精简：去掉常驻的「正在初始化…」、播放秒数、连接状态、按钮下方状态文案以及耳机页提示，只保留真实报错。
- 切换模式不再闪回二维码：改用 `/stop?...&sw=1` 告知“切换中”，电脑端保持原页面直到新会话出现；真正断开立刻回二维码。
- 修掉切换时窗口内容上下跳动：底部按钮行固定高度，状态行常驻只占高度、仅有报错与保存路径时显示文字；保存路径字号缩小一级、`/home/xxx` 统一显示为 `~`。
- 电脑端耳机页、触摸板页的文字合并进同一个文字栏（Pango 富文本、粗体标题下空一行、整体居中、无边框）；耳机页显示「已切换到虚拟耳机」。
- 电脑端耳机页去掉采集源、已连接状态与底部按钮；麦克风页去掉状态提示与拍照按钮，按钮文字改为「录音 / 停止录音」。
- 摄像头页恢复「📷 拍照」按钮（仅摄像头模式可见）。
- 过滤 libnice 的 UPnP 噪音日志（`Error deleting port mapping` / `Getting the description document failed`）。

## [0.2.0] - 2026-12-30

- 项目、仓库、二进制、RPM/DEB 包与图标/desktop 统一更名为 `phone-cam-mic`（App ID `io.github.eexpress.PhoneCamMic`），合并原 `phone-mic` 的麦克风功能。
- 手机网页顶部新增「摄像头 / 麦克风」切换，已连接状态下可直接热切换模式，无需重新扫码或刷新页面。
- 麦克风模式经 WebRTC（Opus）解码为 48 kHz 单声道 PCM，写入 PipeWire 虚拟麦克风 `f45mic`；支持电平条、本机扬声器监听与自动切换默认输入（断开自动恢复原输入设备）。
- 底部统一「● 录制 / ■ 停止录制」按钮（快捷键 `Ctrl+R`）：摄像头模式录 MP4 到系统视频目录，麦克风模式录 WAV 到系统音乐目录，断开或退出时自动收尾保存。
- RPM/DEB 声明 `Obsoletes/Provides` 与 `Breaks/Replaces`，安装 `phone-cam-mic` 会自动替代旧 `phone-cam` 包。

## [0.1.0] - 2026-12-30

- 局域网 HTTPS 二维码扫码连接，手机浏览器免 App 授权摄像头后经 GStreamer WebRTC 实时预览。
- 窗口内边看边录，H.264 编码 MP4 保存到系统默认视频目录，断开或心跳超时自动收尾并回到二维码。
- 支持网页端切换前后摄像头、手动停止断开；二维码由 `libqrcodegen` 库绘制，无外部 `qrencode` 依赖。
- 新增 GitHub Actions 自动发布：在官方 `fedora:45` 与 `ubuntu:26.10` 容器内构建并校验 RPM 与 DEB。
