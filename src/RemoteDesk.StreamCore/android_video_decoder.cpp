#include "android_video_decoder.h"

#include <android/log.h>
#include <android/native_window.h>
#include <media/NdkMediaCodec.h>
#include <media/NdkMediaFormat.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cstdint>
#include <cstring>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

namespace {

constexpr const char* kLogTag = "RemoteDeskVideo";

struct SubmitTimestamp {
    uint64_t ptsUs = 0;
    std::chrono::steady_clock::time_point submitTime{};
    bool valid = false;
};

struct AndroidVideoState {
    std::mutex codecMutex;
    std::mutex statsMutex;
    std::mutex ptsMutex;

    ANativeWindow* window = nullptr;
    AMediaCodec* codec = nullptr;
    bool codecStarted = false;

    int videoFormat = 0;
    int streamW = 1920;
    int streamH = 1080;
    std::atomic<int> viewportW{ 1280 };
    std::atomic<int> viewportH{ 720 };
    int redrawRate = 60;
    bool preferHw = true;
    bool fullColorRange = true;
    bool hwAccelerated = false;
    bool hdrActive = false;
    std::atomic<int> sharpeningPercent{ 0 };

    std::atomic<bool> stopping{ false };
    std::atomic<bool> streamStarted{ false };
    bool hasKeyFrame = false;

    std::thread outputThread;

    std::vector<uint8_t> csdBuffer;
    std::vector<uint8_t> frameBuffer;

    static constexpr size_t kPtsRingSize = 32;
    SubmitTimestamp ptsRing[kPtsRingSize]{};
    size_t ptsWriteIdx = 0;

    std::atomic<uint64_t> rxFramesInWindow{ 0 };
    std::atomic<uint64_t> txFramesInWindow{ 0 };
    std::atomic<uint64_t> bytesInWindow{ 0 };
    std::atomic<uint32_t> droppedFrames{ 0 };
    double lastRxFps = 0.0;
    double lastTxFps = 0.0;
    double lastDecodeMs = 0.0;
    uint32_t lastBitrateKbps = 0;
    std::chrono::steady_clock::time_point windowStart = std::chrono::steady_clock::now();
};

AndroidVideoState g_video;

bool StartsWith(const char* str, const char* prefix) {
    if (!str || !prefix) return false;
    const size_t len = std::strlen(prefix);
    return std::strncmp(str, prefix, len) == 0;
}

bool IsSoftwareCodecName(const char* name) {
    if (!name) return false;
    return StartsWith(name, "OMX.google.") ||
           StartsWith(name, "c2.android.") ||
           StartsWith(name, "OMX.SEC.avc.sw.") ||
           StartsWith(name, "OMX.MTK.VIDEO.DECODER.SW.");
}

bool ProbeDecoderSupport(const char* mime, bool requireHardware) {
    AMediaCodec* probe = AMediaCodec_createDecoderByType(mime);
    if (!probe) {
        return false;
    }
    bool supported = true;
    if (requireHardware) {
        char* name = nullptr;
        if (AMediaCodec_getName(probe, &name) == AMEDIA_OK && name != nullptr) {
            if (IsSoftwareCodecName(name)) {
                supported = false;
            }
            AMediaCodec_releaseName(probe, name);
        }
    }
    AMediaCodec_delete(probe);
    return supported;
}

int FormatToPrefCodec(int videoFormat) {
    if (videoFormat & VIDEO_FORMAT_MASK_AV1) return RD_PREF_CODEC_AV1;
    if (videoFormat & VIDEO_FORMAT_MASK_H265) return RD_PREF_CODEC_HEVC;
    return RD_PREF_CODEC_H264;
}

const char* FormatToMime(int videoFormat) {
    if (videoFormat & VIDEO_FORMAT_MASK_AV1) return "video/av01";
    if (videoFormat & VIDEO_FORMAT_MASK_H265) return "video/hevc";
    return "video/avc";
}

void RecordSubmitPts(AndroidVideoState& s, uint64_t ptsUs) {
    std::lock_guard<std::mutex> lock(s.ptsMutex);
    s.ptsRing[s.ptsWriteIdx].ptsUs = ptsUs;
    s.ptsRing[s.ptsWriteIdx].submitTime = std::chrono::steady_clock::now();
    s.ptsRing[s.ptsWriteIdx].valid = true;
    s.ptsWriteIdx = (s.ptsWriteIdx + 1) % AndroidVideoState::kPtsRingSize;
}

double ConsumeDecodeLatencyMs(AndroidVideoState& s, int64_t ptsUs) {
    const auto now = std::chrono::steady_clock::now();
    std::lock_guard<std::mutex> lock(s.ptsMutex);
    for (size_t i = 0; i < AndroidVideoState::kPtsRingSize; ++i) {
        if (s.ptsRing[i].valid && static_cast<int64_t>(s.ptsRing[i].ptsUs) == ptsUs) {
            s.ptsRing[i].valid = false;
            return std::chrono::duration_cast<std::chrono::microseconds>(now - s.ptsRing[i].submitTime).count() / 1000.0;
        }
    }
    return -1.0;
}

void UpdateTelemetryWindow(AndroidVideoState& s, double latestDecodeMs) {
    const auto now = std::chrono::steady_clock::now();
    std::lock_guard<std::mutex> lock(s.statsMutex);
    if (latestDecodeMs >= 0.0) {
        s.lastDecodeMs = (s.lastDecodeMs <= 0.0) ? latestDecodeMs : (s.lastDecodeMs * 0.8 + latestDecodeMs * 0.2);
    }

    const double elapsedSec = std::chrono::duration_cast<std::chrono::microseconds>(now - s.windowStart).count() / 1000000.0;
    if (elapsedSec >= 0.5) {
        const uint64_t rx = s.rxFramesInWindow.exchange(0, std::memory_order_relaxed);
        const uint64_t tx = s.txFramesInWindow.exchange(0, std::memory_order_relaxed);
        const uint64_t bytes = s.bytesInWindow.exchange(0, std::memory_order_relaxed);
        s.lastRxFps = rx / elapsedSec;
        s.lastTxFps = tx / elapsedSec;
        s.lastBitrateKbps = static_cast<uint32_t>((bytes * 8.0) / (elapsedSec * 1000.0));
        s.windowStart = now;
    }
}

void JoinOutputThread(AndroidVideoState& s) {
    std::thread toJoin = std::move(s.outputThread);
    if (toJoin.joinable()) {
        if (toJoin.get_id() != std::this_thread::get_id()) {
            toJoin.join();
        } else {
            toJoin.detach();
        }
    }
}

void DestroyCodecLocked(AndroidVideoState& s) {
    if (s.codec) {
        if (s.codecStarted) {
            AMediaCodec_stop(s.codec);
            s.codecStarted = false;
        }
        AMediaCodec_delete(s.codec);
        s.codec = nullptr;
    }
    if (s.window) {
        ANativeWindow_release(s.window);
        s.window = nullptr;
    }
    s.hwAccelerated = false;
    s.hasKeyFrame = false;
}

AMediaFormat* BuildMediaFormat(const char* mime, int width, int height, int redrawRate, bool fullColorRange, int level) {
    AMediaFormat* fmt = AMediaFormat_new();
    if (!fmt) {
        return nullptr;
    }
    AMediaFormat_setString(fmt, AMEDIAFORMAT_KEY_MIME, mime);
    AMediaFormat_setInt32(fmt, AMEDIAFORMAT_KEY_WIDTH, width);
    AMediaFormat_setInt32(fmt, AMEDIAFORMAT_KEY_HEIGHT, height);

    if (level >= 1) {
        // Android 11+ standard low-latency key (ignored safely on Android 10)
        AMediaFormat_setInt32(fmt, "low-latency", 1);
    }
    if (level >= 2) {
        // Best-effort vendor low-latency hints and realtime operating rate
        AMediaFormat_setInt32(fmt, "vendor.qti-ext-dec-low-latency.enable", 1);
        AMediaFormat_setInt32(fmt, "vendor.rtc-ext-dec-low-latency.enable", 1);
        AMediaFormat_setInt32(fmt, "priority", 0);
        AMediaFormat_setInt32(fmt, "operating-rate", redrawRate > 0 ? redrawRate : 120);
        AMediaFormat_setInt32(fmt, "color-range", fullColorRange ? 1 : 2);
    }
    return fmt;
}

AMediaCodec* CreateConfiguredCodec(const char* mime, int width, int height, int redrawRate, ANativeWindow* window, bool preferHw, bool fullColorRange, bool& outHwAccelerated) {
    AMediaCodec* codec = nullptr;
    if (!preferHw) {
        const char* swName = nullptr;
        if (std::strcmp(mime, "video/hevc") == 0) {
            swName = "c2.android.hevc.decoder";
        } else if (std::strcmp(mime, "video/av01") == 0) {
            swName = "c2.android.av1.decoder";
        } else {
            swName = "c2.android.avc.decoder";
        }
        codec = AMediaCodec_createCodecByName(swName);
    }
    if (!codec) {
        codec = AMediaCodec_createDecoderByType(mime);
    }
    if (!codec) {
        return nullptr;
    }

    outHwAccelerated = true;
    char* codecName = nullptr;
    if (AMediaCodec_getName(codec, &codecName) == AMEDIA_OK && codecName != nullptr) {
        outHwAccelerated = !IsSoftwareCodecName(codecName);
        __android_log_print(ANDROID_LOG_INFO, kLogTag, "Created decoder '%s' (hw=%d)", codecName, outHwAccelerated ? 1 : 0);
        AMediaCodec_releaseName(codec, codecName);
    }

    media_status_t st = AMEDIA_ERROR_UNKNOWN;
    for (int level = 2; level >= 0; --level) {
        AMediaFormat* fmt = BuildMediaFormat(mime, width, height, redrawRate, fullColorRange, level);
        if (!fmt) {
            continue;
        }
        st = AMediaCodec_configure(codec, fmt, window, nullptr, 0);
        AMediaFormat_delete(fmt);
        if (st == AMEDIA_OK) {
            break;
        }
        __android_log_print(ANDROID_LOG_WARN, kLogTag, "AMediaCodec_configure level=%d failed (status=%d)", level, static_cast<int>(st));
    }

    if (st != AMEDIA_OK) {
        AMediaCodec_delete(codec);
        return nullptr;
    }

    return codec;
}

bool QueueInputBufferData(AMediaCodec* codec, const uint8_t* data, size_t size, uint64_t ptsUs, uint32_t flags) {
    if (!codec || !data || size == 0) {
        return false;
    }

    for (int attempt = 0; attempt < 10; ++attempt) {
        if (g_video.stopping.load(std::memory_order_acquire)) {
            return false;
        }
        const ssize_t inIdx = AMediaCodec_dequeueInputBuffer(codec, 10000);
        if (inIdx == AMEDIACODEC_INFO_TRY_AGAIN_LATER) {
            continue;
        }
        if (inIdx < 0) {
            return false;
        }

        size_t bufCapacity = 0;
        uint8_t* dst = AMediaCodec_getInputBuffer(codec, static_cast<size_t>(inIdx), &bufCapacity);
        if (!dst || bufCapacity < size) {
            AMediaCodec_queueInputBuffer(codec, static_cast<size_t>(inIdx), 0, 0, ptsUs, 0);
            return false;
        }

        std::memcpy(dst, data, size);
        const media_status_t st = AMediaCodec_queueInputBuffer(
            codec,
            static_cast<size_t>(inIdx),
            0,
            size,
            ptsUs,
            flags);
        return st == AMEDIA_OK;
    }

    return false;
}

void OutputDrainerLoop() {
    while (!g_video.stopping.load(std::memory_order_acquire)) {
        AMediaCodec* codec = g_video.codec;
        if (!codec || !g_video.codecStarted) {
            break;
        }

        AMediaCodecBufferInfo info{};
        const ssize_t outIdx = AMediaCodec_dequeueOutputBuffer(codec, &info, 10000);
        if (outIdx >= 0) {
            const bool drop = g_video.stopping.load(std::memory_order_acquire) || (info.size == 0);
            AMediaCodec_releaseOutputBuffer(codec, static_cast<size_t>(outIdx), !drop);
            if (!drop) {
                g_video.txFramesInWindow.fetch_add(1, std::memory_order_relaxed);
                const double decodeMs = ConsumeDecodeLatencyMs(g_video, info.presentationTimeUs);
                UpdateTelemetryWindow(g_video, decodeMs);
            }
        } else if (outIdx == AMEDIACODEC_INFO_OUTPUT_FORMAT_CHANGED) {
            AMediaFormat* outFmt = AMediaCodec_getOutputFormat(codec);
            if (outFmt) {
                int32_t outW = 0;
                int32_t outH = 0;
                int32_t colorTransfer = 0;
                if (AMediaFormat_getInt32(outFmt, AMEDIAFORMAT_KEY_WIDTH, &outW) &&
                    AMediaFormat_getInt32(outFmt, AMEDIAFORMAT_KEY_HEIGHT, &outH) &&
                    outW > 0 && outH > 0) {
                    std::lock_guard<std::mutex> lock(g_video.statsMutex);
                    g_video.streamW = outW;
                    g_video.streamH = outH;
                }
                if (AMediaFormat_getInt32(outFmt, "color-transfer", &colorTransfer)) {
                    std::lock_guard<std::mutex> lock(g_video.statsMutex);
                    // MediaFormat COLOR_TRANSFER_ST2084 = 6, COLOR_TRANSFER_HLG = 7
                    g_video.hdrActive = (colorTransfer == 6 || colorTransfer == 7);
                }
                AMediaFormat_delete(outFmt);
            }
        } else if (outIdx == AMEDIACODEC_INFO_TRY_AGAIN_LATER ||
                   outIdx == AMEDIACODEC_INFO_OUTPUT_BUFFERS_CHANGED) {
            continue;
        } else {
            if (g_video.stopping.load(std::memory_order_acquire)) {
                break;
            }
            std::this_thread::sleep_for(std::chrono::milliseconds(2));
        }
    }
}

} // namespace

uint32_t RdQuerySupportedVideoCodecs() {
    static std::once_flag once;
    static uint32_t cachedCaps = RD_CODEC_H264;

    std::call_once(once, []() {
        uint32_t caps = RD_CODEC_H264;
        if (ProbeDecoderSupport("video/hevc", false)) {
            caps |= RD_CODEC_HEVC | RD_CODEC_HEVC_10BIT;
        }
        // Only advertise AV1 when hardware AV1 decoding is present on the device.
        if (ProbeDecoderSupport("video/av01", true)) {
            caps |= RD_CODEC_AV1 | RD_CODEC_AV1_10BIT;
        }
        cachedCaps = caps;
    });

    return cachedCaps;
}

int RdVideoSetup(int videoFormat, int width, int height, int redrawRate, void* hwnd, int viewportW, int viewportH, int hardwareDecode, int fullColorRange, int sharpeningPercent) {
    if (!hwnd || width <= 0 || height <= 0) {
        return -1;
    }

    RdVideoCleanup();

    std::lock_guard<std::mutex> lock(g_video.codecMutex);
    ANativeWindow* targetWindow = static_cast<ANativeWindow*>(hwnd);
    ANativeWindow_acquire(targetWindow);

    g_video.window = targetWindow;
    g_video.videoFormat = videoFormat;
    g_video.streamW = width;
    g_video.streamH = height;
    g_video.viewportW.store(viewportW > 0 ? viewportW : width, std::memory_order_relaxed);
    g_video.viewportH.store(viewportH > 0 ? viewportH : height, std::memory_order_relaxed);
    g_video.redrawRate = redrawRate > 0 ? redrawRate : 60;
    g_video.preferHw = (hardwareDecode != 0);
    g_video.fullColorRange = (fullColorRange != 0);
    g_video.sharpeningPercent.store(std::clamp(sharpeningPercent, 0, 100), std::memory_order_relaxed);
    g_video.stopping.store(false, std::memory_order_release);
    g_video.streamStarted.store(false, std::memory_order_release);
    g_video.hasKeyFrame = false;

    {
        std::lock_guard<std::mutex> statsLock(g_video.statsMutex);
        g_video.hdrActive = (videoFormat & VIDEO_FORMAT_MASK_10BIT) != 0;
        g_video.lastRxFps = 0.0;
        g_video.lastTxFps = 0.0;
        g_video.lastDecodeMs = 0.0;
        g_video.lastBitrateKbps = 0;
        g_video.windowStart = std::chrono::steady_clock::now();
    }
    g_video.rxFramesInWindow.store(0, std::memory_order_relaxed);
    g_video.txFramesInWindow.store(0, std::memory_order_relaxed);
    g_video.bytesInWindow.store(0, std::memory_order_relaxed);
    g_video.droppedFrames.store(0, std::memory_order_relaxed);

    {
        std::lock_guard<std::mutex> ptsLock(g_video.ptsMutex);
        for (auto& entry : g_video.ptsRing) {
            entry.valid = false;
        }
        g_video.ptsWriteIdx = 0;
    }

    const char* mime = FormatToMime(videoFormat);
    bool hwAccel = false;
    AMediaCodec* codec = CreateConfiguredCodec(
        mime,
        width,
        height,
        g_video.redrawRate,
        g_video.window,
        g_video.preferHw,
        g_video.fullColorRange,
        hwAccel);
    if (!codec) {
        DestroyCodecLocked(g_video);
        return -2;
    }

    g_video.codec = codec;
    g_video.hwAccelerated = hwAccel;
    return 0;
}

void RdVideoStart() {
    std::lock_guard<std::mutex> lock(g_video.codecMutex);
    if (!g_video.codec || g_video.codecStarted) {
        return;
    }

    const media_status_t st = AMediaCodec_start(g_video.codec);
    if (st != AMEDIA_OK) {
        __android_log_print(ANDROID_LOG_ERROR, kLogTag, "AMediaCodec_start failed: %d", static_cast<int>(st));
        return;
    }

    g_video.stopping.store(false, std::memory_order_release);
    g_video.codecStarted = true;
    g_video.streamStarted.store(true, std::memory_order_release);
    g_video.outputThread = std::thread(OutputDrainerLoop);
}

void RdVideoStop() {
    g_video.stopping.store(true, std::memory_order_release);
    g_video.streamStarted.store(false, std::memory_order_release);

    JoinOutputThread(g_video);

    std::lock_guard<std::mutex> lock(g_video.codecMutex);
    if (g_video.codec && g_video.codecStarted) {
        AMediaCodec_stop(g_video.codec);
        g_video.codecStarted = false;
    }
    g_video.hasKeyFrame = false;
}

void RdVideoCleanup() {
    g_video.stopping.store(true, std::memory_order_release);
    g_video.streamStarted.store(false, std::memory_order_release);

    JoinOutputThread(g_video);

    std::lock_guard<std::mutex> lock(g_video.codecMutex);
    DestroyCodecLocked(g_video);
    g_video.csdBuffer.clear();
    g_video.frameBuffer.clear();
}

int RdVideoSubmitDecodeUnit(PDECODE_UNIT decodeUnit) {
    if (!decodeUnit ||
        !decodeUnit->bufferList ||
        g_video.stopping.load(std::memory_order_acquire) ||
        !g_video.streamStarted.load(std::memory_order_acquire)) {
        return DR_OK;
    }

    std::lock_guard<std::mutex> lock(g_video.codecMutex);
    if (!g_video.codec ||
        !g_video.codecStarted ||
        g_video.stopping.load(std::memory_order_acquire) ||
        !g_video.streamStarted.load(std::memory_order_acquire)) {
        return DR_OK;
    }

    const bool isIdr = (decodeUnit->frameType == FRAME_TYPE_IDR);
    if (!g_video.hasKeyFrame && !isIdr) {
        return DR_NEED_IDR;
    }

    g_video.rxFramesInWindow.fetch_add(1, std::memory_order_relaxed);
    g_video.bytesInWindow.fetch_add(static_cast<uint64_t>(std::max(0, decodeUnit->fullLength)), std::memory_order_relaxed);

    g_video.csdBuffer.clear();
    g_video.frameBuffer.clear();
    if (decodeUnit->fullLength > 0) {
        g_video.frameBuffer.reserve(static_cast<size_t>(decodeUnit->fullLength));
    }

    const bool splitCsd = isIdr && ((g_video.videoFormat & VIDEO_FORMAT_MASK_AV1) == 0);
    for (PLENTRY entry = decodeUnit->bufferList; entry != nullptr; entry = entry->next) {
        if (!entry->data || entry->length <= 0) {
            continue;
        }
        const auto* bytes = reinterpret_cast<const uint8_t*>(entry->data);
        const size_t len = static_cast<size_t>(entry->length);

        if (splitCsd &&
            (entry->bufferType == BUFFER_TYPE_VPS ||
             entry->bufferType == BUFFER_TYPE_SPS ||
             entry->bufferType == BUFFER_TYPE_PPS)) {
            g_video.csdBuffer.insert(g_video.csdBuffer.end(), bytes, bytes + len);
        } else {
            g_video.frameBuffer.insert(g_video.frameBuffer.end(), bytes, bytes + len);
        }
    }

    if (!g_video.csdBuffer.empty()) {
        if (!QueueInputBufferData(
                g_video.codec,
                g_video.csdBuffer.data(),
                g_video.csdBuffer.size(),
                0,
                AMEDIACODEC_BUFFER_FLAG_CODEC_CONFIG)) {
            g_video.droppedFrames.fetch_add(1, std::memory_order_relaxed);
            g_video.hasKeyFrame = false;
            return DR_NEED_IDR;
        }
    }

    if (g_video.frameBuffer.empty()) {
        return DR_OK;
    }

    const uint64_t ptsUs = decodeUnit->presentationTimeUs;
    RecordSubmitPts(g_video, ptsUs);

    if (!QueueInputBufferData(
            g_video.codec,
            g_video.frameBuffer.data(),
            g_video.frameBuffer.size(),
            ptsUs,
            0)) {
        g_video.droppedFrames.fetch_add(1, std::memory_order_relaxed);
        g_video.hasKeyFrame = false;
        return DR_NEED_IDR;
    }

    if (isIdr) {
        g_video.hasKeyFrame = true;
    }

    UpdateTelemetryWindow(g_video, -1.0);
    return DR_OK;
}

void RdVideoResize(int width, int height) {
    if (width >= 16 && height >= 16) {
        g_video.viewportW.store(width, std::memory_order_relaxed);
        g_video.viewportH.store(height, std::memory_order_relaxed);
    }
}

void RdVideoSetSharpening(int sharpeningPercent) {
    g_video.sharpeningPercent.store(std::clamp(sharpeningPercent, 0, 100), std::memory_order_relaxed);
}

void RdVideoGetSnapshot(RdStreamStats* outStats) {
    if (!outStats) {
        return;
    }

    std::lock_guard<std::mutex> statsLock(g_video.statsMutex);
    outStats->received_fps = g_video.lastRxFps;
    outStats->rendered_fps = g_video.lastTxFps;
    outStats->decode_time_ms = g_video.lastDecodeMs;
    outStats->bitrate_kbps = g_video.lastBitrateKbps;
    outStats->dropped_frames = g_video.droppedFrames.load(std::memory_order_relaxed);
    outStats->video_width = g_video.streamW;
    outStats->video_height = g_video.streamH;
    outStats->active_codec = FormatToPrefCodec(g_video.videoFormat);
    outStats->hw_accelerated = g_video.hwAccelerated ? 1 : 0;
    outStats->active_bit_depth = (g_video.videoFormat & VIDEO_FORMAT_MASK_10BIT) ? 10 : 8;
    outStats->active_chroma_444 = (g_video.videoFormat & VIDEO_FORMAT_MASK_YUV444) ? 1 : 0;
    outStats->active_full_range = g_video.fullColorRange ? 1 : 0;
    outStats->active_hdr = g_video.hdrActive ? 1 : 0;
    outStats->renderer_shader = 0;
}

void RdVideoSetFrameCallback(RdFrameReadyCallback /*callback*/) {
    // Zero-copy ANativeWindow rendering does not emit CPU BGRA callbacks.
}

int RdVideoCopyLatestFrame(uint64_t /*lastSeenFrameIndex*/, uint8_t* /*dstBgra*/, int /*dstCapacityBytes*/, RdVideoFrameInfo* /*outInfo*/) {
    return 0;
}
