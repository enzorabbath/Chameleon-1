/*
 * chameleon_core - Largan Chameleon / Boser SmartCam support library
 *
 *   USB 0851:1544  photo mode ("digital still camera")
 *   USB 0851:1543  video mode ("PC camera"), isochronous stream on EP 0x84
 *
 * Everything here was reverse-engineered in 2026 from the camera itself and from the
 * original Windows 2000 drivers (largan.sys, larganv.sys, largan.ds).
 */
#ifndef CHAMELEON_CORE_H
#define CHAMELEON_CORE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define CC_VID         0x0851
#define CC_PID_PHOTO   0x1544
#define CC_PID_VIDEO   0x1543

/* ------------------------------------------------------------------ decoder */

/* Find the picture inside downloaded data. The camera sometimes sends a few stray bytes before a
 * picture (seen: 51 41 47 01), so the header is searched for instead of assumed to be at the start.
 * *offset = where the header starts, *blocks = intact macroblocks that follow it, *total = how many
 * the picture should have. Returns 0 if a header was found, -1 if not. Pointers may be NULL. */
int cc_locate(const uint8_t *data, size_t len, size_t *offset, int *blocks, int *total);

/* Exactly which bytes are the picture: from its header to the end of its last macroblock, without the
 * padding after it (which differs from one download to the next). Returns 0 only if it is complete. */
int cc_picture_range(const uint8_t *data, size_t len, size_t *offset, size_t *length);

/* Picture size stored in the 6-byte header. Returns 0 on success. */
int cc_frame_size(const uint8_t *data, size_t len, int *width, int *height);

/* Decode a photo or video frame into 8-bit RGBA (width*height*4 bytes, alpha = 255).
 * The camera stores pictures mirrored; the output is the correct, un-mirrored picture.
 * color_fix 0..1 removes that fraction of the picture's colour cast (0.7 recommended).
 * Returns 0 on success, -1 if the data is incomplete or not a picture. */
int cc_decode(const uint8_t *data, size_t len, uint8_t *rgba, int width, int height,
              float color_fix);

/* Same, but accepts a photo whose end is missing (at least 1/8 of it must be there).
 * The missing part comes out plain gray. */
int cc_decode_partial(const uint8_t *data, size_t len, uint8_t *rgba, int width, int height,
                      float color_fix);

/* The looks a photo can be given. */
#define CC_LOOK_UNTOUCHED 0   /* exactly what the camera recorded, no correction of any kind */
#define CC_LOOK_NATURAL   1
#define CC_LOOK_VIVID     2
#define CC_LOOK_FILM      3
#define CC_LOOK_BW        4

/* Decode a photo with one of the looks above. Like cc_decode_partial, it accepts a photo whose end is
 * missing. Takes longer than cc_decode, so it is meant for photos, not for video. */
int cc_decode_look(const uint8_t *data, size_t len, uint8_t *rgba, int width, int height, int look);

/* In-place picture adjustments on an RGBA buffer.
 * brightness -1..1 (0 = none), contrast 0..2 (1 = none), saturation 0..2 (1 = none). */
void cc_adjust(uint8_t *rgba, int width, int height, float brightness, float contrast,
               float saturation);

/* Rotate an RGBA buffer by 180 degrees and/or mirror it left-right, in place. */
void cc_rotate180(uint8_t *rgba, int width, int height);
void cc_mirror(uint8_t *rgba, int width, int height);

/* ------------------------------------------------------------------ USB */

typedef struct cc_dev cc_dev;

/* Which camera mode is plugged in: CC_PID_PHOTO, CC_PID_VIDEO or 0 (none). */
int cc_find(void);

/* Open the camera in the given mode (CC_PID_PHOTO or CC_PID_VIDEO). NULL on failure. */
cc_dev *cc_open(int pid);
void cc_close(cc_dev *dev);

/* 1 once the camera behind this handle has been unplugged (even if it was plugged back in). */
int cc_gone(cc_dev *dev);

/* The program is quitting: stop waiting and retrying. */
void cc_cancel(void);

/* Last error text (for logs). */
const char *cc_last_error(void);

/* --- photo mode --- */
int cc_photo_count(cc_dev *dev);                     /* -1 on error */
/* Download picture n (0-based), checking it and trying again (3 times in all) if it is damaged.
 * Returns 0 = complete picture, 1 = the end is missing, 2 = data without a picture in it,
 * -1 = nothing received. For 0, 1 and 2 *out is malloc'ed; free() it. Stray bytes before the
 * picture are already removed for 0 and 1. */
int cc_photo_download(cc_dev *dev, int n, uint8_t **out, size_t *len);
/* Remote shutter. 0 = picture taken, 1 = memory full, -1 = failed. */
int cc_take_picture(cc_dev *dev);

/* --- video mode --- */
/* Called on a background thread with each complete compressed frame. */
typedef void (*cc_frame_cb)(const uint8_t *frame, size_t len, void *context);
/* Start streaming at width x height (320x240 or 640x480). 0 on success. */
int cc_video_start(cc_dev *dev, int width, int height, cc_frame_cb cb, void *context);
void cc_video_stop(cc_dev *dev);
/* Frames received since start. */
long cc_video_frames(cc_dev *dev);

#ifdef __cplusplus
}
#endif
#endif
