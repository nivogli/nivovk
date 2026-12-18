/*
 * NivoVK D3DMetal frame-generation probe (NIVOVK_FG_PROBE=1)
 * Copyright 2026 Sercan Firat, Nivogli · SPDX-License-Identifier: Apache-2.0
 */
#pragma once

#import <Metal/Metal.h>
#include <stdbool.h>

void d3dm_probe_init(void);
bool d3dm_probe_on(void);
/* scaler: an MTLFXTemporalScalerBase; fsr4: FSR 4 replaced Apple's scale. */
void d3dm_probe_upscale(id scaler, bool mtl4, bool fsr4);
/* proxy: NivoVK's offscreen drawable (MAKO path) rather than the layer's own. */
void d3dm_probe_present(id<MTLTexture> tex, bool mtl4, bool proxy);

/* NIVOVK_FG_CAPTURE=<dir> (d3dm_fg_cap.m): clips for fgoff. cmdbuf is the
 * game's MTL4CommandBuffer the upscale was encoded into; queue the
 * MTL4CommandQueue the drawable is presented on. */
void d3dm_cap_init(void);
void d3dm_cap_upscale(id scaler, id cmdbuf);
void d3dm_cap_present(id queue, id<MTLDrawable> drawable);
