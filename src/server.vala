namespace PhoneCamMic {

    public class HttpServer : GLib.Object {
        public string token;
        private ThreadedSocketService service;
        private uint16 port;
        private TlsCertificate? cert = null;
        private bool started = false;

        public delegate string? OfferCallback (string offer_sdp, string cid, string mode);
        public delegate bool PingCallback (string cid);
        public delegate void StopCallback (string cid);

        public OfferCallback? on_offer;
        public PingCallback? on_ping;
        public StopCallback? on_stop;

        public HttpServer (string token, uint16 port) {
            this.token = token;
            this.port = port;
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

                if (method == "GET" && (path == "/" || path == "/index.html")) {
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
                    if (on_stop != null) {
                        on_stop (cid);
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
