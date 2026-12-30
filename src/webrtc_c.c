#include "webrtc_c.h"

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

char *
phone_cam_answer_offer (GstElement *webrtcbin, const char *offer_sdp, char **error_msg) {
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

GstSample *phone_cam_sink_pull_sample (GstElement *appsink) {
    return gst_app_sink_pull_sample (GST_APP_SINK (appsink));
}

GstFlowReturn phone_cam_src_push_buffer (GstElement *appsrc, GstBuffer *buf) {
    if (appsrc == NULL || buf == NULL) {
        return GST_FLOW_ERROR;
    }
    return gst_app_src_push_buffer (GST_APP_SRC (appsrc), gst_buffer_copy (buf));
}

void phone_cam_src_end_of_stream (GstElement *appsrc) {
    if (appsrc != NULL) {
        gst_app_src_end_of_stream (GST_APP_SRC (appsrc));
    }
}
