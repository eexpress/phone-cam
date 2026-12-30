# phone-cam-mic

<p align="center"><a href="https://github.com/eexpress/phone-cam-mic/releases/latest/download/phone-cam-mic-0.2.0-1.fc45.x86_64.rpm"><img src="https://img.shields.io/badge/RPM-Fedora%2045-blue?logo=fedora&logoColor=white" alt="RPM Fedora 45"></a> <a href="https://github.com/eexpress/phone-cam-mic/releases/latest/download/phone-cam-mic_0.2.0-1_amd64.deb"><img src="https://img.shields.io/badge/DEB-Ubuntu%2026.10-E95420?logo=ubuntu&logoColor=white" alt="DEB Ubuntu 26.10"></a></p>

**手机做电脑的虚拟摄像头和虚拟麦克风**
**Use your phone as your computer's virtual camera and virtual microphone**

手机扫码，一台网页同时把 **摄像头** 或 **麦克风** 传给 Fedora/Ubuntu 桌面：纯局域网、无需安装手机 App、不连线。Vala + GTK4 + GStreamer WebRTC（C 桥接）实现。

- 摄像头模式：实时画面预览 + MP4 边看边录。
- 麦克风模式：输出到 PipeWire 虚拟麦克风 **`f45mic`**，支持电平显示、本机监听与 WAV 录音。

## 界面

| 电脑端：扫码与录制 | 手机端：摄像头模式 | 手机端：麦克风模式 |
| :---: | :---: | :---: |
| <img src="screenshot-pc.png" height="360" alt="电脑端扫码与录制界面"> | <img src="screenshot-cam.jpg" height="360" alt="手机端摄像头模式"> | <img src="screenshot-mic.jpg" height="360" alt="手机端麦克风模式"> |

## 使用

1. 电脑和手机处于同一局域网，运行 `phone-cam-mic` 后用浏览器扫描二维码。
2. 首次打开提示自签名 HTTPS 证书风险，选择「高级 / 继续访问」，允许对应的摄像头或麦克风权限。
3. 手机网页顶部有 **📷 摄像头** 和 **🎙️ 麦克风** 两个按钮，默认进入摄像头模式；连接后随时可以点另一个按钮直接切换，无需重新扫码。
4. 录制统一用窗口底部的「● 录制 / ■ 停止录制」或 `Ctrl+R`：
   - 摄像头模式：MP4 存入系统默认视频目录（`~/视频` 或 `~/Videos`）。
   - 麦克风模式：48 kHz 单声道 WAV 存入系统默认音乐目录（`~/音乐` 或 `~/Music`）。断开、切换模式或退出程序时会自动收尾保存。
5. 麦克风模式下，勾选「自动将 f45mic 设为默认输入设备」后会在手机连入时把默认输入切到 `f45mic`，断开或切回摄像头模式时自动恢复原输入设备；也可开启「本机扬声器监听」。
6. 点手机端「停止并断开」、直接关闭网页或超过约 10 秒心跳超时，会自动清理会话并回到二维码。新手机重新扫码会顶替旧连接。

### 虚拟麦克风原理与依赖

`f45mic` 由 PulseAudio 协议的 `module-pipe-source` 创建（PipeWire Pulse 服务提供），音频固定为 `s16le / 48000 Hz / 单声道`，写入 `0600` 权限的 FIFO（无消费者时非阻塞丢弃，不会卡死界面），程序退出时卸载模块并删除 FIFO。默认输入的切换与恢复通过 `pw-metadata`（`default.configured.audio.source` 与 `default.audio.source`）完成。

## 下载安装

安装包由 GitHub Actions 在官方 `fedora:45` 和 `ubuntu:26.10` 容器内自动构建、校验并发布到 [Releases](https://github.com/eexpress/phone-cam-mic/releases/latest)（推送 `v*.*.*` 注解标签触发，版本与 `meson.build`、`phone-cam-mic.spec`、`debian/changelog`、`CHANGELOG.md` 一致性由 `.github/scripts/prepare_release.py` 校验）。

旧版 `phone-cam` 包会被自动替代升级（RPM `Obsoletes/Provides`，DEB `Breaks/Replaces`）。

Fedora 45（x86_64）：

```bash
sudo dnf install https://github.com/eexpress/phone-cam-mic/releases/latest/download/phone-cam-mic-0.2.0-1.fc45.x86_64.rpm
```

Ubuntu 26.10（amd64）：

```bash
wget https://github.com/eexpress/phone-cam-mic/releases/latest/download/phone-cam-mic_0.2.0-1_amd64.deb
sudo apt install ./phone-cam-mic_0.2.0-1_amd64.deb
```

本地打 RPM 也可直接使用根目录的 `phone-cam-mic.spec`。

## 构建

构建依赖（Fedora 包名）：`meson`、`ninja-build`、`vala`、`gtk4-devel`、`libqrcodegen-devel`、`gstreamer1-devel`、`gstreamer1-plugins-base-devel`、`gstreamer1-plugins-bad-free-devel`、`openssl`。

运行期还需要：`libnice-gstreamer1`（`nicesrc`/`nicesink`）、`gstreamer1-plugin-gtk4`（`gtk4paintablesink`）、`gstreamer1-plugins-base`（`opusdec`、`audioresample` 等）、`gstreamer1-plugins-good`（RTP depay、`pulsesink`）、`pipewire-pulseaudio`（Pulse 兼容服务与 `module-pipe-source`）、`pulseaudio-utils`（`pactl`）、`pipewire-utils`（`pw-metadata`）。录像编码优先 `x264enc`（`gstreamer1-plugins-ugly`），回退 `openh264enc`。

```bash
meson setup builddir
meson compile -C builddir
./builddir/phone-cam-mic
```

无手机自测虚拟麦链路（输出 6 秒 1 kHz 测试音后自动卸载退出）：

```bash
./builddir/phone-cam-mic --self-test-tone
```

调试环境变量：`PHONE_CAM_MIC_PRINT_URL=1`（stdout 输出带 token 的完整 URL）、`PHONE_CAM_MIC_DEBUG=1`（stderr 输出调试日志）。

## 实现要点

- 二维码用 C 库 `libqrcodegen` 生成矩阵、Cairo 绘制，不调用外部 `qrencode`。
- 内置基于 GLib `ThreadedSocketService` + `GnuTLS` 的 HTTPS 服务，端口 8443 起自动避让占用；自签名证书存放于 `~/.local/share/phone-cam-mic/`。
- 信令走 HTTPS POST `/offer`（非 trickle，带 `mode` 参数，同时校验 SDP 中的媒体类型）加 `/ping` 心跳与 `/stop`，带随机 token 鉴权与客户端 `cid` 防串线；新 offer 在互斥锁保护下完整清理旧管线后按模式重建。
- 摄像头管线：`webrtcbin` → RTP depay/decode（H.264、VP8、VP9）→ `tee` → `gtk4paintablesink` 预览 + `appsink` 独立录像支路（`x264enc`/`openh264enc` → `mp4mux`）。
- 麦克风管线：`webrtcbin` → `rtpopusdepay`/`opusdec`（兼容 PCMU/PCMA）→ `audioconvert`/`audioresample` → `48 kHz 单声道 S16LE` → `tee` → 非阻塞 FIFO 主支路 + `valve` 控制的 `pulsesink` 监听支路。

## License

GPL-3.0
