#pragma once

#include <CoreMedia/CoreMedia.h>
#include <CoreVideo/CoreVideo.h>
#include <stdint.h>
#include "CameraTrack.h"

// No libx264 types or headers are needed by the Swift importer.
typedef struct x264_t DJEncoder;

typedef struct {
    const uint8_t *sps;
    size_t spsSize;
    const uint8_t *pps;
    size_t ppsSize;
} DJParameterSets;

// The AVCC payload belongs to x264 until the next encode call.
typedef struct {
    const uint8_t *bytes;
    size_t size;
    int64_t index;
    bool keyframe;
} DJPacket;

DJEncoder *DJOpenEncoder(int width, int height, int fps, int threads, bool balanced, DJParameterSets *headers);
void DJCloseEncoder(DJEncoder *encoder);
bool DJHasDelayedFrames(DJEncoder *encoder);

// Pass NULL as the frame to drain. Success with size zero means no output yet.
bool DJEncode(DJEncoder *encoder, CVPixelBufferRef frame, int64_t index, DJPacket *packet);
void DJMarkSync(CMSampleBufferRef sample, bool keyframe);
