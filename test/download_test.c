/*
 * download_test.c - checks the photo download and decoder against a pretend camera (no USB needed).
 *   cc -I core -I third_party/libusb test/download_test.c core/chameleon_core.c -lm -lpthread -o /tmp/dltest
 *   /tmp/dltest img_01.raw img_04.raw      (raw files saved from the camera)
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "chameleon_core.h"
#include "libusb.h"

static uint8_t *pic, fifo[1 << 20];
static size_t pic_len, fifo_len;
static int info_errors, unplugged, cut, garbage, info_requests;

/* ---- pretend camera: only the calls that chameleon_core.c makes */
int libusb_init(libusb_context **c) { *c = NULL; return 0; }
libusb_device_handle *libusb_open_device_with_vid_pid(libusb_context *c, uint16_t v, uint16_t p) {
    (void)c; (void)v; (void)p; return (libusb_device_handle *)fifo;
}
int libusb_control_transfer(libusb_device_handle *h, uint8_t t, uint8_t req, uint16_t v, uint16_t i,
                            unsigned char *b, uint16_t n, unsigned int to) {
    (void)h; (void)t; (void)v; (void)i; (void)to;
    if (unplugged) return LIBUSB_ERROR_NO_DEVICE;
    memset(b, 0, n);
    if (req == 1) {
        if (++info_requests <= info_errors) return LIBUSB_ERROR_PIPE;
        b[1] = pic_len & 255; b[2] = (pic_len >> 8) & 255; b[3] = (uint8_t)(pic_len >> 16);
        return 6;
    }
    if (req == 2) {
        size_t n2 = pic_len;
        if (cut > 0) { cut--; n2 = pic_len / 2; }
        memcpy(fifo + fifo_len, pic, n2);
        if (garbage) memset(fifo + fifo_len, 0x55, n2);
        fifo_len += n2;
        return 6;
    }
    return LIBUSB_ERROR_PIPE;
}
int libusb_bulk_transfer(libusb_device_handle *h, unsigned char e, unsigned char *b, int n, int *a,
                         unsigned int to) {
    (void)h; (void)e; (void)to;
    size_t k = fifo_len < (size_t)n ? fifo_len : (size_t)n;
    memcpy(b, fifo, k);
    memmove(fifo, fifo + k, fifo_len - k);
    fifo_len -= k;
    *a = (int)k;
    return k ? 0 : LIBUSB_ERROR_TIMEOUT;
}
const char *libusb_error_name(int e) { return e == LIBUSB_ERROR_TIMEOUT ? "TIMEOUT" : e == LIBUSB_ERROR_PIPE ? "PIPE" : "ERR"; }
int libusb_get_configuration(libusb_device_handle *h, int *c) { (void)h; *c = 1; return 0; }
int libusb_set_configuration(libusb_device_handle *h, int c) { (void)h; (void)c; return 0; }
int libusb_set_auto_detach_kernel_driver(libusb_device_handle *h, int c) { (void)h; (void)c; return 0; }
int libusb_claim_interface(libusb_device_handle *h, int c) { (void)h; (void)c; return 0; }
int libusb_release_interface(libusb_device_handle *h, int c) { (void)h; (void)c; return 0; }
void libusb_close(libusb_device_handle *h) { (void)h; }
int libusb_set_interface_alt_setting(libusb_device_handle *h, int a, int b) { (void)h; (void)a; (void)b; return 0; }
ssize_t libusb_get_device_list(libusb_context *c, libusb_device ***l) { (void)c; *l = NULL; return 0; }
void libusb_free_device_list(libusb_device **l, int u) { (void)l; (void)u; }
int libusb_get_device_descriptor(libusb_device *d, struct libusb_device_descriptor *x) { (void)d; (void)x; return -1; }
struct libusb_transfer *libusb_alloc_transfer(int n) { (void)n; return NULL; }
void libusb_free_transfer(struct libusb_transfer *t) { (void)t; }
int libusb_submit_transfer(struct libusb_transfer *t) { (void)t; return -1; }
int libusb_cancel_transfer(struct libusb_transfer *t) { (void)t; return 0; }
int libusb_handle_events_timeout_completed(libusb_context *c, struct timeval *t, int *d) { (void)c; (void)t; (void)d; return 0; }

static int fails;
static uint8_t good[640 * 480 * 4], px[640 * 480 * 4];

static void run(cc_dev *d, const char *what, const void *stale, size_t n, int want) {
    uint8_t *out;
    size_t len;
    int w = 0, h = 0, same = 0;
    memcpy(fifo, stale, n);
    fifo_len = n;
    info_requests = 0;
    int r = cc_photo_download(d, 0, &out, &len);
    if (r == 0 || r == 1) {
        cc_frame_size(out, len, &w, &h);
        if (w == 640 && h == 480 && cc_decode_partial(out, len, px, w, h, 0.7f) == 0)
            same = r == 1 || memcmp(px, good, sizeof px) == 0;
    } else {
        same = 1;
    }
    int ok = r == want && same;
    fails += !ok;
    printf("  %-46s result %2d  %dx%d  %s\n", what, r, w, h, ok ? "ok" : "WRONG");
    free(out);
}

int main(int argc, char **argv) {
    for (int a = 1; a < argc; a++) {
        FILE *f = fopen(argv[a], "rb");
        if (!f) return 2;
        pic = malloc(1 << 20);
        pic_len = fread(pic, 1, 1 << 20, f);
        fclose(f);
        printf("%s\n", argv[a]);
        cc_dev *d = cc_open(CC_PID_PHOTO);
        if (cc_decode(pic, pic_len, good, 640, 480, 0.7f)) {
            printf("  does not decode\n");
            fails++;
        } else {
            run(d, "normal", "", 0, 0);
            run(d, "4 stray bytes, as recorded on 3 October", "\x51\x41\x47\x01", 4, 0);
            run(d, "stray bytes ending in a cut-off header", pic, 60, 0);
            run(d, "8 KB left over from another picture", pic, 8192, 0);
            info_errors = 1; run(d, "first request fails", "", 0, 0); info_errors = 0;
            cut = 1; run(d, "first try stops halfway", "", 0, 0);
            cut = 9; run(d, "always stops halfway", "", 0, 1); cut = 0;
            garbage = 1; run(d, "no picture in the data", "", 0, 2); garbage = 0;
            unplugged = 1; run(d, "unplugged", "", 0, -1); unplugged = 0;
            if (!cc_gone(d)) { printf("  cc_gone not set\n"); fails++; }
        }
        cc_close(d);
        free(pic);
    }
    if (fails) printf("%d FAILED\n", fails);
    else printf("all passed\n");
    return fails != 0;
}
