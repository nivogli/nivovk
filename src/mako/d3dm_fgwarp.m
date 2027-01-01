/*
 * NivoFG 2x, 3x and 4x on D3DMetal (panel fg_engine=warp)
 * Copyright 2026 Sercan Firat, Nivogli · SPDX-License-Identifier: Apache-2.0
 *
 * At the game's Metal 4 MetalFX upscale, depth and motion are copied into a
 * ring of our own textures, inside the game's command buffer (as the capture
 * does). When that command buffer is committed, the game's queue signals
 * dm_ready with the upscale's serial. Each present takes the oldest upscale
 * not yet used (first in, first out). On the presenter's worker, the presented
 * image is copied into real[frame & 1], and the warp (src/fgwarp, synced from
 * KosmicKrisp) runs on our own Metal 4 queue between the last two real frames,
 * with the HUD kept by the still-pixel test (D3DMetal gives no HUD-free image).
 *
 * For 3x and 4x the warp runs again for other moments of the same pair, each
 * run into an image of its own and after the one before: they share its work
 * memory.
 *
 * Events: copy_ev (real[] filled) and pfree_real (the presenter has read it)
 * count our own frames, one per frame that goes through here; wdone (warp done)
 * and pfree_out (the presenter has read its image) count warp runs.
 */

#import <Metal/Metal.h>
#import <MetalFX/MetalFX.h>
#import <pthread.h>
#import <stdatomic.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>
#import <time.h>
#import <unistd.h>

#include "d3dm_fgwarp.h"
#include "mfx_depth.h"
#include "../fgwarp/mtl_fgwarp.h"

#define FGW_RING 8
#define FGW_FIFO 8
#define FGW_RUNS (3 * D3DM_FGW_MAX_GEN)

enum { E_FREE, E_WRITTEN, E_TAKEN, E_HELD };

struct fgw_entry {
   id<MTLTexture> dep, mot;
   int state;
   uint64_t serial;     /* upscale number, dm_ready's value once committed */
   void *cb;            /* the game's command buffer, until committed */
   bool committed;
   uint64_t free_after; /* wdone value after which no warp reads it */
   uint32_t rw, rh, ow, oh;
   float mvx, mvy;
   bool rev, reset;
};

static struct {
   pthread_mutex_t mu;
   _Atomic bool active;
   _Atomic unsigned pending; /* entries written, command buffer not committed yet */
   bool dev_failed;
   id<MTLDevice> dev;
   id<MTLResidencySet> rs;
   id<MTLSharedEvent> dm_ready, copy_ev, wdone, pfree_real, pfree_out;
   uint64_t up_serial, dm_sig;
   struct fgw_entry e[FGW_RING];
   int fifo[FGW_FIFO];
   unsigned fh, fn, two_streak;
   unsigned early;  /* presents in a row whose upscale was not committed */
   bool skip_take;  /* they are a frame ahead: the next present takes none */

   /* The worker's only. */
   bool wk_failed;
   id<MTLCommandQueue> q3;
   id<MTL4CommandQueue> q4;
   id<MTL4Compiler> compiler;
   struct mtl_fgwarp *warp;
   id<MTL4CommandAllocator> al[FGW_RUNS];
   id<MTL4CommandBuffer> cmd[FGW_RUNS];
   uint64_t run_val[FGW_RUNS];
   id<MTLTexture> real[2], out[D3DM_FGW_MAX_GEN];
   uint64_t out_val[D3DM_FGW_MAX_GEN]; /* the last run that wrote it */
   uint32_t W, H;
   MTLPixelFormat fmt;
   uint64_t frame, wdone_val; /* wdone_val: the last run */
   int prev_e;
   bool have_prev;
   bool logged_size;

   /* Counters, every 10 s. */
   uint64_t log_ns;
   unsigned n_gen, n_real, n_noent, n_uncommit, n_first, n_reset, n_skip, n_busy, n_resync, n_fmt;
   _Atomic uint64_t gpu_ns; _Atomic unsigned gpu_n;
} G = { .mu = PTHREAD_MUTEX_INITIALIZER, .prev_e = -1 };

static uint64_t fgw_ns(void)
{
   return clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
}

/* Under G.mu. An entry the worker no longer needs. A written but never
 * committed one stays out of the pending count. */
static void fgw_release_locked(int e)
{
   if (e < 0 || e >= FGW_RING)
      return;
   struct fgw_entry *f = &G.e[e];
   if (!f->committed && f->cb) {
      f->cb = NULL;
      atomic_fetch_sub(&G.pending, 1);
   }
   f->state = E_FREE;
}

static void fgw_fifo_clear_locked(void)
{
   while (G.fn) {
      int e = G.fifo[G.fh];
      G.fh = (G.fh + 1) % FGW_FIFO;
      G.fn--;
      if (e >= 0 && G.e[e].state == E_WRITTEN)
         fgw_release_locked(e); /* committed or not, its copies are harmless */
   }
}

static void fgw_fifo_push_locked(int e)
{
   if (G.fn == FGW_FIFO) {
      int old = G.fifo[G.fh];
      G.fh = (G.fh + 1) % FGW_FIFO;
      G.fn--;
      if (old >= 0 && G.e[old].state == E_WRITTEN)
         fgw_release_locked(old);
   }
   G.fifo[(G.fh + G.fn) % FGW_FIFO] = e;
   G.fn++;
}

void d3dm_fgw_set_active(bool on)
{
   bool was = atomic_exchange(&G.active, on);
   if (was && !on) {
      pthread_mutex_lock(&G.mu);
      fgw_fifo_clear_locked();
      pthread_mutex_unlock(&G.mu);
   }
}

/* Under G.mu. */
static bool fgw_device_locked(id<MTLDevice> dev)
{
   if (G.dev)
      return G.dev == dev;
   if (G.dev_failed)
      return false;
   MTLResidencySetDescriptor *rd = [[MTLResidencySetDescriptor alloc] init];
   rd.initialCapacity = 2 * FGW_RING + 16;
   NSError *err = nil;
   id<MTLResidencySet> rs = [dev newResidencySetWithDescriptor:rd error:&err];
   [rd release];
   id<MTLSharedEvent> ev[5];
   bool ok = rs != nil;
   for (int i = 0; i < 5; i++) {
      ev[i] = [dev newSharedEvent];
      ok = ok && ev[i];
   }
   if (!ok) {
      fprintf(stderr, "[nivovk-fgwarp] no residency set or events: NivoFG off\n");
      [rs release];
      for (int i = 0; i < 5; i++) [ev[i] release];
      G.dev_failed = true;
      return false;
   }
   G.dev = [dev retain];
   G.rs = rs;
   G.dm_ready = ev[0]; G.copy_ev = ev[1]; G.wdone = ev[2]; G.pfree_real = ev[3]; G.pfree_out = ev[4];
   return true;
}

/* A private texture like want in *t, kept in G.rs. Under G.mu. */
static bool fgw_texture_locked(id<MTLTexture> *t, MTLPixelFormat f, uint32_t w, uint32_t h, MTLTextureUsage u)
{
   if (*t && (*t).pixelFormat == f && (*t).width == w && (*t).height == h)
      return true;
   if (*t) {
      [G.rs removeAllocation:*t];
      [*t release];
      *t = nil;
   }
   MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:f width:w height:h mipmapped:NO];
   td.usage = u;
   td.storageMode = MTLStorageModePrivate;
   *t = [G.dev newTextureWithDescriptor:td];
   if (!*t)
      return false;
   [G.rs addAllocation:*t];
   [G.rs commit];
   return true;
}

void d3dm_fgw_upscale(id scaler, id cmdbuf, bool output_res_mv)
{
   if (!atomic_load(&G.active) || !cmdbuf)
      return;
   id<MTLFXTemporalScalerBase> s = scaler;
   id<MTLTexture> dep = s.depthTexture, mot = s.motionTexture, col = s.colorTexture, out = s.outputTexture;
   pthread_mutex_lock(&G.mu);
   G.up_serial++;
   if (!dep || !mot || !col || !fgw_device_locked(dep.device)) {
      fgw_fifo_push_locked(-1);
      pthread_mutex_unlock(&G.mu);
      return;
   }
   uint32_t rw = (uint32_t)(s.inputContentWidth ?: col.width), rh = (uint32_t)(s.inputContentHeight ?: col.height);
   uint32_t ow = (uint32_t)(s.outputWidth ?: (out ? out.width : rw));
   uint32_t oh = (uint32_t)(s.outputHeight ?: (out ? out.height : rh));
   uint32_t mw = output_res_mv ? ow : rw;
   uint32_t mh = output_res_mv ? oh : rh;
   MTLPixelFormat df = dep.pixelFormat;
   if (rw > dep.width || mw > mot.width || rh > dep.height || mh > mot.height ||
       (df != MTLPixelFormatDepth32Float_Stencil8 && df != MTLPixelFormatDepth32Float) ||
       (mot.pixelFormat != MTLPixelFormatRG16Float && mot.pixelFormat != MTLPixelFormatRG32Float)) {
      if (!G.n_fmt++)
         fprintf(stderr, "[nivovk-fgwarp] depth fmt %lu motion fmt %lu %ux%u (mv %ux%u): no frame generation\n",
                 (unsigned long)df, (unsigned long)mot.pixelFormat, rw, rh, mw, mh);
      fgw_fifo_push_locked(-1);
      pthread_mutex_unlock(&G.mu);
      return;
   }
   uint64_t done = G.wdone.signaledValue;
   int e = -1;
   for (int i = 0; i < FGW_RING; i++) {
      if (G.e[i].state == E_FREE && G.e[i].free_after <= done &&
          (e < 0 || G.e[i].serial < G.e[e].serial))
         e = i;
   }
   struct fgw_entry *f = e >= 0 ? &G.e[e] : NULL;
   if (!f || !fgw_texture_locked(&f->dep, df, rw, rh, MTLTextureUsageShaderRead) ||
       !fgw_texture_locked(&f->mot, mot.pixelFormat, mw, mh, MTLTextureUsageShaderRead)) {
      G.n_busy++;
      fgw_fifo_push_locked(-1);
      pthread_mutex_unlock(&G.mu);
      return;
   }
   f->rw = rw;
   f->rh = rh;
   f->ow = ow;
   f->oh = oh;
   /* mtl_fgwarp normalizes motion by content_width/height (rw, rh); when
    * output_res_mv is true, scale motion vectors from output pixels to render pixels. */
   f->mvx = output_res_mv && mw ? (s.motionVectorScaleX * ((float)rw / (float)mw)) : s.motionVectorScaleX;
   f->mvy = output_res_mv && mh ? (s.motionVectorScaleY * ((float)rh / (float)mh)) : s.motionVectorScaleY;
   f->rev = mfx_depth_reversed(s);
   f->reset = s.reset;

   id<MTL4CommandBuffer> cb = cmdbuf;
   [cb useResidencySet:G.rs];
   id<MTL4ComputeCommandEncoder> ce = [cb computeCommandEncoder];
   [ce barrierAfterQueueStages:MTLStageAll beforeStages:MTLStageBlit visibilityOptions:MTL4VisibilityOptionDevice];
   [ce copyFromTexture:dep sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
            sourceSize:MTLSizeMake(rw, rh, 1) toTexture:f->dep destinationSlice:0 destinationLevel:0
     destinationOrigin:MTLOriginMake(0, 0, 0)];
   [ce copyFromTexture:mot sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
            sourceSize:MTLSizeMake(mw, mh, 1) toTexture:f->mot destinationSlice:0 destinationLevel:0
     destinationOrigin:MTLOriginMake(0, 0, 0)];
   /* The game's later work (the next frame's depth clear) waits for the copies. */
   [ce barrierAfterStages:MTLStageBlit beforeQueueStages:MTLStageAll visibilityOptions:MTL4VisibilityOptionDevice];
   [ce endEncoding];
   f->state = E_WRITTEN;
   f->serial = G.up_serial;
   f->cb = (__bridge void *)cb;
   f->committed = false;
   atomic_fetch_add(&G.pending, 1);
   fgw_fifo_push_locked(e);
   pthread_mutex_unlock(&G.mu);
}

void d3dm_fgw_commit(id queue, id const *cbs, NSUInteger n)
{
   if (!atomic_load(&G.pending) || !cbs)
      return;
   uint64_t sig = 0;
   pthread_mutex_lock(&G.mu);
   for (int i = 0; i < FGW_RING; i++) {
      struct fgw_entry *f = &G.e[i];
      if (f->committed || !f->cb)
         continue;
      for (NSUInteger k = 0; k < n; k++) {
         if ((__bridge void *)cbs[k] == f->cb) {
            f->committed = true;
            f->cb = NULL;
            atomic_fetch_sub(&G.pending, 1);
            if (f->serial > sig)
               sig = f->serial;
            break;
         }
      }
   }
   /* Commits on two queues could come out of order: the event only rises. */
   bool raise = sig > G.dm_sig;
   if (raise)
      G.dm_sig = sig;
   pthread_mutex_unlock(&G.mu);
   if (raise)
      [(id<MTL4CommandQueue>)queue signalEvent:G.dm_ready value:sig];
}

int d3dm_fgw_take(void)
{
   pthread_mutex_lock(&G.mu);
   if (G.skip_take) {
      G.skip_take = false;
      G.n_resync++;
      pthread_mutex_unlock(&G.mu);
      return -1;
   }
   /* The game records ahead: with an FPS cap or 4x, the next one or two frames'
    * upscales wait here too, not committed yet. Of the committed ones, the next
    * frame's may be there early. More than that, or two of them at 30 presents
    * in a row, means a present had no upscale: go on from the newest. */
   unsigned done = 0;
   for (unsigned i = 0; i < G.fn; i++) {
      const int w = G.fifo[(G.fh + i) % FGW_FIFO];
      done += w < 0 || G.e[w].committed;
   }
   G.two_streak = done >= 2 ? G.two_streak + 1 : 0;
   if (done > 2 || G.two_streak >= 30) {
      G.n_resync++;
      G.two_streak = 0;
      for (; done > 1; done--) {
         int old = G.fifo[G.fh];
         G.fh = (G.fh + 1) % FGW_FIFO;
         G.fn--;
         if (old >= 0 && G.e[old].state == E_WRITTEN)
            fgw_release_locked(old);
      }
   }
   int e = -1;
   if (G.fn) {
      e = G.fifo[G.fh];
      G.fh = (G.fh + 1) % FGW_FIFO;
      G.fn--;
      if (e >= 0)
         G.e[e].state = E_TAKEN;
   }
   pthread_mutex_unlock(&G.mu);
   return e;
}

static void fgw_forget_prev_locked(void)
{
   if (G.have_prev)
      fgw_release_locked(G.prev_e);
   G.have_prev = false;
   G.prev_e = -1;
}

void d3dm_fgw_drop(int e)
{
   pthread_mutex_lock(&G.mu);
   fgw_release_locked(e);
   fgw_forget_prev_locked();
   pthread_mutex_unlock(&G.mu);
}

static void fgw_log_maybe(void)
{
   uint64_t t = fgw_ns();
   if (!G.log_ns) {
      G.log_ns = t;
      return;
   }
   if (t - G.log_ns < 10000000000ull)
      return;
   unsigned gn = atomic_exchange(&G.gpu_n, 0);
   uint64_t gs = atomic_exchange(&G.gpu_ns, 0);
   fprintf(stderr, "[nivovk-fgwarp] %.1fs: generated %u real %u (%.1f/s) gpu %.2f ms; "
                   "no upscale %u, not committed %u, first %u, reset %u, warp skip %u, ring busy %u, resync %u\n",
           (t - G.log_ns) * 1e-9, G.n_gen, G.n_real, (G.n_gen + G.n_real) / ((t - G.log_ns) * 1e-9),
           gn ? gs / (double)gn * 1e-6 : 0.0,
           G.n_noent, G.n_uncommit, G.n_first, G.n_reset, G.n_skip, G.n_busy, G.n_resync);
   G.n_gen = G.n_real = G.n_noent = G.n_uncommit = G.n_first = G.n_reset = G.n_skip = G.n_busy = G.n_resync = 0;
   G.log_ns = t;
}

/* Worker. Waits for the GPU to reach v on ev, at most ms. */
static bool fgw_wait(id<MTLSharedEvent> ev, uint64_t v, uint64_t ms)
{
   return !v || ev.signaledValue >= v || [ev waitUntilSignaledValue:v timeoutMS:ms];
}

static bool fgw_worker_init(void)
{
   if (G.q4)
      return true;
   if (G.wk_failed)
      return false;
   G.q3 = [G.dev newCommandQueue];
   G.q4 = [G.dev newMTL4CommandQueue];
   MTL4CompilerDescriptor *cd = [[MTL4CompilerDescriptor alloc] init];
   NSError *err = nil;
   G.compiler = [G.dev newCompilerWithDescriptor:cd error:&err];
   [cd release];
   bool ok = G.q3 && G.q4 && G.compiler;
   if (ok)
      G.warp = mtl_fgwarp_create((__bridge mtl_device *)G.dev, (__bridge mtl_compiler *)G.compiler, FGW_RUNS);
   ok = ok && G.warp;
   for (int r = 0; ok && r < FGW_RUNS; r++) {
      G.al[r] = [G.dev newCommandAllocator];
      G.cmd[r] = [G.dev newCommandBuffer];
      ok = G.al[r] && G.cmd[r];
   }
   if (!ok) {
      fprintf(stderr, "[nivovk-fgwarp] can't make the queues or the warp: NivoFG off\n");
      G.wk_failed = true;
      [G.q4 release];
      G.q4 = nil;
      return false;
   }
   [G.q4 addResidencySet:G.rs];
   fprintf(stderr, "[nivovk-fgwarp] NivoFG ready (Metal 4 upscale depth and motion, HUD by still pixels)\n");
   return true;
}

bool d3dm_fgw_frame(int e, id<MTLTexture> src, id<MTLSharedEvent> kk_ev, uint64_t kk_val,
                    id<MTLSharedEvent> img_ev, uint64_t img_val, unsigned want_gens,
                    struct d3dm_fgw_out *o)
{
   memset(o, 0, sizeof(*o));
   pthread_mutex_lock(&G.mu);
   if (e < 0 || e >= FGW_RING || !G.dev || src.device != G.dev) {
      G.n_noent++;
      fgw_release_locked(e);
      fgw_forget_prev_locked();
      fgw_log_maybe();
      pthread_mutex_unlock(&G.mu);
      return false;
   }
   pthread_mutex_unlock(&G.mu);

   /* The game commits the upscale's command buffer before it presents, mostly
    * on another thread: give it a few ms. */
   bool committed = false;
   for (int spin = 0; spin < 40; spin++) {
      pthread_mutex_lock(&G.mu);
      committed = G.e[e].committed;
      pthread_mutex_unlock(&G.mu);
      if (committed)
         break;
      usleep(100);
   }

   /* Game threads never touch an entry the worker holds (taken, or the last
    * frame's), nor the worker's own fields. The lock covers entry states,
    * counters and the residency set. */
   const uint32_t W = (uint32_t)src.width, H = (uint32_t)src.height;
   pthread_mutex_lock(&G.mu);
   bool ok = committed && fgw_worker_init();
   G.n_uncommit += !committed;
   /* A present comes after its own upscale's commit. Three that do not: the
    * presents take the next frame's. */
   G.early = committed ? 0 : G.early + 1;
   if (G.early >= 3) {
      G.early = 0;
      G.skip_take = true;
   }
   MTLPixelFormat raw_fmt = src.pixelFormat;
   if (raw_fmt == MTLPixelFormatBGRA8Unorm_sRGB) raw_fmt = MTLPixelFormatBGRA8Unorm;
   else if (raw_fmt == MTLPixelFormatRGBA8Unorm_sRGB) raw_fmt = MTLPixelFormatRGBA8Unorm;
   if (ok && (!G.real[0] || G.W != W || G.H != H || G.fmt != raw_fmt)) {
      /* Nothing of ours in flight may still use the old images. */
      fgw_wait(G.wdone, G.wdone_val, 1000);
      fgw_wait(G.pfree_real, G.frame, 1000);
      fgw_wait(G.pfree_out, G.wdone_val, 1000);
      const MTLTextureUsage u = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite | MTLTextureUsageRenderTarget;
      ok = fgw_texture_locked(&G.real[0], raw_fmt, W, H, u) &&
           fgw_texture_locked(&G.real[1], raw_fmt, W, H, u) &&
           fgw_texture_locked(&G.out[0], raw_fmt, W, H, u);
      /* The others only when they are wanted: 3x and 4x. */
      for (unsigned g = 1; g < D3DM_FGW_MAX_GEN; g++) {
         if (G.out[g]) {
            [G.rs removeAllocation:G.out[g]];
            [G.out[g] release];
            G.out[g] = nil;
         }
      }
      if (!ok)
         fprintf(stderr, "[nivovk-fgwarp] out of memory for %ux%u images\n", W, H);
      G.W = ok ? W : 0;
      G.H = ok ? H : 0;
      G.fmt = raw_fmt;
      fgw_forget_prev_locked();
   }
   if (!ok) {
      fgw_release_locked(e);
      fgw_forget_prev_locked();
      fgw_log_maybe();
      pthread_mutex_unlock(&G.mu);
      return false;
   }
   unsigned gens = 1;
   while (gens < want_gens && gens < D3DM_FGW_MAX_GEN &&
          fgw_texture_locked(&G.out[gens], raw_fmt, W, H,
                             MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite | MTLTextureUsageRenderTarget))
      gens++;
   pthread_mutex_unlock(&G.mu);

   struct fgw_entry *f = &G.e[e];
   const uint64_t frame = ++G.frame;
   const unsigned slot = (unsigned)(frame & 1);

   /* The presented image into real[slot], once the game drew it, the present
    * two frames ago read it and the last warp is done with it. */
   id<MTLCommandBuffer> c3 = [G.q3 commandBuffer];
   [c3 encodeWaitForEvent:kk_ev value:kk_val];
   if (frame > 2)
      [c3 encodeWaitForEvent:G.pfree_real value:frame - 2];
   if (G.wdone_val)
      [c3 encodeWaitForEvent:G.wdone value:G.wdone_val];
   id<MTLBlitCommandEncoder> bl = [c3 blitCommandEncoder];
   [bl copyFromTexture:src sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
            sourceSize:MTLSizeMake(W, H, 1) toTexture:G.real[slot] destinationSlice:0 destinationLevel:0
     destinationOrigin:MTLOriginMake(0, 0, 0)];
   [bl endEncoding];
   [c3 encodeSignalEvent:img_ev value:img_val];
   [c3 encodeSignalEvent:G.copy_ev value:frame];
   [c3 commit];

   o->real = G.real[slot];
   o->real_ev = G.copy_ev;
   o->real_val = frame;
   o->real_free = G.pfree_real;
   o->real_free_val = frame;

   enum { R_GEN, R_FIRST, R_RESET, R_SKIP } why = R_GEN;
   if (!G.have_prev)
      why = R_FIRST;
   else if (f->reset)
      why = R_RESET;
   else if (!want_gens)
      why = R_SKIP;
   if (why == R_GEN) {
      struct fgw_entry *pf = &G.e[G.prev_e];
      if (!G.logged_size && (f->ow != W || f->oh != H)) {
         G.logged_size = true;
         fprintf(stderr, "[nivovk-fgwarp] upscale output %ux%u, drawable %ux%u: depth and motion stretched to it\n",
                 f->ow, f->oh, W, H);
      }
      struct mtl_metalfx_interp_params p = {
         .color = (__bridge mtl_texture *)G.real[slot],
         .prev_color = (__bridge mtl_texture *)G.real[slot ^ 1],
         .depth = (__bridge mtl_texture *)f->dep,
         .prev_depth = (__bridge mtl_texture *)pf->dep,
         .motion = (__bridge mtl_texture *)f->mot,
         .output = (__bridge mtl_texture *)G.out[0],
         .content_width = f->rw,
         .content_height = f->rh,
         .motion_scale_x = f->mvx,
         .motion_scale_y = f->mvy,
         .depth_reversed = f->rev,
         .engine = MTL_FG_ENGINE_WARP,
         .hud_in_color = true,
         .time = 1.0f / (gens + 1),
      };
      enum mtl_fgwarp_check chk = mtl_fgwarp_check(G.warp, &p);
      if (chk == MTL_FGWARP_REALLOC) {
         chk = MTL_FGWARP_SKIP;
         if (fgw_wait(G.wdone, G.wdone_val, 1000)) {
            pthread_mutex_lock(&G.mu);
            if (mtl_fgwarp_alloc(G.warp, &p, (__bridge mtl_residency_set *)G.rs))
               chk = MTL_FGWARP_READY;
            pthread_mutex_unlock(&G.mu);
         }
      }
      if (chk == MTL_FGWARP_READY) {
         for (unsigned g = 0; g < gens; g++) {
            const uint64_t val = G.wdone_val + 1;
            const unsigned r = (unsigned)(val % FGW_RUNS);
            if (!fgw_wait(G.wdone, G.run_val[r], 1000))
               break;
            p.output = (__bridge mtl_texture *)G.out[g];
            p.time = (float)(g + 1) / (gens + 1);
            p.same_pair = g > 0;
            [G.al[r] reset];
            [G.cmd[r] beginCommandBufferWithAllocator:G.al[r]];
            mtl_fgwarp_encode(G.warp, (__bridge void *)G.cmd[r], r, &p);
            [G.cmd[r] endCommandBuffer];
            if (g == 0) {
               [G.q4 waitForEvent:G.copy_ev value:frame];
               [G.q4 waitForEvent:G.dm_ready value:f->serial];
            } else {
               [G.q4 waitForEvent:G.wdone value:G.wdone_val];
            }
            if (G.out_val[g])
               [G.q4 waitForEvent:G.pfree_out value:G.out_val[g]];
            MTL4CommitOptions *opt = [[MTL4CommitOptions alloc] init];
            [opt addFeedbackHandler:^(id<MTL4CommitFeedback> fb) {
               if (fb.error) {
                  fprintf(stderr, "[nivovk-fgwarp] warp failed: %s\n", fb.error.localizedDescription.UTF8String);
                  return;
               }
               atomic_fetch_add(&G.gpu_ns, (uint64_t)((fb.GPUEndTime - fb.GPUStartTime) * 1e9));
               atomic_fetch_add(&G.gpu_n, 1);
            }];
            id<MTL4CommandBuffer> cbs[1] = { G.cmd[r] };
            [G.q4 commit:cbs count:1 options:opt];
            [opt release];
            [G.q4 signalEvent:G.wdone value:val];
            G.wdone_val = G.run_val[r] = G.out_val[g] = val;
            o->gen[g] = G.out[g];
            o->gen_val[g] = o->gen_free_val[g] = val;
            o->gens = g + 1;
         }
         o->gen_ev = G.wdone;
         o->gen_free = G.pfree_out;
      }
      if (!o->gens)
         why = R_SKIP;
   }

   pthread_mutex_lock(&G.mu);
   if (why == R_GEN) {
      G.e[G.prev_e].free_after = G.wdone_val;
      f->free_after = G.wdone_val;
      G.n_gen += o->gens;
   }
   G.n_first += why == R_FIRST;
   G.n_reset += why == R_RESET;
   G.n_skip += why == R_SKIP;
   G.n_real++;
   fgw_forget_prev_locked();
   f->state = E_HELD;
   G.prev_e = e;
   G.have_prev = true;
   fgw_log_maybe();
   pthread_mutex_unlock(&G.mu);
   return true;
}
