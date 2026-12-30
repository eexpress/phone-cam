namespace PhoneCamMic {

    public class VirtualMic : GLib.Object {
        public const string SOURCE_NAME = "f45mic";

        public string fifo_path { get; private set; default = ""; }
        private string module_id = "";
        private string previous_default = "";
        private bool active = false;

        private static string run_cmd (string[] argv, out int exit_code) throws GLib.Error {
            var proc = new Subprocess.newv (argv,
                SubprocessFlags.STDOUT_PIPE | SubprocessFlags.STDERR_PIPE);
            string? out_s = null;
            string? err_s = null;
            proc.communicate_utf8 (null, null, out out_s, out err_s);
            exit_code = proc.get_exit_status ();
            return (out_s ?? "").strip ();
        }

        private static string run_pactl (string[] args) throws GLib.Error {
            string[] full = new string[args.length + 1];
            full[0] = "pactl";
            for (int i = 0; i < args.length; i++) {
                full[i + 1] = args[i];
            }
            int rc = 1;
            string out_s = run_cmd (full, out rc);
            return rc == 0 ? out_s : "";
        }

        private void remove_stale_modules () throws GLib.Error {
            string listing = run_pactl ({ "list", "short", "modules" });
            foreach (string line in listing.split ("\n")) {
                string row = line.strip ();
                if (row == "" || !row.contains ("module-pipe-source")) {
                    continue;
                }
                bool match = false;
                foreach (string token in row.split (" ")) {
                    if (token.strip () == "source_name=" + SOURCE_NAME) {
                        match = true;
                        break;
                    }
                }
                if (match) {
                    string[] cols = row.split ("\t");
                    string mid = cols[0].strip ();
                    if (mid != "") {
                        try { run_pactl ({ "unload-module", mid }); } catch (GLib.Error ignored) {}
                    }
                }
            }
        }

        public void start () throws GLib.Error {
            if (active) {
                return;
            }

            // 必须在 load-module 之前记录原默认源
            previous_default = run_pactl ({ "get-default-source" });
            if (previous_default == SOURCE_NAME) {
                previous_default = "";
            }

            string base_dir = Environment.get_user_runtime_dir ();
            if (base_dir == null || base_dir == "") {
                base_dir = "/tmp";
            }
            string dir = Path.build_filename (base_dir, "phone-cam-mic");
            DirUtils.create_with_parents (dir, 0700);
            fifo_path = Path.build_filename (dir, "f45mic.pcm");

            if (FileUtils.test (fifo_path, FileTest.EXISTS)) {
                Posix.unlink (fifo_path);
            }
            if (Posix.mkfifo (fifo_path, 0600) != 0) {
                throw new IOError.FAILED ("创建 FIFO 失败: " + fifo_path);
            }

            remove_stale_modules ();

            string desc_prop = "device.description=" + SOURCE_NAME;
            string[] load_args = {
                "load-module", "module-pipe-source",
                "source_name=" + SOURCE_NAME,
                "source_properties=" + desc_prop,
                "format=s16le", "rate=48000", "channels=1",
                "file=" + fifo_path
            };
            string mid = run_pactl (load_args);
            if (mid == "" || int.parse (mid) == 0) {
                Posix.unlink (fifo_path);
                throw new IOError.FAILED (
                    "加载 module-pipe-source 失败（请确认 PipeWire Pulse 服务与 pulseaudio-utils 已运行）");
            }

            module_id = mid;
            active = true;
            // 加载 module-pipe-source 会自动把新虚拟源设为默认，这里恢复成进入前的原默认输入
            if (previous_default != "" && previous_default != SOURCE_NAME) {
                set_default_named (previous_default);
                // WirePlumber 异步按优先级重算默认源（pipe-source 默认优先级偏高），
                // 500ms 后再恢复一次，保证扫码空闲页不抢占原麦克风
                GLib.Timeout.add (500, () => {
                    if (active) {
                        restore_default ();
                    }
                    return false;
                });
            }
        }

        private static void write_default_key (string key, string source_name) throws GLib.Error {
            string json = "{\"name\":\"" + source_name + "\"}";
            int rc = 1;
            run_cmd ({ "pw-metadata", "-n", "default", "0", key, json }, out rc);
        }

        private void set_default_named (string source_name) {
            if (source_name == "") return;
            try {
                // 必须先写 configured 再写 default，避免 WirePlumber 用旧 configured 覆盖新默认源
                write_default_key ("default.configured.audio.source", source_name);
                write_default_key ("default.audio.source", source_name);
            } catch (GLib.Error ignored) {}
        }

        public void set_default () {
            if (!active) return;
            set_default_named (SOURCE_NAME);
        }

        public void restore_default () {
            if (previous_default != "" && previous_default != SOURCE_NAME) {
                set_default_named (previous_default);
            }
        }

        public void stop () {
            if (!active) {
                return;
            }
            restore_default ();
            if (module_id != "") {
                try { run_pactl ({ "unload-module", module_id }); } catch (GLib.Error ignored) {}
                module_id = "";
            }
            if (fifo_path != "" && FileUtils.test (fifo_path, FileTest.EXISTS)) {
                Posix.unlink (fifo_path);
            }
            active = false;
        }
    }
}
