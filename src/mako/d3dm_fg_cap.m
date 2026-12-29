/*
 * NivoVK D3DMetal frame-generation capture (NIVOVK_FG_CAPTURE=<dir>)
 * Copyright 2026 Sercan Firat, Nivogli · SPDX-License-Identifier: Apache-2.0
 *
 * Records what NivoFG would read on D3DMetal, for the offline tool fgoff:
 * create <dir>/go (its first line names the clip) and the next CAP_N
 * consecutive frames are kept: the game's depth and motion at its Metal 4
 * MetalFX upscale, and the image it then presents. Written as raw files and a
 * meta.json in the KK capture's layout (<dir>/<time>-<name>/). Metal 4 only.
 *
 * Diagnostic only: the depth and motion copies are encoded into the game's
 * own command buffer after the upscale, the colour copy on the game's queue
 * just before the present. No image is changed.
 *
 * Pairing: the upscale runs on another thread than the present and can come
 * one frame early. A clip starts only after 10 presents in a row that each
 * had exactly one upscale since the last, then pairs upscales and presents
 * first in, first out; a present with no upscale waiting, or a third
 * upscale waiting, drops the clip.
 */

#import <Metal/Metal.h>
#import <MetalFX/MetalFX.h>
#import <QuartzCore/CAMetalLayer.h>
#import <pthread.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>
#import <sys/stat.h>
#import <time.h>
#import <unistd.h>

#include "d3dm_fg_probe.h"
#include "mfx_depth.h"

#define CAP_N 24
#define CAP_MAX_DRAWABLES 8

struct cap_frame {
   id<MTLBuffer> dep, mot, col;
   uint32_t rw, rh;         /* render content (depth and motion copies) */
   uint32_t ow, oh;         /* upscale output */
   uint32_t cw, ch;         /* presented drawable */
   MTLPixelFormat cfmt;
   float jx, jy, mvx, mvy, pre;
   bool reset, rev;
   uint64_t pr_ns;
};

static struct {
   pthread_mutex_t mu;
   bool on;
   char dir[900];
   int state; /* 0 idle, 3 armed (waiting for steady pairing), 1 recording, 2 writing */
   char clip[256];
   unsigned n;    /* frames whose colour copy is encoded */
   unsigned up_n; /* frames whose depth and motion copies are encoded */
   unsigned up_since, streak; /* upscales since the last present; presents in a row with one */
   unsigned ahead; /* times two upscales were waiting */
   uint32_t rw0, rh0, cw0, ch0;
   struct cap_frame f[CAP_N];
   id<MTLDevice> dev;
   id<MTLResidencySet> rs;
   id<MTLSharedEvent> ev;
   uint64_t ev_base; /* event value before this clip */
   id<MTL4CommandAllocator> al[CAP_N];
   id<MTL4CommandBuffer> cb[CAP_N];
   void *seen[CAP_MAX_DRAWABLES];
   unsigned nseen;
   uint64_t last_poll_ns;
} C = { .mu = PTHREAD_MUTEX_INITIALIZER };

static uint64_t cap_ns(void)
{
   return clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
}

void d3dm_cap_init(void)
{
   const char *d = getenv("NIVOVK_FG_CAPTURE");
   if (!d || !d[0] || strlen(d) >= sizeof(C.dir))
      return;
   snprintf(C.dir, sizeof(C.dir), "%s", d);
   C.on = true;
   fprintf(stderr, "[nivovk-fgcap] create %s/go to record %d frames (Metal 4 upscale + present)\n", C.dir, CAP_N);
}

static bool cap_device(id<MTLDevice> dev)
{
   if (C.dev)
      return C.dev == dev;
   MTLResidencySetDescriptor *rd = [[MTLResidencySetDescriptor alloc] init];
   rd.initialCapacity = 3 * CAP_N + CAP_MAX_DRAWABLES;
   NSError *err = nil;
   id<MTLResidencySet> rs = [dev newResidencySetWithDescriptor:rd error:&err];
   [rd release];
   id<MTLSharedEvent> ev = [dev newSharedEvent];
   if (!rs || !ev) {
      fprintf(stderr, "[nivovk-fgcap] no residency set or event; capture off\n");
      [rs release];
      [ev release];
      C.on = false;
      return false;
   }
   C.dev = [dev retain];
   C.rs = rs;
   C.ev = ev;
   return true;
}

/* A shared buffer of at least len bytes in *b, kept resident by C.rs. */
static bool cap_buffer(id<MTLBuffer> *b, size_t len)
{
   if (*b && (*b).length >= len)
      return true;
   if (*b) {
      [C.rs removeAllocation:*b];
      [*b release];
   }
   *b = [C.dev newBufferWithLength:len options:MTLResourceStorageModeShared];
   if (!*b)
      return false;
   [C.rs addAllocation:*b];
   [C.rs commit];
   return true;
}

static void cap_abort(const char *why)
{
   fprintf(stderr, "[nivovk-fgcap] %s: clip %s dropped\n", why, C.clip);
   C.state = 0;
}

static void cap_poll_go(void)
{
   uint64_t t = cap_ns();
   if (t - C.last_poll_ns < 250000000ull)
      return;
   C.last_poll_ns = t;
   char go[1024];
   snprintf(go, sizeof(go), "%s/go", C.dir);
   FILE *f = fopen(go, "r");
   if (!f)
      return;
   char line[64] = "";
   if (!fgets(line, sizeof(line), f))
      line[0] = 0;
   fclose(f);
   unlink(go);
   char name[64];
   size_t k = 0;
   for (size_t i = 0; line[i] && k + 1 < sizeof(name); i++) {
      char c = line[i];
      if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-' || c == '_')
         name[k++] = c;
   }
   name[k] = 0;
   time_t now = time(NULL);
   struct tm tm;
   localtime_r(&now, &tm);
   char stamp[32];
   strftime(stamp, sizeof(stamp), "%Y%m%d-%H%M%S", &tm);
   snprintf(C.clip, sizeof(C.clip), "%s%s%s", stamp, k ? "-" : "", name);
   char path[1300];
   snprintf(path, sizeof(path), "%s/%s", C.dir, C.clip);
   if (mkdir(path, 0755) != 0) {
      fprintf(stderr, "[nivovk-fgcap] cannot create %s\n", path);
      return;
   }
   C.state = 3;
   fprintf(stderr, "[nivovk-fgcap] armed %s\n", C.clip);
}

void d3dm_cap_upscale(id scaler, id cmdbuf)
{
   if (!C.on || !cmdbuf)
      return;
   pthread_mutex_lock(&C.mu);
   C.up_since++;
   if (C.state != 1 || C.up_n >= CAP_N) {
      pthread_mutex_unlock(&C.mu);
      return;
   }
   if (C.up_n - C.n >= 2) {
      cap_abort("three upscales waiting for presents");
      pthread_mutex_unlock(&C.mu);
      return;
   }
   id<MTLFXTemporalScalerBase> s = scaler;
   id<MTLTexture> dep = s.depthTexture, mot = s.motionTexture, col = s.colorTexture, out = s.outputTexture;
   if (!dep || !mot || !col || !cap_device(dep.device)) {
      cap_abort("upscale without depth or motion");
      pthread_mutex_unlock(&C.mu);
      return;
   }
   uint32_t rw = (uint32_t)(s.inputContentWidth ?: col.width), rh = (uint32_t)(s.inputContentHeight ?: col.height);
   if (rw > dep.width || rw > mot.width || rh > dep.height || rh > mot.height ||
       (dep.pixelFormat != MTLPixelFormatDepth32Float_Stencil8 && dep.pixelFormat != MTLPixelFormatDepth32Float) ||
       mot.pixelFormat != MTLPixelFormatRG16Float) {
      fprintf(stderr, "[nivovk-fgcap] depth fmt %lu motion fmt %lu %ux%u: not supported\n",
              (unsigned long)dep.pixelFormat, (unsigned long)mot.pixelFormat, rw, rh);
      cap_abort("unsupported upscale inputs");
      pthread_mutex_unlock(&C.mu);
      return;
   }
   if (C.up_n == 0) {
      C.rw0 = rw;
      C.rh0 = rh;
   } else if (rw != C.rw0 || rh != C.rh0) {
      cap_abort("render size changed");
      pthread_mutex_unlock(&C.mu);
      return;
   }
   if (C.up_n > C.n)
      C.ahead++;
   struct cap_frame *f = &C.f[C.up_n];
   size_t len = (size_t)rw * rh * 4;
   if (!cap_buffer(&f->dep, len) || !cap_buffer(&f->mot, len)) {
      cap_abort("out of memory");
      pthread_mutex_unlock(&C.mu);
      return;
   }
   f->rw = rw;
   f->rh = rh;
   f->ow = (uint32_t)(s.outputWidth ?: (out ? out.width : 0));
   f->oh = (uint32_t)(s.outputHeight ?: (out ? out.height : 0));
   f->jx = s.jitterOffsetX;
   f->jy = s.jitterOffsetY;
   f->mvx = s.motionVectorScaleX;
   f->mvy = s.motionVectorScaleY;
   f->pre = s.preExposure;
   f->reset = s.reset;
   f->rev = mfx_depth_reversed(s);

   id<MTL4CommandBuffer> cb = cmdbuf;
   [cb useResidencySet:C.rs];
   id<MTL4ComputeCommandEncoder> ce = [cb computeCommandEncoder];
   [ce barrierAfterQueueStages:MTLStageAll beforeStages:MTLStageBlit visibilityOptions:MTL4VisibilityOptionDevice];
   bool ds = dep.pixelFormat == MTLPixelFormatDepth32Float_Stencil8;
   [ce copyFromTexture:dep sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
            sourceSize:MTLSizeMake(rw, rh, 1) toBuffer:f->dep destinationOffset:0
destinationBytesPerRow:rw * 4 destinationBytesPerImage:len
               options:ds ? MTLBlitOptionDepthFromDepthStencil : MTLBlitOptionNone];
   [ce copyFromTexture:mot sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
            sourceSize:MTLSizeMake(rw, rh, 1) toBuffer:f->mot destinationOffset:0
destinationBytesPerRow:rw * 4 destinationBytesPerImage:len
               options:MTLBlitOptionNone];
   /* The game's later work (the next frame's depth clear) waits for the copies. */
   [ce barrierAfterStages:MTLStageBlit beforeQueueStages:MTLStageAll visibilityOptions:MTL4VisibilityOptionDevice];
   [ce endEncoding];
   C.up_n++;
   pthread_mutex_unlock(&C.mu);
}

static void cap_put(FILE *f, const void *p, size_t n, bool *ok)
{
   if (fwrite(p, 1, n, f) != n)
      *ok = false;
}

static bool cap_write_raw(const char *path, const void *p, size_t n)
{
   FILE *f = fopen(path, "wb");
   if (!f)
      return false;
   bool ok = true;
   cap_put(f, p, n, &ok);
   return fclose(f) == 0 && ok;
}

/* The presented image as BGRA8 (fgoff's colour format): 10-bit channels keep
 * their top 8 bits, in the drawable's own encoding (PQ when HDR is on). */
static void cap_to_bgra8(const struct cap_frame *f, uint8_t *dst)
{
   const uint32_t *src = f->col.contents;
   size_t n = (size_t)f->cw * f->ch;
   for (size_t i = 0; i < n; i++) {
      uint32_t v = src[i];
      uint8_t r, g, b, a;
      switch (f->cfmt) {
      case MTLPixelFormatRGB10A2Unorm:
         r = (v >> 2) & 0xff; g = (v >> 12) & 0xff; b = (v >> 22) & 0xff; a = 0xff;
         break;
      case MTLPixelFormatBGR10A2Unorm:
         b = (v >> 2) & 0xff; g = (v >> 12) & 0xff; r = (v >> 22) & 0xff; a = 0xff;
         break;
      case MTLPixelFormatRGBA8Unorm:
      case MTLPixelFormatRGBA8Unorm_sRGB:
         r = v & 0xff; g = (v >> 8) & 0xff; b = (v >> 16) & 0xff; a = v >> 24;
         break;
      default: /* BGRA8 */
         b = v & 0xff; g = (v >> 8) & 0xff; r = (v >> 16) & 0xff; a = v >> 24;
         break;
      }
      dst[i * 4 + 0] = b; dst[i * 4 + 1] = g; dst[i * 4 + 2] = r; dst[i * 4 + 3] = a;
   }
}

static void *cap_writer(void *arg)
{
   (void)arg;
   uint64_t want = C.ev_base + CAP_N;
   bool done = [C.ev waitUntilSignaledValue:want timeoutMS:10000];
   /* The depth and motion copies ran in the game's command buffers, which may
    * be on another queue than the colour copies: give them time to finish. */
   usleep(300000);
   char path[1400];
   bool ok = done;
   uint8_t *bgra = NULL;
   if (ok) {
      size_t cb = (size_t)C.cw0 * C.ch0 * 4;
      bgra = malloc(cb);
      ok = bgra != NULL;
      for (unsigned i = 0; ok && i < CAP_N; i++) {
         struct cap_frame *f = &C.f[i];
         size_t rb = (size_t)f->rw * f->rh * 4;
         snprintf(path, sizeof(path), "%s/%s/%03u-depth.raw", C.dir, C.clip, i + 1);
         ok = cap_write_raw(path, f->dep.contents, rb);
         snprintf(path, sizeof(path), "%s/%s/%03u-motion.raw", C.dir, C.clip, i + 1);
         ok = ok && cap_write_raw(path, f->mot.contents, rb);
         cap_to_bgra8(f, bgra);
         snprintf(path, sizeof(path), "%s/%s/%03u-hud.raw", C.dir, C.clip, i + 1);
         ok = ok && cap_write_raw(path, bgra, cb);
      }
      free(bgra);
   }
   snprintf(path, sizeof(path), "%s/%s/meta.json", C.dir, C.clip);
   FILE *m = ok ? fopen(path, "w") : NULL;
   if (m) {
      const struct cap_frame *f0 = &C.f[0];
      fprintf(m, "{\n  \"clip\": \"%s\",\n  \"frames_wanted\": %d,\n  \"source\": \"nivovk-d3dm\",\n", C.clip, CAP_N);
      fprintf(m, "  \"pairing\": {\"upscale_one_frame_early\": %u},\n", C.ahead);
      fprintf(m, "  \"parts\": {\n");
      fprintf(m, "    \"hud\": {\"format\": \"PIPE_FORMAT_B8G8R8A8_UNORM\", \"width\": %u, \"height\": %u, \"bytes_per_pixel\": 4, "
                 "\"note\": \"the presented drawable, converted from MTLPixelFormat %lu\"},\n",
              C.cw0, C.ch0, (unsigned long)f0->cfmt);
      fprintf(m, "    \"hudless\": {\"format\": \"PIPE_FORMAT_B8G8R8A8_UNORM\", \"width\": %u, \"height\": %u, \"bytes_per_pixel\": 4, "
                 "\"note\": \"no files: D3DMetal gives no HUD-free image\"},\n", C.cw0, C.ch0);
      fprintf(m, "    \"depth\": {\"format\": \"PIPE_FORMAT_Z32_FLOAT_S8X24_UINT\", \"width\": %u, \"height\": %u, \"bytes_per_pixel\": 4, "
                 "\"note\": \"the depth part only\"},\n", C.rw0, C.rh0);
      fprintf(m, "    \"motion\": {\"format\": \"PIPE_FORMAT_R16G16_FLOAT\", \"width\": %u, \"height\": %u, \"bytes_per_pixel\": 4}\n",
              C.rw0, C.rh0);
      fprintf(m, "  },\n  \"frames\": [\n");
      for (unsigned i = 0; i < CAP_N; i++) {
         const struct cap_frame *f = &C.f[i];
         double dt = i ? (double)(f->pr_ns - C.f[i - 1].pr_ns) * 1e-9 : 0.0;
         fprintf(m, "    {\"number\": %u, \"submitted_ns\": %llu, \"dt\": %.6f, \"generated\": false, "
                    "\"content\": [%u, %u], \"out\": [%u, %u], \"drawable\": [%u, %u], "
                    "\"jitter\": [%.6f, %.6f], \"motion_scale\": [%.6f, %.6f], \"pre_exposure\": %.6f, "
                    "\"reset\": %s, \"depth_reversed\": %s, \"files\": {\"hud\": \"ok\", \"depth\": \"ok\", \"motion\": \"ok\"}}%s\n",
                 i + 1, (unsigned long long)f->pr_ns, dt, f->rw, f->rh, f->ow, f->oh, f->cw, f->ch,
                 f->jx, f->jy, f->mvx, f->mvy, f->pre, f->reset ? "true" : "false", f->rev ? "true" : "false",
                 i + 1 < CAP_N ? "," : "");
      }
      fprintf(m, "  ]\n}\n");
      ok = fclose(m) == 0;
   } else {
      ok = false;
   }
   fprintf(stderr, "[nivovk-fgcap] %s %s (upscale one frame early %u times)\n",
           ok ? "wrote" : "FAILED to write", C.clip, C.ahead);
   pthread_mutex_lock(&C.mu);
   C.state = 0;
   pthread_mutex_unlock(&C.mu);
   return NULL;
}

void d3dm_cap_present(id queue, id<MTLDrawable> drawable)
{
   if (!C.on || !queue || ![drawable conformsToProtocol:@protocol(CAMetalDrawable)])
      return;
   pthread_mutex_lock(&C.mu);
   C.streak = C.up_since == 1 ? C.streak + 1 : 0;
   C.up_since = 0;
   if (C.state == 0)
      cap_poll_go();
   if (C.state == 3 && C.streak >= 10) {
      /* Recording starts with the next upscale. */
      C.state = 1;
      C.n = C.up_n = C.ahead = 0;
      C.ev_base = C.ev ? C.ev.signaledValue : 0;
      fprintf(stderr, "[nivovk-fgcap] recording %s\n", C.clip);
      pthread_mutex_unlock(&C.mu);
      return;
   }
   if (C.state != 1) {
      pthread_mutex_unlock(&C.mu);
      return;
   }
   if (C.up_n == C.n) {
      cap_abort("a present without its upscale");
      pthread_mutex_unlock(&C.mu);
      return;
   }
   id<MTLTexture> tex = ((id<CAMetalDrawable>)drawable).texture;
   MTLPixelFormat pf = tex.pixelFormat;
   bool fmt_ok = pf == MTLPixelFormatRGB10A2Unorm || pf == MTLPixelFormatBGR10A2Unorm ||
                 pf == MTLPixelFormatBGRA8Unorm || pf == MTLPixelFormatBGRA8Unorm_sRGB ||
                 pf == MTLPixelFormatRGBA8Unorm || pf == MTLPixelFormatRGBA8Unorm_sRGB;
   if (!tex || tex.framebufferOnly || !fmt_ok || tex.device != C.dev) {
      fprintf(stderr, "[nivovk-fgcap] drawable fmt %lu framebufferOnly %d: not supported\n",
              (unsigned long)pf, tex ? (int)tex.framebufferOnly : -1);
      cap_abort("unsupported drawable");
      pthread_mutex_unlock(&C.mu);
      return;
   }
   uint32_t cw = (uint32_t)tex.width, ch = (uint32_t)tex.height;
   if (C.n == 0) {
      C.cw0 = cw;
      C.ch0 = ch;
   } else if (cw != C.cw0 || ch != C.ch0) {
      cap_abort("drawable size changed");
      pthread_mutex_unlock(&C.mu);
      return;
   }
   struct cap_frame *f = &C.f[C.n];
   size_t len = (size_t)cw * ch * 4;
   if (!cap_buffer(&f->col, len)) {
      cap_abort("out of memory");
      pthread_mutex_unlock(&C.mu);
      return;
   }
   bool seen = false;
   for (unsigned k = 0; k < C.nseen; k++)
      if (C.seen[k] == (__bridge void *)tex)
         seen = true;
   if (!seen) {
      if (C.nseen == CAP_MAX_DRAWABLES) {
         /* Drawables are recycled; a new one means old ones are gone. */
         [C.rs removeAllAllocations];
         C.nseen = 0;
         for (unsigned i = 0; i < CAP_N; i++) {
            if (C.f[i].dep) [C.rs addAllocation:C.f[i].dep];
            if (C.f[i].mot) [C.rs addAllocation:C.f[i].mot];
            if (C.f[i].col) [C.rs addAllocation:C.f[i].col];
         }
      }
      C.seen[C.nseen++] = (__bridge void *)tex;
      [C.rs addAllocation:tex];
      [C.rs commit];
   }
   unsigned i = C.n;
   if (!C.al[i])
      C.al[i] = [C.dev newCommandAllocator];
   if (!C.cb[i])
      C.cb[i] = [C.dev newCommandBuffer];
   if (!C.al[i] || !C.cb[i]) {
      cap_abort("no command buffer");
      pthread_mutex_unlock(&C.mu);
      return;
   }
   id<MTL4CommandQueue> q = queue;
   [C.al[i] reset];
   [C.cb[i] beginCommandBufferWithAllocator:C.al[i]];
   [C.cb[i] useResidencySet:C.rs];
   id<MTL4ComputeCommandEncoder> ce = [C.cb[i] computeCommandEncoder];
   [ce barrierAfterQueueStages:MTLStageAll beforeStages:MTLStageBlit visibilityOptions:MTL4VisibilityOptionDevice];
   [ce copyFromTexture:tex sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
            sourceSize:MTLSizeMake(cw, ch, 1) toBuffer:f->col destinationOffset:0
destinationBytesPerRow:cw * 4 destinationBytesPerImage:len options:MTLBlitOptionNone];
   [ce barrierAfterStages:MTLStageBlit beforeQueueStages:MTLStageAll visibilityOptions:MTL4VisibilityOptionDevice];
   [ce endEncoding];
   [C.cb[i] endCommandBuffer];
   id<MTL4CommandBuffer> cbs[1] = { C.cb[i] };
   [q commit:cbs count:1];
   [q signalEvent:C.ev value:C.ev_base + i + 1];
   f->cw = cw;
   f->ch = ch;
   f->cfmt = pf;
   f->pr_ns = cap_ns();
   C.n++;
   if (C.n == CAP_N) {
      C.state = 2;
      pthread_t th;
      if (pthread_create(&th, NULL, cap_writer, NULL) == 0)
         pthread_detach(th);
      else
         cap_abort("no writer thread");
   }
   pthread_mutex_unlock(&C.mu);
}
