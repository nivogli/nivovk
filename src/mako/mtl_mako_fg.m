/*
 * Copyright 2026 Sercan Firat, Nivogli
 * SPDX-License-Identifier: MIT
 *
 * Out-of-process MAKO FG client bridge (Mach service XPC + IOSurface +
 * MTLSharedEvent). Connects to an unmodified external MAKOFGHost.xpc helper
 * registered via --mach-service. No MAKO runtime code, shaders, or weights
 * are linked or bundled here.
 */

#include "mtl_mako_fg.h"
#include "d3dm_fgwarp.h"

#import <Foundation/Foundation.h>
#import <IOSurface/IOSurface.h>
#import <IOSurface/IOSurfaceObjC.h>
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>

#include <math.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>

#define MAKO_DEFAULT_SERVICE "io.nivovk.mako-fg"
#define MAKO_MAX_OUTPUTS     3
#define MAKO_MAX_SURFACES    (2 + MAKO_MAX_OUTPUTS)
#define MAKO_MAX_IMAGES      16
#define MAKO_QUEUE_CAP       4

/* VkFormat / VkColorSpaceKHR numeric constants (avoids Vulkan header coupling). */
#define KK_VK_FORMAT_R8G8B8A8_UNORM             37u
#define KK_VK_FORMAT_R8G8B8A8_SRGB              43u
#define KK_VK_FORMAT_B8G8R8A8_UNORM             44u
#define KK_VK_FORMAT_B8G8R8A8_SRGB              50u
#define KK_VK_FORMAT_A2R10G10B10_UNORM_PACK32   58u
#define KK_VK_FORMAT_A2B10G10R10_UNORM_PACK32   64u
#define KK_VK_FORMAT_R16G16B16A16_SFLOAT        97u
#define KK_VK_COLOR_SPACE_SRGB_NONLINEAR        0u
#define KK_VK_COLOR_SPACE_EXTENDED_SRGB_LINEAR  1000104002u
#define KK_VK_COLOR_SPACE_BT709_NONLINEAR       1000104006u
#define KK_VK_COLOR_SPACE_HDR10_ST2084          1000104008u
#define KK_VK_COLOR_SPACE_PASS_THROUGH          1000104013u

/* MAKO FG wire protocol (public XPC ABI). */
typedef NS_ENUM(uint32_t, MAKOFGEncoding) {
   MAKOFGSDR8 = 0,
   MAKOFGSDRHighPrecision = 1,
   MAKOFGHDR10PQ = 2,
   MAKOFGHDR10Packed = 3,
   MAKOFGScRGB = 4,
};

@protocol MAKOFGHost
- (void)openVersion:(uint32_t)version
             device:(uint64_t)registryID
           encoding:(MAKOFGEncoding)encoding
           surfaces:(NSArray<IOSurface *> *)surfaces
              input:(MTLSharedEventHandle *)input
             output:(MTLSharedEventHandle *)output
               flow:(float)flow
        halfStorage:(BOOL)half
              reply:(void (^)(int pid, NSString *error))reply;
/* Since MAKO FG 1.34 */
- (void)openVersion:(uint32_t)version
             device:(uint64_t)registryID
           encoding:(MAKOFGEncoding)encoding
           surfaces:(NSArray<IOSurface *> *)surfaces
              input:(MTLSharedEventHandle *)input
             output:(MTLSharedEventHandle *)output
               flow:(float)flow
        halfStorage:(BOOL)half
     halfResolution:(BOOL)reduced
             preHUD:(BOOL)preHUD
              reply:(void (^)(int pid, NSString *error))reply;
- (void)submit:(uint64_t)sequence
         times:(NSArray<NSNumber *> *)times
      interval:(double)seconds
        period:(int)period
         reply:(void (^)(double gpuSeconds, NSString *error))reply;
@end

static NSXPCInterface *
mako_xpc_interface(void)
{
   NSXPCInterface *iface = [NSXPCInterface interfaceWithProtocol:@protocol(MAKOFGHost)];
   [iface setClasses:[NSSet setWithObjects:NSArray.class, IOSurface.class, nil]
         forSelector:@selector(openVersion:device:encoding:surfaces:input:output:flow:halfStorage:reply:)
       argumentIndex:3
             ofReply:NO];
   [iface setClasses:[NSSet setWithObjects:NSArray.class, IOSurface.class, nil]
         forSelector:@selector(openVersion:device:encoding:surfaces:input:output:flow:halfStorage:halfResolution:preHUD:reply:)
       argumentIndex:3
             ofReply:NO];
   [iface setClasses:[NSSet setWithObjects:NSArray.class, NSNumber.class, nil]
         forSelector:@selector(submit:times:interval:period:reply:)
       argumentIndex:1
             ofReply:NO];
   return iface;
}

static NSString *const kMakoShadersMSL = @""
   "#include <metal_stdlib>\n"
   "using namespace metal;\n"
   "kernel void mako_copy_in(texture2d<float, access::read> src [[texture(0)]],\n"
   "                         texture2d<float, access::write> dst [[texture(1)]],\n"
   "                         uint2 gid [[thread_position_in_grid]]) {\n"
   "   if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;\n"
   "   dst.write(src.read(gid), gid);\n"
   "}\n"
   "struct VsOut { float4 pos [[position]]; float2 uv; };\n"
   "vertex VsOut mako_present_vs(uint vid [[vertex_id]]) {\n"
   "   VsOut o;\n"
   "   float2 p = float2((vid == 1) ? 3.0f : -1.0f, (vid == 2) ? -3.0f : 1.0f);\n"
   "   o.pos = float4(p, 0.0f, 1.0f);\n"
   "   o.uv = float2((p.x + 1.0f) * 0.5f, (1.0f - p.y) * 0.5f);\n"
   "   return o;\n"
   "}\n"
   "fragment float4 mako_present_fs(VsOut in [[stage_in]],\n"
   "                                texture2d<float, access::sample> src [[texture(0)]],\n"
   "                                constant float &pq_scale [[buffer(0)]]) {\n"
   "   constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);\n"
   "   float4 v = src.sample(s, in.uv);\n"
   "   if (pq_scale > 0.0f) {\n"
   "      const float m1 = 2610.0f / 16384.0f;\n"
   "      const float m2 = (2523.0f / 4096.0f) * 128.0f;\n"
   "      const float c1 = 3424.0f / 4096.0f;\n"
   "      const float c2 = (2413.0f / 4096.0f) * 32.0f;\n"
   "      const float c3 = (2392.0f / 4096.0f) * 32.0f;\n"
   "      float3 e = clamp(v.rgb, 0.0f, 1.0f);\n"
   "      float3 pr = pow(e, float3(1.0f / m2));\n"
   "      float3 num = max(pr - c1, float3(0.0f));\n"
   "      float3 den = max(c2 - c3 * pr, float3(1e-6f));\n"
   "      float3 lin = pow(num / den, float3(1.0f / m1)) * (10000.0f * pq_scale);\n"
   "      return float4(lin, 1.0f);\n"
   "   }\n"
   "   return float4(v.rgb, 1.0f);\n"
   "}\n";

/* Race-free, leak-free reply box shared between caller and XPC reply/error blocks. */
struct mako_reply_box {
   pthread_mutex_t mu;
   pthread_cond_t cv;
   int refs;
   bool done;
   double gpu_s;
   char error[256];
};

static struct mako_reply_box *
mako_reply_box_new(void)
{
   struct mako_reply_box *b = calloc(1, sizeof(*b));
   if (!b)
      return NULL;
   pthread_mutex_init(&b->mu, NULL);
   pthread_cond_init(&b->cv, NULL);
   b->refs = 1;
   return b;
}

static void
mako_reply_box_retain(struct mako_reply_box *b)
{
   pthread_mutex_lock(&b->mu);
   b->refs++;
   pthread_mutex_unlock(&b->mu);
}

static void
mako_reply_box_release(struct mako_reply_box *b)
{
   pthread_mutex_lock(&b->mu);
   int r = --b->refs;
   pthread_mutex_unlock(&b->mu);
   if (r == 0) {
      pthread_cond_destroy(&b->cv);
      pthread_mutex_destroy(&b->mu);
      free(b);
   }
}

static void
mako_reply_box_complete_and_release_xpc(struct mako_reply_box *b, double gpu_s, const char *err)
{
   bool drop = false;
   pthread_mutex_lock(&b->mu);
   if (!b->done) {
      b->done = true;
      b->gpu_s = gpu_s;
      if (err && err[0])
         snprintf(b->error, sizeof(b->error), "%s", err);
      pthread_cond_signal(&b->cv);
      drop = true;
   }
   pthread_mutex_unlock(&b->mu);
   if (drop)
      mako_reply_box_release(b);
}

static bool
mako_reply_box_wait(struct mako_reply_box *b, int64_t timeout_ns,
                    double *out_gpu_s, char *out_err, size_t out_err_sz)
{
   struct timespec ts;
   clock_gettime(CLOCK_REALTIME, &ts);
   int64_t nsec = (int64_t)ts.tv_nsec + timeout_ns;
   ts.tv_sec += (time_t)(nsec / 1000000000ll);
   ts.tv_nsec = (long)(nsec % 1000000000ll);

   pthread_mutex_lock(&b->mu);
   while (!b->done) {
      if (pthread_cond_timedwait(&b->cv, &b->mu, &ts) != 0)
         break;
   }
   bool ok = b->done;
   if (ok) {
      if (out_gpu_s) *out_gpu_s = b->gpu_s;
      if (out_err && out_err_sz)
         snprintf(out_err, out_err_sz, "%s", b->error);
   }
   pthread_mutex_unlock(&b->mu);
   return ok;
}

__thread bool g_nivovk_mako_internal_thread = false;

struct mako_job {
   uint64_t copy_ready_val;
   id<MTLTexture> src_tex;
   id keep_drawable;
   CAMetalLayer *layer;
   uint32_t image_index;
   double dt_s;        /* actual seconds since preceding real frame */
   double hz_dt_s;     /* display refresh period (1 / hz) */
   double real_min_dur_s;
   bool allow_fg;
   mtl_mako_drawable_cb on_real_drawable;
   mtl_mako_drawable_cb on_gen_drawable;
   void *cb_ctx;
   int fgw_slot; /* d3dm_fgw_take() + 1; 0: none */
};

struct mtl_mako_session {
   id<MTLDevice> dev;
   id<MTLCommandQueue> blit_queue;

   id<MTLComputePipelineState> copy_in_pso;
   id<MTLRenderPipelineState> present_pso;
   MTLPixelFormat present_pso_fmt;

   uint32_t width, height;
   uint32_t image_count;
   float pq_scale;

   MAKOFGEncoding encoding;
   uint32_t fourcc;
   MTLPixelFormat mako_fmt;
   unsigned bpp;

   int factor;
   int period;
   float flow;
   BOOL half_storage;
   bool half_res;        /* generate at half width and height */
   bool half_res_failed; /* the helper is too old for it */
   char service_name[128];
   bool log_enabled;
   bool logged_fifo;

   /* Live ~/nr-local/ctrl.txt polling */
   char ctrl_path[512];
   bool ctrl_active;
   bool warp_active; /* fg on with fg_engine=warp: NivoFG (d3dm_fgwarp.m) */
   bool ctrl_force;
   ino_t ctrl_ino;
   time_t ctrl_mtime_sec;
   long ctrl_mtime_nsec;
   uint64_t ctrl_last_poll_ns;
   double dt_ema_s;
   double slow_s; /* fg_slow: nothing is generated for a frame that took longer */
   /* NivoFG's frames for each real one: at most warp_factor (the panel's 2x to
    * 4x), as many as fit on the screen (warp_n). */
   int warp_factor, warp_n, warp_want, warp_agree;
   uint64_t warp_report_ns;
   uint64_t show_seq;
   unsigned show_index, show_n;

   /* Stream & async open state (guarded by conn_mu). */
   pthread_mutex_t conn_mu;
   NSXPCConnection *conn;
   uint64_t open_gen;
   bool stream_open;
   bool open_in_flight;
   bool need_fresh_surfaces;
   int reconnect_attempts;
   uint64_t last_fail_ns;
   uint64_t mako_seq;

   id<MTLSharedEvent> kk_done_event;
   uint64_t kk_done_seq;

   id<MTLSharedEvent> input_ready;
   id<MTLSharedEvent> output_done;

   id<MTLSharedEvent> slot_done[2];
   uint64_t slot_done_val[2];
   id<MTLSharedEvent> out_done;
   uint64_t out_done_val;

   id<MTLSharedEvent> img_done_event;
   uint64_t img_done_seq;
   uint64_t img_done_val[MAKO_MAX_IMAGES];
   uint32_t img_pending[MAKO_MAX_IMAGES];

   IOSurface *surfaces[MAKO_MAX_SURFACES];
   id<MTLTexture> tex[MAKO_MAX_SURFACES];
   unsigned surface_count;

   /* 4-slot FIFO job ring (guarded by mu). */
   pthread_t worker;
   bool worker_started;
   pthread_mutex_t mu;
   pthread_cond_t cv_work;
   pthread_cond_t cv_space;
   bool stopping;
   struct mako_job ring[MAKO_QUEUE_CAP];
   unsigned head, tail, count;

   /* Telemetry */
   uint64_t log_start_ns;
   uint32_t stat_real;
   uint32_t stat_gen;
   uint32_t stat_fallback;
   uint32_t stat_drawable_nil;
   double stat_gpu_s;
};

static uint64_t
mako_now_ns(void)
{
   return clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
}

/* When a generated frame last went to the screen, in any session. */
static _Atomic uint64_t g_last_gen_ns;

bool
mtl_mako_generated_within(uint64_t ns)
{
   const uint64_t last = atomic_load_explicit(&g_last_gen_ns, memory_order_relaxed);
   const uint64_t now = mako_now_ns();
   return last && (now < last || now - last < ns);
}

static bool
mako_map_format(uint32_t vk_format, uint32_t vk_colorspace,
                MAKOFGEncoding *enc, uint32_t *fourcc,
                MTLPixelFormat *fmt, unsigned *bpp)
{
   switch (vk_format) {
   case KK_VK_FORMAT_B8G8R8A8_UNORM:
   case KK_VK_FORMAT_B8G8R8A8_SRGB:
      *enc = MAKOFGSDR8;
      *fourcc = 'BGRA';
      *fmt = MTLPixelFormatBGRA8Unorm;
      *bpp = 4;
      return true;
   case KK_VK_FORMAT_R8G8B8A8_UNORM:
   case KK_VK_FORMAT_R8G8B8A8_SRGB:
      *enc = MAKOFGSDR8;
      *fourcc = 'RGBA';
      *fmt = MTLPixelFormatRGBA8Unorm;
      *bpp = 4;
      return true;
   case KK_VK_FORMAT_A2R10G10B10_UNORM_PACK32:
   case KK_VK_FORMAT_A2B10G10R10_UNORM_PACK32:
      if (vk_colorspace == KK_VK_COLOR_SPACE_HDR10_ST2084) {
         *enc = MAKOFGHDR10Packed;
         *fourcc = 'l10r';
         *fmt = MTLPixelFormatBGR10A2Unorm;
         *bpp = 4;
         return true;
      }
      /* MAKOFGEncoding has no packed 10-bit SDR wire format, so allowlisted
       * 10-bit SDR swapchains route through high-precision SDR FP16 for MAKO;
       * warp frame generation still runs natively in the swapchain format. */
      if (vk_colorspace == KK_VK_COLOR_SPACE_SRGB_NONLINEAR ||
          vk_colorspace == KK_VK_COLOR_SPACE_BT709_NONLINEAR ||
          vk_colorspace == KK_VK_COLOR_SPACE_PASS_THROUGH) {
         *enc = MAKOFGSDRHighPrecision;
         *fourcc = 'RGhA';
         *fmt = MTLPixelFormatRGBA16Float;
         *bpp = 8;
         return true;
      }
      return false;
   case KK_VK_FORMAT_R16G16B16A16_SFLOAT:
      *enc = (vk_colorspace == KK_VK_COLOR_SPACE_EXTENDED_SRGB_LINEAR)
                ? MAKOFGScRGB
                : MAKOFGSDRHighPrecision;
      *fourcc = 'RGhA';
      *fmt = MTLPixelFormatRGBA16Float;
      *bpp = 8;
      return true;
   default:
      return false;
   }
}

static id<MTLTexture>
mako_raw_unorm_view(id<MTLTexture> tex)
{
   MTLPixelFormat f = tex.pixelFormat;
   if (f == MTLPixelFormatBGRA8Unorm_sRGB)
      return [tex newTextureViewWithPixelFormat:MTLPixelFormatBGRA8Unorm];
   if (f == MTLPixelFormatRGBA8Unorm_sRGB)
      return [tex newTextureViewWithPixelFormat:MTLPixelFormatRGBA8Unorm];
   return [tex retain];
}

static bool
mako_alloc_surfaces(struct mtl_mako_session *s)
{
   IOSurface *new_surfs[MAKO_MAX_SURFACES] = {0};
   id<MTLTexture> new_tex[MAKO_MAX_SURFACES] = {0};
   for (unsigned i = 0; i < MAKO_MAX_SURFACES; i++) {
      IOSurface *surf = [[IOSurface alloc] initWithProperties:@{
         IOSurfacePropertyKeyWidth: @(s->width),
         IOSurfacePropertyKeyHeight: @(s->height),
         IOSurfacePropertyKeyPixelFormat: @(s->fourcc),
         IOSurfacePropertyKeyBytesPerElement: @(s->bpp),
      }];
      if (!surf)
         goto fail;
      MTLTextureDescriptor *desc =
         [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:s->mako_fmt
                                                            width:s->width
                                                           height:s->height
                                                        mipmapped:NO];
      desc.storageMode = MTLStorageModeShared;
      desc.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite | MTLTextureUsagePixelFormatView;
      id<MTLTexture> t = [s->dev newTextureWithDescriptor:desc
                                                iosurface:(__bridge IOSurfaceRef)surf
                                                    plane:0];
      if (!t) {
         [surf release];
         goto fail;
      }
      new_surfs[i] = surf;
      new_tex[i] = t;
   }

   /* Drain blit_queue before releasing previous surfaces. */
   if (s->surface_count > 0 && s->blit_queue) {
      id<MTLCommandBuffer> drain = [s->blit_queue commandBuffer];
      [drain commit];
      [drain waitUntilCompleted];
   }
   for (unsigned i = 0; i < s->surface_count; i++) {
      [s->tex[i] release];
      [s->surfaces[i] release];
   }
   for (unsigned i = 0; i < MAKO_MAX_SURFACES; i++) {
      s->surfaces[i] = new_surfs[i];
      s->tex[i] = new_tex[i];
   }
   s->surface_count = MAKO_MAX_SURFACES;
   s->slot_done_val[0] = 0;
   s->slot_done_val[1] = 0;
   s->out_done_val = 0;
   s->need_fresh_surfaces = false;
   return true;

fail:
   for (unsigned i = 0; i < MAKO_MAX_SURFACES; i++) {
      [new_tex[i] release];
      [new_surfs[i] release];
   }
   return false;
}

static id<MTLRenderPipelineState>
mako_get_present_pso(struct mtl_mako_session *s, MTLPixelFormat dst_fmt)
{
   if (s->present_pso && s->present_pso_fmt == dst_fmt)
      return s->present_pso;

   NSError *err = nil;
   id<MTLLibrary> lib = [s->dev newLibraryWithSource:kMakoShadersMSL options:nil error:&err];
   if (!lib) {
      fprintf(stderr, "[kk-mako-fg] shader compile failed: %s\n",
              err ? err.localizedDescription.UTF8String : "unknown");
      return nil;
   }
   id<MTLFunction> vs = [lib newFunctionWithName:@"mako_present_vs"];
   id<MTLFunction> fs = [lib newFunctionWithName:@"mako_present_fs"];
   MTLRenderPipelineDescriptor *desc = [[MTLRenderPipelineDescriptor alloc] init];
   desc.vertexFunction = vs;
   desc.fragmentFunction = fs;
   desc.colorAttachments[0].pixelFormat = dst_fmt;
   id<MTLRenderPipelineState> pso = [s->dev newRenderPipelineStateWithDescriptor:desc error:&err];
   [desc release];
   [vs release];
   [fs release];
   [lib release];
   if (!pso) {
      fprintf(stderr, "[kk-mako-fg] present PSO failed: %s\n",
              err ? err.localizedDescription.UTF8String : "unknown");
      return nil;
   }
   [s->present_pso release];
   s->present_pso = pso;
   s->present_pso_fmt = dst_fmt;
   return pso;
}

static void
mako_close_stream(struct mtl_mako_session *s)
{
   pthread_mutex_lock(&s->conn_mu);
   s->open_gen++;
   NSXPCConnection *old_conn = s->conn;
   s->conn = nil;
   s->stream_open = false;
   s->open_in_flight = false;
   s->mako_seq = 0;
   id<MTLSharedEvent> old_in = s->input_ready;
   id<MTLSharedEvent> old_out = s->output_done;
   s->input_ready = nil;
   s->output_done = nil;
   pthread_mutex_unlock(&s->conn_mu);

   if (old_conn) {
      [old_conn invalidate];
      [old_conn release];
   }
   [old_in release];
   [old_out release];
}

/* Non-blocking async open: returns true immediately when stream is ready,
 * otherwise kicks off openVersion:1 asynchronously and returns false so
 * frames pass through with zero freeze (Major 1). */
static bool
mako_stream_ready_or_start_open(struct mtl_mako_session *s)
{
   pthread_mutex_lock(&s->conn_mu);
   if (s->stream_open && s->conn) {
      pthread_mutex_unlock(&s->conn_mu);
      return true;
   }
   if (s->open_in_flight || s->stopping) {
      pthread_mutex_unlock(&s->conn_mu);
      return false;
   }
   const uint64_t now = mako_now_ns();
   if (s->reconnect_attempts >= 3 ||
       (s->last_fail_ns && (now - s->last_fail_ns) < 2000000000ull)) {
      pthread_mutex_unlock(&s->conn_mu);
      return false;
   }
   bool need_fresh = s->need_fresh_surfaces;
   pthread_mutex_unlock(&s->conn_mu);

   /* The IOSurfaces are only for MAKO's helper, NivoFG and NivoANE never read
    * them: made at the first open, and again after a timeout. */
   if ((need_fresh || s->surface_count == 0) && !mako_alloc_surfaces(s)) {
      fprintf(stderr, "[kk-mako-fg] no memory for the %ux%u surfaces\n", s->width, s->height);
      pthread_mutex_lock(&s->conn_mu);
      s->last_fail_ns = mako_now_ns();
      s->reconnect_attempts++;
      pthread_mutex_unlock(&s->conn_mu);
      return false;
   }

   id<MTLSharedEvent> in_ev = [s->dev newSharedEvent];
   id<MTLSharedEvent> out_ev = [s->dev newSharedEvent];
   if (!in_ev || !out_ev) {
      [in_ev release];
      [out_ev release];
      pthread_mutex_lock(&s->conn_mu);
      s->last_fail_ns = mako_now_ns();
      s->reconnect_attempts++;
      pthread_mutex_unlock(&s->conn_mu);
      return false;
   }

   const unsigned need_surfaces = (unsigned)(2 + (s->factor - 1));
   NSMutableArray<IOSurface *> *arr = [NSMutableArray arrayWithCapacity:need_surfaces];
   for (unsigned i = 0; i < need_surfaces; i++)
      [arr addObject:s->surfaces[i]];

   NSString *svc = [NSString stringWithUTF8String:s->service_name];
   NSXPCConnection *conn = [[NSXPCConnection alloc] initWithMachServiceName:svc options:0];
   conn.remoteObjectInterface = mako_xpc_interface();
   [conn resume];

   MTLSharedEventHandle *in_handle = [in_ev newSharedEventHandle];
   MTLSharedEventHandle *out_handle = [out_ev newSharedEventHandle];

   pthread_mutex_lock(&s->conn_mu);
   if (s->stopping) {
      pthread_mutex_unlock(&s->conn_mu);
      [in_handle release];
      [out_handle release];
      [conn invalidate];
      [conn release];
      [in_ev release];
      [out_ev release];
      return false;
   }
   uint64_t my_gen = ++s->open_gen;
   s->conn = conn;
   s->input_ready = in_ev;
   s->output_done = out_ev;
   s->open_in_flight = true;
   s->stream_open = false;
   s->mako_seq = 0;
   int req_factor = s->factor;
   int req_period = s->period;
   float req_flow = s->flow;
   BOOL req_half = s->half_storage;
   const bool req_half_res = s->half_res && !s->half_res_failed;
   pthread_mutex_unlock(&s->conn_mu);

   void (^finish_open)(int, NSString *) = ^(int pid, NSString *err) {
      NSXPCConnection *drop_conn = nil;
      id<MTLSharedEvent> drop_in = nil, drop_out = nil;
      pthread_mutex_lock(&s->conn_mu);
      if (s->open_gen == my_gen && s->open_in_flight) {
         s->open_in_flight = false;
         if (!err && pid > 0 && !s->stopping) {
            s->stream_open = true;
            s->reconnect_attempts = 0;
            fprintf(stderr, "[kk-mako-fg] connected host=%d service=%s %ux%u enc=%u factor=%d flow=%.2f period=%d half=%d half_res=%d\n",
                    pid, s->service_name, s->width, s->height, (unsigned)s->encoding,
                    req_factor, req_flow, req_period, (int)req_half,
                    (int)req_half_res);
         } else {
            fprintf(stderr, "[kk-mako-fg] open failed (service=%s): %s\n",
                    s->service_name, err ? err.UTF8String : "invalid pid");
            s->open_gen++;
            drop_conn = s->conn; s->conn = nil;
            drop_in = s->input_ready; s->input_ready = nil;
            drop_out = s->output_done; s->output_done = nil;
            s->last_fail_ns = mako_now_ns();
            s->reconnect_attempts++;
            /* A helper before 1.34 does not know the option: open the next
             * stream without it. If that fails too, the option was not the
             * reason, so ask for it again. */
            s->half_res_failed = req_half_res;
            if (req_half_res)
               fprintf(stderr, "[kk-mako-fg] trying at full resolution\n");
         }
      }
      pthread_mutex_unlock(&s->conn_mu);
      if (drop_conn) {
         [drop_conn invalidate];
         [drop_conn release];
      }
      [drop_in release];
      [drop_out release];
   };

   id<MAKOFGHost> proxy = [conn remoteObjectProxyWithErrorHandler:^(NSError *error) {
      finish_open(0, error.localizedDescription ?: @"XPC connection error");
   }];
   void (^opened)(int, NSString *) = ^(int pid, NSString *error) {
      finish_open(pid, error);
   };
   if (req_half_res) {
      /* The presented images have the HUD in them, so preHUD is off. */
      [proxy openVersion:1
                  device:s->dev.registryID
                encoding:s->encoding
                surfaces:arr
                   input:in_handle
                  output:out_handle
                    flow:req_flow
             halfStorage:req_half
          halfResolution:YES
                  preHUD:NO
                   reply:opened];
   } else {
      [proxy openVersion:1
                  device:s->dev.registryID
                encoding:s->encoding
                surfaces:arr
                   input:in_handle
                  output:out_handle
                    flow:req_flow
             halfStorage:req_half
                   reply:opened];
   }


   [in_handle release];
   [out_handle release];
   return false;
}

/* Frames to show for this real one. More than the screen can show would only
 * hold the game back, so 3x and 4x fall back as its frame rate rises. Changes
 * after WARP_AGREE frames that agree. */
#define WARP_AGREE 10
static int
warp_frames(struct mtl_mako_session *s, double hz_dt_s)
{
   if (s->warp_factor <= 2 || hz_dt_s <= 0.0 || s->dt_ema_s <= 0.0)
      return s->warp_n = 2;
   const int fit = (int)(s->dt_ema_s / hz_dt_s * 1.03);
   const int want = fit < 2 ? 2 : fit > s->warp_factor ? s->warp_factor : fit;
   s->warp_agree = want == s->warp_want ? s->warp_agree + 1 : 0;
   s->warp_want = want;
   if (s->warp_n < 2 || s->warp_n > s->warp_factor)
      s->warp_n = 2;
   if (want != s->warp_n && s->warp_agree >= WARP_AGREE) {
      fprintf(stderr, "[nivovk-fgwarp] %dx at %.1f real FPS\n", want,
              1.0 / s->dt_ema_s);
      s->warp_n = want;
   }
   return s->warp_n;
}

/* Tells NivoVK's panel how many frames are shown for each real one: fg.txt next
 * to the control file, every 2 s. */
static void
warp_report(struct mtl_mako_session *s, int shown, double hz_dt_s)
{
   const uint64_t now = mako_now_ns();
   const char *slash = strrchr(s->ctrl_path, '/');
   if (!slash || hz_dt_s <= 0.0 || s->dt_ema_s <= 0.0 ||
       now - s->warp_report_ns < 2000000000ull)
      return;
   s->warp_report_ns = now;

   char path[600], tmp[640];
   snprintf(path, sizeof(path), "%.*s/fg.txt", (int)(slash - s->ctrl_path),
            s->ctrl_path);
   snprintf(tmp, sizeof(tmp), "%s.%d", path, (int)getpid());
   FILE *fp = fopen(tmp, "w");
   if (!fp)
      return;
   const bool ok = fprintf(fp, "shown=%d real=%.0f hz=%.0f\n", shown,
                           1.0 / s->dt_ema_s, 1.0 / hz_dt_s) > 0;
   if (fclose(fp) != 0 || !ok || rename(tmp, path) != 0)
      unlink(tmp);
}

/* MESA_KK_FG_PACE_LOG: when each frame was shown, 0 if never. */
static void
fg_pace_record(uint64_t seq, unsigned index, unsigned n, double shown_s)
{
   static FILE *log;
   static dispatch_once_t once;
   dispatch_once(&once, ^{
      const char *path = getenv("MESA_KK_FG_PACE_LOG");
      log = path ? fopen(path, "w") : NULL;
      if (log)
         fprintf(log, "seq,index,n,shown_s\n");
   });
   if (log)
      fprintf(log, "%llu,%u,%u,%.6f\n", (unsigned long long)seq, index, n,
              shown_s);
}

/* Major 2: always present via fullscreen-triangle render pass (safe for
 * framebufferOnly=YES drawables, handles drawable scaling, forces opaque alpha). */
static void
mako_present_one(struct mtl_mako_session *s,
                 CAMetalLayer *layer,
                 id<MTLTexture> src_tex,
                 id<MTLSharedEvent> wait_ev,
                 uint64_t wait_val,
                 id<MTLSharedEvent> sig_ev,
                 uint64_t sig_val,
                 double min_dur_s,
                 mtl_mako_drawable_cb cb,
                 void *cb_ctx)
{
   id<CAMetalDrawable> drawable = [layer nextDrawable];
   if (!drawable) {
      s->stat_drawable_nil++;
      if (sig_ev) {
         id<MTLCommandBuffer> cb_sig = [s->blit_queue commandBuffer];
         if (wait_ev && wait_val)
            [cb_sig encodeWaitForEvent:wait_ev value:wait_val];
         [cb_sig encodeSignalEvent:sig_ev value:sig_val];
         [cb_sig commit];
      }
      if (cb)
         cb(cb_ctx, NULL);
      return;
   }

   id<MTLTexture> dst = drawable.texture;
   id<MTLCommandBuffer> cmd = [s->blit_queue commandBuffer];
   if (wait_ev && wait_val)
      [cmd encodeWaitForEvent:wait_ev value:wait_val];

   id<MTLRenderPipelineState> pso = mako_get_present_pso(s, dst.pixelFormat);
   if (pso) {
      MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
      rp.colorAttachments[0].texture = dst;
      rp.colorAttachments[0].loadAction = MTLLoadActionDontCare;
      rp.colorAttachments[0].storeAction = MTLStoreActionStore;
      id<MTLRenderCommandEncoder> enc = [cmd renderCommandEncoderWithDescriptor:rp];
      [enc setRenderPipelineState:pso];
      id<MTLTexture> src_view;
      if (dst.pixelFormat == MTLPixelFormatBGRA8Unorm_sRGB &&
          src_tex.pixelFormat == MTLPixelFormatBGRA8Unorm) {
         src_view = [src_tex newTextureViewWithPixelFormat:MTLPixelFormatBGRA8Unorm_sRGB];
      } else if (dst.pixelFormat == MTLPixelFormatRGBA8Unorm_sRGB &&
                 src_tex.pixelFormat == MTLPixelFormatRGBA8Unorm) {
         src_view = [src_tex newTextureViewWithPixelFormat:MTLPixelFormatRGBA8Unorm_sRGB];
      } else if (dst.pixelFormat == MTLPixelFormatBGRA8Unorm_sRGB &&
                 src_tex.pixelFormat == MTLPixelFormatBGRA8Unorm_sRGB) {
         src_view = [src_tex retain];
      } else if (dst.pixelFormat == MTLPixelFormatRGBA8Unorm_sRGB &&
                 src_tex.pixelFormat == MTLPixelFormatRGBA8Unorm_sRGB) {
         src_view = [src_tex retain];
      } else {
         src_view = mako_raw_unorm_view(src_tex);
      }
      if (!src_view) src_view = mako_raw_unorm_view(src_tex);
      [enc setFragmentTexture:src_view atIndex:0];
      float scale = s->pq_scale;
      [enc setFragmentBytes:&scale length:sizeof(scale) atIndex:0];
      [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
      [enc endEncoding];
      [src_view release];
   }

   if (sig_ev)
      [cmd encodeSignalEvent:sig_ev value:sig_val];

   if (cb)
      cb(cb_ctx, (__bridge void *)drawable);

   static int pace_log = -1;
   if (pace_log < 0)
      pace_log = getenv("MESA_KK_FG_PACE_LOG") != NULL;
   if (pace_log) {
      const uint64_t seq = s->show_seq;
      const unsigned index = s->show_index, n = s->show_n;
      [drawable addPresentedHandler:^(id<MTLDrawable> d) {
         fg_pace_record(seq, index, n, d.presentedTime);
      }];
   }

   if (min_dur_s > 0.0)
      [cmd presentDrawable:drawable afterMinimumDuration:min_dur_s];
   else
      [cmd presentDrawable:drawable];

   [cmd commit];
}

static void
mako_log_maybe(struct mtl_mako_session *s)
{
   if (!s->log_enabled)
      return;
   const uint64_t now = mako_now_ns();
   if (!s->log_start_ns) {
      s->log_start_ns = now;
      return;
   }
   const uint64_t elapsed = now - s->log_start_ns;
   if (elapsed < 5000000000ull)
      return;
   const double sec = (double)elapsed * 1e-9;
   fprintf(stderr,
           "[kk-mako-fg] %.1f s: real %u (%.1f/s) gen %u (%.1f/s) total %.1f/s, "
           "mako_gpu %.2f ms, fallbacks %u, drawable_nil %u\n",
           sec, s->stat_real, s->stat_real / sec,
           s->stat_gen, s->stat_gen / sec,
           (s->stat_real + s->stat_gen) / sec,
           s->stat_gen ? (s->stat_gpu_s * 1000.0 / s->stat_real) : 0.0,
           s->stat_fallback, s->stat_drawable_nil);
   s->log_start_ns = now;
   s->stat_real = s->stat_gen = s->stat_fallback = s->stat_drawable_nil = 0;
   s->stat_gpu_s = 0.0;
}

/* As in the driver (mtl_nr.m). */
#define FG_SLOW_DEFAULT_S 0.10

static void
mako_poll_ctrl(struct mtl_mako_session *s)
{
   if (s->ctrl_force || !s->ctrl_path[0])
      return;
   const uint64_t now = mako_now_ns();
   if (s->ctrl_last_poll_ns && (now - s->ctrl_last_poll_ns) < 100000000ull)
      return;
   s->ctrl_last_poll_ns = now;

   struct stat st;
   if (stat(s->ctrl_path, &st) != 0)
      return;
   if (st.st_ino == s->ctrl_ino &&
       st.st_mtimespec.tv_sec == s->ctrl_mtime_sec &&
       st.st_mtimespec.tv_nsec == s->ctrl_mtime_nsec)
      return;

   s->ctrl_ino = st.st_ino;
   s->ctrl_mtime_sec = st.st_mtimespec.tv_sec;
   s->ctrl_mtime_nsec = st.st_mtimespec.tv_nsec;

   FILE *fp = fopen(s->ctrl_path, "r");
   if (!fp)
      return;

   bool fg_on = true;
   bool eng_mako = true;
   bool eng_warp = false;
   int new_warp_factor = 2;
   int new_factor = s->factor;
   int new_period = s->period;
   float new_flow = s->flow;
   bool new_half_res = s->half_res;
   double new_slow_s = FG_SLOW_DEFAULT_S;

   char line[256];
   while (fgets(line, sizeof(line), fp)) {
      char *eq = strchr(line, '=');
      if (!eq)
         continue;
      *eq = '\0';
      char *k = line;
      char *v = eq + 1;
      while (*k == ' ' || *k == '\t') k++;
      char *ke = k + strlen(k);
      while (ke > k && (ke[-1] == ' ' || ke[-1] == '\t')) *--ke = '\0';
      while (*v == ' ' || *v == '\t') v++;
      char *ve = v + strlen(v);
      while (ve > v && (ve[-1] == '\n' || ve[-1] == '\r' || ve[-1] == ' ' || ve[-1] == '\t'))
         *--ve = '\0';

      if (strcmp(k, "fg") == 0)
         fg_on = !(strcmp(v, "off") == 0 || strcmp(v, "0") == 0);
      else if (strcmp(k, "fg_engine") == 0)
      {
         eng_mako = (strcmp(v, "mako") == 0);
         eng_warp = (strcmp(v, "warp") == 0);
      } else if (strcmp(k, "mako_factor") == 0) {
         int f = atoi(v);
         if (f == 2 || f == 4)
            new_factor = f;
      } else if (strcmp(k, "warp_factor") == 0) {
         int f = atoi(v);
         if (f >= 2 && f <= 4)
            new_warp_factor = f;
      } else if (strcmp(k, "mako_period") == 0) {
         int p = atoi(v);
         if (p >= 1 && p <= 4)
            new_period = p;
      } else if (strcmp(k, "mako_flow") == 0) {
         float fl = (float)atof(v);
         if (isfinite(fl) && fl >= 0.25f && fl <= 1.0f)
            new_flow = fl;
      } else if (strcmp(k, "mako_res") == 0) {
         new_half_res = strcmp(v, "half") == 0;
      } else if (strcmp(k, "fg_slow") == 0) {
         const double ms = atof(v);
         if (isfinite(ms) && ms > 0.0)
            new_slow_s = ms * 1e-3;
      }
   }
   fclose(fp);

   bool want_active = fg_on && eng_mako;
   bool need_reopen = (new_factor != s->factor) ||
                      (fabsf(new_flow - s->flow) > 0.005f) ||
                      new_half_res != s->half_res;
   if (want_active != s->ctrl_active || need_reopen || new_period != s->period) {
      fprintf(stderr, "[kk-mako-fg] ctrl.txt: active=%d factor=%d flow=%.2f period=%d res=%s\n",
              (int)want_active, new_factor, new_flow, new_period,
              new_half_res ? "half" : "full");
   }
   s->ctrl_active = want_active;
   if ((fg_on && eng_warp) != s->warp_active)
      fprintf(stderr, "[kk-mako-fg] ctrl.txt: NivoFG %s\n", (fg_on && eng_warp) ? "on" : "off");
   s->warp_active = fg_on && eng_warp;
   s->warp_factor = new_warp_factor;
   s->factor = new_factor;
   s->period = new_period;
   s->flow = new_flow;
   s->half_res = new_half_res;
   s->slow_s = new_slow_s;
   if (need_reopen) {
      mako_close_stream(s);
      pthread_mutex_lock(&s->conn_mu);
      s->reconnect_attempts = 0;
      s->last_fail_ns = 0;
      s->half_res_failed = false;
      pthread_mutex_unlock(&s->conn_mu);
   }
}

static void
mako_process_job(struct mtl_mako_session *s, struct mako_job *j)
{
   @autoreleasepool {
      mako_poll_ctrl(s);

      if (j->dt_s > 0.004 && j->dt_s < 0.15)
         s->dt_ema_s = (s->dt_ema_s > 0.0) ? (s->dt_ema_s * 0.85 + j->dt_s * 0.15) : j->dt_s;

      if (!j->allow_fg && s->ctrl_active && !s->logged_fifo) {
         s->logged_fifo = true;
         fprintf(stderr, "[kk-mako-fg] FIFO present mode active; FG requires IMMEDIATE/MAILBOX (passthrough)\n");
      }

      /* After a stutter the two frames are far apart: a frame between them looks
       * wrong and only delays the real one. */
      const bool slow = j->dt_s > (s->slow_s > 0.0 ? s->slow_s : FG_SLOW_DEFAULT_S);

      const uint32_t img = j->image_index;
      pthread_mutex_lock(&s->mu);
      uint64_t img_sig_val = ++s->img_done_seq;
      s->img_done_val[img] = img_sig_val;
      pthread_mutex_unlock(&s->mu);

      if (j->allow_fg && s->warp_active && !j->keep_drawable) {
         struct d3dm_fgw_out o;
         const int n = warp_frames(s, j->hz_dt_s);
         if (d3dm_fgw_frame(j->fgw_slot - 1, j->src_tex, s->kk_done_event, j->copy_ready_val,
                            s->img_done_event, img_sig_val, slow ? 0 : (unsigned)(n - 1), &o)) {
            pthread_mutex_lock(&s->mu);
            if (s->img_pending[img] > 0)
               s->img_pending[img]--;
            pthread_mutex_unlock(&s->mu);
            double hold = j->real_min_dur_s;
            s->show_seq++;
            s->show_n = o.gens + 1;
            if (o.gens) {
               atomic_store_explicit(&g_last_gen_ns, mako_now_ns(), memory_order_relaxed);
               const double hz_dt = (j->hz_dt_s > 0.002) ? j->hz_dt_s : (1.0 / 60.0);
               hold = hz_dt * 0.80;
               if (s->dt_ema_s > 0.0) {
                  hold = (s->dt_ema_s / 2.0) * 0.80;
                  if (hold < 0.003) hold = 0.003;
                  if (hold > 0.04) hold = 0.04;
               }
               /* From 3x on nearly every refresh shows a new frame: less than one
                * refresh between two of them would put both into the same one. */
               if (o.gens > 1)
                  hold = hz_dt * 0.95;
               if (s->warp_factor > 2)
                  warp_report(s, (int)o.gens + 1, j->hz_dt_s);
               for (unsigned g = 0; g < o.gens; g++) {
                  s->stat_gen++;
                  s->show_index = g + 1;
                  mako_present_one(s, j->layer, o.gen[g], o.gen_ev, o.gen_val[g],
                                   o.gen_free, o.gen_free_val[g], o.gens > 1 ? hold : 0.0,
                                   j->on_gen_drawable, j->cb_ctx);
               }
            }
            s->show_index = s->show_n;
            s->stat_real++;
            mako_present_one(s, j->layer, o.real, o.real_ev, o.real_val,
                             o.real_free, o.real_free_val, hold, j->on_real_drawable, j->cb_ctx);
            return;
         }
      } else if (j->fgw_slot) {
         d3dm_fgw_drop(j->fgw_slot - 1);
      }

      bool can_fg = j->allow_fg && s->ctrl_active && mako_stream_ready_or_start_open(s);
      if (!can_fg) {
         s->stat_fallback++;
         s->stat_real++;
         if (j->keep_drawable && j->on_real_drawable) {
            j->on_real_drawable(j->cb_ctx, (__bridge void *)j->keep_drawable);
         } else {
            mako_present_one(s, j->layer, j->src_tex,
                             s->kk_done_event, j->copy_ready_val,
                             s->img_done_event, img_sig_val,
                             j->real_min_dur_s,
                             j->on_real_drawable, j->cb_ctx);
         }
         pthread_mutex_lock(&s->mu);
         if (s->img_pending[img] > 0)
            s->img_pending[img]--;
         pthread_mutex_unlock(&s->mu);
         mako_log_maybe(s);
         return;
      }

      pthread_mutex_lock(&s->conn_mu);
      NSXPCConnection *conn = [s->conn retain];
      id<MTLSharedEvent> in_ev = [s->input_ready retain];
      id<MTLSharedEvent> out_ev = [s->output_done retain];
      uint64_t seq = ++s->mako_seq;
      pthread_mutex_unlock(&s->conn_mu);

      if (!conn || !in_ev || !out_ev) {
         [conn release]; [in_ev release]; [out_ev release];
         s->stat_fallback++;
         s->stat_real++;
         if (j->keep_drawable && j->on_real_drawable) {
            j->on_real_drawable(j->cb_ctx, (__bridge void *)j->keep_drawable);
         } else {
            mako_present_one(s, j->layer, j->src_tex,
                             s->kk_done_event, j->copy_ready_val,
                             s->img_done_event, img_sig_val,
                             j->real_min_dur_s,
                             j->on_real_drawable, j->cb_ctx);
         }
         pthread_mutex_lock(&s->mu);
         if (s->img_pending[img] > 0)
            s->img_pending[img]--;
         pthread_mutex_unlock(&s->mu);
         return;
      }

      const unsigned slot = (unsigned)((seq - 1) % 2);
      id<MTLTexture> dst_in = s->tex[slot];

      id<MTLCommandBuffer> copy_cb = [s->blit_queue commandBuffer];
      [copy_cb encodeWaitForEvent:s->kk_done_event value:j->copy_ready_val];
      if (s->slot_done_val[slot] > 0)
         [copy_cb encodeWaitForEvent:s->slot_done[slot] value:s->slot_done_val[slot]];
      if (s->out_done_val > 0)
         [copy_cb encodeWaitForEvent:s->out_done value:s->out_done_val];

      id<MTLTexture> src_view = mako_raw_unorm_view(j->src_tex);
      if (src_view.pixelFormat == dst_in.pixelFormat &&
          src_view.width >= s->width && src_view.height >= s->height) {
         id<MTLBlitCommandEncoder> blit = [copy_cb blitCommandEncoder];
         [blit copyFromTexture:src_view
                   sourceSlice:0
                   sourceLevel:0
                  sourceOrigin:MTLOriginMake(0, 0, 0)
                    sourceSize:MTLSizeMake(s->width, s->height, 1)
                     toTexture:dst_in
              destinationSlice:0
              destinationLevel:0
             destinationOrigin:MTLOriginMake(0, 0, 0)];
         [blit endEncoding];
      } else {
         id<MTLComputeCommandEncoder> enc = [copy_cb computeCommandEncoder];
         [enc setComputePipelineState:s->copy_in_pso];
         [enc setTexture:src_view atIndex:0];
         [enc setTexture:dst_in atIndex:1];
         MTLSize tg = MTLSizeMake(16, 16, 1);
         MTLSize grid = MTLSizeMake((s->width + 15) / 16, (s->height + 15) / 16, 1);
         [enc dispatchThreadgroups:grid threadsPerThreadgroup:tg];
         [enc endEncoding];
      }
      [src_view release];

      [copy_cb encodeSignalEvent:s->img_done_event value:img_sig_val];
      [copy_cb encodeSignalEvent:in_ev value:seq];
      [copy_cb commit];

      pthread_mutex_lock(&s->mu);
      if (s->img_pending[img] > 0)
         s->img_pending[img]--;
      pthread_mutex_unlock(&s->mu);

      NSMutableArray<NSNumber *> *times = [NSMutableArray array];
      if (seq > 1 && !slow) {
         for (int p = 1; p < s->factor; p++)
            [times addObject:@((float)p / (float)s->factor)];
      }

      const bool direct_real = (j->keep_drawable && j->on_real_drawable);
      struct mako_reply_box *box = mako_reply_box_new();
      if (!box) {
         if (direct_real) {
            j->on_real_drawable(j->cb_ctx, (__bridge void *)j->keep_drawable);
         } else {
            const uint64_t slot_sig_val = ++s->slot_done_val[slot];
            mako_present_one(s, j->layer, dst_in, in_ev, seq,
                             s->slot_done[slot], slot_sig_val, j->real_min_dur_s,
                             j->on_real_drawable, j->cb_ctx);
         }
         [conn release]; [in_ev release]; [out_ev release];
         return;
      }

      mako_reply_box_retain(box); /* single XPC ref released by whichever handler fires first */

      id<MAKOFGHost> proxy = [conn remoteObjectProxyWithErrorHandler:^(NSError *error) {
         mako_reply_box_complete_and_release_xpc(box, 0.0, error ? error.localizedDescription.UTF8String : "XPC error");
      }];
      [proxy submit:seq
              times:times
           interval:(j->dt_s > 0.0 ? j->dt_s : 0.0)
             period:s->period
              reply:^(double gpuSeconds, NSString *error) {
         mako_reply_box_complete_and_release_xpc(box, gpuSeconds, error ? error.UTF8String : NULL);
      }];

      const int64_t wait_ns = (seq <= 2) ? (5ll * NSEC_PER_SEC) : (1200ll * NSEC_PER_MSEC);
      double gpu_s = 0.0;
      char err_buf[256] = {0};
      bool got_reply = mako_reply_box_wait(box, wait_ns, &gpu_s, err_buf, sizeof(err_buf));
      mako_reply_box_release(box); /* caller ref */

      const uint64_t slot_sig_val = direct_real ? 0 : ++s->slot_done_val[slot];

      if (!got_reply || err_buf[0] != '\0') {
         fprintf(stderr, "[kk-mako-fg] submit seq=%llu failed: %s\n",
                 (unsigned long long)seq, got_reply ? err_buf : "timeout");
         s->stat_fallback++;
         s->stat_real++;
         if (direct_real) {
            j->on_real_drawable(j->cb_ctx, (__bridge void *)j->keep_drawable);
         } else {
            mako_present_one(s, j->layer, dst_in,
                             in_ev, seq,
                             s->slot_done[slot], slot_sig_val,
                             j->real_min_dur_s,
                             j->on_real_drawable, j->cb_ctx);
         }
         [conn release]; [in_ev release]; [out_ev release];
         mako_close_stream(s);
         pthread_mutex_lock(&s->conn_mu);
         s->last_fail_ns = mako_now_ns();
         s->reconnect_attempts++;
         if (!got_reply)
            s->need_fresh_surfaces = true; /* Major 4: don't reuse surfaces after timeout */
         pthread_mutex_unlock(&s->conn_mu);
         mako_log_maybe(s);
         return;
      }

      s->stat_gpu_s += gpu_s;

      const double hz_dt = (j->hz_dt_s > 0.002) ? j->hz_dt_s : (1.0 / 60.0);
      double slice_hold_s = hz_dt * 0.80;
      if (s->dt_ema_s > 0.0 && s->factor > 1) {
         double h = (s->dt_ema_s / (double)s->factor) * 0.80;
         if (h < 0.003) h = 0.003;
         if (h > 0.04) h = 0.04;
         slice_hold_s = h;
      }
      if ((s->factor >= 4 || direct_real) && slice_hold_s > hz_dt * 0.80)
         slice_hold_s = hz_dt * 0.80;

      if (times.count)
         atomic_store_explicit(&g_last_gen_ns, mako_now_ns(), memory_order_relaxed);
      for (NSUInteger i = 0; i < times.count; i++) {
         s->stat_gen++;
         const bool last_gen = (i + 1 == times.count);
         uint64_t out_sig = last_gen ? ++s->out_done_val : 0;
         mako_present_one(s, j->layer, s->tex[2 + i],
                          out_ev, seq,
                          last_gen ? s->out_done : nil, out_sig,
                          (i == 0) ? 0.0 : slice_hold_s,
                          j->on_gen_drawable, j->cb_ctx);
      }

      s->stat_real++;
      if (j->keep_drawable && j->on_real_drawable) {
         /* Present the game's original CAMetalDrawable directly so D3DMetal's
          * addPresentedHandler: fires normally and zero extra real-frame blit is needed. */
         j->on_real_drawable(j->cb_ctx, (__bridge void *)j->keep_drawable);
      } else {
         mako_present_one(s, j->layer, dst_in,
                          (times.count > 0) ? out_ev : in_ev, seq,
                          s->slot_done[slot], slot_sig_val,
                          (times.count > 0) ? slice_hold_s : j->real_min_dur_s,
                          j->on_real_drawable, j->cb_ctx);
      }

      [conn release]; [in_ev release]; [out_ev release];
      mako_log_maybe(s);
   }
}

static void *
mako_worker_main(void *arg)
{
   g_nivovk_mako_internal_thread = true;
   pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
   struct mtl_mako_session *s = (struct mtl_mako_session *)arg;
   while (true) {
      pthread_mutex_lock(&s->mu);
      while (s->count == 0 && !s->stopping)
         pthread_cond_wait(&s->cv_work, &s->mu);
      if (s->count == 0 && s->stopping) {
         pthread_mutex_unlock(&s->mu);
         break;
      }
      struct mako_job job = s->ring[s->head];
      s->head = (s->head + 1) % MAKO_QUEUE_CAP;
      s->count--;
      pthread_cond_signal(&s->cv_space);
      pthread_mutex_unlock(&s->mu);

      mako_process_job(s, &job);

      [job.keep_drawable release];
      [job.src_tex release];
      [job.layer release];
   }
   return NULL;
}

bool
mtl_mako_enabled(void)
{
   const char *e = getenv("MESA_KK_MAKO_FG");
   return e && atoi(e) != 0;
}

struct mtl_mako_session *
mtl_mako_create(mtl_device *device, uint32_t width, uint32_t height,
                uint32_t vk_format, uint32_t vk_colorspace, float pq_scale,
                uint32_t image_count)
{
   if (!device || !width || !height || image_count > MAKO_MAX_IMAGES)
      return NULL;

   MAKOFGEncoding enc;
   uint32_t fourcc;
   MTLPixelFormat mako_fmt;
   unsigned bpp;
   if (!mako_map_format(vk_format, vk_colorspace, &enc, &fourcc, &mako_fmt, &bpp)) {
      fprintf(stderr, "[kk-mako-fg] unsupported swapchain format=%u cs=%u, falling back\n",
              vk_format, vk_colorspace);
      return NULL;
   }

   @autoreleasepool {
      struct mtl_mako_session *s = calloc(1, sizeof(*s));
      if (!s)
         return NULL;

      pthread_mutex_init(&s->conn_mu, NULL);
      pthread_mutex_init(&s->mu, NULL);
      pthread_cond_init(&s->cv_work, NULL);
      pthread_cond_init(&s->cv_space, NULL);

      s->dev = [(id<MTLDevice>)device retain];
      s->blit_queue = [s->dev newCommandQueue];
      s->width = width;
      s->height = height;
      s->image_count = image_count;
      s->pq_scale = pq_scale;
      s->encoding = enc;
      s->fourcc = fourcc;
      s->mako_fmt = mako_fmt;
      s->bpp = bpp;

      const char *svc = getenv("MESA_KK_MAKO_SERVICE");
      snprintf(s->service_name, sizeof(s->service_name), "%s",
               (svc && svc[0]) ? svc : MAKO_DEFAULT_SERVICE);

      const char *f_env = getenv("MESA_KK_MAKO_FACTOR");
      int factor = f_env ? atoi(f_env) : 2;
      if (factor != 2 && factor != 4)
         factor = 2;
      s->factor = factor;

      const char *p_env = getenv("MESA_KK_MAKO_PERIOD");
      int period = p_env ? atoi(p_env) : 1;
      if (period < 1) period = 1;
      if (period > 4) period = 4;
      s->period = period;

      const char *fl_env = getenv("MESA_KK_MAKO_FLOW");
      float flow = fl_env ? (float)atof(fl_env) : 1.0f;
      if (!isfinite(flow) || flow < 0.25f) flow = 0.25f;
      if (flow > 1.0f) flow = 1.0f;
      s->flow = flow;

      const char *h_env = getenv("MESA_KK_MAKO_HALF");
      s->half_storage = (!h_env || atoi(h_env) != 0) ? YES : NO;

      const char *l_env = getenv("MESA_KK_MAKO_LOG");
      s->log_enabled = l_env && atoi(l_env) != 0;

      s->ctrl_active = true;
      const char *force_env = getenv("MESA_KK_MAKO_FORCE");
      s->ctrl_force = force_env && atoi(force_env) != 0;
      const char *ctrl_env = getenv("MESA_KK_NR_CTRL");
      if (ctrl_env && ctrl_env[0]) {
         snprintf(s->ctrl_path, sizeof(s->ctrl_path), "%s", ctrl_env);
      } else {
         const char *home = getenv("HOME");
         if (home && home[0])
            snprintf(s->ctrl_path, sizeof(s->ctrl_path), "%s/nr-local/ctrl.txt", home);
      }

      s->kk_done_event = [s->dev newSharedEvent];
      s->img_done_event = [s->dev newSharedEvent];
      s->slot_done[0] = [s->dev newSharedEvent];
      s->slot_done[1] = [s->dev newSharedEvent];
      s->out_done = [s->dev newSharedEvent];

      NSError *err = nil;
      id<MTLLibrary> lib = [s->dev newLibraryWithSource:kMakoShadersMSL options:nil error:&err];
      if (!lib) {
         fprintf(stderr, "[kk-mako-fg] shader library failed: %s\n",
                 err ? err.localizedDescription.UTF8String : "unknown");
         goto fail;
      }
      id<MTLFunction> fn = [lib newFunctionWithName:@"mako_copy_in"];
      if (fn) {
         s->copy_in_pso = [s->dev newComputePipelineStateWithFunction:fn error:&err];
         [fn release];
      }
      [lib release];
      if (!s->copy_in_pso) {
         fprintf(stderr, "[kk-mako-fg] copy_in PSO failed: %s\n",
                 err ? err.localizedDescription.UTF8String : "unknown");
         goto fail;
      }

      if (pthread_create(&s->worker, NULL, mako_worker_main, s) != 0)
         goto fail;
      s->worker_started = true;
      return s;

   fail:
      mtl_mako_destroy(s);
      return NULL;
   }
}

bool
mtl_mako_image_busy(struct mtl_mako_session *s, uint32_t image_index)
{
   if (!s || image_index >= s->image_count)
      return false;
   pthread_mutex_lock(&s->mu);
   bool pending = s->img_pending[image_index] > 0;
   uint64_t need = s->img_done_val[image_index];
   pthread_mutex_unlock(&s->mu);
   if (pending)
      return true;
   return need > 0 && s->img_done_event.signaledValue < need;
}

static void
mako_enqueue_present_fgw(struct mtl_mako_session *s,
                             void *queue_or_cmdbuf,
                             bool is_mtl4_queue,
                             mtl_texture *src_tex,
                             void *keep_drawable,
                             uint32_t image_index,
                             void *ca_metal_layer,
                             double dt_s,
                             double hz_dt_s,
                             double real_min_dur_s,
                             bool allow_fg,
                             mtl_mako_drawable_cb on_real_drawable,
                             void *cb_ctx,
                             int fgw_entry)
{
   if (!s || !queue_or_cmdbuf || !src_tex || !ca_metal_layer) {
      if (fgw_entry >= 0)
         d3dm_fgw_drop(fgw_entry);
      return;
   }

   @autoreleasepool {
      uint64_t ready_val = ++s->kk_done_seq;
      if (is_mtl4_queue) {
         id<MTL4CommandQueue> q4 = (id<MTL4CommandQueue>)queue_or_cmdbuf;
         [q4 signalEvent:s->kk_done_event value:ready_val];
      } else {
         id<MTLCommandBuffer> cb = (id<MTLCommandBuffer>)queue_or_cmdbuf;
         [cb encodeSignalEvent:s->kk_done_event value:ready_val];
      }

      pthread_mutex_lock(&s->mu);
      while (s->count >= MAKO_QUEUE_CAP && !s->stopping)
         pthread_cond_wait(&s->cv_space, &s->mu);
      if (s->stopping) {
         pthread_mutex_unlock(&s->mu);
         if (fgw_entry >= 0)
            d3dm_fgw_drop(fgw_entry);
         return;
      }

      s->img_pending[image_index]++;
      s->ring[s->tail] = (struct mako_job){
         .copy_ready_val = ready_val,
         .src_tex = [(id<MTLTexture>)src_tex retain],
         .keep_drawable = keep_drawable ? [(id)keep_drawable retain] : nil,
         .layer = [(CAMetalLayer *)ca_metal_layer retain],
         .image_index = image_index,
         .dt_s = dt_s,
         .hz_dt_s = hz_dt_s,
         .real_min_dur_s = real_min_dur_s,
         .allow_fg = allow_fg,
         .on_real_drawable = on_real_drawable,
         .on_gen_drawable = NULL,
         .cb_ctx = cb_ctx,
         .fgw_slot = fgw_entry + 1,
      };
      s->tail = (s->tail + 1) % MAKO_QUEUE_CAP;
      s->count++;
      pthread_cond_signal(&s->cv_work);
      pthread_mutex_unlock(&s->mu);
   }
}

void
mtl_mako_enqueue_present_ext(struct mtl_mako_session *s, void *queue_or_cmdbuf, bool is_mtl4_queue,
                             mtl_texture *src_tex, void *keep_drawable, uint32_t image_index,
                             void *ca_metal_layer, double dt_s, double hz_dt_s, double real_min_dur_s,
                             bool allow_fg, mtl_mako_drawable_cb on_real_drawable, void *cb_ctx)
{
   mako_enqueue_present_fgw(s, queue_or_cmdbuf, is_mtl4_queue, src_tex, keep_drawable, image_index,
                            ca_metal_layer, dt_s, hz_dt_s, real_min_dur_s, allow_fg,
                            on_real_drawable, cb_ctx, -1);
}

void
mtl_mako_enqueue_present_nivofg(struct mtl_mako_session *s, void *queue_or_cmdbuf, bool is_mtl4_queue,
                                mtl_texture *src_tex, uint32_t image_index, void *ca_metal_layer,
                                double dt_s, double hz_dt_s, double real_min_dur_s, bool allow_fg,
                                mtl_mako_drawable_cb on_real_drawable, void *cb_ctx, int fgw_entry)
{
   mako_enqueue_present_fgw(s, queue_or_cmdbuf, is_mtl4_queue, src_tex, NULL, image_index,
                            ca_metal_layer, dt_s, hz_dt_s, real_min_dur_s, allow_fg,
                            on_real_drawable, cb_ctx, fgw_entry);
}


void
mtl_mako_enqueue_present(struct mtl_mako_session *s,
                         mtl_command_queue *kk_queue,
                         mtl_texture *src_tex,
                         uint32_t image_index,
                         void *ca_metal_layer,
                         double dt_s,
                         double hz_dt_s,
                         double real_min_dur_s,
                         bool allow_fg,
                         mtl_mako_drawable_cb on_real_drawable,
                         mtl_mako_drawable_cb on_gen_drawable,
                         void *cb_ctx)
{
   if (!s || !kk_queue || !src_tex || !ca_metal_layer) {
      if (on_real_drawable)
         on_real_drawable(cb_ctx, NULL);
      return;
   }

   @autoreleasepool {
      uint64_t ready_val = ++s->kk_done_seq;
      id<MTL4CommandQueue> q4 = (id<MTL4CommandQueue>)kk_queue;
      [q4 signalEvent:s->kk_done_event value:ready_val];

      pthread_mutex_lock(&s->mu);
      while (s->count >= MAKO_QUEUE_CAP && !s->stopping)
         pthread_cond_wait(&s->cv_space, &s->mu);
      if (s->stopping) {
         pthread_mutex_unlock(&s->mu);
         if (on_real_drawable)
            on_real_drawable(cb_ctx, NULL);
         return;
      }

      s->img_pending[image_index]++;
      s->ring[s->tail] = (struct mako_job){
         .copy_ready_val = ready_val,
         .src_tex = [(id<MTLTexture>)src_tex retain],
         .layer = [(CAMetalLayer *)ca_metal_layer retain],
         .image_index = image_index,
         .dt_s = dt_s,
         .hz_dt_s = hz_dt_s,
         .real_min_dur_s = real_min_dur_s,
         .allow_fg = allow_fg,
         .on_real_drawable = on_real_drawable,
         .on_gen_drawable = on_gen_drawable,
         .cb_ctx = cb_ctx,
      };
      s->tail = (s->tail + 1) % MAKO_QUEUE_CAP;
      s->count++;
      pthread_cond_signal(&s->cv_work);
      pthread_mutex_unlock(&s->mu);
   }
}

void
mtl_mako_destroy(struct mtl_mako_session *s)
{
   if (!s)
      return;
   @autoreleasepool {
      /* Major 1: invalidate XPC first so any in-flight submit wakes immediately. */
      pthread_mutex_lock(&s->mu);
      s->stopping = true;
      pthread_cond_signal(&s->cv_work);
      pthread_cond_broadcast(&s->cv_space);
      pthread_mutex_unlock(&s->mu);

      mako_close_stream(s);

      if (s->worker_started)
         pthread_join(s->worker, NULL);

      if (s->blit_queue) {
         id<MTLCommandBuffer> drain = [s->blit_queue commandBuffer];
         [drain commit];
         [drain waitUntilCompleted];
      }

      for (unsigned i = 0; i < s->surface_count; i++) {
         [s->tex[i] release];
         [s->surfaces[i] release];
      }
      [s->out_done release];
      [s->slot_done[0] release];
      [s->slot_done[1] release];
      [s->img_done_event release];
      [s->kk_done_event release];
      [s->copy_in_pso release];
      [s->present_pso release];
      [s->blit_queue release];
      [s->dev release];
      pthread_cond_destroy(&s->cv_space);
      pthread_cond_destroy(&s->cv_work);
      pthread_mutex_destroy(&s->mu);
      pthread_mutex_destroy(&s->conn_mu);
      free(s);
   }
}
