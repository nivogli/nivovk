/*
 * Copyright 2026 Sercan Firat, Nivogli
 * SPDX-License-Identifier: MIT
 */

/* Our own 2x frame generation (fg_engine=warp), on the frame generation queue
 * in place of MetalFX: the kernels of mtl_fgwarp_msl.h, encoded as fgoff runs
 * them. reports/claude-fg2x-step6-design.md. */

#ifndef MTL_FGWARP_H
#define MTL_FGWARP_H 1

#include "mtl_metalfx.h"
#include "mtl_types.h"

#include <stdbool.h>

struct mtl_fgwarp;

/* Compiles the kernels. NULL, logged, if they can't be made. */
struct mtl_fgwarp *mtl_fgwarp_create(mtl_device *device, mtl_compiler *compiler,
                                     unsigned runs);

enum mtl_fgwarp_check {
   MTL_FGWARP_SKIP,    /* this frame can't be warped */
   MTL_FGWARP_READY,
   MTL_FGWARP_REALLOC, /* the work memory has to be remade for these sizes */
};
enum mtl_fgwarp_check mtl_fgwarp_check(struct mtl_fgwarp *warp,
                                       const struct mtl_metalfx_interp_params *p);

/* Remakes the work memory for p, in residency (committed). The runs that used
 * the old memory have to be finished. If it fails, check skips these sizes
 * until they change. */
bool mtl_fgwarp_alloc(struct mtl_fgwarp *warp,
                      const struct mtl_metalfx_interp_params *p,
                      mtl_residency_set *residency);

/* Encodes the passes into cmd (an MTL4CommandBuffer) with the constants of
 * run, which the GPU has to be done with. */
void mtl_fgwarp_encode(struct mtl_fgwarp *warp, void *cmd, unsigned run,
                       const struct mtl_metalfx_interp_params *p);

/* The GPU has to be done with it. */
void mtl_fgwarp_destroy(struct mtl_fgwarp *warp, mtl_residency_set *residency);

#endif /* MTL_FGWARP_H */
