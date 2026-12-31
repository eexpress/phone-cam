namespace PhoneKit {

    public class VirtualMic : GLib.Object {
        public const string SOURCE_NAME = "phone_kit_in";
        /* 实例名默认与常量一致；自测会改成 xxx_selftest，避免卸载正在运行的主程序模块 */
        public string source_name { get; set; default = SOURCE_NAME; }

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
                foreach (string token in row.replace ("\t", " ").split (" ")) {
                    string tk = token.strip ();
                    if (tk == "source_name=" + source_name || tk == "source_name=f45mic"
                        || tk == "source_name=phone_cam_mic" || tk == "source_name=phone_cam_mic_in") {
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

        /* 当前有哪些真实输入源（排除 monitor 与本程序的虚拟麦） */
        private string pick_fallback_source () throws GLib.Error {
            var listing = run_pactl ({ "list", "short", "sources" });
            foreach (string line in listing.split ("\n")) {
                var cols = line.split ("\t");
                if (cols.length < 2) continue;
                string nm = cols[1].strip ();
                if (nm == "" || nm == source_name || nm == SOURCE_NAME || nm.has_suffix (".monitor")) continue;
                return nm;
            }
            return "";
        }

        private bool source_exists (string name) throws GLib.Error {
            if (name == "") return false;
            var listing = run_pactl ({ "list", "short", "sources" });
            foreach (string line in listing.split ("\n")) {
                var cols = line.split ("\t");
                if (cols.length >= 2 && cols[1].strip () == name) return true;
            }
            return false;
        }

        public void start () throws GLib.Error {
            if (active) {
                return;
            }

            // 必须在 load-module 之前记录原默认源
            previous_default = run_pactl ({ "get-default-source" });
            if (previous_default == source_name) {
                previous_default = "";
            }

            string base_dir = Environment.get_user_runtime_dir ();
            if (base_dir == null || base_dir == "") {
                base_dir = "/tmp";
            }
            string dir = Path.build_filename (base_dir, "phone-kit");
            DirUtils.create_with_parents (dir, 0700);
            fifo_path = Path.build_filename (dir, source_name + ".pcm");

            if (FileUtils.test (fifo_path, FileTest.EXISTS)) {
                Posix.unlink (fifo_path);
            }
            if (Posix.mkfifo (fifo_path, 0600) != 0) {
                throw new IOError.FAILED ("创建 FIFO 失败: " + fifo_path);
            }

            remove_stale_modules ();

            /* 清理掉旧模块后，原默认源可能已不存在（例如老名字 f45mic），
               必须换成一个真实存在的输入源，否则整机默认输入会指向空气。 */
            if (previous_default != "" && !source_exists (previous_default)) {
                string fb = pick_fallback_source ();
                if (fb != "") {
                    previous_default = fb;
                    set_default_named (fb);
                } else {
                    previous_default = "";
                }
            }

            string desc_prop = "device.description=虚拟麦克风（phone-kit）";
            string[] load_args = {
                "load-module", "module-pipe-source",
                "source_name=" + source_name,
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
            if (previous_default != "" && previous_default != source_name) {
                set_default_named (previous_default);
                // WirePlumber 异步按优先级重算默认源（pipe-source 默认优先级偏高），
                // 500ms 后再恢复一次，保证扫码空闲页不抢占原麦克风
                GLib.Timeout.add (500, () => {
                    if (active) restore_default ();
                    return false;
                });
                GLib.Timeout.add (1600, () => {
                    if (active) restore_default ();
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

        /* 设备热插拔/模块加载会让 WirePlumber 异步重算默认源，偶尔把虚拟麦顶成默认输入。
           这里做一次廉价的守护：空闲时若发现默认输入被顶掉了，就恢复用户原来的输入。 */
        public void guard_default () {
            if (!active || keep_default) return;
            if (previous_default == "" || previous_default == source_name) return;
            try {
                var cur = run_pactl ({ "get-default-source" });
                if (cur == source_name) {
                    set_default_named (previous_default);
                }
            } catch (GLib.Error ignored) {}
        }

        /* 用户在麦克风模式里主动把虚拟麦设为默认输入时置位，延迟恢复不得覆盖它 */
        private bool keep_default = false;

        public void set_default () {
            if (!active) return;
            keep_default = true;
            set_default_named (source_name);
        }

        public void restore_default () {
            if (keep_default) return;
            if (previous_default != "" && previous_default != source_name) {
                set_default_named (previous_default);
            }
        }

        public void stop () {
            if (!active) {
                return;
            }
            keep_default = false;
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
