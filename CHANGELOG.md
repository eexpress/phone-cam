# Changelog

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
