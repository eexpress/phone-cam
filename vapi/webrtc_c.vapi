[CCode (cheader_filename = "webrtc_c.h")]
namespace PhoneKit {
    [CCode (cname = "phone_kit_answer_offer")]
    public static string? answer_offer (Gst.Element webrtcbin, string offer_sdp, out string? error_msg);

    [CCode (cname = "phone_kit_answer_offer_ex")]
    public static string? answer_offer_ex (Gst.Element webrtcbin, string offer_sdp, bool sendonly, out string? error_msg);

    [CCode (cname = "phone_kit_sink_pull_sample")]
    public static Gst.Sample? sink_pull_sample (Gst.Element appsink);

    [CCode (cname = "phone_kit_src_push_buffer")]
    public static Gst.FlowReturn src_push_buffer (Gst.Element appsrc, Gst.Buffer buf);

    [CCode (cname = "phone_kit_src_end_of_stream")]
    public static void src_end_of_stream (Gst.Element appsrc);

    [CCode (cname = "phone_kit_fifo_open")]
    public static int fifo_open (string path);

    [CCode (cname = "phone_kit_fifo_close")]
    public static void fifo_close (int fd);

    [CCode (cname = "phone_kit_pull_and_write")]
    public static double pull_and_write (int fd, Gst.Element appsink, int rec_fd);

    [CCode (cname = "phone_kit_wav_open")]
    public static int wav_open (string path);

    [CCode (cname = "phone_kit_wav_close")]
    public static void wav_close (int fd);
}
