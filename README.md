# phone-cam-mic

<p align="center"><a href="https://github.com/eexpress/phone-cam-mic/releases/latest/download/phone-cam-mic-0.2.0-1.fc45.x86_64.rpm"><img src="https://img.shields.io/badge/RPM-Fedora%2045-blue?logo=fedora&logoColor=white" alt="RPM Fedora 45"></a> <a href="https://github.com/eexpress/phone-cam-mic/releases/latest/download/phone-cam-mic_0.2.0-1_amd64.deb"><img src="https://img.shields.io/badge/DEB-Ubuntu%2026.10-E95420?logo=ubuntu&logoColor=white" alt="DEB Ubuntu 26.10"></a></p>

**手机做电脑的虚拟摄像头、麦克风、触摸板和耳机**
**Use your phone as your computer's virtual camera, microphone, touchpad and headset**

手机扫码，一台网页同时把 **摄像头**、**麦克风**、**触摸板** 或 **耳机** 交给 Fedora/Ubuntu 桌面：纯局域网、无需安装手机 App、不连线。Vala + GTK4 + GStreamer WebRTC（C 桥接）实现。

- 摄像头模式：实时画面预览 + MP4 边看边录。
- 麦克风模式：输出到 PipeWire 虚拟麦克风 **「虚拟麦克风（phone-cam-mic）」**（内部名 `phone_cam_mic_in`），支持电平显示、本机监听与 WAV 录音。
- 触摸板模式：手机屏幕变成电脑触摸板，单指移动光标、轻点左键、按住拖拽、双指滚动与右键、三指中键（uinput 虚拟指针设备）。
- 耳机模式：程序在 PipeWire 里挂一个名为 **虚拟耳机（phone-cam-mic）** 的输出设备，把它设为输出后，声音实时送到手机播放，手机屏幕上有音量滑块，等于一副远程耳机。

## 界面

| 电脑端：扫码窗口 | 手机端：四种模式 |
| :---: | :---: |
| <img src="screenshot0.png" height="360" alt="电脑端扫码窗口"> | <img src="screenshot1.jpg" height="360" alt="手机端摄像头、麦克风、触摸板、耳机四种模式"> |

## 使用

1. 电脑和手机处于同一局域网，运行 `phone-cam-mic` 后用浏览器扫描二维码。
2. 首次打开提示自签名 HTTPS 证书风险，选择「高级 / 继续访问」，允许对应的摄像头或麦克风权限。
3. 手机网页顶部有 **📷 摄像头**、**🎙️ 麦克风**、**🖱️ 触摸板** 和 **🎧 耳机** 四个按钮，默认进入摄像头模式；连接后随时可以点别的按钮直接切换，无需重新扫码。
4. 录制统一用窗口底部的「● 录制 / ■ 停止录制」或 `Ctrl+R`：
   - 摄像头模式：MP4 存入系统默认视频目录（`~/视频` 或 `~/Videos`）。
   - 麦克风模式：48 kHz 单声道 WAV 存入系统默认音乐目录（`~/音乐` 或 `~/Music`）。断开、切换模式或退出程序时会自动收尾保存。
5. 麦克风模式：手机连入时自动把默认输入切到「虚拟麦克风（phone-cam-mic）」，断开或切回其它模式时自动恢复原输入设备；手机页面上有「静音」勾选项，电脑页面可开启「本机扬声器监听」。
6. 触摸板模式：在网页的深色区域滑动即可控制电脑光标——单指滑动移动、轻点左键、按住 0.3 秒再滑动为拖拽、双指滑动滚动、双指轻点右键、三指轻点中键；下方还有「左键 / 右键 / 中键 / 拖动」按钮。它走 WebSocket 长连接，不截图也不传媒体。
7. 耳机模式：点 **🎧** 后，程序自动把电脑默认输出切到 **虚拟耳机（phone-cam-mic）**（设备在启动时就出现在列表里，退出时自动移除），电脑上的声音立刻从手机放出来，手机屏幕上的滑块调音量；断开或切换模式时自动切回你原来的输出设备（如电视/音箱）。
8. 点手机端「停止并断开」、直接关闭网页或超过约 10 秒心跳超时，会自动清理会话并回到二维码。新手机重新扫码会顶替旧连接。

### 虚拟麦克风原理与依赖

「虚拟麦克风（phone-cam-mic）」由 PulseAudio 协议的 `module-pipe-source` 创建（内部名 `phone_cam_mic_in`）（PipeWire Pulse 服务提供），音频固定为 `s16le / 48000 Hz / 单声道`，写入 `0600` 权限的 FIFO（无消费者时非阻塞丢弃，不会卡死界面），程序退出时卸载模块并删除 FIFO。默认输入的切换与恢复通过 `pw-metadata`（`default.configured.audio.source` 与 `default.audio.source`）完成：麦克风模式连入即占用默认输入、断开即恢复；其它模式空闲时每 3 秒守护一次，若虚拟麦被 WirePlumber 自动顶成默认输入就恢复成你原来的输入设备。

### 耳机模式原理与依赖

耳机模式复用同一条 WebRTC 通道，但方向反过来：手机 offer 一条 `recvonly` 的音频 m-line，电脑作为 answerer 把该 transceiver 的方向改成 `sendonly`（`webrtcbin` 的 `on-new-transceiver` 信号里设置必须在 `create-answer` 之前），再把编码支路挂到 `webrtcbin` 的 `sink_0`：

```
pulsesrc(device=phone_cam_mic_out.monitor) → queue → audioconvert → audioresample
  → audio/x-raw,S16LE,48000,2 → opusenc(128 kbps) → rtpopuspay → webrtcbin.sink_0
```

程序启动时用 `pactl load-module module-null-sink sink_name=phone_cam_mic_out sink_properties=device.description=虚拟耳机（phone-cam-mic）` 创建一个 null sink（内部名 `phone_cam_mic_out`），于是系统声音设置里会出现一个独立的输出设备；耳机模式连入时程序自动把默认输出切到它（断开时切回原设备），声音就进这条 sink，再从它的 `.monitor` 采出来推给手机。程序退出时 `pactl unload-module` 卸载它；若上次异常退出留下同名 sink，下次启动会复用并在退出时清掉。pipewire-pulse 不可用、创建不出虚拟设备时，自动退回 `pactl get-default-sink` 的 monitor（此时手机听到的是默认输出）。手机端用 `<audio autoplay>` 播放，音量由页面滑块控制。

### 虚拟触摸板原理与依赖

触摸板模式不经过 WebRTC：网页用 `wss://` 上的 WebSocket 长连接推送 `m`（相对位移）/ `b`（按键按下松开）/ `c`（单击）/ `s`（滚轮）四类紧凑文本指令，电脑端解析后写入 `/dev/uinput` 创建的虚拟指针设备「`phone-cam-mic touchpad`」（`EV_REL` 的 X/Y/WHEEL 加 `BTN_LEFT/RIGHT/MIDDLE`）。断开、超时或退出时会松开所有按住的键并销毁设备，避免光标卡在拖拽状态。

需要 `/dev/uinput` 对当前用户可写，仓库自带 udev 规则 `data/70-phone-cam-mic-uinput.rules`（安装包会放到 `/usr/lib/udev/rules.d/`）。手动运行时若提示 `/dev/uinput` 不可写：

```bash
sudo cp data/70-phone-cam-mic-uinput.rules /etc/udev/rules.d/
sudo udevadm control --reload && sudo udevadm trigger --name-match=uinput --action=add
```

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
- 触摸板通道：在同一个 HTTPS 端口上手写 WebSocket 握手（`Sec-WebSocket-Accept` 用 GLib `Checksum`+`Base64` 计算）与帧解析（含掩码、分片、ping/pong），每条连接一个服务线程；网页侧用 `requestAnimationFrame` 合帧，最多每帧发一条位移指令。替掉旧连接或心跳超时时直接 `shutdown` 底层 socket，避免 TLS 优雅关闭阻塞新连接。

## License

GPL-3.0
