#include "android_audio_aaudio.h"

#include <aaudio/AAudio.h>
#include <android/log.h>
#include <opus_multistream.h>

#include <algorithm>
#include <atomic>
#include <cstdint>
#include <cstring>
#include <mutex>
#include <vector>

namespace {

constexpr const char* kLogTag = "RemoteDeskAudio";

struct PcmRingBuffer {
    std::vector<uint8_t> data;
    size_t readPos = 0;
    size_t writePos = 0;
    size_t size = 0;

    void reset(size_t capacityBytes) {
        data.assign(capacityBytes, 0);
        readPos = 0;
        writePos = 0;
        size = 0;
    }

    void clear() {
        readPos = 0;
        writePos = 0;
        size = 0;
    }

    void push(const uint8_t* src, size_t len) {
        if (data.empty() || !src || len == 0) {
            return;
        }
        const size_t cap = data.size();
        if (len >= cap) {
            src += (len - cap);
            len = cap;
            clear();
        } else if (size + len > cap) {
            // Drop oldest bytes to prevent latency buildup
            const size_t drop = (size + len) - cap;
            readPos = (readPos + drop) % cap;
            size -= drop;
        }

        const size_t firstChunk = std::min(len, cap - writePos);
        std::memcpy(data.data() + writePos, src, firstChunk);
        if (len > firstChunk) {
            std::memcpy(data.data(), src + firstChunk, len - firstChunk);
        }
        writePos = (writePos + len) % cap;
        size += len;
    }

    size_t pop(uint8_t* dst, size_t maxLen) {
        if (data.empty() || !dst || maxLen == 0 || size == 0) {
            return 0;
        }
        const size_t cap = data.size();
        const size_t toRead = std::min(maxLen, size);
        const size_t firstChunk = std::min(toRead, cap - readPos);
        std::memcpy(dst, data.data() + readPos, firstChunk);
        if (toRead > firstChunk) {
            std::memcpy(dst + firstChunk, data.data(), toRead - firstChunk);
        }
        readPos = (readPos + toRead) % cap;
        size -= toRead;
        return toRead;
    }
};

struct AndroidAudioState {
    // Lifecycle & decoder mutex (NEVER acquired inside AAudio callbacks)
    std::mutex mutex;
    // Lightweight ring buffer mutex (safe inside AAudio data callback)
    std::mutex ringMutex;

    OpusMSDecoder* decoder = nullptr;
    AAudioStream* stream = nullptr;

    int channels = 2;
    int sampleRate = 48000;
    int samplesPerFrame = 240;

    std::atomic<bool> started{ false };
    std::atomic<bool> streamRunning{ false };
    std::atomic<bool> muted{ false };
    std::atomic<bool> needsRestart{ false };

    std::vector<int16_t> pcmBuffer;
    PcmRingBuffer ring;
};

AndroidAudioState g_audio;

aaudio_data_callback_result_t RdAAudioDataCallback(
    AAudioStream* /*stream*/,
    void* userData,
    void* audioData,
    int32_t numFrames)
{
    auto* state = static_cast<AndroidAudioState*>(userData);
    if (!state || !audioData || numFrames <= 0) {
        return AAUDIO_CALLBACK_RESULT_STOP;
    }

    const size_t bytesPerFrame = static_cast<size_t>(std::max(1, state->channels)) * sizeof(int16_t);
    const size_t targetBytes = static_cast<size_t>(numFrames) * bytesPerFrame;
    auto* dst = static_cast<uint8_t*>(audioData);

    if (!state->streamRunning.load(std::memory_order_acquire)) {
        std::memset(dst, 0, targetBytes);
        return AAUDIO_CALLBACK_RESULT_STOP;
    }

    size_t copied = 0;
    if (!state->muted.load(std::memory_order_relaxed)) {
        std::lock_guard<std::mutex> ringLock(state->ringMutex);
        copied = state->ring.pop(dst, targetBytes);
    }

    if (copied < targetBytes) {
        std::memset(dst + copied, 0, targetBytes - copied);
    }

    return AAUDIO_CALLBACK_RESULT_CONTINUE;
}

void RdAAudioErrorCallback(AAudioStream* /*stream*/, void* userData, aaudio_result_t error) {
    auto* state = static_cast<AndroidAudioState*>(userData);
    if (!state) {
        return;
    }
    __android_log_print(ANDROID_LOG_WARN, kLogTag, "AAudio error callback: %d (%s)", error, AAudio_convertResultToText(error));
    if (error == AAUDIO_ERROR_DISCONNECTED) {
        state->streamRunning.store(false, std::memory_order_release);
        state->needsRestart.store(true, std::memory_order_release);
    }
}

void CloseAAudioStreamLocked(AndroidAudioState& s) {
    s.streamRunning.store(false, std::memory_order_release);
    if (s.stream) {
        (void)AAudioStream_requestStop(s.stream);
        (void)AAudioStream_close(s.stream);
        s.stream = nullptr;
    }
}

bool OpenAAudioStreamLocked(AndroidAudioState& s) {
    CloseAAudioStreamLocked(s);

    AAudioStreamBuilder* builder = nullptr;
    aaudio_result_t res = AAudio_createStreamBuilder(&builder);
    if (res != AAUDIO_OK || !builder) {
        __android_log_print(ANDROID_LOG_WARN, kLogTag, "AAudio_createStreamBuilder failed: %d", res);
        return false;
    }

    AAudioStreamBuilder_setDirection(builder, AAUDIO_DIRECTION_OUTPUT);
    AAudioStreamBuilder_setSampleRate(builder, s.sampleRate);
    AAudioStreamBuilder_setChannelCount(builder, s.channels);
    AAudioStreamBuilder_setFormat(builder, AAUDIO_FORMAT_PCM_I16);
    AAudioStreamBuilder_setSharingMode(builder, AAUDIO_SHARING_MODE_SHARED);
    AAudioStreamBuilder_setPerformanceMode(builder, AAUDIO_PERFORMANCE_MODE_LOW_LATENCY);
    AAudioStreamBuilder_setUsage(builder, AAUDIO_USAGE_GAME);
    AAudioStreamBuilder_setDataCallback(builder, RdAAudioDataCallback, &s);
    AAudioStreamBuilder_setErrorCallback(builder, RdAAudioErrorCallback, &s);

    AAudioStream* stream = nullptr;
    res = AAudioStreamBuilder_openStream(builder, &stream);
    AAudioStreamBuilder_delete(builder);

    if (res != AAUDIO_OK || !stream) {
        __android_log_print(ANDROID_LOG_WARN, kLogTag, "AAudioStreamBuilder_openStream failed: %d", res);
        return false;
    }

    const int32_t framesPerBurst = AAudioStream_getFramesPerBurst(stream);
    if (framesPerBurst > 0) {
        (void)AAudioStream_setBufferSizeInFrames(stream, framesPerBurst * 2);
    }

    s.stream = stream;
    return true;
}

} // namespace

int RdAudioInit(int /*audioConfiguration*/, const POPUS_MULTISTREAM_CONFIGURATION opusConfig) {
    if (!opusConfig || opusConfig->channelCount <= 0 || opusConfig->channelCount > AUDIO_CONFIGURATION_MAX_CHANNEL_COUNT) {
        return -1;
    }

    std::lock_guard<std::mutex> lock(g_audio.mutex);
    CloseAAudioStreamLocked(g_audio);

    if (g_audio.decoder) {
        opus_multistream_decoder_destroy(g_audio.decoder);
        g_audio.decoder = nullptr;
    }

    const int sampleRate = opusConfig->sampleRate > 0 ? opusConfig->sampleRate : 48000;
    const int channels = opusConfig->channelCount;
    const int samplesPerFrame = opusConfig->samplesPerFrame > 0 ? opusConfig->samplesPerFrame : 240;

    int opusErr = 0;
    g_audio.decoder = opus_multistream_decoder_create(
        sampleRate,
        channels,
        opusConfig->streams,
        opusConfig->coupledStreams,
        opusConfig->mapping,
        &opusErr);
    if (!g_audio.decoder || opusErr != OPUS_OK) {
        if (g_audio.decoder) {
            opus_multistream_decoder_destroy(g_audio.decoder);
            g_audio.decoder = nullptr;
        }
        return -2;
    }

    g_audio.channels = channels;
    g_audio.sampleRate = sampleRate;
    g_audio.samplesPerFrame = samplesPerFrame;
    const size_t maxFrames = static_cast<size_t>(std::max(samplesPerFrame * 2, 5760));
    g_audio.pcmBuffer.resize(maxFrames * static_cast<size_t>(channels));
    g_audio.started.store(false, std::memory_order_release);
    g_audio.needsRestart.store(false, std::memory_order_release);

    const size_t bytesPerFrame = static_cast<size_t>(channels) * sizeof(int16_t);
    const size_t ringCapacity = static_cast<size_t>(sampleRate / 12) * bytesPerFrame; // ~80ms
    {
        std::lock_guard<std::mutex> ringLock(g_audio.ringMutex);
        g_audio.ring.reset(std::max<size_t>(ringCapacity, 8192));
    }

    // Best-effort open; if audio output is unavailable, video streaming still proceeds.
    (void)OpenAAudioStreamLocked(g_audio);
    return 0;
}

void RdAudioStart() {
    std::lock_guard<std::mutex> lock(g_audio.mutex);
    g_audio.started.store(true, std::memory_order_release);
    g_audio.needsRestart.store(false, std::memory_order_release);

    if (!g_audio.stream) {
        if (!OpenAAudioStreamLocked(g_audio)) {
            return;
        }
    }

    {
        std::lock_guard<std::mutex> ringLock(g_audio.ringMutex);
        g_audio.ring.clear();
    }

    g_audio.streamRunning.store(true, std::memory_order_release);
    const aaudio_result_t res = AAudioStream_requestStart(g_audio.stream);
    if (res != AAUDIO_OK) {
        __android_log_print(ANDROID_LOG_WARN, kLogTag, "AAudioStream_requestStart failed: %d", res);
        CloseAAudioStreamLocked(g_audio);
    }
}

void RdAudioStop() {
    std::lock_guard<std::mutex> lock(g_audio.mutex);
    g_audio.started.store(false, std::memory_order_release);
    g_audio.streamRunning.store(false, std::memory_order_release);
    g_audio.needsRestart.store(false, std::memory_order_release);
    if (g_audio.stream) {
        (void)AAudioStream_requestStop(g_audio.stream);
    }
    {
        std::lock_guard<std::mutex> ringLock(g_audio.ringMutex);
        g_audio.ring.clear();
    }
}

void RdAudioCleanup() {
    std::lock_guard<std::mutex> lock(g_audio.mutex);
    g_audio.started.store(false, std::memory_order_release);
    g_audio.needsRestart.store(false, std::memory_order_release);
    CloseAAudioStreamLocked(g_audio);

    if (g_audio.decoder) {
        opus_multistream_decoder_destroy(g_audio.decoder);
        g_audio.decoder = nullptr;
    }
    g_audio.pcmBuffer.clear();
    {
        std::lock_guard<std::mutex> ringLock(g_audio.ringMutex);
        g_audio.ring.clear();
    }
}

void RdAudioDecodeAndPlay(char* sampleData, int sampleLength) {
    if (!sampleData || sampleLength <= 0) {
        return;
    }

    std::lock_guard<std::mutex> lock(g_audio.mutex);
    if (!g_audio.decoder || !g_audio.started.load(std::memory_order_acquire)) {
        return;
    }

    if (g_audio.needsRestart.exchange(false, std::memory_order_acq_rel)) {
        if (OpenAAudioStreamLocked(g_audio)) {
            g_audio.streamRunning.store(true, std::memory_order_release);
            if (AAudioStream_requestStart(g_audio.stream) != AAUDIO_OK) {
                CloseAAudioStreamLocked(g_audio);
            }
        }
    }

    const int maxSamples = static_cast<int>(g_audio.pcmBuffer.size() / static_cast<size_t>(std::max(1, g_audio.channels)));
    const int decodedSamples = opus_multistream_decode(
        g_audio.decoder,
        reinterpret_cast<const unsigned char*>(sampleData),
        sampleLength,
        g_audio.pcmBuffer.data(),
        maxSamples,
        0);

    if (decodedSamples <= 0 ||
        g_audio.muted.load(std::memory_order_relaxed) ||
        !g_audio.stream ||
        !g_audio.streamRunning.load(std::memory_order_acquire)) {
        return;
    }

    const size_t bytesToPush = static_cast<size_t>(decodedSamples) *
                               static_cast<size_t>(g_audio.channels) *
                               sizeof(int16_t);
    std::lock_guard<std::mutex> ringLock(g_audio.ringMutex);
    g_audio.ring.push(reinterpret_cast<const uint8_t*>(g_audio.pcmBuffer.data()), bytesToPush);
}

void RdAudioSetMuted(int muted) {
    const bool isMuted = (muted != 0);
    g_audio.muted.store(isMuted, std::memory_order_relaxed);
    if (isMuted) {
        std::lock_guard<std::mutex> ringLock(g_audio.ringMutex);
        g_audio.ring.clear();
    }
}
