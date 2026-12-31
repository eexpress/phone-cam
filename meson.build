project('phone-kit', ['c', 'vala'],
  version : '0.3.1',
  meson_version : '>= 0.56',
)

cc = meson.get_compiler('c')
m_dep = cc.find_library('m', required : false)
gtk4_dep = dependency('gtk4')
gio_dep = dependency('gio-2.0')
gst_dep = dependency('gstreamer-1.0')
gst_sdp_dep = dependency('gstreamer-sdp-1.0')
gst_webrtc_dep = dependency('gstreamer-webrtc-1.0')
gst_app_dep = dependency('gstreamer-app-1.0')
qr_dep = dependency('qrcodegen')

vala_sources = files(
  'vapi/webrtc_c.vapi',
  'src/qr.vala',
  'src/page.vala',
  'src/server.vala',
  'src/virtual_mic.vala',
  'src/virtual_ear.vala',
  'src/virtual_pad.vala',
  'src/recorder.vala',
  'src/main.vala',
)

c_sources = files(
  'src/webrtc_c.c',
)

executable('phone-kit', vala_sources, c_sources,
  include_directories : include_directories('src'),
  dependencies : [gtk4_dep, gio_dep, gst_dep, gst_sdp_dep, gst_webrtc_dep, gst_app_dep, qr_dep, m_dep],
  vala_args : ['--pkg', 'posix', '--vapidir', meson.current_source_dir() / 'vapi'],
  install : true,
)

install_data('data/io.github.eexpress.PhoneKit.desktop',
  install_dir : get_option('datadir') / 'applications',
)
install_data('data/icons/hicolor/scalable/apps/io.github.eexpress.PhoneKit.svg',
  install_dir : get_option('datadir') / 'icons/hicolor/scalable/apps',
)

install_data('data/70-phone-kit-uinput.rules',
  install_dir : get_option('prefix') / 'lib' / 'udev' / 'rules.d',
)
