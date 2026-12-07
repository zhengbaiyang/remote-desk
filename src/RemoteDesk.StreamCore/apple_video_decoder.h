#pragma once

#include <stdint.h>

#include "Limelight.h"
#include "stream_core_api.h"

uint32_t RdQuerySupportedVideoCodecs();

int RdVideoSetup(int videoFormat, int width, int height, int redrawRate, void* hwnd, int viewportW, int viewportH, int hardwareDecode, int fullColorRange, int sharpeningPercent);
void RdVideoStart();
void RdVideoStop();
void RdVideoCleanup();
int RdVideoSubmitDecodeUnit(PDECODE_UNIT decodeUnit);
void RdVideoResize(int width, int height);
void RdVideoSetSharpening(int sharpeningPercent);
void RdVideoGetSnapshot(RdStreamStats* outStats);
void RdVideoSetFrameCallback(RdFrameReadyCallback callback);
int RdVideoCopyLatestFrame(uint64_t lastSeenFrameIndex, uint8_t* dstBgra, int dstCapacityBytes, RdVideoFrameInfo* outInfo);
int RdVideoAcquireLatestPixelBuffer(uint64_t lastSeenFrameIndex, void** outPixelBuffer, RdVideoFrameInfo* outInfo);
