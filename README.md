# phone-cam

<p align="center"><a href="https://github.com/eexpress/phone-cam/releases/latest/download/phone-cam-0.1.0-1.fc45.x86_64.rpm"><img src="https://img.shields.io/badge/RPM-Fedora%2045-blue?logo=fedora&logoColor=white" alt="RPM Fedora 45"></a> <a href="https://github.com/eexpress/phone-cam/releases/latest/download/phone-cam_0.1.0-1_amd64.deb"><img src="https://img.shields.io/badge/DEB-Ubuntu%2026.10-E95420?logo=ubuntu&logoColor=white" alt="DEB Ubuntu 26.10"></a></p>

手机扫码把摄像头画面投到 Fedora 桌面：纯局域网、无需安装手机 App、不连线。Vala + GTK4 + GStreamer WebRTC（C 桥接）实现，边看边录，断开自动回到二维码。

## 界面

| 等待扫码 | 手机摄像头实时画面 |
| :---: | :---: |
| ![扫码界面](screenshot-qr.png) | ![实时画面](screenshot-live.png) |

## 使用

1. 电脑和手机处于同一局域网，运行 `phone-cam` 后用浏览器扫描窗口二维码。
2. 首次打开提示自签名 HTTPS 证书风险，选择「高级 / 继续访问」，然后允许摄像头权限。
3. 连接后窗口自动切换为实时画面；点「● 录制」开始录像，「■ 停止录制」（或 `Ctrl+R`）保存到系统默认视频目录（`~/视频` 或 `~/Videos`）。手机网页也可切换前后摄像头。
4. 点手机端「停止并断开」、直接关闭网页或离开超过约 10 秒心跳超时，都会自动收尾录像并切回二维码。新手机重新扫码会顶替旧连接。

## 下载安装

安装包由 GitHub Actions 在官方 `fedora:45` 和 `ubuntu:26.10` 容器内自动构建、校验并发布到 [Releases](https://github.com/eexpress/phone-cam/releases/latest)（推送 `v*.*.*` 注解标签触发，版本与 `meson.build`、`phone-cam.spec`、`debian/changelog`、`CHANGELOG.md` 一致性由 `.github/scripts/prepare_release.py` 校验）。

Fedora 45（x86_64）：

```bash
sudo dnf install https://github.com/eexpress/phone-cam/releases/latest/download/phone-cam-0.1.0-1.fc45.x86_64.rpm
```

Ubuntu 26.10（amd64）：

```bash
wget https://github.com/eexpress/phone-cam/releases/latest/download/phone-cam_0.1.0-1_amd64.deb
sudo apt install ./phone-cam_0.1.0-1_amd64.deb
```

本地打 RPM 也可直接使用根目录的 `phone-cam.spec`。

## 构建

依赖（Fedora 包名）：`meson`、`ninja-build`、`vala`、`gtk4-devel`、`libqrcodegen-devel`、`gstreamer1-devel`、`gstreamer1-plugins-base-devel`、`gstreamer1-plugins-bad-free-devel`、`openssl`。

运行期还需要：`libnice-gstreamer1`（提供 `nicesrc`/`nicesink`，缺它 WebRTC 无法收流）、`gstreamer1-plugin-gtk4`（`gtk4paintablesink`）、`gstreamer1-plugins-bad-free` 及 `-extras`、`gstreamer1-plugin-libav` 或 `gstreamer1-plugin-openh264`（解码），录像编码优先 `x264enc`（`gstreamer1-plugins-ugly`），回退 `openh264enc`。

```bash
meson setup builddir
meson compile -C builddir
./builddir/phone-cam
```

## 实现要点

- 二维码用 C 库 `libqrcodegen` 生成矩阵、Cairo 绘制，不调用外部 `qrencode`。
- 内置基于 GLib `SocketService` + `GnuTLS`（`TlsServerConnection`）的 HTTPS 服务；自签名证书首次生成后复用（生成时调用一次系统 `openssl req`，存放于 `~/.local/share/phone-cam/`）。
- 信令走 HTTPS POST `/offer`（非 trickle，局域网 host candidate 直连，无需 STUN/TURN）加 `/ping` 心跳，带随机 token 鉴权与客户端 `cid` 防串线。
- 接收管线为 `webrtcbin` → RTP depay/decode（H.264、VP8、VP9）→ `tee`：一路 `gtk4paintablesink` 预览，一路 `appsink` 喂独立录像管线（`x264enc`/`openh264enc` → `mp4mux`），停止时发 EOS 正常写完 MP4 索引，互不干扰。

## License

GPL-3.0
