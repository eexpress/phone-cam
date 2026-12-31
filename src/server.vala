namespace PhoneCamMic {

    public class HttpServer : GLib.Object {
        public string token;
        private ThreadedSocketService service;
        private uint16 port;
        private TlsCertificate? cert = null;
        private bool started = false;

        public delegate string? OfferCallback (string offer_sdp, string cid, string mode);
        public delegate bool PingCallback (string cid);
        public delegate void StopCallback (string cid, bool switching);
        public delegate bool PadOpenCallback (string cid);
        public delegate void PadLineCallback (string cid, string line);
        public delegate void PadCloseCallback (string cid);

        public OfferCallback? on_offer;
        public PingCallback? on_ping;
        public StopCallback? on_stop;
        public PadOpenCallback? on_pad_open;
        public PadLineCallback? on_pad_line;
        public PadCloseCallback? on_pad_close;

        private const string WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";
        private Mutex pad_lock;
        private Socket? pad_sock = null;

        public HttpServer (string token, uint16 port) {
            this.token = token;
            this.port = port;
            pad_lock = Mutex ();
        }

        public uint16 get_port () {
            return port;
        }

        private void ensure_certificate () throws GLib.Error {
            string dir = Path.build_filename (Environment.get_user_data_dir (), "phone-cam-mic");
            DirUtils.create_with_parents (dir, 0700);
            string cert_path = Path.build_filename (dir, "cert.pem");
            string key_path = Path.build_filename (dir, "key.pem");

            if (!FileUtils.test (cert_path, FileTest.EXISTS) ||
                !FileUtils.test (key_path, FileTest.EXISTS)) {
                string cmd = "openssl req -x509 -newkey rsa:2048 -sha256 -nodes " +
                             "-keyout '" + key_path + "' -out '" + cert_path + "' " +
                             "-days 3650 -subj '/CN=phone-cam-mic' " +
                             "-addext subjectAltName=DNS:phone-cam-mic";
                int status = 0;
                if (!Process.spawn_command_line_sync (cmd, null, null, out status) ||
                    Process.exit_status (status) != 0) {
                    throw new IOError.FAILED ("生成自签名证书失败");
                }
            }
            cert = new TlsCertificate.from_files (cert_path, key_path);
        }

        public void start () throws Error {
            ensure_certificate ();
            service = new ThreadedSocketService (16);
            bool bound = false;
            GLib.Error? last_err = null;
            for (int p = (int) port; p < (int) port + 10; p++) {
                try {
                    service.add_inet_port ((uint16) p, null);
                    port = (uint16) p;
                    bound = true;
                    break;
                } catch (GLib.Error e) {
                    last_err = e;
                }
            }
            if (!bound) {
                throw last_err ?? new IOError.FAILED ("无可用监听端口");
            }
            service.run.connect ((conn, source_object) => {
                handle_connection (conn);
                return true;
            });
            service.start ();
            started = true;
        }

        public void stop () {
            if (!started) {
                return;
            }
            service.stop ();
            service.close ();
            started = false;
        }

        private void handle_connection (SocketConnection conn) {
            IOStream io = conn;
            try {
                var tls = TlsServerConnection.new (conn, cert);
                tls.handshake (null);
                io = tls;

                var ins = tls.input_stream;
                var outs = tls.output_stream;

                var raw = new ByteArray ();
                uint8[] chunk = new uint8[8192];
                int header_end = -1; // index after \r\n\r\n
                while (raw.len < 65536) {
                    ssize_t n = ins.read (chunk, null);
                    if (n <= 0) {
                        break;
                    }
                    raw.append (chunk[0:(int) n]);
                    for (int i = 3; i < (int) raw.len; i++) {
                        if (raw.data[i-3] == '\r' && raw.data[i-2] == '\n' &&
                            raw.data[i-1] == '\r' && raw.data[i] == '\n') {
                            header_end = i + 1;
                            break;
                        }
                    }
                    if (header_end >= 0) {
                        break;
                    }
                }
                if (header_end < 0) {
                    conn.socket.close ();
                    return;
                }

                uint8[] hbuf = new uint8[header_end + 1];
                for (int i = 0; i < header_end; i++) hbuf[i] = raw.data[i];
                hbuf[header_end] = 0;
                string header_text = (string) hbuf;

                string[] lines = header_text.split ("\r\n");
                if (lines.length < 1) { conn.socket.close (); return; }
                string[] parts = lines[0].strip ().split (" ");
                if (parts.length < 2) { conn.socket.close (); return; }
                string method = parts[0];
                string target = parts[1];

                int content_length = 0;
                for (int li = 1; li < lines.length; li++) {
                    string hs = lines[li].strip ();
                    if (hs == "") break;
                    string hd = hs.down ();
                    if (hd.has_prefix ("content-length:")) {
                        content_length = int.parse (hs.substring (15).strip ());
                    }
                }
                if (content_length < 0 || content_length > 2 * 1024 * 1024) {
                    send_response (outs, 413, "text/plain", "too large");
                    conn.socket.close ();
                    return;
                }
                while (raw.len < header_end + (uint) content_length) {
                    ssize_t n = ins.read (chunk, null);
                    if (n <= 0) break;
                    raw.append (chunk[0:(int) n]);
                }
                uint body_len = (uint) content_length;
                uint avail = raw.len - header_end;
                if (body_len > avail) body_len = avail;
                uint8[] bbuf = new uint8[body_len + 1];
                for (int i = 0; i < (int) body_len; i++) bbuf[i] = raw.data[header_end + i];
                bbuf[body_len] = 0;
                string body_str = (string) bbuf;

                string path = target;
                string query = "";
                int qpos = target.index_of ("?");
                if (qpos >= 0) {
                    path = target.substring (0, qpos);
                    query = target.substring (qpos + 1);
                }
                string got_t = param_from (query, "t");
                if (got_t != token) {
                    send_response (outs, 403, "text/plain", "bad token");
                    try { conn.socket.close (); } catch (GLib.Error ignored) {}
                    return;
                }

                if (method == "GET" && path == "/pad") {
                    serve_pad (conn, io, ins, outs, lines, param_from (query, "cid"));
                    return;
                } else if (method == "GET" && (path == "/" || path == "/index.html")) {
                    send_response (outs, 200, "text/html; charset=utf-8", build_page (token));
                } else if (method == "POST" && path == "/offer") {
                    string cid = param_from (query, "cid");
                    string mode = param_from (query, "mode");
                    string? sdp = extract_json_string (body_str, "sdp");
                    if (sdp == null || !sdp.strip ().has_prefix ("v=0")) {
                        send_response (outs, 400, "text/plain", "invalid json sdp");
                        try { conn.socket.close (); } catch (GLib.Error ignored) {}
                        return;
                    }
                    if (on_offer != null) {
                        string? ans = on_offer (sdp, cid, mode);
                        if (ans != null) {
                            string esc = json_escape (ans);
                            send_response (outs, 200, "application/json",
                                           "{\"sdp\":\"" + esc + "\"}");
                        } else {
                            send_response (outs, 500, "text/plain", "offer failed");
                        }
                    } else {
                        send_response (outs, 503, "text/plain", "no handler");
                    }
                } else if (method == "POST" && path == "/ping") {
                    string cid = param_from (query, "cid");
                    bool ok = on_ping == null || on_ping (cid);
                    if (ok) {
                    send_response (outs, 200, "text/plain", "ok");
                    } else {
                        send_response (outs, 409, "text/plain", "replaced");
                    }
                } else if (method == "POST" && path == "/stop") {
                    string cid = param_from (query, "cid");
                    bool sw = param_from (query, "sw") == "1";
                    if (on_stop != null) {
                        on_stop (cid, sw);
                    }
                    send_response (outs, 200, "text/plain", "bye");
                } else {
                    send_response (outs, 404, "text/plain", "not found");
                }
                try { ((SocketConnection) conn).socket.close (); } catch (GLib.Error ignored) {}
            } catch (GLib.Error e) {
                // 自签名证书被用户取消、连接中途断开都很常见，静默收尾
                try { try { conn.socket.close (); } catch (GLib.Error ignored) {} } catch (GLib.Error ignored) {}
            }
        }

        // ---------------- 触摸板：WebSocket 长连接 ----------------

        /* 直接关底层 socket：TLS 优雅关闭会阻塞，且能立即打断读线程 */
        public void stop_pad () {
            Socket? sk = null;
            pad_lock.lock ();
            sk = pad_sock;
            pad_sock = null;
            pad_lock.unlock ();
            if (sk != null) {
                // 先 shutdown 才能真正打断对端阻塞的读，close 单独用会一直挂着
                try {
                    sk.shutdown (true, true);
                } catch (GLib.Error e) {}
                try {
                    sk.close ();
                } catch (GLib.Error e) {}
            }
        }

        private static uint8[] to_bytes (string s) {
            uint8[] b = new uint8[s.length + 1];
            for (int i = 0; i < s.length; i++) {
                b[i] = (uint8) s[i];
            }
            b[s.length] = 0;
            return b;
        }

        private static string ws_accept (string key) {
            var sum = new Checksum (ChecksumType.SHA1);
            sum.update (to_bytes (key + WS_GUID), -1);
            uint8[] digest = new uint8[20];
            size_t dlen = 20;
            sum.get_digest (digest, ref dlen);
            uint8[] cut = new uint8[(int) dlen];
            for (int i = 0; i < (int) dlen; i++) {
                cut[i] = digest[i];
            }
            return Base64.encode (cut);
        }

        private static bool read_exact (InputStream ins, uint8[] buf) {
            int total = 0;
            while (total < buf.length) {
                uint8[] tmp = new uint8[buf.length - total];
                ssize_t n = 0;
                try {
                    n = ins.read (tmp, null);
                } catch (GLib.Error e) {
                    return false;
                }
                if (n <= 0) {
                    return false;
                }
                for (int i = 0; i < (int) n; i++) {
                    buf[total + i] = tmp[i];
                }
                total += (int) n;
            }
            return true;
        }

        private static void send_ws_frame (OutputStream outs, int opcode, uint8[] data) {
            int n = data.length;
            int hlen = 2 + (n < 126 ? 0 : (n < 65536 ? 2 : 8));
            uint8[] frame = new uint8[hlen + n];
            frame[0] = (uint8) (0x80 | opcode);
            if (n < 126) {
                frame[1] = (uint8) n;
            } else if (n < 65536) {
                frame[1] = 126;
                frame[2] = (uint8) ((n >> 8) & 0xff);
                frame[3] = (uint8) (n & 0xff);
            } else {
                frame[1] = 127;
                for (int i = 0; i < 8; i++) {
                    frame[2 + i] = (uint8) (((uint64) n >> (8 * (7 - i))) & 0xff);
                }
            }
            for (int i = 0; i < n; i++) {
                frame[hlen + i] = data[i];
            }
            size_t written = 0;
            try {
                outs.write_all (frame, out written, null);
                outs.flush ();
            } catch (GLib.Error e) {}
        }

        private static void send_ws_text (OutputStream outs, string text) {
            uint8[] b = new uint8[text.length];
            for (int i = 0; i < text.length; i++) {
                b[i] = (uint8) text[i];
            }
            send_ws_frame (outs, 0x1, b);
        }

        private void deliver_pad_lines (string cid, string text) {
            foreach (string raw in text.split ("\n")) {
                string line = raw.strip ();
                if (line == "") {
                    continue;
                }
                if (on_pad_line != null) {
                    on_pad_line (cid, line);
                }
            }
        }

        private void serve_pad (SocketConnection conn, IOStream io, InputStream ins,
                                OutputStream outs, string[] header_lines, string cid) {
            string key = "";
            foreach (string raw in header_lines) {
                string hs = raw.strip ();
                if (hs.down ().has_prefix ("sec-websocket-key:")) {
                    key = hs.substring (hs.index_of (":") + 1).strip ();
                }
            }
            if (key == "") {
                try {
                    send_response (outs, 400, "text/plain", "no websocket key");
                } catch (GLib.Error e) {}
                try { io.close (null); } catch (GLib.Error e) {}
                return;
            }

            string head = "HTTP/1.1 101 Switching Protocols\r\n" +
                          "Upgrade: websocket\r\n" +
                          "Connection: Upgrade\r\n" +
                          "Sec-WebSocket-Accept: " + ws_accept (key) + "\r\n\r\n";
            size_t written = 0;
            try {
                outs.write_all (head.data[0:head.length], out written, null);
                outs.flush ();
            } catch (GLib.Error e) {
                try { io.close (null); } catch (GLib.Error e2) {}
                return;
            }

            if (on_pad_open == null || !on_pad_open (cid)) {
                send_ws_text (outs, "err");
                try { io.close (null); } catch (GLib.Error e) {}
                return;
            }

            pad_lock.lock ();
            pad_sock = conn.socket;
            pad_lock.unlock ();
            send_ws_text (outs, "ok");

            var frag = new StringBuilder ();
            while (true) {
                uint8[] hdr = new uint8[2];
                if (!read_exact (ins, hdr)) {
                    break;
                }
                bool fin = (hdr[0] & 0x80) != 0;
                int opcode = hdr[0] & 0x0f;
                bool masked = (hdr[1] & 0x80) != 0;
                uint64 plen = hdr[1] & 0x7f;
                if (plen == 126) {
                    uint8[] ext = new uint8[2];
                    if (!read_exact (ins, ext)) {
                        break;
                    }
                    plen = ((uint64) ext[0] << 8) | (uint64) ext[1];
                } else if (plen == 127) {
                    uint8[] ext = new uint8[8];
                    if (!read_exact (ins, ext)) {
                        break;
                    }
                    plen = 0;
                    for (int i = 0; i < 8; i++) {
                        plen = (plen << 8) | (uint64) ext[i];
                    }
                }
                if (plen > 65536) {
                    break;
                }
                uint8[] mask = new uint8[4];
                if (masked && !read_exact (ins, mask)) {
                    break;
                }
                uint8[] payload = new uint8[0];
                if (plen > 0) {
                    payload = new uint8[(int) plen];
                    if (!read_exact (ins, payload)) {
                        break;
                    }
                    if (masked) {
                        for (int i = 0; i < (int) plen; i++) {
                            payload[i] = payload[i] ^ mask[i % 4];
                        }
                    }
                }

                if (opcode == 0x8) { // close
                    break;
                } else if (opcode == 0x9) { // ping → pong
                    send_ws_frame (outs, 0xA, payload);
                    continue;
                } else if (opcode == 0xA) { // pong
                    continue;
                } else if (opcode == 0x1 || opcode == 0x0) {
                    string part = "";
                    if (payload.length > 0) {
                        uint8[] zbuf = new uint8[payload.length + 1];
                        for (int i = 0; i < payload.length; i++) {
                            zbuf[i] = payload[i];
                        }
                        zbuf[payload.length] = 0;
                        part = (string) zbuf;
                    }
                    if (fin) {
                        string msg = frag.str + part;
                        frag = new StringBuilder ();
                        deliver_pad_lines (cid, msg);
                    } else {
                        frag.append (part);
                    }
                } else {
                    continue;
                }
            }

            pad_lock.lock ();
            if (pad_sock == conn.socket) {
                pad_sock = null;
            }
            pad_lock.unlock ();
            if (on_pad_close != null) {
                on_pad_close (cid);
            }
            try { io.close (null); } catch (GLib.Error e) {}
        }

        private static string param_from (string query, string key) {
            foreach (string kv in query.split ("&")) {
                string[] p = kv.split ("=");
                if (p.length == 2 && p[0] == key) {
                    return p[1];
                }
            }
            return "";
        }

        // 解析 {"sdp":"..."} 里的字符串字段（含 \" \\ \n 等转义）
        private static string? extract_json_string (string json, string key) {
            string needle = "\"" + key + "\"";
            int p = json.index_of (needle);
            if (p < 0) {
                return null;
            }
            int colon = json.index_of (":", p + needle.length);
            if (colon < 0) {
                return null;
            }
            int quote = json.index_of_char ('"', colon + 1);
            if (quote < 0) {
                return null;
            }
            var sb = new StringBuilder ();
            bool escaped = false;
            for (int i = quote + 1; i < json.length; i++) {
                char c = json[i];
                if (escaped) {
                    if (c == 'n') sb.append_c ('\n');
                    else if (c == 'r') sb.append_c ('\r');
                    else if (c == 't') sb.append_c ('\t');
                    else sb.append_c (c);
                    escaped = false;
                } else if (c == '\\') {
                    escaped = true;
                } else if (c == '"') {
                    return sb.str;
                } else {
                    sb.append_c (c);
                }
            }
            return null;
        }

        private static string json_escape (string s) {
            var sb = new StringBuilder ();
            for (int i = 0; i < s.length; i++) {
                char c = s[i];
                if (c == '"') sb.append ("\\\"");
                else if (c == '\\') sb.append ("\\\\");
                else if (c == '\n') sb.append ("\\n");
                else if (c == '\r') sb.append ("\\r");
                else sb.append_c (c);
            }
            return sb.str;
        }

        private void send_response (OutputStream outs, int code, string ctype, string body)
            throws GLib.Error {
            string reason = code == 200 ? "OK" : (code == 409 ? "Conflict" : "Error");
            string header = "HTTP/1.1 " + code.to_string () + " " + reason + "\r\n" +
                            "Content-Type: " + ctype + "\r\n" +
                            "Content-Length: " + body.length.to_string () + "\r\n" +
                            "Connection: close\r\n" +
                            "Cache-Control: no-store\r\n\r\n";
            size_t written = 0;
            outs.write_all (header.data[0:header.length], out written, null);
            outs.write_all (body.data[0:body.length], out written, null);
            outs.flush ();
        }
    }
}
