#pragma once

#include <stdint.h>

#ifdef _WIN32
  #ifdef RD_STREAMCORE_EXPORTS
    #define RD_API __declspec(dllexport)
  #else
    #define RD_API __declspec(dllimport)
  #endif
  #define RD_CALL __cdecl
#else
  #if defined(__GNUC__) && __GNUC__ >= 4
    #define RD_API __attribute__((visibility("default")))
  #else
    #define RD_API
  #endif
  #define RD_CALL
#endif

#ifdef __cplusplus
extern "C" {
#endif

// Codec capability mask bits (matches Moonlight VIDEO_FORMAT_MASK_* for base 8-bit 4:2:0)
#define RD_CODEC_H264       0x0001u
#define RD_CODEC_HEVC       0x0002u
#define RD_CODEC_AV1        0x0004u
#define RD_CODEC_HEVC_10BIT 0x0010u
#define RD_CODEC_AV1_10BIT  0x0020u
#define RD_CODEC_H264_444   0x0040u
#define RD_CODEC_HEVC_444   0x0080u
#define RD_CODEC_AV1_444    0x0100u

// Requested preferred codec
#define RD_PREF_CODEC_AUTO 0
#define RD_PREF_CODEC_H264 1
#define RD_PREF_CODEC_HEVC 2
#define RD_PREF_CODEC_AV1  3

// System hotkey IDs
#define RD_HOTKEY_CTRL_ALT_DEL   1
#define RD_HOTKEY_WIN            2
#define RD_HOTKEY_WIN_D          3
#define RD_HOTKEY_ALT_TAB        4
#define RD_HOTKEY_CTRL_SHIFT_ESC 5
#define RD_HOTKEY_WIN_L          6

// Mouse buttons (matches Limelight.h)
#define RD_BTN_ACTION_PRESS   0x07
#define RD_BTN_ACTION_RELEASE 0x08
#define RD_BTN_LEFT   0x01
#define RD_BTN_MIDDLE 0x02
#define RD_BTN_RIGHT  0x03
#define RD_BTN_X1     0x04
#define RD_BTN_X2     0x05

// Key actions (matches Limelight.h)
#define RD_KEY_DOWN 0x03
#define RD_KEY_UP   0x04

typedef struct _RdStreamConfig {
    void* hwnd;
    int viewport_width;
    int viewport_height;

    const char* host;
    const char* app_version;
    const char* gfe_version;
    const char* rtsp_session_url;

    int width;
    int height;
    int fps;
    int bitrate_kbps;
    int server_codec_mode_support;
    int preferred_codec;   // RD_PREF_CODEC_*
    int hardware_decode;   // 1 = prefer GPU MFT, 0 = software MFT
    int streaming_remotely; // 0 = local, 1 = remote, 2 = auto

    unsigned char remote_input_aes_key[16];
    unsigned char remote_input_aes_iv[16];

    int full_color_range;   // 1 = Full (0-255), 0 = Limited (16-235)
    int enable_10bit;       // 1 = advertise 10-bit (Main10/HDR) when locally supported
    int enable_yuv444;      // 1 = advertise YUV 4:4:4 when locally supported
    int sharpening_percent; // 0..100 CAS sharpening strength
} RdStreamConfig;

typedef struct _RdStreamStats {
    double received_fps;
    double rendered_fps;
    double decode_time_ms;
    uint32_t rtt_ms;
    uint32_t rtt_variance_ms;
    uint32_t bitrate_kbps;
    uint32_t dropped_frames;
    int video_width;
    int video_height;
    int active_codec;       // RD_PREF_CODEC_H264 / HEVC / AV1
    int hw_accelerated;     // 1 if D3D11 DXVA hardware MFT active
    int active_bit_depth;   // 8 or 10
    int active_chroma_444;  // 1 if YUV 4:4:4 negotiated, else 0
    int active_full_range;  // 1 if Full Range, else 0
    int active_hdr;         // 1 if host HDR (Rec.2020 PQ) active
    int renderer_shader;    // 1 if HLSL pixel shader renderer active, 0 if VideoProcessor fallback
} RdStreamStats;

typedef void(RD_CALL* RdStageCallback)(int stage, const char* stage_name);
typedef void(RD_CALL* RdConnectedCallback)(void);
typedef void(RD_CALL* RdDisconnectedCallback)(int error_code, const char* message);
typedef void(RD_CALL* RdConnectionStatusCallback)(int is_poor);
typedef void(RD_CALL* RdStatsCallback)(const RdStreamStats* stats);

typedef struct _RdStreamCallbacks {
    RdStageCallback on_stage;
    RdConnectedCallback on_connected;
    RdDisconnectedCallback on_disconnected;
    RdConnectionStatusCallback on_connection_status;
    RdStatsCallback on_stats;
} RdStreamCallbacks;

RD_API uint32_t RD_CALL rd_stream_query_supported_codecs(void);
RD_API int RD_CALL rd_stream_start(const RdStreamConfig* config, const RdStreamCallbacks* callbacks);
RD_API void RD_CALL rd_stream_stop(void);
RD_API int RD_CALL rd_stream_request_keyframe(void);
RD_API void RD_CALL rd_stream_resize(int width, int height);
RD_API void RD_CALL rd_stream_set_audio_muted(int muted);
RD_API void RD_CALL rd_stream_set_sharpening(int sharpening_percent);

RD_API int RD_CALL rd_input_mouse_position(short x, short y, short ref_width, short ref_height);
RD_API int RD_CALL rd_input_mouse_move(short dx, short dy);
RD_API int RD_CALL rd_input_mouse_button(unsigned char action, int button);
RD_API int RD_CALL rd_input_scroll_v(short high_res_delta);
RD_API int RD_CALL rd_input_scroll_h(short high_res_delta);
RD_API int RD_CALL rd_input_key_event(short vk_code, char key_action, char modifiers);
RD_API int RD_CALL rd_input_utf8_text(const char* text, unsigned int length);
RD_API int RD_CALL rd_input_send_hotkey(int hotkey_id);

typedef struct _RdVideoFrameInfo {
    int width;
    int height;
    int stride;
    uint64_t frame_index;
} RdVideoFrameInfo;

typedef void (RD_CALL *RdFrameReadyCallback)(const RdVideoFrameInfo* info);

RD_API void RD_CALL rd_stream_set_frame_callback(RdFrameReadyCallback callback);
RD_API int RD_CALL rd_stream_copy_latest_frame(uint64_t last_seen_frame_index, uint8_t* dst_bgra, int dst_capacity_bytes, RdVideoFrameInfo* out_info);
#ifdef __APPLE__
RD_API int RD_CALL rd_stream_acquire_latest_pixel_buffer(uint64_t last_seen_frame_index, void** out_pixel_buffer, RdVideoFrameInfo* out_info);
#endif

#ifdef __cplusplus
}
#endif
