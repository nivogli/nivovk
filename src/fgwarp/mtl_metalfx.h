/*
 * Copyright 2026 Sercan Firat, Nivogli
 * SPDX-License-Identifier: MIT
 */

#ifndef MTL_METALFX_H
#define MTL_METALFX_H 1

#include "mtl_types.h"

#include <stdbool.h>
#include <stdint.h>

struct mtl_metalfx_cache;

struct mtl_metalfx_params {
   mtl_texture *color;
   mtl_texture *depth;
   mtl_texture *motion;
   mtl_texture *output;
   uint32_t content_width, content_height;
   uint32_t out_width, out_height;
   float jitter_x, jitter_y;
   float motion_scale_x, motion_scale_y;
   float pre_exposure;
   bool reset;
   bool depth_reversed;
};

/* Encodes a MetalFX temporal scale into cmd_buf. *cache holds keyed scalers
 * (never released during encode, destroyed on device teardown). Returns false
 * and encodes nothing if MetalFX can't take these textures. */
bool mtl_metalfx_temporal_encode(struct mtl_metalfx_cache **cache,
                                 mtl_device *device, mtl_compiler *compiler,
                                 mtl_command_buffer *cmd_buf, mtl_fence *fence,
                                 const struct mtl_metalfx_params *params,
                                 unsigned encode_number, bool verbose);

void mtl_metalfx_cache_destroy(struct mtl_metalfx_cache **cache);

enum mtl_fg_engine {
   MTL_FG_ENGINE_METALFX,
   MTL_FG_ENGINE_WARP, /* our own, mtl_fgwarp.h */
};

struct mtl_metalfx_interp_params {
   mtl_texture *color;
   mtl_texture *prev_color;
   mtl_texture *depth;
   mtl_texture *prev_depth; /* prev_color's depth, for the warp; may be NULL */
   mtl_texture *motion;
   mtl_texture *output;
   uint32_t content_width, content_height;
   float jitter_x, jitter_y;
   float motion_scale_x, motion_scale_y;
   float delta_time, near_plane, far_plane, fov, aspect;
   bool depth_reversed;
   bool reset;
   /* Set by the presenter. The warp uses color, prev_color, depth, prev_depth,
    * motion, output, motion_scale and depth_reversed only. */
   enum mtl_fg_engine engine;
   /* The scale's output is smaller than the image (Enshrouded scales the
    * upscaled image again when it draws the HUD). Only the warp, which reads
    * motion in render pixels, can generate such a frame. */
   bool warp_only;
   /* The colour has the HUD on it (no HUD pass): the warp keeps still pixels
    * where they are. */
   bool hud_in_color;
   /* The moment the warp draws: 0 prev_color, 1 color. The presenter sets it. */
   float time;
   /* Another frame of the pair the last run made one of (the warp only): the
    * depth and motion it prepared are used again and the HUD history, which
    * follows pairs, stays as it is. */
   bool same_pair;
   /* MetalFX keeps the HUD still itself, from ui: color with the HUD on it. The
    * presenter sets ui, which is NULL otherwise. */
   bool ui_composited;
   mtl_texture *ui;
   /* MESA_KK_FG_CAPTURE: where the generated output is copied once it is
    * made, rows of capture_width pixels without padding, or NULL. */
   mtl_buffer *capture;
   size_t capture_offset_B, capture_stride_B;
   uint32_t capture_width, capture_height;
};

/* The frame interpolator (MESA_KK_MFX_INTERP=1). *interp is the caller's cache:
 * created on first use, rebuilt when a size or format changes. Returns false if
 * it can't be made or can't take these textures; *fresh says a new one was made
 * and history is gone. ui may be NULL. *color_usage and *output_usage are what
 * the caller's own textures need. */
bool mtl_metalfx_interp_prepare(void **interp, mtl_device *device,
                                mtl_compiler *compiler, mtl_texture *output,
                                mtl_texture *depth, mtl_texture *motion,
                                mtl_texture *ui, bool *fresh,
                                uint64_t *color_usage, uint64_t *output_usage);
void mtl_metalfx_interp_encode(void *interp, mtl_device *device,
                               mtl_command_buffer *cmd_buf, mtl_fence *fence,
                               const struct mtl_metalfx_interp_params *params);
void mtl_metalfx_interp_destroy(void **interp, mtl_device *device);

/* A private texture of the format and size of like, for the interpolator's own
 * images. The caller makes it resident. */
bool mtl_metalfx_texture_matches(mtl_texture *texture, mtl_texture *like,
                                 uint64_t usage);
mtl_texture *mtl_metalfx_new_texture_like(mtl_device *device, mtl_texture *like,
                                          uint64_t usage);

/* MetalFX generation on the finished image (kk_cmd_mfxfg_*). A private texture
 * of like's size: like's own format, or with unorm set the non-sRGB one. */
mtl_texture *mtl_mfxfg_new_texture(mtl_device *device, mtl_texture *like,
                                   bool unorm);
/* The texture as its gamma-encoded values, retained. */
mtl_texture *mtl_mfxfg_unorm_view(mtl_texture *texture);

/* Runs frame interpolation (MetalFX or our warp) on a Metal 4 queue of its own, so it can
 * overlap the game's work. The textures have to be in the residency set. Safe
 * to call from any thread. */
struct mtl_mfxfg_queue;
struct mtl_mfxfg_queue *mtl_mfxfg_queue_create(mtl_device *device,
                                               mtl_compiler *compiler,
                                               mtl_residency_set *residency);
/* Interpolates once wait_event reaches wait_value. Returns the value the done
 * event gets when it has finished, or 0 if nothing was committed. A serial that
 * doesn't follow the last one resets MetalFX's history. */
uint64_t mtl_mfxfg_queue_run(struct mtl_mfxfg_queue *queue,
                             const struct mtl_metalfx_interp_params *params,
                             uint64_t serial, mtl_event *wait_event,
                             uint64_t wait_value);
mtl_event *mtl_mfxfg_queue_done_event(struct mtl_mfxfg_queue *queue);
/* MetalFX can't interpolate these textures, so every later run fails too.
 * The warp failing doesn't set it: then only the warp's runs fail. */
bool mtl_mfxfg_queue_failed(struct mtl_mfxfg_queue *queue);
/* Warp runs that couldn't be made since the last call. */
unsigned mtl_mfxfg_queue_take_warp_skips(struct mtl_mfxfg_queue *queue);
/* Mean time from GPU start to end of the runs since the last call. */
double mtl_mfxfg_queue_take_ms(struct mtl_mfxfg_queue *queue);
/* Waits for the runs in flight. */
void mtl_mfxfg_queue_destroy(struct mtl_mfxfg_queue *queue);

/* Presents a drawable whose work the queue already committed and signalled. */
void mtl_metalfx_present_drawable(void *drawable);

#endif /* MTL_METALFX_H */
