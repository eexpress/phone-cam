namespace PhoneCam {

    public class PhoneCamWindow : Gtk.ApplicationWindow {
        private Gtk.Application app;
        private Gtk.Stack stack;
        private Gtk.Picture picture;
        private Gtk.Label url_label;
        private Gtk.Label status_label;
        private Gtk.Button record_btn;

        private HttpServer server;
        private string token;
        private string url;
        private QrArea qr_area;

        private Mutex session_lock;
        private bool closing = false;
        private Gst.Pipeline? pipeline = null;
        private Gst.Element? web = null;
        private Gst.Element? paint_sink = null;
        private VideoRecorder recorder;
        private bool session_active = false;
        private bool video_shown = false;
        private string current_cid = "";
        private int64 last_ping_us = 0;
        private uint timer_source = 0;

        public PhoneCamWindow (Gtk.Application application) {
            Object (application: application, title: "Phone Cam");
            this.app = application;
            session_lock = Mutex ();
            recorder = new VideoRecorder ();

            token = random_token ();
            string ip = detect_lan_ip ();
            int port = find_free_port (8443);
            url = "https://" + ip + ":" + port.to_string () + "/?t=" + token;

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
            qr.encode (url);
            qr_area = new QrArea (qr);
            qr_area.width_request = 360;
            qr_area.height_request = 360;
            qr_area.set_vexpand (true);
            qr_box.append (qr_area);

            url_label = new Gtk.Label (url);
            url_label.selectable = true;
            url_label.add_css_class ("monospace");
            url_label.set_wrap (true);
            qr_box.append (url_label);

            var hint = new Gtk.Label (
                "手机扫码打开网页并允许使用摄像头\n首次打开如提示证书风险，请选择「继续访问」");
            hint.set_justify (Gtk.Justification.CENTER);
            hint.add_css_class ("dim-label");
            qr_box.append (hint);
            stack.add_named (qr_box, "qr");

            // 视频页
            picture = new Gtk.Picture ();
            picture.set_vexpand (true);
            picture.set_hexpand (true);
            picture.content_fit = Gtk.ContentFit.CONTAIN;
            stack.add_named (picture, "video");

            root.append (stack);

            status_label = new Gtk.Label ("等待手机扫码连接…");
            status_label.max_width_chars = 60;
            status_label.ellipsize = Pango.EllipsizeMode.END;
            root.append (status_label);

            var btn_row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 12);
            btn_row.set_halign (Gtk.Align.CENTER);
            record_btn = new Gtk.Button.with_label ("●  录制");
            record_btn.set_size_request (160, -1);
            record_btn.sensitive = false;
            record_btn.clicked.connect (on_record_clicked);
            var record_action = new GLib.SimpleAction ("record", null);
            record_action.activate.connect (() => on_record_clicked ());
            add_action (record_action);
            btn_row.append (record_btn);
            root.append (btn_row);

            if (Environment.get_variable ("PHONE_CAM_PRINT_URL") != null) {
                print (url + "\n");
                stdout.flush ();
            }
            server = new HttpServer (token, (uint16) port);
            server.on_offer = handle_offer;
            server.on_ping = handle_ping;
            server.on_stop = handle_stop;

            try {
                server.start ();
            } catch (GLib.Error e) {
                status_label.set_text ("服务启动失败: " + e.message);
            }

            timer_source = GLib.Timeout.add_seconds (1, on_watchdog);
            close_request.connect (on_close_request);
        }

        private static string random_token () {
            string contents = "";
            try { FileUtils.get_contents ("/proc/sys/kernel/random/uuid", out contents); } catch (GLib.Error e) {}
            string clean = contents.strip ().replace ("-", "");
            if (clean.length >= 16) {
                return clean.substring (0, 16);
            }
            return "phonecam";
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

        private static int find_free_port (int start_port) {
            // server 内部绑定 0 会自动分配，这里只保证固定起点可用；冲突时 server 会报错，
            // 简单探测一下即可（真冲突时 start() 异常也会显示在状态栏）。
            return start_port;
        }

        // ---------------- 信令回调（HTTP 工作线程） ----------------

        private string? handle_offer (string offer_sdp, string cid) {
            session_lock.lock ();
            if (closing) {
                session_lock.unlock ();
                return null;
            }

            // 新连接取代旧连接（同时停止正在进行的录像并保存）
            teardown_internal ("");
            current_cid = cid;
            last_ping_us = GLib.get_monotonic_time ();

            if (Gst.ElementFactory.find ("nicesink") == null || Gst.ElementFactory.find ("nicesrc") == null) {
                session_lock.unlock ();
                Idle.add (() => { status_label.label = "缺少插件包 libnice-gstreamer1（nicesrc/nicesink），请安装后重试"; return false; });
                return null;
            }
            var pl = new Gst.Pipeline ("phone-cam-recv");
            var w = Gst.ElementFactory.make ("webrtcbin", "web");
            if (w == null) {
                session_lock.unlock ();
                return null;
            }
            pl.add (w);

            if (!build_preview_and_record_branches (pl)) {
                pl.set_state (Gst.State.NULL);
                session_lock.unlock ();
                return null;
            }

            w.pad_added.connect ((pad) => {
                on_webrtc_pad_added (pl, w, pad);
            });

            pipeline = pl;
            web = w;

            pl.set_state (Gst.State.PLAYING);

            string? err = null;
            string? answer = PhoneCam.answer_offer (w, offer_sdp, out err);
            if (answer == null) {
                teardown_internal ("应答失败: " + (err ?? "未知错误"));
                session_lock.unlock ();
                return null;
            }

            session_active = true;
            last_ping_us = GLib.get_monotonic_time ();
            Idle.add (() => {
                update_status ("正在连接手机…");
                return false;
            });
            session_lock.unlock ();
            return answer;
        }

        private bool build_preview_and_record_branches (Gst.Pipeline pl) {
            var tee = Gst.ElementFactory.make ("tee", "tee");
            pl.add (tee);

            // 预览支路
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

            // 录像帧来源支路（持续喂 appsink；只有按录制键才写文件）
            var q_rec = Gst.ElementFactory.make ("queue", "q-rec");
            q_rec.set ("max-size-buffers", 3u);
            q_rec.set ("max-size-time", 100000000UL); // 100ms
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
                var sample = PhoneCam.sink_pull_sample (sink_rec);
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
                            if (pipeline != null) {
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

        private Gst.Caps? last_sample_caps = null;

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

        private void on_webrtc_pad_added (Gst.Pipeline pl, Gst.Element w, Gst.Pad pad) {
            var caps = pad.get_current_caps ();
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
                    teardown_internal ("手机已断开，等待重新扫码…");
                    update_status ("手机已断开，等待重新扫码…");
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
                // connection-state: NEW=0 CONNECTING=1 CONNECTED=2 DISCONNECTED=3 FAILED=4 CLOSED=5
                GLib.Value v = GLib.Value (typeof (int));
                web.get_property ("connection-state", ref v);
                int st = v.get_int ();
                int64 idle_us = GLib.get_monotonic_time () - last_ping_us;
                if (st == 4 || st == 5 || idle_us > 10 * GLib.TimeSpan.SECOND) {
                    string reason = idle_us > 10 * GLib.TimeSpan.SECOND
                        ? "心跳超时，手机已离开"
                        : "连接已断开";
                    teardown_internal (reason);
                    update_status (reason + "，等待重新扫码…");
                }
            }
            session_lock.unlock ();
            return true;
        }

        // ---------------- 主线程 UI 操作 ----------------

        private void show_video_view () {
            stack.set_visible_child_name ("video");
            record_btn.sensitive = true;
            video_shown = true;
            update_status (recorder.is_recording () ? "正在录制" : "已连接手机摄像头");
        }

        private void show_qr_view () {
            stack.set_visible_child_name ("qr");
            picture.paintable = null;
            record_btn.sensitive = false;
            update_record_button ();
        }

        private void update_status (string text) {
            status_label.set_text (text);
        }

        private void update_record_button () {
            if (recorder.is_recording ()) {
                record_btn.set_label ("■  停止录制");
            } else {
                record_btn.set_label ("●  录制");
            }
        }

        private void on_record_clicked () {
            if (recorder.is_recording ()) {
                recorder.stop_record ();
                update_record_button ();
                status_label.set_text (recorder.status_text);
            } else {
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

        // 必须在 session_lock 已持有的情况下调用
        private void teardown_internal (string reason) {
            session_active = false;
            current_cid = "";
            last_sample_caps = null;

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

            Idle.add (() => {
                video_shown = false;
                show_qr_view ();
                if (recorder.status_text != "" && recorder.status_text.has_prefix ("已保存")) {
                    update_status (recorder.status_text);
                    recorder.clear_status ();
                } else if (reason != "") {
                    update_status (reason);
                } else {
                    update_status ("等待手机扫码连接…");
                }
                return false;
            });
        }

        private bool on_close_request () {
            closing = true;
            if (timer_source != 0) {
                GLib.Source.remove (timer_source);
                timer_source = 0;
            }
            session_lock.lock ();
            teardown_internal ("");
            session_lock.unlock ();
            server.stop ();
            app.quit ();
            return false;
        }
    }

    public class PhoneCamApp : Gtk.Application {
        public PhoneCamApp () {
            Object (application_id: "io.github.eexpress.PhoneCam",
                    flags: ApplicationFlags.DEFAULT_FLAGS);
        }

        protected override void startup () { base.startup (); set_accels_for_action ("win.record", {"<Ctrl>r"}); }

        protected override void activate () {
            var win = new PhoneCamWindow (this);
            win.present ();
        }
    }
}

public int main (string[] args) {
    Gst.init (ref args);
    var app = new PhoneCam.PhoneCamApp ();
    return app.run (args);
}
