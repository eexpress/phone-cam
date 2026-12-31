#pragma once

#include <gst/gst.h>

G_BEGIN_DECLS

/* 非 trickle 信令应答：设置远端 offer -> create-answer -> set-local-description
 * -> 等本地 ICE 收集完成（纯局域网 host candidate 很快）-> 返回完整 answer SDP。
 * 返回字符串由调用方用 g_free() 释放；失败返回 NULL 并给 *error_msg 填错误说明。
 */
char *phone_cam_mic_answer_offer (GstElement *webrtcbin, const char *offer_sdp, char **error_msg);

/* 同上，但 sendonly 为 TRUE 时把所有 transceiver 的方向改成 sendonly（耳机模式：
 * 电脑发、手机收）。方向必须在 create-answer 之前设好，所以由 C 侧在
 * set-remote-description 期间通过 on-new-transceiver 完成。 */
char *phone_cam_mic_answer_offer_ex (GstElement *webrtcbin, const char *offer_sdp,
                                     gboolean sendonly, char **error_msg);

GstSample *phone_cam_mic_sink_pull_sample (GstElement *appsink);
GstFlowReturn phone_cam_mic_src_push_buffer (GstElement *appsrc, GstBuffer *buf);
void phone_cam_mic_src_end_of_stream (GstElement *appsrc);


/* FIFO 非阻塞打开（进程生命周期内复用），WAV 写入与 48kHz 单声道 S16LE 直写 */
int phone_cam_mic_fifo_open (const char *path);
void phone_cam_mic_fifo_close (int fd);
double phone_cam_mic_pull_and_write (int fd, GstElement *appsink, int rec_fd);
int phone_cam_mic_wav_open (const char *path);
void phone_cam_mic_wav_close (int fd);

G_END_DECLS
