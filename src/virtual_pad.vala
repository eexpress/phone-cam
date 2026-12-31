namespace PhoneCamMic {

    [CCode (cname = "ioctl", cheader_filename = "sys/ioctl.h")]
    private extern int c_ioctl (int fd, ulong request, ...);

    private const string UINPUT_DEV = "/dev/uinput";

    private const int EV_SYN = 0x00;
    private const int EV_KEY = 0x01;
    private const int EV_REL = 0x02;
    private const int SYN_REPORT = 0x00;
    private const int REL_X = 0x00;
    private const int REL_Y = 0x01;
    private const int REL_HWHEEL = 0x06;
    private const int REL_WHEEL = 0x08;
    private const uint16 BTN_LEFT = 0x110;
    private const uint16 BTN_RIGHT = 0x111;
    private const uint16 BTN_MIDDLE = 0x112;

    /* 虚拟触摸板：把手机传来的相对位移/按键/滚轮写成 uinput 指针设备 */
    public class VirtualPad : GLib.Object {
        public const string DEVICE_NAME = "phone-cam-mic touchpad";

        private int fd = -1;
        private int64 last_fail_us = 0;
        private Mutex dev_lock;
        private double rest_x = 0.0;
        private double rest_y = 0.0;
        private double rest_wheel = 0.0;
        private double rest_hwheel = 0.0;
        private uint16[] pressed = {};

        public VirtualPad () {
            dev_lock = Mutex ();
        }

        private static ulong ioc (int direction, int nr, int size) {
            return ((ulong) direction << 30) | ((ulong) size << 16) | ((ulong) 'U' << 8) | (ulong) nr;
        }

        private static ulong ui_dev_setup_req () { return ioc (1, 3, 92); }
        private static ulong ui_set_evbit () { return ioc (1, 100, 4); }
        private static ulong ui_set_keybit () { return ioc (1, 101, 4); }
        private static ulong ui_set_relbit () { return ioc (1, 102, 4); }
        private static ulong ui_dev_create () { return ioc (0, 1, 0); }
        private static ulong ui_dev_destroy () { return ioc (0, 2, 0); }

        public static bool writable () {
            int probe = Posix.open (UINPUT_DEV, Posix.O_WRONLY | Posix.O_NONBLOCK);
            if (probe < 0) {
                return false;
            }
            Posix.close (probe);
            return true;
        }

        private static void put_u16 (uint8[] b, int off, uint16 v) {
            b[off] = (uint8) (v & 0xff);
            b[off + 1] = (uint8) ((v >> 8) & 0xff);
        }

        private static void put_u32 (uint8[] b, int off, uint32 v) {
            b[off] = (uint8) (v & 0xff);
            b[off + 1] = (uint8) ((v >> 8) & 0xff);
            b[off + 2] = (uint8) ((v >> 16) & 0xff);
            b[off + 3] = (uint8) ((v >> 24) & 0xff);
        }

        private static uint8[] make_setup (string name) {
            uint8[] setup = new uint8[92];
            setup[0] = 0x03; // BUS_USB
            put_u16 (setup, 2, 0x1234);
            put_u16 (setup, 4, 0x5678);
            put_u16 (setup, 6, 0x0003);
            uint8[] nb = name.data;
            int n = nb.length < 79 ? nb.length : 79;
            for (int i = 0; i < n; i++) {
                setup[8 + i] = nb[i];
            }
            return setup;
        }

        private void emit (uint16 etype, uint16 code, int32 value) {
            if (fd < 0) {
                return;
            }
            uint8[] ev = new uint8[24];
            put_u16 (ev, 16, etype);
            put_u16 (ev, 18, code);
            put_u32 (ev, 20, (uint32) value);
            size_t off = 0;
            while (off < ev.length) {
                ssize_t w = Posix.write (fd, (void*) (&ev[0] + off), ev.length - off);
                if (w <= 0) {
                    break;
                }
                off += (size_t) w;
            }
        }

        private void sync_event () {
            emit ((uint16) EV_SYN, (uint16) SYN_REPORT, 0);
        }

        private bool setup_device (int raw_fd) {
            if (c_ioctl (raw_fd, ui_set_evbit (), (ulong) EV_KEY) < 0) return false;
            if (c_ioctl (raw_fd, ui_set_evbit (), (ulong) EV_REL) < 0) return false;
            if (c_ioctl (raw_fd, ui_set_keybit (), (ulong) BTN_LEFT) < 0) return false;
            if (c_ioctl (raw_fd, ui_set_keybit (), (ulong) BTN_RIGHT) < 0) return false;
            if (c_ioctl (raw_fd, ui_set_keybit (), (ulong) BTN_MIDDLE) < 0) return false;
            if (c_ioctl (raw_fd, ui_set_relbit (), (ulong) REL_X) < 0) return false;
            if (c_ioctl (raw_fd, ui_set_relbit (), (ulong) REL_Y) < 0) return false;
            if (c_ioctl (raw_fd, ui_set_relbit (), (ulong) REL_WHEEL) < 0) return false;
            if (c_ioctl (raw_fd, ui_set_relbit (), (ulong) REL_HWHEEL) < 0) return false;
            return true;
        }

        /* 必须在持有 dev_lock 时调用 */
        private bool ensure_open_locked () {
            if (fd >= 0) {
                return true;
            }
            int64 now = GLib.get_monotonic_time ();
            if (last_fail_us != 0 && now - last_fail_us < 2 * GLib.TimeSpan.SECOND) {
                return false;
            }
            int raw_fd = Posix.open (UINPUT_DEV, Posix.O_WRONLY | Posix.O_NONBLOCK);
            if (raw_fd < 0) {
                last_fail_us = now;
                return false;
            }
            bool ok = false;
            uint8[] setup = make_setup (DEVICE_NAME);
            if (c_ioctl (raw_fd, ui_dev_setup_req (), (void*) &setup[0]) >= 0 && setup_device (raw_fd)) {
                if (c_ioctl (raw_fd, ui_dev_create ()) >= 0) {
                    ok = true;
                }
            }
            if (!ok) {
                Posix.close (raw_fd);
                last_fail_us = now;
                return false;
            }
            fd = raw_fd;
            last_fail_us = 0;
            rest_x = 0.0;
            rest_y = 0.0;
            rest_wheel = 0.0;
            rest_hwheel = 0.0;
            Thread.usleep (120000); // 等 udev/libinput 认领设备
            return true;
        }

        public bool ensure_open () {
            bool ok = false;
            dev_lock.lock ();
            ok = ensure_open_locked ();
            dev_lock.unlock ();
            return ok;
        }

        public void close () {
            dev_lock.lock ();
            release_all_locked ();
            if (fd >= 0) {
                c_ioctl (fd, ui_dev_destroy ());
                Posix.close (fd);
                fd = -1;
            }
            dev_lock.unlock ();
        }

        private void press_locked (uint16 code, bool down) {
            emit ((uint16) EV_KEY, code, down ? 1 : 0);
            sync_event ();
            if (down) {
                bool known = false;
                foreach (uint16 c in pressed) {
                    if (c == code) { known = true; break; }
                }
                if (!known) {
                    pressed += code;
                }
            } else {
                uint16[] keep = {};
                foreach (uint16 c in pressed) {
                    if (c != code) { keep += c; }
                }
                pressed = keep;
            }
        }

        /* 断开/退出时把按住的键全部松开，避免光标卡在拖拽状态 */
        private void release_all_locked () {
            bool any = false;
            foreach (uint16 c in pressed) {
                emit ((uint16) EV_KEY, c, 0);
                any = true;
            }
            pressed = {};
            if (any) {
                sync_event ();
            }
        }

        public void release_all () {
            dev_lock.lock ();
            if (fd >= 0) {
                release_all_locked ();
            }
            dev_lock.unlock ();
        }

        public void move (double dx, double dy) {
            dev_lock.lock ();
            if (ensure_open_locked ()) {
                rest_x += dx;
                rest_y += dy;
                int mx = (int) rest_x;
                int my = (int) rest_y;
                if (mx != 0 || my != 0) {
                    rest_x -= mx;
                    rest_y -= my;
                    if (mx != 0) emit ((uint16) EV_REL, (uint16) REL_X, (int32) mx);
                    if (my != 0) emit ((uint16) EV_REL, (uint16) REL_Y, (int32) my);
                    sync_event ();
                }
            }
            dev_lock.unlock ();
        }

        /* steps > 0 表示向上/向左滚动 */
        public void scroll (double steps, double hsteps) {
            dev_lock.lock ();
            if (ensure_open_locked ()) {
                rest_wheel += steps;
                rest_hwheel += hsteps;
                int ws = (int) rest_wheel;
                int hs = (int) rest_hwheel;
                if (ws != 0 || hs != 0) {
                    rest_wheel -= ws;
                    rest_hwheel -= hs;
                    if (ws != 0) emit ((uint16) EV_REL, (uint16) REL_WHEEL, (int32) ws);
                    if (hs != 0) emit ((uint16) EV_REL, (uint16) REL_HWHEEL, (int32) hs);
                    sync_event ();
                }
            }
            dev_lock.unlock ();
        }

        public void button (uint16 code, bool down) {
            dev_lock.lock ();
            if (ensure_open_locked ()) {
                press_locked (code, down);
            }
            dev_lock.unlock ();
        }

        public void click (uint16 code, uint gap_us = 40000) {
            dev_lock.lock ();
            if (ensure_open_locked ()) {
                press_locked (code, true);
                dev_lock.unlock ();
                Thread.usleep (gap_us);
                dev_lock.lock ();
                press_locked (code, false);
            }
            dev_lock.unlock ();
        }
    }
}
