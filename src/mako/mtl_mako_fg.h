/*
 * Copyright 2026 Sercan Firat, Nivogli
 * SPDX-License-Identifier: MIT
 */

#ifndef MTL_MAKO_FG_H
#define MTL_MAKO_FG_H 1

#include "mtl_types.h"

#include <stdbool.h>
#include <stdint.h>

struct mtl_mako_session;

typedef void (*mtl_mako_drawable_cb)(void *ctx, void *drawable);

bool mtl_mako_enabled(void);

/* Whether MAKO or NivoFG presented a generated frame in the last ns nanoseconds. */
bool mtl_mako_generated_within(uint64_t ns);

struct mtl_mako_session *
mtl_mako_create(mtl_device *device, uint32_t width, uint32_t height,
                uint32_t vk_format, uint32_t vk_colorspace, float pq_scale,
                uint32_t image_count);

bool mtl_mako_image_busy(struct mtl_mako_session *session, uint32_t image_index);

void mtl_mako_enqueue_present(struct mtl_mako_session *session,
                              mtl_command_queue *kk_queue,
                              mtl_texture *src_tex,
                              uint32_t image_index,
                              void *ca_metal_layer,
                              double dt_s,
                              double slice_hold_s,
                              double real_min_dur_s,
                              bool allow_fg,
                              mtl_mako_drawable_cb on_real_drawable,
                              mtl_mako_drawable_cb on_gen_drawable,
                              void *cb_ctx);

void mtl_mako_enqueue_present_ext(struct mtl_mako_session *session,
                                  void *queue_or_cmdbuf,
                                  bool is_mtl4_queue,
                                  mtl_texture *src_tex,
                                  void *keep_drawable,
                                  uint32_t image_index,
                                  void *ca_metal_layer,
                                  double dt_s,
                                  double slice_hold_s,
                                  double real_min_dur_s,
                                  bool allow_fg,
                                  mtl_mako_drawable_cb on_real_drawable,
                                  void *cb_ctx);

/* As _ext, with NivoFG's entry for this present (d3dm_fgw_take, -1 none),
 * which the session hands back to d3dm_fgwarp.m whatever happens. */
void mtl_mako_enqueue_present_nivofg(struct mtl_mako_session *session,
                                     void *queue_or_cmdbuf,
                                     bool is_mtl4_queue,
                                     mtl_texture *src_tex,
                                     uint32_t image_index,
                                     void *ca_metal_layer,
                                     double dt_s,
                                     double hz_dt_s,
                                     double real_min_dur_s,
                                     bool allow_fg,
                                     mtl_mako_drawable_cb on_real_drawable,
                                     void *cb_ctx,
                                     int fgw_entry);

void mtl_mako_destroy(struct mtl_mako_session *session);

#endif /* MTL_MAKO_FG_H */
