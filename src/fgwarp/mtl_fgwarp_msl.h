/*
 * Copyright 2026 Sercan Firat, Nivogli
 * SPDX-License-Identifier: MIT
 */

/* Our own 2x frame generation warp (reports/claude-fg2x-design.md, step 5):
 * Metal source for KK's frame generation (mtl_fgwarp.m) and for the offline
 * test tools/fgoff, which includes this file, so both run the same kernels.
 *
 * Passes, in order, with a barrier between each:
 *   wclear, wdilate, wsplat, wsplat2, wfill  render size, any group size
 *   wresolve                                 output size, whole 8x8 groups
 *   wfxmix                                   output size (fx 2 and 3)
 * Buffers per render pixel: key 4 B (0: wclear; 2: wsplat..wfill), dil 8 B
 * (0), ip 8 B (4: wsplat2, wfill; 0: wresolve). Depth is read as depth2d (Depth32Float, its stencil
 * format or Depth16Unorm), or, built with FGWARP_COLOR_DEPTH, as an R32Float color texture
 * (Enshrouded's depth for the scale). */

#ifndef MTL_FGWARP_MSL_H
#define MTL_FGWARP_MSL_H 1

#include <stdint.h>

/* The kernels' constants (WP in the source). */
struct mtl_fgwarp_wp {
   float scale_x, scale_y; /* motion to render pixels */
   uint32_t w, h;          /* render size */
   uint32_t W, H;          /* output size */
   uint32_t rev;           /* depth reversed */
   float tol;              /* how much nearer a side's surface may be */
   uint32_t fx;            /* 0 none, 1 hard block switch, 2 and 3 with wfxmix */
   float fxk;              /* block blend threshold */
   /* With the HUD in the colour (no HUD pass): a pixel whose colour changes
    * by at most st in every channel between the two frames is still, and
    * stays where it is; 0 off. */
   float st;
   uint32_t pad; /* to the MSL struct's 48 bytes (float2 alignment) */
};

#define MTL_FGWARP_TOL 0.03f
#define MTL_FGWARP_FX 3
#define MTL_FGWARP_FXK 0.7f
#define MTL_FGWARP_ST (1.5f / 255.0f)

static const char mtl_fgwarp_msl[] =
"#include <metal_stdlib>\n"
"using namespace metal;\n"
"// Own 2x warp (design 6). Render size unless noted. Motion d points from C (newer)\n"
"// to its place in P (older); the middle frame is at C + d/2.\n"
"#ifdef FGWARP_COLOR_DEPTH\n"
"#define DTEX texture2d<float, access::read>\n"
"#define DREAD(t, c) (t).read(c).x\n"
"#else\n"
"#define DTEX depth2d<float, access::read>\n"
"#define DREAD(t, c) (t).read(c)\n"
"#endif\n"
"struct WP { float2 scale; uint w, h, W, H, rev; float tol; uint fx; float fxk; float st; };\n"
"inline float near_of(float d, uint rev) { return max(rev ? d : 1.0f - d, 1e-30f); }\n"
"// dil and ip hold 8 bytes a pixel: motion as half2 (bits in x), nearness in y.\n"
"inline float2 packv(float2 mo, float n) { return float2(as_type<float>(half2(mo)), n); }\n"
"inline float2 mov(float2 v) { return float2(as_type<half2>(v.x)); }\n"
"// Still pixels (WP.st): the same colour in both frames, most likely the HUD.\n"
"inline bool still(texture2d<float> P, texture2d<float> C, uint2 c, float t) {\n"
"  return all(abs(P.read(c).rgb - C.read(c).rgb) <= t);\n"
"}\n"
"kernel void wclear(device atomic_uint *key [[buffer(0)]], constant WP &p [[buffer(1)]],\n"
"                   uint2 id [[thread_position_in_grid]]) {\n"
"  if (id.x >= p.w || id.y >= p.h) return;\n"
"  atomic_store_explicit(&key[id.y * p.w + id.x], 0u, memory_order_relaxed);\n"
"}\n"
"// Pass 1: motion and depth of the nearest surface in each 3x3 area, in render pixels.\n"
"kernel void wdilate(texture2d<float, access::read> mv [[texture(0)]],\n"
"                    DTEX dep [[texture(1)]],\n"
"                    device float2 *dil [[buffer(0)]], constant WP &p [[buffer(1)]],\n"
"                    uint2 id [[thread_position_in_grid]]) {\n"
"  if (id.x >= p.w || id.y >= p.h) return;\n"
"  int2 best = int2(id); float bn = -1.0f;\n"
"  for (int dy = -1; dy <= 1; dy++) for (int dx = -1; dx <= 1; dx++) {\n"
"    int2 q = clamp(int2(id) + int2(dx, dy), int2(0), int2(p.w - 1, p.h - 1));\n"
"    float n = near_of(DREAD(dep, uint2(q)), p.rev);\n"
"    if (n > bn) { bn = n; best = q; }\n"
"  }\n"
"  dil[id.y * p.w + id.x] = packv(mv.read(uint2(best)).xy * p.scale, bn);\n"
"}\n"
"// Pass 2a: push depth to the middle, nearest wins (2x2 footprint against cracks).\n"
"kernel void wsplat(device const float2 *dil [[buffer(0)]], constant WP &p [[buffer(1)]],\n"
"                   device atomic_uint *key [[buffer(2)]], uint2 id [[thread_position_in_grid]]) {\n"
"  if (id.x >= p.w || id.y >= p.h) return;\n"
"  float2 v = dil[id.y * p.w + id.x];\n"
"  int2 b = int2(floor(float2(id) + mov(v) * 0.5f));\n"
"  uint k = as_type<uint>(v.y);\n"
"  for (int j = 0; j < 4; j++) {\n"
"    int2 q = b + int2(j & 1, j >> 1);\n"
"    if (q.x < 0 || q.y < 0 || q.x >= int(p.w) || q.y >= int(p.h)) continue;\n"
"    atomic_fetch_max_explicit(&key[q.y * p.w + q.x], k, memory_order_relaxed);\n"
"  }\n"
"}\n"
"// Pass 2b: the winners write their motion and nearness to ip.\n"
"kernel void wsplat2(device const float2 *dil [[buffer(0)]], constant WP &p [[buffer(1)]],\n"
"                    device atomic_uint *key [[buffer(2)]], device float2 *ip [[buffer(4)]],\n"
"                    uint2 id [[thread_position_in_grid]]) {\n"
"  if (id.x >= p.w || id.y >= p.h) return;\n"
"  float2 v = dil[id.y * p.w + id.x];\n"
"  int2 b = int2(floor(float2(id) + mov(v) * 0.5f));\n"
"  uint k = as_type<uint>(v.y);\n"
"  for (int j = 0; j < 4; j++) {\n"
"    int2 q = b + int2(j & 1, j >> 1);\n"
"    if (q.x < 0 || q.y < 0 || q.x >= int(p.w) || q.y >= int(p.h)) continue;\n"
"    uint i = q.y * p.w + q.x;\n"
"    if (atomic_load_explicit(&key[i], memory_order_relaxed) == k) ip[i] = v;\n"
"  }\n"
"}\n"
"// Pass 2c: holes (areas uncovered at the middle) take the farthest surface nearby.\n"
"// Covered pixels were written by wsplat2 and are only read here.\n"
"kernel void wfill(device const float2 *dil [[buffer(0)]], constant WP &p [[buffer(1)]],\n"
"                  device atomic_uint *key [[buffer(2)]],\n"
"                  device float2 *ip [[buffer(4)]], uint2 id [[thread_position_in_grid]]) {\n"
"  if (id.x >= p.w || id.y >= p.h) return;\n"
"  uint i = id.y * p.w + id.x;\n"
"  if (atomic_load_explicit(&key[i], memory_order_relaxed)) return;\n"
"  float bn = INFINITY; float2 bm = 0;\n"
"  for (int dy = -4; dy <= 4; dy++) for (int dx = -4; dx <= 4; dx++) {\n"
"    int2 q = int2(id) + int2(dx, dy);\n"
"    if (q.x < 0 || q.y < 0 || q.x >= int(p.w) || q.y >= int(p.h)) continue;\n"
"    uint j = q.y * p.w + q.x;\n"
"    uint kk = atomic_load_explicit(&key[j], memory_order_relaxed);\n"
"    if (kk && as_type<float>(kk) < bn) { bn = as_type<float>(kk); bm = ip[j]; }\n"
"  }\n"
"  ip[i] = isinf(bn) ? dil[i] : bm;\n"
"}\n"
"// Pass 4 (output size): one sample from each frame; a side whose surface is nearer\n"
"// than the middle frame's surface is hidden there and left out. With fx, an 8x8\n"
"// block where the frames agree better without motion (effects the motion vectors\n"
"// don't describe) takes the plain blend instead. Threadgroups must be 8x8.\n"
"kernel void wresolve(texture2d<float> P [[texture(0)]], texture2d<float> C [[texture(1)]],\n"
"                     DTEX dP [[texture(2)]],\n"
"                     DTEX dC [[texture(3)]],\n"
"                     texture2d<float, access::write> o [[texture(4)]],\n"
"                     texture2d<float, access::write> fm [[texture(5)]],\n"
"                     device const float2 *ip [[buffer(0)]], constant WP &p [[buffer(1)]],\n"
"                     uint2 id [[thread_position_in_grid]],\n"
"                     uint2 tg [[threadgroup_position_in_grid]],\n"
"                     uint li [[thread_index_in_threadgroup]]) {\n"
"  threadgroup float sw[64], sz[64];\n"
"  threadgroup float flat;\n"
"  constexpr sampler s(filter::linear, address::clamp_to_edge, coord::pixel);\n"
"  const bool live = id.x < p.W && id.y < p.H;\n"
"  float2 r = float2(p.w, p.h) / float2(p.W, p.H);\n"
"  float2 lo = float2(p.w - 1, p.h - 1);\n"
"  float2 yo = float2(min(id, uint2(p.W - 1, p.H - 1))) + 0.5f;\n"
"  uint2 ir = uint2(min(floor(yo * r), lo));\n"
"  float2 iq = ip[ir.y * p.w + ir.x];\n"
"  float3 iv = float3(mov(iq), iq.y);\n"
"  float2 mo = iv.xy / r;\n"
"  float2 pc = yo - mo * 0.5f, pp = yo + mo * 0.5f;\n"
"  float2 sz2 = float2(p.W, p.H);\n"
"  bool inC = all(pc >= 0.0f) && all(pc < sz2), inP = all(pp >= 0.0f) && all(pp < sz2);\n"
"  float nC = near_of(DREAD(dC, uint2(clamp(floor(pc * r), 0.0f, lo))), p.rev);\n"
"  float nP = near_of(DREAD(dP, uint2(clamp(floor(pp * r), 0.0f, lo))), p.rev);\n"
"  float lim = iv.z * (1.0f + p.tol);\n"
"  bool vC = inC && nC <= lim, vP = inP && nP <= lim;\n"
"  float wc = vC == vP ? 0.5f : (vC ? 1.0f : 0.0f);\n"
"  if (p.st > 0.0f && live) {\n"
"    // A sample from a still pixel at a pixel that moves is likely the HUD\n"
"    // dragged along: take the other side if it is seen and moves.\n"
"    uint2 mx = uint2(p.W - 1, p.H - 1);\n"
"    bool sC = still(P, C, min(uint2(max(pc, 0.0f)), mx), p.st);\n"
"    bool sP = still(P, C, min(uint2(max(pp, 0.0f)), mx), p.st);\n"
"    if (sC && !sP && vP) wc = 0.0f;\n"
"    else if (sP && !sC && vC) wc = 1.0f;\n"
"  }\n"
"  float4 cP = P.sample(s, pp), cC = C.sample(s, pc);\n"
"  float4 out = mix(cP, cC, wc);\n"
"  if (p.fx) {\n"
"    bool both = live && vC && vP;\n"
"    float4 zP = P.sample(s, yo), zC = C.sample(s, yo);\n"
"    sw[li] = both ? dot(abs(cP - cC).rgb, float3(1)) : 0.0f;\n"
"    sz[li] = both ? dot(abs(zP - zC).rgb, float3(1)) : 0.0f;\n"
"    threadgroup_barrier(mem_flags::mem_threadgroup);\n"
"    if (li == 0) {\n"
"      float a = 0, b = 0;\n"
"      for (int i = 0; i < 64; i++) { a += sw[i]; b += sz[i]; }\n"
"      float qq = a > 0.0f ? b / (a * p.fxk) : 2.0f;\n"
"      flat = p.fx == 3 ? 1.0f - smoothstep(0.7f, 1.3f, qq) : (b < a * p.fxk ? 1.0f : 0.0f);\n"
"      if (p.fx >= 2) fm.write(float4(flat), tg);\n"
"    }\n"
"    threadgroup_barrier(mem_flags::mem_threadgroup);\n"
"    if (p.fx >= 2) out.a = both ? 1.0f : 0.0f;\n"
"    else if (flat > 0.5f && both) out = (zP + zC) * 0.5f;\n"
"  }\n"
"  if (p.fx < 2 && p.st > 0.0f && live && still(P, C, id, p.st)) out = C.read(id);\n"
"  if (live) o.write(out, id);\n"
"}\n"
"// Pass 5 (fx 2/3): the per-block blend weight is interpolated between block\n"
"// centres, so neighbouring blocks that decide differently fade over 8 pixels\n"
"// instead of meeting at a seam. Alpha of the warp output marks where both\n"
"// frames saw the surface (the only pixels the blend may replace).\n"
"kernel void wfxmix(texture2d<float> P [[texture(0)]], texture2d<float> C [[texture(1)]],\n"
"                   texture2d<float> F [[texture(2)]],\n"
"                   texture2d<float, access::read> wi [[texture(3)]],\n"
"                   texture2d<float, access::write> o [[texture(4)]],\n"
"                   constant WP &p [[buffer(1)]], uint2 id [[thread_position_in_grid]]) {\n"
"  if (id.x >= p.W || id.y >= p.H) return;\n"
"  constexpr sampler s(filter::linear, address::clamp_to_edge, coord::pixel);\n"
"  float2 yo = float2(id) + 0.5f;\n"
"  float4 w = wi.read(id);\n"
"  float f = F.sample(s, yo * 0.125f).x * w.a;\n"
"  float4 bl = (P.sample(s, yo) + C.sample(s, yo)) * 0.5f;\n"
"  float3 out = mix(w.rgb, bl.rgb, f);\n"
"  if (p.st > 0.0f && still(P, C, id, p.st)) out = C.read(id).rgb;\n"
"  o.write(float4(out, 1.0f), id);\n"
"}\n";

#endif /* MTL_FGWARP_MSL_H */
