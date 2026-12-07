#include "apple_video_decoder.h"

#include <TargetConditionals.h>
#import <CoreFoundation/CoreFoundation.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#import <Foundation/Foundation.h>
#import <VideoToolbox/VideoToolbox.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <mutex>
#include <vector>

namespace {

constexpr CMVideoCodecType kRdCodecTypeAV1 = 'av01';

struct NalUnit {
    const uint8_t* data;
    size_t size;
};

struct Av1ConfigInfo {
    uint8_t seqProfile = 0;
    uint8_t seqLevelIdx0 = 8;
    uint8_t seqTier0 = 0;
    uint8_t highBitdepth = 0;
    uint8_t twelveBit = 0;
    uint8_t monoChrome = 0;
    uint8_t subsamplingX = 1;
    uint8_t subsamplingY = 1;
    uint8_t chromaSamplePosition = 0;
    std::vector<uint8_t> seqHeaderObu;
    bool valid = false;
};

struct BitReader {
    const uint8_t* data;
    size_t sizeBytes;
    size_t bitPos;

    BitReader(const uint8_t* d, size_t n) : data(d), sizeBytes(n), bitPos(0) {}

    bool readBits(int count, uint32_t& out) {
        if (count < 0 || count > 32) return false;
        if (bitPos + static_cast<size_t>(count) > sizeBytes * 8) return false;
        uint32_t val = 0;
        for (int i = 0; i < count; ++i) {
            size_t byteIdx = bitPos >> 3;
            int shift = 7 - static_cast<int>(bitPos & 7);
            val = (val << 1) | ((data[byteIdx] >> shift) & 1u);
            ++bitPos;
        }
        out = val;
        return true;
    }

    bool skipBits(size_t count) {
        if (bitPos + count > sizeBytes * 8) return false;
        bitPos += count;
        return true;
    }

    bool readUvlc(uint32_t& out) {
        int leadingZeros = 0;
        while (true) {
            uint32_t bit = 0;
            if (!readBits(1, bit)) return false;
            if (bit != 0) break;
            ++leadingZeros;
            if (leadingZeros >= 32) {
                out = 0xFFFFFFFFu;
                return true;
            }
        }
        if (leadingZeros == 0) {
            out = 0;
            return true;
        }
        uint32_t value = 0;
        if (!readBits(leadingZeros, value)) return false;
        out = value + ((1u << leadingZeros) - 1u);
        return true;
    }
};

struct AppleVideoState {
    std::mutex mutex;
    std::mutex frameMutex;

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
    int activeColorSpace = COLORSPACE_REC_709;
    std::atomic<int> sharpeningPercent{ 0 };
    std::atomic<bool> stopping{ false };
    std::atomic<bool> streamStarted{ false };

    CMVideoFormatDescriptionRef formatDesc = nullptr;
    VTDecompressionSessionRef session = nullptr;

    std::vector<std::vector<uint8_t>> vpsSet;
    std::vector<std::vector<uint8_t>> spsSet;
    std::vector<std::vector<uint8_t>> ppsSet;
    std::vector<uint8_t> activeAv1C;

    std::vector<uint8_t> stagingBitstream;
    std::vector<uint8_t> payloadBuffer;
    std::vector<uint8_t> casScratch;
    std::vector<uint8_t> buffers[2];
    CVPixelBufferRef latestPixelBuffer = nullptr;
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

AppleVideoState g_video;

int FormatToPrefCodec(int videoFormat) {
    if (videoFormat & VIDEO_FORMAT_MASK_AV1) return RD_PREF_CODEC_AV1;
    if (videoFormat & VIDEO_FORMAT_MASK_H265) return RD_PREF_CODEC_HEVC;
    return RD_PREF_CODEC_H264;
}

bool IsAv1HardwareSupported() {
    if (@available(macOS 14.0, iOS 17.0, *)) {
        return VTIsHardwareDecodeSupported(kRdCodecTypeAV1) != 0;
    }
    return false;
}

void DestroySessionLocked(AppleVideoState& s) {
    if (s.session) {
        VTDecompressionSessionInvalidate(s.session);
        CFRelease(s.session);
        s.session = nullptr;
    }
    if (s.formatDesc) {
        CFRelease(s.formatDesc);
        s.formatDesc = nullptr;
    }
    s.hwAccelerated = false;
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

bool PublishPixelBuffer(AppleVideoState& s, CVImageBufferRef imageBuffer) {
    if (!imageBuffer) {
        return false;
    }

    const int w = static_cast<int>(CVPixelBufferGetWidth(imageBuffer));
    const int h = static_cast<int>(CVPixelBufferGetHeight(imageBuffer));
    if (w <= 0 || h <= 0) {
        return false;
    }

#if TARGET_OS_IPHONE
    const int dstStride = static_cast<int>(CVPixelBufferGetBytesPerRow(imageBuffer));
    s.streamW = w;
    s.streamH = h;

    CFRetain(imageBuffer);
    CVPixelBufferRef oldPixelBuffer = nullptr;
    RdVideoFrameInfo readyInfo{};
    RdFrameReadyCallback cb = nullptr;
    {
        std::lock_guard<std::mutex> frameLock(s.frameMutex);
        oldPixelBuffer = s.latestPixelBuffer;
        s.latestPixelBuffer = imageBuffer;
        s.latestWidth = w;
        s.latestHeight = h;
        s.latestStride = dstStride;
        ++s.latestFrameIndex;
        readyInfo.width = w;
        readyInfo.height = h;
        readyInfo.stride = dstStride;
        readyInfo.frame_index = s.latestFrameIndex;
        cb = s.frameCallback;
    }
    if (oldPixelBuffer) {
        CFRelease(oldPixelBuffer);
    }

    if (cb) {
        cb(&readyInfo);
    }
    return true;
#else
    if (CVPixelBufferLockBaseAddress(imageBuffer, kCVPixelBufferLock_ReadOnly) != kCVReturnSuccess) {
        return false;
    }

    const uint8_t* srcBase = static_cast<const uint8_t*>(CVPixelBufferGetBaseAddress(imageBuffer));
    const size_t srcBytesPerRow = CVPixelBufferGetBytesPerRow(imageBuffer);
    if (!srcBase || srcBytesPerRow < static_cast<size_t>(w) * 4) {
        CVPixelBufferUnlockBaseAddress(imageBuffer, kCVPixelBufferLock_ReadOnly);
        return false;
    }

    const int dstStride = w * 4;
    const size_t requiredBytes = static_cast<size_t>(dstStride) * static_cast<size_t>(h);

    s.streamW = w;
    s.streamH = h;

    int backIdx = 0;
    {
        std::lock_guard<std::mutex> frameLock(s.frameMutex);
        backIdx = 1 - s.frontIdx;
    }

    s.buffers[backIdx].resize(requiredBytes);
    const int sharpPct = s.sharpeningPercent.load(std::memory_order_relaxed);
    uint8_t* copyTarget = s.buffers[backIdx].data();
    if (sharpPct > 0) {
        s.casScratch.resize(requiredBytes);
        copyTarget = s.casScratch.data();
    }

    if (srcBytesPerRow == static_cast<size_t>(dstStride)) {
        std::memcpy(copyTarget, srcBase, requiredBytes);
    } else {
        for (int row = 0; row < h; ++row) {
            std::memcpy(
                copyTarget + static_cast<size_t>(row) * static_cast<size_t>(dstStride),
                srcBase + static_cast<size_t>(row) * srcBytesPerRow,
                static_cast<size_t>(dstStride));
        }
    }

    CVPixelBufferUnlockBaseAddress(imageBuffer, kCVPixelBufferLock_ReadOnly);

    if (sharpPct > 0) {
        ApplyCpuCasSharpening(s.casScratch.data(), s.buffers[backIdx].data(), w, h, dstStride, sharpPct);
    }

    CFRetain(imageBuffer);
    CVPixelBufferRef oldPixelBuffer = nullptr;
    RdVideoFrameInfo readyInfo{};
    RdFrameReadyCallback cb = nullptr;
    {
        std::lock_guard<std::mutex> frameLock(s.frameMutex);
        oldPixelBuffer = s.latestPixelBuffer;
        s.latestPixelBuffer = imageBuffer;
        s.frontIdx = backIdx;
        s.latestWidth = w;
        s.latestHeight = h;
        s.latestStride = dstStride;
        ++s.latestFrameIndex;
        readyInfo.width = w;
        readyInfo.height = h;
        readyInfo.stride = dstStride;
        readyInfo.frame_index = s.latestFrameIndex;
        cb = s.frameCallback;
    }
    if (oldPixelBuffer) {
        CFRelease(oldPixelBuffer);
    }

    if (cb) {
        cb(&readyInfo);
    }
    return true;
#endif
}

void DecompressionOutputCallback(
    void* decompressionOutputRefCon,
    void* /*sourceFrameRefCon*/,
    OSStatus status,
    VTDecodeInfoFlags infoFlags,
    CVImageBufferRef imageBuffer,
    CMTime /*presentationTimeStamp*/,
    CMTime /*presentationDuration*/)
{
    auto* state = static_cast<AppleVideoState*>(decompressionOutputRefCon);
    if (!state || state->stopping.load(std::memory_order_relaxed)) {
        return;
    }
    if (status != noErr || !imageBuffer || (infoFlags & kVTDecodeInfo_FrameDropped)) {
        state->droppedFrames.fetch_add(1, std::memory_order_relaxed);
        return;
    }
    if (PublishPixelBuffer(*state, imageBuffer)) {
        state->txFramesInWindow.fetch_add(1, std::memory_order_relaxed);
    }
}

bool CreateDecompressionSessionLocked(AppleVideoState& s, CMVideoFormatDescriptionRef newFormatDesc, bool allowHw) {
    if (!newFormatDesc) {
        return false;
    }

#if !TARGET_OS_IPHONE
    CFMutableDictionaryRef decoderSpec = CFDictionaryCreateMutable(
        kCFAllocatorDefault,
        2,
        &kCFTypeDictionaryKeyCallBacks,
        &kCFTypeDictionaryValueCallBacks);
    if (!decoderSpec) {
        return false;
    }
    CFDictionarySetValue(
        decoderSpec,
        kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder,
        allowHw ? kCFBooleanTrue : kCFBooleanFalse);
#else
    (void)allowHw;
    CFDictionaryRef decoderSpec = nullptr;
#endif

    CFMutableDictionaryRef destAttrs = CFDictionaryCreateMutable(
        kCFAllocatorDefault,
        5,
        &kCFTypeDictionaryKeyCallBacks,
        &kCFTypeDictionaryValueCallBacks);
    if (!destAttrs) {
#if !TARGET_OS_IPHONE
        CFRelease(decoderSpec);
#endif
        return false;
    }

#if TARGET_OS_IPHONE
    const int32_t pixelFormat = s.fullColorRange
        ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange;
#else
    const int32_t pixelFormat = kCVPixelFormatType_32BGRA;
#endif
    CFNumberRef pixelFmtNum = CFNumberCreate(kCFAllocatorDefault, kCFNumberSInt32Type, &pixelFormat);
    CFNumberRef widthNum = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &s.streamW);
    CFNumberRef heightNum = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &s.streamH);
    CFDictionaryRef emptyIoSurface = CFDictionaryCreate(
        kCFAllocatorDefault,
        nullptr,
        nullptr,
        0,
        &kCFTypeDictionaryKeyCallBacks,
        &kCFTypeDictionaryValueCallBacks);

    if (pixelFmtNum) {
        CFDictionarySetValue(destAttrs, kCVPixelBufferPixelFormatTypeKey, pixelFmtNum);
        CFRelease(pixelFmtNum);
    }
    if (widthNum && s.streamW > 0) {
        CFDictionarySetValue(destAttrs, kCVPixelBufferWidthKey, widthNum);
    }
    if (widthNum) CFRelease(widthNum);
    if (heightNum && s.streamH > 0) {
        CFDictionarySetValue(destAttrs, kCVPixelBufferHeightKey, heightNum);
    }
    if (heightNum) CFRelease(heightNum);
    CFDictionarySetValue(destAttrs, kCVPixelBufferMetalCompatibilityKey, kCFBooleanTrue);
    if (emptyIoSurface) {
        CFDictionarySetValue(destAttrs, kCVPixelBufferIOSurfacePropertiesKey, emptyIoSurface);
        CFRelease(emptyIoSurface);
    }

    VTDecompressionOutputCallbackRecord cbRecord{};
    cbRecord.decompressionOutputCallback = DecompressionOutputCallback;
    cbRecord.decompressionOutputRefCon = &s;

    VTDecompressionSessionRef newSession = nullptr;
    OSStatus status = VTDecompressionSessionCreate(
        kCFAllocatorDefault,
        newFormatDesc,
        decoderSpec,
        destAttrs,
        &cbRecord,
        &newSession);

    CFRelease(destAttrs);
#if !TARGET_OS_IPHONE
    CFRelease(decoderSpec);
#endif

    if (status != noErr || !newSession) {
        return false;
    }

    (void)VTSessionSetProperty(newSession, kVTDecompressionPropertyKey_RealTime, kCFBooleanTrue);

#if !TARGET_OS_IPHONE
    bool usingHw = false;
    CFBooleanRef hwProp = nullptr;
    if (VTSessionCopyProperty(
            newSession,
            kVTDecompressionPropertyKey_UsingHardwareAcceleratedVideoDecoder,
            kCFAllocatorDefault,
            &hwProp) == noErr &&
        hwProp != nullptr) {
        usingHw = (CFGetTypeID(hwProp) == CFBooleanGetTypeID()) && CFBooleanGetValue(hwProp);
        CFRelease(hwProp);
    }
#else
    bool usingHw = true;
#endif

    DestroySessionLocked(s);
    CFRetain(newFormatDesc);
    s.formatDesc = newFormatDesc;
    s.session = newSession;
    s.hwAccelerated = usingHw;
    return true;
}

void ParseAnnexBNalUnits(const uint8_t* data, size_t size, std::vector<NalUnit>& outUnits) {
    outUnits.clear();
    if (!data || size < 3) {
        return;
    }

    auto findStartCode = [&](size_t from, size_t& scPos, size_t& scLen) -> bool {
        for (size_t i = from; i + 2 < size; ++i) {
            if (data[i] == 0x00 && data[i + 1] == 0x00) {
                if (data[i + 2] == 0x01) {
                    scPos = i;
                    scLen = 3;
                    return true;
                }
                if (i + 3 < size && data[i + 2] == 0x00 && data[i + 3] == 0x01) {
                    scPos = i;
                    scLen = 4;
                    return true;
                }
            }
        }
        return false;
    };

    size_t pos = 0;
    size_t scPos = 0;
    size_t scLen = 0;
    if (!findStartCode(0, scPos, scLen)) {
        // Already a single raw NAL without Annex-B start code
        outUnits.push_back({ data, size });
        return;
    }

    pos = scPos + scLen;
    while (pos < size) {
        size_t nextScPos = 0;
        size_t nextScLen = 0;
        if (findStartCode(pos, nextScPos, nextScLen)) {
            if (nextScPos > pos) {
                outUnits.push_back({ data + pos, nextScPos - pos });
            }
            pos = nextScPos + nextScLen;
        } else {
            outUnits.push_back({ data + pos, size - pos });
            break;
        }
    }
}

void AppendLengthPrefixedNal(std::vector<uint8_t>& dst, const uint8_t* nal, size_t len) {
    if (!nal || len == 0 || len > 0x7FFFFFFFu) {
        return;
    }
    const size_t oldSize = dst.size();
    dst.resize(oldSize + 4 + len);
    const uint32_t n = static_cast<uint32_t>(len);
    dst[oldSize + 0] = static_cast<uint8_t>((n >> 24) & 0xFF);
    dst[oldSize + 1] = static_cast<uint8_t>((n >> 16) & 0xFF);
    dst[oldSize + 2] = static_cast<uint8_t>((n >> 8) & 0xFF);
    dst[oldSize + 3] = static_cast<uint8_t>(n & 0xFF);
    std::memcpy(dst.data() + oldSize + 4, nal, len);
}

bool RebuildH264SessionIfNeededLocked(
    AppleVideoState& s,
    const std::vector<std::vector<uint8_t>>& newSps,
    const std::vector<std::vector<uint8_t>>& newPps)
{
    bool changed = false;
    if (!newSps.empty() && newSps != s.spsSet) {
        s.spsSet = newSps;
        changed = true;
    }
    if (!newPps.empty() && newPps != s.ppsSet) {
        s.ppsSet = newPps;
        changed = true;
    }

    if (s.spsSet.empty() || s.ppsSet.empty()) {
        return false;
    }
    if (s.session != nullptr && !changed) {
        return true;
    }

    std::vector<const uint8_t*> ptrs;
    std::vector<size_t> sizes;
    ptrs.reserve(s.spsSet.size() + s.ppsSet.size());
    sizes.reserve(s.spsSet.size() + s.ppsSet.size());

    for (const auto& sps : s.spsSet) {
        ptrs.push_back(sps.data());
        sizes.push_back(sps.size());
    }
    for (const auto& pps : s.ppsSet) {
        ptrs.push_back(pps.data());
        sizes.push_back(pps.size());
    }

    CMVideoFormatDescriptionRef desc = nullptr;
    OSStatus st = CMVideoFormatDescriptionCreateFromH264ParameterSets(
        kCFAllocatorDefault,
        ptrs.size(),
        ptrs.data(),
        sizes.data(),
        4,
        &desc);
    if (st != noErr || !desc) {
        return false;
    }

    bool ok = CreateDecompressionSessionLocked(s, desc, s.preferHw);
    if (!ok && s.preferHw) {
        ok = CreateDecompressionSessionLocked(s, desc, false);
    }
    CFRelease(desc);
    return ok;
}

bool RebuildHevcSessionIfNeededLocked(
    AppleVideoState& s,
    const std::vector<std::vector<uint8_t>>& newVps,
    const std::vector<std::vector<uint8_t>>& newSps,
    const std::vector<std::vector<uint8_t>>& newPps)
{
    bool changed = false;
    if (!newVps.empty() && newVps != s.vpsSet) {
        s.vpsSet = newVps;
        changed = true;
    }
    if (!newSps.empty() && newSps != s.spsSet) {
        s.spsSet = newSps;
        changed = true;
    }
    if (!newPps.empty() && newPps != s.ppsSet) {
        s.ppsSet = newPps;
        changed = true;
    }

    if (s.vpsSet.empty() || s.spsSet.empty() || s.ppsSet.empty()) {
        return false;
    }
    if (s.session != nullptr && !changed) {
        return true;
    }

    std::vector<const uint8_t*> ptrs;
    std::vector<size_t> sizes;
    ptrs.reserve(s.vpsSet.size() + s.spsSet.size() + s.ppsSet.size());
    sizes.reserve(s.vpsSet.size() + s.spsSet.size() + s.ppsSet.size());

    for (const auto& vps : s.vpsSet) {
        ptrs.push_back(vps.data());
        sizes.push_back(vps.size());
    }
    for (const auto& sps : s.spsSet) {
        ptrs.push_back(sps.data());
        sizes.push_back(sps.size());
    }
    for (const auto& pps : s.ppsSet) {
        ptrs.push_back(pps.data());
        sizes.push_back(pps.size());
    }

    CMVideoFormatDescriptionRef desc = nullptr;
    OSStatus st = CMVideoFormatDescriptionCreateFromHEVCParameterSets(
        kCFAllocatorDefault,
        ptrs.size(),
        ptrs.data(),
        sizes.data(),
        4,
        nullptr,
        &desc);
    if (st != noErr || !desc) {
        return false;
    }

    bool ok = CreateDecompressionSessionLocked(s, desc, s.preferHw);
    if (!ok && s.preferHw) {
        ok = CreateDecompressionSessionLocked(s, desc, false);
    }
    CFRelease(desc);
    return ok;
}

bool ParseAv1SequenceHeaderFromFrame(const uint8_t* data, size_t size, int videoFormat, Av1ConfigInfo& out) {
    size_t pos = 0;
    while (pos < size) {
        const size_t obuStart = pos;
        const uint8_t hdr = data[pos++];
        const uint8_t obuType = (hdr >> 3) & 0x0Fu;
        const bool hasExtension = ((hdr >> 2) & 0x01u) != 0;
        const bool hasSize = ((hdr >> 1) & 0x01u) != 0;

        if (hasExtension) {
            if (pos >= size) break;
            ++pos;
        }

        size_t payloadSize = 0;
        if (hasSize) {
            uint64_t val = 0;
            bool ok = false;
            for (int i = 0; i < 8 && pos < size; ++i) {
                uint8_t byte = data[pos++];
                val |= static_cast<uint64_t>(byte & 0x7Fu) << (i * 7);
                if ((byte & 0x80u) == 0) {
                    ok = true;
                    break;
                }
            }
            if (!ok || val > size - pos) break;
            payloadSize = static_cast<size_t>(val);
        } else {
            payloadSize = size - pos;
        }

        const uint8_t* payload = data + pos;
        const size_t obuTotalSize = (pos + payloadSize) - obuStart;

        if (obuType == 1 && payloadSize >= 4) {
            out.seqHeaderObu.assign(data + obuStart, data + obuStart + obuTotalSize);
            out.highBitdepth = (videoFormat & VIDEO_FORMAT_MASK_10BIT) ? 1 : 0;
            out.subsamplingX = (videoFormat & VIDEO_FORMAT_MASK_YUV444) ? 0 : 1;
            out.subsamplingY = (videoFormat & VIDEO_FORMAT_MASK_YUV444) ? 0 : 1;

            BitReader br(payload, payloadSize);
            uint32_t seqProfile = 0, stillPic = 0, reducedHdr = 0;
            if (br.readBits(3, seqProfile) && br.readBits(1, stillPic) && br.readBits(1, reducedHdr)) {
                out.seqProfile = static_cast<uint8_t>(seqProfile);
                if (reducedHdr) {
                    uint32_t lvl = 0;
                    if (br.readBits(5, lvl)) {
                        out.seqLevelIdx0 = static_cast<uint8_t>(lvl);
                    }
                } else {
                    uint32_t timingPresent = 0;
                    bool parsed = br.readBits(1, timingPresent);
                    if (parsed && timingPresent) {
                        uint32_t equalPic = 0;
                        parsed = br.skipBits(64) && br.readBits(1, equalPic);
                        if (parsed && equalPic) {
                            uint32_t dummy = 0;
                            parsed = br.readUvlc(dummy);
                        }
                        uint32_t decModelPresent = 0;
                        if (parsed) parsed = br.readBits(1, decModelPresent);
                        if (parsed && decModelPresent) {
                            parsed = br.skipBits(5 + 32 + 5 + 5);
                        }
                    }
                    uint32_t initialDisplayPresent = 0;
                    if (parsed) parsed = br.readBits(1, initialDisplayPresent);
                    uint32_t opPointsMinus1 = 0;
                    if (parsed) parsed = br.readBits(5, opPointsMinus1);
                    if (parsed) {
                        uint32_t opIdc = 0, lvl = 0, tier = 0;
                        if (br.readBits(12, opIdc) && br.readBits(5, lvl)) {
                            out.seqLevelIdx0 = static_cast<uint8_t>(lvl);
                            if (lvl > 7 && br.readBits(1, tier)) {
                                out.seqTier0 = static_cast<uint8_t>(tier);
                            }
                        }
                    }
                }
            }
            out.valid = true;
            return true;
        }

        pos += payloadSize;
    }
    return false;
}

bool RebuildAv1SessionIfNeededLocked(AppleVideoState& s, const uint8_t* frameData, size_t frameSize) {
    Av1ConfigInfo info{};
    const bool foundSeq = ParseAv1SequenceHeaderFromFrame(frameData, frameSize, s.videoFormat, info);
    if (!foundSeq && s.session != nullptr) {
        return true;
    }
    if (!foundSeq) {
        return false;
    }

    std::vector<uint8_t> av1C;
    av1C.reserve(4 + info.seqHeaderObu.size());
    av1C.push_back(0x81u);
    av1C.push_back(static_cast<uint8_t>(((info.seqProfile & 0x07u) << 5) | (info.seqLevelIdx0 & 0x1Fu)));
    av1C.push_back(static_cast<uint8_t>(
        ((info.seqTier0 & 1u) << 7) |
        ((info.highBitdepth & 1u) << 6) |
        ((info.twelveBit & 1u) << 5) |
        ((info.monoChrome & 1u) << 4) |
        ((info.subsamplingX & 1u) << 3) |
        ((info.subsamplingY & 1u) << 2) |
        (info.chromaSamplePosition & 0x03u)));
    av1C.push_back(0x00u);
    av1C.insert(av1C.end(), info.seqHeaderObu.begin(), info.seqHeaderObu.end());

    if (s.session != nullptr && av1C == s.activeAv1C) {
        return true;
    }

    CFDataRef av1CData = CFDataCreate(kCFAllocatorDefault, av1C.data(), static_cast<CFIndex>(av1C.size()));
    if (!av1CData) {
        return false;
    }

    CFStringRef av1CKey = CFSTR("av1C");
    CFDictionaryRef atomsDict = CFDictionaryCreate(
        kCFAllocatorDefault,
        reinterpret_cast<const void**>(&av1CKey),
        reinterpret_cast<const void**>(&av1CData),
        1,
        &kCFTypeDictionaryKeyCallBacks,
        &kCFTypeDictionaryValueCallBacks);
    CFRelease(av1CData);
    if (!atomsDict) {
        return false;
    }

    CFMutableDictionaryRef extensions = CFDictionaryCreateMutable(
        kCFAllocatorDefault,
        4,
        &kCFTypeDictionaryKeyCallBacks,
        &kCFTypeDictionaryValueCallBacks);
    if (!extensions) {
        CFRelease(atomsDict);
        return false;
    }
    CFDictionarySetValue(extensions, kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms, atomsDict);
    CFRelease(atomsDict);

    if (s.fullColorRange) {
        CFDictionarySetValue(extensions, kCMFormatDescriptionExtension_FullRangeVideo, kCFBooleanTrue);
    }

    CMVideoFormatDescriptionRef desc = nullptr;
    OSStatus st = CMVideoFormatDescriptionCreate(
        kCFAllocatorDefault,
        kRdCodecTypeAV1,
        s.streamW,
        s.streamH,
        extensions,
        &desc);
    CFRelease(extensions);
    if (st != noErr || !desc) {
        return false;
    }

    bool ok = CreateDecompressionSessionLocked(s, desc, s.preferHw);
    if (!ok && s.preferHw) {
        ok = CreateDecompressionSessionLocked(s, desc, false);
    }
    CFRelease(desc);
    if (ok) {
        s.activeAv1C = std::move(av1C);
    }
    return ok;
}

void UpdateTelemetryWindow(AppleVideoState& s, double decodeMs) {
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

} // namespace

uint32_t RdQuerySupportedVideoCodecs() {
    uint32_t mask = RD_CODEC_H264;

    // VideoToolbox supports HEVC 8-bit and 10-bit (Main10) on macOS 13+.
    mask |= RD_CODEC_HEVC | RD_CODEC_HEVC_10BIT;

    // AV1 is advertised only when hardware decode is confirmed available (macOS 14+ / M3+).
    if (IsAv1HardwareSupported()) {
        mask |= RD_CODEC_AV1 | RD_CODEC_AV1_10BIT;
    }

    return mask;
}

int RdVideoSetup(int videoFormat, int width, int height, int redrawRate, void* /*hwnd*/, int viewportW, int viewportH, int hardwareDecode, int fullColorRange, int sharpeningPercent) {
    std::lock_guard<std::mutex> lock(g_video.mutex);
    DestroySessionLocked(g_video);

    g_video.stopping.store(false);
    g_video.streamStarted.store(false);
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

    g_video.vpsSet.clear();
    g_video.spsSet.clear();
    g_video.ppsSet.clear();
    g_video.activeAv1C.clear();

    g_video.rxFramesInWindow.store(0);
    g_video.txFramesInWindow.store(0);
    g_video.bytesInWindow.store(0);
    g_video.droppedFrames.store(0);
    g_video.lastRxFps = 0.0;
    g_video.lastTxFps = 0.0;
    g_video.lastDecodeMs = 0.0;
    g_video.lastBitrateKbps = 0;
    g_video.windowStart = std::chrono::steady_clock::now();

    CVPixelBufferRef oldSetupBuffer = nullptr;
    {
        std::lock_guard<std::mutex> frameLock(g_video.frameMutex);
        oldSetupBuffer = g_video.latestPixelBuffer;
        g_video.latestPixelBuffer = nullptr;
        g_video.frontIdx = 0;
        g_video.latestWidth = 0;
        g_video.latestHeight = 0;
        g_video.latestStride = 0;
        g_video.latestFrameIndex = 0;
    }
    if (oldSetupBuffer) {
        CFRelease(oldSetupBuffer);
    }

    if ((videoFormat & VIDEO_FORMAT_MASK_AV1) && !IsAv1HardwareSupported()) {
        return -2;
    }

    return 0;
}

void RdVideoStart() {
    std::lock_guard<std::mutex> lock(g_video.mutex);
    g_video.streamStarted.store(true);
}

void RdVideoStop() {
    g_video.stopping.store(true);
    std::lock_guard<std::mutex> lock(g_video.mutex);
    g_video.streamStarted.store(false);
    if (g_video.session) {
        VTDecompressionSessionWaitForAsynchronousFrames(g_video.session);
    }
}

void RdVideoCleanup() {
    g_video.stopping.store(true);
    std::lock_guard<std::mutex> lock(g_video.mutex);
    g_video.streamStarted.store(false);

    DestroySessionLocked(g_video);
    g_video.vpsSet.clear();
    g_video.spsSet.clear();
    g_video.ppsSet.clear();
    g_video.activeAv1C.clear();
    g_video.stagingBitstream.clear();
    g_video.payloadBuffer.clear();
    g_video.casScratch.clear();

    CVPixelBufferRef oldCleanupBuffer = nullptr;
    {
        std::lock_guard<std::mutex> frameLock(g_video.frameMutex);
        oldCleanupBuffer = g_video.latestPixelBuffer;
        g_video.latestPixelBuffer = nullptr;
        g_video.buffers[0].clear();
        g_video.buffers[1].clear();
        g_video.frontIdx = 0;
        g_video.latestWidth = 0;
        g_video.latestHeight = 0;
        g_video.latestStride = 0;
        g_video.latestFrameIndex = 0;
    }
    if (oldCleanupBuffer) {
        CFRelease(oldCleanupBuffer);
    }
}

int RdVideoSubmitDecodeUnit(PDECODE_UNIT decodeUnit) {
    if (!decodeUnit || g_video.stopping.load(std::memory_order_relaxed)) {
        return DR_OK;
    }

    @autoreleasepool {
        auto t0 = std::chrono::steady_clock::now();
        std::lock_guard<std::mutex> lock(g_video.mutex);
        if (g_video.stopping.load(std::memory_order_relaxed)) {
            return DR_OK;
        }

        g_video.hdrActive = decodeUnit->hdrActive;
        g_video.activeColorSpace = static_cast<int>(decodeUnit->colorspace);
        g_video.rxFramesInWindow.fetch_add(1, std::memory_order_relaxed);
        g_video.bytesInWindow.fetch_add(static_cast<uint64_t>(decodeUnit->fullLength), std::memory_order_relaxed);

        if (decodeUnit->fullLength <= 0) {
            return DR_OK;
        }

        g_video.stagingBitstream.resize(static_cast<size_t>(decodeUnit->fullLength));
        size_t totalBytes = 0;
        for (PLENTRY entry = decodeUnit->bufferList; entry != nullptr; entry = entry->next) {
            if (entry->data && entry->length > 0) {
                std::memcpy(g_video.stagingBitstream.data() + totalBytes, entry->data, static_cast<size_t>(entry->length));
                totalBytes += static_cast<size_t>(entry->length);
            }
        }
        if (totalBytes == 0) {
            return DR_OK;
        }

        const uint8_t* sampleData = nullptr;
        size_t sampleSize = 0;

        if (g_video.videoFormat & VIDEO_FORMAT_MASK_AV1) {
            if (!RebuildAv1SessionIfNeededLocked(g_video, g_video.stagingBitstream.data(), totalBytes)) {
                return DR_NEED_IDR;
            }
            sampleData = g_video.stagingBitstream.data();
            sampleSize = totalBytes;
        } else if (g_video.videoFormat & VIDEO_FORMAT_MASK_H265) {
            std::vector<NalUnit> nals;
            ParseAnnexBNalUnits(g_video.stagingBitstream.data(), totalBytes, nals);

            std::vector<std::vector<uint8_t>> newVps;
            std::vector<std::vector<uint8_t>> newSps;
            std::vector<std::vector<uint8_t>> newPps;
            g_video.payloadBuffer.clear();
            g_video.payloadBuffer.reserve(totalBytes + nals.size() * 4);

            for (const NalUnit& nal : nals) {
                if (nal.size == 0) continue;
                const uint8_t nalType = (nal.data[0] >> 1) & 0x3Fu;
                if (nalType == 32) {
                    newVps.emplace_back(nal.data, nal.data + nal.size);
                } else if (nalType == 33) {
                    newSps.emplace_back(nal.data, nal.data + nal.size);
                } else if (nalType == 34) {
                    newPps.emplace_back(nal.data, nal.data + nal.size);
                } else if (nalType == 35) {
                    continue; // AUD
                } else {
                    AppendLengthPrefixedNal(g_video.payloadBuffer, nal.data, nal.size);
                }
            }

            if (!RebuildHevcSessionIfNeededLocked(g_video, newVps, newSps, newPps)) {
                return DR_NEED_IDR;
            }
            if (g_video.payloadBuffer.empty()) {
                return DR_OK;
            }
            sampleData = g_video.payloadBuffer.data();
            sampleSize = g_video.payloadBuffer.size();
        } else {
            // H.264
            std::vector<NalUnit> nals;
            ParseAnnexBNalUnits(g_video.stagingBitstream.data(), totalBytes, nals);

            std::vector<std::vector<uint8_t>> newSps;
            std::vector<std::vector<uint8_t>> newPps;
            g_video.payloadBuffer.clear();
            g_video.payloadBuffer.reserve(totalBytes + nals.size() * 4);

            for (const NalUnit& nal : nals) {
                if (nal.size == 0) continue;
                const uint8_t nalType = nal.data[0] & 0x1Fu;
                if (nalType == 7) {
                    newSps.emplace_back(nal.data, nal.data + nal.size);
                } else if (nalType == 8) {
                    newPps.emplace_back(nal.data, nal.data + nal.size);
                } else if (nalType == 9) {
                    continue; // AUD
                } else {
                    AppendLengthPrefixedNal(g_video.payloadBuffer, nal.data, nal.size);
                }
            }

            if (!RebuildH264SessionIfNeededLocked(g_video, newSps, newPps)) {
                return DR_NEED_IDR;
            }
            if (g_video.payloadBuffer.empty()) {
                return DR_OK;
            }
            sampleData = g_video.payloadBuffer.data();
            sampleSize = g_video.payloadBuffer.size();
        }

        if (!g_video.session || !g_video.formatDesc) {
            return DR_NEED_IDR;
        }

        CMBlockBufferRef blockBuffer = nullptr;
        OSStatus status = CMBlockBufferCreateWithMemoryBlock(
            kCFAllocatorDefault,
            nullptr,
            sampleSize,
            kCFAllocatorDefault,
            nullptr,
            0,
            sampleSize,
            0,
            &blockBuffer);
        if (status != kCMBlockBufferNoErr || !blockBuffer) {
            g_video.droppedFrames.fetch_add(1, std::memory_order_relaxed);
            return DR_NEED_IDR;
        }

        status = CMBlockBufferReplaceDataBytes(sampleData, blockBuffer, 0, sampleSize);
        if (status != kCMBlockBufferNoErr) {
            CFRelease(blockBuffer);
            g_video.droppedFrames.fetch_add(1, std::memory_order_relaxed);
            return DR_NEED_IDR;
        }

        CMSampleTimingInfo timing{};
        timing.duration = kCMTimeInvalid;
        timing.decodeTimeStamp = kCMTimeInvalid;
        timing.presentationTimeStamp = CMTimeMake(static_cast<int64_t>(decodeUnit->presentationTimeUs), 1000000);

        CMSampleBufferRef sampleBuffer = nullptr;
        const size_t sampleSizeArray[1] = { sampleSize };
        status = CMSampleBufferCreateReady(
            kCFAllocatorDefault,
            blockBuffer,
            g_video.formatDesc,
            1,
            1,
            &timing,
            1,
            sampleSizeArray,
            &sampleBuffer);
        CFRelease(blockBuffer);
        if (status != noErr || !sampleBuffer) {
            g_video.droppedFrames.fetch_add(1, std::memory_order_relaxed);
            return DR_NEED_IDR;
        }

        VTDecodeInfoFlags outFlags = 0;
        // Synchronous decode ensures strict frame ordering, accurate decode latency, and clean shutdown.
        status = VTDecompressionSessionDecodeFrame(
            g_video.session,
            sampleBuffer,
            0,
            nullptr,
            &outFlags);
        CFRelease(sampleBuffer);

        if (status != noErr) {
            g_video.droppedFrames.fetch_add(1, std::memory_order_relaxed);
            if (status == kVTInvalidSessionErr || status == kVTVideoDecoderMalfunctionErr) {
                CMVideoFormatDescriptionRef savedDesc = g_video.formatDesc;
                if (savedDesc) {
                    CFRetain(savedDesc);
                }
                DestroySessionLocked(g_video);
                if (savedDesc) {
                    // Retry with software fallback if hardware decoder malfunctioned
                    CreateDecompressionSessionLocked(g_video, savedDesc, false);
                    CFRelease(savedDesc);
                }
            }
            return DR_NEED_IDR;
        }

        auto t1 = std::chrono::steady_clock::now();
        const double decodeMs = std::chrono::duration_cast<std::chrono::microseconds>(t1 - t0).count() / 1000.0;
        UpdateTelemetryWindow(g_video, decodeMs);
        return DR_OK;
    }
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
#if TARGET_OS_IPHONE
    outStats->renderer_shader = 1;
#else
    outStats->renderer_shader = 0;
#endif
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
    if (g_video.buffers[g_video.frontIdx].size() < static_cast<size_t>(requiredBytes)) {
        return 0;
    }

    std::memcpy(dstBgra, g_video.buffers[g_video.frontIdx].data(), static_cast<size_t>(requiredBytes));
    return 1;
}

int RdVideoAcquireLatestPixelBuffer(uint64_t lastSeenFrameIndex, void** outPixelBuffer, RdVideoFrameInfo* outInfo) {
    if (outPixelBuffer) {
        *outPixelBuffer = nullptr;
    }
    std::lock_guard<std::mutex> frameLock(g_video.frameMutex);
    if (outInfo) {
        outInfo->width = g_video.latestWidth;
        outInfo->height = g_video.latestHeight;
        outInfo->stride = g_video.latestStride;
        outInfo->frame_index = g_video.latestFrameIndex;
    }
    if (g_video.latestFrameIndex == 0 ||
        g_video.latestFrameIndex <= lastSeenFrameIndex ||
        !g_video.latestPixelBuffer ||
        g_video.latestWidth <= 0 ||
        g_video.latestHeight <= 0) {
        return 0;
    }
    if (!outPixelBuffer) {
        return -1;
    }
    CFRetain(g_video.latestPixelBuffer);
    *outPixelBuffer = g_video.latestPixelBuffer;
    return 1;
}
