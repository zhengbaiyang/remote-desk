#include "linux_audio_pulse.h"

#include <opus_multistream.h>
#include <pulse/error.h>
#include <pulse/simple.h>

#include <algorithm>
#include <atomic>
#include <cstdint>
#include <cstring>
#include <memory>
#include <mutex>
#include <vector>

namespace {

struct PaSimpleDeleter {
    void operator()(pa_simple* p) const noexcept {
        if (p) {
            pa_simple_free(p);
        }
    }
};

struct AudioState {
    std::mutex mutex;
    std::mutex writeMutex;
    OpusMSDecoder* decoder = nullptr;
    std::shared_ptr<pa_simple> paSimple;
    int channels = 2;
    int sampleRate = 48000;
    int samplesPerFrame = 240;
    std::atomic<bool> started{ false };
    std::atomic<bool> stopping{ false };
    std::atomic<bool> muted{ false };
    std::vector<int16_t> pcmBuffer;
};

AudioState g_audio;

} // namespace

int RdAudioInit(int /*audioConfiguration*/, const POPUS_MULTISTREAM_CONFIGURATION opusConfig) {
    if (!opusConfig || opusConfig->channelCount <= 0 || opusConfig->channelCount > AUDIO_CONFIGURATION_MAX_CHANNEL_COUNT) {
        return -1;
    }

    const int channels = opusConfig->channelCount;
    const int sampleRate = opusConfig->sampleRate > 0 ? opusConfig->sampleRate : 48000;
    const int samplesPerFrame = opusConfig->samplesPerFrame > 0 ? opusConfig->samplesPerFrame : 240;

    int opusErr = 0;
    OpusMSDecoder* newDecoder = opus_multistream_decoder_create(
        sampleRate,
        channels,
        opusConfig->streams,
        opusConfig->coupledStreams,
        opusConfig->mapping,
        &opusErr);
    if (!newDecoder || opusErr != OPUS_OK) {
        if (newDecoder) {
            opus_multistream_decoder_destroy(newDecoder);
        }
        return -2;
    }

    pa_sample_spec ss{};
    ss.format = PA_SAMPLE_S16LE;
    ss.rate = static_cast<uint32_t>(sampleRate);
    ss.channels = static_cast<uint8_t>(channels);

    const uint32_t bytesPerSec = static_cast<uint32_t>(sampleRate) *
                                 static_cast<uint32_t>(channels) *
                                 static_cast<uint32_t>(sizeof(int16_t));
    const uint32_t targetBytes = std::max<uint32_t>(bytesPerSec / 25, 1024); // ~40ms low-latency buffer

    pa_buffer_attr attr{};
    attr.maxlength = targetBytes * 2;
    attr.tlength = targetBytes;
    attr.prebuf = static_cast<uint32_t>(-1);
    attr.minreq = static_cast<uint32_t>(-1);
    attr.fragsize = static_cast<uint32_t>(-1);

    int paErr = 0;
    pa_simple* rawPa = pa_simple_new(
        nullptr,
        "RemoteDesk",
        PA_STREAM_PLAYBACK,
        nullptr,
        "Remote Desktop Audio",
        &ss,
        nullptr,
        &attr,
        &paErr);
    std::shared_ptr<pa_simple> newPa;
    if (rawPa) {
        newPa = std::shared_ptr<pa_simple>(rawPa, PaSimpleDeleter{});
    }
    // If PulseAudio/PipeWire is unavailable (e.g. headless CI or WSL2 without audio),
    // fall back silently so video streaming continues without error.

    std::shared_ptr<pa_simple> oldPa;
    OpusMSDecoder* oldDecoder = nullptr;
    {
        std::lock_guard<std::mutex> lock(g_audio.mutex);
        oldPa = std::move(g_audio.paSimple);
        oldDecoder = g_audio.decoder;

        g_audio.decoder = newDecoder;
        g_audio.paSimple = std::move(newPa);
        g_audio.channels = channels;
        g_audio.sampleRate = sampleRate;
        g_audio.samplesPerFrame = samplesPerFrame;
        const size_t maxFrames = static_cast<size_t>(std::max(samplesPerFrame * 2, 5760));
        g_audio.pcmBuffer.resize(maxFrames * static_cast<size_t>(channels));
        g_audio.started.store(false, std::memory_order_release);
        g_audio.stopping.store(false, std::memory_order_release);
    }

    if (oldDecoder) {
        opus_multistream_decoder_destroy(oldDecoder);
    }
    oldPa.reset();
    return 0;
}

void RdAudioStart() {
    g_audio.stopping.store(false, std::memory_order_release);
    g_audio.started.store(true, std::memory_order_release);
}

void RdAudioStop() {
    // Lock-free: never block on g_audio.mutex or call pa_simple_flush concurrently
    // while the audio thread may be blocked inside pa_simple_write().
    g_audio.stopping.store(true, std::memory_order_release);
    g_audio.started.store(false, std::memory_order_release);
}

void RdAudioCleanup() {
    g_audio.stopping.store(true, std::memory_order_release);
    g_audio.started.store(false, std::memory_order_release);

    std::shared_ptr<pa_simple> paToRelease;
    OpusMSDecoder* decoderToDestroy = nullptr;
    {
        std::lock_guard<std::mutex> lock(g_audio.mutex);
        paToRelease = std::move(g_audio.paSimple);
        decoderToDestroy = g_audio.decoder;
        g_audio.decoder = nullptr;
        g_audio.pcmBuffer.clear();
    }

    if (decoderToDestroy) {
        opus_multistream_decoder_destroy(decoderToDestroy);
    }
    // Release our shared_ptr outside g_audio.mutex; if an in-flight pa_simple_write
    // holds a reference, pa_simple_free runs safely when that write returns.
    paToRelease.reset();
}

void RdAudioDecodeAndPlay(char* sampleData, int sampleLength) {
    if (!sampleData ||
        sampleLength <= 0 ||
        g_audio.stopping.load(std::memory_order_acquire) ||
        !g_audio.started.load(std::memory_order_acquire)) {
        return;
    }

    constexpr size_t kStackPcmSamples = 2048;
    int16_t stackPcm[kStackPcmSamples];
    std::vector<int16_t> heapPcm;
    const int16_t* writePtr = nullptr;
    size_t bytesToWrite = 0;
    std::shared_ptr<pa_simple> pa;

    {
        std::lock_guard<std::mutex> lock(g_audio.mutex);
        if (!g_audio.decoder ||
            g_audio.stopping.load(std::memory_order_acquire) ||
            !g_audio.started.load(std::memory_order_acquire)) {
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
            g_audio.stopping.load(std::memory_order_acquire) ||
            !g_audio.paSimple) {
            return;
        }

        const size_t sampleCount = static_cast<size_t>(decodedSamples) * static_cast<size_t>(g_audio.channels);
        bytesToWrite = sampleCount * sizeof(int16_t);
        if (sampleCount <= kStackPcmSamples) {
            std::memcpy(stackPcm, g_audio.pcmBuffer.data(), bytesToWrite);
            writePtr = stackPcm;
        } else {
            heapPcm.assign(g_audio.pcmBuffer.data(), g_audio.pcmBuffer.data() + sampleCount);
            writePtr = heapPcm.data();
        }
        pa = g_audio.paSimple;
    }

    if (!pa || bytesToWrite == 0 || g_audio.stopping.load(std::memory_order_acquire)) {
        return;
    }

    bool writeFailed = false;
    {
        std::lock_guard<std::mutex> writeLock(g_audio.writeMutex);
        if (g_audio.stopping.load(std::memory_order_acquire)) {
            return;
        }
        int paErr = 0;
        if (pa_simple_write(pa.get(), writePtr, bytesToWrite, &paErr) < 0) {
            writeFailed = true;
        }
    }

    if (writeFailed) {
        std::shared_ptr<pa_simple> toDrop;
        {
            std::lock_guard<std::mutex> lock(g_audio.mutex);
            if (g_audio.paSimple == pa) {
                toDrop = std::move(g_audio.paSimple);
            }
        }
        toDrop.reset();
    }
}

void RdAudioSetMuted(int muted) {
    g_audio.muted.store(muted != 0, std::memory_order_relaxed);
}
