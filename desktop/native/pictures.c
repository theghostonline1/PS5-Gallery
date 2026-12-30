// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
// What the Windows and Linux app needs from the PS5's JPEG XR screenshots, compiled to WebAssembly. One picture at a time.
#include "cjxr.h"
#include "picture.h"
#include <math.h>
#include <stdlib.h>
#include <string.h>
#define STB_IMAGE_WRITE_IMPLEMENTATION
#define STBI_WRITE_NO_STDIO
#include "stb_image_write.h"

#define API(name) __attribute__((export_name(#name)))

// Only jxrlib's encoder asks for these, and nothing here encodes JPEG XR.
char *tmpnam(char *s) { (void)s; return NULL; }
int WMPhotoTranscode(void *a, void *b, void *c) { (void)a; (void)b; (void)c; return -1; }

static cjxr_image pic;
static uint8_t *sdr, *out;
static size_t out_len, out_room;
static float map_max;

API(alloc) void *g_alloc(size_t n) { return malloc(n); }
API(dealloc) void g_dealloc(void *p) { free(p); }
API(width) uint32_t g_width(void) { return pic.width; }
API(height) uint32_t g_height(void) { return pic.height; }
API(hdr) int g_hdr(void) { return pic.bits == 16; }
API(out_ptr) uint8_t *g_out(void) { return out; }
API(out_len) size_t g_out_len(void) { return out_len; }
API(map_max) float g_map_max(void) { return map_max; }

API(close) void g_close(void) {
    if (pic.pixels) cjxr_free(pic.pixels);
    free(sdr); free(out);
    memset(&pic, 0, sizeof pic);
    sdr = out = NULL;
    out_len = out_room = 0;
}

API(open) int g_open(const void *data, size_t n) { g_close(); return cjxr_decode(data, n, &pic); }

static void put(void *ctx, void *data, int n) {
    (void)ctx;
    if (out_len + (size_t)n > out_room) {
        size_t room = (out_room ? out_room * 2 : 1 << 20) + (size_t)n;
        uint8_t *more = realloc(out, room);
        if (!more) return;
        out = more; out_room = room;
    }
    memcpy(out + out_len, data, (size_t)n);
    out_len += (size_t)n;
}

static int prepare(int primaries) {
    size_t n = (size_t)pic.width * pic.height * 4;
    if (!pic.pixels || (!sdr && !(sdr = malloc(n)))) return -1;
    if (pic.bits == 16) picture_sdr(pic.pixels, pic.width, pic.height, primaries, sdr); else memcpy(sdr, pic.pixels, n);
    return 0;
}

/// The picture as a plain JPEG. `primaries` only matters for an HDR one.
API(jpeg) int g_jpeg(int primaries, int quality) {
    if (prepare(primaries)) return -1;
    out_len = 0;
    return stbi_write_jpg_to_func(put, NULL, (int)pic.width, (int)pic.height, 4, sdr, quality) ? 0 : -2;
}

/// A small JPEG for the grid. Every pixel is the mean of the block it stands for.
API(thumb) int g_thumb(int width, int quality) {
    if (prepare(PICTURE_SRGB)) return -1;
    uint32_t w = (uint32_t)width < pic.width ? (uint32_t)width : pic.width, h = (uint32_t)((uint64_t)pic.height * w / pic.width);
    if (!h) h = 1;
    uint8_t *small = malloc((size_t)w * h * 3), *d = small;
    if (!small) return -1;
    for (uint32_t y = 0; y < h; y++) {
        uint32_t y0 = (uint32_t)((uint64_t)y * pic.height / h), y1 = (uint32_t)((uint64_t)(y + 1) * pic.height / h);
        for (uint32_t x = 0; x < w; x++) {
            uint32_t x0 = (uint32_t)((uint64_t)x * pic.width / w), x1 = (uint32_t)((uint64_t)(x + 1) * pic.width / w), s[3] = {0}, n = 0;
            for (uint32_t j = y0; j < y1; j++)
                for (uint32_t i = x0; i < x1; i++, n++) { const uint8_t *p = sdr + ((size_t)j * pic.width + i) * 4; s[0] += p[0]; s[1] += p[1]; s[2] += p[2]; }
            for (int c = 0; c < 3; c++) *d++ = (uint8_t)((s[c] + n / 2) / n);
        }
    }
    out_len = 0;
    int ok = stbi_write_jpg_to_func(put, NULL, (int)w, (int)h, 3, small, quality);
    free(small);
    return ok ? 0 : -2;
}

#define OFFSET (1.0f / 64)
#define WHITE 250.0f     // the console's own SDR copies put white here, so everything below the highlights stays as it is

/// After jpeg(): how much brighter than that JPEG each spot really is, as a half-size grey JPEG. 0 when nothing is.
API(gain_map) int g_gain_map(int primaries, int quality) {
    map_max = 0;
    if (!pic.pixels || !sdr || pic.bits != 16) return 0;
    static const float luma[2][3] = {{0.2126f, 0.7152f, 0.0722f}, {0.2290f, 0.6917f, 0.0793f}};
    const float *l = luma[primaries == PICTURE_P3];
    float light[1024], code[256];
    for (int i = 0; i < 1024; i++) {
        float p = powf((float)i / 1023, 1 / 78.84375f);
        light[i] = 10000 / WHITE * powf(fmaxf(p - 0.8359375f, 0) / (18.8515625f - 18.6875f * p), 1 / 0.1593017578125f);
    }
    for (int i = 0; i < 256; i++) { float v = (float)i / 255; code[i] = v <= 0.04045f ? v / 12.92f : powf((v + 0.055f) / 1.055f, 2.4f); }
    uint32_t w = pic.width / 2, h = pic.height / 2;
    float *gain = malloc((size_t)w * h * sizeof(float));
    uint8_t *grey = malloc((size_t)w * h);
    if (!gain || !grey) { free(gain); free(grey); return -1; }
    const uint16_t *px = pic.pixels;
    for (uint32_t y = 0; y < h; y++) for (uint32_t x = 0; x < w; x++) {
        float a = 0, b = 0;
        for (int k = 0; k < 4; k++) {
            size_t i = ((size_t)(y * 2 + (uint32_t)(k >> 1)) * pic.width + x * 2 + (uint32_t)(k & 1)) * 4;
            a += 0.2627f * light[px[i] >> 6] + 0.6780f * light[px[i + 1] >> 6] + 0.0593f * light[px[i + 2] >> 6];
            b += l[0] * code[sdr[i]] + l[1] * code[sdr[i + 1]] + l[2] * code[sdr[i + 2]];
        }
        float g = log2f((a / 4 + OFFSET) / (b / 4 + OFFSET));
        gain[(size_t)y * w + x] = g;
        if (g > map_max) map_max = g;
    }
    int made = 0;
    if (map_max > 0.07f) {
        for (size_t i = 0; i < (size_t)w * h; i++) { float v = gain[i] / map_max; grey[i] = (uint8_t)(v <= 0 ? 0 : v * 255 + 0.5f); }
        out_len = 0;
        made = stbi_write_jpg_to_func(put, NULL, (int)w, (int)h, 1, grey, quality) ? 1 : -2;
    }
    free(gain); free(grey);
    return made;
}
