#include "linux_video_decoder.h"

extern "C" {
#include <libavcodec/avcodec.h>
#include <libavutil/avutil.h>
#include <libavutil/hwcontext.h>
#include <libavutil/pixdesc.h>
#include <libswscale/swscale.h>
}

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <mutex>
#include <thread>
#include <vector>

namespace {

struct VideoState {
    std::mutex mutex;
    std::mutex frameMutex;

    int videoFormat = 0;
    int streamW = 0;
    int streamH = 0;
    std::atomic<int> viewportW{ 1280 };
    std::atomic<int> viewportH{ 720 };
    int redrawRate = 60;
    bool preferHw = true;
    bool fullColorRange = true;
    bool hwAccelerated = false;
    bool hdrActive = false;
    int activeColorSpace = COLORSPACE_REC_709;
    std::atomic<int> sharpeningPercent{ 0 };
    std::atomic<bool> stopping{ false };
    std::atomic<bool> streamStarted{ false };

    const AVCodec* codec = nullptr;
    AVCodecContext* codecCtx = nullptr;
    AVBufferRef* hwDeviceCtx = nullptr;
    AVPixelFormat hwPixFmt = AV_PIX_FMT_NONE;
    AVPacket* pkt = nullptr;
    AVFrame* decFrame = nullptr;
    AVFrame* swFrame = nullptr;
    SwsContext* swsCtx = nullptr;

    std::vector<uint8_t> stagingNal;
    std::vector<uint8_t> casScratch;
    std::vector<uint8_t> buffers[2];
    int frontIdx = 0;
    int latestWidth = 0;
    int latestHeight = 0;
    int latestStride = 0;
    uint64_t latestFrameIndex = 0;
    RdFrameReadyCallback frameCallback = nullptr;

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

VideoState g_video;

int FormatToPrefCodec(int videoFormat) {
    if (videoFormat & VIDEO_FORMAT_MASK_AV1) return RD_PREF_CODEC_AV1;
    if (videoFormat & VIDEO_FORMAT_MASK_H265) return RD_PREF_CODEC_HEVC;
    return RD_PREF_CODEC_H264;
}

AVCodecID FormatToAvCodecId(int videoFormat) {
    if (videoFormat & VIDEO_FORMAT_MASK_AV1) return AV_CODEC_ID_AV1;
    if (videoFormat & VIDEO_FORMAT_MASK_H265) return AV_CODEC_ID_HEVC;
    return AV_CODEC_ID_H264;
}

const AVCodec* FindPreferredDecoder(AVCodecID codecId) {
    if (codecId == AV_CODEC_ID_AV1) {
        if (const AVCodec* dav1d = avcodec_find_decoder_by_name("libdav1d")) {
            return dav1d;
        }
    }
    return avcodec_find_decoder(codecId);
}

const AVPixelFormat* GetCodecPixFmts(const AVCodec* codec) {
    if (!codec) {
        return nullptr;
    }
#if LIBAVCODEC_VERSION_INT >= AV_VERSION_INT(61, 13, 100)
    const void* configs = nullptr;
    int numConfigs = 0;
    if (avcodec_get_supported_config(nullptr, codec, AV_CODEC_CONFIG_PIX_FORMAT, 0, &configs, &numConfigs) >= 0 && configs) {
        return static_cast<const AVPixelFormat*>(configs);
    }
    return nullptr;
#else
    return codec->pix_fmts;
#endif
}

bool CodecSupportsPixelCapability(const AVCodec* codec, bool check10Bit, bool check444) {
    if (!codec) {
        return false;
    }
    const AVPixelFormat* fmts = GetCodecPixFmts(codec);
    if (!fmts) {
        // Decoders without static pix_fmts (e.g. wrapped decoders) negotiate formats dynamically.
        return true;
    }
    for (int i = 0; fmts[i] != AV_PIX_FMT_NONE; ++i) {
        const AVPixFmtDescriptor* desc = av_pix_fmt_desc_get(fmts[i]);
        if (!desc || (desc->flags & AV_PIX_FMT_FLAG_HWACCEL) || (desc->flags & AV_PIX_FMT_FLAG_RGB)) {
            continue;
        }
        if (desc->nb_components < 3) {
            continue;
        }
        if (check10Bit && desc->comp[0].depth >= 10) {
            return true;
        }
        if (check444 && desc->log2_chroma_w == 0 && desc->log2_chroma_h == 0) {
            return true;
        }
    }
    return false;
}

AVPixelFormat FindHwConfigPixFmt(const AVCodec* codec, AVHWDeviceType hwType) {
    if (!codec) {
        return AV_PIX_FMT_NONE;
    }
    for (int i = 0;; ++i) {
        const AVCodecHWConfig* cfg = avcodec_get_hw_config(codec, i);
        if (!cfg) {
            break;
        }
        if ((cfg->methods & AV_CODEC_HW_CONFIG_METHOD_HW_DEVICE_CTX) && cfg->device_type == hwType) {
            return cfg->pix_fmt;
        }
    }
    return AV_PIX_FMT_NONE;
}

AVPixelFormat SelectHwFormat(AVCodecContext* ctx, const AVPixelFormat* pixFmts) {
    const auto targetHwFmt = static_cast<AVPixelFormat>(reinterpret_cast<intptr_t>(ctx->opaque));
    for (const AVPixelFormat* p = pixFmts; *p != AV_PIX_FMT_NONE; ++p) {
        if (*p == targetHwFmt) {
            return *p;
        }
    }
    for (const AVPixelFormat* p = pixFmts; *p != AV_PIX_FMT_NONE; ++p) {
        const AVPixFmtDescriptor* desc = av_pix_fmt_desc_get(*p);
        if (desc && !(desc->flags & AV_PIX_FMT_FLAG_HWACCEL)) {
            return *p;
        }
    }
    return AV_PIX_FMT_NONE;
}

void CloseDecoderContext(VideoState& s) {
    if (s.codecCtx) {
        avcodec_free_context(&s.codecCtx);
    }
    if (s.hwDeviceCtx) {
        av_buffer_unref(&s.hwDeviceCtx);
    }
    s.hwPixFmt = AV_PIX_FMT_NONE;
    s.hwAccelerated = false;
}

bool OpenDecoderWithMode(VideoState& s, bool allowHw) {
    CloseDecoderContext(s);

    const AVCodecID codecId = FormatToAvCodecId(s.videoFormat);
    const bool need444 = (s.videoFormat & VIDEO_FORMAT_MASK_YUV444) != 0;

    if (allowHw && !need444) {
        const AVCodec* hwCodec = avcodec_find_decoder(codecId);
        if (hwCodec) {
            const AVHWDeviceType hwCandidates[] = { AV_HWDEVICE_TYPE_VAAPI, AV_HWDEVICE_TYPE_CUDA };
            for (AVHWDeviceType hwType : hwCandidates) {
                const AVPixelFormat hwFmt = FindHwConfigPixFmt(hwCodec, hwType);
                if (hwFmt == AV_PIX_FMT_NONE) {
                    continue;
                }
                AVBufferRef* devRef = nullptr;
                if (av_hwdevice_ctx_create(&devRef, hwType, nullptr, nullptr, 0) < 0 || !devRef) {
                    continue;
                }
                AVCodecContext* ctx = avcodec_alloc_context3(hwCodec);
                if (!ctx) {
                    av_buffer_unref(&devRef);
                    continue;
                }
                ctx->width = s.streamW;
                ctx->height = s.streamH;
                ctx->flags |= AV_CODEC_FLAG_LOW_DELAY;
                ctx->flags2 |= AV_CODEC_FLAG2_FAST;
                ctx->opaque = reinterpret_cast<void*>(static_cast<intptr_t>(hwFmt));
                ctx->get_format = SelectHwFormat;
                ctx->hw_device_ctx = av_buffer_ref(devRef);

                if (avcodec_open2(ctx, hwCodec, nullptr) >= 0) {
                    s.codec = hwCodec;
                    s.codecCtx = ctx;
                    s.hwDeviceCtx = devRef;
                    s.hwPixFmt = hwFmt;
                    s.hwAccelerated = true;
                    return true;
                }
                avcodec_free_context(&ctx);
                av_buffer_unref(&devRef);
            }
        }
    }

    const AVCodec* swCodec = FindPreferredDecoder(codecId);
    if (!swCodec) {
        return false;
    }

    AVCodecContext* ctx = avcodec_alloc_context3(swCodec);
    if (!ctx) {
        return false;
    }

    ctx->width = s.streamW;
    ctx->height = s.streamH;
    ctx->flags |= AV_CODEC_FLAG_LOW_DELAY;
    ctx->flags2 |= AV_CODEC_FLAG2_FAST;
    const unsigned int hwThreads = std::thread::hardware_concurrency();
    ctx->thread_count = std::clamp(static_cast<int>(hwThreads > 0 ? hwThreads : 4), 1, 8);
    ctx->thread_type = FF_THREAD_SLICE;

    if (avcodec_open2(ctx, swCodec, nullptr) < 0) {
        avcodec_free_context(&ctx);
        return false;
    }

    s.codec = swCodec;
    s.codecCtx = ctx;
    s.hwAccelerated = false;
    return true;
}

bool FallbackToSoftwareDecoder(VideoState& s) {
    return OpenDecoderWithMode(s, false);
}

void ApplyCpuCasSharpening(const uint8_t* srcBgra, uint8_t* dstBgra, int width, int height, int stride, int percent) {
    const size_t totalBytes = static_cast<size_t>(stride) * static_cast<size_t>(height);
    if (width < 3 || height < 3 || percent <= 0) {
        std::memcpy(dstBgra, srcBgra, totalBytes);
        return;
    }

    std::memcpy(dstBgra, srcBgra, static_cast<size_t>(stride));
    std::memcpy(dstBgra + static_cast<size_t>(height - 1) * stride,
                srcBgra + static_cast<size_t>(height - 1) * stride,
                static_cast<size_t>(stride));

    const float sharpness = std::clamp(percent, 0, 100) / 100.0f;
    const float peak = -0.18f * sharpness;

    for (int y = 1; y < height - 1; ++y) {
        const uint8_t* rowPrev = srcBgra + static_cast<size_t>(y - 1) * stride;
        const uint8_t* rowCurr = srcBgra + static_cast<size_t>(y) * stride;
        const uint8_t* rowNext = srcBgra + static_cast<size_t>(y + 1) * stride;
        uint8_t* outRow = dstBgra + static_cast<size_t>(y) * stride;

        std::memcpy(outRow, rowCurr, 4);
        std::memcpy(outRow + static_cast<size_t>(width - 1) * 4,
                    rowCurr + static_cast<size_t>(width - 1) * 4,
                    4);

        for (int x = 1; x < width - 1; ++x) {
            const int idx = x * 4;
            for (int ch = 0; ch < 3; ++ch) {
                const float c = rowCurr[idx + ch] * (1.0f / 255.0f);
                const float n = rowPrev[idx + ch] * (1.0f / 255.0f);
                const float s = rowNext[idx + ch] * (1.0f / 255.0f);
                const float w = rowCurr[idx - 4 + ch] * (1.0f / 255.0f);
                const float e = rowCurr[idx + 4 + ch] * (1.0f / 255.0f);

                const float mn = std::min({ c, n, s, w, e });
                const float mx = std::max({ c, n, s, w, e });
                const float ratio = std::clamp(std::min(mn, 1.0f - mx) / std::max(mx, 1e-4f), 0.0f, 1.0f);
                const float weight = std::sqrt(ratio) * peak;
                const float sharpened = std::clamp((c + weight * (n + s + w + e)) / (1.0f + 4.0f * weight), 0.0f, 1.0f);
                outRow[idx + ch] = static_cast<uint8_t>(sharpened * 255.0f + 0.5f);
            }
            outRow[idx + 3] = rowCurr[idx + 3];
        }
    }
}

bool PublishDecodedFrame(VideoState& s, const AVFrame* frame) {
    if (!frame || frame->width <= 0 || frame->height <= 0 || frame->format == AV_PIX_FMT_NONE) {
        return false;
    }

    const int w = frame->width;
    const int h = frame->height;
    const int stride = w * 4;
    const size_t requiredBytes = static_cast<size_t>(stride) * static_cast<size_t>(h);
    const AVPixelFormat srcFmt = static_cast<AVPixelFormat>(frame->format);

    s.streamW = w;
    s.streamH = h;

    s.swsCtx = sws_getCachedContext(
        s.swsCtx,
        w, h, srcFmt,
        w, h, AV_PIX_FMT_BGRA,
        SWS_BILINEAR,
        nullptr, nullptr, nullptr);
    if (!s.swsCtx) {
        return false;
    }

    int cs = SWS_CS_ITU709;
    if (s.activeColorSpace == COLORSPACE_REC_601) {
        cs = SWS_CS_ITU601;
    }
#ifdef SWS_CS_BT2020
    else if (s.activeColorSpace == COLORSPACE_REC_2020) {
        cs = SWS_CS_BT2020;
    }
#endif

    const int* coeffTable = sws_getCoefficients(cs);
    int srcRange = s.fullColorRange ? 1 : 0;
    if (frame->color_range == AVCOL_RANGE_JPEG) {
        srcRange = 1;
    }
    sws_setColorspaceDetails(s.swsCtx, coeffTable, srcRange, coeffTable, 1, 0, 1 << 16, 1 << 16);

    int backIdx = 0;
    {
        std::lock_guard<std::mutex> frameLock(s.frameMutex);
        backIdx = 1 - s.frontIdx;
    }

    s.buffers[backIdx].resize(requiredBytes);
    const int sharpPct = s.sharpeningPercent.load(std::memory_order_relaxed);
    uint8_t* scaleTarget = s.buffers[backIdx].data();
    if (sharpPct > 0) {
        s.casScratch.resize(requiredBytes);
        scaleTarget = s.casScratch.data();
    }

    uint8_t* dstData[4] = { scaleTarget, nullptr, nullptr, nullptr };
    int dstLinesize[4] = { stride, 0, 0, 0 };
    const int scaledRows = sws_scale(s.swsCtx, frame->data, frame->linesize, 0, h, dstData, dstLinesize);
    if (scaledRows <= 0) {
        return false;
    }

    if (sharpPct > 0) {
        ApplyCpuCasSharpening(s.casScratch.data(), s.buffers[backIdx].data(), w, h, stride, sharpPct);
    }

    RdVideoFrameInfo readyInfo{};
    RdFrameReadyCallback cb = nullptr;
    {
        std::lock_guard<std::mutex> frameLock(s.frameMutex);
        s.frontIdx = backIdx;
        s.latestWidth = w;
        s.latestHeight = h;
        s.latestStride = stride;
        ++s.latestFrameIndex;
        readyInfo.width = w;
        readyInfo.height = h;
        readyInfo.stride = stride;
        readyInfo.frame_index = s.latestFrameIndex;
        cb = s.frameCallback;
    }

    if (cb) {
        cb(&readyInfo);
    }
    return true;
}

void UpdateTelemetryWindow(VideoState& s, double decodeMs) {
    s.lastDecodeMs = (s.lastDecodeMs == 0.0) ? decodeMs : (s.lastDecodeMs * 0.8 + decodeMs * 0.2);

    auto now = std::chrono::steady_clock::now();
    auto elapsedMs = std::chrono::duration_cast<std::chrono::milliseconds>(now - s.windowStart).count();
    if (elapsedMs >= 500) {
        const double secs = elapsedMs / 1000.0;
        const uint64_t rx = s.rxFramesInWindow.exchange(0, std::memory_order_relaxed);
        const uint64_t tx = s.txFramesInWindow.exchange(0, std::memory_order_relaxed);
        const uint64_t bytes = s.bytesInWindow.exchange(0, std::memory_order_relaxed);
        s.lastRxFps = rx / secs;
        s.lastTxFps = tx / secs;
        s.lastBitrateKbps = static_cast<uint32_t>((bytes * 8.0) / (secs * 1000.0));
        s.windowStart = now;
    }
}

// Caller must hold g_video.mutex.
void RdVideoCleanupLocked() {
    g_video.stopping.store(true, std::memory_order_release);
    g_video.streamStarted.store(false, std::memory_order_release);

    CloseDecoderContext(g_video);
    if (g_video.swsCtx) {
        sws_freeContext(g_video.swsCtx);
        g_video.swsCtx = nullptr;
    }
    if (g_video.pkt) {
        av_packet_free(&g_video.pkt);
    }
    if (g_video.decFrame) {
        av_frame_free(&g_video.decFrame);
    }
    if (g_video.swFrame) {
        av_frame_free(&g_video.swFrame);
    }

    g_video.stagingNal.clear();
    g_video.casScratch.clear();

    {
        std::lock_guard<std::mutex> frameLock(g_video.frameMutex);
        g_video.buffers[0].clear();
        g_video.buffers[1].clear();
        g_video.frontIdx = 0;
        g_video.latestWidth = 0;
        g_video.latestHeight = 0;
        g_video.latestStride = 0;
        g_video.latestFrameIndex = 0;
    }
}

} // namespace

uint32_t RdQuerySupportedVideoCodecs() {
    uint32_t mask = 0;

    if (const AVCodec* h264 = FindPreferredDecoder(AV_CODEC_ID_H264)) {
        mask |= RD_CODEC_H264;
        if (CodecSupportsPixelCapability(h264, false, true)) {
            mask |= RD_CODEC_H264_444;
        }
    }

    if (const AVCodec* hevc = FindPreferredDecoder(AV_CODEC_ID_HEVC)) {
        mask |= RD_CODEC_HEVC;
        if (CodecSupportsPixelCapability(hevc, true, false)) {
            mask |= RD_CODEC_HEVC_10BIT;
        }
        if (CodecSupportsPixelCapability(hevc, false, true)) {
            mask |= RD_CODEC_HEVC_444;
        }
    }

    if (const AVCodec* av1 = FindPreferredDecoder(AV_CODEC_ID_AV1)) {
        mask |= RD_CODEC_AV1;
        if (CodecSupportsPixelCapability(av1, true, false)) {
            mask |= RD_CODEC_AV1_10BIT;
        }
        if (CodecSupportsPixelCapability(av1, false, true)) {
            mask |= RD_CODEC_AV1_444;
        }
    }

    return mask;
}

int RdVideoSetup(int videoFormat, int width, int height, int redrawRate, void* /*hwnd*/, int viewportW, int viewportH, int hardwareDecode, int fullColorRange, int sharpeningPercent) {
    std::lock_guard<std::mutex> lock(g_video.mutex);
    g_video.stopping.store(false, std::memory_order_release);
    g_video.videoFormat = videoFormat;
    g_video.streamW = width > 0 ? width : 1920;
    g_video.streamH = height > 0 ? height : 1080;
    g_video.viewportW.store(viewportW > 0 ? viewportW : 1280, std::memory_order_relaxed);
    g_video.viewportH.store(viewportH > 0 ? viewportH : 720, std::memory_order_relaxed);
    g_video.redrawRate = redrawRate > 0 ? redrawRate : 60;
    g_video.preferHw = (hardwareDecode != 0);
    g_video.fullColorRange = (fullColorRange != 0);
    g_video.sharpeningPercent.store(std::clamp(sharpeningPercent, 0, 100), std::memory_order_relaxed);
    g_video.activeColorSpace = COLORSPACE_REC_709;
    g_video.hdrActive = false;

    g_video.rxFramesInWindow.store(0);
    g_video.txFramesInWindow.store(0);
    g_video.bytesInWindow.store(0);
    g_video.droppedFrames.store(0);
    g_video.lastRxFps = 0.0;
    g_video.lastTxFps = 0.0;
    g_video.lastDecodeMs = 0.0;
    g_video.lastBitrateKbps = 0;
    g_video.windowStart = std::chrono::steady_clock::now();

    {
        std::lock_guard<std::mutex> frameLock(g_video.frameMutex);
        g_video.frontIdx = 0;
        g_video.latestWidth = 0;
        g_video.latestHeight = 0;
        g_video.latestStride = 0;
        g_video.latestFrameIndex = 0;
    }

    if (!g_video.pkt) {
        g_video.pkt = av_packet_alloc();
    }
    if (!g_video.decFrame) {
        g_video.decFrame = av_frame_alloc();
    }
    if (!g_video.swFrame) {
        g_video.swFrame = av_frame_alloc();
    }
    if (!g_video.pkt || !g_video.decFrame || !g_video.swFrame) {
        RdVideoCleanupLocked();
        return -1;
    }

    if (!OpenDecoderWithMode(g_video, g_video.preferHw)) {
        RdVideoCleanupLocked();
        return -2;
    }

    return 0;
}

void RdVideoStart() {
    std::lock_guard<std::mutex> lock(g_video.mutex);
    g_video.streamStarted.store(true, std::memory_order_release);
}

void RdVideoStop() {
    g_video.stopping.store(true, std::memory_order_release);
    std::lock_guard<std::mutex> lock(g_video.mutex);
    g_video.streamStarted.store(false, std::memory_order_release);
    if (g_video.codecCtx) {
        avcodec_flush_buffers(g_video.codecCtx);
    }
}

void RdVideoCleanup() {
    g_video.stopping.store(true, std::memory_order_release);
    std::lock_guard<std::mutex> lock(g_video.mutex);
    RdVideoCleanupLocked();
}

int RdVideoSubmitDecodeUnit(PDECODE_UNIT decodeUnit) {
    if (!decodeUnit || g_video.stopping.load()) {
        return DR_OK;
    }

    auto t0 = std::chrono::steady_clock::now();
    std::lock_guard<std::mutex> lock(g_video.mutex);
    if (!g_video.codecCtx || !g_video.pkt || !g_video.decFrame || !g_video.swFrame || g_video.stopping.load()) {
        return DR_OK;
    }

    g_video.hdrActive = decodeUnit->hdrActive;
    g_video.activeColorSpace = static_cast<int>(decodeUnit->colorspace);
    g_video.rxFramesInWindow.fetch_add(1, std::memory_order_relaxed);
    g_video.bytesInWindow.fetch_add(static_cast<uint64_t>(decodeUnit->fullLength), std::memory_order_relaxed);

    if (decodeUnit->fullLength <= 0) {
        return DR_OK;
    }

    g_video.stagingNal.resize(static_cast<size_t>(decodeUnit->fullLength));
    size_t offset = 0;
    for (PLENTRY entry = decodeUnit->bufferList; entry != nullptr; entry = entry->next) {
        if (entry->data && entry->length > 0) {
            std::memcpy(g_video.stagingNal.data() + offset, entry->data, static_cast<size_t>(entry->length));
            offset += static_cast<size_t>(entry->length);
        }
    }

    av_packet_unref(g_video.pkt);
    if (av_new_packet(g_video.pkt, static_cast<int>(offset)) < 0) {
        return DR_NEED_IDR;
    }
    std::memcpy(g_video.pkt->data, g_video.stagingNal.data(), offset);
    g_video.pkt->pts = static_cast<int64_t>(decodeUnit->presentationTimeUs);
    if (decodeUnit->frameType == FRAME_TYPE_IDR) {
        g_video.pkt->flags |= AV_PKT_FLAG_KEY;
    }

    auto drainFrames = [&]() -> int {
        while (!g_video.stopping.load()) {
            const int rcvRet = avcodec_receive_frame(g_video.codecCtx, g_video.decFrame);
            if (rcvRet == AVERROR(EAGAIN) || rcvRet == AVERROR_EOF) {
                return 0;
            }
            if (rcvRet < 0) {
                return rcvRet;
            }

            AVFrame* srcFrame = g_video.decFrame;
            if (g_video.decFrame->hw_frames_ctx != nullptr) {
                av_frame_unref(g_video.swFrame);
                const int xferRet = av_hwframe_transfer_data(g_video.swFrame, g_video.decFrame, 0);
                if (xferRet < 0) {
                    av_frame_unref(g_video.decFrame);
                    return xferRet;
                }
                g_video.swFrame->color_range = g_video.decFrame->color_range;
                srcFrame = g_video.swFrame;
            }

            if (PublishDecodedFrame(g_video, srcFrame)) {
                g_video.txFramesInWindow.fetch_add(1, std::memory_order_relaxed);
            }
            av_frame_unref(g_video.decFrame);
        }
        return 0;
    };

    int sendRet = avcodec_send_packet(g_video.codecCtx, g_video.pkt);
    if (sendRet == AVERROR(EAGAIN)) {
        if (drainFrames() < 0) {
            av_packet_unref(g_video.pkt);
            if (g_video.hwAccelerated && FallbackToSoftwareDecoder(g_video)) {
                return DR_NEED_IDR;
            }
            g_video.droppedFrames.fetch_add(1, std::memory_order_relaxed);
            return DR_NEED_IDR;
        }
        sendRet = avcodec_send_packet(g_video.codecCtx, g_video.pkt);
    }
    av_packet_unref(g_video.pkt);

    if (sendRet < 0 && sendRet != AVERROR(EAGAIN)) {
        if (g_video.hwAccelerated && FallbackToSoftwareDecoder(g_video)) {
            return DR_NEED_IDR;
        }
        g_video.droppedFrames.fetch_add(1, std::memory_order_relaxed);
        return DR_NEED_IDR;
    }

    if (drainFrames() < 0) {
        if (g_video.hwAccelerated && FallbackToSoftwareDecoder(g_video)) {
            return DR_NEED_IDR;
        }
        g_video.droppedFrames.fetch_add(1, std::memory_order_relaxed);
        return DR_NEED_IDR;
    }

    auto t1 = std::chrono::steady_clock::now();
    const double decodeMs = std::chrono::duration_cast<std::chrono::microseconds>(t1 - t0).count() / 1000.0;
    UpdateTelemetryWindow(g_video, decodeMs);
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

    std::lock_guard<std::mutex> lock(g_video.mutex);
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

void RdVideoSetFrameCallback(RdFrameReadyCallback callback) {
    std::lock_guard<std::mutex> frameLock(g_video.frameMutex);
    g_video.frameCallback = callback;
}

int RdVideoCopyLatestFrame(uint64_t lastSeenFrameIndex, uint8_t* dstBgra, int dstCapacityBytes, RdVideoFrameInfo* outInfo) {
    std::lock_guard<std::mutex> frameLock(g_video.frameMutex);
    if (g_video.latestFrameIndex == 0 ||
        g_video.latestFrameIndex <= lastSeenFrameIndex ||
        g_video.latestWidth <= 0 ||
        g_video.latestHeight <= 0) {
        if (outInfo) {
            outInfo->width = g_video.latestWidth;
            outInfo->height = g_video.latestHeight;
            outInfo->stride = g_video.latestStride;
            outInfo->frame_index = g_video.latestFrameIndex;
        }
        return 0;
    }

    const int requiredBytes = g_video.latestStride * g_video.latestHeight;
    if (outInfo) {
        outInfo->width = g_video.latestWidth;
        outInfo->height = g_video.latestHeight;
        outInfo->stride = g_video.latestStride;
        outInfo->frame_index = g_video.latestFrameIndex;
    }

    if (!dstBgra || dstCapacityBytes < requiredBytes) {
        return -1;
    }

    std::memcpy(dstBgra, g_video.buffers[g_video.frontIdx].data(), static_cast<size_t>(requiredBytes));
    return 1;
}
