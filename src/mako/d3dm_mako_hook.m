/*
 * NivoVK D3DMetal 4 / Metal Offscreen-Proxy MAKO FG Interposer
 * Copyright 2026 Sercan Firat (Nivogli) · SPDX-License-Identifier: Apache-2.0
 *
 * Loaded inside the game process by NivoVK's local D3DMetal dxgi.so wrapper
 * ONLY when MESA_KK_MAKO_FG=1. When MAKO FG is active in ctrl.txt, returns
 * offscreen-backed NivoProxyDrawable objects from -[CAMetalLayer nextDrawable]
 * so D3DMetal never contends with MAKO FG over CAMetalLayer's 3-drawable pool.
 * Intercepts MTL4CommandQueue waitForDrawable:/signalDrawable: and
 * MTLCommandBuffer presentDrawable: for proxy drawables, handing the offscreen
 * texture to our proven mtl_mako_fg.m worker (identical architecture to
 * KosmicKrisp Vulkan MAKO FG). Zero Apple binaries are linked or bundled.
 */

#include <mach-o/dyld.h>
#include <mach/kern_return.h>
#include <mach/mach_time.h>
#include <stdatomic.h>
#import <Cocoa/Cocoa.h>
#import <Metal/MTL4CommandAllocator.h>
#import <Metal/MTL4CommandBuffer.h>
#import <Metal/Metal.h>
#import <MetalFX/MetalFX.h>
#import <QuartzCore/CAMetalLayer.h>
#import <dlfcn.h>
#include <errno.h>
#import <math.h>
#import <objc/runtime.h>
#import <pthread.h>
#import <stddef.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>
#include <sys/sysctl.h>
#import <time.h>
#import <unistd.h>

#include "../store_apps.h"
#include "d3dm_fg_probe.h"
#include "d3dm_fgwarp.h"
#include "mfx_depth.h"
#include "mtl_mako_fg.h"

/* Live-frame ABI v2 (matches KosmicKrisp mtl_metalfx.m, src/fsr4/fsr4_connector.m and the older libfsr4_kk.dylib). */
#define D3DM_FSR4_ABI_V2 2u

struct d3dm_fsr4_surface {
  uint32_t width, height;
  uint32_t offset_x, offset_y;
};

struct d3dm_fsr4_geometry {
  struct d3dm_fsr4_surface color, depth, motion, output;
  uint32_t max_input_width, max_input_height;
};

struct d3dm_fsr4_live_frame {
  void *device;
  void *command_buffer;
  void *owner;
  void *color, *depth, *motion, *output, *exposure;
  uint32_t rw, rh, uw, uh;
  float jitter_x, jitter_y;
  float mv_scale_x, mv_scale_y;
  float pre_exposure;
  int reset;
  int depth_reversed;
  int jittered_mv;
  int output_res_mv;
  int auto_exposure;
  uint32_t mv_off_x, mv_off_y;
};

/* What happened this long ago still counts as now: an upscale, a present, a layer in use. */
#define D3DM_RECENT_NS 5000000000ull

struct d3dm_fsr4_live_frame_v2 {
  uint32_t struct_size;
  uint32_t abi_version;
  struct d3dm_fsr4_live_frame frame;
  struct d3dm_fsr4_geometry geometry;
  int input_content_properties;
  uint32_t reserved;
};
_Static_assert(sizeof(struct d3dm_fsr4_live_frame_v2) == 216, "fsr4 live frame v2 ABI");

typedef int (*d3dm_fsr4_encode_v2_fn)(const struct d3dm_fsr4_live_frame_v2 *);
typedef void (*d3dm_fsr4_invalidate_fn)(void *, void *);
typedef uint32_t (*d3dm_fsr4_trim_idle_fn)(double);

static d3dm_fsr4_encode_v2_fn g_fsr4_encode_v2 = NULL;
static d3dm_fsr4_invalidate_fn g_fsr4_invalidate = NULL;
static _Atomic(d3dm_fsr4_trim_idle_fn) g_fsr4_trim_idle = NULL;
static bool g_fsr4_loaded = false;
static IMP g_orig_fx_new_mtl4 = NULL;
static IMP g_orig_fx4_encode = NULL;
static bool g_fx4_class_hooked = false;
static const void *kFsr4WasActiveKey = &kFsr4WasActiveKey;
static const void *kFsr4DescFlagsKey = &kFsr4DescFlagsKey;
#define D3DM_DESC_FLAG_JITTERED_MV   (1u << 0)
#define D3DM_DESC_FLAG_OUTPUT_RES_MV (1u << 1)
#define D3DM_DESC_FLAG_AUTO_EXPOSURE (1u << 2)

/* Frozen Open NivoANE v1.0 ABI (matches KosmicKrisp mtl_nr.m & libnrmetal). */
struct d3dm_nr_params_abi {
  float paper_white, style, tone, structure, skin, intensity, strength;
  unsigned seed;
  int auto_mask;
  float blend, mvsign;
  int reset;
  float pre_exposure;
  float mv_to_uv_x, mv_to_uv_y;
  float mv_uv_scale_x, mv_uv_scale_y;
};

struct d3dm_nr_params_abi_v2 {
  uint32_t size;
  uint32_t version;
  uint32_t flags;
  uint32_t content_width, content_height;
  float jitter_x, jitter_y;
  float depth_uv_scale_x, depth_uv_scale_y;
  struct d3dm_nr_params_abi base;
};
_Static_assert(sizeof(struct d3dm_nr_params_abi) == 68, "nr_params_abi size");
_Static_assert(sizeof(struct d3dm_nr_params_abi_v2) == 104, "nr_params_abi_v2 size");

/* nrmetal.h: what an integer-format picture holds, for models that work on it directly. */
#define D3DM_NR_FLAG_TRANSFER_SRGB (1u << 2)
#define D3DM_NR_FLAG_TRANSFER_PQ10 (1u << 3)

typedef void *(*d3dm_nr_create_fn)(id<MTLDevice>, const char *, int, int, char *, int);
typedef int (*d3dm_nr_encode_fn)(void *, id<MTL4CommandBuffer>, id<MTLTexture>,
                                 id<MTLTexture>, const struct d3dm_nr_params_abi *);
typedef int (*d3dm_nr_encode_v2_fn)(void *, id<MTL4CommandBuffer>, id<MTLTexture>,
                                    id<MTLTexture>, id<MTLTexture>,
                                    const struct d3dm_nr_params_abi_v2 *);
typedef void (*d3dm_nr_destroy_fn)(void *);

#define D3DM_RING_COUNT 4

struct d3dm_nr_state {
  void *lib;
  d3dm_nr_create_fn create;
  d3dm_nr_encode_fn encode;
  d3dm_nr_encode_v2_fn encode_v2;
  d3dm_nr_destroy_fn destroy;
  void *ctx;
  uint32_t ctx_w, ctx_h; /* the largest picture ctx takes */
  id<MTL4CommandAllocator> alloc[4];
  id<MTL4CommandBuffer> cb[4];
  id<MTLSharedEvent> done_ev;
  uint64_t done_seq;
  uint64_t slot_val[4];
  id<MTLTexture> fp16_tex;
  id<MTLComputePipelineState> to_fp16_pso;
  id<MTLComputePipelineState> from_fp16_pso;
  id<MTLComputePipelineState> pq_to_fp16_pso;
  id<MTLComputePipelineState> fp16_to_pq_pso;
  id<MTL4ArgumentTable> arg_to[4];
  id<MTL4ArgumentTable> arg_from[4];
  id<MTLResidencySet> conv_rs;
  uint32_t rs_w, rs_h;
  unsigned seed;
  uint32_t direct_idx;
  bool direct_nr_unsupported;
  /* Games that present through Metal 3 (see d3dm_nr_metal3): NivoVK's own queue, and what it waits for. */
  id<MTL4CommandQueue> own_q4;
  id<MTLSharedEvent> game_ev;
  uint64_t game_seq;
  id<MTLResidencySet> own_rs;
  bool own_q4_failed;
  bool tried;
  bool failed;
  /* Spatial upscaling (MTL4FXSpatialScaler + CAS fallback).
   * Dedicated allocator/CB ring (sp_alloc/sp_cb/sp_slot_val) avoids stomping on
   * NivoANE's ring or stalling the CPU when Spatial + NivoANE both run. */
  id<MTL4CommandAllocator> sp_alloc[D3DM_RING_COUNT];
  id<MTL4CommandBuffer> sp_cb[D3DM_RING_COUNT];
  uint64_t sp_slot_val[D3DM_RING_COUNT];
  id<MTLBuffer> sp_scratch;
  id<MTL4Compiler> compiler;
  id<MTL4FXSpatialScaler> sp_scaler;
  uint32_t sp_in_w, sp_in_h, sp_out_w, sp_out_h;
  MTLPixelFormat sp_in_fmt, sp_out_fmt;
  NSInteger sp_cmode;
  bool sp_failed;
  id<MTLTexture> sp_pq_in;
  id<MTLTexture> sp_pq_out;
  id<MTLComputePipelineState> sp_pq_to_2020_pso;
  id<MTLComputePipelineState> sp_2020_to_pq_pso;
  id<MTLComputePipelineState> sp_cas_pso;
  id<MTLBuffer> sp_cas_params[D3DM_RING_COUNT];
  id<MTL4ArgumentTable> sp_arg_in[D3DM_RING_COUNT];
  id<MTL4ArgumentTable> sp_arg_cas[D3DM_RING_COUNT];
  id<MTL4ArgumentTable> sp_arg_out[D3DM_RING_COUNT];
  id<MTLResidencySet> sp_rs;
  id<MTLFence> sp_fence;
  bool sp_cas_tried;
};

struct d3dm_cas_params {
  uint32_t in_w, in_h, out_w, out_h;
  float sharpness;
  uint32_t hdr;
};

static NSString *const kSpatialMSL = @""
  "#include <metal_stdlib>\n"
  "using namespace metal;\n"
  "struct CasParams { uint in_w, in_h, out_w, out_h; float sharpness; uint hdr; };\n"
  "static inline float3 pq_to_nits_2020(float3 v) {\n"
  "  v = clamp(v, 0.0f, 1.0f);\n"
  "  const float m1 = 0.1593017578125f, m2 = 78.84375f;\n"
  "  const float c1 = 0.8359375f, c2 = 18.8515625f, c3 = 18.6875f;\n"
  "  float3 p = pow(v, 1.0f / m2);\n"
  "  return 10000.0f * pow(max(p - c1, 0.0f) / max(c2 - c3 * p, 1e-6f), 1.0f / m1);\n"
  "}\n"
  "static inline float3 nits_2020_to_pq(float3 nits) {\n"
  "  float3 y = clamp(nits / 10000.0f, 0.0f, 1.0f);\n"
  "  const float m1 = 0.1593017578125f, m2 = 78.84375f;\n"
  "  const float c1 = 0.8359375f, c2 = 18.8515625f, c3 = 18.6875f;\n"
  "  float3 ym = pow(y, m1);\n"
  "  return pow((c1 + c2 * ym) / (1.0f + c3 * ym), m2);\n"
  "}\n"
  "kernel void d3dm_pq_to_2020(texture2d<float, access::read> src [[texture(0)]],\n"
  "                            texture2d<float, access::write> dst [[texture(1)]],\n"
  "                            uint2 gid [[thread_position_in_grid]]) {\n"
  "  if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;\n"
  "  float4 v = src.read(gid);\n"
  "  /* Keep non-negative BT.2020 linear so MTL4FXSpatialScaler HDR never clips negatives. */\n"
  "  dst.write(float4(max(pq_to_nits_2020(v.rgb) * (1.0f / 80.0f), 0.0f), v.a), gid);\n"
  "}\n"
  "kernel void d3dm_2020_to_pq(texture2d<float, access::read> src [[texture(0)]],\n"
  "                            texture2d<float, access::write> dst [[texture(1)]],\n"
  "                            uint2 gid [[thread_position_in_grid]]) {\n"
  "  if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;\n"
  "  float4 v = src.read(gid);\n"
  "  dst.write(float4(nits_2020_to_pq(max(v.rgb, 0.0f) * 80.0f), 1.0f), gid);\n"
  "}\n"
  "static inline float3 sanitize3(float3 v) {\n"
  "  return float3(isfinite(v.x) ? v.x : 0.0f,\n"
  "                isfinite(v.y) ? v.y : 0.0f,\n"
  "                isfinite(v.z) ? v.z : 0.0f);\n"
  "}\n"
  "kernel void d3dm_cas_upscale(texture2d<float, access::sample> src [[texture(0)]],\n"
  "                             texture2d<float, access::write> dst [[texture(1)]],\n"
  "                             constant CasParams &p [[buffer(0)]],\n"
  "                             uint2 gid [[thread_position_in_grid]]) {\n"
  "  if (gid.x >= p.out_w || gid.y >= p.out_h) return;\n"
  "  constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);\n"
  "  float2 inv_out = 1.0f / float2(p.out_w, p.out_h);\n"
  "  float2 inv_in  = 1.0f / float2(p.in_w, p.in_h);\n"
  "  float2 uv = (float2(gid) + 0.5f) * inv_out;\n"
  "  float3 c  = sanitize3(src.sample(s, uv).rgb);\n"
  "  float3 n  = sanitize3(src.sample(s, uv + float2(0.0f, -inv_in.y)).rgb);\n"
  "  float3 so = sanitize3(src.sample(s, uv + float2(0.0f,  inv_in.y)).rgb);\n"
  "  float3 w  = sanitize3(src.sample(s, uv + float2(-inv_in.x, 0.0f)).rgb);\n"
  "  float3 e  = sanitize3(src.sample(s, uv + float2( inv_in.x, 0.0f)).rgb);\n"
  "  float3 cmin = min(c, min(min(n, so), min(w, e)));\n"
  "  float3 cmax = max(c, max(max(n, so), max(w, e)));\n"
  "  float3 amp = p.hdr\n"
  "    ? clamp(max(cmin, 0.0f) / max(cmax, 1e-4f), 0.0f, 1.0f)\n"
  "    : clamp(min(cmin, 1.0f - cmax) / max(cmax, 1e-4f), 0.0f, 1.0f);\n"
  "  float sh = clamp(p.sharpness, 0.0f, 1.0f);\n"
  "  float peak = mix(-0.125f, -0.2f, sh);\n"
  "  float3 k = sh * sqrt(amp) * peak;\n"
  "  float3 res = (c + k * (n + so + w + e)) / (1.0f + 4.0f * k);\n"
  "  float3 margin = (cmax - cmin) * (0.25f * sh);\n"
  "  res = clamp(res, cmin - margin, cmax + margin);\n"
  "  res = p.hdr ? max(res, min(cmin, 0.0f)) : clamp(res, 0.0f, 1.0f);\n"
  "  dst.write(float4(res, 1.0f), gid);\n"
  "}\n";

static NSString *const kNrConvMSL = @""
  "#include <metal_stdlib>\n"
  "using namespace metal;\n"
  "static inline float3 srgb_to_lin(float3 c) {\n"
  "  return select(pow((c + 0.055f) / 1.055f, 2.4f), c / 12.92f, c <= 0.04045f);\n"
  "}\n"
  "static inline float3 lin_to_srgb(float3 c) {\n"
  "  c = clamp(c, 0.0f, 1.0f);\n"
  "  return select(1.055f * pow(c, 1.0f / 2.4f) - 0.055f, 12.92f * c, c <= 0.0031308f);\n"
  "}\n"
  "static inline float3 pq_to_nits(float3 v) {\n"
  "  v = clamp(v, 0.0f, 1.0f);\n"
  "  const float m1 = 0.1593017578125f, m2 = 78.84375f;\n"
  "  const float c1 = 0.8359375f, c2 = 18.8515625f, c3 = 18.6875f;\n"
  "  float3 p = pow(v, 1.0f / m2);\n"
  "  float3 num = max(p - c1, 0.0f);\n"
  "  float3 den = max(c2 - c3 * p, 1e-6f);\n"
  "  return 10000.0f * pow(num / den, 1.0f / m1);\n"
  "}\n"
  "static inline float3 nits_to_pq(float3 nits) {\n"
  "  float3 y = clamp(nits / 10000.0f, 0.0f, 1.0f);\n"
  "  const float m1 = 0.1593017578125f, m2 = 78.84375f;\n"
  "  const float c1 = 0.8359375f, c2 = 18.8515625f, c3 = 18.6875f;\n"
  "  float3 ym = pow(y, m1);\n"
  "  return pow((c1 + c2 * ym) / (1.0f + c3 * ym), m2);\n"
  "}\n"
  "static inline float3 bt2020_to_709(float3 c) {\n"
  "  return float3(\n"
  "     1.6604910f * c.r - 0.5876411f * c.g - 0.0728499f * c.b,\n"
  "    -0.1245505f * c.r + 1.1328999f * c.g - 0.0083494f * c.b,\n"
  "    -0.0181508f * c.r - 0.1005789f * c.g + 1.1187297f * c.b);\n"
  "}\n"
  "static inline float3 bt709_to_2020(float3 c) {\n"
  "  return float3(\n"
  "    0.6274040f * c.r + 0.3292820f * c.g + 0.0433136f * c.b,\n"
  "    0.0690970f * c.r + 0.9195400f * c.g + 0.0113612f * c.b,\n"
  "    0.0163916f * c.r + 0.0880132f * c.g + 0.8955950f * c.b);\n"
  "}\n"
  "kernel void d3dm_to_fp16(texture2d<float, access::read> src [[texture(0)]],\n"
  "                         texture2d<float, access::write> dst [[texture(1)]],\n"
  "                         uint2 gid [[thread_position_in_grid]]) {\n"
  "  if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;\n"
  "  float4 v = src.read(gid);\n"
  "  dst.write(float4(srgb_to_lin(clamp(v.rgb, 0.0f, 1.0f)), v.a), gid);\n"
  "}\n"
  "kernel void d3dm_from_fp16(texture2d<float, access::read> src [[texture(0)]],\n"
  "                           texture2d<float, access::write> dst [[texture(1)]],\n"
  "                           uint2 gid [[thread_position_in_grid]]) {\n"
  "  if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;\n"
  "  float4 v = src.read(gid);\n"
  "  dst.write(float4(lin_to_srgb(v.rgb), 1.0f), gid);\n"
  "}\n"
  "kernel void d3dm_pq_to_fp16(texture2d<float, access::read> src [[texture(0)]],\n"
  "                            texture2d<float, access::write> dst [[texture(1)]],\n"
  "                            uint2 gid [[thread_position_in_grid]]) {\n"
  "  if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;\n"
  "  float4 v = src.read(gid);\n"
  "  float3 lin709 = bt2020_to_709(pq_to_nits(v.rgb) * (1.0f / 80.0f));\n"
  "  dst.write(float4(lin709, v.a), gid);\n"
  "}\n"
  "kernel void d3dm_fp16_to_pq(texture2d<float, access::read> src [[texture(0)]],\n"
  "                            texture2d<float, access::write> dst [[texture(1)]],\n"
  "                            uint2 gid [[thread_position_in_grid]]) {\n"
  "  if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;\n"
  "  float4 v = src.read(gid);\n"
  "  float3 nits2020 = max(bt709_to_2020(v.rgb) * 80.0f, 0.0f);\n"
  "  dst.write(float4(nits_to_pq(nits2020), 1.0f), gid);\n"
  "}\n";

extern __thread bool g_nivovk_mako_internal_thread;

#define D3DM_MAX_LAYERS 4

/* Numeric VkFormat / VkColorSpaceKHR constants expected by mtl_mako_create(). */
#define D3DM_VK_FORMAT_R8G8B8A8_UNORM           37u
#define D3DM_VK_FORMAT_B8G8R8A8_UNORM           44u
#define D3DM_VK_FORMAT_A2B10G10R10_UNORM_PACK32 64u
#define D3DM_VK_FORMAT_R16G16B16A16_SFLOAT      97u
#define D3DM_VK_COLOR_SPACE_EXTENDED_SRGB_LIN   1000104002u
#define D3DM_VK_COLOR_SPACE_HDR10_ST2084        1000104008u

@interface NivoProxyDrawable : NSObject <CAMetalDrawable> {
  id<MTLTexture> _tex;
  CAMetalLayer *_layer;
  NSUInteger _drawableID;
  CFTimeInterval _presentedTime;
  uint32_t _imgIdx;
  NSMutableArray *_handlers;
  pthread_mutex_t _hMu;
}
@property (nonatomic, readonly) uint32_t imgIdx;
- (instancetype)initWithTexture:(id<MTLTexture>)tex
                          layer:(CAMetalLayer *)layer
                     drawableID:(NSUInteger)did
                         imgIdx:(uint32_t)idx;
- (void)firePresentedWithRealDrawable:(id<CAMetalDrawable>)realDrw;
@end

@implementation NivoProxyDrawable

- (instancetype)initWithTexture:(id<MTLTexture>)tex
                          layer:(CAMetalLayer *)layer
                     drawableID:(NSUInteger)did
                         imgIdx:(uint32_t)idx {
  self = [super init];
  if (self) {
    _tex = [tex retain];
    _layer = [layer retain];
    _drawableID = did;
    _presentedTime = 0.0;
    _imgIdx = idx;
    _handlers = [[NSMutableArray alloc] init];
    pthread_mutex_init(&_hMu, NULL);
  }
  return self;
}

- (void)dealloc {
  pthread_mutex_destroy(&_hMu);
  [_handlers release];
  [_layer release];
  [_tex release];
  [super dealloc];
}

- (id<MTLTexture>)texture { return _tex; }
- (CAMetalLayer *)layer { return _layer; }
- (NSUInteger)drawableID { return _drawableID; }
- (CFTimeInterval)presentedTime { return _presentedTime; }
- (uint32_t)imgIdx { return _imgIdx; }

- (void)present { /* handled on worker thread after signalDrawable:/presentDrawable: */ }
- (void)presentAtTime:(CFTimeInterval)presentationTime { (void)presentationTime; }
- (void)presentAfterMinimumDuration:(CFTimeInterval)duration { (void)duration; }

- (void)addPresentedHandler:(MTLDrawablePresentedHandler)block {
  if (!block) return;
  id copy = [block copy];
  pthread_mutex_lock(&_hMu);
  [_handlers addObject:copy];
  pthread_mutex_unlock(&_hMu);
  [copy release];
}

- (void)firePresentedWithRealDrawable:(id<CAMetalDrawable>)realDrw {
  pthread_mutex_lock(&_hMu);
  NSArray *list = [_handlers copy];
  [_handlers removeAllObjects];
  pthread_mutex_unlock(&_hMu);

  if (list.count == 0) {
    [list release];
    return;
  }
  if (realDrw) {
    NivoProxyDrawable *proxy = [self retain];
    [realDrw addPresentedHandler:^(id<MTLDrawable> d) {
      proxy->_presentedTime = d.presentedTime > 0.0 ? d.presentedTime : CACurrentMediaTime();
      for (MTLDrawablePresentedHandler h in list) h(proxy);
      [list release];
      [proxy release];
    }];
  } else {
    _presentedTime = CACurrentMediaTime();
    for (MTLDrawablePresentedHandler h in list) h(self);
    [list release];
  }
}

@end

struct d3dm_layer_slot {
  void *layer_key;
  struct mtl_mako_session *session;
  pthread_mutex_t nr_mu;
  struct d3dm_nr_state nr;
  id<MTLTexture> offscreen[D3DM_RING_COUNT];
  id<MTLTexture> offscreen_view[D3DM_RING_COUNT];
  id<MTLTexture> spatial_out[D3DM_RING_COUNT];
  uint32_t width;
  uint32_t height;
  uint32_t out_width;
  uint32_t out_height;
  uint32_t game_req_w;
  uint32_t game_req_h;
  bool decoupled;
  MTLPixelFormat pixfmt;
  bool hdr;
  uint64_t last_ns;
  uint32_t next_idx;
};

static pthread_mutex_t g_mu = PTHREAD_MUTEX_INITIALIZER;
static struct d3dm_layer_slot g_slots[D3DM_MAX_LAYERS] = {
  { .nr_mu = PTHREAD_MUTEX_INITIALIZER },
  { .nr_mu = PTHREAD_MUTEX_INITIALIZER },
  { .nr_mu = PTHREAD_MUTEX_INITIALIZER },
  { .nr_mu = PTHREAD_MUTEX_INITIALIZER },
};
static NSUInteger g_next_drawable_id = 1;
static bool g_hooked = false;

static IMP g_orig_layer_next_drawable = NULL;
static _Atomic(IMP) g_orig_dev_working_set = NULL;
static IMP g_orig_layer_set_drawable_size = NULL;
static IMP g_orig_layer_drawable_size = NULL;
static IMP g_orig_q4_wait_drawable = NULL;
static IMP g_orig_q4_signal_drawable = NULL;
static IMP g_orig_cb3_present = NULL;
static IMP g_orig_cb3_present_min_dur = NULL;

static uint64_t now_ns(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (uint64_t)ts.tv_sec * 1000000000ull + (uint64_t)ts.tv_nsec;
}

static bool map_pixel_format(MTLPixelFormat pf, bool edr,
                             uint32_t *out_vk_fmt, uint32_t *out_vk_cs) {
  switch (pf) {
    case MTLPixelFormatBGRA8Unorm:
    case MTLPixelFormatBGRA8Unorm_sRGB:
      *out_vk_fmt = D3DM_VK_FORMAT_B8G8R8A8_UNORM;
      *out_vk_cs = 0;
      return true;
    case MTLPixelFormatRGBA8Unorm:
    case MTLPixelFormatRGBA8Unorm_sRGB:
      *out_vk_fmt = D3DM_VK_FORMAT_R8G8B8A8_UNORM;
      *out_vk_cs = 0;
      return true;
    case MTLPixelFormatRGB10A2Unorm:
    case MTLPixelFormatBGR10A2Unorm:
      *out_vk_fmt = D3DM_VK_FORMAT_A2B10G10R10_UNORM_PACK32;
      *out_vk_cs = edr ? D3DM_VK_COLOR_SPACE_HDR10_ST2084 : 0;
      return true;
    case MTLPixelFormatRGBA16Float:
      *out_vk_fmt = D3DM_VK_FORMAT_R16G16B16A16_SFLOAT;
      *out_vk_cs = edr ? D3DM_VK_COLOR_SPACE_EXTENDED_SRGB_LIN : 0;
      return true;
    default:
      return false;
  }
}

static double display_refresh_period_s(void) {
  static double cached = 0.0;
  static uint64_t cached_at_ns = 0;
  uint64_t t = now_ns();
  if (cached > 0.0 && (t - cached_at_ns) < D3DM_RECENT_NS) return cached;
  double hz = 120.0;
  CGDisplayModeRef mode = CGDisplayCopyDisplayMode(CGMainDisplayID());
  if (mode) {
    double r = CGDisplayModeGetRefreshRate(mode);
    if (r >= 24.0 && r <= 480.0) hz = r;
    CGDisplayModeRelease(mode);
  }
  cached = 1.0 / hz;
  cached_at_ns = t;
  return cached;
}

/* Panel fg_engine=warp: NivoFG (d3dm_fgwarp.m). It takes the same offscreen
 * proxy and presenter as MAKO, so *out_mako below is "MAKO or NivoFG". */
static _Atomic bool g_want_warp = false;
static _Atomic uint64_t g_last_upscale_ns = 0;
static _Atomic int g_fps_cap = 0;

static mach_timebase_info_data_t d3dm_timebase(void) {
  static mach_timebase_info_data_t tb;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ mach_timebase_info(&tb); });
  return tb;
}

static void d3dm_wait_until_ticks(uint64_t target) {
  while (mach_wait_until(target) == KERN_ABORTED && mach_absolute_time() < target) {}
}

struct d3dm_fps_pacer {
  void *layer_key;
  uint64_t deadline_ticks;
  int last_cap;
};
static pthread_mutex_t g_pacer_mu = PTHREAD_MUTEX_INITIALIZER;
static struct d3dm_fps_pacer g_pacers[D3DM_MAX_LAYERS];
static _Atomic bool g_pacer_any_active = false;

static void d3dm_fps_cap_wait(CAMetalLayer *layer, int cap) {
  if (cap <= 0) {
    if (!atomic_load_explicit(&g_pacer_any_active, memory_order_relaxed)) return;
    pthread_mutex_lock(&g_pacer_mu);
    void *key = (__bridge void *)layer;
    bool any = false;
    for (int i = 0; i < D3DM_MAX_LAYERS; i++) {
      if (g_pacers[i].layer_key == key) {
        g_pacers[i].deadline_ticks = 0;
        g_pacers[i].last_cap = 0;
      }
      if (g_pacers[i].deadline_ticks != 0) any = true;
    }
    atomic_store_explicit(&g_pacer_any_active, any, memory_order_relaxed);
    pthread_mutex_unlock(&g_pacer_mu);
    return;
  }

  mach_timebase_info_data_t tb = d3dm_timebase();
  if (tb.numer == 0 || tb.denom == 0) return;
  uint64_t period_ticks = (uint64_t)(((__uint128_t)1000000000ull * tb.denom) /
                                     ((__uint128_t)(uint32_t)cap * tb.numer));
  if (period_ticks == 0) return;

  void *key = (__bridge void *)layer;
  uint64_t now = mach_absolute_time();
  uint64_t target = 0;

  pthread_mutex_lock(&g_pacer_mu);
  int slot = -1, free_slot = -1;
  for (int i = 0; i < D3DM_MAX_LAYERS; i++) {
    if (g_pacers[i].layer_key == key) { slot = i; break; }
    if (free_slot < 0 && g_pacers[i].layer_key == NULL) free_slot = i;
  }
  if (slot < 0) slot = (free_slot >= 0) ? free_slot : 0;
  struct d3dm_fps_pacer *p = &g_pacers[slot];
  if (p->layer_key != key || p->last_cap != cap || p->deadline_ticks == 0) {
    p->layer_key = key;
    p->last_cap = cap;
    p->deadline_ticks = now + period_ticks;
    atomic_store_explicit(&g_pacer_any_active, true, memory_order_relaxed);
    pthread_mutex_unlock(&g_pacer_mu);
    return;
  }
  target = p->deadline_ticks;
  pthread_mutex_unlock(&g_pacer_mu);

  if (now < target) d3dm_wait_until_ticks(target);

  uint64_t now_after = mach_absolute_time();
  pthread_mutex_lock(&g_pacer_mu);
  if (g_pacers[slot].layer_key == key && g_pacers[slot].last_cap == cap) {
    if (now_after <= target + period_ticks / 4)
      g_pacers[slot].deadline_ticks = target + period_ticks;
    else
      g_pacers[slot].deadline_ticks = now_after + period_ticks;
  }
  pthread_mutex_unlock(&g_pacer_mu);
}

static bool d3dm_parse_u64_strict(const char *s, uint64_t *out) {
  if (!s) return false;
  while (*s == ' ' || *s == '\t') s++;
  if (*s < '0' || *s > '9') return false;
  errno = 0;
  char *end = NULL;
  unsigned long long v = strtoull(s, &end, 10);
  if (end == s || errno == ERANGE) return false;
  while (*end == ' ' || *end == '\t' || *end == '\r' || *end == '\n') end++;
  if (*end != '\0') return false;
  *out = (uint64_t)v;
  return true;
}

static _Atomic uint32_t g_d3dm_pressure_level = 0;
static _Atomic uint32_t g_d3dm_pressure_last_hi_lvl = 0;
static _Atomic uint64_t g_d3dm_pressure_last_high_ns = 0;
static _Atomic uint32_t g_d3dm_warn_count = 0;
static _Atomic uint32_t g_d3dm_crit_count = 0;
static _Atomic uint64_t g_d3dm_vram_budget_mb = 0;
static _Atomic uint64_t g_d3dm_vram_env_budget_mb = 0;
static char g_d3dm_mem_status_path[1024] = {0};
static _Atomic int g_spatial_mode = 0; /* 0=off, 1=metalfx, 2=cas */
static _Atomic int g_spatial_sharp_x100 = 50;

static void d3dm_poll_ctrl_flags(bool *out_mako, bool *out_nr, bool *out_fsr4) {
  static pthread_mutex_t ctrl_mu = PTHREAD_MUTEX_INITIALIZER;
  static _Atomic bool c_mako = false, c_nr = false, c_fsr4 = false;
  static uint64_t last_ns = 0;
  uint64_t t = now_ns();
  if (pthread_mutex_trylock(&ctrl_mu) != 0) {
    if (out_mako) *out_mako = atomic_load_explicit(&c_mako, memory_order_relaxed);
    if (out_nr) *out_nr = atomic_load_explicit(&c_nr, memory_order_relaxed);
    if (out_fsr4) *out_fsr4 = atomic_load_explicit(&c_fsr4, memory_order_relaxed);
    return;
  }
  if (last_ns > 0 && (t - last_ns) < 500000000ull) {
    bool m = atomic_load_explicit(&c_mako, memory_order_relaxed);
    bool n = atomic_load_explicit(&c_nr, memory_order_relaxed);
    bool f = atomic_load_explicit(&c_fsr4, memory_order_relaxed);
    pthread_mutex_unlock(&ctrl_mu);
    if (out_mako) *out_mako = m;
    if (out_nr) *out_nr = n;
    if (out_fsr4) *out_fsr4 = f;
    return;
  }
  last_ns = t;
  const char *spEnv = getenv("MESA_KK_SPATIAL_UPSCALE");
  int env_sp = 0;
  if (spEnv && spEnv[0] && strcmp(spEnv, "0") != 0)
    env_sp = (strcmp(spEnv, "cas") == 0) ? 2 : 1;
  const char *p = getenv("MESA_KK_NR_CTRL");
  if (!p || !p[0]) {
    bool m = mtl_mako_enabled();
    atomic_store_explicit(&c_mako, m, memory_order_relaxed);
    atomic_store_explicit(&g_want_warp, false, memory_order_relaxed);
    d3dm_fgw_set_active(false);
    atomic_store_explicit(&c_nr, false, memory_order_relaxed);
    atomic_store_explicit(&c_fsr4, false, memory_order_relaxed);
    atomic_store_explicit(&g_fps_cap, 0, memory_order_relaxed);
    atomic_store_explicit(&g_spatial_mode, env_sp, memory_order_relaxed);
    pthread_mutex_unlock(&ctrl_mu);
    if (out_mako) *out_mako = m;
    if (out_nr) *out_nr = false;
    if (out_fsr4) *out_fsr4 = false;
    return;
  }
  FILE *fp = fopen(p, "r");
  if (!fp) {
    atomic_store_explicit(&c_mako, false, memory_order_relaxed);
    atomic_store_explicit(&c_nr, false, memory_order_relaxed);
    atomic_store_explicit(&c_fsr4, false, memory_order_relaxed);
    atomic_store_explicit(&g_want_warp, false, memory_order_relaxed);
    d3dm_fgw_set_active(false);
    atomic_store_explicit(&g_fps_cap, 0, memory_order_relaxed);
    atomic_store_explicit(&g_spatial_mode, env_sp, memory_order_relaxed);
    pthread_mutex_unlock(&ctrl_mu);
    if (out_mako) *out_mako = false;
    if (out_nr) *out_nr = false;
    if (out_fsr4) *out_fsr4 = false;
    return;
  }
  bool fg_on = false, eng_mako = false, eng_warp = false, ane_on = false, color_mod = false, want_fsr4 = false;
  int fps_cap = 0;
  uint64_t vram_ctrl_mb = atomic_load_explicit(&g_d3dm_vram_env_budget_mb, memory_order_relaxed);
  int sp_mode = env_sp;
  int sp_sharp = 50;
  char line[256];
  while (fgets(line, sizeof(line), fp)) {
    char *eq = strchr(line, '=');
    if (!eq) continue;
    *eq = '\0';
    char *v = eq + 1;
    char *nl = strpbrk(v, "\r\n");
    if (nl) *nl = '\0';
    if (strcmp(line, "fg") == 0) fg_on = (strcmp(v, "on") == 0 || atoi(v) != 0);
    else if (strcmp(line, "fg_engine") == 0) {
      eng_mako = (strcmp(v, "mako") == 0);
      eng_warp = (strcmp(v, "warp") == 0);
    }
    else if (strcmp(line, "mode") == 0) ane_on = (strcmp(v, "on") == 0);
    else if (strcmp(line, "upscaler") == 0) want_fsr4 = (strcmp(v, "fsr4") == 0);
    else if (strcmp(line, "vram_budget_mb") == 0) {
      uint64_t parsed_mb = 0;
      if (d3dm_parse_u64_strict(v, &parsed_mb)) vram_ctrl_mb = parsed_mb;
    }
    else if (strcmp(line, "spatial_upscale") == 0) {
      if (strcmp(v, "metalfx") == 0) sp_mode = 1;
      else if (strcmp(v, "cas") == 0) sp_mode = 2;
      else sp_mode = 0;
    }
    else if (strcmp(line, "spatial_sharpness") == 0) {
      double s = atof(v);
      if (s < 0.0) s = 0.0;
      if (s > 1.0) s = 1.0;
      sp_sharp = (int)llround(s * 100.0);
    }
    else if (strcmp(line, "fps_cap") == 0) {
      int fv = atoi(v);
      fps_cap = (fv > 0) ? (fv > 1000 ? 1000 : fv) : 0;
    }
    else if (strcmp(line, "lut") == 0 && strcmp(v, "off") != 0 && v[0] != '\0') color_mod = true;
    else if ((strcmp(line, "sat") == 0 || strcmp(line, "contrast") == 0) && fabs(atof(v) - 1.0) > 0.01) color_mod = true;
    else if (strcmp(line, "detail") == 0 && fabs(atof(v) - 1.0) > 0.01) color_mod = true;
  }
  fclose(fp);
  atomic_store_explicit(&g_d3dm_vram_budget_mb, vram_ctrl_mb, memory_order_relaxed);
  atomic_store_explicit(&g_fps_cap, fps_cap, memory_order_relaxed);
  atomic_store_explicit(&g_spatial_mode, sp_mode, memory_order_relaxed);
  atomic_store_explicit(&g_spatial_sharp_x100, sp_sharp, memory_order_relaxed);
  bool want_warp = mtl_mako_enabled() && fg_on && eng_warp;
  atomic_store_explicit(&g_want_warp, want_warp, memory_order_relaxed);
  d3dm_fgw_set_active(want_warp);
  bool m = mtl_mako_enabled() && fg_on && (eng_mako || eng_warp);
  const char *nrLib = getenv("MESA_KK_NR_LIB");
  const char *nrDir = getenv("MESA_KK_NR_DIR");
  bool n = (nrLib && nrLib[0] && nrDir && nrDir[0]) && (ane_on || color_mod);
  const char *fsrEnv = getenv("MESA_KK_FSR4");
  const char *fsrRoot = getenv("FSR4_ROOT");
  bool f = want_fsr4 && fsrEnv && fsrEnv[0] && strcmp(fsrEnv, "0") != 0 && fsrRoot && fsrRoot[0];
  atomic_store_explicit(&c_mako, m, memory_order_relaxed);
  atomic_store_explicit(&c_nr, n, memory_order_relaxed);
  atomic_store_explicit(&c_fsr4, f, memory_order_relaxed);
  pthread_mutex_unlock(&ctrl_mu);
  if (out_mako) *out_mako = m;
  if (out_nr) *out_nr = n;
  if (out_fsr4) *out_fsr4 = f;
}

static void d3dm_fsr4_ensure_loaded(void) {
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    const char *env = getenv("MESA_KK_FSR4");
    const char *root = getenv("FSR4_ROOT");
    const char *path = getenv("MESA_KK_FSR4_LIB");
    if (!env || !env[0] || strcmp(env, "0") == 0 || !root || !root[0] || !path || !path[0]) return;
    void *h = dlopen(path, RTLD_NOW);
    if (!h) {
      fprintf(stderr, "[nivovk-d3dm-fsr4] dlopen(%s) failed: %s\n", path, dlerror());
      return;
    }
    g_fsr4_encode_v2 = (d3dm_fsr4_encode_v2_fn)dlsym(h, "fsr4_encode_live_frame_v2");
    g_fsr4_invalidate = (d3dm_fsr4_invalidate_fn)dlsym(h, "fsr4_invalidate_live_owner");
    atomic_store_explicit(&g_fsr4_trim_idle,
                          (d3dm_fsr4_trim_idle_fn)dlsym(h, "fsr4_trim_idle_streams"),
                          memory_order_release);
    if (g_fsr4_encode_v2) {
      g_fsr4_loaded = true;
      fprintf(stderr, "[nivovk-d3dm-fsr4] loaded %s\n", path);
    }
  });
}

static void hook_fx4_encode(id<MTL4FXTemporalScaler> self, SEL _cmd, id<MTL4CommandBuffer> cb) {
  bool want_fsr4 = false;
  atomic_store(&g_last_upscale_ns, now_ns());
  d3dm_poll_ctrl_flags(NULL, NULL, &want_fsr4);
  if (want_fsr4) {
    d3dm_fsr4_ensure_loaded();
    id<MTLTexture> col = self.colorTexture;
    id<MTLTexture> dep = self.depthTexture;
    id<MTLTexture> mot = self.motionTexture;
    id<MTLTexture> out = self.outputTexture;
    if (g_fsr4_loaded && g_fsr4_encode_v2 && cb && col && dep && mot && out) {
      uint32_t rw = (uint32_t)(self.inputContentWidth ?: col.width);
      uint32_t rh = (uint32_t)(self.inputContentHeight ?: col.height);
      uint32_t uw = (uint32_t)(self.outputWidth ?: out.width);
      uint32_t uh = (uint32_t)(self.outputHeight ?: out.height);
      bool was_active = (objc_getAssociatedObject(self, kFsr4WasActiveKey) != nil);
      struct d3dm_fsr4_live_frame_v2 v2;
      memset(&v2, 0, sizeof(v2));
      v2.struct_size = (uint32_t)sizeof(v2);
      v2.abi_version = D3DM_FSR4_ABI_V2;
      v2.frame.device = (__bridge void *)col.device;
      v2.frame.command_buffer = (__bridge void *)cb;
      v2.frame.owner = (__bridge void *)self;
      v2.frame.color = (__bridge void *)col;
      v2.frame.depth = (__bridge void *)dep;
      v2.frame.motion = (__bridge void *)mot;
      v2.frame.output = (__bridge void *)out;
      v2.frame.exposure = (__bridge void *)self.exposureTexture;
      v2.frame.rw = rw; v2.frame.rh = rh;
      v2.frame.uw = uw; v2.frame.uh = uh;
      v2.frame.jitter_x = self.jitterOffsetX;
      v2.frame.jitter_y = self.jitterOffsetY;
      v2.frame.mv_scale_x = self.motionVectorScaleX;
      v2.frame.mv_scale_y = self.motionVectorScaleY;
      v2.frame.pre_exposure = (self.preExposure > 0.0f) ? self.preExposure : 1.0f;
      NSNumber *dfNum = objc_getAssociatedObject(self, kFsr4DescFlagsKey);
      uint32_t dflags = dfNum ? dfNum.unsignedIntValue : 0u;
      v2.frame.reset = (self.reset || !was_active) ? 1 : 0;
      v2.frame.depth_reversed = mfx_depth_reversed(self) ? 1 : 0;
      v2.frame.jittered_mv = (dflags & D3DM_DESC_FLAG_JITTERED_MV) ? 1 : 0;
      v2.frame.output_res_mv = (dflags & D3DM_DESC_FLAG_OUTPUT_RES_MV) ? 1 : 0;
      v2.frame.auto_exposure = ((dflags & D3DM_DESC_FLAG_AUTO_EXPOSURE) || self.exposureTexture == nil) ? 1 : 0;
      v2.geometry.color = (struct d3dm_fsr4_surface){ rw, rh, 0, 0 };
      v2.geometry.depth = (struct d3dm_fsr4_surface){ (uint32_t)dep.width, (uint32_t)dep.height, 0, 0 };
      v2.geometry.motion = (struct d3dm_fsr4_surface){ (uint32_t)mot.width, (uint32_t)mot.height, 0, 0 };
      v2.geometry.output = (struct d3dm_fsr4_surface){ uw, uh, 0, 0 };
      v2.geometry.max_input_width = (uint32_t)col.width;
      v2.geometry.max_input_height = (uint32_t)col.height;
      if (g_fsr4_encode_v2(&v2) != 0) {
        if (!was_active) {
          objc_setAssociatedObject(self, kFsr4WasActiveKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
          fprintf(stderr, "[nivovk-d3dm-fsr4] FSR 4 active on D3DMetal 4 (%ux%u -> %ux%u)\n", rw, rh, uw, uh);
        }
        d3dm_probe_upscale(self, true, true);
        d3dm_cap_upscale(self, cb);
        d3dm_fgw_upscale(self, cb, (dflags & D3DM_DESC_FLAG_OUTPUT_RES_MV) != 0);
        return;
      }
    }
  }
  if (objc_getAssociatedObject(self, kFsr4WasActiveKey)) {
    objc_setAssociatedObject(self, kFsr4WasActiveKey, nil, OBJC_ASSOCIATION_ASSIGN);
    if (g_fsr4_invalidate && self.colorTexture) {
      g_fsr4_invalidate((__bridge void *)self.colorTexture.device, (__bridge void *)self);
    }
    self.reset = YES;
  }
  NSNumber *dfNum2 = objc_getAssociatedObject(self, kFsr4DescFlagsKey);
  bool out_res_mv = dfNum2 && ((dfNum2.unsignedIntValue & D3DM_DESC_FLAG_OUTPUT_RES_MV) != 0);
  d3dm_probe_upscale(self, true, false);
  ((void (*)(id, SEL, id<MTL4CommandBuffer>))g_orig_fx4_encode)(self, _cmd, cb);
  d3dm_cap_upscale(self, cb);
  d3dm_fgw_upscale(self, cb, out_res_mv);
}

static id<MTL4FXTemporalScaler> hook_fx_new_mtl4(MTLFXTemporalScalerDescriptor *self, SEL _cmd,
                                                 id<MTLDevice> dev, id<MTL4Compiler> compiler) {
  id<MTL4FXTemporalScaler> sc = ((id<MTL4FXTemporalScaler> (*)(id, SEL, id, id))g_orig_fx_new_mtl4)(self, _cmd, dev, compiler);
  if (sc) {
    uint32_t dflags = 0;
    if (@available(macOS 27.0, *)) {
      if ([self respondsToSelector:@selector(isJitteredMotionVectorsEnabled)] &&
          self.isJitteredMotionVectorsEnabled)
        dflags |= D3DM_DESC_FLAG_JITTERED_MV;
      if ([self respondsToSelector:@selector(isOutputResolutionMotionVectorsEnabled)] &&
          self.isOutputResolutionMotionVectorsEnabled)
        dflags |= D3DM_DESC_FLAG_OUTPUT_RES_MV;
    }
    if (self.isAutoExposureEnabled) dflags |= D3DM_DESC_FLAG_AUTO_EXPOSURE;
    objc_setAssociatedObject(sc, kFsr4DescFlagsKey, @(dflags), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  }
  if (sc && !g_fx4_class_hooked) {
    pthread_mutex_lock(&g_mu);
    if (!g_fx4_class_hooked) {
      Class cls = object_getClass(sc);
      Method m = class_getInstanceMethod(cls, @selector(encodeToCommandBuffer:));
      if (m) {
        g_orig_fx4_encode = method_setImplementation(m, (IMP)hook_fx4_encode);
        g_fx4_class_hooked = true;
        fprintf(stderr, "[nivovk-d3dm-fsr4] hooked MTL4FXTemporalScaler class %s\n", class_getName(cls));
      }
    }
    pthread_mutex_unlock(&g_mu);
  }
  return sc;
}

/* Metal 4 command buffers do not retain what they use: true once the GPU is done with every
 * NivoANE pass committed so far, so its allocators and textures can be reset or freed. */
static id<MTLResidencySet> d3dm_new_residency_set(id<MTLDevice> dev, MTLResidencySetDescriptor *desc) {
  NSError *err = nil;
  id<MTLResidencySet> rs = [dev newResidencySetWithDescriptor:desc error:&err];
  if (!rs) fprintf(stderr, "[nivovk-d3dm-nr] no residency set: %s\n", err.localizedDescription.UTF8String ?: "unknown error");
  return rs;
}

/* How long to wait for the GPU before textures are replaced, and before all of NivoANE's state goes. */
#define D3DM_NR_RESIZE_WAIT_MS 500
#define D3DM_NR_TEARDOWN_WAIT_MS 1000
/* How long a present waits for the GPU before it shows the picture unfiltered. */
#define D3DM_NR_FRAME_WAIT_MS 200
/* Smallest context after the window grew: 4K. */
#define D3DM_NR_GROWN_W 3840u
#define D3DM_NR_GROWN_H 2160u

static bool d3dm_nr_wait_idle(struct d3dm_nr_state *nr, uint64_t value, uint64_t timeout_ms) {
  if (!nr->done_ev || value == 0 || nr->done_ev.signaledValue >= value) return true;
  return [nr->done_ev waitUntilSignaledValue:value timeoutMS:timeout_ms];
}

static void d3dm_nr_destroy_state(struct d3dm_nr_state *nr) {
  if (!nr) return;
  if (!d3dm_nr_wait_idle(nr, nr->done_seq, D3DM_NR_TEARDOWN_WAIT_MS)) {
    /* Leaking is safer than freeing memory the GPU may still use. */
    fprintf(stderr, "[nivovk-d3dm-nr] GPU still busy after 1 s, keeping the old NivoANE state\n");
    memset(nr, 0, sizeof(*nr));
    return;
  }
  if (nr->ctx && nr->destroy) nr->destroy(nr->ctx);
  nr->ctx = NULL;
  for (int i = 0; i < D3DM_RING_COUNT; i++) {
    [nr->cb[i] release]; nr->cb[i] = nil;
    [nr->alloc[i] release]; nr->alloc[i] = nil;
    nr->slot_val[i] = 0;
  }
  [nr->done_ev release]; nr->done_ev = nil;
  nr->done_seq = 0;
  [nr->fp16_tex release]; nr->fp16_tex = nil;
  [nr->to_fp16_pso release]; nr->to_fp16_pso = nil;
  [nr->from_fp16_pso release]; nr->from_fp16_pso = nil;
  [nr->pq_to_fp16_pso release]; nr->pq_to_fp16_pso = nil;
  [nr->fp16_to_pq_pso release]; nr->fp16_to_pq_pso = nil;
  for (int i = 0; i < D3DM_RING_COUNT; i++) {
    [nr->arg_to[i] release]; nr->arg_to[i] = nil;
    [nr->arg_from[i] release]; nr->arg_from[i] = nil;
  }
  [nr->conv_rs release]; nr->conv_rs = nil;
  [nr->own_q4 release]; nr->own_q4 = nil;
  [nr->game_ev release]; nr->game_ev = nil;
  [nr->own_rs release]; nr->own_rs = nil;
  nr->game_seq = 0;
  [nr->compiler release]; nr->compiler = nil;
  [nr->sp_scaler release]; nr->sp_scaler = nil;
  [nr->sp_pq_in release]; nr->sp_pq_in = nil;
  [nr->sp_pq_out release]; nr->sp_pq_out = nil;
  [nr->sp_pq_to_2020_pso release]; nr->sp_pq_to_2020_pso = nil;
  [nr->sp_2020_to_pq_pso release]; nr->sp_2020_to_pq_pso = nil;
  [nr->sp_cas_pso release]; nr->sp_cas_pso = nil;
  for (int i = 0; i < D3DM_RING_COUNT; i++) {
    [nr->sp_alloc[i] release]; nr->sp_alloc[i] = nil;
    [nr->sp_cb[i] release]; nr->sp_cb[i] = nil;
    nr->sp_slot_val[i] = 0;
    [nr->sp_cas_params[i] release]; nr->sp_cas_params[i] = nil;
    [nr->sp_arg_in[i] release]; nr->sp_arg_in[i] = nil;
    [nr->sp_arg_cas[i] release]; nr->sp_arg_cas[i] = nil;
    [nr->sp_arg_out[i] release]; nr->sp_arg_out[i] = nil;
  }
  [nr->sp_scratch release]; nr->sp_scratch = nil;
  [nr->sp_rs release]; nr->sp_rs = nil;
  [nr->sp_fence release]; nr->sp_fence = nil;
  nr->sp_in_w = nr->sp_in_h = nr->sp_out_w = nr->sp_out_h = 0;
  nr->sp_failed = nr->sp_cas_tried = nr->own_q4_failed = false;
  if (nr->lib) { dlclose(nr->lib); nr->lib = NULL; }
  nr->tried = false;
  nr->failed = false;
}

static bool d3dm_nr_create_ctx(struct d3dm_nr_state *nr, id<MTLDevice> dev, uint32_t w, uint32_t h) {
  char err[512] = "";
  nr->ctx = nr->create(dev, getenv("MESA_KK_NR_DIR"), (int)w, (int)h, err, sizeof(err));
  if (!nr->ctx) {
    fprintf(stderr, "[nivovk-d3dm-nr] create failed: %s\n", err);
    nr->failed = true;
    return false;
  }
  nr->ctx_w = w;
  nr->ctx_h = h;
  return true;
}

/* The RGBA16F copy for models and settings that can't work on the game's picture directly. */
static bool d3dm_nr_ensure_fp16(struct d3dm_nr_state *nr, id<MTLDevice> dev, uint32_t w, uint32_t h) {
  if (nr->fp16_tex) return true; /* dropped on a size change */
  MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float
                                                                                width:w height:h mipmapped:NO];
  td.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
  td.storageMode = MTLStorageModePrivate;
  nr->fp16_tex = [dev newTextureWithDescriptor:td];
  if (!nr->fp16_tex) return false;
  [nr->conv_rs addAllocation:nr->fp16_tex];
  [nr->conv_rs commit];
  return true;
}

static void d3dm_nr_convert(id<MTL4CommandBuffer> cb, id<MTLComputePipelineState> pso, id<MTL4ArgumentTable> args,
                            id<MTLTexture> src, id<MTLTexture> dst) {
  id<MTL4ComputeCommandEncoder> ce = [cb computeCommandEncoder];
  /* Metal 4 does not implicitly serialize separate commits on MTL4CommandQueue:
   * wait for D3DMetal's prior render into tex AND any prior frame's NivoANE pass. */
  [ce barrierAfterQueueStages:MTLStageAll beforeStages:MTLStageDispatch
            visibilityOptions:MTL4VisibilityOptionDevice];
  [ce setComputePipelineState:pso];
  [args setTexture:src.gpuResourceID atIndex:0];
  [args setTexture:dst.gpuResourceID atIndex:1];
  [ce setArgumentTable:args];
  [ce dispatchThreadgroups:MTLSizeMake((dst.width + 15) / 16, (dst.height + 15) / 16, 1)
      threadsPerThreadgroup:MTLSizeMake(16, 16, 1)];
  [ce barrierAfterStages:MTLStageDispatch beforeQueueStages:MTLStageAll
       visibilityOptions:MTL4VisibilityOptionDevice];
  [ce endEncoding];
}

static int d3dm_nr_encode(struct d3dm_nr_state *nr, id<MTL4CommandBuffer> cb, id<MTLTexture> tex,
                          const struct d3dm_nr_params_abi *base, uint32_t flags) {
  if (!nr->encode_v2) return flags ? 0 : nr->encode(nr->ctx, cb, tex, nil, base);
  const struct d3dm_nr_params_abi_v2 p2 = {
    .size = (uint32_t)sizeof(struct d3dm_nr_params_abi_v2),
    .version = 2u,
    .flags = flags,
    .content_width = (uint32_t)tex.width,
    .content_height = (uint32_t)tex.height,
    .base = *base,
  };
  return nr->encode_v2(nr->ctx, cb, tex, nil, nil, &p2);
}

static MTLPixelFormat d3dm_strip_srgb(MTLPixelFormat f) {
  if (f == MTLPixelFormatBGRA8Unorm_sRGB) return MTLPixelFormatBGRA8Unorm;
  if (f == MTLPixelFormatRGBA8Unorm_sRGB) return MTLPixelFormatRGBA8Unorm;
  return f;
}

static bool d3dm_is_pq10_fmt(MTLPixelFormat f) {
  return f == MTLPixelFormatRGB10A2Unorm || f == MTLPixelFormatBGR10A2Unorm;
}

static void d3dm_nr_run_mtl4(struct d3dm_nr_state *nr, id<MTL4CommandQueue> q4,
                             id<MTLTexture> tex, uint32_t idx, bool is_hdr) {
  if (!nr || !q4 || !tex || nr->failed || idx >= D3DM_RING_COUNT) return;
  id<MTLDevice> dev = tex.device;
  if (!dev) return;
  if (!nr->tried) {
    nr->tried = true;
    const char *path = getenv("MESA_KK_NR_LIB");
    const char *dir = getenv("MESA_KK_NR_DIR");
    nr->lib = (path && path[0]) ? dlopen(path, RTLD_NOW) : NULL;
    if (nr->lib) {
      nr->create = (d3dm_nr_create_fn)dlsym(nr->lib, "nr_create");
      nr->encode = (d3dm_nr_encode_fn)dlsym(nr->lib, "nr_encode_mtl4");
      nr->encode_v2 = (d3dm_nr_encode_v2_fn)dlsym(nr->lib, "nr_encode_mtl4_v2");
      nr->destroy = (d3dm_nr_destroy_fn)dlsym(nr->lib, "nr_destroy");
    }
    if (!nr->create || (!nr->encode && !nr->encode_v2) || !nr->destroy || !dir || !dir[0]) {
      nr->failed = true;
      return;
    }
    if (!d3dm_nr_create_ctx(nr, dev, (uint32_t)tex.width, (uint32_t)tex.height)) return;
    for (int i = 0; i < D3DM_RING_COUNT; i++) {
      if (!nr->alloc[i]) nr->alloc[i] = [dev newCommandAllocator];
      if (!nr->cb[i]) nr->cb[i] = [dev newCommandBuffer];
      if (!nr->alloc[i] || !nr->cb[i]) { nr->failed = true; return; }
    }
    if (!nr->done_ev) {
      nr->done_ev = [dev newSharedEvent];
      nr->done_seq = 0;
    }
    if (!nr->done_ev) { nr->failed = true; return; }
    NSError *merr = nil;
    id<MTLLibrary> lib = [dev newLibraryWithSource:kNrConvMSL options:nil error:&merr];
    if (lib) {
      id<MTLFunction> f1 = [lib newFunctionWithName:@"d3dm_to_fp16"];
      id<MTLFunction> f2 = [lib newFunctionWithName:@"d3dm_from_fp16"];
      id<MTLFunction> f3 = [lib newFunctionWithName:@"d3dm_pq_to_fp16"];
      id<MTLFunction> f4 = [lib newFunctionWithName:@"d3dm_fp16_to_pq"];
      if (f1) nr->to_fp16_pso = [dev newComputePipelineStateWithFunction:f1 error:&merr];
      if (f2) nr->from_fp16_pso = [dev newComputePipelineStateWithFunction:f2 error:&merr];
      if (f3) nr->pq_to_fp16_pso = [dev newComputePipelineStateWithFunction:f3 error:&merr];
      if (f4) nr->fp16_to_pq_pso = [dev newComputePipelineStateWithFunction:f4 error:&merr];
      [f1 release]; [f2 release]; [f3 release]; [f4 release]; [lib release];
    }
    MTL4ArgumentTableDescriptor *atd = [[MTL4ArgumentTableDescriptor alloc] init];
    atd.maxTextureBindCount = 4;
    for (int i = 0; i < D3DM_RING_COUNT; i++) {
      nr->arg_to[i] = [dev newArgumentTableWithDescriptor:atd error:&merr];
      nr->arg_from[i] = [dev newArgumentTableWithDescriptor:atd error:&merr];
    }
    [atd release];
    fprintf(stderr, "[nivovk-d3dm-nr] Open NivoANE active (%lux%lu pf=%lu)\n",
            (unsigned long)tex.width, (unsigned long)tex.height, (unsigned long)tex.pixelFormat);
  }
  if (nr->failed || !nr->ctx) return;

  /* alloc[idx] is reset below: if the GPU still uses it, show this frame unfiltered. */
  if (!d3dm_nr_wait_idle(nr, nr->slot_val[idx], D3DM_NR_FRAME_WAIT_MS)) return;

  const uint32_t w = (uint32_t)tex.width, h = (uint32_t)tex.height;
  if (w > nr->ctx_w || h > nr->ctx_h) {
    /* The window grew. Make room for a large one at once: a new context restarts the Neural Engine
     * helper, and dragging a window edge would do that at every step. */
    if (!d3dm_nr_wait_idle(nr, nr->done_seq, D3DM_NR_FRAME_WAIT_MS)) return;
    nr->destroy(nr->ctx);
    nr->ctx = NULL;
    if (!d3dm_nr_create_ctx(nr, dev, MAX(w, D3DM_NR_GROWN_W), MAX(h, D3DM_NR_GROWN_H))) return;
    fprintf(stderr, "[nivovk-d3dm-nr] picture grew to %ux%u\n", w, h);
  }
  if (nr->conv_rs && (nr->rs_w != w || nr->rs_h != h)) {
    /* Earlier frames may still use the old size's textures and residency set. */
    if (!d3dm_nr_wait_idle(nr, nr->done_seq, D3DM_NR_FRAME_WAIT_MS)) return;
    [nr->fp16_tex release]; nr->fp16_tex = nil;
    [nr->conv_rs release]; nr->conv_rs = nil;
  }
  /* Keeps both offscreen[] and spatial_out[] resident on nr->cb[idx] in Metal 4. */
  if (!nr->conv_rs) {
    MTLResidencySetDescriptor *rsd = [[MTLResidencySetDescriptor alloc] init];
    rsd.initialCapacity = 24;
    nr->conv_rs = d3dm_new_residency_set(dev, rsd);
    [rsd release];
    if (!nr->conv_rs) return;
    nr->rs_w = w;
    nr->rs_h = h;
  }
  /* Only register each ring/drawable texture once (avoids a per-frame residency commit). */
  if (![nr->conv_rs containsAllocation:tex]) {
    [nr->conv_rs addAllocation:tex];
    [nr->conv_rs commit];
  }

  id<MTL4CommandAllocator> al = nr->alloc[idx];
  id<MTL4CommandBuffer> cb = nr->cb[idx];
  [al reset];
  [cb beginCommandBufferWithAllocator:al];
  [cb useResidencySet:nr->conv_rs];

  const struct d3dm_nr_params_abi base = {
    .paper_white = (is_hdr ? 2.5f : 1.0f),
    .style = 0.0f,
    .tone = 1.0f,
    .structure = 1.0f,
    .skin = -1.0f,
    .intensity = 1.0f,
    .strength = 1.0f,
    .seed = ++nr->seed,
    .auto_mask = 1,
    .blend = 0.0f,
    .mvsign = 1.0f,
    .reset = (nr->seed == 1) ? 1 : 0,
    .pre_exposure = 1.0f,
  };
  /* Every model starts and ends with its own queue barriers, so none are needed here. */
  const bool is_fp16 = tex.pixelFormat == MTLPixelFormatRGBA16Float || tex.pixelFormat == MTLPixelFormatRGBA32Float;
  const bool is_pq = is_hdr && d3dm_is_pq10_fmt(tex.pixelFormat);
  if (is_fp16) {
    d3dm_nr_encode(nr, cb, tex, &base, 0);
  } else if (d3dm_strip_srgb(tex.pixelFormat) != tex.pixelFormat ||
             d3dm_nr_encode(nr, cb, tex, &base, is_pq ? D3DM_NR_FLAG_TRANSFER_PQ10 : D3DM_NR_FLAG_TRANSFER_SRGB) == 0) {
    /* An older library, another model or the color settings: through an RGBA16F copy. */
    id<MTLComputePipelineState> to_pso = is_pq ? nr->pq_to_fp16_pso : nr->to_fp16_pso;
    id<MTLComputePipelineState> from_pso = is_pq ? nr->fp16_to_pq_pso : nr->from_fp16_pso;
    if (to_pso && from_pso && nr->arg_to[idx] && nr->arg_from[idx] && d3dm_nr_ensure_fp16(nr, dev, w, h)) {
      d3dm_nr_convert(cb, to_pso, nr->arg_to[idx], tex, nr->fp16_tex);
      if (d3dm_nr_encode(nr, cb, nr->fp16_tex, &base, 0) != 0)
        d3dm_nr_convert(cb, from_pso, nr->arg_from[idx], nr->fp16_tex, tex);
    }
  }
  [cb endCommandBuffer];
  id<MTL4CommandBuffer> cbs[1] = { cb };
  [q4 commit:cbs count:1];
  if (nr->done_ev) {
    uint64_t v = ++nr->done_seq;
    [q4 signalEvent:nr->done_ev value:v];
    nr->slot_val[idx] = v;
  }
}

static bool d3dm_spatial_ensure_common(struct d3dm_nr_state *nr, id<MTLDevice> dev) {
  if (!nr->done_ev) {
    nr->done_ev = [dev newSharedEvent];
    if (!nr->done_ev) return false;
  }
  for (int i = 0; i < D3DM_RING_COUNT; i++) {
    if (!nr->sp_alloc[i]) nr->sp_alloc[i] = [dev newCommandAllocator];
    if (!nr->sp_cb[i]) nr->sp_cb[i] = [dev newCommandBuffer];
    if (!nr->sp_alloc[i] || !nr->sp_cb[i]) return false;
  }
  if (!nr->compiler) {
    MTL4CompilerDescriptor *cd = [MTL4CompilerDescriptor new];
    nr->compiler = [dev newCompilerWithDescriptor:cd error:nil];
    [cd release];
  }
  if (!nr->sp_fence) nr->sp_fence = [dev newFence];
  if (!nr->sp_rs) {
    MTLResidencySetDescriptor *rsd = [MTLResidencySetDescriptor new];
    rsd.initialCapacity = 32;
    nr->sp_rs = d3dm_new_residency_set(dev, rsd);
    [rsd release];
    if (!nr->sp_rs) return false;
  }
  if (!nr->sp_scratch) {
    nr->sp_scratch = [dev newBufferWithLength:4 options:MTLResourceStorageModePrivate];
    if (nr->sp_scratch) {
      [nr->sp_rs addAllocation:nr->sp_scratch];
      [nr->sp_rs commit];
    }
  }
  if (!nr->sp_cas_tried) {
    nr->sp_cas_tried = true;
    NSError *err = nil;
    id<MTLLibrary> lib = [dev newLibraryWithSource:kSpatialMSL options:nil error:&err];
    if (lib) {
      id<MTLFunction> fCas = [lib newFunctionWithName:@"d3dm_cas_upscale"];
      id<MTLFunction> fTo2020 = [lib newFunctionWithName:@"d3dm_pq_to_2020"];
      id<MTLFunction> fFrom2020 = [lib newFunctionWithName:@"d3dm_2020_to_pq"];
      if (fCas) nr->sp_cas_pso = [dev newComputePipelineStateWithFunction:fCas error:nil];
      if (fTo2020) nr->sp_pq_to_2020_pso = [dev newComputePipelineStateWithFunction:fTo2020 error:nil];
      if (fFrom2020) nr->sp_2020_to_pq_pso = [dev newComputePipelineStateWithFunction:fFrom2020 error:nil];
      [fCas release]; [fTo2020 release]; [fFrom2020 release];
      [lib release];
    }
    for (int i = 0; i < D3DM_RING_COUNT; i++) {
      nr->sp_cas_params[i] = [dev newBufferWithLength:sizeof(struct d3dm_cas_params)
                                              options:MTLResourceStorageModeShared];
      MTL4ArgumentTableDescriptor *ad = [MTL4ArgumentTableDescriptor new];
      ad.maxTextureBindCount = 2;
      ad.maxBufferBindCount = 1;
      nr->sp_arg_in[i] = [dev newArgumentTableWithDescriptor:ad error:nil];
      nr->sp_arg_cas[i] = [dev newArgumentTableWithDescriptor:ad error:nil];
      nr->sp_arg_out[i] = [dev newArgumentTableWithDescriptor:ad error:nil];
      [ad release];
      if (nr->sp_cas_params[i]) [nr->sp_rs addAllocation:nr->sp_cas_params[i]];
    }
    [nr->sp_rs commit];
  }
  if (!nr->sp_cas_pso || !nr->sp_scratch || !nr->sp_fence) return false;
  for (int i = 0; i < D3DM_RING_COUNT; i++) {
    if (!nr->sp_arg_cas[i] || !nr->sp_arg_in[i] || !nr->sp_arg_out[i] || !nr->sp_cas_params[i])
      return false;
  }
  return true;
}

static bool d3dm_spatial_run_mtl4(struct d3dm_nr_state *nr, id<MTL4CommandQueue> q4,
                                  id<MTLTexture> src, id<MTLTexture> dst, uint32_t idx,
                                  bool is_hdr, int sp_mode, float sharpness, bool allow_mfx) {
  if (!nr || !q4 || !src || !dst || idx >= D3DM_RING_COUNT) return false;
  id<MTLDevice> dev = src.device;
  if (!d3dm_spatial_ensure_common(nr, dev)) return false;

  uint32_t in_w = (uint32_t)src.width, in_h = (uint32_t)src.height;
  uint32_t out_w = (uint32_t)dst.width, out_h = (uint32_t)dst.height;
  if (in_w < 64 || in_h < 64 || out_w < in_w || out_h < in_h) return false;

  if (!d3dm_nr_wait_idle(nr, nr->sp_slot_val[idx], D3DM_NR_FRAME_WAIT_MS)) return false;

  bool rs_dirty = false;
  if (![nr->sp_rs containsAllocation:src]) { [nr->sp_rs addAllocation:src]; rs_dirty = true; }
  if (![nr->sp_rs containsAllocation:dst]) { [nr->sp_rs addAllocation:dst]; rs_dirty = true; }

  /* Note: for HDR10 PQ10 swapchains, spatial decodes PQ -> linear BT.2020 FP16
   * and re-encodes to PQ10 into sp_out so sp_out always matches mtl_mako_create(vk_fmt)
   * whether NivoANE is toggled on or off. */
  bool pq_hdr = is_hdr && d3dm_is_pq10_fmt(src.pixelFormat) && d3dm_is_pq10_fmt(dst.pixelFormat) &&
                nr->sp_pq_to_2020_pso && nr->sp_2020_to_pq_pso;
  if (pq_hdr) {
    if (!nr->sp_pq_in || nr->sp_pq_in.width != in_w || nr->sp_pq_in.height != in_h) {
      if (!d3dm_nr_wait_idle(nr, nr->done_seq, D3DM_NR_RESIZE_WAIT_MS)) {
        if (rs_dirty) [nr->sp_rs commit];
        return false;
      }
      if (nr->sp_pq_in) { [nr->sp_rs removeAllocation:nr->sp_pq_in]; [nr->sp_pq_in release]; nr->sp_pq_in = nil; rs_dirty = true; }
      MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float
                                                                                    width:in_w height:in_h mipmapped:NO];
      td.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
      td.storageMode = MTLStorageModePrivate;
      nr->sp_pq_in = [dev newTextureWithDescriptor:td];
      if (nr->sp_pq_in) { [nr->sp_rs addAllocation:nr->sp_pq_in]; rs_dirty = true; }
    }
    if (!nr->sp_pq_out || nr->sp_pq_out.width != out_w || nr->sp_pq_out.height != out_h) {
      if (!d3dm_nr_wait_idle(nr, nr->done_seq, D3DM_NR_RESIZE_WAIT_MS)) {
        if (rs_dirty) [nr->sp_rs commit];
        return false;
      }
      if (nr->sp_pq_out) { [nr->sp_rs removeAllocation:nr->sp_pq_out]; [nr->sp_pq_out release]; nr->sp_pq_out = nil; rs_dirty = true; }
      MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float
                                                                                    width:out_w height:out_h mipmapped:NO];
      td.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite | MTLTextureUsageRenderTarget;
      td.storageMode = MTLStorageModePrivate;
      nr->sp_pq_out = [dev newTextureWithDescriptor:td];
      if (nr->sp_pq_out) { [nr->sp_rs addAllocation:nr->sp_pq_out]; rs_dirty = true; }
    }
    if (!nr->sp_pq_in || !nr->sp_pq_out) pq_hdr = false;
  }
  if (rs_dirty) [nr->sp_rs commit];

  /* offscreen[] and spatial_out[] are already stripped UNORM for sRGB layers,
   * so no per-frame texture views or sp_rs mutations are ever needed here. */
  id<MTLTexture> u_src = pq_hdr ? nr->sp_pq_in : src;
  id<MTLTexture> u_dst = pq_hdr ? nr->sp_pq_out : dst;

  [nr->sp_alloc[idx] reset];
  id<MTL4CommandBuffer> cb = nr->sp_cb[idx];
  [cb beginCommandBufferWithAllocator:nr->sp_alloc[idx]];
  [cb useResidencySet:nr->sp_rs];

  MTL4VisibilityOptions vis = MTL4VisibilityOptionDevice;
  if (pq_hdr) {
    id<MTL4ComputeCommandEncoder> ce = [cb computeCommandEncoder];
    [ce barrierAfterQueueStages:MTLStageAll beforeStages:MTLStageDispatch visibilityOptions:vis];
    [ce setComputePipelineState:nr->sp_pq_to_2020_pso];
    [nr->sp_arg_in[idx] setTexture:src.gpuResourceID atIndex:0];
    [nr->sp_arg_in[idx] setTexture:nr->sp_pq_in.gpuResourceID atIndex:1];
    [ce setArgumentTable:nr->sp_arg_in[idx]];
    [ce dispatchThreadgroups:MTLSizeMake((in_w + 15) / 16, (in_h + 15) / 16, 1)
       threadsPerThreadgroup:MTLSizeMake(16, 16, 1)];
    if (nr->sp_fence) [ce updateFence:nr->sp_fence afterEncoderStages:MTLStageDispatch];
    [ce endEncoding];
  } else if (nr->sp_fence) {
    /* Non-empty compute encoder (4-byte fillBuffer) prevents Metal 4 from eliding the barrier/fence. */
    id<MTL4ComputeCommandEncoder> ce = [cb computeCommandEncoder];
    [ce barrierAfterQueueStages:MTLStageAll beforeStages:MTLStageDispatch | MTLStageBlit visibilityOptions:vis];
    [ce fillBuffer:nr->sp_scratch range:NSMakeRange(0, 4) value:0];
    [ce updateFence:nr->sp_fence afterEncoderStages:MTLStageDispatch | MTLStageBlit];
    [ce endEncoding];
  }

  bool used_mfx = false;
  bool upscaling = (out_w > in_w || out_h > in_h);
  if (allow_mfx && sp_mode == 1 && upscaling && nr->compiler && u_dst.storageMode == MTLStorageModePrivate) {
    MTLFXSpatialScalerColorProcessingMode cmode = (is_hdr || pq_hdr)
      ? MTLFXSpatialScalerColorProcessingModeHDR
      : (u_src.pixelFormat == MTLPixelFormatRGBA16Float ? MTLFXSpatialScalerColorProcessingModeLinear
                                                        : MTLFXSpatialScalerColorProcessingModePerceptual);
    if (!nr->sp_scaler || nr->sp_in_w != in_w || nr->sp_in_h != in_h || nr->sp_out_w != out_w || nr->sp_out_h != out_h ||
        nr->sp_in_fmt != u_src.pixelFormat || nr->sp_out_fmt != u_dst.pixelFormat || nr->sp_cmode != (NSInteger)cmode) {
      if (nr->sp_scaler) {
        if (!d3dm_nr_wait_idle(nr, nr->done_seq, D3DM_NR_RESIZE_WAIT_MS)) {
          [cb endCommandBuffer];
          return false;
        }
        [nr->sp_scaler release];
        nr->sp_scaler = nil;
      }
      nr->sp_in_w = in_w; nr->sp_in_h = in_h; nr->sp_out_w = out_w; nr->sp_out_h = out_h;
      nr->sp_in_fmt = u_src.pixelFormat; nr->sp_out_fmt = u_dst.pixelFormat; nr->sp_cmode = (NSInteger)cmode;
      MTLFXSpatialScalerDescriptor *d = [MTLFXSpatialScalerDescriptor new];
      d.inputWidth = in_w; d.inputHeight = in_h;
      d.outputWidth = out_w; d.outputHeight = out_h;
      d.colorTextureFormat = u_src.pixelFormat;
      d.outputTextureFormat = u_dst.pixelFormat;
      d.colorProcessingMode = cmode;
      nr->sp_scaler = [d newSpatialScalerWithDevice:dev compiler:nr->compiler];
      [d release];
      nr->sp_failed = (nr->sp_scaler == nil);
    }
    if (!nr->sp_failed && nr->sp_scaler &&
        (u_src.usage & nr->sp_scaler.colorTextureUsage) == nr->sp_scaler.colorTextureUsage &&
        (u_dst.usage & nr->sp_scaler.outputTextureUsage) == nr->sp_scaler.outputTextureUsage) {
      nr->sp_scaler.colorTexture = u_src;
      nr->sp_scaler.outputTexture = u_dst;
      nr->sp_scaler.inputContentWidth = in_w;
      nr->sp_scaler.inputContentHeight = in_h;
      nr->sp_scaler.fence = nr->sp_fence;
      [nr->sp_scaler encodeToCommandBuffer:cb];
      nr->sp_scaler.colorTexture = nil;
      nr->sp_scaler.outputTexture = nil;
      nr->sp_scaler.fence = nil;
      used_mfx = true;
    }
  }

  if (!used_mfx) {
    if (!(u_dst.usage & MTLTextureUsageShaderWrite)) {
      [cb endCommandBuffer];
      return false;
    }
    struct d3dm_cas_params *pb = (struct d3dm_cas_params *)nr->sp_cas_params[idx].contents;
    pb->in_w = in_w; pb->in_h = in_h; pb->out_w = out_w; pb->out_h = out_h;
    pb->sharpness = allow_mfx ? sharpness : 0.0f;
    pb->hdr = (is_hdr || pq_hdr) ? 1u : 0u;
    id<MTL4ComputeCommandEncoder> ce = [cb computeCommandEncoder];
    if (nr->sp_fence) [ce waitForFence:nr->sp_fence beforeEncoderStages:MTLStageDispatch];
    [ce setComputePipelineState:nr->sp_cas_pso];
    [nr->sp_arg_cas[idx] setTexture:u_src.gpuResourceID atIndex:0];
    [nr->sp_arg_cas[idx] setTexture:u_dst.gpuResourceID atIndex:1];
    [nr->sp_arg_cas[idx] setAddress:nr->sp_cas_params[idx].gpuAddress atIndex:0];
    [ce setArgumentTable:nr->sp_arg_cas[idx]];
    [ce dispatchThreadgroups:MTLSizeMake((out_w + 15) / 16, (out_h + 15) / 16, 1)
       threadsPerThreadgroup:MTLSizeMake(16, 16, 1)];
    if (nr->sp_fence) [ce updateFence:nr->sp_fence afterEncoderStages:MTLStageDispatch];
    [ce endEncoding];
  }

  if (pq_hdr) {
    id<MTL4ComputeCommandEncoder> ce = [cb computeCommandEncoder];
    if (nr->sp_fence) [ce waitForFence:nr->sp_fence beforeEncoderStages:MTLStageDispatch];
    [ce setComputePipelineState:nr->sp_2020_to_pq_pso];
    [nr->sp_arg_out[idx] setTexture:nr->sp_pq_out.gpuResourceID atIndex:0];
    [nr->sp_arg_out[idx] setTexture:dst.gpuResourceID atIndex:1];
    [ce setArgumentTable:nr->sp_arg_out[idx]];
    [ce dispatchThreadgroups:MTLSizeMake((out_w + 15) / 16, (out_h + 15) / 16, 1)
       threadsPerThreadgroup:MTLSizeMake(16, 16, 1)];
    [ce barrierAfterStages:MTLStageDispatch beforeQueueStages:MTLStageAll visibilityOptions:vis];
    [ce endEncoding];
  } else if (nr->sp_fence) {
    id<MTL4ComputeCommandEncoder> ce = [cb computeCommandEncoder];
    [ce waitForFence:nr->sp_fence beforeEncoderStages:MTLStageDispatch | MTLStageBlit];
    [ce fillBuffer:nr->sp_scratch range:NSMakeRange(0, 4) value:0];
    [ce barrierAfterStages:MTLStageDispatch | MTLStageBlit beforeQueueStages:MTLStageAll visibilityOptions:vis];
    [ce endEncoding];
  }

  [cb endCommandBuffer];
  id<MTL4CommandBuffer> cbs[1] = { cb };
  [q4 commit:cbs count:1];
  uint64_t v = ++nr->done_seq;
  [q4 signalEvent:nr->done_ev value:v];
  nr->sp_slot_val[idx] = v;
  return true;
}

/* NivoANE and Spatial Upscaling have only Metal 4 encoders. For a game that presents through Metal 3,
 * NivoVK's own Metal 4 queue waits for the game's command buffer and runs them there. */
static id<MTL4CommandQueue> d3dm_nr_metal3(struct d3dm_nr_state *nr, id<MTLCommandBuffer> cb, id<MTLTexture> tex,
                                           id<MTLTexture> sp_out, uint32_t idx, bool is_hdr, bool want_nr,
                                           bool run_spatial, int sp_mode, float sp_sharp, bool allow_mfx,
                                           id<MTLTexture> *out_tex) {
  if (out_tex) *out_tex = tex;
  if (!nr->own_q4) {
    if ((!want_nr && !run_spatial) || nr->own_q4_failed) return nil;
    id<MTLDevice> dev = tex.device;
    MTLResidencySetDescriptor *rsd = [[MTLResidencySetDescriptor alloc] init];
    rsd.initialCapacity = D3DM_RING_COUNT * 2 + 4;
    id<MTL4CommandQueue> q = [dev newMTL4CommandQueue];
    id<MTLSharedEvent> ev = [dev newSharedEvent];
    id<MTLResidencySet> rs = d3dm_new_residency_set(dev, rsd);
    [rsd release];
    if (!q || !ev || !rs) {
      [q release]; [ev release]; [rs release];
      nr->own_q4_failed = true;
      return nil;
    }
    [q addResidencySet:rs];
    nr->own_q4 = q;
    nr->game_ev = ev;
    nr->own_rs = rs;
  }
  bool rs_changed = false;
  if (![nr->own_rs containsAllocation:tex]) { [nr->own_rs addAllocation:tex]; rs_changed = true; }
  if (sp_out && ![nr->own_rs containsAllocation:sp_out]) { [nr->own_rs addAllocation:sp_out]; rs_changed = true; }
  if (rs_changed) [nr->own_rs commit];
  uint64_t v = ++nr->game_seq;
  [cb encodeSignalEvent:nr->game_ev value:v];
  [nr->own_q4 waitForEvent:nr->game_ev value:v];
  id<MTLTexture> cur = tex;
  if (run_spatial && sp_out && d3dm_spatial_run_mtl4(nr, nr->own_q4, tex, sp_out, idx, is_hdr, sp_mode, sp_sharp, allow_mfx)) {
    cur = sp_out;
  }
  if (want_nr) d3dm_nr_run_mtl4(nr, nr->own_q4, cur, idx, is_hdr);
  if (out_tex) *out_tex = cur;
  return nr->own_q4;
}

static void proxy_on_real_drawable(void *ctx, void *real_drw) {
  if (!ctx) return;
  NivoProxyDrawable *proxy = (NivoProxyDrawable *)ctx;
  id<CAMetalDrawable> rd = real_drw ? (id<CAMetalDrawable>)real_drw : nil;
  [proxy firePresentedWithRealDrawable:rd];
  [proxy release];
}

static struct d3dm_layer_slot *get_or_init_slot(CAMetalLayer *layer,
                                                uint32_t w, uint32_t h,
                                                uint32_t out_w, uint32_t out_h,
                                                bool need_spatial_buf,
                                                MTLPixelFormat pf, bool edr) {
  uint32_t vk_fmt = 0, vk_cs = 0;
  if (!map_pixel_format(pf, edr, &vk_fmt, &vk_cs)) return NULL;
  if (out_w < w || out_h < h) { out_w = w; out_h = h; }

  pthread_mutex_lock(&g_mu);
  int idx = -1, empty = -1;
  for (int i = 0; i < D3DM_MAX_LAYERS; i++) {
    if (g_slots[i].layer_key == (__bridge void *)layer) { idx = i; break; }
    if (empty < 0 && !g_slots[i].layer_key) empty = i;
  }
  if (idx < 0) idx = (empty >= 0) ? empty : 0;
  struct d3dm_layer_slot *sl = &g_slots[idx];

  bool have_sp = (sl->spatial_out[0] != nil);
  bool need_sp = need_spatial_buf || (out_w > w || out_h > h);
  bool need_init = (!sl->session || sl->layer_key != (__bridge void *)layer ||
                    sl->width != w || sl->height != h ||
                    sl->out_width != out_w || sl->out_height != out_h ||
                    have_sp != need_sp || sl->pixfmt != pf || sl->hdr != edr);
  if (need_init) {
    struct mtl_mako_session *old = sl->session;
    pthread_mutex_lock(&sl->nr_mu);
    struct d3dm_nr_state old_nr = sl->nr;
    /* Whether the layer's drawables are writable does not change with the ring: keep it. */
    bool no_direct = sl->layer_key == (__bridge void *)layer && sl->nr.direct_nr_unsupported;
    memset(&sl->nr, 0, sizeof(sl->nr));
    sl->nr.direct_nr_unsupported = no_direct;
    pthread_mutex_unlock(&sl->nr_mu);
    id<MTLTexture> old_tex[D3DM_RING_COUNT];
    id<MTLTexture> old_view[D3DM_RING_COUNT];
    id<MTLTexture> old_sp[D3DM_RING_COUNT];
    for (int k = 0; k < D3DM_RING_COUNT; k++) {
      old_tex[k] = sl->offscreen[k];
      sl->offscreen[k] = nil;
      old_view[k] = sl->offscreen_view[k];
      sl->offscreen_view[k] = nil;
      old_sp[k] = sl->spatial_out[k];
      sl->spatial_out[k] = nil;
    }
    sl->session = NULL;
    pthread_mutex_unlock(&g_mu);

    if (old) mtl_mako_destroy(old);
    d3dm_nr_destroy_state(&old_nr);
    for (int k = 0; k < D3DM_RING_COUNT; k++) {
      [old_view[k] release];
      [old_tex[k] release];
      [old_sp[k] release];
    }

    id<MTLDevice> dev = layer.device ?: MTLCreateSystemDefaultDevice();
    struct mtl_mako_session *ns = mtl_mako_create((__bridge mtl_device *)dev, out_w, out_h,
                                                  vk_fmt, vk_cs, 0.0f, D3DM_RING_COUNT);
    id<MTLTexture> new_tex[D3DM_RING_COUNT] = {nil};
    id<MTLTexture> new_view[D3DM_RING_COUNT] = {nil};
    id<MTLTexture> new_sp[D3DM_RING_COUNT] = {nil};
    bool ok = (ns != NULL);
    if (ok) {
      /* Allocate offscreen[] & spatial_out[] as stripped UNORM when pf is sRGB
       * so ShaderWrite is legal for NivoANE/CAS/FGWarp and zero double-gamma
       * occurs; offscreen_view[] exposes the sRGB view to D3DMetal/DXMT. */
      bool is_srgb = (d3dm_strip_srgb(pf) != pf);
      MTLPixelFormat raw_pf = is_srgb ? d3dm_strip_srgb(pf) : pf;
      MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:raw_pf
                                                                                    width:w
                                                                                   height:h
                                                                                mipmapped:NO];
      td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite |
                 (is_srgb ? MTLTextureUsagePixelFormatView : 0);
      td.storageMode = MTLStorageModePrivate;
      for (int k = 0; k < D3DM_RING_COUNT; k++) {
        new_tex[k] = [dev newTextureWithDescriptor:td];
        if (!new_tex[k]) { ok = false; break; }
        new_view[k] = is_srgb ? [new_tex[k] newTextureViewWithPixelFormat:pf] : [new_tex[k] retain];
        if (!new_view[k]) { ok = false; break; }
      }
      if (ok && need_sp) {
        MTLTextureDescriptor *sd = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:raw_pf
                                                                                      width:out_w
                                                                                     height:out_h
                                                                                  mipmapped:NO];
        sd.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite |
                   (is_srgb ? MTLTextureUsagePixelFormatView : 0);
        sd.storageMode = MTLStorageModePrivate;
        for (int k = 0; k < D3DM_RING_COUNT; k++) {
          new_sp[k] = [dev newTextureWithDescriptor:sd];
          if (!new_sp[k]) { ok = false; break; }
        }
      }
    }
    if (!ok) {
      if (ns) mtl_mako_destroy(ns);
      for (int k = 0; k < D3DM_RING_COUNT; k++) {
        [new_view[k] release];
        [new_tex[k] release];
        [new_sp[k] release];
      }
      return NULL;
    }

    fprintf(stderr, "[nivovk-d3dm-mako] proxy ring created (%ux%u -> %ux%u pf=%lu edr=%d)\n",
            w, h, out_w, out_h, (unsigned long)pf, (int)edr);

    pthread_mutex_lock(&g_mu);
    sl->layer_key = (__bridge void *)layer;
    sl->session = ns;
    for (int k = 0; k < D3DM_RING_COUNT; k++) {
      sl->offscreen[k] = new_tex[k];
      sl->offscreen_view[k] = new_view[k];
      sl->spatial_out[k] = new_sp[k];
    }
    sl->width = w;
    sl->height = h;
    sl->out_width = out_w;
    sl->out_height = out_h;
    sl->pixfmt = pf;
    sl->hdr = edr;
    sl->last_ns = 0;
    sl->next_idx = 0;
  }
  pthread_mutex_unlock(&g_mu);
  return sl;
}

/* Check whether the direct caller of a swizzled Metal method lives inside KosmicKrisp.
 * Checking whether KosmicKrisp is loaded in the process is wrong for dual-API games (like PoE2),
 * which load KosmicKrisp to enumerate Vulkan adapters even while rendering with D3DMetal 4.
 * A tiny 4-entry return-address cache keeps steady-state overhead to a few pointer comparisons. */
static bool d3dm_caller_is_kosmickrisp(void *ra) {
  if (!ra) return false;
  static pthread_mutex_t ra_mu = PTHREAD_MUTEX_INITIALIZER;
  static struct { void *ra; bool is_kk; } cache[16];
  static int count = 0;
  static int next_evict = 0;
  pthread_mutex_lock(&ra_mu);
  for (int i = 0; i < count; i++) {
    if (cache[i].ra == ra) {
      bool r = cache[i].is_kk;
      pthread_mutex_unlock(&ra_mu);
      return r;
    }
  }
  pthread_mutex_unlock(&ra_mu);
  Dl_info info;
  bool is_kk = (dladdr(ra, &info) != 0 && info.dli_fname && strstr(info.dli_fname, "libvulkan_kosmickrisp") != NULL);
  pthread_mutex_lock(&ra_mu);
  bool dup = false;
  for (int i = 0; i < count; i++) if (cache[i].ra == ra) { dup = true; break; }
  if (!dup) {
    int idx = (count < 16) ? count++ : (next_evict++ & 15);
    cache[idx].ra = ra;
    cache[idx].is_kk = is_kk;
  }
  pthread_mutex_unlock(&ra_mu);
  return is_kk;
}

static bool d3dm_caller_is_kosmickrisp_stack(void *const *fp) {
  if (!fp) return false;
  pthread_t self = pthread_self();
  uintptr_t hi = (uintptr_t)pthread_get_stackaddr_np(self);
  size_t sz = pthread_get_stacksize_np(self);
  uintptr_t lo = (hi >= sz) ? (hi - sz) : 0;
  uintptr_t fp_addr = (uintptr_t)fp;
  if ((fp_addr & 7u) != 0) return false;
  if (hi == 0 || fp_addr < lo || fp_addr + 2 * sizeof(void *) > hi) {
    /* Custom/fiber stack: inspect direct return address only. */
    return d3dm_caller_is_kosmickrisp(fp[1]);
  }
  void *const *cur = fp;
  for (int depth = 0; depth < 4 && cur; depth++) {
    uintptr_t p = (uintptr_t)cur;
    if ((p & 7u) != 0 || p < lo || p + 2 * sizeof(void *) > hi) break;
    void *ra = cur[1];
    if (d3dm_caller_is_kosmickrisp(ra)) return true;
    void *const *up = (void *const *)cur[0];
    if (!up || up <= cur) break;
    cur = up;
  }
  return false;
}

/* Who asked for the drawable. Wine's own layer class (WineMetalLayer) overrides nextDrawable and passes the call on, so for
 * a layer of Wine the direct caller is always winemac: take the one before it. Otherwise a Vulkan game counts as a DirectX
 * one here as soon as DXMT or D3DMetal is loaded too, and its frames get NivoANE and the FPS cap twice.
 * fp is the hook's own frame: fp[0] is the caller's frame, fp[1] the address in it (every arm64 function on macOS that
 * calls another keeps these). */
static void *d3dm_drawable_caller(void *const *fp) {
  static _Atomic(void *) winemac_ra;
  void *ra = fp[1];
  if (ra != atomic_load_explicit(&winemac_ra, memory_order_relaxed)) {
    Dl_info info;
    const char *f = dladdr(ra, &info) != 0 && info.dli_fname ? strrchr(info.dli_fname, '/') : NULL;
    if (!f || strncmp(f + 1, "winemac", 7) != 0) return ra;
    atomic_store_explicit(&winemac_ra, ra, memory_order_relaxed);
  }
  void *const *up = fp[0];
  return up > fp ? up[1] : ra;
}

static struct d3dm_layer_slot *get_or_init_nr_slot(CAMetalLayer *layer) {
  if (!layer) return NULL;
  pthread_mutex_lock(&g_mu);
  struct d3dm_layer_slot *sl = NULL;
  for (int i = 0; i < D3DM_MAX_LAYERS; i++) {
    if (g_slots[i].layer_key == (__bridge void *)layer) { sl = &g_slots[i]; break; }
  }
  if (!sl) {
    for (int i = 0; i < D3DM_MAX_LAYERS; i++) {
      if (!g_slots[i].layer_key) {
        sl = &g_slots[i];
        sl->layer_key = (__bridge void *)layer;
        break;
      }
    }
  }
  pthread_mutex_unlock(&g_mu);
  return sl;
}

static bool d3dm_is_steam_cmdline(const char *p) {
  if (!p) return false;
  static const char *const kSteam[] = {"\\steam.exe", "\\steamwebhelper.exe", "\\steamservice.exe", "\\gameoverlayui.exe"};
  for (size_t i = 0; i < sizeof(kSteam) / sizeof(*kSteam); i++) {
    const char *m = strcasestr(p, kSteam[i]);
    if (m) {
      char c = m[strlen(kSteam[i])];
      if (c == '\0' || c == ' ' || c == '"' || c == '\t') return true;
    }
  }
  return false;
}

static bool d3dm_is_store_process(void) {
  static dispatch_once_t once;
  static bool is_store = false;
  dispatch_once(&once, ^{
    int mib[] = {CTL_KERN, KERN_PROCARGS2, getpid()};
    size_t sz = 0;
    if (sysctl(mib, 3, NULL, &sz, NULL, 0) != 0 || sz <= sizeof(int)) return;
    char *buf = calloc(1, sz + 1);
    if (!buf) return;
    if (sysctl(mib, 3, buf, &sz, NULL, 0) == 0 && sz > sizeof(int)) {
      char *p = buf + sizeof(int), *end = buf + sz;
      while (p < end && *p) p++;
      while (p < end && !*p) p++;
      if (p < end) {
        for (char *c = p; c < end && *c; c++) if (*c == '/') *c = '\\';
        is_store = nivo_is_store_app(p) || d3dm_is_steam_cmdline(p);
      }
    }
    free(buf);
  });
  return is_store;
}

static void d3dm_mem_pressure_init(void) {
  static dispatch_once_t once;
  static dispatch_queue_t q;
  static dispatch_source_t src;
  dispatch_once(&once, ^{
    const char *env = getenv("NIVOVK_VRAM_BUDGET_MB");
    uint64_t parsed_mb = 0;
    if (env && d3dm_parse_u64_strict(env, &parsed_mb) && parsed_mb > 0) {
      atomic_store_explicit(&g_d3dm_vram_env_budget_mb, parsed_mb, memory_order_relaxed);
      atomic_store_explicit(&g_d3dm_vram_budget_mb, parsed_mb, memory_order_relaxed);
    }
    const char *mstat = getenv("NIVOVK_MEM_STATUS");
    if (mstat && mstat[0] && strlen(mstat) < sizeof(g_d3dm_mem_status_path))
      strncpy(g_d3dm_mem_status_path, mstat, sizeof(g_d3dm_mem_status_path) - 1);

    const char *mg = getenv("NIVOVK_MEM_GUARD");
    bool mg_on = (parsed_mb > 0) || (mstat && mstat[0]) || (mg && mg[0] && atoi(mg) != 0);
    if (!mg_on) return;

    dispatch_queue_attr_t attr = dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0);
    q = dispatch_queue_create("io.nivovk.d3dm.mempressure", attr);
    if (!q) return;
    src = dispatch_source_create(DISPATCH_SOURCE_TYPE_MEMORYPRESSURE, 0,
      DISPATCH_MEMORYPRESSURE_NORMAL | DISPATCH_MEMORYPRESSURE_WARN | DISPATCH_MEMORYPRESSURE_CRITICAL, q);
    if (!src) return;
    static uint32_t prev_lvl = 0;
    dispatch_source_set_event_handler(src, ^{
      unsigned long flags = dispatch_source_get_data(src);
      uint32_t lvl = 0;
      if (flags & DISPATCH_MEMORYPRESSURE_CRITICAL) lvl = 2;
      else if (flags & DISPATCH_MEMORYPRESSURE_WARN) lvl = 1;
      uint64_t t = now_ns();
      uint32_t prev = prev_lvl;
      prev_lvl = lvl;
      if (lvl != 0) {
        atomic_store_explicit(&g_d3dm_pressure_last_high_ns, t, memory_order_relaxed);
        atomic_store_explicit(&g_d3dm_pressure_last_hi_lvl, lvl, memory_order_relaxed);
        if (lvl == 2) atomic_fetch_add_explicit(&g_d3dm_crit_count, 1u, memory_order_relaxed);
        else atomic_fetch_add_explicit(&g_d3dm_warn_count, 1u, memory_order_relaxed);
      } else if (prev != 0) {
        atomic_store_explicit(&g_d3dm_pressure_last_high_ns, t, memory_order_relaxed);
        atomic_store_explicit(&g_d3dm_pressure_last_hi_lvl, prev, memory_order_relaxed);
      }
      atomic_store_explicit(&g_d3dm_pressure_level, lvl, memory_order_release);
      if (lvl != prev) {
        fprintf(stderr, "[nivovk-mem] pressure=%s\n", lvl == 2 ? "critical" : (lvl == 1 ? "warn" : "normal"));
      }
    });
    dispatch_resume(src);
  });
}

static uint64_t d3dm_effective_budget_bytes(uint64_t orig) {
  uint64_t cap_mb = atomic_load_explicit(&g_d3dm_vram_budget_mb, memory_order_relaxed);
  uint64_t orig_mb = orig >> 20;
  uint64_t eff = (cap_mb > 0 && cap_mb < orig_mb) ? (cap_mb << 20) : orig;
  uint32_t p = atomic_load_explicit(&g_d3dm_pressure_level, memory_order_acquire);
  if (p == 2) {
    eff = (eff / 100u) * 75u;
  } else if (p == 1) {
    eff = (eff / 100u) * 85u;
  } else {
    uint64_t last_hi = atomic_load_explicit(&g_d3dm_pressure_last_high_ns, memory_order_relaxed);
    if (last_hi > 0) {
      uint64_t t = now_ns();
      uint64_t dt = (t > last_hi) ? (t - last_hi) : 0;
      const uint64_t ramp = 10ull * 1000000000ull;
      if (dt < ramp) {
        uint32_t start_pct = (atomic_load_explicit(&g_d3dm_pressure_last_hi_lvl, memory_order_relaxed) == 2) ? 75u : 85u;
        eff = (eff / 100u) * (start_pct + ((100u - start_pct) * dt) / ramp);
      }
    }
  }
  const uint64_t min_b = 1024ull << 20;
  if (eff < min_b) eff = orig < min_b ? orig : min_b;
  return eff < orig ? eff : orig;
}

static uint64_t hook_dev_working_set(id self, SEL _cmd) {
  IMP orig_imp = atomic_load_explicit(&g_orig_dev_working_set, memory_order_acquire);
  uint64_t orig = orig_imp ? ((uint64_t (*)(id, SEL))orig_imp)(self, _cmd) : 0;
  if (d3dm_caller_is_kosmickrisp_stack(__builtin_frame_address(0)) || d3dm_is_store_process())
    return orig;
  return d3dm_effective_budget_bytes(orig);
}

static void d3dm_mem_guard_frame_tick(CAMetalLayer *layer, bool want_mako, bool want_nr, bool want_spatial) {
  static _Atomic uint64_t last_tick_ns = 0;
  uint64_t t = now_ns();
  uint64_t prev = atomic_load_explicit(&last_tick_ns, memory_order_relaxed);
  if (t < prev + 1000000000ull) return;
  if (!atomic_compare_exchange_strong_explicit(&last_tick_ns, &prev, t, memory_order_relaxed, memory_order_relaxed))
    return;

  uint32_t p = atomic_load_explicit(&g_d3dm_pressure_level, memory_order_acquire);
  if (p != 0) {
    d3dm_fsr4_trim_idle_fn trim_fn = atomic_load_explicit(&g_fsr4_trim_idle, memory_order_acquire);
    if (trim_fn) {
      uint32_t n = trim_fn(5.0);
      if (n > 0) fprintf(stderr, "[nivovk-mem] trim fsr4=%u\n", n);
    }
    if (!want_mako && !want_nr && !want_spatial) {
      id<MTLTexture> drop_tex[D3DM_MAX_LAYERS * D3DM_RING_COUNT * 3];
      struct mtl_mako_session *drop_sess[D3DM_MAX_LAYERS] = {NULL};
      struct d3dm_nr_state drop_nr[D3DM_MAX_LAYERS];
      bool has_drop_nr[D3DM_MAX_LAYERS] = {false};
      bool count_nr_freed[D3DM_MAX_LAYERS] = {false};
      int drop_tex_n = 0;
      pthread_mutex_lock(&g_mu);
      for (int i = 0; i < D3DM_MAX_LAYERS; i++) {
        struct d3dm_layer_slot *sl = &g_slots[i];
        if (!sl->layer_key || sl->decoupled) continue;
        if (sl->last_ns > 0 && t > sl->last_ns + D3DM_RECENT_NS) {
          bool busy = false;
          if (sl->session) {
            for (uint32_t k = 0; k < D3DM_RING_COUNT; k++)
              if (mtl_mako_image_busy(sl->session, k)) { busy = true; break; }
          }
          if (!busy) {
            pthread_mutex_lock(&sl->nr_mu);
            bool nr_idle = (!sl->nr.done_ev || d3dm_nr_wait_idle(&sl->nr, sl->nr.done_seq, 0)) &&
                           (!sl->nr.game_ev || sl->nr.game_seq == 0 || sl->nr.game_ev.signaledValue >= sl->nr.game_seq);
            if (nr_idle) {
              bool no_direct = sl->nr.direct_nr_unsupported;
              drop_nr[i] = sl->nr;
              has_drop_nr[i] = (sl->nr.tried || sl->nr.lib != NULL || sl->nr.ctx != NULL ||
                                sl->nr.done_ev != nil || sl->nr.fp16_tex != nil ||
                                sl->nr.conv_rs != nil || sl->nr.own_q4 != nil ||
                                sl->nr.game_ev != nil || sl->nr.own_rs != nil ||
                                sl->nr.sp_scaler != nil || sl->nr.sp_pq_in != nil ||
                                sl->nr.sp_pq_out != nil || sl->nr.sp_rs != nil);
              count_nr_freed[i] = (sl->nr.ctx != NULL || sl->nr.fp16_tex != nil || sl->nr.own_q4 != nil);
              memset(&sl->nr, 0, sizeof(sl->nr));
              sl->nr.direct_nr_unsupported = no_direct;
              drop_sess[i] = sl->session;
              sl->session = NULL;
              for (uint32_t k = 0; k < D3DM_RING_COUNT; k++) {
                if (sl->offscreen[k]) {
                  drop_tex[drop_tex_n++] = sl->offscreen[k];
                  sl->offscreen[k] = nil;
                }
                if (sl->offscreen_view[k]) {
                  drop_tex[drop_tex_n++] = sl->offscreen_view[k];
                  sl->offscreen_view[k] = nil;
                }
                if (sl->spatial_out[k]) {
                  drop_tex[drop_tex_n++] = sl->spatial_out[k];
                  sl->spatial_out[k] = nil;
                }
              }
              sl->width = sl->height = sl->out_width = sl->out_height = 0;
            }
            pthread_mutex_unlock(&sl->nr_mu);
          }
        }
      }
      pthread_mutex_unlock(&g_mu);
      uint32_t nr_freed = 0, sess_freed = 0;
      for (int i = 0; i < D3DM_MAX_LAYERS; i++) {
        if (drop_sess[i]) { mtl_mako_destroy(drop_sess[i]); sess_freed++; }
        if (has_drop_nr[i]) { d3dm_nr_destroy_state(&drop_nr[i]); if (count_nr_freed[i]) nr_freed++; }
      }
      for (int k = 0; k < drop_tex_n; k++) [drop_tex[k] release];
      if (drop_tex_n > 0 || nr_freed > 0 || sess_freed > 0)
        fprintf(stderr, "[nivovk-mem] trim offscreen=%d nr_ctx=%u mako=%u\n", drop_tex_n, nr_freed, sess_freed);
    }
  }

  if (g_d3dm_mem_status_path[0]) {
    id<MTLDevice> dev = layer.device;
    uint64_t used_mb = dev ? ((uint64_t)dev.currentAllocatedSize >> 20) : 0;
    uint64_t orig_ws = 0;
    if (dev) {
      IMP orig_imp = atomic_load_explicit(&g_orig_dev_working_set, memory_order_acquire);
      orig_ws = orig_imp ? ((uint64_t (*)(id, SEL))orig_imp)(dev, @selector(recommendedMaxWorkingSetSize))
                         : (uint64_t)dev.recommendedMaxWorkingSetSize;
    }
    uint64_t eff_mb = orig_ws > 0 ? (d3dm_effective_budget_bytes(orig_ws) >> 20)
                                  : atomic_load_explicit(&g_d3dm_vram_budget_mb, memory_order_relaxed);
    static _Atomic uint32_t mem_seq = 0;
    uint32_t seq = atomic_fetch_add_explicit(&mem_seq, 1u, memory_order_relaxed) + 1u;
    char tmp[1088];
    int len = snprintf(tmp, sizeof(tmp), "%s.%d.%u", g_d3dm_mem_status_path, (int)getpid(), seq);
    if (len > 0 && (size_t)len < sizeof(tmp)) {
      FILE *f = fopen(tmp, "w");
      if (f) {
        int wr = fprintf(f, "pressure=%s\nused_mb=%llu\nbudget_mb=%llu\nwarn_count=%u\ncrit_count=%u\n",
                         p == 2 ? "critical" : (p == 1 ? "warn" : "normal"),
                         (unsigned long long)used_mb, (unsigned long long)eff_mb,
                         atomic_load_explicit(&g_d3dm_warn_count, memory_order_relaxed),
                         atomic_load_explicit(&g_d3dm_crit_count, memory_order_relaxed));
        int cl = fclose(f);
        if (wr <= 0 || cl != 0 || rename(tmp, g_d3dm_mem_status_path) != 0)
          unlink(tmp);
      }
    }
  }
}

static uint32_t d3dm_safe_dim(double v) {
  if (!isfinite(v) || v < 0.0 || v > 16384.0) return 0;
  return (uint32_t)llround(v);
}

static void hook_layer_set_drawable_size(CAMetalLayer *self, SEL _cmd, CGSize sz) {
  if (g_nivovk_mako_internal_thread ||
      d3dm_caller_is_kosmickrisp(d3dm_drawable_caller(__builtin_frame_address(0)))) {
    ((void (*)(id, SEL, CGSize))g_orig_layer_set_drawable_size)(self, _cmd, sz);
    return;
  }
  d3dm_poll_ctrl_flags(NULL, NULL, NULL);
  int sp_mode = atomic_load_explicit(&g_spatial_mode, memory_order_relaxed);
  CGFloat scale = (isfinite(self.contentsScale) && self.contentsScale > 0.0) ? self.contentsScale : 1.0;
  uint32_t dst_w = d3dm_safe_dim(self.bounds.size.width * scale);
  uint32_t dst_h = d3dm_safe_dim(self.bounds.size.height * scale);
  uint32_t req_w = d3dm_safe_dim(sz.width);
  uint32_t req_h = d3dm_safe_dim(sz.height);
  struct d3dm_layer_slot *sl = get_or_init_nr_slot(self);
  if (sl && sp_mode != 0 && req_w >= 320 && req_h >= 200 &&
      dst_w >= req_w && dst_h >= req_h && (dst_w > req_w || dst_h > req_h)) {
    pthread_mutex_lock(&g_mu);
    sl->game_req_w = req_w;
    sl->game_req_h = req_h;
    sl->decoupled = true;
    pthread_mutex_unlock(&g_mu);
    ((void (*)(id, SEL, CGSize))g_orig_layer_set_drawable_size)(self, _cmd, CGSizeMake(dst_w, dst_h));
    return;
  }
  if (sl) {
    pthread_mutex_lock(&g_mu);
    sl->game_req_w = req_w;
    sl->game_req_h = req_h;
    sl->decoupled = false;
    pthread_mutex_unlock(&g_mu);
  }
  ((void (*)(id, SEL, CGSize))g_orig_layer_set_drawable_size)(self, _cmd, sz);
}

static CGSize hook_layer_drawable_size(CAMetalLayer *self, SEL _cmd) {
  CGSize real = ((CGSize (*)(id, SEL))g_orig_layer_drawable_size)(self, _cmd);
  if (g_nivovk_mako_internal_thread ||
      d3dm_caller_is_kosmickrisp(d3dm_drawable_caller(__builtin_frame_address(0)))) {
    return real;
  }
  pthread_mutex_lock(&g_mu);
  for (int i = 0; i < D3DM_MAX_LAYERS; i++) {
    if (g_slots[i].layer_key == (__bridge void *)self && g_slots[i].decoupled &&
        g_slots[i].game_req_w >= 320 && g_slots[i].game_req_h >= 200) {
      CGSize r = CGSizeMake(g_slots[i].game_req_w, g_slots[i].game_req_h);
      pthread_mutex_unlock(&g_mu);
      return r;
    }
  }
  pthread_mutex_unlock(&g_mu);
  return real;
}

static id<CAMetalDrawable> hook_layer_next_drawable(CAMetalLayer *self, SEL _cmd) {
  if (g_nivovk_mako_internal_thread) {
    return ((id<CAMetalDrawable> (*)(id, SEL))g_orig_layer_next_drawable)(self, _cmd);
  }
  bool want_mako = false, want_nr = false;
  d3dm_poll_ctrl_flags(&want_mako, &want_nr, NULL);
  int sp_mode = atomic_load_explicit(&g_spatial_mode, memory_order_relaxed);
  bool want_spatial = (sp_mode != 0);
  int fps_cap = atomic_load_explicit(&g_fps_cap, memory_order_relaxed);
  /* Never double-hook a Vulkan/vkd3d present coming from KosmicKrisp itself,
   * while still hooking D3DMetal / DXMT presents in dual-API games like PoE2. */
  if (d3dm_caller_is_kosmickrisp(d3dm_drawable_caller(__builtin_frame_address(0)))) {
    return ((id<CAMetalDrawable> (*)(id, SEL))g_orig_layer_next_drawable)(self, _cmd);
  }

  int sp_mode_now = atomic_load_explicit(&g_spatial_mode, memory_order_relaxed);
  d3dm_mem_guard_frame_tick(self, want_mako, want_nr, sp_mode_now != 0);

  CGSize realSz = g_orig_layer_drawable_size
    ? ((CGSize (*)(id, SEL))g_orig_layer_drawable_size)(self, @selector(drawableSize))
    : self.drawableSize;
  uint32_t dst_w = d3dm_safe_dim(realSz.width);
  uint32_t dst_h = d3dm_safe_dim(realSz.height);
  uint32_t w = dst_w, h = dst_h;
  bool decoupled = false;
  pthread_mutex_lock(&g_mu);
  for (int i = 0; i < D3DM_MAX_LAYERS; i++) {
    if (g_slots[i].layer_key == (__bridge void *)self && g_slots[i].decoupled &&
        g_slots[i].game_req_w >= 320 && g_slots[i].game_req_h >= 200) {
      w = g_slots[i].game_req_w;
      h = g_slots[i].game_req_h;
      decoupled = true;
      break;
    }
  }
  pthread_mutex_unlock(&g_mu);
  if (w < 320 || h < 200) {
    return ((id<CAMetalDrawable> (*)(id, SEL))g_orig_layer_next_drawable)(self, _cmd);
  }

  /* Handle dynamic toggles & window resize for decoupled spatial scaling. */
  if (!want_spatial && decoupled) {
    pthread_mutex_lock(&g_mu);
    for (int i = 0; i < D3DM_MAX_LAYERS; i++) {
      if (g_slots[i].layer_key == (__bridge void *)self) { g_slots[i].decoupled = false; break; }
    }
    pthread_mutex_unlock(&g_mu);
    decoupled = false;
    dst_w = w; dst_h = h;
    if (g_orig_layer_set_drawable_size)
      ((void (*)(id, SEL, CGSize))g_orig_layer_set_drawable_size)(self, @selector(setDrawableSize:), CGSizeMake(w, h));
  } else if (want_spatial) {
    CGFloat scale = (isfinite(self.contentsScale) && self.contentsScale > 0.0) ? self.contentsScale : 1.0;
    uint32_t bw = d3dm_safe_dim(self.bounds.size.width * scale);
    uint32_t bh = d3dm_safe_dim(self.bounds.size.height * scale);
    if (bw >= w && bh >= h && (bw > w || bh > h)) {
      if (!decoupled || bw != dst_w || bh != dst_h) {
        dst_w = bw; dst_h = bh; decoupled = true;
        struct d3dm_layer_slot *dsl = get_or_init_nr_slot(self);
        if (dsl) {
          pthread_mutex_lock(&g_mu);
          dsl->game_req_w = w; dsl->game_req_h = h; dsl->decoupled = true;
          pthread_mutex_unlock(&g_mu);
        }
        if (g_orig_layer_set_drawable_size)
          ((void (*)(id, SEL, CGSize))g_orig_layer_set_drawable_size)(self, @selector(setDrawableSize:), CGSizeMake(dst_w, dst_h));
      }
    } else if (decoupled) {
      pthread_mutex_lock(&g_mu);
      for (int i = 0; i < D3DM_MAX_LAYERS; i++) {
        if (g_slots[i].layer_key == (__bridge void *)self) { g_slots[i].decoupled = false; break; }
      }
      pthread_mutex_unlock(&g_mu);
      decoupled = false;
      dst_w = w; dst_h = h;
      if (g_orig_layer_set_drawable_size)
        ((void (*)(id, SEL, CGSize))g_orig_layer_set_drawable_size)(self, @selector(setDrawableSize:), CGSizeMake(w, h));
    }
  }

  /* Real FPS cap runs before FG multiplies frames and even when NivoANE/FG are both off. */
  d3dm_fps_cap_wait(self, fps_cap);

  if (!want_mako && !want_nr && !want_spatial && !decoupled) {
    return ((id<CAMetalDrawable> (*)(id, SEL))g_orig_layer_next_drawable)(self, _cmd);
  }

  /* Zero-copy bypass: only when MAKO FG and Spatial are both OFF and not decoupled. */
  if (!want_mako && !want_spatial && !decoupled && want_nr) {
    struct d3dm_layer_slot *nr_sl = get_or_init_nr_slot(self);
    if (!nr_sl || !nr_sl->nr.direct_nr_unsupported) {
      if (self.framebufferOnly) self.framebufferOnly = NO;
      id<CAMetalDrawable> realDrw = ((id<CAMetalDrawable> (*)(id, SEL))g_orig_layer_next_drawable)(self, _cmd);
      if (realDrw) {
        MTLTextureUsage u = realDrw.texture.usage;
        if ((u & (MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite)) ==
            (MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite)) {
          return realDrw;
        }
        if (nr_sl) nr_sl->nr.direct_nr_unsupported = true;
        return realDrw;
      }
    }
  }

  MTLPixelFormat pf = self.pixelFormat;
  bool edr = self.wantsExtendedDynamicRangeContent ? true : false;
  bool need_sp_buf = decoupled || (want_spatial && sp_mode == 2);
  struct d3dm_layer_slot *sl = get_or_init_slot(self, w, h, dst_w, dst_h, need_sp_buf, pf, edr);
  if (!sl) {
    return ((id<CAMetalDrawable> (*)(id, SEL))g_orig_layer_next_drawable)(self, _cmd);
  }

  pthread_mutex_lock(&g_mu);
  struct mtl_mako_session *sess = sl->session;
  uint32_t idx = sl->next_idx % D3DM_RING_COUNT;
  sl->next_idx++;
  id<MTLTexture> tex = [(sl->offscreen_view[idx] ?: sl->offscreen[idx]) retain];
  NSUInteger did = g_next_drawable_id++;
  pthread_mutex_unlock(&g_mu);

  if (!sess || !tex) {
    [tex release];
    return ((id<CAMetalDrawable> (*)(id, SEL))g_orig_layer_next_drawable)(self, _cmd);
  }

  /* Wait briefly if MAKO copy_in is still reading this offscreen ring slot. */
  for (int spin = 0; spin < 250 && mtl_mako_image_busy(sess, idx); spin++) {
    usleep(200);
  }

  NivoProxyDrawable *proxy = [[NivoProxyDrawable alloc] initWithTexture:tex
                                                                  layer:self
                                                             drawableID:did
                                                                 imgIdx:idx];
  [tex release];
  return [proxy autorelease];
}

/* Tell the panel which features that are switched on do not run here, and why: status.txt next to the ctrl file,
 * written every 2 s while the game presents. The panel ignores an old one. */
enum d3dm_nr_why { NR_OFF, NR_OK, NR_METAL3, NR_FAILED };
static _Atomic uint64_t g_kk_present_ns; /* last frame KosmicKrisp presented in a process that also has DXMT */
static _Atomic bool g_status_written;

/* A game can draw with KosmicKrisp and have a DXMT layer besides it (Gears 5). KosmicKrisp's frames are the game then:
 * drop what the DXMT layer reported, the launcher knows the route of a game that reports nothing. */
static void d3dm_note_kk_present(void) {
  atomic_store_explicit(&g_kk_present_ns, now_ns(), memory_order_relaxed);
  if (!atomic_exchange(&g_status_written, false)) return;
  const char *ctrl = getenv("MESA_KK_NR_CTRL"), *slash = ctrl ? strrchr(ctrl, '/') : NULL;
  char path[1100];
  int n = slash ? snprintf(path, sizeof(path), "%.*s/status.txt", (int)(slash - ctrl), ctrl) : 0;
  if (n > 0 && n < (int)sizeof(path)) unlink(path);
}

static bool d3dm_kk_is_the_game(void) {
  const char *dxmt = getenv("NIVOVK_DXMT_HOOK");
  uint64_t kk = atomic_load_explicit(&g_kk_present_ns, memory_order_relaxed), t = now_ns();
  return dxmt && dxmt[0] && kk && (t < kk || t - kk < D3DM_RECENT_NS);
}

static void d3dm_report_status_ex(enum d3dm_nr_why nr, bool native_mtl4, bool is_kk) {
  if (!is_kk && d3dm_kk_is_the_game()) return;
  static pthread_mutex_t mu = PTHREAD_MUTEX_INITIALIZER;
  static uint64_t first_ns = 0, last_ns = 0;
  static uint64_t presents = 0, last_presents = 0;
  static bool saw_mtl4 = false;
  uint64_t t = now_ns();
  if (pthread_mutex_trylock(&mu) != 0) return;
  if (!first_ns) first_ns = t;
  presents++;
  if (native_mtl4) saw_mtl4 = true;
  const char *ctrl = getenv("MESA_KK_NR_CTRL");
  const char *slash = ctrl ? strrchr(ctrl, '/') : NULL;
  if (slash && t - last_ns >= 2000000000ull) {
    uint64_t dt_ns = last_ns ? (t - last_ns) : (t - first_ns);
    uint64_t dp = presents - last_presents;
    int fps = (dt_ns >= 500000000ull) ? (int)((dp * 1000000000ull + dt_ns / 2) / dt_ns) : 0;
    unsigned play_s = (unsigned)((t - first_ns) / 1000000000ull);
    last_ns = t;
    last_presents = presents;
    uint64_t up = atomic_load(&g_last_upscale_ns);
    const char *fg = "off";
    if (atomic_load_explicit(&g_want_warp, memory_order_relaxed))
      /* An upscale alone is not enough: NivoFG can still be without memory or a usable depth. */
      fg = mtl_mako_generated_within(D3DM_RECENT_NS) ? "ok"
           : ((up && (t < up || t - up < D3DM_RECENT_NS)) || t - first_ns < D3DM_RECENT_NS) ? "wait" : "noupscale";
    const char *dxmt = getenv("NIVOVK_DXMT_HOOK");
    bool is_dxmt = (dxmt && dxmt[0] != '\0');
    const char *route = is_kk ? "kosmickrisp" : (is_dxmt ? "dxmt" : "d3dmetal");
    const char *api = is_kk ? "vulkan" : (is_dxmt ? "dx11" : (saw_mtl4 ? "dx12" : "dx11"));
    if (is_kk) fg = "off";
    const char *upscale = is_kk ? "unknown" : ((up != 0) ? "yes" : "no");
    static const char *const names[] = {"off", "ok", "metal3", "failed"};
    char path[1100], tmp[1200];
    int n = snprintf(path, sizeof(path), "%.*s/status.txt", (int)(slash - ctrl), ctrl);
    if (n > 0 && n < (int)sizeof(path)) {
      snprintf(tmp, sizeof(tmp), "%s.%d", path, (int)getpid());
      FILE *fp = fopen(tmp, "w");
      if (fp) {
        bool ok = fprintf(fp, "nr=%s\nfg=%s\nroute=%s\napi=%s\nupscale=%s\nplay_s=%u\nfps=%d\n",
                          names[nr], fg, route, api, upscale, play_s, fps) > 0;
        if (fclose(fp) != 0 || !ok || rename(tmp, path) != 0) unlink(tmp);
        else atomic_store(&g_status_written, true);
      }
    }
  }
  pthread_mutex_unlock(&mu);
}

static void d3dm_report_status(enum d3dm_nr_why nr, bool native_mtl4) {
  d3dm_report_status_ex(nr, native_mtl4, false);
}

static bool enqueue_proxy_present(void *queue_or_cb, bool is_mtl4, id drawable, double min_dur_s) {
  if (![drawable isKindOfClass:[NivoProxyDrawable class]]) return false;
  NivoProxyDrawable *proxy = (NivoProxyDrawable *)drawable;
  CAMetalLayer *layer = proxy.layer;
  id<MTLTexture> tex = proxy.texture;
  if (!layer || !tex) return true;
  d3dm_probe_present(tex, is_mtl4, true);

  if (layer.displaySyncEnabled) layer.displaySyncEnabled = NO;

  struct d3dm_layer_slot *sl = NULL;
  struct mtl_mako_session *sess = NULL;
  double dt_s = 0.0;
  uint64_t t_now = now_ns();

  pthread_mutex_lock(&g_mu);
  for (int i = 0; i < D3DM_MAX_LAYERS; i++) {
    if (g_slots[i].layer_key == (__bridge void *)layer) {
      sl = &g_slots[i];
      sess = sl->session;
      if (sl->last_ns > 0 && t_now > sl->last_ns)
        dt_s = (double)(t_now - sl->last_ns) * 1e-9;
      sl->last_ns = t_now;
      break;
    }
  }
  pthread_mutex_unlock(&g_mu);

  if (!sess) {
    [proxy firePresentedWithRealDrawable:nil];
    return true;
  }

  /* Run Spatial Upscaling (if decoupled or CAS active) then Open NivoANE inline on Metal 4 before MAKO/NivoFG. */
  bool native_mtl4 = is_mtl4;
  bool want_mako = false, want_nr = false;
  d3dm_poll_ctrl_flags(&want_mako, &want_nr, NULL);
  int sp_mode = atomic_load_explicit(&g_spatial_mode, memory_order_relaxed);
  float sp_sharp = (float)atomic_load_explicit(&g_spatial_sharp_x100, memory_order_relaxed) * 0.01f;
  uint64_t last_temp = atomic_load_explicit(&g_last_upscale_ns, memory_order_relaxed);
  bool recent_temporal = (last_temp > 0 && t_now >= last_temp && (t_now - last_temp) < 500000000ull);
  id<MTLTexture> sp_out = nil;
  id<MTLTexture> raw_tex = nil;
  uint32_t sess_w = 0, sess_h = 0;
  if (sl && proxy.imgIdx < D3DM_RING_COUNT) {
    pthread_mutex_lock(&g_mu);
    raw_tex = [sl->offscreen[proxy.imgIdx] retain];
    sp_out = [sl->spatial_out[proxy.imgIdx] retain];
    sess_w = sl->out_width;
    sess_h = sl->out_height;
    pthread_mutex_unlock(&g_mu);
  }
  id<MTLTexture> work_tex = raw_tex ?: tex;
  bool run_spatial = (sp_out != nil) &&
                     (sp_out.width > work_tex.width || sp_out.height > work_tex.height ||
                      (sp_mode == 2 && !recent_temporal && sp_sharp > 0.01f));
  bool allow_mfx = !recent_temporal && (sp_mode != 0);
  id<MTLTexture> present_tex = work_tex;
  bool nr_failed = false;
  if (sl) {
    pthread_mutex_lock(&sl->nr_mu);
    if (is_mtl4) {
      if (run_spatial && d3dm_spatial_run_mtl4(&sl->nr, (__bridge id<MTL4CommandQueue>)queue_or_cb,
                                               work_tex, sp_out, proxy.imgIdx, sl->hdr, sp_mode, sp_sharp, allow_mfx)) {
        present_tex = sp_out;
      }
      if (want_nr) {
        d3dm_nr_run_mtl4(&sl->nr, (__bridge id<MTL4CommandQueue>)queue_or_cb, present_tex, proxy.imgIdx, sl->hdr);
      }
    } else {
      id<MTL4CommandQueue> q = d3dm_nr_metal3(&sl->nr, (__bridge id<MTLCommandBuffer>)queue_or_cb,
                                              work_tex, sp_out, proxy.imgIdx, sl->hdr, want_nr,
                                              run_spatial, sp_mode, sp_sharp, allow_mfx, &present_tex);
      if (q) {
        queue_or_cb = (__bridge void *)q;
        is_mtl4 = true;
      }
    }
    nr_failed = sl->nr.failed;
    pthread_mutex_unlock(&sl->nr_mu);
  }
  d3dm_report_status(!want_nr || !sl ? NR_OFF : !is_mtl4 ? NR_METAL3 : nr_failed ? NR_FAILED : NR_OK, native_mtl4);

  /* Guard against out-of-bounds copyFromTexture in mtl_mako_fg if spatial failed/skipped while decoupled. */
  bool dim_ok = (sess_w == 0 || sess_h == 0 ||
                 (present_tex.width == sess_w && present_tex.height == sess_h));
  bool allow_fg = want_mako && dim_ok;
  int fgw_entry = (allow_fg && atomic_load_explicit(&g_want_warp, memory_order_relaxed)) ? d3dm_fgw_take() : -1;
  mtl_mako_enqueue_present_nivofg(sess, queue_or_cb, is_mtl4,
                                  (__bridge mtl_texture *)present_tex,
                                  proxy.imgIdx, (__bridge void *)layer,
                                  dt_s, display_refresh_period_s(), min_dur_s, allow_fg,
                                  proxy_on_real_drawable,
                                  (void *)[proxy retain], fgw_entry);
  [raw_tex release];
  [sp_out release];
  return true;
}

/* NivoFG: the game's commits, to know when an upscale's command buffer is
 * on the queue (d3dm_fgw_commit signals the upscale's serial after it). */
static IMP g_orig_q4_commit = NULL;
static IMP g_orig_q4_commit_opt = NULL;

static void hook_q4_commit(id self, SEL _cmd, id const *cbs, NSUInteger n) {
  ((void (*)(id, SEL, id const *, NSUInteger))g_orig_q4_commit)(self, _cmd, cbs, n);
  if (!g_nivovk_mako_internal_thread) d3dm_fgw_commit(self, cbs, n);
}

static void hook_q4_commit_opt(id self, SEL _cmd, id const *cbs, NSUInteger n, id opt) {
  ((void (*)(id, SEL, id const *, NSUInteger, id))g_orig_q4_commit_opt)(self, _cmd, cbs, n, opt);
  if (!g_nivovk_mako_internal_thread) d3dm_fgw_commit(self, cbs, n);
}

static void hook_q4_wait_drawable(id self, SEL _cmd, id<MTLDrawable> drawable) {
  if ([drawable isKindOfClass:[NivoProxyDrawable class]]) return;
  ((void (*)(id, SEL, id<MTLDrawable>))g_orig_q4_wait_drawable)(self, _cmd, drawable);
}

/* NIVOVK_FG_PROBE: a game present to the layer's own drawable (not the MAKO
 * presenter's own presents). */
static void probe_real_present(id<MTLDrawable> drawable, bool mtl4) {
  if (d3dm_probe_on() && !g_nivovk_mako_internal_thread &&
      [drawable conformsToProtocol:@protocol(CAMetalDrawable)])
    d3dm_probe_present(((id<CAMetalDrawable>)drawable).texture, mtl4, false);
}

static void hook_q4_signal_drawable(id self, SEL _cmd, id<MTLDrawable> drawable) {
  if (enqueue_proxy_present((__bridge void *)self, true, drawable, 0.0)) return;
  probe_real_present(drawable, true);
  /* Zero-copy direct Open NivoANE path when MAKO FG is OFF and real CAMetalDrawable is used. */
  if (!g_nivovk_mako_internal_thread && [drawable conformsToProtocol:@protocol(CAMetalDrawable)]) {
    if (d3dm_caller_is_kosmickrisp(__builtin_return_address(0))) {
      /* KosmicKrisp handles Vulkan presents natively. If D3DMetal was picked for a Vulkan game,
       * report Vulkan · KosmicKrisp so the Launcher suggests switching back to Vulkan / DX 11 & 12. */
      const char *dxmt = getenv("NIVOVK_DXMT_HOOK");
      if (!(dxmt && dxmt[0])) d3dm_report_status_ex(NR_OFF, true, true);
      else d3dm_note_kk_present();
    } else {
      bool want_mako = false, want_nr = false;
      d3dm_poll_ctrl_flags(&want_mako, &want_nr, NULL);
      bool reported = false;
      if (want_nr && !want_mako) {
        id<CAMetalDrawable> md = (id<CAMetalDrawable>)drawable;
        id<MTLTexture> tex = md.texture;
        CAMetalLayer *layer = md.layer;
        if (tex && layer && tex.width >= 320 && tex.height >= 200 &&
            ((tex.usage & (MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite)) ==
             (MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite))) {
          struct d3dm_layer_slot *sl = get_or_init_nr_slot(layer);
          if (sl) {
            pthread_mutex_lock(&sl->nr_mu);
            uint32_t idx = sl->nr.direct_idx++ % D3DM_RING_COUNT;
            bool edr = layer.wantsExtendedDynamicRangeContent ? true : false;
            d3dm_nr_run_mtl4(&sl->nr, (__bridge id<MTL4CommandQueue>)self, tex, idx, edr);
            bool nr_failed = sl->nr.failed;
            pthread_mutex_unlock(&sl->nr_mu);
            d3dm_report_status(nr_failed ? NR_FAILED : NR_OK, true);
            reported = true;
          }
        }
      }
      if (!reported) d3dm_report_status(NR_OFF, true);
    }
  }
  if (!g_nivovk_mako_internal_thread) d3dm_cap_present(self, drawable);
  ((void (*)(id, SEL, id<MTLDrawable>))g_orig_q4_signal_drawable)(self, _cmd, drawable);
}

/* A game that presents through Metal 3 on a real drawable (FG off). KosmicKrisp has its own NivoANE. */
static void d3dm_report_metal3(id<MTLDrawable> drawable, void *ra) {
  bool want_nr = false;
  d3dm_poll_ctrl_flags(NULL, &want_nr, NULL);
  if (g_nivovk_mako_internal_thread || d3dm_caller_is_kosmickrisp(ra)) return;
  if (want_nr && [drawable conformsToProtocol:@protocol(CAMetalDrawable)]) {
    CAMetalLayer *layer = ((id<CAMetalDrawable>)drawable).layer;
    struct d3dm_layer_slot *sl = get_or_init_nr_slot(layer);
    if (sl && !sl->nr.direct_nr_unsupported) {
      /* Metal 3 cannot run NivoANE in-place on a real drawable; route subsequent frames
       * through the offscreen proxy ring so d3dm_nr_metal3 runs on own_q4. */
      sl->nr.direct_nr_unsupported = true;
      return;
    }
  }
  d3dm_report_status(want_nr ? NR_METAL3 : NR_OFF, false);
}

static void hook_cb3_present(id self, SEL _cmd, id<MTLDrawable> drawable) {
  if (enqueue_proxy_present((__bridge void *)self, false, drawable, 0.0)) return;
  probe_real_present(drawable, false);
  d3dm_report_metal3(drawable, __builtin_return_address(0));
  ((void (*)(id, SEL, id<MTLDrawable>))g_orig_cb3_present)(self, _cmd, drawable);
}

static void hook_cb3_present_min_dur(id self, SEL _cmd, id<MTLDrawable> drawable, CFTimeInterval dur) {
  if (enqueue_proxy_present((__bridge void *)self, false, drawable, dur)) return;
  probe_real_present(drawable, false);
  d3dm_report_metal3(drawable, __builtin_return_address(0));
  ((void (*)(id, SEL, id<MTLDrawable>, CFTimeInterval))g_orig_cb3_present_min_dur)(self, _cmd, drawable, dur);
}

__attribute__((visibility("default")))
void nivovk_d3dm_mako_init(void) {
  if (d3dm_is_store_process()) return;
  const char *nrLib = getenv("MESA_KK_NR_LIB");
  const char *nrGen = getenv("MESA_KK_NR_GENERIC");
  bool nrAvail = (nrLib && nrLib[0] && nrGen && atoi(nrGen) != 0);
  const char *fsrEnv = getenv("MESA_KK_FSR4");
  bool fsrAvail = (fsrEnv && fsrEnv[0] && strcmp(fsrEnv, "0") != 0);
  const char *probeEnv = getenv("NIVOVK_FG_PROBE");
  const char *capEnv = getenv("NIVOVK_FG_CAPTURE");
  bool probe = (probeEnv && probeEnv[0] && strcmp(probeEnv, "0") != 0) || (capEnv && capEnv[0]);
  const char *ctrlEnv = getenv("MESA_KK_NR_CTRL");
  bool ctrlAvail = (ctrlEnv && ctrlEnv[0]);
  const char *vramEnv = getenv("NIVOVK_VRAM_BUDGET_MB");
  const char *mgEnv = getenv("NIVOVK_MEM_GUARD");
  bool vramAvail = (vramEnv && vramEnv[0] && atoi(vramEnv) > 0) || (mgEnv && mgEnv[0] && atoi(mgEnv) != 0);
  const char *spEnv = getenv("MESA_KK_SPATIAL_UPSCALE");
  bool spAvail = (spEnv && spEnv[0] && strcmp(spEnv, "0") != 0);
  if (!mtl_mako_enabled() && !nrAvail && !fsrAvail && !probe && !ctrlAvail && !vramAvail && !spAvail) return;
  pthread_mutex_lock(&g_mu);
  if (g_hooked) {
    pthread_mutex_unlock(&g_mu);
    return;
  }
  g_hooked = true;
  pthread_mutex_unlock(&g_mu);

  d3dm_mem_pressure_init();
  d3dm_poll_ctrl_flags(NULL, NULL, NULL);

  @autoreleasepool {
    Class layerCls = [CAMetalLayer class];
    Method ml = class_getInstanceMethod(layerCls, @selector(nextDrawable));
    if (ml) g_orig_layer_next_drawable = method_setImplementation(ml, (IMP)hook_layer_next_drawable);
    Method msd = class_getInstanceMethod(layerCls, @selector(setDrawableSize:));
    if (msd) g_orig_layer_set_drawable_size = method_setImplementation(msd, (IMP)hook_layer_set_drawable_size);
    Method mgd = class_getInstanceMethod(layerCls, @selector(drawableSize));
    if (mgd) g_orig_layer_drawable_size = method_setImplementation(mgd, (IMP)hook_layer_drawable_size);

    Class fxDescCls = [MTLFXTemporalScalerDescriptor class];
    Method mfx = class_getInstanceMethod(fxDescCls, @selector(newTemporalScalerWithDevice:compiler:));
    if (mfx) g_orig_fx_new_mtl4 = method_setImplementation(mfx, (IMP)hook_fx_new_mtl4);

    id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
    if (!dev) return;

    const char *swizEnv = getenv("NIVOVK_D3DM_SWIZZLE_VRAM");
    if (vramAvail && (!swizEnv || strcmp(swizEnv, "0") != 0) && !d3dm_is_store_process()) {
      Method mws = class_getInstanceMethod(object_getClass(dev), @selector(recommendedMaxWorkingSetSize));
      if (mws) {
        atomic_store_explicit(&g_orig_dev_working_set, method_getImplementation(mws), memory_order_release);
        method_setImplementation(mws, (IMP)hook_dev_working_set);
      }
    }

    const char *q4Name = "none";
    if ([dev respondsToSelector:@selector(newMTL4CommandQueue)]) {
      id q4 = [dev newMTL4CommandQueue];
      if (q4) {
        Class q4Cls = object_getClass(q4);
        Method mc = class_getInstanceMethod(q4Cls, @selector(commit:count:));
        if (mc) g_orig_q4_commit = method_setImplementation(mc, (IMP)hook_q4_commit);
        Method mco = class_getInstanceMethod(q4Cls, @selector(commit:count:options:));
        if (mco) g_orig_q4_commit_opt = method_setImplementation(mco, (IMP)hook_q4_commit_opt);
        Method mw = class_getInstanceMethod(q4Cls, @selector(waitForDrawable:));
        if (mw) g_orig_q4_wait_drawable = method_setImplementation(mw, (IMP)hook_q4_wait_drawable);
        Method ms = class_getInstanceMethod(q4Cls, @selector(signalDrawable:));
        if (ms) {
          g_orig_q4_signal_drawable = method_setImplementation(ms, (IMP)hook_q4_signal_drawable);
          q4Name = class_getName(q4Cls);
        }
        [q4 release];
      }
    }

    const char *cb3Name = "none";
    id<MTLCommandQueue> q3 = [dev newCommandQueue];
    if (q3) {
      id<MTLCommandBuffer> cb3 = [q3 commandBuffer];
      if (cb3) {
        Class cbCls = object_getClass(cb3);
        Method mc1 = class_getInstanceMethod(cbCls, @selector(presentDrawable:));
        if (mc1) {
          g_orig_cb3_present = method_setImplementation(mc1, (IMP)hook_cb3_present);
          cb3Name = class_getName(cbCls);
        }
        Method mc2 = class_getInstanceMethod(cbCls, @selector(presentDrawable:afterMinimumDuration:));
        if (mc2) g_orig_cb3_present_min_dur = method_setImplementation(mc2, (IMP)hook_cb3_present_min_dur);
      }
      [q3 release];
    }
    [dev release];
    d3dm_probe_init();
    d3dm_cap_init();

    fprintf(stderr, "[nivovk-d3dm-mako] proxy-ring active: Metal4=%s Metal3=%s\n", q4Name, cb3Name);
  }
}

__attribute__((constructor))
static void d3dm_mako_ctor(void) {
  nivovk_d3dm_mako_init();
}
