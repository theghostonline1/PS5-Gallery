// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
// HDR to SDR the way the PS5 does it.
#include "picture.h"
#include <math.h>
#include <stddef.h>

static const float curve[65] = {
    0.00000f, 0.00662f, 0.01363f, 0.02099f, 0.02867f, 0.03674f, 0.04531f, 0.05448f, 0.06432f, 0.07484f, 0.08611f, 0.09832f, 0.11137f,
    0.12509f, 0.13954f, 0.15486f, 0.17120f, 0.18870f, 0.20745f, 0.22745f, 0.24888f, 0.27192f, 0.29632f, 0.32190f, 0.34891f, 0.37748f,
    0.40773f, 0.43999f, 0.47409f, 0.50977f, 0.54763f, 0.58726f, 0.62770f, 0.66931f, 0.71197f, 0.75401f, 0.79834f, 0.84550f, 0.88084f,
    0.89469f, 0.90191f, 0.90776f, 0.91530f, 0.92407f, 0.93316f, 0.94209f, 0.95215f, 0.96321f, 0.97416f, 0.98386f, 0.99120f, 0.99505f,
    0.99590f, 0.99660f, 0.99722f, 0.99777f, 0.99826f, 0.99868f, 0.99904f, 0.99934f, 0.99958f, 0.99977f, 0.99990f, 0.99997f, 1.00000f,
};

static const float from2020[2][9] = {
    { 1.660491f, -0.587641f, -0.072850f, -0.124550f, 1.132900f, -0.008349f, -0.018151f, -0.100579f, 1.118730f },   // sRGB
    { 1.343578f, -0.282180f, -0.061399f, -0.065297f, 1.075788f, -0.010490f, 0.002822f, -0.019598f, 1.016777f },    // Display P3
};

float picture_curve(float pq) {
    if (!(pq > 0)) return 0;
    if (pq >= 1) return 1;
    float x = pq * 64;
    int i = (int)x;
    return curve[i] + (curve[i + 1] - curve[i]) * (x - (float)i);
}

static float to_linear(float v) { return v <= 0.04045f ? v / 12.92f : powf((v + 0.055f) / 1.055f, 2.4f); }
static float to_code(float l) { return l <= 0.0031308f ? l * 12.92f : 1.055f * powf(l, 1 / 2.4f) - 0.055f; }

void picture_sdr(const uint16_t *px, uint32_t width, uint32_t height, int primaries, uint8_t *out) {
    float linear[1024];
    uint8_t code[4097];                                  // indexed by the square root, which spreads the dark end out
    const float *m = from2020[primaries == PICTURE_P3];
    for (int i = 0; i < 1024; i++) linear[i] = to_linear(picture_curve((float)i / 1023));
    for (int i = 0; i <= 4096; i++) { float r = (float)i / 4096; code[i] = (uint8_t)(to_code(r * r) * 255 + 0.5f); }
    for (size_t n = (size_t)width * height; n; n--, px += 4, out += 4) {
        float r = linear[px[0] >> 6], g = linear[px[1] >> 6], b = linear[px[2] >> 6];
        for (int c = 0; c < 3; c++) {
            float v = m[c * 3] * r + m[c * 3 + 1] * g + m[c * 3 + 2] * b;
            out[c] = code[v <= 0 ? 0 : v >= 1 ? 4096 : (int)(sqrtf(v) * 4096 + 0.5f)];
        }
        out[3] = 255;
    }
}
