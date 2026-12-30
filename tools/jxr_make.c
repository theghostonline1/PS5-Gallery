// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
// jxr_make WIDTH HEIGHT hdr|sdr IN.raw OUT.jxr : writes a JPEG XR like the PS5's, from 10:10:10 (R on top) or 24-bit BGR pixels.
#include <JXRGlue.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int main(int argc, char **argv) {
    if (argc != 6) return 2;
    int w = atoi(argv[1]), h = atoi(argv[2]), hdr = !strcmp(argv[3], "hdr"), stride = w * (hdr ? 4 : 3), rc = 1;
    unsigned char *px = malloc((size_t)stride * h);
    FILE *f = fopen(argv[4], "rb");
    if (!px || !f || fread(px, 1, (size_t)stride * h, f) != (size_t)stride * h) return 3;
    fclose(f);
    PKFactory *files = NULL; PKCodecFactory *codecs = NULL; struct WMPStream *out = NULL; PKImageEncode *enc = NULL;
    CWMIStrCodecParam p; memset(&p, 0, sizeof p);
    p.bVerbose = FALSE; p.cfColorFormat = YUV_444; p.bdBitDepth = BD_LONG; p.bfBitstreamFormat = SPATIAL; p.bProgressiveMode = FALSE;
    p.olOverlap = OL_ONE; p.cNumOfSliceMinus1H = p.cNumOfSliceMinus1V = 0; p.sbSubband = SB_ALL; p.uAlphaMode = 0; p.uiDefaultQPIndex = 30;
    PKPixelFormatGUID fmt = hdr ? GUID_PKPixelFormat32bppRGB101010 : GUID_PKPixelFormat24bppBGR;
    if (PKCreateFactory(&files, PK_SDK_VERSION) < 0 || files->CreateStreamFromFilename(&out, argv[5], "wb") < 0) goto done;
    if (PKCreateCodecFactory(&codecs, WMP_SDK_VERSION) < 0 || codecs->CreateCodec(&IID_PKImageWmpEncode, (void **)&enc) < 0) goto done;
    if (enc->Initialize(enc, out, &p, sizeof p) < 0 || enc->SetPixelFormat(enc, fmt) < 0 || enc->SetSize(enc, w, h) < 0 || enc->SetResolution(enc, 96, 96) < 0) goto done;
    enc->WMP.wmiSCP.uiDefaultQPIndex = 30;
    if (enc->WritePixels(enc, (U32)h, px, (U32)stride) < 0) goto done;
    rc = 0;
done:
    if (enc) enc->Release(&enc);
    if (files) files->Release(&files);
    return rc;
}
