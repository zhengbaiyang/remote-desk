#include "stream_core_api.h"
#ifdef _WIN32
#include "d3d11_mf_video.h"
#include "opus_wasapi_audio.h"
#elif defined(__APPLE__)
#include "apple_video_decoder.h"
#include "apple_audio_coreaudio.h"
#elif defined(__ANDROID__)
#include "android_video_decoder.h"
#include "android_audio_aaudio.h"
#else
#include "linux_video_decoder.h"
#include "linux_audio_pulse.h"
#endif
#include "Limelight.h"

#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstring>
#include <mutex>
#include <string>
#include <thread>

#ifndef _WIN32
#ifndef VK_LCONTROL
#define VK_LCONTROL 0xA2
#endif
#ifndef VK_LMENU
#define VK_LMENU 0xA4
#endif
#ifndef VK_DELETE
#define VK_DELETE 0x2E
#endif
#ifndef VK_LWIN
#define VK_LWIN 0x5B
#endif
#ifndef VK_TAB
#define VK_TAB 0x09
#endif
#ifndef VK_LSHIFT
#define VK_LSHIFT 0xA0
#endif
#ifndef VK_ESCAPE
#define VK_ESCAPE 0x1B
#endif
#endif

namespace {

#ifndef _WIN32
using HWND = void*;
#endif

std::mutex g_sessionMutex;
std::condition_variable g_lifecycleCv;
bool g_lifecycleBusy = false;

std::mutex g_statsCvMutex;
std::condition_variable g_statsCv;

RdStreamCallbacks g_callbacks{};
HWND g_targetHwnd = nullptr;
int g_initViewportW = 1280;
int g_initViewportH = 720;
int g_hardwareDecode = 1;
int g_fullColorRange = 1;
int g_sharpeningPercent = 30;
std::atomic<bool> g_running{ false };
std::atomic<bool> g_connected{ false };
std::atomic<bool> g_connectionActive{ false };
std::thread g_startThread;
std::thread g_statsThread;

bool StopRunningAndNotifyStats() {
    bool wasRunning = false;
    {
        std::lock_guard<std::mutex> cvLock(g_statsCvMutex);
        wasRunning = g_running.exchange(false, std::memory_order_acq_rel);
    }
    g_statsCv.notify_all();
    return wasRunning;
}

struct LifecycleGuard {
    std::unique_lock<std::mutex>& lock;

    explicit LifecycleGuard(std::unique_lock<std::mutex>& l) : lock(l) {
        g_lifecycleCv.wait(lock, []() { return !g_lifecycleBusy; });
        g_lifecycleBusy = true;
    }

    ~LifecycleGuard() {
        if (!lock.owns_lock()) {
            lock.lock();
        }
        g_lifecycleBusy = false;
        lock.unlock();
        g_lifecycleCv.notify_all();
    }
};

// Caller must hold g_sessionMutex (via lock) and own the lifecycle gate (g_lifecycleBusy == true).
// Releases g_sessionMutex while interrupting, joining threads, and calling LiStopConnection().
void StopStreamLocked(std::unique_lock<std::mutex>& lock) {
    g_connected.store(false, std::memory_order_release);
    StopRunningAndNotifyStats();

    const bool needLiStop = g_connectionActive.exchange(false, std::memory_order_acq_rel);
    std::thread statsThread = std::move(g_statsThread);
    std::thread startThread = std::move(g_startThread);

    lock.unlock();

    if (needLiStop) {
        LiInterruptConnection();
    }

    if (statsThread.joinable()) {
        if (statsThread.get_id() != std::this_thread::get_id()) {
            statsThread.join();
        } else {
            statsThread.detach();
        }
    }

    if (startThread.joinable()) {
        if (startThread.get_id() != std::this_thread::get_id()) {
            startThread.join();
        } else {
            startThread.detach();
        }
    }

    if (needLiStop) {
        LiStopConnection();
    }

    lock.lock();
    g_callbacks = RdStreamCallbacks{};
}

int VideoSetupCallback(int videoFormat, int width, int height, int redrawRate, void* /*context*/, int /*drFlags*/) {
    return RdVideoSetup(
        videoFormat,
        width,
        height,
        redrawRate,
        g_targetHwnd,
        g_initViewportW,
        g_initViewportH,
        g_hardwareDecode,
        g_fullColorRange,
        g_sharpeningPercent);
}

void VideoStartCallback() {
    RdVideoStart();
}

void VideoStopCallback() {
    RdVideoStop();
}

void VideoCleanupCallback() {
    RdVideoCleanup();
}

int VideoSubmitDecodeUnitCallback(PDECODE_UNIT decodeUnit) {
    return RdVideoSubmitDecodeUnit(decodeUnit);
}

int AudioInitCallback(int audioConfiguration, const POPUS_MULTISTREAM_CONFIGURATION opusConfig, void* /*context*/, int /*arFlags*/) {
    return RdAudioInit(audioConfiguration, opusConfig);
}

void AudioStartCallback() {
    RdAudioStart();
}

void AudioStopCallback() {
    RdAudioStop();
}

void AudioCleanupCallback() {
    RdAudioCleanup();
}

void AudioDecodeAndPlayCallback(char* sampleData, int sampleLength) {
    RdAudioDecodeAndPlay(sampleData, sampleLength);
}

void StageStartingCallback(int stage) {
    if (!g_running.load(std::memory_order_acquire)) {
        LiInterruptConnection();
        return;
    }
    RdStageCallback onStage = nullptr;
    {
        std::lock_guard<std::mutex> lock(g_sessionMutex);
        onStage = g_callbacks.on_stage;
    }
    if (onStage) {
        onStage(stage, LiGetStageName(stage));
    }
}

void StageCompleteCallback(int /*stage*/) {
}

void StageFailedCallback(int stage, int errorCode) {
    g_connected.store(false, std::memory_order_release);
    const bool wasRunning = StopRunningAndNotifyStats();
    // Keep g_connectionActive true so rd_stream_stop() always guarantees Moonlight teardown.
    if (!wasRunning) {
        return;
    }
    RdDisconnectedCallback onDisconnected = nullptr;
    {
        std::lock_guard<std::mutex> lock(g_sessionMutex);
        onDisconnected = g_callbacks.on_disconnected;
    }
    if (onDisconnected) {
        const char* stageName = LiGetStageName(stage);
        std::string msg = std::string("连接阶段失败 [") + (stageName ? stageName : "未知") + "]";
        onDisconnected(errorCode != 0 ? errorCode : -1, msg.c_str());
    }
}

void ConnectionStartedCallback() {
    if (!g_running.load(std::memory_order_acquire)) {
        return;
    }
    g_connected.store(true, std::memory_order_release);
    RdConnectedCallback onConnected = nullptr;
    {
        std::lock_guard<std::mutex> lock(g_sessionMutex);
        onConnected = g_callbacks.on_connected;
    }
    if (onConnected) {
        onConnected();
    }
}

void ConnectionTerminatedCallback(int errorCode) {
    g_connected.store(false, std::memory_order_release);
    const bool wasRunning = StopRunningAndNotifyStats();
    // Keep g_connectionActive true: Moonlight leaves internal threads/stage active until LiStopConnection().
    if (!wasRunning) {
        return;
    }
    RdDisconnectedCallback onDisconnected = nullptr;
    {
        std::lock_guard<std::mutex> lock(g_sessionMutex);
        onDisconnected = g_callbacks.on_disconnected;
    }
    if (onDisconnected) {
        const char* msg = (errorCode == 0) ? "远控会话已正常结束" : "远控连接意外断开";
        onDisconnected(errorCode, msg);
    }
}

void ConnectionStatusUpdateCallback(int connectionStatus) {
    if (!g_running.load(std::memory_order_acquire)) {
        return;
    }
    RdConnectionStatusCallback onStatus = nullptr;
    {
        std::lock_guard<std::mutex> lock(g_sessionMutex);
        onStatus = g_callbacks.on_connection_status;
    }
    if (onStatus) {
        onStatus(connectionStatus == CONN_STATUS_POOR ? 1 : 0);
    }
}

inline short ToMoonlightKeyCode(short vk) {
    return static_cast<short>(0x8000 | (vk & 0x00FF));
}

void SendKeyDownUp(short vk, char modifiers) {
    const short wireVk = ToMoonlightKeyCode(vk);
    LiSendKeyboardEvent(wireVk, KEY_ACTION_DOWN, modifiers);
    LiSendKeyboardEvent(wireVk, KEY_ACTION_UP, modifiers);
}

} // namespace

uint32_t RD_CALL rd_stream_query_supported_codecs(void) {
    return RdQuerySupportedVideoCodecs();
}

int RD_CALL rd_stream_start(const RdStreamConfig* config, const RdStreamCallbacks* callbacks) {
#if defined(_WIN32) || defined(__ANDROID__)
    if (!config || !config->hwnd || !config->host) {
        return -1;
    }
#else
    if (!config || !config->host) {
        return -1;
    }
#endif

    std::unique_lock<std::mutex> lock(g_sessionMutex);
    LifecycleGuard gate(lock);

    // Cleanly tear down any previous session without holding g_sessionMutex across joins or LiStopConnection().
    StopStreamLocked(lock);

    g_callbacks = callbacks ? *callbacks : RdStreamCallbacks{};
    g_targetHwnd = static_cast<HWND>(config->hwnd);
    g_initViewportW = config->viewport_width > 0 ? config->viewport_width : 1280;
    g_initViewportH = config->viewport_height > 0 ? config->viewport_height : 720;
    g_hardwareDecode = config->hardware_decode;
    g_fullColorRange = (config->full_color_range != 0) ? 1 : 0;
    g_sharpeningPercent = config->sharpening_percent;

    std::string hostStr = config->host;
    std::string appVerStr = config->app_version ? config->app_version : "7.1.431.-1";
    std::string gfeVerStr = config->gfe_version ? config->gfe_version : "3.23.0.74";
    std::string rtspStr = config->rtsp_session_url ? config->rtsp_session_url : "";

    STREAM_CONFIGURATION streamCfg;
    LiInitializeStreamConfiguration(&streamCfg);
    streamCfg.width = config->width > 0 ? config->width : 1920;
    streamCfg.height = config->height > 0 ? config->height : 1080;
    streamCfg.fps = config->fps > 0 ? config->fps : 60;
    streamCfg.bitrate = config->bitrate_kbps > 0 ? config->bitrate_kbps : 35000;
    streamCfg.packetSize = (config->streaming_remotely == 0) ? 1392 : 1024;
    streamCfg.streamingRemotely = config->streaming_remotely;
    streamCfg.audioConfiguration = AUDIO_CONFIGURATION_STEREO;
    streamCfg.colorSpace = COLORSPACE_REC_709;
    streamCfg.colorRange = (config->full_color_range != 0) ? COLOR_RANGE_FULL : COLOR_RANGE_LIMITED;
    streamCfg.encryptionFlags = ENCFLG_ALL;
    streamCfg.clientRefreshRateX100 = streamCfg.fps * 100;
    std::memcpy(streamCfg.remoteInputAesKey, config->remote_input_aes_key, 16);
    std::memcpy(streamCfg.remoteInputAesIv, config->remote_input_aes_iv, 16);

    const uint32_t localCaps = RdQuerySupportedVideoCodecs();
    const bool want10Bit = (config->enable_10bit != 0);
    const bool want444 = (config->enable_yuv444 != 0);

    auto addH264Formats = [&]() {
        int mask = VIDEO_FORMAT_H264;
        if (want444 && (localCaps & RD_CODEC_H264_444)) {
            mask |= VIDEO_FORMAT_H264_HIGH8_444;
        }
        return mask;
    };
    auto addHevcFormats = [&]() {
        int mask = VIDEO_FORMAT_H265;
        if (want10Bit && (localCaps & RD_CODEC_HEVC_10BIT)) {
            mask |= VIDEO_FORMAT_H265_MAIN10;
        }
        if (want444 && (localCaps & RD_CODEC_HEVC_444)) {
            mask |= VIDEO_FORMAT_H265_REXT8_444;
            if (want10Bit && (localCaps & RD_CODEC_HEVC_10BIT)) {
                mask |= VIDEO_FORMAT_H265_REXT10_444;
            }
        }
        return mask;
    };
    auto addAv1Formats = [&]() {
#if defined(__APPLE__) || defined(__ANDROID__)
        if ((localCaps & RD_CODEC_AV1) == 0) {
            return 0;
        }
#endif
        int mask = VIDEO_FORMAT_AV1_MAIN8;
        if (want10Bit && (localCaps & RD_CODEC_AV1_10BIT)) {
            mask |= VIDEO_FORMAT_AV1_MAIN10;
        }
        if (want444 && (localCaps & RD_CODEC_AV1_444)) {
            mask |= VIDEO_FORMAT_AV1_HIGH8_444;
            if (want10Bit && (localCaps & RD_CODEC_AV1_10BIT)) {
                mask |= VIDEO_FORMAT_AV1_HIGH10_444;
            }
        }
        return mask;
    };

    switch (config->preferred_codec) {
        case RD_PREF_CODEC_AV1:
            streamCfg.supportedVideoFormats = addAv1Formats() | addHevcFormats() | addH264Formats();
            break;
        case RD_PREF_CODEC_HEVC:
            streamCfg.supportedVideoFormats = addHevcFormats() | addH264Formats();
            break;
        case RD_PREF_CODEC_H264:
            streamCfg.supportedVideoFormats = addH264Formats();
            break;
        default:
            streamCfg.supportedVideoFormats = addHevcFormats() | addH264Formats();
            break;
    }

    int serverCodecMask = config->server_codec_mode_support != 0 ? config->server_codec_mode_support : SCM_H264;

    {
        std::lock_guard<std::mutex> cvLock(g_statsCvMutex);
        g_running.store(true, std::memory_order_release);
    }
    g_connected.store(false, std::memory_order_release);
    g_connectionActive.store(true, std::memory_order_release);

    g_startThread = std::thread([hostStr, appVerStr, gfeVerStr, rtspStr, streamCfg, serverCodecMask]() mutable {
        if (!g_running.load(std::memory_order_acquire) || !g_connectionActive.load(std::memory_order_acquire)) {
            return;
        }

        SERVER_INFORMATION serverInfo;
        LiInitializeServerInformation(&serverInfo);
        serverInfo.address = hostStr.c_str();
        serverInfo.serverInfoAppVersion = appVerStr.c_str();
        serverInfo.serverInfoGfeVersion = gfeVerStr.c_str();
        serverInfo.rtspSessionUrl = rtspStr.empty() ? nullptr : rtspStr.c_str();
        serverInfo.serverCodecModeSupport = serverCodecMask;

        DECODER_RENDERER_CALLBACKS dr;
        LiInitializeVideoCallbacks(&dr);
        dr.setup = VideoSetupCallback;
        dr.start = VideoStartCallback;
        dr.stop = VideoStopCallback;
        dr.cleanup = VideoCleanupCallback;
        dr.submitDecodeUnit = VideoSubmitDecodeUnitCallback;
#ifdef _WIN32
        // Keep MF decode and potentially blocking DXGI Present off the UDP receive thread.
        // Moonlight owns the bounded frame queue and joins VideoDec on stop.
        dr.capabilities = 0;
#else
        dr.capabilities = CAPABILITY_DIRECT_SUBMIT;
#endif

        AUDIO_RENDERER_CALLBACKS ar;
        LiInitializeAudioCallbacks(&ar);
        ar.init = AudioInitCallback;
        ar.start = AudioStartCallback;
        ar.stop = AudioStopCallback;
        ar.cleanup = AudioCleanupCallback;
        ar.decodeAndPlaySample = AudioDecodeAndPlayCallback;
        ar.capabilities = CAPABILITY_DIRECT_SUBMIT;

        CONNECTION_LISTENER_CALLBACKS cl;
        LiInitializeConnectionCallbacks(&cl);
        cl.stageStarting = StageStartingCallback;
        cl.stageComplete = StageCompleteCallback;
        cl.stageFailed = StageFailedCallback;
        cl.connectionStarted = ConnectionStartedCallback;
        cl.connectionTerminated = ConnectionTerminatedCallback;
        cl.connectionStatusUpdate = ConnectionStatusUpdateCallback;

        int err = LiStartConnection(&serverInfo, &streamCfg, &cl, &dr, &ar, nullptr, 0, nullptr, 0);
        if (err != 0) {
            g_connected.store(false, std::memory_order_release);
            if (StopRunningAndNotifyStats()) {
                RdDisconnectedCallback onDisconnected = nullptr;
                {
                    std::lock_guard<std::mutex> cbLock(g_sessionMutex);
                    onDisconnected = g_callbacks.on_disconnected;
                }
                if (onDisconnected) {
                    onDisconnected(err, "无法建立串流通道，请检查网络或目标主机状态。");
                }
            }
        }
    });

    g_statsThread = std::thread([]() {
        std::unique_lock<std::mutex> cvLock(g_statsCvMutex);
        while (g_running.load(std::memory_order_acquire)) {
            g_statsCv.wait_for(cvLock, std::chrono::milliseconds(500), []() {
                return !g_running.load(std::memory_order_acquire);
            });
            if (!g_running.load(std::memory_order_acquire)) {
                break;
            }
            if (!g_connected.load(std::memory_order_acquire)) {
                continue;
            }

            cvLock.unlock();

            RdStatsCallback onStats = nullptr;
            {
                std::lock_guard<std::mutex> cbLock(g_sessionMutex);
                onStats = g_callbacks.on_stats;
            }
            if (onStats) {
                RdStreamStats stats{};
                RdVideoGetSnapshot(&stats);
                uint32_t rtt = 0, rttVar = 0;
                if (LiGetEstimatedRttInfo(&rtt, &rttVar)) {
                    stats.rtt_ms = rtt;
                    stats.rtt_variance_ms = rttVar;
                }
                if (g_running.load(std::memory_order_acquire) && g_connected.load(std::memory_order_acquire)) {
                    onStats(&stats);
                }
            }

            cvLock.lock();
        }
    });

    return 0;
}

void RD_CALL rd_stream_stop(void) {
    g_connected.store(false, std::memory_order_release);
    StopRunningAndNotifyStats();
    if (g_connectionActive.load(std::memory_order_acquire)) {
        LiInterruptConnection();
    }

    std::unique_lock<std::mutex> lock(g_sessionMutex);
    LifecycleGuard gate(lock);
    StopStreamLocked(lock);
}

int RD_CALL rd_stream_request_keyframe(void) {
    std::lock_guard<std::mutex> lock(g_sessionMutex);
    if (!g_connected.load(std::memory_order_acquire) || !g_connectionActive.load()) return 0;
    LiRequestIdrFrame();
    return 1;
}

void RD_CALL rd_stream_resize(int width, int height) {
    RdVideoResize(width, height);
}

void RD_CALL rd_stream_set_audio_muted(int muted) {
    RdAudioSetMuted(muted);
}

void RD_CALL rd_stream_set_sharpening(int sharpening_percent) {
    RdVideoSetSharpening(sharpening_percent);
}

int RD_CALL rd_input_mouse_position(short x, short y, short ref_width, short ref_height) {
    if (!g_connected.load()) return 0;
    return LiSendMousePositionEvent(x, y, ref_width, ref_height);
}

int RD_CALL rd_input_mouse_move(short dx, short dy) {
    if (!g_connected.load()) return 0;
    return LiSendMouseMoveEvent(dx, dy);
}

int RD_CALL rd_input_mouse_button(unsigned char action, int button) {
    if (!g_connected.load()) return 0;
    return LiSendMouseButtonEvent(static_cast<char>(action), button);
}

int RD_CALL rd_input_scroll_v(short high_res_delta) {
    if (!g_connected.load()) return 0;
    return LiSendHighResScrollEvent(high_res_delta);
}

int RD_CALL rd_input_scroll_h(short high_res_delta) {
    if (!g_connected.load()) return 0;
    return LiSendHighResHScrollEvent(high_res_delta);
}

int RD_CALL rd_input_key_event(short vk_code, char key_action, char modifiers) {
    if (!g_connected.load()) return 0;
    return LiSendKeyboardEvent(ToMoonlightKeyCode(vk_code), key_action, modifiers);
}

int RD_CALL rd_input_utf8_text(const char* text, unsigned int length) {
    if (!g_connected.load() || !text || length == 0) return 0;
    return LiSendUtf8TextEvent(text, length);
}

int RD_CALL rd_input_send_hotkey(int hotkey_id) {
    if (!g_connected.load()) return -1;

    switch (hotkey_id) {
        case RD_HOTKEY_CTRL_ALT_DEL:
            LiSendKeyboardEvent(ToMoonlightKeyCode(VK_LCONTROL), KEY_ACTION_DOWN, MODIFIER_CTRL);
            LiSendKeyboardEvent(ToMoonlightKeyCode(VK_LMENU), KEY_ACTION_DOWN, MODIFIER_CTRL | MODIFIER_ALT);
            LiSendKeyboardEvent(ToMoonlightKeyCode(VK_DELETE), KEY_ACTION_DOWN, MODIFIER_CTRL | MODIFIER_ALT | MODIFIER_EXTENDED);
            LiSendKeyboardEvent(ToMoonlightKeyCode(VK_DELETE), KEY_ACTION_UP, MODIFIER_CTRL | MODIFIER_ALT | MODIFIER_EXTENDED);
            LiSendKeyboardEvent(ToMoonlightKeyCode(VK_LMENU), KEY_ACTION_UP, MODIFIER_CTRL);
            LiSendKeyboardEvent(ToMoonlightKeyCode(VK_LCONTROL), KEY_ACTION_UP, 0);
            return 0;

        case RD_HOTKEY_WIN:
            SendKeyDownUp(VK_LWIN, MODIFIER_META | MODIFIER_EXTENDED);
            return 0;

        case RD_HOTKEY_WIN_D:
            LiSendKeyboardEvent(ToMoonlightKeyCode(VK_LWIN), KEY_ACTION_DOWN, MODIFIER_META | MODIFIER_EXTENDED);
            SendKeyDownUp('D', MODIFIER_META);
            LiSendKeyboardEvent(ToMoonlightKeyCode(VK_LWIN), KEY_ACTION_UP, 0);
            return 0;

        case RD_HOTKEY_ALT_TAB:
            LiSendKeyboardEvent(ToMoonlightKeyCode(VK_LMENU), KEY_ACTION_DOWN, MODIFIER_ALT);
            SendKeyDownUp(VK_TAB, MODIFIER_ALT);
            LiSendKeyboardEvent(ToMoonlightKeyCode(VK_LMENU), KEY_ACTION_UP, 0);
            return 0;

        case RD_HOTKEY_CTRL_SHIFT_ESC:
            LiSendKeyboardEvent(ToMoonlightKeyCode(VK_LCONTROL), KEY_ACTION_DOWN, MODIFIER_CTRL);
            LiSendKeyboardEvent(ToMoonlightKeyCode(VK_LSHIFT), KEY_ACTION_DOWN, MODIFIER_CTRL | MODIFIER_SHIFT);
            SendKeyDownUp(VK_ESCAPE, MODIFIER_CTRL | MODIFIER_SHIFT);
            LiSendKeyboardEvent(ToMoonlightKeyCode(VK_LSHIFT), KEY_ACTION_UP, MODIFIER_CTRL);
            LiSendKeyboardEvent(ToMoonlightKeyCode(VK_LCONTROL), KEY_ACTION_UP, 0);
            return 0;

        case RD_HOTKEY_WIN_L:
            LiSendKeyboardEvent(ToMoonlightKeyCode(VK_LWIN), KEY_ACTION_DOWN, MODIFIER_META | MODIFIER_EXTENDED);
            SendKeyDownUp('L', MODIFIER_META);
            LiSendKeyboardEvent(ToMoonlightKeyCode(VK_LWIN), KEY_ACTION_UP, 0);
            return 0;

        default:
            return -1;
    }
}

void RD_CALL rd_stream_set_frame_callback(RdFrameReadyCallback callback) {
#ifdef _WIN32
    (void)callback;
#else
    RdVideoSetFrameCallback(callback);
#endif
}

int RD_CALL rd_stream_copy_latest_frame(uint64_t last_seen_frame_index, uint8_t* dst_bgra, int dst_capacity_bytes, RdVideoFrameInfo* out_info) {
#ifdef _WIN32
    (void)last_seen_frame_index;
    (void)dst_bgra;
    (void)dst_capacity_bytes;
    (void)out_info;
    return 0;
#else
    return RdVideoCopyLatestFrame(last_seen_frame_index, dst_bgra, dst_capacity_bytes, out_info);
#endif
}

#ifdef __APPLE__
RD_API int RD_CALL rd_stream_acquire_latest_pixel_buffer(uint64_t last_seen_frame_index, void** out_pixel_buffer, RdVideoFrameInfo* out_info) {
    return RdVideoAcquireLatestPixelBuffer(last_seen_frame_index, out_pixel_buffer, out_info);
}
#endif
