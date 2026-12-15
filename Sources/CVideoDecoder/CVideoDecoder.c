#include "CVideoDecoder.h"

#ifndef _WIN32

chillit_h264 *chillit_h264_create(void) { return NULL; }
void chillit_h264_destroy(chillit_h264 *decoder) { (void)decoder; }
int chillit_h264_decode(chillit_h264 *decoder, const uint8_t *bytes, size_t count) {
    (void)decoder; (void)bytes; (void)count;
    return -1;
}
int chillit_h264_width(const chillit_h264 *decoder) { (void)decoder; return 0; }
int chillit_h264_height(const chillit_h264 *decoder) { (void)decoder; return 0; }
void chillit_h264_copy(const chillit_h264 *decoder, uint8_t *bgra) { (void)decoder; (void)bgra; }

#else

#define COBJMACROS
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <initguid.h>
#include <mfapi.h>
#include <mferror.h>
#include <mfidl.h>
#include <mfobjects.h>
#include <mftransform.h>
#include <objbase.h>
#include <stdlib.h>
#include <string.h>

// Spelled out so that no import library has to provide them.
static const GUID kDecoder = {0x62CE7E72, 0x4C71, 0x4D20, {0xB1, 0x5D, 0x45, 0x28, 0x31, 0xA8, 0x7D, 0x9D}};
static const GUID kTransform = {0xBF94C121, 0x5B05, 0x4E6F, {0x80, 0x00, 0xBA, 0x59, 0x89, 0x61, 0x41, 0x4D}};
static const GUID kLowLatency = {0x9C27891A, 0xED7A, 0x40E1, {0x88, 0xE8, 0xB2, 0x27, 0x27, 0xA0, 0x24, 0xEE}};

struct chillit_h264 {
    IMFTransform *transform;
    int ownsCOM;
    int width, height;   // the visible picture
    int stride, rows;    // the decoder's NV12 surface
    int bt709;
    LONGLONG time;
    uint8_t *bgra;
};

static int choose_output(chillit_h264 *d) {
    for (DWORD index = 0;; index++) {
        IMFMediaType *type = NULL;
        if (FAILED(IMFTransform_GetOutputAvailableType(d->transform, 0, index, &type))) return -1;
        GUID subtype;
        if (FAILED(IMFMediaType_GetGUID(type, &MF_MT_SUBTYPE, &subtype)) || !IsEqualGUID(&subtype, &MFVideoFormat_NV12)) {
            IMFMediaType_Release(type);
            continue;
        }
        UINT64 size = 0;
        UINT32 stride = 0, matrix = 0;
        HRESULT hr = IMFTransform_SetOutputType(d->transform, 0, type, 0);
        if (SUCCEEDED(hr)) hr = IMFMediaType_GetUINT64(type, &MF_MT_FRAME_SIZE, &size);
        if (FAILED(hr)) { IMFMediaType_Release(type); return -1; }
        int width = (int)(size >> 32), height = (int)(size & 0xFFFFFFFF);
        d->rows = height;
        d->stride = SUCCEEDED(IMFMediaType_GetUINT32(type, &MF_MT_DEFAULT_STRIDE, &stride)) && (INT32)stride > 0 ? (int)stride : width;
        d->bt709 = SUCCEEDED(IMFMediaType_GetUINT32(type, &MF_MT_YUV_MATRIX, &matrix)) && matrix == MFVideoTransferMatrix_BT709;
        // Coded sizes are multiples of 16; the aperture says how much of that is picture.
        MFVideoArea area;
        if (SUCCEEDED(IMFMediaType_GetBlob(type, &MF_MT_MINIMUM_DISPLAY_APERTURE, (UINT8 *)&area, sizeof(area), NULL))
            && area.Area.cx > 0 && area.Area.cy > 0 && area.Area.cx <= width && area.Area.cy <= height) {
            width = area.Area.cx;
            height = area.Area.cy;
        }
        IMFMediaType_Release(type);
        uint8_t *bgra = realloc(d->bgra, (size_t)width * (size_t)height * 4);
        if (!bgra) return -1;
        d->bgra = bgra;
        d->width = width;
        d->height = height;
        return 0;
    }
}

static uint8_t clamp8(int value) { return (uint8_t)(value < 0 ? 0 : value > 255 ? 255 : value); }

static int convert(chillit_h264 *d, IMFSample *sample) {
    IMFMediaBuffer *buffer = NULL;
    if (FAILED(IMFSample_ConvertToContiguousBuffer(sample, &buffer))) return -1;
    BYTE *data = NULL;
    DWORD length = 0;
    int result = -1;
    if (SUCCEEDED(IMFMediaBuffer_Lock(buffer, &data, NULL, &length))) {
        if ((size_t)length >= (size_t)d->stride * (size_t)d->rows * 3 / 2) {
            const int rv = d->bt709 ? 459 : 409, gu = d->bt709 ? 55 : 100, gv = d->bt709 ? 136 : 208, bu = d->bt709 ? 541 : 516;
            for (int y = 0; y < d->height; y++) {
                const uint8_t *luma = data + (size_t)y * d->stride;
                const uint8_t *chroma = data + (size_t)d->rows * d->stride + (size_t)(y / 2) * d->stride;
                uint8_t *out = d->bgra + (size_t)y * d->width * 4;
                for (int x = 0; x < d->width; x++, out += 4) {
                    const int c = 298 * ((int)luma[x] - 16) + 128;
                    const int u = (int)chroma[x & ~1] - 128, v = (int)chroma[x | 1] - 128;
                    out[0] = clamp8((c + bu * u) >> 8);
                    out[1] = clamp8((c - gu * u - gv * v) >> 8);
                    out[2] = clamp8((c + rv * v) >> 8);
                    out[3] = 255;
                }
            }
            result = 1;
        }
        IMFMediaBuffer_Unlock(buffer);
    }
    IMFMediaBuffer_Release(buffer);
    return result;
}

/// Takes every picture the decoder has ready and keeps the newest.
static int drain(chillit_h264 *d) {
    int ready = 0;
    for (;;) {
        MFT_OUTPUT_STREAM_INFO info;
        memset(&info, 0, sizeof(info));
        if (FAILED(IMFTransform_GetOutputStreamInfo(d->transform, 0, &info))) return -1;
        MFT_OUTPUT_DATA_BUFFER output;
        memset(&output, 0, sizeof(output));
        if (!(info.dwFlags & (MFT_OUTPUT_STREAM_PROVIDES_SAMPLES | MFT_OUTPUT_STREAM_CAN_PROVIDE_SAMPLES))) {
            IMFMediaBuffer *buffer = NULL;
            if (FAILED(MFCreateSample(&output.pSample))) return -1;
            if (FAILED(MFCreateMemoryBuffer(info.cbSize, &buffer))) { IMFSample_Release(output.pSample); return -1; }
            IMFSample_AddBuffer(output.pSample, buffer);
            IMFMediaBuffer_Release(buffer);
        }
        DWORD status = 0;
        HRESULT hr = IMFTransform_ProcessOutput(d->transform, 0, 1, &output, &status);
        int converted = 0;
        if (SUCCEEDED(hr) && output.pSample) converted = convert(d, output.pSample);
        if (output.pSample) IMFSample_Release(output.pSample);
        if (output.pEvents) IMFCollection_Release(output.pEvents);
        if (hr == MF_E_TRANSFORM_NEED_MORE_INPUT) return ready;
        if (hr == MF_E_TRANSFORM_STREAM_CHANGE) {
            if (choose_output(d) < 0) return -1;
            continue;
        }
        if (FAILED(hr) || converted < 0) return -1;
        if (converted) ready = 1;
    }
}

chillit_h264 *chillit_h264_create(void) {
    chillit_h264 *d = calloc(1, sizeof(*d));
    if (!d) return NULL;
    // Already initialized in another mode is fine: the decoder works in both.
    d->ownsCOM = SUCCEEDED(CoInitializeEx(NULL, COINIT_MULTITHREADED));
    if (FAILED(MFStartup(MF_VERSION, MFSTARTUP_LITE))) {
        if (d->ownsCOM) CoUninitialize();
        free(d);
        return NULL;
    }
    IMFMediaType *type = NULL;
    IMFAttributes *attributes = NULL;
    HRESULT hr = CoCreateInstance(&kDecoder, NULL, CLSCTX_INPROC_SERVER, &kTransform, (void **)&d->transform);
    if (SUCCEEDED(hr) && SUCCEEDED(IMFTransform_GetAttributes(d->transform, &attributes))) {
        IMFAttributes_SetUINT32(attributes, &kLowLatency, TRUE);
        IMFAttributes_Release(attributes);
    }
    if (SUCCEEDED(hr)) hr = MFCreateMediaType(&type);
    if (SUCCEEDED(hr)) hr = IMFMediaType_SetGUID(type, &MF_MT_MAJOR_TYPE, &MFMediaType_Video);
    if (SUCCEEDED(hr)) hr = IMFMediaType_SetGUID(type, &MF_MT_SUBTYPE, &MFVideoFormat_H264);
    if (SUCCEEDED(hr)) hr = IMFTransform_SetInputType(d->transform, 0, type, 0);
    if (type) IMFMediaType_Release(type);
    if (SUCCEEDED(hr) && choose_output(d) < 0) hr = E_FAIL;
    if (SUCCEEDED(hr)) hr = IMFTransform_ProcessMessage(d->transform, MFT_MESSAGE_NOTIFY_BEGIN_STREAMING, 0);
    if (FAILED(hr)) {
        chillit_h264_destroy(d);
        return NULL;
    }
    return d;
}

void chillit_h264_destroy(chillit_h264 *d) {
    if (!d) return;
    if (d->transform) IMFTransform_Release(d->transform);
    MFShutdown();
    if (d->ownsCOM) CoUninitialize();
    free(d->bgra);
    free(d);
}

int chillit_h264_decode(chillit_h264 *d, const uint8_t *bytes, size_t count) {
    if (!d || count == 0 || count > MAXDWORD) return -1;
    IMFSample *sample = NULL;
    IMFMediaBuffer *buffer = NULL;
    BYTE *data = NULL;
    HRESULT hr = MFCreateMemoryBuffer((DWORD)count, &buffer);
    if (SUCCEEDED(hr)) hr = IMFMediaBuffer_Lock(buffer, &data, NULL, NULL);
    if (SUCCEEDED(hr)) {
        memcpy(data, bytes, count);
        IMFMediaBuffer_Unlock(buffer);
        hr = IMFMediaBuffer_SetCurrentLength(buffer, (DWORD)count);
    }
    if (SUCCEEDED(hr)) hr = MFCreateSample(&sample);
    if (SUCCEEDED(hr)) hr = IMFSample_AddBuffer(sample, buffer);
    if (SUCCEEDED(hr)) {
        IMFSample_SetSampleTime(sample, d->time);
        IMFSample_SetSampleDuration(sample, 166667);
        d->time += 166667;
    }
    int ready = 0;
    if (SUCCEEDED(hr)) {
        hr = IMFTransform_ProcessInput(d->transform, 0, sample, 0);
        if (hr == MF_E_NOTACCEPTING) {
            ready = drain(d);
            hr = ready < 0 ? E_FAIL : IMFTransform_ProcessInput(d->transform, 0, sample, 0);
        }
    }
    if (sample) IMFSample_Release(sample);
    if (buffer) IMFMediaBuffer_Release(buffer);
    if (FAILED(hr)) return -1;
    const int more = drain(d);
    return more < 0 ? -1 : (more || ready) ? 1 : 0;
}

int chillit_h264_width(const chillit_h264 *d) { return d ? d->width : 0; }
int chillit_h264_height(const chillit_h264 *d) { return d ? d->height : 0; }
void chillit_h264_copy(const chillit_h264 *d, uint8_t *bgra) {
    if (d && d->bgra) memcpy(bgra, d->bgra, (size_t)d->width * (size_t)d->height * 4);
}

#endif
