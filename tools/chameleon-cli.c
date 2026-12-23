/*
 * chameleon-cli - command-line test tool for the LARGAN Chameleon core.
 *
 *   chameleon-cli info                 which mode the camera is in, photo count
 *   chameleon-cli photos FOLDER        save every photo's raw data (img_01.raw ...)
 *   chameleon-cli video SECONDS FILE   record the raw video stream (320x240)
 *   chameleon-cli decode IN.raw OUT.ppm   decode a raw picture to a PPM image
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "chameleon_core.h"

static FILE *vout;
static long vbytes;

static void on_frame(const uint8_t *f, size_t n, void *ctx) {
    (void)ctx;
    fwrite(f, 1, n, vout);
    vbytes += (long)n;
}

int main(int argc, char **argv) {
    if (argc < 2) {
        fprintf(stderr, "usage: %s info | photos FOLDER | video SECONDS FILE | decode IN OUT.ppm\n", argv[0]);
        return 1;
    }
    if (!strcmp(argv[1], "decode") && argc >= 4) {
        FILE *f = fopen(argv[2], "rb");
        if (!f) return 1;
        fseek(f, 0, SEEK_END);
        long n = ftell(f);
        fseek(f, 0, SEEK_SET);
        uint8_t *d = malloc((size_t)n);
        if (fread(d, 1, (size_t)n, f) != (size_t)n) return 1;
        fclose(f);
        int w, h;
        if (cc_frame_size(d, (size_t)n, &w, &h)) { fprintf(stderr, "not a picture\n"); return 1; }
        uint8_t *px = malloc((size_t)w * h * 4);
        if (cc_decode(d, (size_t)n, px, w, h, 0.7f)) { fprintf(stderr, "decode failed\n"); return 1; }
        FILE *o = fopen(argv[3], "wb");
        fprintf(o, "P6\n%d %d\n255\n", w, h);
        for (int i = 0; i < w * h; i++) fwrite(px + i * 4, 1, 3, o);
        fclose(o);
        printf("%dx%d -> %s\n", w, h, argv[3]);
        return 0;
    }
    int pid = cc_find();
    printf("camera: %s\n", pid == CC_PID_PHOTO ? "photo mode (0851:1544)"
                           : pid == CC_PID_VIDEO ? "video/PC mode (0851:1543)" : "not found");
    if (!pid) return 1;
    cc_dev *dev = cc_open(pid);
    if (!dev) { fprintf(stderr, "open failed: %s\n", cc_last_error()); return 1; }
    if (!strcmp(argv[1], "info")) {
        if (pid == CC_PID_PHOTO) printf("pictures: %d\n", cc_photo_count(dev));
    } else if (!strcmp(argv[1], "photos") && argc >= 3 && pid == CC_PID_PHOTO) {
        int n = cc_photo_count(dev);
        printf("pictures: %d\n", n);
        for (int i = 0; i < n; i++) {
            uint8_t *d;
            size_t len;
            int r = cc_photo_download(dev, i, &d, &len);
            if (r < 0) { printf("  %d failed: %s\n", i + 1, cc_last_error()); continue; }
            char path[1024];
            snprintf(path, sizeof path, "%s/img_%02d.raw", argv[2], i + 1);
            FILE *f = fopen(path, "wb");
            if (f) { fwrite(d, 1, len, f); fclose(f); }
            free(d);
            printf("  %s (%zu bytes)%s%s\n", path, len, r ? "  DAMAGED: " : "", r ? cc_last_error() : "");
        }
    } else if (!strcmp(argv[1], "video") && argc >= 4 && pid == CC_PID_VIDEO) {
        vout = fopen(argv[3], "wb");
        if (!vout) return 1;
        if (cc_video_start(dev, 320, 240, on_frame, NULL)) { fprintf(stderr, "start failed: %s\n", cc_last_error()); return 1; }
        sleep((unsigned)atoi(argv[2]));
        cc_video_stop(dev);
        fclose(vout);
        printf("frames: %ld, bytes: %ld -> %s\n", cc_video_frames(dev), vbytes, argv[3]);
    } else {
        fprintf(stderr, "command does not match the camera's mode\n");
    }
    cc_close(dev);
    return 0;
}
