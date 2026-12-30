%global debug_package %{nil}
Name:           phone-cam
Version:        0.1.0
Release:        1%{?dist}
Summary:        局域网手机摄像头实时预览与录像工具（GTK4 + GStreamer WebRTC）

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
Requires:       gstreamer1-plugins-good
Requires:       gstreamer1-plugin-libav
Requires:       gstreamer1-plugin-openh264
Requires:       openssl
Recommends:     gstreamer1-plugins-ugly

%description
手机浏览器扫码并允许摄像头权限后，通过 GStreamer WebRTC 在局域网内将视频
实时传到 Fedora 桌面窗口预览，支持边看边录（MP4 存入系统默认视频目录），
断开后自动切回二维码。二维码使用 libqrcodegen 生成，不依赖外部命令。

%prep
%autosetup -n %{name}-%{version}

%build
%meson
%meson_build

%install
%meson_install

%files
%{_bindir}/phone-cam
%{_datadir}/applications/io.github.eexpress.PhoneCam.desktop
%{_datadir}/icons/hicolor/scalable/apps/io.github.eexpress.PhoneCam.svg

%changelog
* Wed Dec 30 2026 eexpress - 0.1.0-1
- 初始 RPM 打包：二维码扫码连接、WebRTC 预览、MP4 边看边录、断开回二维码
