#include "linux_audio_pulse.h"

#include <opus_multistream.h>
#include <pulse/error.h>
#include <pulse/simple.h>

#include <algorithm>
#include <atomic>
#include <cstdint>
#include <mutex>
#include <vector>

namespace {

struct AudioState {
    std::mutex mutex;
    OpusMSDecoder* decoder = nullptr;
    pa_simple* paSimple = nullptr;
    int channels = 2;
    int sampleRate = 48000;
    int samplesPerFrame = 240;
    bool started = false;
    std::atomic<bool> muted{ false };
    std::vector<int16_t> pcmBuffer;
};

AudioState g_audio;

} // namespace

int RdAudioInit(int /*audioConfiguration*/, const POPUS_MULTISTREAM_CONFIGURATION opusConfig) {
    if (!opusConfig || opusConfig->channelCount <= 0 || opusConfig->channelCount > AUDIO_CONFIGURATION_MAX_CHANNEL_COUNT) {
        return -1;
    }

    std::lock_guard<std::mutex> lock(g_audio.mutex);

    if (g_audio.paSimple) {
        pa_simple_free(g_audio.paSimple);
        g_audio.paSimple = nullptr;
    }
    if (g_audio.decoder) {
        opus_multistream_decoder_destroy(g_audio.decoder);
        g_audio.decoder = nullptr;
    }

    int opusErr = 0;
    g_audio.decoder = opus_multistream_decoder_create(
        opusConfig->sampleRate,
        opusConfig->channelCount,
        opusConfig->streams,
        opusConfig->coupledStreams,
        opusConfig->mapping,
        &opusErr);
    if (!g_audio.decoder || opusErr != OPUS_OK) {
        return -2;
    }

    g_audio.channels = opusConfig->channelCount;
    g_audio.sampleRate = opusConfig->sampleRate > 0 ? opusConfig->sampleRate : 48000;
    g_audio.samplesPerFrame = opusConfig->samplesPerFrame > 0 ? opusConfig->samplesPerFrame : 240;
    const size_t maxFrames = static_cast<size_t>(std::max(g_audio.samplesPerFrame * 2, 5760));
    g_audio.pcmBuffer.resize(maxFrames * static_cast<size_t>(g_audio.channels));
    g_audio.started = false;

    pa_sample_spec ss{};
    ss.format = PA_SAMPLE_S16LE;
    ss.rate = static_cast<uint32_t>(g_audio.sampleRate);
    ss.channels = static_cast<uint8_t>(g_audio.channels);

    const uint32_t bytesPerSec = static_cast<uint32_t>(g_audio.sampleRate) *
                                 static_cast<uint32_t>(g_audio.channels) *
                                 static_cast<uint32_t>(sizeof(int16_t));
    const uint32_t targetBytes = std::max<uint32_t>(bytesPerSec / 25, 1024); // ~40ms low-latency buffer

    pa_buffer_attr attr{};
    attr.maxlength = targetBytes * 2;
    attr.tlength = targetBytes;
    attr.prebuf = static_cast<uint32_t>(-1);
    attr.minreq = static_cast<uint32_t>(-1);
    attr.fragsize = static_cast<uint32_t>(-1);

    int paErr = 0;
    g_audio.paSimple = pa_simple_new(
        nullptr,
        "RemoteDesk",
        PA_STREAM_PLAYBACK,
        nullptr,
        "Remote Desktop Audio",
        &ss,
        nullptr,
        &attr,
        &paErr);
    // If PulseAudio/PipeWire is unavailable (e.g. headless CI or WSL2 without audio),
    // fall back silently so video streaming continues without error.
    return 0;
}

void RdAudioStart() {
    std::lock_guard<std::mutex> lock(g_audio.mutex);
    g_audio.started = true;
}

void RdAudioStop() {
    std::lock_guard<std::mutex> lock(g_audio.mutex);
    g_audio.started = false;
    if (g_audio.paSimple) {
        int paErr = 0;
        pa_simple_flush(g_audio.paSimple, &paErr);
    }
}

void RdAudioCleanup() {
    std::lock_guard<std::mutex> lock(g_audio.mutex);
    g_audio.started = false;
    if (g_audio.paSimple) {
        pa_simple_free(g_audio.paSimple);
        g_audio.paSimple = nullptr;
    }
    if (g_audio.decoder) {
        opus_multistream_decoder_destroy(g_audio.decoder);
        g_audio.decoder = nullptr;
    }
    g_audio.pcmBuffer.clear();
}

void RdAudioDecodeAndPlay(char* sampleData, int sampleLength) {
    if (!sampleData || sampleLength <= 0) {
        return;
    }

    std::lock_guard<std::mutex> lock(g_audio.mutex);
    if (!g_audio.decoder || !g_audio.started) {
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

    if (decodedSamples <= 0 || g_audio.muted.load(std::memory_order_relaxed) || !g_audio.paSimple) {
        return;
    }

    const size_t bytesToWrite = static_cast<size_t>(decodedSamples) *
                                static_cast<size_t>(g_audio.channels) *
                                sizeof(int16_t);
    int paErr = 0;
    if (pa_simple_write(g_audio.paSimple, g_audio.pcmBuffer.data(), bytesToWrite, &paErr) < 0) {
        pa_simple_free(g_audio.paSimple);
        g_audio.paSimple = nullptr;
    }
}

void RdAudioSetMuted(int muted) {
    g_audio.muted.store(muted != 0, std::memory_order_relaxed);
}
