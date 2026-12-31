%global debug_package %{nil}
Name:           phone-kit
Version:        0.3.1
Release:        1%{?dist}
Summary:        手机做电脑的虚拟摄像头、麦克风、触摸板和耳机

License:        GPL-3.0-only
Source0:        %{name}-%{version}.tar.gz

BuildRequires:  gcc
BuildRequires:  vala
BuildRequires:  meson
BuildRequires:  ninja-build
BuildRequires:  gtk4-devel
BuildRequires:  libqrcodegen-devel
BuildRequires:  gstreamer1-devel
BuildRequires:  gstreamer1-plugins-base-devel
BuildRequires:  gstreamer1-plugins-bad-free-devel

Requires:       libqrcodegen
Requires:       libnice-gstreamer1
Requires:       gstreamer1-plugin-gtk4
Requires:       gstreamer1-plugins-bad-free
Requires:       gstreamer1-plugins-base
Requires:       gstreamer1-plugins-good
Requires:       gstreamer1-plugin-libav
Requires:       gstreamer1-plugin-openh264
Requires:       openssl
Requires:       pipewire-pulseaudio
Requires:       pulseaudio-utils
Requires:       pipewire-utils
Obsoletes:      phone-cam < 0.2.0
Provides:       phone-cam = %{version}-%{release}
Obsoletes:      phone-cam-mic < %{version}
Provides:       phone-cam-mic = %{version}-%{release}
Recommends:     gstreamer1-plugins-ugly

%description
Use your phone as your computer's virtual camera, microphone, touchpad and headphones
手机做电脑的虚拟摄像头、麦克风、触摸板和耳机：局域网内手机浏览器扫码，同一网页上随时切换四种模式，无需重新扫码。
摄像头模式支持实时预览与 MP4 录像（存入系统视频目录）；麦克风模式把 Opus 音频解码为
48 kHz 单声道 PCM 写入 PipeWire 虚拟麦克风「虚拟麦克风（phone-kit）」（内部名 phone_kit_in），
连入即切换为默认输入、断开自动恢复，支持本机监听与 WAV 录音；触摸板模式经 /dev/uinput
创建虚拟指针设备；耳机模式创建虚拟输出设备（phone_kit_out），连入自动切为默认输出、
断开恢复，电脑声音经 WebRTC 送到手机播放。

%prep
%autosetup -n %{name}-%{version}

%build
%meson
%meson_build

%install
%meson_install

%files
%{_bindir}/phone-kit
%{_datadir}/applications/io.github.eexpress.PhoneKit.desktop
%{_datadir}/icons/hicolor/scalable/apps/io.github.eexpress.PhoneKit.svg
%{_prefix}/lib/udev/rules.d/70-phone-kit-uinput.rules

%changelog
* Thu Dec 31 2026 eexpress - 0.3.1-1
- 项目更名为 phone-kit：包名 phone-kit、可执行文件 phone-kit、App ID io.github.eexpress.PhoneKit
- 虚拟设备内部名改为 phone_kit_in / phone_kit_out，描述改为「虚拟麦克风（phone-kit）」「虚拟耳机（phone-kit）」，启动时清理旧名
- 声明 Provides/Obsoletes phone-cam-mic，升级自动替换旧包
* Thu Dec 31 2026 eexpress - 0.3.0-1
- 新增耳机模式（虚拟输出设备 phone_kit_out，连入自动切默认输出、断开恢复）
- 新增触摸板模式（/dev/uinput 虚拟指针）与摄像头拍照按钮
- 虚拟耳机逻辑独立成 src/virtual_ear.vala；虚拟设备命名统一为 phone_kit_in / phone_kit_out
- 手机页面精简状态文案、麦克风页新增静音勾选；电脑端布局稳定不再跳动
- 切换模式不再闪回二维码、过滤 libnice UPnP 噪音日志
* Wed Dec 30 2026 eexpress - 0.2.0-1
- 项目更名 phone-kit，合并手机麦克风模式与 PipeWire 虚拟麦（phone-kit）
- 网页端支持摄像头/麦克风免重扫码切换；麦克风模式支持 WAV 录音与本机监听
- 合并自 phone-cam 0.1.0 与 phone-mic，包名统一并声明替代旧 phone-cam 包
