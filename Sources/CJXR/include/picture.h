// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
#ifndef PICTURE_H
#define PICTURE_H
#include <stdint.h>

enum { PICTURE_SRGB = 0, PICTURE_P3 = 1 };

/// The console's curve from HDR to SDR: PQ code value in, sRGB code value out (both 0...1), per BT.2020 channel.
/// Measured from screenshots the PS5 keeps in both forms.
float picture_curve(float pq);

/// 16-bit PQ BT.2020 RGBX in, 8-bit RGBX out, as the PS5 makes its own SDR copies.
void picture_sdr(const uint16_t *px, uint32_t width, uint32_t height, int primaries, uint8_t *out);
#endif
