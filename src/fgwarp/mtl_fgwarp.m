/*
 * Copyright 2026 Sercan Firat, Nivogli
 * SPDX-License-Identifier: MIT
 */

#include "mtl_fgwarp.h"
#include "mtl_fgwarp_msl.h"

#include "util/log.h"
#include "util/macros.h"

#include <Metal/MTL4ArgumentTable.h>
#include <Metal/MTL4CommandBuffer.h>
#include <Metal/MTL4ComputeCommandEncoder.h>
#include <Metal/MTL4ComputePipeline.h>
#include <Metal/MTL4LibraryFunctionDescriptor.h>
#include <Metal/Metal.h>

#include <stdlib.h>
#include <string.h>

enum {
   K_CLEAR,
   K_DILATE,
   K_SPLAT,
   K_SPLAT2,
   K_FILL,
   K_RESOLVE,
   K_FXMIX,
   K_MASK,
   K_COUNT,
};

static const char *const fgwarp_names[K_COUNT] = {
   "wclear", "wdilate", "wsplat", "wsplat2", "wfill", "wresolve", "wfxmix",
   "wmask",
};

/* Each run's constants in wp, apart by more than the 256 B constant alignment. */
#define FGWARP_WP_STRIDE 256

struct mtl_fgwarp {
   id<MTLComputePipelineState> pso[K_COUNT];
   /* wdilate and wresolve for R32Float depth (FGWARP_COLOR_DEPTH) */
   id<MTLComputePipelineState> pso_cd[K_COUNT];
   id<MTL4ArgumentTable> table;
   id<MTLDevice> dev;
   id<MTLBuffer> wp; /* shared, one per run */
   unsigned runs;

   /* Work memory, for these sizes */
   uint32_t w, h, W, H;
   MTLPixelFormat out_fmt;
   id<MTLBuffer> key, dil, ip;
   id<MTLTexture> tmp, fxm;
   /* HUD mask (6d): per pixel which of the last 8 pairs were still (two,
    * wresolve reads hs[hcur] and writes the other), 8x8 blocks with a HUD
    * pixel, and those widened */
   id<MTLTexture> hs[2], bc, mk;
   unsigned hcur;
   bool hist_ok; /* hs[hcur] and mk hold the pairs before this one */

   bool warned_format;
   /* The sizes the work memory couldn't be made for: skipped until they change */
   uint32_t fail_w, fail_h, fail_W, fail_H;
};

/* wresolve writes tmp and wfxmix the output only with the soft block blend. */
_Static_assert(MTL_FGWARP_FX >= 2, "the encode needs wfxmix");

static id<MTLComputePipelineState>
fgwarp_pso(id<MTL4Compiler> comp, id<MTLLibrary> lib, unsigned k)
{
   NSError *err = nil;
   MTL4LibraryFunctionDescriptor *fn =
      [[MTL4LibraryFunctionDescriptor new] autorelease];
   fn.name = @(fgwarp_names[k]);
   fn.library = lib;
   MTL4ComputePipelineDescriptor *desc =
      [[MTL4ComputePipelineDescriptor new] autorelease];
   desc.computeFunctionDescriptor = fn;
   desc.maxTotalThreadsPerThreadgroup = 256;
   id<MTLComputePipelineState> pso =
      [comp newComputePipelineStateWithDescriptor:desc
                              compilerTaskOptions:nil
                                            error:&err];
   if (!pso || pso.maxTotalThreadsPerThreadgroup < 256) {
      mesa_logw("frame generation warp: %s: %s", fgwarp_names[k],
                pso ? "groups under 256 threads"
                    : err.localizedDescription.UTF8String);
      [pso release];
      return nil;
   }
   return pso;
}

struct mtl_fgwarp *
mtl_fgwarp_create(mtl_device *device, mtl_compiler *compiler, unsigned runs)
{
   @autoreleasepool {
      id<MTLDevice> dev = (id<MTLDevice>)device;
      id<MTL4Compiler> comp = (id<MTL4Compiler>)compiler;
      struct mtl_fgwarp *warp = calloc(1, sizeof(*warp));
      if (!warp)
         return NULL;
      warp->dev = [dev retain];
      warp->runs = runs;

      NSError *err = nil;
      MTLCompileOptions *cd_opts = [[MTLCompileOptions new] autorelease];
      cd_opts.preprocessorMacros = @{@"FGWARP_COLOR_DEPTH" : @1};
      id<MTLLibrary> lib =
         [dev newLibraryWithSource:@(mtl_fgwarp_msl) options:nil error:&err];
      id<MTLLibrary> lib_cd =
         lib ? [dev newLibraryWithSource:@(mtl_fgwarp_msl)
                                 options:cd_opts
                                   error:&err]
             : nil;
      if (!lib || !lib_cd) {
         mesa_logw("frame generation warp: %s",
                   err.localizedDescription.UTF8String);
         [lib release];
         mtl_fgwarp_destroy(warp, NULL);
         return NULL;
      }
      bool ok = true;
      for (unsigned k = 0; k < K_COUNT && ok; k++)
         ok = (warp->pso[k] = fgwarp_pso(comp, lib, k)) != nil;
      if (ok)
         ok = (warp->pso_cd[K_DILATE] = fgwarp_pso(comp, lib_cd, K_DILATE)) &&
              (warp->pso_cd[K_RESOLVE] = fgwarp_pso(comp, lib_cd, K_RESOLVE));
      [lib release];
      [lib_cd release];
      if (!ok) {
         mtl_fgwarp_destroy(warp, NULL);
         return NULL;
      }

      MTL4ArgumentTableDescriptor *td = [[MTL4ArgumentTableDescriptor new] autorelease];
      td.maxBufferBindCount = 5;
      td.maxTextureBindCount = 10;
      warp->table = [dev newArgumentTableWithDescriptor:td error:&err];
      warp->wp = [dev newBufferWithLength:FGWARP_WP_STRIDE * runs
                                  options:MTLResourceStorageModeShared];
      if (!warp->table || !warp->wp) {
         mesa_logw("frame generation warp: no argument table or constants");
         mtl_fgwarp_destroy(warp, NULL);
         return NULL;
      }
      return warp;
   }
}

static bool
fgwarp_depth_format(MTLPixelFormat f)
{
   return f == MTLPixelFormatDepth32Float ||
          f == MTLPixelFormatDepth32Float_Stencil8 ||
          f == MTLPixelFormatDepth16Unorm || f == MTLPixelFormatR32Float;
}

static bool
fgwarp_motion_format(MTLPixelFormat f)
{
   return f == MTLPixelFormatRG16Float || f == MTLPixelFormatRG32Float;
}

enum mtl_fgwarp_check
mtl_fgwarp_check(struct mtl_fgwarp *warp,
                 const struct mtl_metalfx_interp_params *p)
{
   id<MTLTexture> color = (id<MTLTexture>)p->color;
   id<MTLTexture> prev = (id<MTLTexture>)p->prev_color;
   id<MTLTexture> out = (id<MTLTexture>)p->output;
   id<MTLTexture> depth = (id<MTLTexture>)p->depth;
   id<MTLTexture> pdepth = (id<MTLTexture>)p->prev_depth;
   id<MTLTexture> motion = (id<MTLTexture>)p->motion;

   if (!color || !prev || !out || !depth || !pdepth || !motion)
      return MTL_FGWARP_SKIP;
   /* The last frame's depth from before a size change. */
   const bool mv_matches =
      (motion.width == depth.width && motion.height == depth.height) ||
      (motion.width == out.width && motion.height == out.height);
   if (pdepth.width != depth.width || pdepth.height != depth.height ||
       pdepth.pixelFormat != depth.pixelFormat ||
       !mv_matches ||
       color.width != out.width || color.height != out.height ||
       prev.width != out.width || prev.height != out.height ||
       depth.width > out.width || depth.height > out.height)
      return MTL_FGWARP_SKIP;
   /* Dynamic resolution: the scale used part of the depth image only. */
   if (p->content_width < depth.width || p->content_height < depth.height)
      return MTL_FGWARP_SKIP;
   if (!fgwarp_depth_format(depth.pixelFormat) ||
       !fgwarp_motion_format(motion.pixelFormat)) {
      if (!warp->warned_format)
         mesa_logw("frame generation warp: can't read depth format %u or "
                   "motion format %u",
                   (unsigned)depth.pixelFormat, (unsigned)motion.pixelFormat);
      warp->warned_format = true;
      return MTL_FGWARP_SKIP;
   }

   if (warp->fail_w == depth.width && warp->fail_h == depth.height &&
       warp->fail_W == out.width && warp->fail_H == out.height)
      return MTL_FGWARP_SKIP;
   if (warp->w != depth.width || warp->h != depth.height ||
       warp->W != out.width || warp->H != out.height ||
       warp->out_fmt != out.pixelFormat || !warp->tmp)
      return MTL_FGWARP_REALLOC;
   return MTL_FGWARP_READY;
}

static void
fgwarp_free(struct mtl_fgwarp *warp, id<MTLResidencySet> set)
{
   id<MTLAllocation> all[] = {warp->key, warp->dil, warp->ip, warp->tmp,
                              warp->fxm, warp->hs[0], warp->hs[1], warp->bc,
                              warp->mk};
   for (unsigned i = 0; i < ARRAY_SIZE(all); i++) {
      if (all[i] && set)
         [set removeAllocation:all[i]];
      [all[i] release];
   }
   warp->key = warp->dil = warp->ip = nil;
   warp->tmp = warp->fxm = warp->hs[0] = warp->hs[1] = warp->bc = warp->mk = nil;
   warp->hist_ok = false;
   warp->w = warp->h = warp->W = warp->H = 0;
}

static id<MTLTexture>
fgwarp_texture(id<MTLDevice> dev, MTLPixelFormat format, NSUInteger width,
               NSUInteger height)
{
   MTLTextureDescriptor *td =
      [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format
                                                         width:width
                                                        height:height
                                                     mipmapped:NO];
   td.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
   td.storageMode = MTLStorageModePrivate;
   return [dev newTextureWithDescriptor:td];
}

bool
mtl_fgwarp_alloc(struct mtl_fgwarp *warp,
                 const struct mtl_metalfx_interp_params *p,
                 mtl_residency_set *residency)
{
   @autoreleasepool {
      id<MTLResidencySet> set = (id<MTLResidencySet>)residency;
      id<MTLTexture> out = (id<MTLTexture>)p->output;
      id<MTLTexture> depth = (id<MTLTexture>)p->depth;
      fgwarp_free(warp, set);

      const size_t n = depth.width * depth.height;
      const MTLResourceOptions po = MTLResourceStorageModePrivate;
      warp->key = [warp->dev newBufferWithLength:n * 4 options:po];
      /* 8 bytes a pixel: half2 motion and float nearness. */
      warp->dil = [warp->dev newBufferWithLength:n * 8 options:po];
      warp->ip = [warp->dev newBufferWithLength:n * 8 options:po];
      warp->tmp = fgwarp_texture(warp->dev, out.pixelFormat, out.width, out.height);
      warp->fxm = fgwarp_texture(warp->dev, MTLPixelFormatR16Float,
                                 (out.width + 7) / 8, (out.height + 7) / 8);
      for (unsigned i = 0; i < 2; i++)
         warp->hs[i] = fgwarp_texture(warp->dev, MTLPixelFormatR8Uint,
                                      out.width, out.height);
      warp->bc = fgwarp_texture(warp->dev, MTLPixelFormatR8Uint,
                                (out.width + 7) / 8, (out.height + 7) / 8);
      warp->mk = fgwarp_texture(warp->dev, MTLPixelFormatR8Uint,
                                (out.width + 7) / 8, (out.height + 7) / 8);
      if (!warp->key || !warp->dil || !warp->ip || !warp->tmp ||
          !warp->fxm || !warp->hs[0] || !warp->hs[1] || !warp->bc || !warp->mk) {
         mesa_logw("frame generation warp: no work memory for %lux%lu",
                   (unsigned long)out.width, (unsigned long)out.height);
         fgwarp_free(warp, nil);
         [set commit];
         warp->fail_w = depth.width;
         warp->fail_h = depth.height;
         warp->fail_W = out.width;
         warp->fail_H = out.height;
         return false;
      }
      id<MTLAllocation> all[] = {warp->key, warp->dil, warp->ip,
                                 warp->tmp, warp->fxm, warp->hs[0],
                                 warp->hs[1], warp->bc, warp->mk, warp->wp};
      for (unsigned i = 0; i < ARRAY_SIZE(all); i++)
         [set addAllocation:all[i]];
      [set commit];

      warp->w = depth.width;
      warp->h = depth.height;
      warp->W = out.width;
      warp->H = out.height;
      warp->out_fmt = out.pixelFormat;
      warp->fail_w = warp->fail_h = warp->fail_W = warp->fail_H = 0;
      return true;
   }
}

static void
fgwarp_barrier(id<MTL4ComputeCommandEncoder> enc)
{
   /* Dispatches in a Metal 4 encoder may run at the same time. */
   [enc barrierAfterEncoderStages:MTLStageDispatch
              beforeEncoderStages:MTLStageDispatch
                visibilityOptions:MTL4VisibilityOptionDevice];
}

static void
fgwarp_tex(struct mtl_fgwarp *warp, mtl_texture *texture, unsigned index)
{
   [warp->table setTexture:((id<MTLTexture>)texture).gpuResourceID
                   atIndex:index];
}

static void
fgwarp_buf(struct mtl_fgwarp *warp, id<MTLBuffer> buffer, unsigned index)
{
   [warp->table setAddress:buffer.gpuAddress atIndex:index];
}

void
mtl_fgwarp_encode(struct mtl_fgwarp *warp, void *cmd_buf, unsigned run,
                  const struct mtl_metalfx_interp_params *p)
{
   @autoreleasepool {
      id<MTL4CommandBuffer> cmd = (id<MTL4CommandBuffer>)cmd_buf;
      const struct mtl_fgwarp_wp wp = {
         .scale_x = p->motion_scale_x,
         .scale_y = p->motion_scale_y,
         .w = warp->w,
         .h = warp->h,
         .W = warp->W,
         .H = warp->H,
         .rev = p->depth_reversed,
         .tol = MTL_FGWARP_TOL,
         .fx = MTL_FGWARP_FX,
         .fxk = MTL_FGWARP_FXK,
         .st = p->hud_in_color ? MTL_FGWARP_ST : 0.0f,
         .t2 = p->hud_in_color ? MTL_FGWARP_T2 : 0.0f,
         .hreset = !warp->hist_ok,
         .t = p->time,
         .same = p->same_pair,
      };
      /* The history only follows pairs with the HUD in the colour. */
      warp->hist_ok = p->hud_in_color;
      const size_t wp_off = (size_t)(run % warp->runs) * FGWARP_WP_STRIDE;
      memcpy((char *)warp->wp.contents + wp_off, &wp, sizeof(wp));

      /* Enshrouded gives the scale its depth as an R32Float color image. The
       * kernels take it as device depth in [0, 1], as the scale does; a game
       * passing linear depth there would get wrong occlusion. */
      const bool cd = ((id<MTLTexture>)p->depth).pixelFormat ==
                      MTLPixelFormatR32Float;
      const MTLSize lo = MTLSizeMake(warp->w, warp->h, 1);
      const MTLSize hi = MTLSizeMake(warp->W, warp->H, 1);
      const MTLSize g16 = MTLSizeMake(16, 16, 1);

      id<MTL4ComputeCommandEncoder> enc = [cmd computeCommandEncoder];
      [enc setArgumentTable:warp->table];
      [warp->table setAddress:warp->wp.gpuAddress + wp_off atIndex:1];

      /* Render size. wclear and wdilate touch different memory. */
      fgwarp_buf(warp, warp->key, 0);
      [enc setComputePipelineState:warp->pso[K_CLEAR]];
      [enc dispatchThreads:lo threadsPerThreadgroup:g16];

      /* dil is the same for every frame of a pair. */
      fgwarp_buf(warp, warp->dil, 0);
      fgwarp_buf(warp, warp->key, 2);
      fgwarp_buf(warp, warp->ip, 4);
      fgwarp_tex(warp, p->motion, 0);
      fgwarp_tex(warp, p->depth, 1);
      [enc setComputePipelineState:cd ? warp->pso_cd[K_DILATE]
                                      : warp->pso[K_DILATE]];
      if (!p->same_pair)
         [enc dispatchThreads:lo threadsPerThreadgroup:g16];

      for (unsigned k = K_SPLAT; k <= K_FILL; k++) {
         fgwarp_barrier(enc);
         [enc setComputePipelineState:warp->pso[k]];
         [enc dispatchThreads:lo threadsPerThreadgroup:g16];
      }

      /* Output size. whist and wresolve work on 8x8 blocks, so they need
       * whole groups. */
      const MTLSize g8n = MTLSizeMake((warp->W + 7) / 8, (warp->H + 7) / 8, 1);
      const MTLSize g8 = MTLSizeMake(8, 8, 1);
      [warp->table setTexture:warp->hs[warp->hcur].gpuResourceID atIndex:6];
      [warp->table setTexture:warp->mk.gpuResourceID atIndex:7];
      [warp->table setTexture:warp->hs[warp->hcur ^ 1].gpuResourceID atIndex:8];
      [warp->table setTexture:warp->bc.gpuResourceID atIndex:9];
      fgwarp_barrier(enc);
      fgwarp_buf(warp, warp->ip, 0);
      fgwarp_tex(warp, p->prev_color, 0);
      fgwarp_tex(warp, p->color, 1);
      fgwarp_tex(warp, p->prev_depth, 2);
      fgwarp_tex(warp, p->depth, 3);
      [warp->table setTexture:warp->tmp.gpuResourceID atIndex:4];
      [warp->table setTexture:warp->fxm.gpuResourceID atIndex:5];
      [enc setComputePipelineState:cd ? warp->pso_cd[K_RESOLVE]
                                      : warp->pso[K_RESOLVE]];
      [enc dispatchThreadgroups:g8n threadsPerThreadgroup:g8];

      fgwarp_barrier(enc);
      [warp->table setTexture:warp->fxm.gpuResourceID atIndex:2];
      [warp->table setTexture:warp->tmp.gpuResourceID atIndex:3];
      fgwarp_tex(warp, p->output, 4);
      [enc setComputePipelineState:warp->pso[K_FXMIX]];
      [enc dispatchThreads:hi threadsPerThreadgroup:g16];
      if (wp.t2 > 0.0f && !p->same_pair) {
         /* The next pair's mask, after wfxmix has read this one's. */
         fgwarp_barrier(enc);
         [warp->table setTexture:warp->bc.gpuResourceID atIndex:0];
         [enc setComputePipelineState:warp->pso[K_MASK]];
         [enc dispatchThreads:g8n threadsPerThreadgroup:g16];
         warp->hcur ^= 1;
      }
      [enc endEncoding];
   }
}

void
mtl_fgwarp_destroy(struct mtl_fgwarp *warp, mtl_residency_set *residency)
{
   if (!warp)
      return;
   @autoreleasepool {
      id<MTLResidencySet> set = (id<MTLResidencySet>)residency;
      fgwarp_free(warp, set);
      if (warp->wp && set)
         [set removeAllocation:warp->wp];
      if (set)
         [set commit];
      for (unsigned k = 0; k < K_COUNT; k++) {
         [warp->pso[k] release];
         [warp->pso_cd[k] release];
      }
      [warp->table release];
      [warp->wp release];
      [warp->dev release];
      free(warp);
   }
}
