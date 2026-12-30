#pragma once

#include <gst/gst.h>

G_BEGIN_DECLS

/* 非 trickle 信令应答：设置远端 offer -> create-answer -> set-local-description
 * -> 等本地 ICE 收集完成（纯局域网 host candidate 很快）-> 返回完整 answer SDP。
 * 返回字符串由调用方用 g_free() 释放；失败返回 NULL 并给 *error_msg 填错误说明。
 */
char *phone_cam_answer_offer (GstElement *webrtcbin, const char *offer_sdp, char **error_msg);

GstSample *phone_cam_sink_pull_sample (GstElement *appsink);
GstFlowReturn phone_cam_src_push_buffer (GstElement *appsrc, GstBuffer *buf);
void phone_cam_src_end_of_stream (GstElement *appsrc);

G_END_DECLS
