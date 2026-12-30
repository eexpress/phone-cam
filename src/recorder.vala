namespace PhoneCamMic {

    public class VideoRecorder : GLib.Object {
        private Gst.Pipeline? rec_pipeline = null;
        private Gst.Element? rec_src = null;
        private bool recording = false;
        private Mutex mtx;

        public string last_path { get; private set; default = ""; }
        public string status_text { get; private set; default = ""; }
        public int64 started_at { get; private set; default = 0; }

        public VideoRecorder () {
            mtx = Mutex ();
        }

        public bool is_recording () {
            mtx.lock ();
            bool r = recording;
            mtx.unlock ();
            return r;
        }

        public string start_record (Gst.Caps input_caps) {
            mtx.lock ();
            if (recording) {
                mtx.unlock ();
                return "";
            }

            string dir = Environment.get_user_special_dir (UserDirectory.VIDEOS);
            if (dir == null || dir == "") {
                dir = Path.build_filename (Environment.get_home_dir (), "Videos");
            }
            DirUtils.create_with_parents (dir, 0755);

            string stamp = new DateTime.now_local ().format ("%Y%m%d-%H%M%S");
            string file_path = Path.build_filename (dir, "phone-cam-mic-" + stamp + ".mp4");
            int n = 2;
            while (FileUtils.test (file_path, FileTest.EXISTS)) {
                file_path = Path.build_filename (dir,
                    "phone-cam-mic-" + stamp + "-" + n.to_string () + ".mp4");
                n++;
            }

            var pl = new Gst.Pipeline ("phone-cam-mic-record");
            var src_el = Gst.ElementFactory.make ("appsrc", "rec-src");
            var conv = Gst.ElementFactory.make ("videoconvert", "rec-conv");
            Gst.Element? enc = Gst.ElementFactory.make ("x264enc", "rec-enc");
            if (enc != null) {
                enc.set ("bitrate", 4000);
                enc.set ("key-int-max", 30u);
            } else {
                enc = Gst.ElementFactory.make ("openh264enc", "rec-enc");
            }
            var parse = Gst.ElementFactory.make ("h264parse", "rec-parse");
            var mux = Gst.ElementFactory.make ("mp4mux", "rec-mux");
            mux.set ("faststart", true);
            var sink = Gst.ElementFactory.make ("filesink", "rec-sink");
            sink.set ("location", file_path);
            sink.set ("sync", false);

            if (src_el == null || conv == null || enc == null || parse == null ||
                sink == null) {
                mtx.unlock ();
                return "缺少录像编码插件";
            }

            pl.add (src_el);
            pl.add (conv);
            pl.add (enc);
            pl.add (parse);
            pl.add (mux);
            pl.add (sink);

            src_el.set ("caps", input_caps);
            src_el.set ("is-live", true);
            src_el.set ("format", Gst.Format.TIME);
            src_el.set ("do-timestamp", true);

            bool linked = src_el.link (conv) && conv.link (enc) &&
                          enc.link (parse) && parse.link (mux) && mux.link (sink);
            if (!linked) {
                pl.set_state (Gst.State.NULL);
                mtx.unlock ();
                return "录像管线连接失败";
            }

            if (pl.set_state (Gst.State.PLAYING) == Gst.StateChangeReturn.FAILURE) {
                pl.set_state (Gst.State.NULL);
                mtx.unlock ();
                return "录像管线启动失败";
            }

            rec_pipeline = pl;
            rec_src = src_el;
            last_path = file_path;
            status_text = "录制中…";
            started_at = GLib.get_monotonic_time ();
            recording = true;
            mtx.unlock ();
            return file_path;
        }

        // 在 appsink 流线程上调用：只入队 buffer，不做阻塞操作
        public void push_buffer (Gst.Buffer buf) {
            mtx.lock ();
            if (recording && rec_src != null) {
                PhoneCamMic.src_push_buffer (rec_src, buf);
            }
            mtx.unlock ();
        }

        public void stop_record () {
            mtx.lock ();
            if (!recording) {
                mtx.unlock ();
                return;
            }
            recording = false;
            var pl = rec_pipeline;
            var src = rec_src;
            rec_pipeline = null;
            rec_src = null;
            mtx.unlock ();

            if (src != null) {
                PhoneCamMic.src_end_of_stream (src);
            }

            string err = "";
            if (pl != null) {
                var bus = pl.get_bus ();
                Gst.Message? msg = bus.timed_pop_filtered (
                    (Gst.ClockTime) (8 * 1000000000UL),
                    Gst.MessageType.EOS | Gst.MessageType.ERROR);
                if (msg != null) {
                    if (msg.type == Gst.MessageType.ERROR) {
                        GLib.Error? e = null;
                        msg.parse_error (out e, null);
                        err = e != null ? e.message : "编码错误";
                    }
                } else {
                    err = "收尾超时";
                }
                pl.set_state (Gst.State.NULL);
            }

            if (err == "") {
                status_text = "已保存: " + last_path;
            } else {
                status_text = "录像保存异常 (" + err + ")";
            }
        }

        public void clear_status () { status_text = ""; }

        public void abort () {
            mtx.lock ();
            recording = false;
            var pl = rec_pipeline;
            rec_pipeline = null;
            rec_src = null;
            mtx.unlock ();
            if (pl != null) {
                pl.set_state (Gst.State.NULL);
            }
        }
    }
}
