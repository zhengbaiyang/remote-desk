#include "stream_core_api.h"

#include <dlfcn.h>

#include <cstdint>
#include <cstdio>
#include <cstring>

namespace {

struct SymbolCheck {
    const char* name;
    void* ptr;
};

} // namespace

int main(int argc, char** argv) {
    if (argc < 2 || !argv[1] || argv[1][0] == '\0') {
        std::fprintf(stderr, "Usage: %s <path-to-libRemoteDesk.StreamCore.so>\n", argc > 0 ? argv[0] : "streamcore_smoke_test");
        return 2;
    }

    const char* soPath = argv[1];
    void* handle = dlopen(soPath, RTLD_NOW);
    if (!handle) {
        std::fprintf(stderr, "FAIL: dlopen(%s) failed: %s\n", soPath, dlerror());
        return 1;
    }

    SymbolCheck checks[] = {
        { "rd_stream_query_supported_codecs", nullptr },
        { "rd_stream_start", nullptr },
        { "rd_stream_stop", nullptr },
        { "rd_stream_resize", nullptr },
        { "rd_stream_set_audio_muted", nullptr },
        { "rd_stream_set_sharpening", nullptr },
        { "rd_input_mouse_position", nullptr },
        { "rd_input_mouse_move", nullptr },
        { "rd_input_mouse_button", nullptr },
        { "rd_input_scroll_v", nullptr },
        { "rd_input_scroll_h", nullptr },
        { "rd_input_key_event", nullptr },
        { "rd_input_utf8_text", nullptr },
        { "rd_input_send_hotkey", nullptr },
        { "rd_stream_set_frame_callback", nullptr },
        { "rd_stream_copy_latest_frame", nullptr },
    };

    for (SymbolCheck& check : checks) {
        dlerror();
        check.ptr = dlsym(handle, check.name);
        const char* err = dlerror();
        if (err != nullptr || check.ptr == nullptr) {
            std::fprintf(stderr, "FAIL: missing symbol %s (%s)\n", check.name, err ? err : "null");
            dlclose(handle);
            return 1;
        }
    }

    using QueryCodecsFn = uint32_t (*)(void);
    using StopFn = void (*)(void);
    using SetFrameCallbackFn = void (*)(RdFrameReadyCallback);
    using CopyLatestFrameFn = int (*)(uint64_t, uint8_t*, int, RdVideoFrameInfo*);

    auto queryCodecs = reinterpret_cast<QueryCodecsFn>(checks[0].ptr);
    auto streamStop = reinterpret_cast<StopFn>(checks[2].ptr);
    auto setFrameCallback = reinterpret_cast<SetFrameCallbackFn>(checks[14].ptr);
    auto copyLatestFrame = reinterpret_cast<CopyLatestFrameFn>(checks[15].ptr);

    const uint32_t codecs = queryCodecs();
    std::printf("Supported codec mask: 0x%04x\n", codecs);
    if ((codecs & RD_CODEC_H264) == 0) {
        std::fprintf(stderr, "FAIL: RD_CODEC_H264 (0x%04x) is not supported in mask 0x%04x\n", RD_CODEC_H264, codecs);
        dlclose(handle);
        return 1;
    }

    RdVideoFrameInfo info{};
    std::memset(&info, 0, sizeof(info));
    const int copyResult = copyLatestFrame(0, nullptr, 0, &info);
    if (copyResult != 0) {
        std::fprintf(stderr, "FAIL: expected rd_stream_copy_latest_frame idle result 0, got %d\n", copyResult);
        dlclose(handle);
        return 1;
    }

    setFrameCallback(nullptr);
    streamStop();

    dlclose(handle);
    std::printf("PASS: verified 16 rd_* exports, H.264 support (0x%04x), idle frame copy == 0, and clean stop.\n", codecs);
    return 0;
}
