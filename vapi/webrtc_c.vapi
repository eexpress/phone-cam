[CCode (cheader_filename = "webrtc_c.h")]
namespace PhoneCam {
    [CCode (cname = "phone_cam_answer_offer")]
    public static string? answer_offer (Gst.Element webrtcbin, string offer_sdp, out string? error_msg);

    [CCode (cname = "phone_cam_sink_pull_sample")]
    public static Gst.Sample? sink_pull_sample (Gst.Element appsink);

    [CCode (cname = "phone_cam_src_push_buffer")]
    public static Gst.FlowReturn src_push_buffer (Gst.Element appsrc, Gst.Buffer buf);

    [CCode (cname = "phone_cam_src_end_of_stream")]
    public static void src_end_of_stream (Gst.Element appsrc);
}
