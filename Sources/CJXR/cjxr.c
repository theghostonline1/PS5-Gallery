// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
// Small front for jxrlib: memory in, 4-channel pixels out.
#include "cjxr.h"
#include <stdlib.h>
#include <string.h>
#include <JXRGlue.h>

enum { BAD_INPUT = -1000, BAD_FORMAT = -1001, NO_MEMORY = -1002 };

static uint16_t widen10(uint32_t v) { v &= 1023; return (uint16_t)((v << 6) | (v >> 4)); }

int cjxr_decode(const void *data, size_t length, cjxr_image *out) {
    memset(out, 0, sizeof *out);
    if (!data || length < 64 || memcmp(data, "II\xBC", 3) != 0) return BAD_INPUT;

    PKFactory *factory = NULL;
    struct WMPStream *stream = NULL;
    PKImageDecode *dec = NULL;
    U8 *raw = NULL;
    void *px = NULL;
    int rc;

    if ((rc = (int)PKCreateFactory(&factory, PK_SDK_VERSION)) < 0) goto done;
    if ((rc = (int)factory->CreateStreamFromMemory(&stream, (void *)data, length)) < 0) goto done;
    if ((rc = (int)PKCodecFactory_CreateCodec(&IID_PKImageWmpDecode, (void **)&dec)) < 0) goto done;
    if ((rc = (int)dec->Initialize(dec, stream)) < 0) goto done;

    PKPixelFormatGUID fmt;
    I32 w = 0, h = 0;
    if ((rc = (int)dec->GetPixelFormat(dec, &fmt)) < 0) goto done;
    if ((rc = (int)dec->GetSize(dec, &w, &h)) < 0) goto done;
    if (w <= 0 || h <= 0 || w > 16384 || h > 16384) { rc = BAD_INPUT; goto done; }

    int hdr = 0, bpp = 0, r = 0, b = 2;
    if (IsEqualGUID(&fmt, &GUID_PKPixelFormat32bppRGB101010)) { hdr = 1; bpp = 4; }
    else if (IsEqualGUID(&fmt, &GUID_PKPixelFormat24bppRGB)) { bpp = 3; }
    else if (IsEqualGUID(&fmt, &GUID_PKPixelFormat24bppBGR)) { bpp = 3; r = 2; b = 0; }
    else if (IsEqualGUID(&fmt, &GUID_PKPixelFormat32bppRGBA)) { bpp = 4; }
    else if (IsEqualGUID(&fmt, &GUID_PKPixelFormat32bppBGRA) ||
             IsEqualGUID(&fmt, &GUID_PKPixelFormat32bppBGR)) { bpp = 4; r = 2; b = 0; }
    else { rc = BAD_FORMAT; goto done; }

    // jxrlib writes whole macroblocks, so the row and the row count are rounded up.
    size_t stride = (((size_t)w + 15) & ~(size_t)15) * 4;
    size_t rows = ((size_t)h + 15) & ~(size_t)15;
    raw = calloc(rows, stride);
    if (!raw) { rc = NO_MEMORY; goto done; }

    PKRect rect = {0, 0, w, h};
    if ((rc = (int)dec->Copy(dec, &rect, raw, (U32)stride)) < 0) goto done;

    size_t outStride = (size_t)w * (hdr ? 8 : 4);
    px = malloc(outStride * (size_t)h);
    if (!px) { rc = NO_MEMORY; goto done; }

    for (I32 y = 0; y < h; y++) {
        const U8 *s = raw + (size_t)y * stride;
        if (hdr) {
            uint16_t *d = (uint16_t *)((U8 *)px + (size_t)y * outStride);
            for (I32 x = 0; x < w; x++, d += 4) {
                uint32_t v;
                memcpy(&v, s + x * 4, 4);
                d[0] = widen10(v >> 20); d[1] = widen10(v >> 10); d[2] = widen10(v); d[3] = 0xFFFF;
            }
        } else {
            U8 *d = (U8 *)px + (size_t)y * outStride;
            for (I32 x = 0; x < w; x++, d += 4, s += bpp) {
                d[0] = s[r]; d[1] = s[1]; d[2] = s[b]; d[3] = 255;
            }
        }
    }

    out->width = w; out->height = h; out->bits = hdr ? 16 : 8;
    out->stride = outStride; out->length = outStride * (size_t)h; out->pixels = px;
    px = NULL;
    rc = 0;

done:
    free(px);
    free(raw);
    if (dec) dec->Release(&dec);
    if (stream) stream->Close(&stream);                // the decoder never owns a stream we made ourselves
    if (factory) factory->Release(&factory);
    return rc;
}

void cjxr_free(void *pixels) { free(pixels); }
