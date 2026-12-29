#include "X264Bridge.h"
#include <x264.h>

// AVCC uses a four-byte big-endian length before each NAL unit. CoreMedia
// expects bare SPS and PPS bytes, but keeps these lengths in video packets.
static const int prefixSize = 4;

static bool readHeaders(DJEncoder *encoder, DJParameterSets *headers) {
    x264_nal_t *units = NULL;
    int count = 0;
    if (x264_encoder_headers(encoder, &units, &count) < 0) {
        return false;
    }
    *headers = (DJParameterSets){0};
    for (int i = 0; i < count; ++i) {
        if (units[i].i_payload <= prefixSize) {
            return false;
        }
        const uint8_t *payload = units[i].p_payload + prefixSize;
        size_t length = (size_t)(units[i].i_payload - prefixSize);
        if (units[i].i_type == NAL_SPS) {
            headers->sps = payload;
            headers->spsSize = length;
        } else if (units[i].i_type == NAL_PPS) {
            headers->pps = payload;
            headers->ppsSize = length;
        }
    }
    return headers->sps && headers->pps;
}

DJEncoder *DJOpenEncoder(int width, int height, int fps, int threads, bool balanced, DJParameterSets *headers) {
    if (!headers || width < 2 || height < 2 || fps < 1) {
        return NULL;
    }
    x264_param_t settings;
    const char *preset = balanced ? "superfast" : "ultrafast";
    if (x264_param_default_preset(&settings, preset, NULL) < 0) {
        return NULL;
    }
    settings.i_width = width;
    settings.i_height = height;
    settings.i_csp = X264_CSP_NV12;
    settings.i_threads = threads;
    settings.i_fps_num = fps;
    settings.i_fps_den = 1;
    settings.i_timebase_num = 1;
    settings.i_timebase_den = fps;
    settings.b_vfr_input = 0;
    settings.i_keyint_max = fps * 2;
    settings.b_open_gop = 0;
    settings.b_annexb = 0;
    settings.b_repeat_headers = 0;
    settings.i_bframe = 0;
    settings.b_deblocking_filter = 1;
    settings.rc.i_aq_mode = X264_AQ_NONE;
    settings.rc.i_lookahead = 0;
    settings.i_sync_lookahead = 0;
    settings.rc.i_rc_method = X264_RC_CRF;
    settings.rc.f_rf_constant = 20;
    // A flatter rate curve keeps fine static glyphs sharp without raising
    // the bitrate of every moving frame.
    settings.rc.f_qcompress = 0.50f;
    settings.b_cabac = balanced ? 1 : 0;
    settings.analyse.i_subpel_refine = balanced ? 1 : 0;
    // H.264 Table E-3 through E-5 assign code 1 to ITU-R BT.709.
    settings.vui.i_colorprim = 1;
    settings.vui.i_transfer = 1;
    settings.vui.i_colmatrix = 1;
    settings.vui.b_fullrange = 0;
    settings.i_log_level = X264_LOG_ERROR;

    DJEncoder *encoder = x264_encoder_open(&settings);
    x264_param_cleanup(&settings);
    if (encoder && !readHeaders(encoder, headers)) {
        x264_encoder_close(encoder);
        return NULL;
    }
    return encoder;
}

void DJCloseEncoder(DJEncoder *encoder) {
    if (encoder) {
        x264_encoder_close(encoder);
    }
}

bool DJHasDelayedFrames(DJEncoder *encoder) {
    return encoder && x264_encoder_delayed_frames(encoder) > 0;
}

bool DJEncode(DJEncoder *encoder, CVPixelBufferRef frame, int64_t index, DJPacket *packet) {
    if (!encoder || !packet) {
        return false;
    }
    x264_picture_t input;
    if (frame) {
        if (CVPixelBufferGetPixelFormatType(frame) != kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange ||
            CVPixelBufferLockBaseAddress(frame, kCVPixelBufferLock_ReadOnly) != kCVReturnSuccess) {
            return false;
        }
        x264_picture_init(&input);
        input.i_pts = index;
        input.img.i_csp = X264_CSP_NV12;
        input.img.i_plane = 2;
        // NV12 stores Y and interleaved CbCr in separately padded planes.
        for (int i = 0; i < input.img.i_plane; ++i) {
            input.img.plane[i] = CVPixelBufferGetBaseAddressOfPlane(frame, i);
            input.img.i_stride[i] = (int)CVPixelBufferGetBytesPerRowOfPlane(frame, i);
            if (!input.img.plane[i]) {
                CVPixelBufferUnlockBaseAddress(frame, kCVPixelBufferLock_ReadOnly);
                return false;
            }
        }
    }
    x264_nal_t *units = NULL;
    int count = 0;
    x264_picture_t output;
    int size = x264_encoder_encode(encoder, &units, &count, frame ? &input : NULL, &output);
    // x264 has consumed the input synchronously, even with frame threading.
    if (frame) {
        CVPixelBufferUnlockBaseAddress(frame, kCVPixelBufferLock_ReadOnly);
    }
    *packet = (DJPacket){0};
    if (size <= 0) {
        return size == 0;
    }
    // x264_encoder_encode guarantees contiguous NAL payloads.
    packet->bytes = units->p_payload;
    packet->size = (size_t)size;
    packet->index = output.i_pts;
    packet->keyframe = output.b_keyframe;
    return true;
}

void DJMarkSync(CMSampleBufferRef sample, bool keyframe) {
    if (!sample) {
        return;
    }
    CFArrayRef attachments = CMSampleBufferGetSampleAttachmentsArray(sample, true);
    if (!attachments || CFArrayGetCount(attachments) == 0) {
        return;
    }
    // This buffer contains a single compressed access unit.
    CFMutableDictionaryRef flags = (CFMutableDictionaryRef)CFArrayGetValueAtIndex(attachments, 0);
    CFDictionarySetValue(flags, kCMSampleAttachmentKey_NotSync,
                         keyframe ? kCFBooleanFalse : kCFBooleanTrue);
}
