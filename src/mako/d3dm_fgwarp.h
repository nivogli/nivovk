/*
 * NivoFG 2x on D3DMetal (panel fg_engine=warp)
 * Copyright 2026 Sercan Firat, Nivogli · SPDX-License-Identifier: Apache-2.0
 *
 * The game's depth and motion are copied at its Metal 4 MetalFX upscale; the
 * MAKO presenter's worker then runs NivoFG's warp between the last two real
 * frames and presents the generated frame before the real one.
 */
#ifndef D3DM_FGWARP_H
#define D3DM_FGWARP_H 1

#import <Metal/Metal.h>
#include <stdbool.h>
#include <stdint.h>

/* Game threads. */
void d3dm_fgw_set_active(bool on);              /* once a frame, from the ctrl file */
void d3dm_fgw_upscale(id scaler, id cmdbuf);    /* after the upscale is encoded */
void d3dm_fgw_commit(id queue, id const *cbs, NSUInteger n); /* after a Metal 4 commit */
int d3dm_fgw_take(void);                        /* at a present: its upscale, or -1 */

/* The presenter's worker. */
struct d3dm_fgw_out {
   id<MTLTexture> gen;  /* nil: present the real frame only */
   id<MTLTexture> real;
   id<MTLSharedEvent> gen_ev, real_ev;   /* wait for gen_val, real_val */
   uint64_t gen_val, real_val;
   id<MTLSharedEvent> gen_free, real_free; /* signal once read */
   uint64_t gen_free_val, real_free_val;
};
/* For entry (d3dm_fgw_take's result) and the presented image src, ready at
 * kk_ev >= kk_val: copies src, signals img_ev = img_val once src was read, and
 * says what to present. false: nothing was done, present src as usual. */
bool d3dm_fgw_frame(int entry, id<MTLTexture> src, id<MTLSharedEvent> kk_ev, uint64_t kk_val,
                    id<MTLSharedEvent> img_ev, uint64_t img_val, struct d3dm_fgw_out *o);
void d3dm_fgw_drop(int entry);

#endif
