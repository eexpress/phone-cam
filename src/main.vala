namespace PhoneCamMic {

    public static void dbg (string msg) {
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
        private Gtk.Button photo_btn;
        private Gtk.Box btn_row;
        private bool keep_view = false;

        private Gtk.LevelBar level_bar;
        private Gtk.Label db_label;
        private Gtk.Switch monitor_switch;

        private HttpServer server;
        private VirtualMic vmic;
        private VirtualPad pad;
        private bool pad_ok = false;
        private Gtk.Label pad_activity_label;
        private string ear_device = "";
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
        private bool photo_requested = false;
        private Gst.Buffer? pending_photo = null;
        private VirtualEar vear = new VirtualEar ();
        private string ear_prev_sink = "";
        private int ear_buf_count = 0;
        private int ear_buf_last = -1;
        private Gst.Pipeline? photo_pipe = null;
        private bool photo_warm_started = false;
        private Gst.Element? photo_src = null;
        private Gst.Element? photo_out = null;
        private Gst.Caps? pending_photo_caps = null;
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
            pad = new VirtualPad ();
            pad_ok = VirtualPad.writable ();

            token = random_token ();
            set_default_size (480, 520);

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
            qr_area.width_request = 280;
            qr_area.height_request = 280;
            qr_area.set_vexpand (true);
            qr_box.append (qr_area);

            var url_label = new Gtk.Label ("");
            url_label.selectable = true;
            url_label.add_css_class ("monospace");
            url_label.set_wrap (true);
            url_label.set_wrap_mode (Pango.WrapMode.CHAR);
            url_label.set_max_width_chars (30);
            qr_box.append (url_label);

            var hint = new Gtk.Label (
                "手机扫码打开网页，在顶部选择「摄像头」「麦克风」「触摸板」或「耳机」\n首次打开如提示证书风险，请选择「继续访问」");
            hint.set_justify (Gtk.Justification.CENTER);
            hint.set_wrap (true);
            hint.set_wrap_mode (Pango.WrapMode.CHAR);
            hint.set_max_width_chars (26);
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
            var mic_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 12);
            mic_box.set_valign (Gtk.Align.CENTER);
            mic_box.set_halign (Gtk.Align.CENTER);
            var icon = new Gtk.Image.from_icon_name ("audio-input-microphone-symbolic");
            icon.set_pixel_size (92);
            mic_box.append (icon);

            var target_label = new Gtk.Label ("输出到<b>虚拟麦克风（phone-cam-mic）</b>\n48 kHz · 单声道 · S16LE");
            target_label.use_markup = true;
            target_label.set_justify (Gtk.Justification.CENTER);
            target_label.set_wrap (true);
            target_label.set_wrap_mode (Pango.WrapMode.CHAR);
            target_label.set_max_width_chars (24);
            target_label.set_halign (Gtk.Align.CENTER);
            mic_box.append (target_label);

            level_bar = new Gtk.LevelBar ();
            level_bar.min_value = 0.0;
            level_bar.max_value = 1.0;
            level_bar.value = 0.0;
            level_bar.set_size_request (220, 12);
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

            /* 麦克风连入即自动设为默认输入、断开恢复，无需用户勾选 */
            stack.add_named (mic_box, "mic");

            // 触摸板页
            var pad_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 16);
            pad_box.set_valign (Gtk.Align.CENTER);
            pad_box.set_halign (Gtk.Align.CENTER);
            var pad_icon = new Gtk.Image.from_icon_name (
                has_icon ("input-touchpad-symbolic") ? "input-touchpad-symbolic" : "input-mouse-symbolic");
            pad_icon.set_pixel_size (92);
            pad_box.append (pad_icon);

            var pad_title = new Gtk.Label (
                "<b>手机触摸板已连接</b>\n\n单指滑动移动光标 · 轻点=左键 · 按住滑动=拖拽\n" +
                "双指滑动=滚动 · 双指轻点=右键 · 三指轻点=中键");
            pad_title.use_markup = true;
            pad_title.set_justify (Gtk.Justification.CENTER);
            pad_title.set_wrap (true);
            pad_box.append (pad_title);

            pad_activity_label = new Gtk.Label ("等待手机手势…");
            pad_activity_label.add_css_class ("dim-label");
            pad_box.append (pad_activity_label);
            stack.add_named (pad_box, "pad");

            // 耳机页（手机播放电脑的声音）
            var ear_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 16);
            ear_box.set_valign (Gtk.Align.CENTER);
            ear_box.set_halign (Gtk.Align.CENTER);
            var ear_icon = new Gtk.Image.from_icon_name (
                has_icon ("audio-headphones-symbolic") ? "audio-headphones-symbolic" : "audio-speakers-symbolic");
            ear_icon.set_pixel_size (92);
            ear_box.append (ear_icon);

            var ear_title = new Gtk.Label (
                "<b>手机正在当耳机用</b>\n\n电脑上播放的声音会实时送到手机\n" +
                "手机端可调音量，戴耳机听更清楚\n\n已切换到虚拟耳机（phone-cam-mic）");
            ear_title.use_markup = true;
            ear_title.set_justify (Gtk.Justification.CENTER);
            ear_title.set_wrap (true);
            ear_box.append (ear_title);
            stack.add_named (ear_box, "ear");

            root.append (stack);

            status_label = new Gtk.Label ("");
            status_label.max_width_chars = 62;
            var status_attrs = new Pango.AttrList ();
            status_attrs.insert (Pango.attr_scale_new (Pango.Scale.SMALL));
            status_label.set_attributes (status_attrs);
            status_label.ellipsize = Pango.EllipsizeMode.END;
            root.append (status_label);

            btn_row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 12);
            btn_row.set_halign (Gtk.Align.CENTER);
            btn_row.set_size_request (-1, 34);
            photo_btn = new Gtk.Button.with_label ("📷  拍照");
            photo_btn.set_size_request (130, -1);
            photo_btn.sensitive = false;
            photo_btn.visible = false;
            photo_btn.clicked.connect (on_photo_clicked);
            var photo_action = new GLib.SimpleAction ("photo", null);
            photo_action.activate.connect (() => on_photo_clicked ());
            add_action (photo_action);
            btn_row.append (photo_btn);
            record_btn = new Gtk.Button.with_label ("●  录制");
            record_btn.set_size_request (150, -1);
            record_btn.sensitive = false;
            record_btn.clicked.connect (on_record_clicked);
            var record_action = new GLib.SimpleAction ("record", null);
            record_action.activate.connect (() => on_record_clicked ());
            add_action (record_action);
            btn_row.append (record_btn);
            root.append (btn_row);

            // 启动虚拟麦模块（常驻虚拟麦克风，未连接麦克风模式时不抢占默认输入）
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
            server.on_pad_open = handle_pad_open;
            server.on_pad_line = handle_pad_line;
            server.on_pad_close = handle_pad_close;

            try {
                server.start ();
                string ip = detect_lan_ip ();
                url = "https://" + ip + ":" + server.get_port ().to_string () + "/?t=" + token;
                qr.encode (url);
                url_label.set_text (url);
                if (!pad_ok) {
                    status_label.set_text ("虚拟触摸板不可用（/dev/uinput 不可写），等待手机扫码…");
                } else {
                    status_label.set_text (vmic_ok
                        ? ""
                        : "虚拟麦克风初始化失败（摄像头与触摸板可用）");
                }
            } catch (GLib.Error e) {
                status_label.set_text ("HTTPS 服务启动失败: " + e.message);
            }

            if (Environment.get_variable ("PHONE_CAM_MIC_PRINT_URL") != null) {
                print (url + "\n");
                stdout.flush ();
            }

            vear.ensure_sink ();
            GLib.Timeout.add (1500, () => {
                dbg ("win: " + get_width ().to_string () + "x" + get_height ().to_string ());
                return false;
            });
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
            } else if (mp == "ear" || mp == "headphone") {
                mode = "ear";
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

            keep_view = (session_active || session_mode != "");
            teardown_internal ("");
            current_cid = cid;
            last_ping_us = GLib.get_monotonic_time ();
            session_mode = mode;
            dbg ("offer: mode=" + mode + " sdp=" + offer_sdp.length.to_string () + "B");

            string[] required;
            if (mode == "audio") {
                if (!vmic_ok || fifo_fd < 0) {
                    session_mode = "";
                    session_lock.unlock ();
                    Idle.add (() => { update_status ("虚拟麦克风不可用，无法使用麦克风模式"); return false; });
                    return null;
                }
                required = { "webrtcbin", "nicesink", "nicesrc", "rtpopusdepay", "opusdec", "pulsesink" };
            } else if (mode == "ear") {
                required = { "webrtcbin", "nicesink", "nicesrc", "opusenc", "rtpopuspay", "pulsesrc" };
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

            string pipe_name = mode == "audio" ? "phone-cam-mic-audio"
                             : (mode == "ear" ? "phone-cam-mic-ear" : "phone-cam-mic-video");
            var pl = new Gst.Pipeline (pipe_name);
            var w = Gst.ElementFactory.make ("webrtcbin", "web");
            if (w == null) {
                session_mode = "";
                session_lock.unlock ();
                return null;
            }
            pl.add (w);

            bool built = true;
            if (mode == "audio") {
                built = build_audio_output_branch (pl);
            } else if (mode == "video") {
                built = build_preview_and_record_branches (pl);
            }
            // 耳机模式：发送支路必须等 answer 落地（webrtcbin 才有 sink pad）后再接，见下方
            if (!built) {
                pl.set_state (Gst.State.NULL);
                session_mode = "";
                session_lock.unlock ();
                return null;
            }

            w.pad_added.connect ((pad) => {
                if (mode == "audio") {
                    on_audio_pad_added (pl, pad);
                } else if (mode == "video") {
                    on_video_pad_added (pl, pad);
                }
            });

            var bus = pl.get_bus ();
            bus.add_watch (GLib.Priority.DEFAULT, (b, msg) => {
                if (msg.type == Gst.MessageType.ERROR) {
                    GLib.Error? gerr = null;
                    string? dbg_info = null;
                    msg.parse_error (out gerr, out dbg_info);
                    dbg ("pipeline ERROR: " + (gerr != null ? gerr.message : "?") + " | " + (dbg_info ?? ""));
                } else if (msg.type == Gst.MessageType.WARNING) {
                    GLib.Error? gerr = null;
                    string? dbg_info = null;
                    msg.parse_warning (out gerr, out dbg_info);
                    dbg ("pipeline WARNING: " + (gerr != null ? gerr.message : "?"));
                }
                return true;
            });

            pipeline = pl;
            web = w;
            pl.set_state (Gst.State.PLAYING);

            string? err = null;
            string? answer = PhoneCamMic.answer_offer_ex (w, offer_sdp, mode == "ear", out err);
            if (answer == null) {
                teardown_internal ("");
                session_lock.unlock ();
                string emsg = "应答失败: " + (err ?? "未知错误");
                Idle.add (() => { update_status (emsg); return false; });
                return null;
            }

            dbg ("offer sdp:\n" + offer_sdp);
            dbg ("answer sdp:\n" + answer);
            if (mode == "ear" && !build_ear_send_branch (pl, w)) {
                teardown_internal ("");
                session_lock.unlock ();
                Idle.add (() => { update_status ("无法采集电脑声音输出（默认输出设备没有 monitor 源）"); return false; });
                return null;
            }

            if (mode == "ear") {
                set_ear_payload_type (pl, answer);
                /* 耳机模式：会话内把默认输出切到「虚拟耳机」，断开时切回原设备 */
                ear_prev_sink = vear.start_session ();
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
                        if (vmic_ok) {
                            vmic.set_default ();
                            default_applied = true;
                        }
                    } else if (connected_mode == "ear") {
                        show_ear_view ();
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
                    if (!photo_warm_started) {
                        photo_warm_started = true;
                        var warm_caps = sample.get_caps ();
                        GLib.Idle.add (() => { photo_pipe_ensure (warm_caps); return false; });
                    }
                    if (photo_requested) {
                        photo_requested = false;
                        pending_photo = (Gst.Buffer) sample.get_buffer ().copy ();
                        pending_photo_caps = sample.get_caps ();
                        GLib.Idle.add (() => { save_pending_photo (); return false; });
                    }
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

            dbg ("preview+record branches OK");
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
            dbg ("video pad added: enc=" + enc);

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
                dbg ("video: pad→queue link FAILED");
                return;
            }
            if (!q.link (depay) || !depay.link (dec) || !dec.link (conv) || !conv.link (tee)) {
                dbg ("video: decode chain link FAILED (q→depay→dec→conv→tee)");
                return;
            }
            dbg ("video: decode chain linked");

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


        // ---------------- 耳机管线（电脑系统声音 → 手机） ----------------

        /* rtpopuspay 默认 pt=96，但浏览器 offer 里 opus 常用 111：发出的 RTP 包头 PT
           与 SDP 商定的不一致会被对端直接丢弃（听感就是“连上了但没声音”）。
           这里以 answer SDP 里实际写出的 opus payload type 为准把它对齐。 */
        private void set_ear_payload_type (Gst.Pipeline pl, string answer) {
            var pay = pl.get_by_name ("ear-pay");
            if (pay == null) return;
            try {
                var re = new GLib.Regex ("(?i)a=rtpmap:(\\d+) opus/48000");
                GLib.MatchInfo mi;
                if (re.match (answer, 0, out mi)) {
                    int pt = int.parse (mi.fetch (1));
                    pay.set ("pt", pt);
                    dbg ("ear: rtpopuspay pt = " + pt.to_string ());
                } else {
                    dbg ("ear: answer 里没找到 opus rtpmap，保持默认 pt");
                }
            } catch (GLib.Error e) {
                dbg ("ear: 解析 answer pt 失败: " + e.message);
            }
        }

        /* 必须在 answer 落地之后再调用：此刻 webrtcbin 才有 sink_0 可以接编码支路 */
        private bool build_ear_send_branch (Gst.Pipeline pl, Gst.Element w) {
            string device = vear.capture_device ();
            if (device == "") {
                dbg ("ear: no capture device (虚拟耳机 sink 与默认输出 monitor 都不可用)");
                return false;
            }
            dbg ("ear: 采集源 = " + device);

            var src = Gst.ElementFactory.make ("pulsesrc", "ear-src");
            var q = Gst.ElementFactory.make ("queue", "ear-q");
            var conv = Gst.ElementFactory.make ("audioconvert", "ear-conv");
            var res = Gst.ElementFactory.make ("audioresample", "ear-res");
            var cf = Gst.ElementFactory.make ("capsfilter", "ear-cf");
            var enc = Gst.ElementFactory.make ("opusenc", "ear-enc");
            var pay = Gst.ElementFactory.make ("rtpopuspay", "ear-pay");
            if (src == null || q == null || conv == null || res == null ||
                cf == null || enc == null || pay == null) {
                return false;
            }

            src.set ("device", device);
            q.set ("max-size-buffers", 8u);
            q.set ("max-size-time", 100000000UL);
            cf.set ("caps", Gst.Caps.from_string ("audio/x-raw,format=S16LE,rate=48000,channels=2,layout=interleaved"));
            enc.set ("bitrate", 128000);

            pl.add (src);
            pl.add (q);
            pl.add (conv);
            pl.add (res);
            pl.add (cf);
            pl.add (enc);
            pl.add (pay);

            if (!src.link (q) || !q.link (conv) || !conv.link (res) ||
                !res.link (cf) || !cf.link (enc) || !enc.link (pay)) {
                dbg ("ear: element link FAILED");
                return false;
            }

            Gst.Pad? sink_pad = null;
            for (int i = 0; i < 4 && sink_pad == null; i++) {
                sink_pad = w.get_static_pad ("sink_" + i.to_string ());
            }
            if (sink_pad == null) {
                dbg ("ear: webrtcbin has no sink pad");
                return false;
            }
            if (pay.get_static_pad ("src").link (sink_pad) != Gst.PadLinkReturn.OK) {
                dbg ("ear: pay → webrtcbin link FAILED");
                return false;
            }
            /* 诊断：统计真正进入 webrtcbin 的 RTP 包，隔几秒打一次 */
            ear_buf_count = 0;
            sink_pad.add_probe (Gst.PadProbeType.BUFFER, (pad, info) => {
                ear_buf_count++;
                return Gst.PadProbeReturn.OK;
            });

            foreach (var e in new Gst.Element[] { src, q, conv, res, cf, enc, pay }) {
                e.sync_state_with_parent ();
            }
            ear_device = device;
            dbg ("ear: capturing " + device);
            return true;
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

        private void handle_stop (string cid, bool switching) {
            Idle.add (() => {
                session_lock.lock ();
                if (cid == "" || cid == current_cid) {
                    if (switching) keep_view = true;
                    teardown_internal ("");
                }
                session_lock.unlock ();
                return false;
            });
        }

        // ---------------- 触摸板会话（WebSocket 工作线程） ----------------

        private bool handle_pad_open (string cid) {
            session_lock.lock ();
            if (closing) {
                session_lock.unlock ();
                return false;
            }
            keep_view = (session_active || session_mode != "");
            teardown_internal ("");
            if (!pad_ok || !pad.ensure_open ()) {
                pad_ok = false;
                session_lock.unlock ();
                Idle.add (() => {
                    update_status ("虚拟触摸板不可用：/dev/uinput 不可写（需要 root 加 udev 规则）");
                    return false;
                });
                return false;
            }
            current_cid = cid;
            last_ping_us = GLib.get_monotonic_time ();
            session_mode = "pad";
            session_active = true;
            session_lock.unlock ();
            Idle.add (() => {
                session_lock.lock ();
                bool still = session_active && session_mode == "pad";
                session_lock.unlock ();
                if (still) {
                    show_pad_view ();
                }
                return false;
            });
            return true;
        }

        private void handle_pad_close (string cid) {
            Idle.add (() => {
                session_lock.lock ();
                if (session_mode == "pad" && (cid == "" || cid == current_cid)) {
                    teardown_internal ("手机触摸板已断开，等待重新扫码…");
                }
                session_lock.unlock ();
                return false;
            });
        }

        private void handle_pad_line (string cid, string line) {
            session_lock.lock ();
            bool mine = session_active && session_mode == "pad" && (cid == "" || cid == current_cid);
            session_lock.unlock ();
            if (!mine) {
                return;
            }
            last_ping_us = GLib.get_monotonic_time ();

            string[] f = line.split (",");
            if (f.length == 0) {
                return;
            }
            string kind = f[0].strip ();
            if (kind == "p") {
                return; // 心跳
            }
            if (kind == "m" && f.length >= 3) {
                pad.move (double.parse (f[1]), double.parse (f[2]));
            } else if (kind == "b" && f.length >= 3) {
                uint16 code = (uint16) int.parse (f[1]);
                pad.button (code, f[2].strip () == "1");
                dbg ("pad button " + f[1] + " -> " + f[2]);
                string name = button_name (code);
                bool down = f[2].strip () == "1";
                Idle.add (() => {
                    pad_activity_label.set_text (down ? name + " 按下" : name + " 松开");
                    return false;
                });
            } else if (kind == "c" && f.length >= 2) {
                uint16 code = (uint16) int.parse (f[1]);
                pad.click (code);
                dbg ("pad click " + f[1]);
                string name = button_name (code);
                Idle.add (() => {
                    pad_activity_label.set_text (name + " 单击");
                    return false;
                });
            } else if (kind == "s" && f.length >= 2) {
                double v = double.parse (f[1]);
                double h = f.length >= 3 ? double.parse (f[2]) : 0.0;
                pad.scroll (v, h);
                dbg ("pad scroll %.2f %.2f".printf (v, h));
                Idle.add (() => {
                    pad_activity_label.set_text ("滚动");
                    return false;
                });
            }
        }

        private static string button_name (uint16 code) {
            if (code == 0x110) return "左键";
            if (code == 0x111) return "右键";
            if (code == 0x112) return "中键";
            return "按键";
        }

        private static bool has_icon (string name) {
            var display = Gdk.Display.get_default ();
            if (display == null) {
                return false;
            }
            return Gtk.IconTheme.get_for_display (display).has_icon (name);
        }

        private int watchdog_ticks = 0;

        private bool on_watchdog () {
            if (!session_lock.trylock ()) {
                return true;
            }
            watchdog_ticks++;
            /* 每 3 秒守一次默认输入，防止虚拟麦被 WirePlumber 顶成默认（麦克风模式除外） */
            if (watchdog_ticks % 3 == 0 && session_mode != "audio") {
                vmic.guard_default ();
            }
            bool pad_timeout = false;
            if (session_active && session_mode == "pad") {
                int64 idle_us = GLib.get_monotonic_time () - last_ping_us;
                if (idle_us > 10 * GLib.TimeSpan.SECOND) {
                    teardown_internal ("触摸板心跳超时，等待重新扫码…");
                    pad_timeout = true;
                }
            } else if (session_active && pipeline != null && web != null) {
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
            if (pad_timeout) {
                server.stop_pad ();
            }
            return true;
        }

        private bool on_level_tick () {
            if (session_active && session_mode == "ear" && ear_buf_count != ear_buf_last) {
                ear_buf_last = ear_buf_count;
                dbg ("ear: 已送入 webrtcbin " + ear_buf_count.to_string () + " 个 RTP 包");
            }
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
                update_status ("正在通过虚拟麦克风（phone-cam-mic）输出声音");
            }
            return true;
        }

        // ---------------- 主线程 UI 操作 ----------------

        private void show_video_view () {
            dbg ("view: video");
            stack.set_visible_child_name ("video");
            photo_btn.visible = true;
            photo_btn.sensitive = true;
            record_btn.visible = true;
            record_btn.sensitive = true;
            update_record_button ();
        }

        private void show_mic_view () {
            dbg ("view: mic");
            stack.set_visible_child_name ("mic");
            level_bar.value = 0.0;
            photo_btn.visible = false;
            photo_btn.sensitive = false;
            record_btn.visible = true;
            record_btn.sensitive = true;
            update_status ("");
            update_record_button ();
        }

        private void show_qr_view () {
            dbg ("view: qr");
            stack.set_visible_child_name ("qr");
            picture.paintable = null;
            monitor_switch.set_active (false);
            level_bar.value = 0.0;
            photo_btn.visible = false;
            record_btn.visible = false;
            record_btn.sensitive = false;
            update_record_button ();
        }

        private void show_pad_view () {
            dbg ("view: pad");
            stack.set_visible_child_name ("pad");
            pad_activity_label.set_text ("等待手机手势…");
            photo_btn.visible = false;
            record_btn.visible = false;
            record_btn.sensitive = false;
            update_record_button ();
        }

        private void show_ear_view () {
            dbg ("view: ear");
            stack.set_visible_child_name ("ear");
            photo_btn.visible = false;
            record_btn.visible = false;
            record_btn.sensitive = false;
            update_record_button ();
            update_status ("");
        }

        /* 提示里的绝对路径统一显示成 ~ 开头，避免把长家目录糊在状态栏里 */
        private static string tildify (string text) {
            string home = Environment.get_home_dir ();
            if (home == "" || text == "") return text;
            return text.replace (home, "~");
        }

        private void update_status (string text) {
            string shown = tildify (text);
            status_label.set_text (shown);
        }

        private void update_record_button () {
            bool rec = (rec_fd >= 0) || recorder.is_recording ();
            bool audio = (session_mode == "audio");
            if (rec) {
                record_btn.set_label (audio ? "■  停止录音" : "■  停止录制");
            } else {
                record_btn.set_label (audio ? "●  录音" : "●  录制");
            }
        }

        /* 拍照不参与摄像头管线：点一下只是置个标志，由录制分支的回调复制当前这一帧，
           再用一次性小管线编码成 JPEG。拍照失败绝不会影响预览与录制。 */
        private void on_photo_clicked () {
            session_lock.lock ();
            bool ok = session_active && session_mode == "video";
            session_lock.unlock ();
            if (!ok) {
                update_status ("当前不是摄像头模式");
                return;
            }
            photo_requested = true;
            update_status ("拍照中…");
            GLib.Timeout.add (2000, () => {
                if (photo_requested) {
                    photo_requested = false;
                    update_status ("拍照失败：没有收到画面帧");
                }
                return false;
            });
        }

        /* 拍照用的独立小管线：第一次点的时候建好并等它真正进 PLAYING（首帧编码初始化慢，
           以前没等状态就 push 会被 appsrc 拒掉，表现成“编码 JPEG 超时”）。之后常驻复用，
           每拍一张只 push 一帧、pull 一帧，不碰预览/录制管线。 */
        private bool photo_pipe_ensure (Gst.Caps caps) {
            if (photo_pipe != null) {
                if (photo_src != null) {
                    photo_src.set ("caps", caps);
                }
                return true;
            }
            var pl = new Gst.Pipeline ("photo-encode");
            var src = Gst.ElementFactory.make ("appsrc", "photo-src");
            var enc = Gst.ElementFactory.make ("jpegenc", "photo-enc");
            var jsink = Gst.ElementFactory.make ("appsink", "photo-out");
            if (src == null || enc == null || jsink == null) return false;
            src.set ("caps", caps);
            src.set ("format", 2);              /* Gst.Format.TIME */
            src.set ("is-live", false);
            jsink.set ("caps", Gst.Caps.from_string ("image/jpeg"));
            jsink.set ("max-buffers", 1u);
            jsink.set ("sync", false);
            jsink.set ("emit-signals", false);
            pl.add (src); pl.add (enc); pl.add (jsink);
            if (!src.link (enc) || !enc.link (jsink)) { pl.set_state (Gst.State.NULL); return false; }
            pl.set_state (Gst.State.PLAYING);

            Gst.State cur = Gst.State.VOID_PENDING;
            Gst.State pend = Gst.State.VOID_PENDING;
            pl.get_state (out cur, out pend, (Gst.ClockTime) (3 * GLib.TimeSpan.SECOND));
            if (cur != Gst.State.PLAYING) {
                /* get_state 常会提前返回 READY（切换是异步的），这里只记日志，不判失败：
                   实测在 READY 下 push 依然能正常编码出 JPEG。 */
                dbg ("photo: pipe state=" + cur.to_string () + "（继续尝试 push）");
            }
            photo_pipe = pl;
            photo_src = src;
            photo_out = jsink;
            dbg ("photo: pipe ready");
            return true;
        }

        private void photo_pipe_destroy () {
            if (photo_pipe != null) {
                photo_pipe.set_state (Gst.State.NULL);
            }
            photo_pipe = null;
            photo_src = null;
            photo_out = null;
        }

        private void save_pending_photo () {
            var buf = pending_photo;
            var caps = pending_photo_caps;
            pending_photo = null;
            pending_photo_caps = null;
            photo_warm_started = false;
            photo_pipe_destroy ();
            if (buf == null || caps == null) {
                update_status ("拍照失败：画面帧为空");
                return;
            }
            if (!photo_pipe_ensure (caps)) {
                update_status ("拍照失败：编码管线启动失败");
                return;
            }

            var ok_push = PhoneCamMic.src_push_buffer (photo_src, buf);
            var jpeg = ((Gst.App.Sink) photo_out).try_pull_sample ((Gst.ClockTime) (2 * GLib.TimeSpan.SECOND));
            if (jpeg == null) {
                /* 兜底：发 EOS 逼 jpegenc 吐帧；发过 EOS 后这条管线不能复用，销毁下次重建 */
                dbg ("photo: pull 失败（push=" + ok_push.to_string () + "），改用 EOS 兜底");
                PhoneCamMic.src_end_of_stream (photo_src);
                jpeg = ((Gst.App.Sink) photo_out).try_pull_sample ((Gst.ClockTime) (2 * GLib.TimeSpan.SECOND));
                photo_pipe_destroy ();
            }
            if (jpeg == null) {
                update_status ("拍照失败：编码 JPEG 超时");
                return;
            }
            var jbuf = jpeg.get_buffer ();
            if (jbuf == null) {
                update_status ("拍照失败：JPEG 数据为空");
                return;
            }

            string dir_s = Environment.get_user_special_dir (UserDirectory.PICTURES);
            if (dir_s == null || dir_s == "") {
                dir_s = Path.build_filename (Environment.get_home_dir (), "图片");
            }
            DirUtils.create_with_parents (dir_s, 0755);
            string stamp = new DateTime.now_local ().format ("%Y%m%d-%H%M%S");
            string path = Path.build_filename (dir_s, "phone-cam-mic-" + stamp + ".jpg");
            int n = 2;
            while (FileUtils.test (path, FileTest.EXISTS)) {
                path = Path.build_filename (dir_s, "phone-cam-mic-" + stamp + "-" + n.to_string () + ".jpg");
                n++;
            }

            Gst.MapInfo info;
            if (!jbuf.map (out info, Gst.MapFlags.READ)) {
                update_status ("拍照失败：无法读取 JPEG 数据");
                return;
            }
            bool wrote = false;
            try {
                FileUtils.set_contents (path, (string) info.data, (ssize_t) info.size);
                wrote = true;
            } catch (GLib.Error e) {
                dbg ("photo save failed: " + e.message);
            }
            jbuf.unmap (info);
            update_status (wrote ? ("已保存照片: " + path) : ("拍照失败：无法写入 " + path));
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
            photo_requested = false;
            pending_photo = null;
            pending_photo_caps = null;
            latest_rms = 0.0;
            last_audio_us = 0;
            audio_idle_shown = false;
            ear_device = "";
            if (ear_prev_sink != "") {
                vear.end_session (ear_prev_sink);
                ear_prev_sink = "";
            }

            pad.release_all ();
            server.stop_pad ();
            if (reason != "") {
                dbg ("teardown: " + reason);
            }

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
                if (keep_view) {
                    dbg ("teardown: 保持当前页面（手机在切换模式）");
                } else {
                    show_qr_view ();
                }
                keep_view = false;
                if (saved_wav != "") {
                    update_status ("已保存录音: " + saved_wav);
                } else if (recorder.status_text != "" && recorder.status_text.has_prefix ("已保存")) {
                    update_status (recorder.status_text);
                    recorder.clear_status ();
                } else if (reason != "") {
                    update_status (reason);
                } else {
                    update_status ("");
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
            pad.close ();
            if (fifo_fd >= 0) {
                PhoneCamMic.fifo_close (fifo_fd);
                fifo_fd = -1;
            }
            vmic.stop ();
            vear.remove_sink ();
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
        /* 自测用独立源名：不能复用主程序的 phone_cam_mic_in，否则会把它卸载掉 */
        vmic.source_name = VirtualMic.SOURCE_NAME + "_selftest";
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
        print ("SELF_TEST_RUNNING source=%s\n", vmic.source_name);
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

    /* libnice 会尝试用 UPnP 做端口映射（本机只在局域网用，根本不需要），
       每次会话拆除时都会刷出「Error deleting port mapping / Retrieving the description
       document failed」，这些噪音与真实故障无关，这里只过滤这两条。 */
    private static void quiet_upnp_noise () {
        LogLevelFlags lv = LogLevelFlags.LEVEL_WARNING | LogLevelFlags.LEVEL_CRITICAL;
        GLib.Log.set_handler ("", lv, (domain, levels, msg) => {
            if (msg != null && (msg.contains ("port mapping") || msg.contains ("description document"))) {
                return;
            }
            GLib.Log.default_handler (domain, levels, msg);
        });
        GLib.Log.set_handler ("gupnp-control-point", lv, (domain, levels, msg) => {
            if (msg != null && msg.contains ("description document")) return;
            GLib.Log.default_handler (domain, levels, msg);
        });
    }

    public int main (string[] args) {
        quiet_upnp_noise ();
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
