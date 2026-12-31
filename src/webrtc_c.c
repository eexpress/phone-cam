#define _GNU_SOURCE
#include "webrtc_c.h"

#include <fcntl.h>
#include <unistd.h>
#include <math.h>

#include <gst/sdp/sdp.h>
#include <gst/app/app.h>
#include <gst/webrtc/webrtc.h>
#include <string.h>

static gboolean
wait_promise (GstPromise *promise, guint timeout_ms) {
    (void) timeout_ms;
    return gst_promise_wait (promise) == GST_PROMISE_RESULT_REPLIED;
}

static void
set_err (char **error_msg, const char *msg) {
    if (error_msg != NULL) {
        *error_msg = g_strdup (msg);
    }
}

/* 远端 offer 建立 transceiver 时回调：耳机模式需要把方向改成 sendonly（电脑发、手机收） */
static void
on_new_transceiver (GstElement *webrtcbin, GstWebRTCRTPTransceiver *tr, gpointer user_data) {
    gboolean sendonly = GPOINTER_TO_INT (user_data) != 0;
    (void) webrtcbin;
    if (sendonly) {
        g_object_set (G_OBJECT (tr), "direction",
                      GST_WEBRTC_RTP_TRANSCEIVER_DIRECTION_SENDONLY, NULL);
    }
}

char *
phone_cam_mic_answer_offer_ex (GstElement *webrtcbin, const char *offer_sdp,
                               gboolean sendonly, char **error_msg) {
    GstSDPMessage *sdp = NULL;
    if (gst_sdp_message_new (&sdp) != GST_SDP_OK || sdp == NULL) {
        set_err (error_msg, "sdp new failed");
        return NULL;
    }

    guint len = (guint) strlen (offer_sdp);
    if (gst_sdp_message_parse_buffer ((const guint8 *) offer_sdp, len, sdp) != GST_SDP_OK) {
        gst_sdp_message_free (sdp);
        set_err (error_msg, "SDP parse failed");
        return NULL;
    }

    GstWebRTCSessionDescription *offer =
        gst_webrtc_session_description_new (GST_WEBRTC_SDP_TYPE_OFFER, sdp);
    /* 必须在 set-remote-description 之前连上，transceiver 是在那一步生成的 */
    g_signal_connect (webrtcbin, "on-new-transceiver",
                      G_CALLBACK (on_new_transceiver), GINT_TO_POINTER (sendonly ? 1 : 0));
    GstPromise *promise = gst_promise_new ();
    g_signal_emit_by_name (webrtcbin, "set-remote-description", offer, promise);
    GstPromiseResult pr1 = gst_promise_wait (promise);
    gboolean ok = (pr1 == GST_PROMISE_RESULT_REPLIED);
    gst_promise_unref (promise);
    gst_webrtc_session_description_free (offer);
    if (!ok) {
        set_err (error_msg, "set-remote-description failed or timed out");
        return NULL;
    }

    promise = gst_promise_new ();
    g_signal_emit_by_name (webrtcbin, "create-answer", NULL, promise);
    ok = wait_promise (promise, 6000);
    const GstWebRTCSessionDescription *ans_borrowed = NULL;
    if (ok) {
        const GstStructure *reply = gst_promise_get_reply (promise);
        if (reply != NULL) {
            const GValue *val = gst_structure_get_value (reply, "answer");
            if (val != NULL && G_VALUE_TYPE (val) == GST_TYPE_WEBRTC_SESSION_DESCRIPTION) {
                ans_borrowed = (const GstWebRTCSessionDescription *) g_value_get_boxed (val);
            }
        }
    }
    if (ans_borrowed == NULL || ans_borrowed->sdp == NULL) {
        gst_promise_unref (promise);
        set_err (error_msg, "create-answer returned no answer");
        return NULL;
    }
    char *ans_txt = gst_sdp_message_as_text (ans_borrowed->sdp);
    gboolean has_media = (ans_txt != NULL && strstr (ans_txt, "m=") != NULL);
    if (ans_txt) g_free (ans_txt);
    if (!has_media) {
        gst_promise_unref (promise);
        set_err (error_msg, "create-answer has no media section");
        return NULL;
    }

    /* ans_borrowed 由 promise 回复持有，同步 emit set-local 期间安全借用，不额外 copy */
    GstPromise *p_local = gst_promise_new ();
    g_signal_emit_by_name (webrtcbin, "set-local-description", (gpointer) ans_borrowed, p_local);
    ok = (gst_promise_wait (p_local) == GST_PROMISE_RESULT_REPLIED);
    gst_promise_unref (p_local);
    gst_promise_unref (promise);
    if (!ok) {
        set_err (error_msg, "set-local-description failed");
        return NULL;
    }

    /* 非 trickle：等 ICE 收集到 COMPLETE，把 host candidate 写进 local SDP */
    gint64 gather_deadline = g_get_monotonic_time () + 5 * G_TIME_SPAN_SECOND;
    while (g_get_monotonic_time () < gather_deadline) {
        GValue v = G_VALUE_INIT;
        g_value_init (&v, G_TYPE_ENUM);
        g_object_get_property (G_OBJECT (webrtcbin), "ice-gathering-state", &v);
        gint state = g_value_get_enum (&v);
        g_value_unset (&v);
        if (state == GST_WEBRTC_ICE_GATHERING_STATE_COMPLETE) {
            break;
        }
        g_usleep (30000);
    }

    GstWebRTCSessionDescription *local_desc = NULL;
    g_object_get (G_OBJECT (webrtcbin), "local-description", &local_desc, NULL);
    if (local_desc == NULL || local_desc->sdp == NULL) {
        if (local_desc != NULL) {
            gst_webrtc_session_description_free (local_desc);
        }
        set_err (error_msg, "local-description is empty");
        return NULL;
    }

    char *out = gst_sdp_message_as_text (local_desc->sdp);
    gst_webrtc_session_description_free (local_desc);
    if (out == NULL || strstr (out, "m=") == NULL || strstr (out, "a=candidate:") == NULL) { if (out) g_free (out); set_err (error_msg, "answer SDP incomplete (no media or candidate)"); return NULL; }
    return out;
}

char *
phone_cam_mic_answer_offer (GstElement *webrtcbin, const char *offer_sdp, char **error_msg) {
    return phone_cam_mic_answer_offer_ex (webrtcbin, offer_sdp, FALSE, error_msg);
}

GstSample *phone_cam_mic_sink_pull_sample (GstElement *appsink) {
    return gst_app_sink_pull_sample (GST_APP_SINK (appsink));
}

GstFlowReturn phone_cam_mic_src_push_buffer (GstElement *appsrc, GstBuffer *buf) {
    if (appsrc == NULL || buf == NULL) {
        return GST_FLOW_ERROR;
    }
    return gst_app_src_push_buffer (GST_APP_SRC (appsrc), gst_buffer_copy (buf));
}

void phone_cam_mic_src_end_of_stream (GstElement *appsrc) {
    if (appsrc != NULL) {
        gst_app_src_end_of_stream (GST_APP_SRC (appsrc));
    }
}

int
phone_cam_mic_fifo_open (const char *path) {
    int fd = open (path, O_RDWR | O_NONBLOCK | O_CLOEXEC);
    if (fd >= 0) {
#ifdef F_SETPIPE_SZ
        (void) fcntl (fd, F_SETPIPE_SZ, 16384);
#endif
    }
    return fd;
}

void
phone_cam_mic_fifo_close (int fd) {
    if (fd >= 0) {
        close (fd);
    }
}

static void
write_le16 (unsigned char *p, unsigned short v) {
    p[0] = (unsigned char) (v & 0xff);
    p[1] = (unsigned char) ((v >> 8) & 0xff);
}

static void
write_le32 (unsigned char *p, unsigned int v) {
    p[0] = (unsigned char) (v & 0xff);
    p[1] = (unsigned char) ((v >> 8) & 0xff);
    p[2] = (unsigned char) ((v >> 16) & 0xff);
    p[3] = (unsigned char) ((v >> 24) & 0xff);
}

static void
write_all_regular (int fd, const void *data, size_t size) {
    const unsigned char *p = (const unsigned char *) data;
    size_t off = 0;
    while (off < size) {
        ssize_t n = write (fd, p + off, size - off);
        if (n > 0) {
            off += (size_t) n;
        } else {
            break;
        }
    }
}

int
phone_cam_mic_wav_open (const char *path) {
    int fd = open (path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
    if (fd < 0) {
        return -1;
    }
    unsigned char hdr[44] = { 0 };
    memcpy (hdr + 0, "RIFF", 4);
    write_le32 (hdr + 4, 36);
    memcpy (hdr + 8, "WAVEfmt ", 8);
    write_le32 (hdr + 16, 16);
    write_le16 (hdr + 20, 1);       /* PCM */
    write_le16 (hdr + 22, 1);       /* mono */
    write_le32 (hdr + 24, 48000);
    write_le32 (hdr + 28, 96000);   /* byte rate */
    write_le16 (hdr + 32, 2);       /* block align */
    write_le16 (hdr + 34, 16);      /* bits */
    memcpy (hdr + 36, "data", 4);
    write_le32 (hdr + 40, 0);
    if (write (fd, hdr, sizeof (hdr)) != (ssize_t) sizeof (hdr)) {
        close (fd);
        return -1;
    }
    return fd;
}

void
phone_cam_mic_wav_close (int fd) {
    if (fd < 0) {
        return;
    }
    off_t end = lseek (fd, 0, SEEK_END);
    if (end >= 44) {
        unsigned int data_size = (unsigned int) (end - 44);
        unsigned char sz[4];
        write_le32 (sz, (unsigned int) (36 + data_size));
        (void) pwrite (fd, sz, 4, 4);
        write_le32 (sz, data_size);
        (void) pwrite (fd, sz, 4, 40);
    }
    close (fd);
}

double
phone_cam_mic_pull_and_write (int fd, GstElement *appsink, int rec_fd) {
    if (appsink == NULL) {
        return -1.0;
    }
    GstSample *sample = gst_app_sink_pull_sample (GST_APP_SINK (appsink));
    if (sample == NULL) {
        return -1.0;
    }

    double rms = 0.0;
    GstBuffer *buf = gst_sample_get_buffer (sample);
    if (buf != NULL) {
        GstMapInfo map;
        if (gst_buffer_map (buf, &map, GST_MAP_READ)) {
            if (fd >= 0 && map.size > 0) {
                ssize_t unused = write (fd, map.data, map.size);
                (void) unused;
            }
            if (rec_fd >= 0 && map.size > 0) {
                write_all_regular (rec_fd, map.data, map.size);
            }
            size_t n = map.size / sizeof (int16_t);
            const int16_t *s16 = (const int16_t *) map.data;
            double acc = 0.0;
            for (size_t i = 0; i < n; i++) {
                double v = (double) s16[i] / 32768.0;
                acc += v * v;
            }
            if (n > 0) {
                rms = sqrt (acc / (double) n);
            }
            gst_buffer_unmap (buf, &map);
        }
    }
    gst_sample_unref (sample);
    return rms;
}
