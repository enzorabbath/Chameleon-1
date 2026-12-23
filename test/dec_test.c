#include "../core/chameleon_core.h"
#include <stdio.h>
#include <stdlib.h>
int main(int argc, char **argv) {
    // usage: dec_test in.raw out.rgba [offset len]
    FILE *f = fopen(argv[1], "rb"); fseek(f, 0, SEEK_END); long n = ftell(f); fseek(f, 0, SEEK_SET);
    unsigned char *d = malloc(n); fread(d, 1, n, f); fclose(f);
    long off = argc > 3 ? atol(argv[3]) : 0, len = argc > 4 ? atol(argv[4]) : n;
    int w, h;
    if (cc_frame_size(d + off, len, &w, &h)) { printf("size fail\n"); return 1; }
    unsigned char *o = malloc((size_t)w * h * 4);
    int r = cc_decode(d + off, len, o, w, h, 0.7f);
    printf("%d %d %d\n", w, h, r);
    FILE *g = fopen(argv[2], "wb"); fwrite(o, 1, (size_t)w * h * 4, g); fclose(g);
    return r;
}
