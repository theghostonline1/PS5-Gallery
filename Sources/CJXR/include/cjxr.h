// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
#ifndef CJXR_H
#define CJXR_H
#include <stddef.h>
#include <stdint.h>
#include "picture.h"

/// A decoded JPEG XR picture, always four channels per pixel (the fourth is padding).
typedef struct {
    int width;
    int height;
    int bits;        ///< 8 = sRGB bytes, 16 = PQ / BT.2020 widened from the PS5's 10-bit pixels
    size_t stride;   ///< bytes per row
    size_t length;   ///< bytes in pixels
    void *pixels;    ///< malloc'd; hand it to cjxr_free
} cjxr_image;

/// Returns 0 on success, otherwise a jxrlib error code or a negative value of our own.
int cjxr_decode(const void *data, size_t length, cjxr_image *out);
void cjxr_free(void *pixels);
#endif
