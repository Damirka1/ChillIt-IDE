#ifndef CHILLIT_VIDEO_DECODER_H
#define CHILLIT_VIDEO_DECODER_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// H.264 decoding with Windows Media Foundation, and on Linux with the system's FFmpeg (libavcodec,
/// loaded at run time). macOS uses VideoToolbox from Swift. `chillit_h264_create` returns NULL
/// where no decoder is available. Use one decoder from one thread.
typedef struct chillit_h264 chillit_h264;

chillit_h264 *chillit_h264_create(void);
void chillit_h264_destroy(chillit_h264 *decoder);

/// Feeds whole NAL units with start codes. Returns 1 when a new picture is ready, 0 when not, -1 on failure.
int chillit_h264_decode(chillit_h264 *decoder, const uint8_t *bytes, size_t count);
/// Asks again for the picture of data already fed, for decoders that work on their own threads.
int chillit_h264_poll(chillit_h264 *decoder);
int chillit_h264_width(const chillit_h264 *decoder);
int chillit_h264_height(const chillit_h264 *decoder);
/// Writes the last picture as BGRA, width * 4 bytes per row.
void chillit_h264_copy(const chillit_h264 *decoder, uint8_t *bgra);

#ifdef __cplusplus
}
#endif
#endif
