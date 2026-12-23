/*
 * chameleon_core.c - decoder and USB protocol for the Largan Chameleon.
 * See chameleon_core.h.
 */
#include "chameleon_core.h"

#include <math.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#include "libusb.h"

/* ================================================================== decoder */
/*
 * Picture format (same for photos and video frames):
 *   6-byte header: [0] [n] [10wwwwww] [1hhhhhhh] [1hhhhhhh] [0]   width = w*16, height = h
 *   then width/16 * height/16 macroblocks, each:
 *     marker 01xxxxxx 1xxxxxxx (13-bit running index)
 *     six blocks Y0 Y1 Y2 Y3 Cb Cr (Y blocks column-major: TL, BL, TR, BR), each "00 hdr data..."
 *   hdr bits 7-6 = 11: repeat the previous block; bits 5-4: type of the first value.
 *   Each value's top two bits give the type of the next value:
 *     0 = jump to coefficient position (6 bits)   1 = two 3-bit signed values
 *     2 = one 6-bit signed value                  3 = 12-bit signed value (2 bytes)
 *   Coefficients are an 8x8 DCT in raster order, stored transposed.
 */

static const float Q_Y[64] = {
    8.0f, 4.6f, 4.0f, 5.4f, 8.4f, 14.4f, 25.2f, 22.7f,
    5.7f, 4.5f, 4.4f, 4.4f, 6.6f, 11.2f, 13.6f, 11.0f,
    5.9f, 3.8f, 3.9f, 4.8f, 7.5f, 11.4f, 13.8f, 11.2f,
    5.6f, 4.3f, 4.6f, 4.0f, 10.2f, 17.4f, 16.0f, 24.8f,
    7.6f, 6.7f, 6.9f, 11.2f, 13.6f, 21.8f, 41.2f, 15.4f,
    11.8f, 9.7f, 11.0f, 12.8f, 32.4f, 41.6f, 45.2f, 36.8f,
    25.2f, 14.1f, 21.0f, 37.1f, 41.2f, 24.2f, 48.0f, 40.4f,
    22.5f, 36.8f, 38.0f, 39.2f, 44.8f, 40.0f, 41.2f, 39.6f};

static const float Q_C_BASE[64] = {
    17, 18, 24, 47, 99, 99, 99, 99, 18, 21, 26, 66, 99, 99, 99, 99,
    24, 26, 56, 99, 99, 99, 99, 99, 47, 66, 99, 99, 99, 99, 99, 99,
    99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99,
    99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99};

static float DCT_C[8][8]; /* DCT_C[u][x] */
static float Q_C[64];
static pthread_once_t tables_once = PTHREAD_ONCE_INIT;

static void init_tables(void) {
    for (int u = 0; u < 8; u++)
        for (int x = 0; x < 8; x++)
            DCT_C[u][x] = (float)(sqrt((u == 0 ? 1.0 : 2.0) / 8.0) * cos((2 * x + 1) * u * M_PI / 16.0));
    for (int i = 0; i < 64; i++) Q_C[i] = 0.4f * Q_C_BASE[i];
    Q_C[0] = 8.0f;
}

static int is_marker(const uint8_t *d, size_t n, size_t i) {
    return i + 1 < n && (d[i] & 0xC0) == 0x40 && (d[i + 1] & 0x80);
}

/* Is there a picture header at i, followed by the first macroblock marker? */
static int header_at(const uint8_t *d, size_t n, size_t i, int *w, int *h) {
    if (n < 8 || i > n - 8) return 0;
    d += i;
    if (d[0] != 0 || (d[2] & 0xC0) != 0x80 || !(d[3] & 0x80) || !(d[4] & 0x80) || d[5] != 0 ||
        d[6] != 0x40 || d[7] != 0x80)
        return 0;
    int ww = (d[2] & 0x3F) * 16;
    int hh = ((d[3] & 0x7F) << 7) | (d[4] & 0x7F);
    if (ww < 16 || hh < 16 || ww > 2048 || hh > 2048 || (hh % 16)) return 0;
    *w = ww;
    *h = hh;
    return 1;
}

/* Count the macroblocks from i on that are whole and in the right order. *end (may be NULL) = just after them. */
static int count_blocks(const uint8_t *d, size_t n, size_t i, int total, size_t *end) {
    int m = 0;
    if (end) *end = i;
    while (m < total && is_marker(d, n, i)) {
        if ((((d[i] & 0x3F) << 7) | (d[i + 1] & 0x7F)) != (m & 0x1FFF)) break;
        i += 2;
        int k = 0;
        for (; k < 6; k++) {
            if (i + 1 >= n || d[i] != 0) break;
            i += 2;
            while (i < n && d[i] != 0) i++;
            if (i >= n) break; /* cut off in the middle of a block */
        }
        if (k < 6) break;
        i++; /* the 0 that ends the macroblock */
        m++;
        if (end) *end = i;
    }
    return m;
}

/* The best header in the data: the first with a whole picture behind it, else the one with most of it. */
static int find_picture(const uint8_t *d, size_t n, size_t *off, int *w, int *h, int *blocks) {
    int found = 0, best = -1;
    if (!d) return 0;
    for (size_t i = 0; i + 8 <= n; i++) {
        int ww, hh;
        if (!header_at(d, n, i, &ww, &hh)) continue;
        int total = (ww / 16) * (hh / 16);
        int m = count_blocks(d, n, i + 6, total, NULL);
        if (m > best) {
            best = m;
            found = 1;
            *off = i;
            *w = ww;
            *h = hh;
            *blocks = m;
        }
        if (m == total) break;
    }
    return found;
}

int cc_locate(const uint8_t *d, size_t n, size_t *offset, int *blocks, int *total) {
    size_t off = 0;
    int w = 0, h = 0, m = 0;
    if (!find_picture(d, n, &off, &w, &h, &m)) return -1;
    if (offset) *offset = off;
    if (blocks) *blocks = m;
    if (total) *total = (w / 16) * (h / 16);
    return 0;
}

int cc_picture_range(const uint8_t *d, size_t n, size_t *offset, size_t *length) {
    size_t off = 0, end = 0;
    int w = 0, h = 0, m = 0;
    if (!find_picture(d, n, &off, &w, &h, &m)) return -1;
    int total = (w / 16) * (h / 16);
    if (count_blocks(d, n, off + 6, total, &end) < total) return -1;
    *offset = off;
    *length = end - off;
    return 0;
}

int cc_frame_size(const uint8_t *d, size_t n, int *w, int *h) {
    size_t off = 0;
    int ww = 0, hh = 0, m = 0;
    if (!find_picture(d, n, &off, &ww, &hh, &m)) return -1;
    if (w) *w = ww;
    if (h) *h = hh;
    return 0;
}

/* Parse one block's values into out[64] (natural layout, already transposed back). */
static void parse_block(uint8_t h, const uint8_t *data, size_t n, float out[64]) {
    float raw[64];
    memset(raw, 0, sizeof raw);
    int t = (h >> 4) & 3;
    int pos = 0;
    size_t i = 0;
    while (i < n && pos <= 64) {
        uint8_t b = data[i];
        if (t == 0) {
            pos = b & 0x3F;
            i += 1;
        } else if (t == 1) {
            int v1 = (b >> 3) & 7, v2 = b & 7;
            if (pos < 64) raw[pos] = (float)((v1 & 4) ? v1 - 8 : v1);
            pos++;
            if (pos < 64) raw[pos] = (float)((v2 & 4) ? v2 - 8 : v2);
            pos++;
            i += 1;
        } else if (t == 2) {
            int v = b & 0x3F;
            if (pos < 64) raw[pos] = (float)((v & 32) ? v - 64 : v);
            pos++;
            i += 1;
        } else {
            if (i + 1 >= n) break;
            int r = ((b & 0x1F) << 7) | (data[i + 1] & 0x7F);
            if (pos < 64) raw[pos] = (float)((r & 0x800) ? r - 4096 : r);
            pos++;
            i += 2;
        }
        t = b >> 6;
    }
    /* stored column-major: out[r][c] = raw[c][r] */
    for (int r = 0; r < 8; r++)
        for (int c = 0; c < 8; c++) out[r * 8 + c] = raw[c * 8 + r];
}

/* out[x][y] = sum_u sum_v C[u][x] * (F[u][v]*Q[u][v]) * C[v][y] */
static void idct8(const float F[64], const float Q[64], float out[64]) {
    float tmp[64], G[64];
    for (int i = 0; i < 64; i++) G[i] = F[i] * Q[i];
    /* tmp[x][v] = sum_u C[u][x] * G[u][v] */
    for (int x = 0; x < 8; x++)
        for (int v = 0; v < 8; v++) {
            float s = 0;
            for (int u = 0; u < 8; u++) s += DCT_C[u][x] * G[u * 8 + v];
            tmp[x * 8 + v] = s;
        }
    for (int x = 0; x < 8; x++)
        for (int y = 0; y < 8; y++) {
            float s = 0;
            for (int v = 0; v < 8; v++) s += tmp[x * 8 + v] * DCT_C[v][y];
            out[x * 8 + y] = s;
        }
}

static int cmp_float(const void *a, const void *b) {
    float fa = *(const float *)a, fb = *(const float *)b;
    return (fa > fb) - (fa < fb);
}

static float median(const float *p, int n) {
    float *c = (float *)malloc(sizeof(float) * (size_t)n);
    if (!c) return 0;
    memcpy(c, p, sizeof(float) * (size_t)n);
    qsort(c, (size_t)n, sizeof(float), cmp_float);
    float m = (n % 2) ? c[n / 2] : 0.5f * (c[n / 2 - 1] + c[n / 2]);
    free(c);
    return m;
}

/* 2x bilinear upsample with pixel-centre alignment and edge clamping (like PIL BILINEAR). */
static float sample2x(const float *p, int pw, int ph, int x, int y) {
    float sx = (x + 0.5f) * 0.5f - 0.5f, sy = (y + 0.5f) * 0.5f - 0.5f;
    int x0 = (int)floorf(sx), y0 = (int)floorf(sy);
    float fx = sx - (float)x0, fy = sy - (float)y0;
    int x1 = x0 + 1, y1 = y0 + 1;
    if (x0 < 0) x0 = 0;
    if (y0 < 0) y0 = 0;
    if (x1 > pw - 1) x1 = pw - 1;
    if (y1 > ph - 1) y1 = ph - 1;
    float a = p[y0 * pw + x0], b = p[y0 * pw + x1], c = p[y1 * pw + x0], d = p[y1 * pw + x1];
    return (a * (1 - fx) + b * fx) * (1 - fy) + (c * (1 - fx) + d * fx) * fy;
}

static uint8_t clamp8(float v) {
    if (v <= 0) return 0;
    if (v >= 255) return 255;
    return (uint8_t)lrintf(v);
}

/* ================================================================== looks */
/*
 * Photo looks. Within one picture every step is the same for every pixel: nothing is treated
 * differently because it is dark, bright, or in a certain place. Only the settings are worked out for
 * each picture (its colour cast, how dark it is, how far apart its shadows and highlights are).
 *   1. compression noise, faint lines and block edges removed by filtering on many shifted grids of 8 x 8 blocks;
 *      colour noise filtered along the edges of the brightness plane, which also sharpens colour edges
 *   2. the slight softness of the lens corrected
 *   3. one shift and one gain for each of red, green and blue, against the colour cast
 *   4. one curve: the camera's 17..233 to the full range, dark pictures brightened, contrast
 *   5. one colour strength
 * Nothing is invented: there is no detail in the result that the camera did not record.
 */
typedef struct {
    float wb, cap;                      /* share of the colour cast to remove, and at most this much */
    float contrast, crisp, saturation;
    int tint;                           /* 1 = warm film */
} look_t;

static const look_t LOOKS[] = {
    {0.85f, 22, 0.25f, 1.6f, 1.05f, 0},  /* CC_LOOK_NATURAL */
    {0.70f, 18, 0.65f, 1.9f, 1.40f, 0},  /* CC_LOOK_VIVID */
    {0.75f, 18, 0.30f, 0.65f, 0.95f, 1},  /* CC_LOOK_FILM */
    {0.85f, 22, 0.55f, 1.9f, 0.00f, 0},  /* CC_LOOK_BW */
};

static float clampf(float v, float lo, float hi) { return v < lo ? lo : v > hi ? hi : v; }
static int clampi(int v, int hi) { return v < 0 ? 0 : v > hi ? hi : v; }
static float smooth(float x, float a, float b) {
    float t = clampf((x - a) / (b - a), 0, 1);
    return t * t * (3 - 2 * t);
}

/* Average of f x f squares. */
static void shrink(const float *s, int w, int h, int f, float *o) {
    int ow = w / f, oh = h / f;
    for (int y = 0; y < oh; y++)
        for (int x = 0; x < ow; x++) {
            float a = 0;
            for (int j = 0; j < f; j++)
                for (int i = 0; i < f; i++) a += s[(y * f + j) * w + x * f + i];
            o[y * ow + x] = a / (float)(f * f);
        }
}

/* Convolve rows, then columns, with a symmetric kernel k[0..r]; edges repeat. s and o may be the same. */
static void convolve(const float *s, int w, int h, const float *k, int r, float *o, float *tmp) {
    for (int y = 0; y < h; y++)
        for (int x = 0; x < w; x++) {
            const float *p = s + y * w;
            float a = k[0] * p[x];
            for (int i = 1; i <= r; i++) a += k[i] * (p[clampi(x - i, w - 1)] + p[clampi(x + i, w - 1)]);
            tmp[y * w + x] = a;
        }
    for (int y = 0; y < h; y++) {
        for (int x = 0; x < w; x++) o[y * w + x] = k[0] * tmp[y * w + x];
        for (int i = 1; i <= r; i++) {
            const float *p = tmp + clampi(y - i, h - 1) * w, *q = tmp + clampi(y + i, h - 1) * w;
            for (int x = 0; x < w; x++) o[y * w + x] += k[i] * (p[x] + q[x]);
        }
    }
}

static void gauss(const float *s, int w, int h, float sigma, float *o, float *tmp) {
    float k[32], sum = 0;
    int r = (int)(sigma * 4 + 0.5f);
    if (r > 31) r = 31;
    for (int i = 0; i <= r; i++) {
        k[i] = expf(-(float)(i * i) / (2 * sigma * sigma));
        sum += i ? 2 * k[i] : k[i];
    }
    for (int i = 0; i <= r; i++) k[i] /= sum;
    convolve(s, w, h, k, r, o, tmp);
}

/* Average of (2r+1) x (2r+1) squares; edges repeat. s and o may be the same. */
static void box(const float *s, int w, int h, int r, float *o, float *tmp) {
    float k = 1.0f / (float)(2 * r + 1);
    for (int y = 0; y < h; y++) {
        const float *p = s + y * w;
        double a = 0;
        for (int i = -r; i <= r; i++) a += p[clampi(i, w - 1)];
        for (int x = 0; x < w; x++) {
            tmp[y * w + x] = (float)a * k;
            a += (double)p[clampi(x + r + 1, w - 1)] - (double)p[clampi(x - r, w - 1)];
        }
    }
    for (int x = 0; x < w; x++) {
        double a = 0;
        for (int i = -r; i <= r; i++) a += tmp[clampi(i, h - 1) * w + x];
        for (int y = 0; y < h; y++) {
            o[y * w + x] = (float)a * k;
            a += (double)tmp[clampi(y + r + 1, h - 1) * w + x] - (double)tmp[clampi(y - r, h - 1) * w + x];
        }
    }
}

/* Removes compression noise. The camera stores blocks of 8 x 8, each as a sum of 64 waves. This splits
 * the picture into such blocks again, on 16 grids shifted against the camera's, drops the waves weaker
 * than a limit and averages the results. Blocks that need few waves count more. The limit is higher for
 * waves that are plain horizontal or vertical lines, because the camera adds faint lines, mostly
 * horizontal ones. */
static int remove_block_noise(const float *s, int w, int h, float *o) {
    const float least = 5, least_horizontal = 12, least_vertical = 8;
    enum { P = 8 };
    int pw = w + 2 * P, ph = h + 2 * P;
    size_t pn = (size_t)pw * (size_t)ph;
    float *pad = (float *)malloc(sizeof(float) * pn);
    float *sum = (float *)calloc(pn, sizeof(float));
    float *weight = (float *)calloc(pn, sizeof(float));
    if (!pad || !sum || !weight) {
        free(pad); free(sum); free(weight);
        return -1;
    }
    for (int y = -P; y < h + P; y++)
        for (int x = -P; x < w + P; x++) {
            int yy = y < 0 ? -1 - y : y >= h ? 2 * h - 1 - y : y;
            int xx = x < 0 ? -1 - x : x >= w ? 2 * w - 1 - x : x;
            pad[(y + P) * pw + x + P] = s[yy * w + xx];
        }
    for (int shift = 0; shift < 64; shift++) {
        int sy = shift / 8, sx = shift % 8;
        if ((sy + 2 * sx) % 4 != 0) continue;
        for (int by = sy; by + 8 <= ph; by += 8)
            for (int bx = sx; bx + 8 <= pw; bx += 8) {
                const float *b = pad + by * pw + bx;
                float t[8][8] = {{0}}, c[8][8] = {{0}}, back[8][8] = {{0}};
                int kept = 0;
                for (int u = 0; u < 8; u++)
                    for (int y = 0; y < 8; y++)
                        for (int x = 0; x < 8; x++) t[u][x] += DCT_C[u][y] * b[y * pw + x];
                for (int u = 0; u < 8; u++)
                    for (int v = 0; v < 8; v++) {
                        float a = 0;
                        for (int x = 0; x < 8; x++) a += t[u][x] * DCT_C[v][x];
                        float limit = v == 0 ? least_horizontal : u == 0 ? least_vertical : least;
                        if (u + v > 0 && fabsf(a) <= limit) continue;
                        kept++;
                        for (int x = 0; x < 8; x++) c[u][x] += a * DCT_C[v][x];
                    }
                for (int y = 0; y < 8; y++)
                    for (int u = 0; u < 8; u++)
                        for (int x = 0; x < 8; x++) back[y][x] += DCT_C[u][y] * c[u][x];
                float k = 1.0f / (float)kept;
                for (int y = 0; y < 8; y++) {
                    float *so = sum + (by + y) * pw + bx, *wo = weight + (by + y) * pw + bx;
                    for (int x = 0; x < 8; x++) {
                        so[x] += back[y][x] * k;
                        wo[x] += k;
                    }
                }
            }
    }
    for (int y = 0; y < h; y++)
        for (int x = 0; x < w; x++) {
            size_t i = (size_t)(y + P) * (size_t)pw + (size_t)(x + P);
            o[y * w + x] = sum[i] / weight[i];
        }
    free(pad); free(sum); free(weight);
    return 0;
}

static void median3(const float *s, int w, int h, float *o) {
    for (int y = 0; y < h; y++)
        for (int x = 0; x < w; x++) {
            float v[9];
            int n = 0;
            for (int j = -1; j <= 1; j++)
                for (int i = -1; i <= 1; i++) {
                    float a = s[clampi(y + j, h - 1) * w + clampi(x + i, w - 1)];
                    int k = n++;
                    for (; k > 0 && v[k - 1] > a; k--) v[k] = v[k - 1];
                    v[k] = a;
                }
            o[y * w + x] = v[4];
        }
}

/* Noise filter for a colour plane that follows the edges of the brightness plane g (0..1): the clean
 * colour is a * g + b. Because a and b change slowly, they also give the colour at full size. */
static void clean_colour(float *c, const float *g, int w, int h, float *a, float *b, float *t[6]) {
    int n = w * h;
    float *mg = t[0], *mc = b, *gc = t[2], *gg = t[3], *tmp = t[5];
    median3(c, w, h, a);
    memcpy(c, a, sizeof(float) * (size_t)n);
    for (int i = 0; i < n; i++) {
        gc[i] = g[i] * c[i];
        gg[i] = g[i] * g[i];
    }
    box(g, w, h, 3, mg, tmp);
    box(c, w, h, 3, mc, tmp);
    box(gc, w, h, 3, gc, tmp);
    box(gg, w, h, 3, gg, tmp);
    for (int i = 0; i < n; i++) {
        a[i] = (gc[i] - mg[i] * mc[i]) / (gg[i] - mg[i] * mg[i] + 0.0004f);
        mc[i] -= a[i] * mg[i];
    }
    box(a, w, h, 3, a, tmp);
    box(mc, w, h, 3, mc, tmp);
    for (int i = 0; i < n; i++) c[i] = a[i] * g[i] + mc[i];
}

/* The value below which `part` of the numbers (all 0..1) lie; those from `limit` up are ignored. */
static float percentile(const float *p, int n, float part, float limit, int *used) {
    enum { BINS = 4096 };
    int hist[BINS + 1] = {0}, cnt = 0, sum = 0, b = 0;
    for (int i = 0; i < n; i++)
        if (p[i] < limit) {
            hist[(int)(p[i] * BINS)]++;
            cnt++;
        }
    if (used) *used = cnt;
    for (; b < BINS; b++) {
        sum += hist[b];
        if ((float)sum > part * (float)cnt) break;
    }
    return ((float)b + 0.5f) / BINS;
}

/* Red, green and blue (0..255, not rounded) of a colour difference. */
static void colour_rgb(float cb, float cr, float o[3]) {
    o[0] = 1.402f * cr;
    o[1] = -0.344136f * cb - 0.714136f * cr;
    o[2] = 1.772f * cb;
}

static float luma(const float c[3]) { return 0.299f * c[0] + 0.587f * c[1] + 0.114f * c[2]; }

/* Turns the decoded planes (Y still without the +128) into the finished picture, mirrored left-right
 * like decode() does. The planes are changed. Only the first `rows` rows are used to judge the picture
 * (the rest did not arrive). Returns -1 if out of memory. */
static int render_look(const look_t *k, float *Y, float *Cb, float *Cr, int W, int H, int rows,
                       uint8_t *rgba) {
    enum { STEPS = 4096 };
    int n = W * H, cw = W / 2, ch = H / 2, cn = cw * ch;
    float *mem = (float *)malloc(sizeof(float) * ((size_t)n * 6 + (size_t)cn * 12 + STEPS + 2));
    if (!mem) return -1;
    float *O = mem, *F = O + n, *S = F + n, *T = S + n;
    float *Fb = T + n, *Fr = Fb + n;    /* the colours at full size */
    float *Ys = Fr + n, *guide = Ys + cn, *t[6];
    for (int i = 0; i < 6; i++) t[i] = guide + cn * (i + 1);
    float *ab = t[5] + cn, *bb = ab + cn, *ar = bb + cn, *br = ar + cn;
    float *curve = br + cn;

    /* noise */
    for (int i = 0; i < n; i++) O[i] = Y[i] + 128.0f;
    shrink(O, W, H, 2, Ys);
    for (int i = 0; i < cn; i++) guide[i] = Ys[i] / 255;
    clean_colour(Cb, guide, cw, ch, ab, bb, t);
    clean_colour(Cr, guide, cw, ch, ar, br, t);
    if (remove_block_noise(O, W, H, F) != 0) {
        free(mem);
        return -1;
    }
    for (int y = 0; y < H; y++)
        for (int x = 0; x < W; x++) {
            int i = y * W + x;
            Fb[i] = sample2x(ab, cw, ch, x, y) * F[i] / 255 + sample2x(bb, cw, ch, x, y);
            Fr[i] = sample2x(ar, cw, ch, x, y) * F[i] / 255 + sample2x(br, cw, ch, x, y);
        }
    gauss(F, W, H, 1.1f, S, T);         /* the lens is a little soft */
    for (int i = 0; i < n; i++) F[i] += (F[i] - S[i]) * k->crisp;

    /* colour cast, judged from the middle tones */
    int m = 0, cvalid = cw * (rows / 2);
    float *mid_y = t[2], cast_b = 0, cast_r = 0, mid = 128;
    for (int i = 0; i < cvalid; i++)
        if (Ys[i] > 35 && Ys[i] < 205) {
            t[0][m] = Cb[i];
            t[1][m] = Cr[i];
            mid_y[m++] = Ys[i];
        }
    if ((float)m > 0.04f * (float)cvalid) {
        cast_b = median(t[0], m);
        cast_r = median(t[1], m);
        mid = median(mid_y, m);
        int warm = cast_b < 0 && cast_r > 0;    /* keep some of the warmth of lamps and skin */
        float share = k->wb * (warm ? 0.72f : 1.0f);
        float most = k->cap * (warm ? 0.75f : 1.0f) / fmaxf(1e-3f, hypotf(cast_b, cast_r));
        if (share > most) share = most;
        cast_b *= share;
        cast_r *= share;
    }
    /* Half of it goes with a shift and half with a gain: a shift alone tints the shadows, a gain alone
     * leaves a yellow cast. The gain is such that blown-out white (233) still reaches white in all
     * three colours. */
    float shift[3], gain[3], weakest = 1e9f;
    colour_rgb(cast_b / 2, cast_r / 2, shift);
    for (int c = 0; c < 3; c++) {
        gain[c] = 1 / (1 + shift[c] / fmaxf(mid - 17, 100));
        weakest = fminf(weakest, (216 - shift[c]) * gain[c]);
    }
    for (int c = 0; c < 3; c++) {
        gain[c] *= 216 / weakest / 215;
        shift[c] += 17;
    }

    /* black point and brightening, judged from the brightness after that; S = brightness 0..1 */
#define LEVELS(x, y, v)                                                                           \
    do {                                                                                          \
        colour_rgb(Fb[(y) * W + (x)], Fr[(y) * W + (x)], v);                                      \
        for (int c = 0; c < 3; c++)                                                               \
            v[c] = clampf((F[(y) * W + (x)] + v[c] - shift[c]) * gain[c], 0, 1);                  \
    } while (0)
    int valid = W * rows, used = 0, lit = 0;
    float v[3];
    for (int y = 0; y < rows; y++)
        for (int x = 0; x < W; x++) {
            LEVELS(x, y, v);
            S[y * W + x] = clampf(luma(v), 0, 1);
        }
    float black = fminf(percentile(S, valid, 0.005f, 2, NULL), 0.08f) * 0.8f;
    for (int i = 0; i < valid; i++) S[i] = clampf((S[i] - black) / (1 - black), 0, 1);
    float half = percentile(S, valid, 0.5f, 0.97f, &used);
    if ((float)used <= 0.08f * (float)valid) half = 0.5f;
    if (half < 0.12f) {                 /* night: judge by what is lit, not by the black around it */
        for (int i = 0; i < valid; i++) T[i] = S[i] > 0.10f ? S[i] : 2;
        float bright = percentile(T, valid, 0.5f, 0.97f, &lit);
        if ((float)lit > 0.02f * (float)valid) half = 0.35f * half + 0.65f * bright;
    }
    float gamma = clampf(logf(116 / 255.0f) / logf(fmaxf(half, 0.02f)), 0.62f, 1);
    /* a photo that already runs from deep shadow to bright sky gets no extra contrast, and its shadows
     * are kept open */
    float range = percentile(S, valid, 0.9f, 2, NULL) - percentile(S, valid, 0.1f, 2, NULL);
    float wide = smooth(range, 0.5f, 0.85f);
    float contrast = k->contrast * (1 - wide), deepen = 0.45f * (1 - 0.6f * wide);
    gamma = fminf(gamma, 1 - 0.15f * wide);
    for (int i = 0; i <= STEPS + 1; i++) {
        float a = powf(clampf(((float)i / STEPS - black) / (1 - black), 0, 1), gamma);
        a += (a * a * (3 - 2 * a) - a) * contrast;
        curve[i] = a * (1 - deepen + deepen * smooth(a, 0, 0.10f));
    }

    for (int y = 0; y < H; y++)
        for (int x = 0; x < W; x++) {
            LEVELS(x, y, v);
            for (int c = 0; c < 3; c++) {
                float p = v[c] * STEPS;
                int i = (int)p;
                v[c] = curve[i] + (curve[i + 1] - curve[i]) * (p - (float)i);
            }
            float l = luma(v);
            uint8_t *o = rgba + ((size_t)y * W + (size_t)(W - 1 - x)) * 4;
            for (int c = 0; c < 3; c++) {
                static const float light[3] = {0.03f, 0.012f, -0.02f}, dark[3] = {-0.012f, 0.004f, 0.02f};
                float a = l + (v[c] - l) * k->saturation;
                if (k->tint == 1)       /* faded black, cream highlights, slightly blue shadows */
                    a = a * 0.90f + 0.055f + light[c] * l + dark[c] * (1 - l);
                o[c] = clamp8(a * 255);
            }
            o[3] = 255;
        }
#undef LEVELS
    free(mem);
    return 0;
}

static int decode(const uint8_t *d, size_t n, uint8_t *rgba, int W, int H, float color_fix,
                  int partial, const look_t *look) {
    pthread_once(&tables_once, init_tables);
    if (!d || !rgba || W < 16 || H < 16) return -1;
    size_t i = 0;
    int fw = 0, fh = 0, intact = 0;
    if (!find_picture(d, n, &i, &fw, &fh, &intact) || fw != W || fh != H) return -1;
    i += 6; /* first marker */

    int mw = W / 16, mh = H / 16, total = mw * mh;
    int cw = W / 2, ch = H / 2;
    float *Y = (float *)calloc((size_t)W * H, sizeof(float));
    float *Cb = (float *)calloc((size_t)cw * ch, sizeof(float));
    float *Cr = (float *)calloc((size_t)cw * ch, sizeof(float));
    if (!Y || !Cb || !Cr) {
        free(Y); free(Cb); free(Cr);
        return -1;
    }
    float prev[64], blk[64], pix[64];
    memset(prev, 0, sizeof prev);
    int m = 0;
    while (m < total && is_marker(d, n, i)) {
        i += 2;
        int my = m / mw, mx = m % mw;
        for (int k = 0; k < 6; k++) {
            if (i + 1 >= n || d[i] != 0) break;
            uint8_t h = d[i + 1];
            i += 2;
            size_t s = i;
            while (i < n && d[i] != 0) i++;
            if ((h >> 6) == 3) memcpy(blk, prev, sizeof blk);
            else parse_block(h, d + s, i - s, blk);
            memcpy(prev, blk, sizeof prev);
            if (k < 4) {
                idct8(blk, Q_Y, pix);
                int oy = my * 16 + (k % 2) * 8, ox = mx * 16 + (k / 2) * 8;
                for (int y = 0; y < 8; y++)
                    for (int x = 0; x < 8; x++) Y[(oy + y) * W + ox + x] = pix[y * 8 + x];
            } else {
                idct8(blk, Q_C, pix);
                float *P = (k == 4) ? Cb : Cr;
                int oy = my * 8, ox = mx * 8;
                for (int y = 0; y < 8; y++)
                    for (int x = 0; x < 8; x++) P[(oy + y) * cw + ox + x] = pix[y * 8 + x];
            }
        }
        if (i < n && d[i] == 0) i++;
        m++;
    }
    if (m < total && !(partial && m >= total / 8)) {
        free(Y); free(Cb); free(Cr);
        return -1;
    }
    if (look) {
        int rows = m / mw * 16;
        int r = render_look(look, Y, Cb, Cr, W, H, rows > 0 ? rows : H, rgba);
        free(Y); free(Cb); free(Cr);
        return r;
    }
    float mb = 0, mr = 0;
    if (color_fix > 0) {
        mb = color_fix * median(Cb, cw * ch);
        mr = color_fix * median(Cr, cw * ch);
    }
    for (int y = 0; y < H; y++) {
        for (int x = 0; x < W; x++) {
            float yy = Y[y * W + x] + 128.0f;
            float cb = sample2x(Cb, cw, ch, x, y) - mb;
            float cr = sample2x(Cr, cw, ch, x, y) - mr;
            /* the sensor stores pictures mirrored left-right: write them back the right way round */
            uint8_t *o = rgba + ((size_t)y * W + (size_t)(W - 1 - x)) * 4;
            o[0] = clamp8(yy + 1.402f * cr);
            o[1] = clamp8(yy - 0.344136f * cb - 0.714136f * cr);
            o[2] = clamp8(yy + 1.772f * cb);
            o[3] = 255;
        }
    }
    free(Y); free(Cb); free(Cr);
    return 0;
}

int cc_decode(const uint8_t *d, size_t n, uint8_t *rgba, int W, int H, float color_fix) {
    return decode(d, n, rgba, W, H, color_fix, 0, NULL);
}

int cc_decode_partial(const uint8_t *d, size_t n, uint8_t *rgba, int W, int H, float color_fix) {
    return decode(d, n, rgba, W, H, color_fix, 1, NULL);
}

int cc_decode_look(const uint8_t *d, size_t n, uint8_t *rgba, int W, int H, int look) {
    int count = (int)(sizeof LOOKS / sizeof LOOKS[0]);
    if (look < 0 || look > count) return -1;
    return decode(d, n, rgba, W, H, 0, 1, look == CC_LOOK_UNTOUCHED ? NULL : &LOOKS[look - 1]);
}

void cc_adjust(uint8_t *p, int w, int h, float brightness, float contrast, float saturation) {
    if (fabsf(brightness) < 0.005f && fabsf(contrast - 1) < 0.005f && fabsf(saturation - 1) < 0.005f)
        return;
    float add = brightness * 255.0f;
    size_t n = (size_t)w * h;
    for (size_t i = 0; i < n; i++, p += 4) {
        float r = p[0], g = p[1], b = p[2];
        float l = 0.299f * r + 0.587f * g + 0.114f * b;
        r = l + (r - l) * saturation;
        g = l + (g - l) * saturation;
        b = l + (b - l) * saturation;
        r = (r - 128) * contrast + 128 + add;
        g = (g - 128) * contrast + 128 + add;
        b = (b - 128) * contrast + 128 + add;
        p[0] = clamp8(r);
        p[1] = clamp8(g);
        p[2] = clamp8(b);
    }
}

void cc_rotate180(uint8_t *p, int w, int h) {
    uint32_t *a = (uint32_t *)p;
    size_t n = (size_t)w * h;
    for (size_t i = 0, j = n - 1; i < j; i++, j--) {
        uint32_t t = a[i];
        a[i] = a[j];
        a[j] = t;
    }
}

void cc_mirror(uint8_t *p, int w, int h) {
    uint32_t *a = (uint32_t *)p;
    for (int y = 0; y < h; y++) {
        uint32_t *row = a + (size_t)y * w;
        for (int i = 0, j = w - 1; i < j; i++, j--) {
            uint32_t t = row[i];
            row[i] = row[j];
            row[j] = t;
        }
    }
}

/* ================================================================== USB */

#define EP_IN 0x84
#define ISO_ALT 4
#define ISO_PKT 1008
#define ISO_PACKETS 32
#define ISO_TRANSFERS 8
#define MAX_FRAME (2 * 1024 * 1024)

struct cc_dev {
    libusb_device_handle *h;
    int pid;
    volatile int gone;    /* unplugged */
    pthread_mutex_t lock; /* serialises control/bulk traffic */
    /* video */
    volatile int running;
    volatile int active;
    struct libusb_transfer *xfers[ISO_TRANSFERS];
    pthread_t event_thread;
    int event_thread_started;
    uint8_t *frame;
    size_t frame_len;
    int in_frame;
    cc_frame_cb cb;
    void *cb_ctx;
    volatile long frames;
};

static libusb_context *g_ctx;
static pthread_once_t usb_once = PTHREAD_ONCE_INIT;
static int g_init_err;
static char g_err[256];
static volatile int g_cancel;

static void set_err(const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(g_err, sizeof g_err, fmt, ap);
    va_end(ap);
}

const char *cc_last_error(void) { return g_err; }

static void usb_init(void) {
    g_init_err = libusb_init(&g_ctx);
    if (g_init_err) set_err("libusb_init: %s", libusb_error_name(g_init_err));
}

static int ensure_usb(void) {
    pthread_once(&usb_once, usb_init);
    return g_init_err == 0;
}

int cc_find(void) {
    if (!ensure_usb()) return 0;
    libusb_device **list = NULL;
    ssize_t cnt = libusb_get_device_list(g_ctx, &list);
    int found = 0;
    for (ssize_t i = 0; i < cnt; i++) {
        struct libusb_device_descriptor dd;
        if (libusb_get_device_descriptor(list[i], &dd) == 0 && dd.idVendor == CC_VID &&
            (dd.idProduct == CC_PID_PHOTO || dd.idProduct == CC_PID_VIDEO)) {
            found = dd.idProduct;
            break;
        }
    }
    if (list) libusb_free_device_list(list, 1);
    return found;
}

cc_dev *cc_open(int pid) {
    if (!ensure_usb()) return NULL;
    libusb_device_handle *h = libusb_open_device_with_vid_pid(g_ctx, CC_VID, (uint16_t)pid);
    if (!h) {
        set_err("could not open camera %04x:%04x", CC_VID, pid);
        return NULL;
    }
    int cfg = 0;
    if (libusb_get_configuration(h, &cfg) != 0 || cfg != 1) libusb_set_configuration(h, 1);
    libusb_set_auto_detach_kernel_driver(h, 1);
    int r = libusb_claim_interface(h, 0);
    if (r != 0) set_err("claim interface: %s", libusb_error_name(r)); /* not fatal on macOS */
    cc_dev *dev = (cc_dev *)calloc(1, sizeof(cc_dev));
    if (!dev) {
        libusb_close(h);
        return NULL;
    }
    dev->h = h;
    dev->pid = pid;
    pthread_mutex_init(&dev->lock, NULL);
    return dev;
}

void cc_close(cc_dev *dev) {
    if (!dev) return;
    if (dev->running || dev->active) cc_video_stop(dev);
    libusb_release_interface(dev->h, 0);
    libusb_close(dev->h);
    pthread_mutex_destroy(&dev->lock);
    free(dev->frame);
    free(dev);
}

int cc_gone(cc_dev *dev) { return dev && dev->gone; }

void cc_cancel(void) { g_cancel = 1; }

/* vendor IN request; returns bytes read or <0 */
static int vin(cc_dev *dev, uint8_t req, uint16_t val, uint16_t idx, uint8_t *buf, uint16_t len) {
    int r = libusb_control_transfer(dev->h, 0xC0, req, val, idx, buf, len, 3000);
    if (r < 0) set_err("request 0x%02x: %s", req, libusb_error_name(r));
    if (r == LIBUSB_ERROR_NO_DEVICE) dev->gone = 1;
    return r;
}

/* repeat while the camera answers "busy" (first byte 1) */
static int vin_poll(cc_dev *dev, uint8_t req, uint16_t val, uint16_t idx, uint8_t *buf, uint16_t len,
                    int tries, int sleep_ms) {
    int r = -1;
    for (int t = 0; t < tries; t++) {
        r = vin(dev, req, val, idx, buf, len);
        if (r <= 0 || buf[0] != 1 || g_cancel) return r;
        usleep((useconds_t)sleep_ms * 1000);
    }
    return r;
}

int cc_photo_count(cc_dev *dev) {
    uint8_t b[8] = {0};
    int r = -1;
    pthread_mutex_lock(&dev->lock);
    for (int t = 0; t < 3; t++) {   /* just after plugging in, the first request can fail */
        if (t > 0) usleep(200000);
        r = vin(dev, 0, 0, 0, b, 8);
        if (r >= 2 || dev->gone || g_cancel) break;
    }
    pthread_mutex_unlock(&dev->lock);
    if (r < 2) return -1;
    return b[0] | (b[1] << 8);
}

/* One try at picture n. Returns the number of bytes received (0 = none); *out is malloc'ed if > 0. */
static size_t download_once(cc_dev *dev, int n, uint8_t **out) {
    uint8_t info[8] = {0}, ready[8] = {0};
    *out = NULL;
    int r = vin_poll(dev, 1, (uint16_t)n, 1, info, 8, 200, 25);   /* image info */
    if (r < 4 || info[0] != 0) {
        if (r >= 0) set_err("image info not ready");
        return 0;
    }
    size_t size = (size_t)info[1] | ((size_t)info[2] << 8) | ((size_t)info[3] << 16);
    if (size == 0 || size > 4 * 1024 * 1024) {
        set_err("bad picture size %zu", size);
        return 0;
    }
    r = vin_poll(dev, 2, (uint16_t)n, 0, ready, 6, 200, 25);     /* data ready */
    if (r < 1 || ready[0] != 0) {
        if (r >= 0) set_err("data not ready");
        return 0;
    }
    uint8_t *buf = (uint8_t *)malloc((size + 63) / 64 * 64 + 4096);
    if (!buf) return 0;
    size_t got = 0;
    while (got < size) {
        size_t want = size - got;
        if (want > 16384) want = 16384;
        want = (want + 63) / 64 * 64;
        int actual = 0;
        r = libusb_bulk_transfer(dev->h, EP_IN, buf + got, (int)want, &actual, 5000);
        if (r == LIBUSB_ERROR_NO_DEVICE) dev->gone = 1;
        if (actual > 0) got += (size_t)actual;
        if (r != 0 && (actual <= 0 || dev->gone)) {
            set_err("bulk read: %s after %zu of %zu bytes", libusb_error_name(r), got, size);
            break;
        }
    }
    if (got == 0) {
        free(buf);
        return 0;
    }
    *out = buf;
    return got < size ? got : size;
}

/* Read and drop whatever is still waiting from an earlier transfer. */
static void drain(cc_dev *dev) {
    uint8_t junk[4096];
    for (int i = 0; i < 256; i++) {
        int actual = 0;
        int r = libusb_bulk_transfer(dev->h, EP_IN, junk, (int)sizeof junk, &actual, 150);
        if (r == LIBUSB_ERROR_NO_DEVICE) dev->gone = 1;
        if (r != 0 || actual <= 0) return;
    }
}

int cc_photo_download(cc_dev *dev, int n, uint8_t **out, size_t *len) {
    uint8_t *best = NULL;
    size_t best_len = 0;
    int best_blocks = -2, result = -1;
    *out = NULL;
    *len = 0;
    pthread_mutex_lock(&dev->lock);
    for (int t = 0; t < 3 && result != 0 && !dev->gone && !g_cancel; t++) {
        if (t > 0) {
            drain(dev);
            usleep(150000);
        }
        uint8_t *buf = NULL;
        size_t got = download_once(dev, n, &buf);
        if (got == 0) continue;
        size_t off = 0;
        int blocks = -1, total = 0;
        if (cc_locate(buf, got, &off, &blocks, &total) != 0) {
            blocks = -1;
            set_err("no picture in %zu bytes (starts %02x %02x %02x %02x)", got, buf[0],
                    got > 1 ? buf[1] : 0, got > 2 ? buf[2] : 0, got > 3 ? buf[3] : 0);
        } else if (blocks < total) {
            set_err("only %d of %d blocks arrived", blocks, total);
        }
        if (blocks > best_blocks) {
            if (off > 0) memmove(buf, buf + off, got - off);
            free(best);
            best = buf;
            best_len = got - off;
            best_blocks = blocks;
            result = blocks < 0 ? 2 : blocks < total ? 1 : 0;
        } else {
            free(buf);
        }
    }
    pthread_mutex_unlock(&dev->lock);
    *out = best;
    *len = best_len;
    return result;
}

int cc_take_picture(cc_dev *dev) {
    uint8_t b[8] = {0};
    pthread_mutex_lock(&dev->lock);
    int r = vin_poll(dev, 4, 1, 0, b, 6, 200, 100);   /* TakePicture(): repeat while busy */
    pthread_mutex_unlock(&dev->lock);
    if (r < 1) return -1;
    if (b[0] == 0) return 0;
    if (b[0] == 2 && b[1] == 1) return 1;
    return -1;
}

/* ---------------------------------------------------------------- video */

static int is_frame_start(const uint8_t *p, int n) {
    return n >= 8 && p[0] == 0 && p[6] == 0x40 && p[7] == 0x80 && (p[2] & 0xC0) == 0x80;
}

static void LIBUSB_CALL iso_cb(struct libusb_transfer *t) {
    cc_dev *dev = (cc_dev *)t->user_data;
    if (t->status == LIBUSB_TRANSFER_COMPLETED) {
        for (int i = 0; i < t->num_iso_packets; i++) {
            struct libusb_iso_packet_descriptor *pd = &t->iso_packet_desc[i];
            if (pd->status != LIBUSB_TRANSFER_COMPLETED || pd->actual_length == 0) continue;
            const uint8_t *p = libusb_get_iso_packet_buffer_simple(t, (unsigned)i);
            int len = (int)pd->actual_length;
            if (is_frame_start(p, len)) {
                if (dev->in_frame && dev->frame_len > 0) {
                    dev->frames++;
                    if (dev->cb) dev->cb(dev->frame, dev->frame_len, dev->cb_ctx);
                }
                dev->frame_len = 0;
                dev->in_frame = 1;
            }
            if (dev->in_frame) {
                if (dev->frame_len + (size_t)len > MAX_FRAME) {
                    dev->in_frame = 0;
                    dev->frame_len = 0;
                    continue;
                }
                memcpy(dev->frame + dev->frame_len, p, (size_t)len);
                dev->frame_len += (size_t)len;
            }
        }
    }
    if (t->status == LIBUSB_TRANSFER_NO_DEVICE) dev->gone = 1;
    if (dev->running && t->status != LIBUSB_TRANSFER_NO_DEVICE &&
        t->status != LIBUSB_TRANSFER_CANCELLED) {
        if (libusb_submit_transfer(t) == 0) return;
    }
    dev->active--;
}

static void *event_loop(void *arg) {
    cc_dev *dev = (cc_dev *)arg;
    while (dev->running || dev->active > 0) {
        struct timeval tv = {0, 100000};
        libusb_handle_events_timeout_completed(g_ctx, &tv, NULL);
    }
    return NULL;
}

int cc_video_start(cc_dev *dev, int width, int height, cc_frame_cb cb, void *ctx) {
    uint8_t b[8] = {0};
    if (dev->running) cc_video_stop(dev);
    if (!dev->frame) dev->frame = (uint8_t *)malloc(MAX_FRAME);
    if (!dev->frame) return -1;
    pthread_mutex_lock(&dev->lock);
    vin(dev, 0x15, 0, 0, b, 1);                       /* status */
    vin_poll(dev, 0x13, 1, 0, b, 6, 40, 50);          /* video on */
    vin_poll(dev, 0x10, 0, 0, b, 6, 40, 50);          /* stream setting */
    vin(dev, 0x12, 0, 0, b, 1);
    int r = libusb_set_interface_alt_setting(dev->h, 0, ISO_ALT);
    if (r != 0) set_err("alt setting: %s", libusb_error_name(r));
    vin_poll(dev, 0x0F, (uint16_t)width, (uint16_t)height, b, 6, 40, 50);   /* resolution */
    pthread_mutex_unlock(&dev->lock);
    if (r != 0) return -1;

    dev->cb = cb;
    dev->cb_ctx = ctx;
    dev->frame_len = 0;
    dev->in_frame = 0;
    dev->frames = 0;
    dev->running = 1;
    dev->active = 0;
    for (int i = 0; i < ISO_TRANSFERS; i++) {
        struct libusb_transfer *t = libusb_alloc_transfer(ISO_PACKETS);
        uint8_t *buf = (uint8_t *)malloc(ISO_PACKETS * ISO_PKT);
        if (!t || !buf) {
            free(buf);
            if (t) libusb_free_transfer(t);
            dev->xfers[i] = NULL;
            continue;
        }
        libusb_fill_iso_transfer(t, dev->h, EP_IN, buf, ISO_PACKETS * ISO_PKT, ISO_PACKETS, iso_cb, dev, 1000);
        libusb_set_iso_packet_lengths(t, ISO_PKT);
        t->flags = 0;
        dev->xfers[i] = t;
        if (libusb_submit_transfer(t) == 0) dev->active++;
        else set_err("submit iso transfer failed");
    }
    if (dev->active == 0) {
        dev->running = 0;
        return -1;
    }
    if (pthread_create(&dev->event_thread, NULL, event_loop, dev) == 0) dev->event_thread_started = 1;
    return 0;
}

void cc_video_stop(cc_dev *dev) {
    if (!dev) return;
    dev->running = 0;
    for (int i = 0; i < ISO_TRANSFERS; i++)
        if (dev->xfers[i]) libusb_cancel_transfer(dev->xfers[i]);
    if (dev->event_thread_started) {
        pthread_join(dev->event_thread, NULL);
        dev->event_thread_started = 0;
    }
    for (int i = 0; i < ISO_TRANSFERS; i++) {
        if (dev->xfers[i]) {
            free(dev->xfers[i]->buffer);
            libusb_free_transfer(dev->xfers[i]);
            dev->xfers[i] = NULL;
        }
    }
    dev->active = 0;
    pthread_mutex_lock(&dev->lock);
    libusb_set_interface_alt_setting(dev->h, 0, 0);
    pthread_mutex_unlock(&dev->lock);
}

long cc_video_frames(cc_dev *dev) { return dev ? dev->frames : 0; }
