%global debug_package %{nil}
Name:           phone-cam-mic
Version:        0.2.0
Release:        1%{?dist}
Summary:        手机做电脑的虚拟摄像头和虚拟麦克风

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
Recommends:     gstreamer1-plugins-ugly

%description
Use your phone as your computer's virtual camera and virtual microphone
手机做电脑的虚拟摄像头和虚拟麦克风：局域网内手机浏览器扫码即可把摄像头画面或麦克风声音传到 Fedora 桌面。
网页顶部可随时切换摄像头与麦克风模式（无需重新扫码）：摄像头模式支持
实时预览与 MP4 录像（存入系统视频目录）；麦克风模式把 Opus 音频解码为
48 kHz 单声道 PCM 写入 PipeWire 虚拟麦克风 f45mic（连接时可选自动切换
默认输入，断开自动恢复原设备），并支持本机监听与 WAV 录音（存入系统音乐目录）。

%prep
%autosetup -n %{name}-%{version}

%build
%meson
%meson_build

%install
%meson_install

%files
%{_bindir}/phone-cam-mic
%{_datadir}/applications/io.github.eexpress.PhoneCamMic.desktop
%{_datadir}/icons/hicolor/scalable/apps/io.github.eexpress.PhoneCamMic.svg

%changelog
* Wed Dec 30 2026 eexpress - 0.2.0-1
- 项目更名 phone-cam-mic，合并手机麦克风模式与 PipeWire 虚拟麦 f45mic
- 网页端支持摄像头/麦克风免重扫码切换；麦克风模式支持 WAV 录音与本机监听
- 合并自 phone-cam 0.1.0 与 phone-mic，包名统一并声明替代旧 phone-cam 包
