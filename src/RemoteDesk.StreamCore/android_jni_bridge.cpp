#include "stream_core_api.h"

#include <android/log.h>
#include <android/native_window.h>
#include <android/native_window_jni.h>
#include <dlfcn.h>
#include <jni.h>

#include <algorithm>
#include <cstdint>
#include <cstring>
#include <mutex>
#include <string>
#include <vector>

namespace {

constexpr const char* kLogTag = "RemoteDeskJNI";

JavaVM* g_jvm = nullptr;

// ---------------------------------------------------------------------------
// JNI UTF-8 / UTF-16 & Thread Attachment Helpers
// ---------------------------------------------------------------------------

class ScopedJniEnv {
public:
    ScopedJniEnv() = default;
    ~ScopedJniEnv() {
        if (attached_ && g_jvm) {
            g_jvm->DetachCurrentThread();
        }
    }

    JNIEnv* get() {
        if (!g_jvm) {
            return nullptr;
        }
        JNIEnv* env = nullptr;
        const jint rc = g_jvm->GetEnv(reinterpret_cast<void**>(&env), JNI_VERSION_1_6);
        if (rc == JNI_OK) {
            return env;
        }
        if (rc == JNI_EDETACHED) {
            if (g_jvm->AttachCurrentThread(&env, nullptr) == JNI_OK) {
                attached_ = true;
                return env;
            }
        }
        return nullptr;
    }

    ScopedJniEnv(const ScopedJniEnv&) = delete;
    ScopedJniEnv& operator=(const ScopedJniEnv&) = delete;

private:
    bool attached_ = false;
};

jstring Utf8ToJstring(JNIEnv* env, const char* utf8) {
    if (!env) {
        return nullptr;
    }
    if (!utf8 || *utf8 == '\0') {
        return env->NewStringUTF("");
    }

    std::vector<jchar> utf16;
    const unsigned char* p = reinterpret_cast<const unsigned char*>(utf8);
    while (*p != 0) {
        uint32_t cp = 0xFFFDu;
        const unsigned char b0 = *p++;
        if (b0 < 0x80u) {
            cp = b0;
        } else if ((b0 & 0xE0u) == 0xC0u) {
            if ((*p & 0xC0u) == 0x80u) {
                const uint32_t b1 = *p++ & 0x3Fu;
                cp = ((b0 & 0x1Fu) << 6) | b1;
                if (cp < 0x80u) cp = 0xFFFDu;
            }
        } else if ((b0 & 0xF0u) == 0xE0u) {
            if ((p[0] & 0xC0u) == 0x80u && (p[1] & 0xC0u) == 0x80u) {
                const uint32_t b1 = p[0] & 0x3Fu;
                const uint32_t b2 = p[1] & 0x3Fu;
                p += 2;
                cp = ((b0 & 0x0Fu) << 12) | (b1 << 6) | b2;
                if (cp < 0x800u || (cp >= 0xD800u && cp <= 0xDFFFu)) cp = 0xFFFDu;
            }
        } else if ((b0 & 0xF8u) == 0xF0u) {
            if ((p[0] & 0xC0u) == 0x80u && (p[1] & 0xC0u) == 0x80u && (p[2] & 0xC0u) == 0x80u) {
                const uint32_t b1 = p[0] & 0x3Fu;
                const uint32_t b2 = p[1] & 0x3Fu;
                const uint32_t b3 = p[2] & 0x3Fu;
                p += 3;
                cp = ((b0 & 0x07u) << 18) | (b1 << 12) | (b2 << 6) | b3;
                if (cp < 0x10000u || cp > 0x10FFFFu) cp = 0xFFFDu;
            }
        }

        if (cp <= 0xFFFFu) {
            utf16.push_back(static_cast<jchar>(cp));
        } else {
            cp -= 0x10000u;
            utf16.push_back(static_cast<jchar>(0xD800u + (cp >> 10)));
            utf16.push_back(static_cast<jchar>(0xDC00u + (cp & 0x3FFu)));
        }
    }

    return env->NewString(utf16.data(), static_cast<jsize>(utf16.size()));
}

std::string JstringToUtf8(JNIEnv* env, jstring jstr) {
    if (!env || !jstr) {
        return {};
    }
    const jsize len = env->GetStringLength(jstr);
    if (len <= 0) {
        return {};
    }
    const jchar* chars = env->GetStringChars(jstr, nullptr);
    if (!chars) {
        return {};
    }

    std::string out;
    out.reserve(static_cast<size_t>(len) * 2);

    for (jsize i = 0; i < len; ++i) {
        uint32_t cp = chars[i];
        if (cp >= 0xD800u && cp <= 0xDBFFu && (i + 1) < len) {
            const uint32_t low = chars[i + 1];
            if (low >= 0xDC00u && low <= 0xDFFFu) {
                cp = 0x10000u + (((cp - 0xD800u) << 10) | (low - 0xDC00u));
                ++i;
            }
        }
        if (cp < 0x80u) {
            out.push_back(static_cast<char>(cp));
        } else if (cp < 0x800u) {
            out.push_back(static_cast<char>(0xC0u | (cp >> 6)));
            out.push_back(static_cast<char>(0x80u | (cp & 0x3Fu)));
        } else if (cp < 0x10000u) {
            out.push_back(static_cast<char>(0xE0u | (cp >> 12)));
            out.push_back(static_cast<char>(0x80u | ((cp >> 6) & 0x3Fu)));
            out.push_back(static_cast<char>(0x80u | (cp & 0x3Fu)));
        } else {
            out.push_back(static_cast<char>(0xF0u | (cp >> 18)));
            out.push_back(static_cast<char>(0x80u | ((cp >> 12) & 0x3Fu)));
            out.push_back(static_cast<char>(0x80u | ((cp >> 6) & 0x3Fu)));
            out.push_back(static_cast<char>(0x80u | (cp & 0x3Fu)));
        }
    }

    env->ReleaseStringChars(jstr, chars);
    return out;
}

void ClearPendingJniException(JNIEnv* env) {
    if (env && env->ExceptionCheck()) {
        env->ExceptionDescribe();
        env->ExceptionClear();
    }
}

// ---------------------------------------------------------------------------
// StreamCore Callback Bridge State
// ---------------------------------------------------------------------------

struct StreamBridgeState {
    std::mutex mutex;
    ANativeWindow* activeWindow = nullptr;
    jobject callbackRef = nullptr;
    jmethodID onStageMethod = nullptr;
    jmethodID onConnectedMethod = nullptr;
    jmethodID onDisconnectedMethod = nullptr;
    jmethodID onConnectionStatusMethod = nullptr;
    jmethodID onStatsMethod = nullptr;
};

StreamBridgeState g_streamBridge;

void ReleaseStreamBridgeResources(JNIEnv* env) {
    std::lock_guard<std::mutex> lock(g_streamBridge.mutex);
    if (g_streamBridge.activeWindow) {
        ANativeWindow_release(g_streamBridge.activeWindow);
        g_streamBridge.activeWindow = nullptr;
    }
    if (g_streamBridge.callbackRef && env) {
        env->DeleteGlobalRef(g_streamBridge.callbackRef);
    }
    g_streamBridge.callbackRef = nullptr;
    g_streamBridge.onStageMethod = nullptr;
    g_streamBridge.onConnectedMethod = nullptr;
    g_streamBridge.onDisconnectedMethod = nullptr;
    g_streamBridge.onConnectionStatusMethod = nullptr;
    g_streamBridge.onStatsMethod = nullptr;
}

void OnStageBridge(int stage, const char* stageName) {
    ScopedJniEnv scoped;
    JNIEnv* env = scoped.get();
    if (!env) return;

    jobject localCb = nullptr;
    jmethodID method = nullptr;
    {
        std::lock_guard<std::mutex> lock(g_streamBridge.mutex);
        if (g_streamBridge.callbackRef && g_streamBridge.onStageMethod) {
            localCb = env->NewLocalRef(g_streamBridge.callbackRef);
            method = g_streamBridge.onStageMethod;
        }
    }
    if (!localCb || !method) {
        if (localCb) env->DeleteLocalRef(localCb);
        return;
    }

    jstring jName = Utf8ToJstring(env, stageName ? stageName : "");
    env->CallVoidMethod(localCb, method, static_cast<jint>(stage), jName);
    ClearPendingJniException(env);
    if (jName) env->DeleteLocalRef(jName);
    env->DeleteLocalRef(localCb);
}

void OnConnectedBridge() {
    ScopedJniEnv scoped;
    JNIEnv* env = scoped.get();
    if (!env) return;

    jobject localCb = nullptr;
    jmethodID method = nullptr;
    {
        std::lock_guard<std::mutex> lock(g_streamBridge.mutex);
        if (g_streamBridge.callbackRef && g_streamBridge.onConnectedMethod) {
            localCb = env->NewLocalRef(g_streamBridge.callbackRef);
            method = g_streamBridge.onConnectedMethod;
        }
    }
    if (!localCb || !method) {
        if (localCb) env->DeleteLocalRef(localCb);
        return;
    }

    env->CallVoidMethod(localCb, method);
    ClearPendingJniException(env);
    env->DeleteLocalRef(localCb);
}

void OnDisconnectedBridge(int errorCode, const char* message) {
    ScopedJniEnv scoped;
    JNIEnv* env = scoped.get();
    if (!env) return;

    jobject localCb = nullptr;
    jmethodID method = nullptr;
    {
        std::lock_guard<std::mutex> lock(g_streamBridge.mutex);
        if (g_streamBridge.callbackRef && g_streamBridge.onDisconnectedMethod) {
            localCb = env->NewLocalRef(g_streamBridge.callbackRef);
            method = g_streamBridge.onDisconnectedMethod;
        }
    }
    if (!localCb || !method) {
        if (localCb) env->DeleteLocalRef(localCb);
        return;
    }

    jstring jMsg = Utf8ToJstring(env, message ? message : "");
    env->CallVoidMethod(localCb, method, static_cast<jint>(errorCode), jMsg);
    ClearPendingJniException(env);
    if (jMsg) env->DeleteLocalRef(jMsg);
    env->DeleteLocalRef(localCb);
}

void OnConnectionStatusBridge(int isPoor) {
    ScopedJniEnv scoped;
    JNIEnv* env = scoped.get();
    if (!env) return;

    jobject localCb = nullptr;
    jmethodID method = nullptr;
    {
        std::lock_guard<std::mutex> lock(g_streamBridge.mutex);
        if (g_streamBridge.callbackRef && g_streamBridge.onConnectionStatusMethod) {
            localCb = env->NewLocalRef(g_streamBridge.callbackRef);
            method = g_streamBridge.onConnectionStatusMethod;
        }
    }
    if (!localCb || !method) {
        if (localCb) env->DeleteLocalRef(localCb);
        return;
    }

    env->CallVoidMethod(localCb, method, isPoor != 0 ? JNI_TRUE : JNI_FALSE);
    ClearPendingJniException(env);
    env->DeleteLocalRef(localCb);
}

void OnStatsBridge(const RdStreamStats* stats) {
    if (!stats) return;
    ScopedJniEnv scoped;
    JNIEnv* env = scoped.get();
    if (!env) return;

    jobject localCb = nullptr;
    jmethodID method = nullptr;
    {
        std::lock_guard<std::mutex> lock(g_streamBridge.mutex);
        if (g_streamBridge.callbackRef && g_streamBridge.onStatsMethod) {
            localCb = env->NewLocalRef(g_streamBridge.callbackRef);
            method = g_streamBridge.onStatsMethod;
        }
    }
    if (!localCb || !method) {
        if (localCb) env->DeleteLocalRef(localCb);
        return;
    }

    env->CallVoidMethod(
        localCb,
        method,
        static_cast<jdouble>(stats->received_fps),
        static_cast<jdouble>(stats->rendered_fps),
        static_cast<jdouble>(stats->decode_time_ms),
        static_cast<jint>(stats->rtt_ms),
        static_cast<jint>(stats->rtt_variance_ms),
        static_cast<jint>(stats->bitrate_kbps),
        static_cast<jint>(stats->dropped_frames),
        static_cast<jint>(stats->video_width),
        static_cast<jint>(stats->video_height),
        static_cast<jint>(stats->active_codec),
        stats->hw_accelerated != 0 ? JNI_TRUE : JNI_FALSE,
        static_cast<jint>(stats->active_bit_depth),
        stats->active_chroma_444 != 0 ? JNI_TRUE : JNI_FALSE,
        stats->active_full_range != 0 ? JNI_TRUE : JNI_FALSE,
        stats->active_hdr != 0 ? JNI_TRUE : JNI_FALSE);
    ClearPendingJniException(env);
    env->DeleteLocalRef(localCb);
}

// ---------------------------------------------------------------------------
// EasyTier FFI Dynamic Loader
// ---------------------------------------------------------------------------

struct EtKeyValuePair {
    const char* key;
    const char* value;
};

using FnParseConfig = int32_t (*)(const char*);
using FnRunNetworkInstance = int32_t (*)(const char*);
using FnRetainNetworkInstance = int32_t (*)(const char**, uintptr_t);
using FnCollectNetworkInfos = int32_t (*)(EtKeyValuePair*, uintptr_t);
using FnGetErrorMsg = void (*)(const char**);
using FnFreeString = void (*)(char*);

struct EasyTierFfiState {
    std::mutex mutex;
    void* handle = nullptr;
    bool loaded = false;
    std::string loadError;

    FnParseConfig parseConfig = nullptr;
    FnRunNetworkInstance runNetworkInstance = nullptr;
    FnRetainNetworkInstance retainNetworkInstance = nullptr;
    FnCollectNetworkInfos collectNetworkInfos = nullptr;
    FnGetErrorMsg getErrorMsg = nullptr;
    FnFreeString freeString = nullptr;
};

EasyTierFfiState g_et;

bool EnsureEasyTierLoadedLocked() {
    if (g_et.loaded) {
        return true;
    }

    (void)dlerror();
    void* h = dlopen("libeasytier_ffi.so", RTLD_NOW);
    if (!h) {
        const char* err = dlerror();
        g_et.loadError = err ? err : "dlopen(libeasytier_ffi.so) failed";
        __android_log_print(ANDROID_LOG_WARN, kLogTag, "EasyTier unavailable: %s", g_et.loadError.c_str());
        return false;
    }

    auto resolve = [&](const char* sym) -> void* {
        (void)dlerror();
        void* fn = dlsym(h, sym);
        if (!fn) {
            const char* err = dlerror();
            g_et.loadError = std::string("Missing symbol ") + sym + (err ? std::string(": ") + err : "");
        }
        return fn;
    };

    auto fnParse = reinterpret_cast<FnParseConfig>(resolve("parse_config"));
    auto fnRun = reinterpret_cast<FnRunNetworkInstance>(resolve("run_network_instance"));
    auto fnRetain = reinterpret_cast<FnRetainNetworkInstance>(resolve("retain_network_instance"));
    auto fnCollect = reinterpret_cast<FnCollectNetworkInfos>(resolve("collect_network_infos"));
    auto fnGetErr = reinterpret_cast<FnGetErrorMsg>(resolve("get_error_msg"));
    auto fnFree = reinterpret_cast<FnFreeString>(resolve("free_string"));

    if (!fnParse || !fnRun || !fnRetain || !fnCollect || !fnGetErr || !fnFree) {
        __android_log_print(ANDROID_LOG_ERROR, kLogTag, "EasyTier symbol resolution failed: %s", g_et.loadError.c_str());
        dlclose(h);
        return false;
    }

    g_et.handle = h;
    g_et.parseConfig = fnParse;
    g_et.runNetworkInstance = fnRun;
    g_et.retainNetworkInstance = fnRetain;
    g_et.collectNetworkInfos = fnCollect;
    g_et.getErrorMsg = fnGetErr;
    g_et.freeString = fnFree;
    g_et.loadError.clear();
    g_et.loaded = true;
    return true;
}

} // namespace

extern "C" {

JNIEXPORT jint JNICALL JNI_OnLoad(JavaVM* vm, void* /*reserved*/) {
    g_jvm = vm;
    return JNI_VERSION_1_6;
}

// ---------------------------------------------------------------------------
// com.remotedesk.android.streaming.StreamCoreNative
// ---------------------------------------------------------------------------

JNIEXPORT jint JNICALL
Java_com_remotedesk_android_streaming_StreamCoreNative_nativeQuerySupportedCodecs(
    JNIEnv* /*env*/,
    jobject /*thiz*/)
{
    return static_cast<jint>(rd_stream_query_supported_codecs());
}

JNIEXPORT jint JNICALL
Java_com_remotedesk_android_streaming_StreamCoreNative_nativeStart(
    JNIEnv* env,
    jobject /*thiz*/,
    jobject surface,
    jint viewportWidth,
    jint viewportHeight,
    jstring host,
    jstring appVersion,
    jstring gfeVersion,
    jstring rtspSessionUrl,
    jint width,
    jint height,
    jint fps,
    jint bitrateKbps,
    jint serverCodecModeSupport,
    jint preferredCodec,
    jboolean hardwareDecode,
    jint streamingRemotely,
    jbyteArray aesKey,
    jbyteArray aesIv,
    jboolean fullColorRange,
    jboolean enable10Bit,
    jboolean enableYuv444,
    jint sharpeningPercent,
    jobject callback)
{
    if (!env) {
        return -1;
    }
    if (!g_jvm) {
        env->GetJavaVM(&g_jvm);
    }

    // Tear down any previous stream before binding a new Surface and callback.
    rd_stream_stop();
    ReleaseStreamBridgeResources(env);

    if (!surface || !host || !aesKey || !aesIv || !callback) {
        return -1;
    }

    if (env->GetArrayLength(aesKey) < 16 || env->GetArrayLength(aesIv) < 16) {
        return -1;
    }

    ANativeWindow* window = ANativeWindow_fromSurface(env, surface);
    if (!window) {
        __android_log_print(ANDROID_LOG_ERROR, kLogTag, "ANativeWindow_fromSurface returned null");
        return -1;
    }

    jobject cbGlobalRef = env->NewGlobalRef(callback);
    if (!cbGlobalRef) {
        ANativeWindow_release(window);
        return -1;
    }

    jclass cbClass = env->GetObjectClass(callback);
    if (!cbClass) {
        env->DeleteGlobalRef(cbGlobalRef);
        ANativeWindow_release(window);
        return -1;
    }

    jmethodID mStage = env->GetMethodID(cbClass, "onStage", "(ILjava/lang/String;)V");
    jmethodID mConnected = env->GetMethodID(cbClass, "onConnected", "()V");
    jmethodID mDisconnected = env->GetMethodID(cbClass, "onDisconnected", "(ILjava/lang/String;)V");
    jmethodID mStatus = env->GetMethodID(cbClass, "onConnectionStatus", "(Z)V");
    jmethodID mStats = env->GetMethodID(cbClass, "onStats", "(DDDIIIIIIIZIZZZ)V");
    env->DeleteLocalRef(cbClass);
    ClearPendingJniException(env);

    if (!mStage || !mConnected || !mDisconnected || !mStatus || !mStats) {
        __android_log_print(ANDROID_LOG_ERROR, kLogTag, "Failed to resolve StreamCoreCallback JNI methods");
        env->DeleteGlobalRef(cbGlobalRef);
        ANativeWindow_release(window);
        return -1;
    }

    {
        std::lock_guard<std::mutex> lock(g_streamBridge.mutex);
        g_streamBridge.activeWindow = window;
        g_streamBridge.callbackRef = cbGlobalRef;
        g_streamBridge.onStageMethod = mStage;
        g_streamBridge.onConnectedMethod = mConnected;
        g_streamBridge.onDisconnectedMethod = mDisconnected;
        g_streamBridge.onConnectionStatusMethod = mStatus;
        g_streamBridge.onStatsMethod = mStats;
    }

    const std::string hostStr = JstringToUtf8(env, host);
    const std::string appVerStr = JstringToUtf8(env, appVersion);
    const std::string gfeVerStr = JstringToUtf8(env, gfeVersion);
    const std::string rtspStr = JstringToUtf8(env, rtspSessionUrl);

    RdStreamConfig cfg{};
    cfg.hwnd = window;
    cfg.viewport_width = viewportWidth;
    cfg.viewport_height = viewportHeight;
    cfg.host = hostStr.c_str();
    cfg.app_version = appVerStr.empty() ? nullptr : appVerStr.c_str();
    cfg.gfe_version = gfeVerStr.empty() ? nullptr : gfeVerStr.c_str();
    cfg.rtsp_session_url = rtspStr.empty() ? nullptr : rtspStr.c_str();
    cfg.width = width;
    cfg.height = height;
    cfg.fps = fps;
    cfg.bitrate_kbps = bitrateKbps;
    cfg.server_codec_mode_support = serverCodecModeSupport;
    cfg.preferred_codec = preferredCodec;
    cfg.hardware_decode = (hardwareDecode == JNI_TRUE) ? 1 : 0;
    cfg.streaming_remotely = streamingRemotely;

    jbyte keyBuf[16]{};
    jbyte ivBuf[16]{};
    env->GetByteArrayRegion(aesKey, 0, 16, keyBuf);
    env->GetByteArrayRegion(aesIv, 0, 16, ivBuf);
    std::memcpy(cfg.remote_input_aes_key, keyBuf, 16);
    std::memcpy(cfg.remote_input_aes_iv, ivBuf, 16);

    cfg.full_color_range = (fullColorRange == JNI_TRUE) ? 1 : 0;
    cfg.enable_10bit = (enable10Bit == JNI_TRUE) ? 1 : 0;
    cfg.enable_yuv444 = (enableYuv444 == JNI_TRUE) ? 1 : 0;
    cfg.sharpening_percent = sharpeningPercent;

    RdStreamCallbacks cbs{};
    cbs.on_stage = OnStageBridge;
    cbs.on_connected = OnConnectedBridge;
    cbs.on_disconnected = OnDisconnectedBridge;
    cbs.on_connection_status = OnConnectionStatusBridge;
    cbs.on_stats = OnStatsBridge;

    const int rc = rd_stream_start(&cfg, &cbs);
    if (rc != 0) {
        rd_stream_stop();
        ReleaseStreamBridgeResources(env);
    }
    return static_cast<jint>(rc);
}

JNIEXPORT void JNICALL
Java_com_remotedesk_android_streaming_StreamCoreNative_nativeStop(
    JNIEnv* env,
    jobject /*thiz*/)
{
    rd_stream_stop();
    ReleaseStreamBridgeResources(env);
}

JNIEXPORT void JNICALL
Java_com_remotedesk_android_streaming_StreamCoreNative_nativeResize(
    JNIEnv* /*env*/,
    jobject /*thiz*/,
    jint width,
    jint height)
{
    rd_stream_resize(width, height);
}

JNIEXPORT void JNICALL
Java_com_remotedesk_android_streaming_StreamCoreNative_nativeSetAudioMuted(
    JNIEnv* /*env*/,
    jobject /*thiz*/,
    jboolean muted)
{
    rd_stream_set_audio_muted(muted == JNI_TRUE ? 1 : 0);
}

JNIEXPORT void JNICALL
Java_com_remotedesk_android_streaming_StreamCoreNative_nativeSetSharpening(
    JNIEnv* /*env*/,
    jobject /*thiz*/,
    jint percent)
{
    rd_stream_set_sharpening(percent);
}

JNIEXPORT jint JNICALL
Java_com_remotedesk_android_streaming_StreamCoreNative_nativeSendMousePosition(
    JNIEnv* /*env*/,
    jobject /*thiz*/,
    jshort x,
    jshort y,
    jshort refWidth,
    jshort refHeight)
{
    return static_cast<jint>(rd_input_mouse_position(x, y, refWidth, refHeight));
}

JNIEXPORT jint JNICALL
Java_com_remotedesk_android_streaming_StreamCoreNative_nativeSendMouseMove(
    JNIEnv* /*env*/,
    jobject /*thiz*/,
    jshort dx,
    jshort dy)
{
    return static_cast<jint>(rd_input_mouse_move(dx, dy));
}

JNIEXPORT jint JNICALL
Java_com_remotedesk_android_streaming_StreamCoreNative_nativeSendMouseButton(
    JNIEnv* /*env*/,
    jobject /*thiz*/,
    jbyte action,
    jint button)
{
    return static_cast<jint>(rd_input_mouse_button(static_cast<unsigned char>(action), button));
}

JNIEXPORT jint JNICALL
Java_com_remotedesk_android_streaming_StreamCoreNative_nativeSendScrollV(
    JNIEnv* /*env*/,
    jobject /*thiz*/,
    jshort highResDelta)
{
    return static_cast<jint>(rd_input_scroll_v(highResDelta));
}

JNIEXPORT jint JNICALL
Java_com_remotedesk_android_streaming_StreamCoreNative_nativeSendScrollH(
    JNIEnv* /*env*/,
    jobject /*thiz*/,
    jshort highResDelta)
{
    return static_cast<jint>(rd_input_scroll_h(highResDelta));
}

JNIEXPORT jint JNICALL
Java_com_remotedesk_android_streaming_StreamCoreNative_nativeSendKeyEvent(
    JNIEnv* /*env*/,
    jobject /*thiz*/,
    jshort vkCode,
    jbyte keyAction,
    jbyte modifiers)
{
    return static_cast<jint>(rd_input_key_event(vkCode, static_cast<char>(keyAction), static_cast<char>(modifiers)));
}

JNIEXPORT jint JNICALL
Java_com_remotedesk_android_streaming_StreamCoreNative_nativeSendUtf8Text(
    JNIEnv* env,
    jobject /*thiz*/,
    jstring text)
{
    if (!env || !text) {
        return 0;
    }
    const std::string utf8 = JstringToUtf8(env, text);
    if (utf8.empty()) {
        return 0;
    }
    return static_cast<jint>(rd_input_utf8_text(utf8.c_str(), static_cast<unsigned int>(utf8.size())));
}

JNIEXPORT jint JNICALL
Java_com_remotedesk_android_streaming_StreamCoreNative_nativeSendHotkey(
    JNIEnv* /*env*/,
    jobject /*thiz*/,
    jint hotkeyId)
{
    return static_cast<jint>(rd_input_send_hotkey(hotkeyId));
}

// ---------------------------------------------------------------------------
// com.remotedesk.android.network.EasyTierNative
// ---------------------------------------------------------------------------

JNIEXPORT jboolean JNICALL
Java_com_remotedesk_android_network_EasyTierNative_nativeIsAvailable(
    JNIEnv* /*env*/,
    jobject /*thiz*/)
{
    std::lock_guard<std::mutex> lock(g_et.mutex);
    return EnsureEasyTierLoadedLocked() ? JNI_TRUE : JNI_FALSE;
}

JNIEXPORT jint JNICALL
Java_com_remotedesk_android_network_EasyTierNative_nativeParseConfig(
    JNIEnv* env,
    jobject /*thiz*/,
    jstring configToml)
{
    if (!env || !configToml) {
        return -1;
    }
    const std::string toml = JstringToUtf8(env, configToml);

    std::lock_guard<std::mutex> lock(g_et.mutex);
    if (!EnsureEasyTierLoadedLocked()) {
        return -1;
    }
    return static_cast<jint>(g_et.parseConfig(toml.c_str()));
}

JNIEXPORT jint JNICALL
Java_com_remotedesk_android_network_EasyTierNative_nativeRunNetworkInstance(
    JNIEnv* env,
    jobject /*thiz*/,
    jstring configToml)
{
    if (!env || !configToml) {
        return -1;
    }
    const std::string toml = JstringToUtf8(env, configToml);

    std::lock_guard<std::mutex> lock(g_et.mutex);
    if (!EnsureEasyTierLoadedLocked()) {
        return -1;
    }
    return static_cast<jint>(g_et.runNetworkInstance(toml.c_str()));
}

JNIEXPORT jint JNICALL
Java_com_remotedesk_android_network_EasyTierNative_nativeRetainNetworkInstances(
    JNIEnv* env,
    jobject /*thiz*/,
    jobjectArray instanceNames)
{
    std::vector<std::string> ownedNames;
    if (env && instanceNames) {
        const jsize len = env->GetArrayLength(instanceNames);
        ownedNames.reserve(static_cast<size_t>(std::max<jsize>(0, len)));
        for (jsize i = 0; i < len; ++i) {
            auto jName = static_cast<jstring>(env->GetObjectArrayElement(instanceNames, i));
            if (jName) {
                ownedNames.push_back(JstringToUtf8(env, jName));
                env->DeleteLocalRef(jName);
            }
        }
    }

    std::lock_guard<std::mutex> lock(g_et.mutex);
    if (!EnsureEasyTierLoadedLocked()) {
        return -1;
    }

    if (ownedNames.empty()) {
        // Pass a valid non-null aligned stack pointer when length == 0 so Rust slice::from_raw_parts never sees NULL.
        const char* dummy = nullptr;
        return static_cast<jint>(g_et.retainNetworkInstance(&dummy, 0));
    }

    std::vector<const char*> ptrs;
    ptrs.reserve(ownedNames.size());
    for (const std::string& name : ownedNames) {
        ptrs.push_back(name.c_str());
    }
    return static_cast<jint>(g_et.retainNetworkInstance(ptrs.data(), static_cast<uintptr_t>(ptrs.size())));
}

JNIEXPORT jobjectArray JNICALL
Java_com_remotedesk_android_network_EasyTierNative_nativeCollectNetworkInfos(
    JNIEnv* env,
    jobject /*thiz*/,
    jint maxInstances)
{
    if (!env) {
        return nullptr;
    }
    jclass stringClass = env->FindClass("java/lang/String");
    if (!stringClass) {
        return nullptr;
    }

    const int capacity = std::clamp(static_cast<int>(maxInstances), 1, 256);
    std::vector<EtKeyValuePair> pairs(static_cast<size_t>(capacity));
    int32_t rc = -1;
    FnFreeString fnFree = nullptr;

    {
        std::lock_guard<std::mutex> lock(g_et.mutex);
        if (!EnsureEasyTierLoadedLocked()) {
            jobjectArray emptyArr = env->NewObjectArray(0, stringClass, nullptr);
            env->DeleteLocalRef(stringClass);
            return emptyArr;
        }
        rc = g_et.collectNetworkInfos(pairs.data(), static_cast<uintptr_t>(capacity));
        fnFree = g_et.freeString;
    }

    if (rc <= 0) {
        jobjectArray emptyArr = env->NewObjectArray(0, stringClass, nullptr);
        env->DeleteLocalRef(stringClass);
        return emptyArr;
    }

    const int count = std::min(static_cast<int>(rc), capacity);
    jobjectArray result = env->NewObjectArray(static_cast<jsize>(count * 2), stringClass, nullptr);
    env->DeleteLocalRef(stringClass);

    for (int i = 0; i < count; ++i) {
        const char* rawKey = pairs[i].key;
        const char* rawVal = pairs[i].value;

        if (result) {
            jstring jKey = Utf8ToJstring(env, rawKey ? rawKey : "");
            jstring jVal = Utf8ToJstring(env, rawVal ? rawVal : "{}");
            if (jKey) {
                env->SetObjectArrayElement(result, static_cast<jsize>(i * 2), jKey);
                env->DeleteLocalRef(jKey);
            }
            if (jVal) {
                env->SetObjectArrayElement(result, static_cast<jsize>(i * 2 + 1), jVal);
                env->DeleteLocalRef(jVal);
            }
        }

        if (fnFree) {
            if (rawKey) fnFree(const_cast<char*>(rawKey));
            if (rawVal) fnFree(const_cast<char*>(rawVal));
        }
    }

    return result;
}

JNIEXPORT jstring JNICALL
Java_com_remotedesk_android_network_EasyTierNative_nativeGetLastError(
    JNIEnv* env,
    jobject /*thiz*/)
{
    if (!env) {
        return nullptr;
    }
    std::lock_guard<std::mutex> lock(g_et.mutex);
    if (!g_et.loaded) {
        return Utf8ToJstring(env, g_et.loadError.c_str());
    }
    const char* err = nullptr;
    g_et.getErrorMsg(&err);
    return Utf8ToJstring(env, err ? err : "");
}

} // extern "C"
