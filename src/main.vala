namespace PhoneCamMic {

    private static void dbg (string msg) {
        if (Environment.get_variable ("PHONE_CAM_MIC_DEBUG") != null) {
            printerr ("[phone-cam-mic %lld] %s\n", GLib.get_monotonic_time () / 1000, msg);
        }
    }

    public class PhoneCamMicWindow : Gtk.ApplicationWindow {
        private Gtk.Application app;
        private Gtk.Stack stack;
        private Gtk.Picture picture;
        private Gtk.Label status_label;
        private Gtk.Button record_btn;

        private Gtk.LevelBar level_bar;
        private Gtk.Label db_label;
        private Gtk.CheckButton auto_default_check;
        private Gtk.Switch monitor_switch;

        private HttpServer server;
        private VirtualMic vmic;
        private string token;
        private string url = "";
        private QrArea qr_area;
        private int fifo_fd = -1;
        private bool vmic_ok = false;

        private Mutex session_lock;
        private Mutex rec_mutex;
        private bool closing = false;
        private bool cleaned = false;
        private Gst.Pipeline? pipeline = null;
        private Gst.Element? web = null;
        private Gst.Element? paint_sink = null;
        private Gst.Element? monitor_valve = null;
        private VideoRecorder recorder;
        private bool session_active = false;
        private string session_mode = ""; // "video" or "audio"
        private bool default_applied = false;
        private bool video_shown = false;
        private string current_cid = "";
        private int64 last_ping_us = 0;
        private int64 last_audio_us = 0;
        private double latest_rms = 0.0;
        private bool audio_idle_shown = false;
        private uint timer_source = 0;
        private uint level_source = 0;

        private int rec_fd = -1;
        private string rec_path = "";
        private Gst.Caps? last_sample_caps = null;

        public PhoneCamMicWindow (Gtk.Application application) {
            Object (application: application, title: "Phone Cam & Mic");
            this.app = application;
            session_lock = Mutex ();
            rec_mutex = Mutex ();
            recorder = new VideoRecorder ();
            vmic = new VirtualMic ();

            token = random_token ();
            set_default_size (640, 720);

            var root = new Gtk.Box (Gtk.Orientation.VERTICAL, 10);
            root.set_margin_top (14);
            root.set_margin_bottom (14);
            root.set_margin_start (14);
            root.set_margin_end (14);
            set_child (root);

            stack = new Gtk.Stack ();
            stack.set_vexpand (true);
            stack.set_hexpand (true);

            // QR 页
            var qr_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 12);
            qr_box.set_halign (Gtk.Align.CENTER);
            qr_box.set_valign (Gtk.Align.CENTER);
            var qr = new QrMatrix ();
            qr.encode ("https://" + detect_lan_ip () + ":8443/?t=" + token);
            qr_area = new QrArea (qr);
            qr_area.width_request = 360;
            qr_area.height_request = 360;
            qr_area.set_vexpand (true);
            qr_box.append (qr_area);

            var url_label = new Gtk.Label ("");
            url_label.selectable = true;
            url_label.add_css_class ("monospace");
            url_label.set_wrap (true);
            qr_box.append (url_label);

            var hint = new Gtk.Label (
                "手机扫码打开网页，在顶部选择「摄像头」或「麦克风」\n首次打开如提示证书风险，请选择「继续访问」");
            hint.set_justify (Gtk.Justification.CENTER);
            hint.add_css_class ("dim-label");
            qr_box.append (hint);
            stack.add_named (qr_box, "qr");

            // 视频预览页
            picture = new Gtk.Picture ();
            picture.set_vexpand (true);
            picture.set_hexpand (true);
            picture.content_fit = Gtk.ContentFit.CONTAIN;
            stack.add_named (picture, "video");

            // 麦克风页
            var mic_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 16);
            mic_box.set_valign (Gtk.Align.CENTER);
            mic_box.set_halign (Gtk.Align.CENTER);
            var icon = new Gtk.Image.from_icon_name ("audio-input-microphone-symbolic");
            icon.set_pixel_size (110);
            mic_box.append (icon);

            var target_label = new Gtk.Label ("输出到虚拟麦克风：<b>f45mic</b>\n48 kHz · 单声道 · S16LE");
            target_label.use_markup = true;
            target_label.set_justify (Gtk.Justification.CENTER);
            mic_box.append (target_label);

            level_bar = new Gtk.LevelBar ();
            level_bar.min_value = 0.0;
            level_bar.max_value = 1.0;
            level_bar.value = 0.0;
            level_bar.set_size_request (340, 14);
            mic_box.append (level_bar);

            db_label = new Gtk.Label ("等待音频…");
            db_label.add_css_class ("dim-label");
            mic_box.append (db_label);

            var mon_row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 10);
            mon_row.set_halign (Gtk.Align.CENTER);
            var mon_label = new Gtk.Label ("本机扬声器监听");
            monitor_switch = new Gtk.Switch ();
            monitor_switch.active = false;
            monitor_switch.valign = Gtk.Align.CENTER;
            monitor_switch.notify["active"].connect (() => {
                if (monitor_valve != null) {
                    monitor_valve.set ("drop", !monitor_switch.active);
                }
            });
            mon_row.append (mon_label);
            mon_row.append (monitor_switch);
            mic_box.append (mon_row);

            auto_default_check = new Gtk.CheckButton.with_label ("自动将 f45mic 设为默认输入设备（断开时恢复原设备）");
            auto_default_check.active = true;
            auto_default_check.toggled.connect (() => {
                if (!vmic_ok) return;
                session_lock.lock ();
                if (session_active && session_mode == "audio") {
                    if (auto_default_check.active) {
                        vmic.set_default ();
                        default_applied = true;
                    } else {
                        vmic.restore_default ();
                        default_applied = false;
                    }
                }
                session_lock.unlock ();
            });
            mic_box.append (auto_default_check);
            stack.add_named (mic_box, "mic");

            root.append (stack);

            status_label = new Gtk.Label ("正在初始化…");
            status_label.max_width_chars = 62;
            status_label.ellipsize = Pango.EllipsizeMode.END;
            root.append (status_label);

            var btn_row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 12);
            btn_row.set_halign (Gtk.Align.CENTER);
            record_btn = new Gtk.Button.with_label ("●  录制");
            record_btn.set_size_request (170, -1);
            record_btn.sensitive = false;
            record_btn.clicked.connect (on_record_clicked);
            var record_action = new GLib.SimpleAction ("record", null);
            record_action.activate.connect (() => on_record_clicked ());
            add_action (record_action);
            btn_row.append (record_btn);
            root.append (btn_row);

            // 启动虚拟麦模块（常驻 f45mic，未连接麦克风模式时不抢占默认输入）
            try {
                vmic.start ();
                vmic_ok = true;
                fifo_fd = PhoneCamMic.fifo_open (vmic.fifo_path);
                if (fifo_fd < 0) {
                    throw new IOError.FAILED ("无法打开音频管道 FIFO");
                }
            } catch (GLib.Error e) {
                vmic_ok = false;
                dbg ("virtual mic init failed: " + e.message);
            }

            server = new HttpServer (token, 8443);
            server.on_offer = handle_offer;
            server.on_ping = handle_ping;
            server.on_stop = handle_stop;

            try {
                server.start ();
                string ip = detect_lan_ip ();
                url = "https://" + ip + ":" + server.get_port ().to_string () + "/?t=" + token;
                qr.encode (url);
                url_label.set_text (url);
                status_label.set_text (vmic_ok
                    ? "虚拟麦克风 f45mic 已就绪，等待手机扫码…"
                    : "f45mic 初始化失败（仅摄像头模式可用），等待手机扫码…");
            } catch (GLib.Error e) {
                status_label.set_text ("HTTPS 服务启动失败: " + e.message);
            }

            if (Environment.get_variable ("PHONE_CAM_MIC_PRINT_URL") != null) {
                print (url + "\n");
                stdout.flush ();
            }

            timer_source = GLib.Timeout.add_seconds (1, on_watchdog);
            level_source = GLib.Timeout.add (80, on_level_tick);
            close_request.connect (on_close_request);
        }

        private static string random_token () {
            string contents = "";
            try { FileUtils.get_contents ("/proc/sys/kernel/random/uuid", out contents); } catch (GLib.Error e) {}
            string clean = contents.strip ().replace ("-", "");
            if (clean.length >= 16) {
                return clean.substring (0, 16);
            }
            return "phonecammic";
        }

        private static string detect_lan_ip () {
            string ip = "";
            try {
                var s = new Socket (SocketFamily.IPV4, SocketType.DATAGRAM, SocketProtocol.UDP);
                var target = new InetSocketAddress (new InetAddress.from_string ("10.255.255.255"), 53);
                s.connect (target);
                var la = s.get_local_address () as InetSocketAddress;
                if (la != null) {
                    ip = la.address.to_string ();
                }
            } catch (GLib.Error e) {}
            return ip == "" ? "127.0.0.1" : ip;
        }

        // ---------------- 信令回调（HTTP 工作线程） ----------------

        private string? handle_offer (string offer_sdp, string cid, string mode_param) {
            string mp = mode_param.down ();
            string mode;
            if (mp == "mic" || mp == "audio") {
                mode = "audio";
            } else if (mp == "cam" || mp == "video") {
                mode = "video";
            } else {
                bool has_v = offer_sdp.contains ("\nm=video") || offer_sdp.has_prefix ("m=video") || offer_sdp.contains ("\rm=video");
                bool has_a = offer_sdp.contains ("\nm=audio") || offer_sdp.has_prefix ("m=audio") || offer_sdp.contains ("\rm=audio");
                mode = (has_a && !has_v) ? "audio" : "video";
            }

            session_lock.lock ();
            if (closing) {
                session_lock.unlock ();
                return null;
            }

            teardown_internal ("");
            current_cid = cid;
            last_ping_us = GLib.get_monotonic_time ();
            session_mode = mode;

            string[] required;
            if (mode == "audio") {
                if (!vmic_ok || fifo_fd < 0) {
                    session_mode = "";
                    session_lock.unlock ();
                    Idle.add (() => { update_status ("虚拟麦克风 f45mic 不可用，无法使用麦克风模式"); return false; });
                    return null;
                }
                required = { "webrtcbin", "nicesink", "nicesrc", "rtpopusdepay", "opusdec", "pulsesink" };
            } else {
                required = { "webrtcbin", "nicesink", "nicesrc", "gtk4paintablesink" };
            }
            foreach (string name in required) {
                if (Gst.ElementFactory.find (name) == null) {
                    string missing = name;
                    session_mode = "";
                    session_lock.unlock ();
                    Idle.add (() => { update_status ("缺少 GStreamer 元件: " + missing); return false; });
                    return null;
                }
            }

            var pl = new Gst.Pipeline (mode == "audio" ? "phone-cam-mic-audio" : "phone-cam-mic-video");
            var w = Gst.ElementFactory.make ("webrtcbin", "web");
            if (w == null) {
                session_mode = "";
                session_lock.unlock ();
                return null;
            }
            pl.add (w);

            bool built = (mode == "audio") ? build_audio_output_branch (pl) : build_preview_and_record_branches (pl);
            if (!built) {
                pl.set_state (Gst.State.NULL);
                session_mode = "";
                session_lock.unlock ();
                return null;
            }

            w.pad_added.connect ((pad) => {
                if (mode == "audio") {
                    on_audio_pad_added (pl, pad);
                } else {
                    on_video_pad_added (pl, pad);
                }
            });

            pipeline = pl;
            web = w;
            pl.set_state (Gst.State.PLAYING);

            string? err = null;
            string? answer = PhoneCamMic.answer_offer (w, offer_sdp, out err);
            if (answer == null) {
                teardown_internal ("");
                session_lock.unlock ();
                string emsg = "应答失败: " + (err ?? "未知错误");
                Idle.add (() => { update_status (emsg); return false; });
                return null;
            }

            session_active = true;
            last_ping_us = GLib.get_monotonic_time ();
            string connected_mode = mode;
            Idle.add (() => {
                session_lock.lock ();
                bool still = session_active && session_mode == connected_mode;
                if (still) {
                    if (connected_mode == "audio") {
                        show_mic_view ();
                        if (auto_default_check.active && vmic_ok) {
                            vmic.set_default ();
                            default_applied = true;
                        }
                        update_status ("已连接手机麦克风，正在输出到 f45mic");
                    } else {
                        update_status ("正在连接手机摄像头…");
                    }
                }
                session_lock.unlock ();
                return false;
            });
            session_lock.unlock ();
            return answer;
        }

        // ---------------- 摄像头管线 ----------------

        private bool build_preview_and_record_branches (Gst.Pipeline pl) {
            var tee = Gst.ElementFactory.make ("tee", "tee");
            pl.add (tee);

            var q_pre = Gst.ElementFactory.make ("queue", "q-pre");
            var conv_pre = Gst.ElementFactory.make ("videoconvert", "conv-pre");
            var cf_pre = Gst.ElementFactory.make ("capsfilter", "cf-pre");
            cf_pre.set ("caps", Gst.Caps.from_string ("video/x-raw,format=RGBA"));
            var sink_pre = Gst.ElementFactory.make ("gtk4paintablesink", "paint-sink");
            sink_pre.set ("sync", false);
            paint_sink = sink_pre;

            pl.add (q_pre);
            pl.add (conv_pre);
            pl.add (cf_pre);
            pl.add (sink_pre);
            if (!q_pre.link (conv_pre) || !conv_pre.link (cf_pre) || !cf_pre.link (sink_pre)) {
                return false;
            }
            var tp1 = tee.get_request_pad ("src_%u");
            if (tp1 == null || tp1.link (q_pre.get_static_pad ("sink")) != Gst.PadLinkReturn.OK) {
                return false;
            }

            var q_rec = Gst.ElementFactory.make ("queue", "q-rec");
            q_rec.set ("max-size-buffers", 3u);
            q_rec.set ("max-size-time", 100000000UL);
            var sink_rec = Gst.ElementFactory.make ("appsink", "rec-appsink");
            sink_rec.set ("caps", Gst.Caps.from_string ("video/x-raw,format=I420"));
            sink_rec.set ("emit-signals", true);
            sink_rec.set ("max-buffers", 2u);
            sink_rec.set ("drop", true);
            sink_rec.set ("sync", false);

            pl.add (q_rec);
            pl.add (sink_rec);
            if (!q_rec.link (sink_rec)) {
                return false;
            }
            var tp2 = tee.get_request_pad ("src_%u");
            if (tp2 == null || tp2.link (q_rec.get_static_pad ("sink")) != Gst.PadLinkReturn.OK) {
                return false;
            }

            var app_sink = (Gst.App.Sink) sink_rec;
            app_sink.new_sample.connect ((s) => {
                var sample = PhoneCamMic.sink_pull_sample (sink_rec);
                if (sample != null) {
                    var caps = sample.get_caps ();
                    if (caps != null) {
                        last_sample_caps = caps;
                    }
                    var buf = sample.get_buffer ();
                    if (buf != null) {
                        recorder.push_buffer (buf);
                    }
                    if (!video_shown) {
                        video_shown = true;
                        Idle.add (() => {
                            session_lock.lock ();
                            bool ok = (pipeline != null && session_active && session_mode == "video");
                            session_lock.unlock ();
                            if (ok) {
                                show_video_view ();
                            }
                            return false;
                        });
                    }
                }
                return Gst.FlowReturn.OK;
            });

            sink_pre.notify["paintable"].connect (() => {
                refresh_paintable ();
            });
            Idle.add (() => {
                refresh_paintable ();
                return false;
            });

            return true;
        }

        private void refresh_paintable () {
            if (paint_sink == null) {
                return;
            }
            GLib.Value v = GLib.Value (typeof (GLib.Object));
            paint_sink.get_property ("paintable", ref v);
            var obj = v.get_object ();
            if (obj is Gdk.Paintable) {
                picture.paintable = (Gdk.Paintable) obj;
            }
        }

        private void on_video_pad_added (Gst.Pipeline pl, Gst.Pad pad) {
            var caps = pad.get_current_caps ();
            if (caps == null || caps.get_size () == 0) {
                caps = pad.query_caps (null);
            }
            if (caps == null || caps.get_size () == 0) {
                return;
            }
            unowned Gst.Structure? st = caps.get_structure (0);
            string? media = st.get_string ("media");
            if (media != null && media != "video") {
                return;
            }
            string enc = st.get_string ("encoding-name") ?? "";

            string? depay_name = null;
            string? dec_name = null;
            if (enc == "H264") {
                depay_name = "rtph264depay";
                dec_name = Gst.ElementFactory.find ("avdec_h264") != null ? "avdec_h264" : "openh264dec";
            } else if (enc == "VP8") {
                depay_name = "rtpvp8depay";
                dec_name = "vp8dec";
            } else if (enc == "VP9") {
                depay_name = "rtpvp9depay";
                dec_name = "vp9dec";
            }
            if (depay_name == null || dec_name == null) {
                return;
            }

            var q = Gst.ElementFactory.make ("queue", null);
            var depay = Gst.ElementFactory.make (depay_name, null);
            var dec = Gst.ElementFactory.make (dec_name, null);
            var conv = Gst.ElementFactory.make ("videoconvert", null);
            var tee = pl.get_by_name ("tee");

            if (q == null || depay == null || dec == null || conv == null || tee == null) {
                return;
            }

            pl.add (q);
            pl.add (depay);
            pl.add (dec);
            pl.add (conv);

            if (pad.link (q.get_static_pad ("sink")) != Gst.PadLinkReturn.OK) {
                return;
            }
            if (!q.link (depay) || !depay.link (dec) || !dec.link (conv) || !conv.link (tee)) {
                return;
            }

            q.set_state (Gst.State.PLAYING);
            depay.set_state (Gst.State.PLAYING);
            dec.set_state (Gst.State.PLAYING);
            conv.set_state (Gst.State.PLAYING);
            pl.set_state (Gst.State.PLAYING);
        }

        // ---------------- 麦克风管线 ----------------

        private bool build_audio_output_branch (Gst.Pipeline pl) {
            var tee = Gst.ElementFactory.make ("tee", "audio-tee");
            pl.add (tee);

            var q_out = Gst.ElementFactory.make ("queue", "q-out");
            q_out.set ("max-size-buffers", 16u);
            q_out.set ("leaky", 1);
            var sink = Gst.ElementFactory.make ("appsink", "mic-appsink");
            sink.set ("caps", Gst.Caps.from_string ("audio/x-raw,format=S16LE,rate=48000,channels=1,layout=interleaved"));
            sink.set ("emit-signals", true);
            sink.set ("max-buffers", 4u);
            sink.set ("drop", true);
            sink.set ("sync", false);
            pl.add (q_out);
            pl.add (sink);

            if (!q_out.link (sink)) return false;
            var tp1 = tee.get_request_pad ("src_%u");
            if (tp1 == null || tp1.link (q_out.get_static_pad ("sink")) != Gst.PadLinkReturn.OK) {
                return false;
            }

            var app_sink = (Gst.App.Sink) sink;
            app_sink.new_sample.connect ((unused_arg) => {
                rec_mutex.lock ();
                double rms = PhoneCamMic.pull_and_write (fifo_fd, app_sink, rec_fd);
                rec_mutex.unlock ();
                if (rms >= 0.0) {
                    latest_rms = rms;
                    last_audio_us = GLib.get_monotonic_time ();
                }
                return Gst.FlowReturn.OK;
            });

            var q_mon = Gst.ElementFactory.make ("queue", "q-mon");
            q_mon.set ("max-size-time", 200000000UL);
            q_mon.set ("leaky", 1);
            var valve = Gst.ElementFactory.make ("valve", "mon-valve");
            valve.set ("drop", true);
            var mon_sink = Gst.ElementFactory.make ("pulsesink", "mon-sink");
            mon_sink.set ("async", false);
            mon_sink.set ("sync", true);
            pl.add (q_mon);
            pl.add (valve);
            pl.add (mon_sink);

            if (!q_mon.link (valve) || !valve.link (mon_sink)) return false;
            var tp2 = tee.get_request_pad ("src_%u");
            if (tp2 == null || tp2.link (q_mon.get_static_pad ("sink")) != Gst.PadLinkReturn.OK) {
                return false;
            }
            monitor_valve = valve;
            return true;
        }

        private void on_audio_pad_added (Gst.Pipeline pl, Gst.Pad pad) {
            var caps = pad.get_current_caps ();
            if (caps == null || caps.get_size () == 0) {
                caps = pad.query_caps (null);
            }
            if (caps == null || caps.get_size () == 0) {
                return;
            }
            unowned Gst.Structure? st = caps.get_structure (0);
            string? media = st.get_string ("media");
            if (media != null && media != "audio") {
                return;
            }
            string enc = st.get_string ("encoding-name") ?? "";

            string? depay_name = null;
            string? dec_name = null;
            if (enc == "OPUS") {
                depay_name = "rtpopusdepay";
                dec_name = "opusdec";
            } else if (enc == "PCMU") {
                depay_name = "rtppcmudepay";
                dec_name = "mulawdec";
            } else if (enc == "PCMA") {
                depay_name = "rtppcmadepay";
                dec_name = "alawdec";
            }
            if (depay_name == null || dec_name == null) {
                return;
            }

            var q = Gst.ElementFactory.make ("queue", null);
            var depay = Gst.ElementFactory.make (depay_name, null);
            var dec = Gst.ElementFactory.make (dec_name, null);
            var conv = Gst.ElementFactory.make ("audioconvert", null);
            var resample = Gst.ElementFactory.make ("audioresample", null);
            var cf = Gst.ElementFactory.make ("capsfilter", null);
            cf.set ("caps", Gst.Caps.from_string ("audio/x-raw,format=S16LE,rate=48000,channels=1,layout=interleaved"));
            var tee = pl.get_by_name ("audio-tee");

            if (q == null || depay == null || dec == null || conv == null ||
                resample == null || cf == null || tee == null) {
                return;
            }

            pl.add (q);
            pl.add (depay);
            pl.add (dec);
            pl.add (conv);
            pl.add (resample);
            pl.add (cf);

            if (pad.link (q.get_static_pad ("sink")) != Gst.PadLinkReturn.OK) {
                return;
            }
            if (!q.link (depay) || !depay.link (dec) || !dec.link (conv) ||
                !conv.link (resample) || !resample.link (cf) || !cf.link (tee)) {
                dbg ("audio chain link FAILED");
                return;
            }
            dbg ("audio chain linked: " + enc);

            q.set_state (Gst.State.PLAYING);
            depay.set_state (Gst.State.PLAYING);
            dec.set_state (Gst.State.PLAYING);
            conv.set_state (Gst.State.PLAYING);
            resample.set_state (Gst.State.PLAYING);
            cf.set_state (Gst.State.PLAYING);
            pl.set_state (Gst.State.PLAYING);
        }

        // ---------------- 心跳 / 看门狗 / 电平 ----------------

        private bool handle_ping (string cid) {
            session_lock.lock ();
            if (session_active && current_cid != "" && cid != current_cid) {
                session_lock.unlock ();
                return false;
            }
            last_ping_us = GLib.get_monotonic_time ();
            session_lock.unlock ();
            return true;
        }

        private void handle_stop (string cid) {
            Idle.add (() => {
                session_lock.lock ();
                if (cid == "" || cid == current_cid) {
                    teardown_internal ("手机已断开，等待重新扫码或切换模式…");
                }
                session_lock.unlock ();
                return false;
            });
        }

        private bool on_watchdog () {
            if (!session_lock.trylock ()) {
                return true;
            }
            if (session_active && pipeline != null && web != null) {
                GLib.Value v = GLib.Value (typeof (int));
                web.get_property ("connection-state", ref v);
                int st = v.get_int ();
                int64 idle_us = GLib.get_monotonic_time () - last_ping_us;
                if (st == 4 || st == 5 || idle_us > 10 * GLib.TimeSpan.SECOND) {
                    string reason = idle_us > 10 * GLib.TimeSpan.SECOND
                        ? "心跳超时，手机已离开"
                        : "连接已断开";
                    teardown_internal (reason + "，等待重新扫码…");
                }
            }
            session_lock.unlock ();
            return true;
        }

        private bool on_level_tick () {
            if (!session_lock.trylock ()) {
                return true;
            }
            if (!session_active || session_mode != "audio") {
                if (!closing) level_bar.value = 0.0;
                session_lock.unlock ();
                return true;
            }
            double rms = latest_rms;
            int64 age_us = GLib.get_monotonic_time () - last_audio_us;
            session_lock.unlock ();

            double db = rms > 0.00001 ? 20.0 * Math.log10 (rms) : -100.0;
            double norm = (db + 60.0) / 60.0;
            if (norm < 0.0) norm = 0.0;
            if (norm > 1.0) norm = 1.0;
            level_bar.value = norm;
            db_label.set_text (db <= -95.0 ? "静音" : "%.0f dB".printf (db));

            bool silent = age_us > 3 * GLib.TimeSpan.SECOND;
            if (silent && !audio_idle_shown) {
                audio_idle_shown = true;
                update_status ("等待手机麦克风声音（静音或暂停中）");
            } else if (!silent && audio_idle_shown) {
                audio_idle_shown = false;
                update_status ("正在通过虚拟麦克风 f45mic 输出声音");
            }
            return true;
        }

        // ---------------- 主线程 UI 操作 ----------------

        private void show_video_view () {
            stack.set_visible_child_name ("video");
            record_btn.sensitive = true;
            update_status (recorder.is_recording () ? "正在录制" : "已连接手机摄像头");
            update_record_button ();
        }

        private void show_mic_view () {
            stack.set_visible_child_name ("mic");
            level_bar.value = 0.0;
            record_btn.sensitive = true;
            update_record_button ();
        }

        private void show_qr_view () {
            stack.set_visible_child_name ("qr");
            picture.paintable = null;
            monitor_switch.set_active (false);
            level_bar.value = 0.0;
            record_btn.sensitive = false;
            update_record_button ();
        }

        private void update_status (string text) {
            status_label.set_text (text);
        }

        private void update_record_button () {
            bool rec = (rec_fd >= 0) || recorder.is_recording ();
            record_btn.set_label (rec ? "■  停止录制" : "●  录制");
        }

        private void on_record_clicked () {
            if (session_mode == "audio" || rec_fd >= 0) {
                on_record_wav ();
            } else {
                on_record_video ();
            }
        }

        private void on_record_video () {
            if (recorder.is_recording ()) {
                recorder.stop_record ();
                update_record_button ();
                status_label.set_text (recorder.status_text);
            } else {
                if (!session_active || session_mode != "video") return;
                var caps = last_sample_caps;
                if (caps == null) {
                    status_label.set_text ("尚未收到画面帧，稍候再试");
                    return;
                }
                string path = recorder.start_record (caps);
                update_record_button ();
                if (path == "") {
                    status_label.set_text (recorder.status_text);
                } else {
                    status_label.set_text ("正在录制 → " + path);
                }
            }
        }

        private void on_record_wav () {
            if (rec_fd >= 0) {
                string saved = stop_record_file ();
                update_record_button ();
                if (saved != "") {
                    update_status ("已保存录音: " + saved);
                }
                return;
            }
            if (!session_active || session_mode != "audio") {
                return;
            }
            string dir = Environment.get_user_special_dir (UserDirectory.MUSIC);
            if (dir == null || dir == "") {
                dir = Path.build_filename (Environment.get_home_dir (), "Music");
            }
            DirUtils.create_with_parents (dir, 0755);
            string stamp = new DateTime.now_local ().format ("%Y%m%d-%H%M%S");
            string path = Path.build_filename (dir, "phone-cam-mic-" + stamp + ".wav");
            int n = 2;
            while (FileUtils.test (path, FileTest.EXISTS)) {
                path = Path.build_filename (dir, "phone-cam-mic-" + stamp + "-" + n.to_string () + ".wav");
                n++;
            }
            int fd = PhoneCamMic.wav_open (path);
            if (fd < 0) {
                update_status ("无法创建录音文件: " + path);
                return;
            }
            rec_mutex.lock ();
            rec_fd = fd;
            rec_path = path;
            rec_mutex.unlock ();
            update_record_button ();
            update_status ("正在录音 → " + path);
        }

        /* 只操作 rec_mutex 与文件句柄，不碰 GTK，可在持有 session_lock 时安全调用 */
        private string stop_record_file () {
            rec_mutex.lock ();
            int fd = rec_fd;
            rec_fd = -1;
            string path = rec_path;
            rec_path = "";
            rec_mutex.unlock ();
            if (fd >= 0) {
                PhoneCamMic.wav_close (fd);
                return path;
            }
            return "";
        }

        // 必须在 session_lock 已持有的情况下调用
        private void teardown_internal (string reason) {
            session_active = false;
            session_mode = "";
            current_cid = "";
            last_sample_caps = null;
            monitor_valve = null;
            latest_rms = 0.0;
            last_audio_us = 0;
            audio_idle_shown = false;

            string saved_wav = stop_record_file ();
            if (recorder.is_recording ()) {
                recorder.stop_record ();
            }

            var pl = pipeline;
            pipeline = null;
            web = null;
            paint_sink = null;
            if (pl != null) {
                pl.set_state (Gst.State.NULL);
            }

            bool restore = default_applied;
            default_applied = false;
            Idle.add (() => {
                if (restore && vmic_ok) {
                    vmic.restore_default ();
                }
                video_shown = false;
                show_qr_view ();
                if (saved_wav != "") {
                    update_status ("已保存录音: " + saved_wav);
                } else if (recorder.status_text != "" && recorder.status_text.has_prefix ("已保存")) {
                    update_status (recorder.status_text);
                    recorder.clear_status ();
                } else if (reason != "") {
                    update_status (reason);
                } else if (vmic_ok) {
                    update_status ("f45mic 已就绪，等待手机扫码或选择模式…");
                } else {
                    update_status ("等待手机扫码连接…");
                }
                return false;
            });
        }

        public void shutdown () {
            if (cleaned) return;
            cleaned = true;
            closing = true;
            if (timer_source != 0) {
                GLib.Source.remove (timer_source);
                timer_source = 0;
            }
            if (level_source != 0) {
                GLib.Source.remove (level_source);
                level_source = 0;
            }
            session_lock.lock ();
            teardown_internal ("");
            session_lock.unlock ();
            server.stop ();
            if (fifo_fd >= 0) {
                PhoneCamMic.fifo_close (fifo_fd);
                fifo_fd = -1;
            }
            vmic.stop ();
            app.quit ();
        }

        private bool on_close_request () {
            shutdown ();
            return true;
        }
    }

    public class PhoneCamMicApp : Gtk.Application {
        public PhoneCamMicWindow? win = null;

        public PhoneCamMicApp () {
            Object (application_id: "io.github.eexpress.PhoneCamMic",
                    flags: ApplicationFlags.DEFAULT_FLAGS);
        }

        protected override void startup () {
            base.startup ();
            set_accels_for_action ("win.record", {"<Ctrl>r"});
        }

        protected override void activate () {
            if (win == null) {
                win = new PhoneCamMicWindow (this);
            }
            win.present ();
        }

        public void shutdown_app () {
            if (win != null) {
                win.shutdown ();
            } else {
                quit ();
            }
        }
    }

    private static int run_self_test_tone () {
        VirtualMic vmic = new VirtualMic ();
        try {
            vmic.start ();
        } catch (GLib.Error e) {
            printerr ("self-test virtual mic failed: %s\n", e.message);
            return 1;
        }
        int fd = PhoneCamMic.fifo_open (vmic.fifo_path);
        if (fd < 0) {
            vmic.stop ();
            printerr ("self-test fifo open failed\n");
            return 1;
        }

        var pl = new Gst.Pipeline ("self-test-tone");
        var src = Gst.ElementFactory.make ("audiotestsrc", null);
        src.set ("is-live", true);
        src.set ("wave", 0);
        src.set ("freq", 1000.0);
        src.set ("volume", 0.5);
        var conv = Gst.ElementFactory.make ("audioconvert", null);
        var cf = Gst.ElementFactory.make ("capsfilter", null);
        cf.set ("caps", Gst.Caps.from_string ("audio/x-raw,format=S16LE,rate=48000,channels=1,layout=interleaved"));
        var sink = Gst.ElementFactory.make ("appsink", "tone-appsink");
        sink.set ("caps", Gst.Caps.from_string ("audio/x-raw,format=S16LE,rate=48000,channels=1,layout=interleaved"));
        sink.set ("emit-signals", true);
        sink.set ("max-buffers", 4u);
        sink.set ("drop", false);
        sink.set ("sync", false);

        pl.add (src);
        pl.add (conv);
        pl.add (cf);
        pl.add (sink);
        src.link (conv);
        conv.link (cf);
        cf.link (sink);

        var app_sink = (Gst.App.Sink) sink;
        app_sink.new_sample.connect ((unused_arg) => {
            PhoneCamMic.pull_and_write (fd, app_sink, -1);
            return Gst.FlowReturn.OK;
        });

        pl.set_state (Gst.State.PLAYING);
        print ("SELF_TEST_RUNNING source=%s\n", VirtualMic.SOURCE_NAME);
        stdout.flush ();

        var loop = new MainLoop ();
        GLib.Unix.signal_add (Posix.Signal.TERM, () => { loop.quit (); return false; });
        GLib.Unix.signal_add (Posix.Signal.INT, () => { loop.quit (); return false; });
        GLib.Timeout.add_seconds (6, () => { loop.quit (); return false; });
        loop.run ();

        pl.set_state (Gst.State.NULL);
        PhoneCamMic.fifo_close (fd);
        vmic.stop ();
        print ("SELF_TEST_DONE\n");
        return 0;
    }

    public int main (string[] args) {
        Gst.init (ref args);
        foreach (string a in args) {
            if (a == "--self-test-tone") {
                return run_self_test_tone ();
            }
        }
        var app = new PhoneCamMic.PhoneCamMicApp ();
        GLib.Unix.signal_add (Posix.Signal.TERM, () => { app.shutdown_app (); return false; });
        GLib.Unix.signal_add (Posix.Signal.INT, () => { app.shutdown_app (); return false; });
        return app.run (args);
    }
}
