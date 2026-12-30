# Changelog

## [0.1.0] - 2026-12-30

- 局域网 HTTPS 二维码扫码连接，手机浏览器免 App 授权摄像头后经 GStreamer WebRTC 实时预览。
- 窗口内边看边录，H.264 编码 MP4 保存到系统默认视频目录，断开或心跳超时自动收尾并回到二维码。
- 支持网页端切换前后摄像头、手动停止断开；二维码由 `libqrcodegen` 库绘制，无外部 `qrencode` 依赖。
- 新增 GitHub Actions 自动发布：在官方 `fedora:45` 与 `ubuntu:26.10` 容器内构建并校验 RPM 与 DEB。
