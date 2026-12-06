#include "apple_audio_coreaudio.h"

#import <AudioToolbox/AudioToolbox.h>

#include <opus_multistream.h>

#include <algorithm>
#include <atomic>
#include <cstdint>
#include <cstring>
#include <mutex>
#include <vector>

namespace {

constexpr int kNumAudioQueueBuffers = 4;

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

struct AppleAudioState {
    // Lifecycle & decoder mutex (NEVER acquired inside AudioQueueOutputCallback)
    std::mutex mutex;
    // Lightweight ring buffer mutex (safe to acquire inside AudioQueueOutputCallback)
    std::mutex ringMutex;

    OpusMSDecoder* decoder = nullptr;
    AudioQueueRef queue = nullptr;
    AudioQueueBufferRef buffers[kNumAudioQueueBuffers] = {};
    uint32_t bufferByteSize = 0;

    int channels = 2;
    int sampleRate = 48000;
    int samplesPerFrame = 240;

    std::atomic<bool> started{ false };
    std::atomic<bool> queueRunning{ false };
    std::atomic<bool> muted{ false };

    std::vector<int16_t> pcmBuffer;
    PcmRingBuffer ring;
};

AppleAudioState g_audio;

void RdAudioQueueOutputCallback(void* inUserData, AudioQueueRef inAQ, AudioQueueBufferRef inBuffer) {
    auto* state = static_cast<AppleAudioState*>(inUserData);
    if (!state || !inAQ || !inBuffer || !state->queueRunning.load(std::memory_order_acquire)) {
        return;
    }

    const uint32_t targetBytes = state->bufferByteSize;
    auto* dst = static_cast<uint8_t*>(inBuffer->mAudioData);
    size_t copied = 0;

    if (!state->muted.load(std::memory_order_relaxed)) {
        std::lock_guard<std::mutex> ringLock(state->ringMutex);
        copied = state->ring.pop(dst, targetBytes);
    }

    if (copied < targetBytes) {
        std::memset(dst + copied, 0, targetBytes - copied);
    }

    inBuffer->mAudioDataByteSize = targetBytes;
    (void)AudioQueueEnqueueBuffer(inAQ, inBuffer, 0, nullptr);
}

void DisposeQueueLocked(AppleAudioState& s) {
    s.queueRunning.store(false, std::memory_order_release);
    if (s.queue) {
        (void)AudioQueueStop(s.queue, true);
        (void)AudioQueueDispose(s.queue, true);
        s.queue = nullptr;
    }
    for (int i = 0; i < kNumAudioQueueBuffers; ++i) {
        s.buffers[i] = nullptr;
    }
    s.bufferByteSize = 0;
}

} // namespace

int RdAudioInit(int /*audioConfiguration*/, const POPUS_MULTISTREAM_CONFIGURATION opusConfig) {
    if (!opusConfig || opusConfig->channelCount <= 0 || opusConfig->channelCount > AUDIO_CONFIGURATION_MAX_CHANNEL_COUNT) {
        return -1;
    }

    std::lock_guard<std::mutex> lock(g_audio.mutex);
    DisposeQueueLocked(g_audio);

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
        g_audio.decoder = nullptr;
        return -2;
    }

    g_audio.channels = channels;
    g_audio.sampleRate = sampleRate;
    g_audio.samplesPerFrame = samplesPerFrame;
    const size_t maxFrames = static_cast<size_t>(std::max(samplesPerFrame * 2, 5760));
    g_audio.pcmBuffer.resize(maxFrames * static_cast<size_t>(channels));
    g_audio.started.store(false, std::memory_order_release);

    const uint32_t bytesPerFrame = static_cast<uint32_t>(channels) * static_cast<uint32_t>(sizeof(int16_t));
    // ~10ms per CoreAudio buffer (480 frames @ 48kHz), clamped to at least 1 Opus frame
    const uint32_t framesPerBuffer = static_cast<uint32_t>(std::max(samplesPerFrame, sampleRate / 100));
    const uint32_t bufBytes = framesPerBuffer * bytesPerFrame;

    {
        std::lock_guard<std::mutex> ringLock(g_audio.ringMutex);
        // ~80ms ring buffer cap for low-latency jitter absorption
        const size_t ringCapacity = static_cast<size_t>(sampleRate / 12) * static_cast<size_t>(bytesPerFrame);
        g_audio.ring.reset(std::max<size_t>(ringCapacity, static_cast<size_t>(bufBytes) * 4));
    }

    AudioStreamBasicDescription asbd{};
    asbd.mSampleRate = static_cast<Float64>(sampleRate);
    asbd.mFormatID = kAudioFormatLinearPCM;
    asbd.mFormatFlags = kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked;
    asbd.mBytesPerPacket = bytesPerFrame;
    asbd.mFramesPerPacket = 1;
    asbd.mBytesPerFrame = bytesPerFrame;
    asbd.mChannelsPerFrame = static_cast<UInt32>(channels);
    asbd.mBitsPerChannel = 16;

    AudioQueueRef queue = nullptr;
    OSStatus status = AudioQueueNewOutput(
        &asbd,
        RdAudioQueueOutputCallback,
        &g_audio,
        nullptr,
        nullptr,
        0,
        &queue);
    if (status != noErr || !queue) {
        // Headless macOS / no audio output device: fall back silently so video streaming proceeds.
        return 0;
    }

    bool allocOk = true;
    for (int i = 0; i < kNumAudioQueueBuffers; ++i) {
        status = AudioQueueAllocateBuffer(queue, bufBytes, &g_audio.buffers[i]);
        if (status != noErr || !g_audio.buffers[i]) {
            allocOk = false;
            break;
        }
    }

    if (!allocOk) {
        (void)AudioQueueDispose(queue, true);
        for (int i = 0; i < kNumAudioQueueBuffers; ++i) {
            g_audio.buffers[i] = nullptr;
        }
        return 0;
    }

    g_audio.queue = queue;
    g_audio.bufferByteSize = bufBytes;
    return 0;
}

void RdAudioStart() {
    std::lock_guard<std::mutex> lock(g_audio.mutex);
    g_audio.started.store(true, std::memory_order_release);

    if (!g_audio.queue || g_audio.bufferByteSize == 0) {
        return;
    }

    {
        std::lock_guard<std::mutex> ringLock(g_audio.ringMutex);
        g_audio.ring.clear();
    }

    g_audio.queueRunning.store(true, std::memory_order_release);
    for (int i = 0; i < kNumAudioQueueBuffers; ++i) {
        if (!g_audio.buffers[i]) continue;
        std::memset(g_audio.buffers[i]->mAudioData, 0, g_audio.bufferByteSize);
        g_audio.buffers[i]->mAudioDataByteSize = g_audio.bufferByteSize;
        OSStatus enqStatus = AudioQueueEnqueueBuffer(g_audio.queue, g_audio.buffers[i], 0, nullptr);
        if (enqStatus != noErr) {
            DisposeQueueLocked(g_audio);
            return;
        }
    }

    OSStatus startStatus = AudioQueueStart(g_audio.queue, nullptr);
    if (startStatus != noErr) {
        // Graceful fallback if audio output cannot start (e.g., no audio device)
        DisposeQueueLocked(g_audio);
    }
}

void RdAudioStop() {
    std::lock_guard<std::mutex> lock(g_audio.mutex);
    g_audio.started.store(false, std::memory_order_release);
    g_audio.queueRunning.store(false, std::memory_order_release);
    if (g_audio.queue) {
        (void)AudioQueueStop(g_audio.queue, true);
    }
    {
        std::lock_guard<std::mutex> ringLock(g_audio.ringMutex);
        g_audio.ring.clear();
    }
}

void RdAudioCleanup() {
    std::lock_guard<std::mutex> lock(g_audio.mutex);
    g_audio.started.store(false, std::memory_order_release);
    DisposeQueueLocked(g_audio);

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
        !g_audio.queue ||
        !g_audio.queueRunning.load(std::memory_order_acquire)) {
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
