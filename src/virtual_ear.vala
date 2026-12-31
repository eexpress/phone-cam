namespace PhoneCamMic {

    /* 虚拟耳机：在 PipeWire 里挂一个 null sink，它会出现在系统「声音」设置里。
       耳机模式连接时把默认输出切到它、断开时切回原设备；采集它的 monitor 推给手机。 */
    public class VirtualEar : GLib.Object {
        public const string SINK_NAME = "phone_cam_mic_out";
        public const string SINK_DESC = "虚拟耳机（phone-cam-mic）";

        private int module_id = -1;

        private static string run_pactl (string[] args) {
            string stdout_s = "";
            try {
                string[] argv = new string[args.length + 1];
                argv[0] = "pactl";
                for (int i = 0; i < args.length; i++) {
                    argv[i + 1] = args[i];
                }
                var proc = new Subprocess.newv (argv,
                    SubprocessFlags.STDOUT_PIPE | SubprocessFlags.STDERR_PIPE);
                string? out_s = null;
                string? err_s = null;
                proc.communicate_utf8 (null, null, out out_s, out err_s);
                stdout_s = (out_s ?? "").strip ();
                if (err_s != null && err_s.strip () != "") {
                    dbg ("pactl " + string.joinv (" ", args) + " -> " + err_s.strip ());
                }
            } catch (GLib.Error e) {
                dbg ("pactl 调用失败: " + e.message);
            }
            return stdout_s;
        }

        public static string default_sink () {
            return run_pactl ({ "get-default-sink" });
        }

        public static string default_sink_monitor () {
            string sink = default_sink ();
            if (sink == "") return "";
            return sink.has_suffix (".monitor") ? sink : sink + ".monitor";
        }

        public bool exists () {
            var list = run_pactl ({ "list", "short", "sinks" });
            foreach (var line in list.split ("\n")) {
                var parts = line.split ("\t");
                if (parts.length >= 2 && parts[1] == SINK_NAME) return true;
            }
            return false;
        }

        /* 启动时调用：保证「虚拟耳机」在声音设置里可见。
           load-module 之后 WirePlumber 会把新 sink 顶成默认输出，这里记录并恢复原默认输出，
           免得程序一启动就把用户的电视/音箱输出抢走。 */
        public void ensure_sink () {
            if (module_id >= 0) return;
            /* 清掉历史遗留旧名（sink_name=phone_cam_mic）残留模块 */
            var mods0 = run_pactl ({ "list", "short", "modules" });
            foreach (var line in mods0.split ("\n")) {
                if (line.contains ("module-null-sink") && line.contains ("sink_name=phone_cam_mic")) {
                    var cols = line.split ("\t");
                    if (cols.length >= 1) {
                        var mid = cols[0].strip ();
                        if (mid != "") run_pactl ({ "unload-module", mid });
                    }
                }
            }
            if (exists ()) {
                /* 复用已有 sink（上次异常退出留下的），认领它的 module 以便退出时清理 */
                var mods = run_pactl ({ "list", "short", "modules" });
                foreach (var line in mods.split ("\n")) {
                    if (line.contains ("sink_name=" + SINK_NAME)) {
                        var parts = line.split ("\t");
                        if (parts.length >= 1) {
                            int mid = int.parse (parts[0]);
                            if (mid > 0) module_id = mid;
                        }
                        break;
                    }
                }
                dbg ("ear sink 已存在，复用, module=" + module_id.to_string ());
                return;
            }
            string prev_default = default_sink ();
            if (prev_default == SINK_NAME) prev_default = "";
            var r = run_pactl ({ "load-module", "module-null-sink",
                "sink_name=" + SINK_NAME,
                "sink_properties=device.description=" + SINK_DESC });
            int id = int.parse (r);
            if (id > 0) {
                module_id = id;
                dbg ("ear sink 已创建, module=" + id.to_string ());
                if (prev_default != "") {
                    run_pactl ({ "set-default-sink", prev_default });
                    GLib.Timeout.add (500, () => {
                        run_pactl ({ "set-default-sink", prev_default });
                        dbg ("ear sink: 默认输出已恢复为 " + prev_default);
                        return false;
                    });
                    GLib.Timeout.add (1600, () => {
                        run_pactl ({ "set-default-sink", prev_default });
                        return false;
                    });
                }
            } else {
                dbg ("ear sink 创建失败: " + r);
            }
        }

        public void remove_sink () {
            if (module_id <= 0) return;
            run_pactl ({ "unload-module", module_id.to_string () });
            dbg ("ear sink 已卸载, module=" + module_id.to_string ());
            module_id = -1;
        }

        /* 会话开始：切到虚拟耳机，返回切换前的默认输出（已是本 sink 或切不了时返回 ""） */
        public string start_session () {
            ensure_sink ();
            if (!exists ()) return "";
            string cur = default_sink ();
            string prev = (cur == SINK_NAME) ? "" : cur;
            run_pactl ({ "set-default-sink", SINK_NAME });
            /* WirePlumber 可能又把它改回去，稍后再确认一次 */
            GLib.Timeout.add (500, () => {
                run_pactl ({ "set-default-sink", SINK_NAME });
                return false;
            });
            dbg ("ear: 默认输出已切到 " + SINK_NAME + "（原为 " + prev + "）");
            return prev;
        }

        /* 会话结束：切回原来的默认输出 */
        public void end_session (string prev) {
            if (prev == "") return;
            run_pactl ({ "set-default-sink", prev });
            GLib.Timeout.add (600, () => {
                run_pactl ({ "set-default-sink", prev });
                return false;
            });
            dbg ("ear: 默认输出已恢复为 " + prev);
        }

        /* 耳机采集源：优先虚拟耳机 sink 的 monitor，取不到再退回默认输出的 monitor */
        public string capture_device () {
            ensure_sink ();
            if (exists ()) return SINK_NAME + ".monitor";
            return default_sink_monitor ();
        }
    }
}
