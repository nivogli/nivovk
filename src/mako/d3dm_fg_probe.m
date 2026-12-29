/*
 * NivoVK D3DMetal frame-generation probe (NIVOVK_FG_PROBE=1)
 * Copyright 2026 Sercan Firat, Nivogli · SPDX-License-Identifier: Apache-2.0
 *
 * Logs, without changing any image, what a D3DMetal game hands MetalFX and
 * how that lines up with its presents: which scaler creators it uses (Metal 4
 * or Metal 3), the scaler's textures, formats, sizes, jitter and motion scale,
 * whether it ever creates a MetalFX frame interpolator (and gives it a HUD
 * texture), and how many upscales come before each present. Lines start with
 * [nivovk-fgprobe]; a summary every 10 s.
 */

#import <Metal/Metal.h>
#import <MetalFX/MetalFX.h>
#import <objc/runtime.h>
#import <pthread.h>
#import <stdatomic.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>
#import <time.h>

#include "d3dm_fg_probe.h"
#include "mfx_depth.h"

static bool g_on;
static pthread_mutex_t g_pmu = PTHREAD_MUTEX_INITIALIZER;

static IMP g_orig_fx_new_mtl3, g_orig_fx3_encode;
static IMP g_orig_fi_new_mtl3, g_orig_fi_new_mtl4, g_orig_fi3_encode, g_orig_fi4_encode;
static bool g_fx3_class_hooked, g_fi3_class_hooked, g_fi4_class_hooked;

/* Counted since the last summary, under g_pmu. */
static struct {
   uint64_t t0_ns;
   unsigned presents, presents_mtl4, presents_proxy;
   unsigned up_mtl4, up_mtl4_fsr4, up_mtl3, interp_mtl4, interp_mtl3;
   unsigned per_present[3]; /* 0, 1, 2+ upscales before a present */
   unsigned same_thread;
   double gap_ms_sum; /* last upscale to present */
   unsigned gap_n;
} g_s;
static unsigned g_up_since_present;
static uint64_t g_last_up_ns;
static mach_port_t g_last_up_thread;
static bool g_logged_present, g_logged_up4, g_logged_up3, g_logged_fi;

static uint64_t probe_ns(void)
{
   struct timespec ts;
   clock_gettime(CLOCK_MONOTONIC, &ts);
   return (uint64_t)ts.tv_sec * 1000000000ull + (uint64_t)ts.tv_nsec;
}

bool d3dm_probe_on(void) { return g_on; }

static void probe_tex(const char *name, id<MTLTexture> t)
{
   if (!t) {
      fprintf(stderr, "[nivovk-fgprobe]   %s: none\n", name);
      return;
   }
   fprintf(stderr, "[nivovk-fgprobe]   %s: %lux%lu fmt %lu usage 0x%lx storage %lu\n", name,
           (unsigned long)t.width, (unsigned long)t.height, (unsigned long)t.pixelFormat,
           (unsigned long)t.usage, (unsigned long)t.storageMode);
}

static void probe_scaler_details(id<MTLFXTemporalScalerBase> s, const char *api)
{
   fprintf(stderr, "[nivovk-fgprobe] upscale (%s, %s): input %lux%lu output %lux%lu jitter %.3f,%.3f "
           "mv scale %.3f,%.3f depth reversed %d reset %d pre-exposure %.3f\n",
           api, class_getName(object_getClass(s)),
           (unsigned long)s.inputContentWidth, (unsigned long)s.inputContentHeight,
           (unsigned long)s.outputWidth, (unsigned long)s.outputHeight,
           s.jitterOffsetX, s.jitterOffsetY, s.motionVectorScaleX, s.motionVectorScaleY,
           mfx_depth_reversed(s) ? 1 : 0, s.reset ? 1 : 0, s.preExposure);
   probe_tex("color", s.colorTexture);
   probe_tex("depth", s.depthTexture);
   probe_tex("motion", s.motionTexture);
   probe_tex("output", s.outputTexture);
   probe_tex("exposure", s.exposureTexture);
}

void d3dm_probe_upscale(id scaler, bool mtl4, bool fsr4)
{
   if (!g_on || !scaler)
      return;
   pthread_mutex_lock(&g_pmu);
   if (mtl4) {
      g_s.up_mtl4++;
      if (fsr4)
         g_s.up_mtl4_fsr4++;
   } else {
      g_s.up_mtl3++;
   }
   g_up_since_present++;
   g_last_up_ns = probe_ns();
   g_last_up_thread = pthread_mach_thread_np(pthread_self());
   bool *logged = mtl4 ? &g_logged_up4 : &g_logged_up3;
   bool first = !*logged;
   *logged = true;
   pthread_mutex_unlock(&g_pmu);
   if (first)
      probe_scaler_details((id<MTLFXTemporalScalerBase>)scaler, mtl4 ? "Metal 4" : "Metal 3");
}

static void probe_summary(uint64_t t)
{
   double s = (double)(t - g_s.t0_ns) * 1e-9;
   fprintf(stderr, "[nivovk-fgprobe] %.1fs: presents %u (Metal 4 %u, proxy %u), upscales Metal 4 %u "
           "(FSR 4 %u) Metal 3 %u, interpolations Metal 4 %u Metal 3 %u; upscales before a present "
           "0:%u 1:%u 2+:%u; same thread %u; upscale to present %.2f ms\n",
           s, g_s.presents, g_s.presents_mtl4, g_s.presents_proxy, g_s.up_mtl4, g_s.up_mtl4_fsr4,
           g_s.up_mtl3, g_s.interp_mtl4, g_s.interp_mtl3, g_s.per_present[0], g_s.per_present[1],
           g_s.per_present[2], g_s.same_thread, g_s.gap_n ? g_s.gap_ms_sum / g_s.gap_n : 0.0);
   memset(&g_s, 0, sizeof(g_s));
   g_s.t0_ns = t;
}

void d3dm_probe_present(id<MTLTexture> tex, bool mtl4, bool proxy)
{
   if (!g_on)
      return;
   uint64_t t = probe_ns();
   pthread_mutex_lock(&g_pmu);
   if (!g_s.t0_ns)
      g_s.t0_ns = t;
   g_s.presents++;
   g_s.presents_mtl4 += mtl4;
   g_s.presents_proxy += proxy;
   g_s.per_present[g_up_since_present < 2 ? g_up_since_present : 2]++;
   if (g_up_since_present) {
      g_s.gap_ms_sum += (double)(t - g_last_up_ns) * 1e-6;
      g_s.gap_n++;
      g_s.same_thread += g_last_up_thread == pthread_mach_thread_np(pthread_self());
   }
   g_up_since_present = 0;
   bool first = !g_logged_present;
   g_logged_present = true;
   if (t - g_s.t0_ns >= 10000000000ull)
      probe_summary(t);
   pthread_mutex_unlock(&g_pmu);
   if (first) {
      fprintf(stderr, "[nivovk-fgprobe] first present (%s, %s):\n", mtl4 ? "Metal 4" : "Metal 3",
              proxy ? "proxy" : "real drawable");
      probe_tex("image", tex);
   }
}

/* Metal 3 scaler: the creator without a compiler, then its class's encode. */
static void hook_fx3_encode(id self, SEL cmd, id<MTLCommandBuffer> cb)
{
   d3dm_probe_upscale(self, false, false);
   ((void (*)(id, SEL, id))g_orig_fx3_encode)(self, cmd, cb);
}

static id hook_fx_new_mtl3(id self, SEL cmd, id<MTLDevice> dev)
{
   id sc = ((id (*)(id, SEL, id))g_orig_fx_new_mtl3)(self, cmd, dev);
   if (!sc)
      return sc;
   pthread_mutex_lock(&g_pmu);
   /* A class the Metal 4 hook already wraps takes Metal 4 command buffers:
    * leave it alone. */
   if (!g_fx3_class_hooked && !strstr(class_getName(object_getClass(sc)), "M4FX")) {
      Method m = class_getInstanceMethod(object_getClass(sc), @selector(encodeToCommandBuffer:));
      if (m) {
         g_orig_fx3_encode = method_setImplementation(m, (IMP)hook_fx3_encode);
         g_fx3_class_hooked = true;
      }
   }
   pthread_mutex_unlock(&g_pmu);
   fprintf(stderr, "[nivovk-fgprobe] Metal 3 temporal scaler created (%s)\n",
           class_getName(object_getClass(sc)));
   return sc;
}

/* Frame interpolators (MetalFX frame generation), both creators. */
static void probe_interp(id fi, bool mtl4)
{
   pthread_mutex_lock(&g_pmu);
   if (mtl4)
      g_s.interp_mtl4++;
   else
      g_s.interp_mtl3++;
   bool first = !g_logged_fi;
   g_logged_fi = true;
   pthread_mutex_unlock(&g_pmu);
   if (!first)
      return;
   id<MTLFXFrameInterpolatorBase> b = (id<MTLFXFrameInterpolatorBase>)fi;
   fprintf(stderr, "[nivovk-fgprobe] interpolation (%s): input %lux%lu output %lux%lu ui composited %d "
           "jitter %.3f,%.3f mv scale %.3f,%.3f depth reversed %d\n",
           mtl4 ? "Metal 4" : "Metal 3", (unsigned long)b.inputWidth, (unsigned long)b.inputHeight,
           (unsigned long)b.outputWidth, (unsigned long)b.outputHeight,
           b.isUITextureComposited ? 1 : 0, b.jitterOffsetX, b.jitterOffsetY,
           b.motionVectorScaleX, b.motionVectorScaleY, mfx_depth_reversed(b) ? 1 : 0);
   probe_tex("color", b.colorTexture);
   probe_tex("prev color", b.prevColorTexture);
   probe_tex("depth", b.depthTexture);
   probe_tex("motion", b.motionTexture);
   probe_tex("ui", b.uiTexture);
   probe_tex("output", b.outputTexture);
}

static void hook_fi3_encode(id self, SEL cmd, id cb)
{
   probe_interp(self, false);
   ((void (*)(id, SEL, id))g_orig_fi3_encode)(self, cmd, cb);
}

static void hook_fi4_encode(id self, SEL cmd, id cb)
{
   probe_interp(self, true);
   ((void (*)(id, SEL, id))g_orig_fi4_encode)(self, cmd, cb);
}

static void hook_fi_class(id fi, bool mtl4)
{
   pthread_mutex_lock(&g_pmu);
   bool *hooked = mtl4 ? &g_fi4_class_hooked : &g_fi3_class_hooked;
   Class cls = object_getClass(fi);
   Method cur = class_getInstanceMethod(cls, @selector(encodeToCommandBuffer:));
   IMP ci = cur ? method_getImplementation(cur) : NULL;
   /* One class for both kinds: wrap it once. */
   if (ci == (IMP)hook_fi3_encode || ci == (IMP)hook_fi4_encode)
      *hooked = true;
   if (!*hooked) {
      Method m = class_getInstanceMethod(object_getClass(fi), @selector(encodeToCommandBuffer:));
      if (m) {
         IMP prev = method_setImplementation(m, mtl4 ? (IMP)hook_fi4_encode : (IMP)hook_fi3_encode);
         if (mtl4)
            g_orig_fi4_encode = prev;
         else
            g_orig_fi3_encode = prev;
         *hooked = true;
      }
   }
   pthread_mutex_unlock(&g_pmu);
   fprintf(stderr, "[nivovk-fgprobe] %s frame interpolator created (%s)\n",
           mtl4 ? "Metal 4" : "Metal 3", class_getName(object_getClass(fi)));
}

static id hook_fi_new_mtl3(id self, SEL cmd, id<MTLDevice> dev)
{
   id fi = ((id (*)(id, SEL, id))g_orig_fi_new_mtl3)(self, cmd, dev);
   if (fi)
      hook_fi_class(fi, false);
   return fi;
}

static id hook_fi_new_mtl4(id self, SEL cmd, id<MTLDevice> dev, id compiler)
{
   id fi = ((id (*)(id, SEL, id, id))g_orig_fi_new_mtl4)(self, cmd, dev, compiler);
   if (fi)
      hook_fi_class(fi, true);
   return fi;
}

void d3dm_probe_init(void)
{
   const char *e = getenv("NIVOVK_FG_PROBE");
   if (!e || !e[0] || strcmp(e, "0") == 0)
      return;
   g_on = true;
   Class sd = [MTLFXTemporalScalerDescriptor class];
   Method m = class_getInstanceMethod(sd, @selector(newTemporalScalerWithDevice:));
   if (m)
      g_orig_fx_new_mtl3 = method_setImplementation(m, (IMP)hook_fx_new_mtl3);
   Class fd = [MTLFXFrameInterpolatorDescriptor class];
   m = class_getInstanceMethod(fd, @selector(newFrameInterpolatorWithDevice:));
   if (m)
      g_orig_fi_new_mtl3 = method_setImplementation(m, (IMP)hook_fi_new_mtl3);
   m = class_getInstanceMethod(fd, @selector(newFrameInterpolatorWithDevice:compiler:));
   if (m)
      g_orig_fi_new_mtl4 = method_setImplementation(m, (IMP)hook_fi_new_mtl4);
   fprintf(stderr, "[nivovk-fgprobe] on: Metal 3 scaler %s, interpolator Metal 3 %s Metal 4 %s\n",
           g_orig_fx_new_mtl3 ? "hooked" : "missing", g_orig_fi_new_mtl3 ? "hooked" : "missing",
           g_orig_fi_new_mtl4 ? "hooked" : "missing");
}
