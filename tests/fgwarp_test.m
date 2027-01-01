// NivoFG for D3DMetal games (src/mako/d3dm_fgwarp.m) without a game: a square moves 16 pixels a frame over a still background, a
// stand-in gives the upscale's depth and motion, and every generated frame must have the square where it belongs at its moment.
// Copyright 2026 Sercan Firat, Nivogli · SPDX-License-Identifier: Apache-2.0
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include "../src/mako/d3dm_fgwarp.h"
enum { N = 512, SQ = 64, STEP = 16 };
@interface Scaler : NSObject
@property (retain) id<MTLTexture> depthTexture, motionTexture, colorTexture, outputTexture;
@property NSUInteger inputContentWidth, inputContentHeight, outputWidth, outputHeight;
@property float motionVectorScaleX, motionVectorScaleY;
@property BOOL isDepthReversed, reset;
@end
@implementation Scaler
@end
static int fails;
#define OK(c, ...) do { if (!(c)) { fails++; fprintf(stderr, "FAIL %d: %s ", __LINE__, #c); fprintf(stderr, __VA_ARGS__); fputc('\n', stderr); } } while (0)
static id<MTLDevice> dev;
static id<MTLCommandQueue> q3;
static id<MTLTexture> tex(MTLPixelFormat f) {
  MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:f width:N height:N mipmapped:NO];
  d.storageMode = MTLStorageModePrivate; d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
  if (f == MTLPixelFormatDepth32Float) d.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
  return [dev newTextureWithDescriptor:d];
}
static void fill(id<MTLTexture> t, id<MTLBuffer> b) {
  id<MTLCommandBuffer> c = [q3 commandBuffer]; id<MTLBlitCommandEncoder> e = [c blitCommandEncoder];
  [e copyFromBuffer:b sourceOffset:0 sourceBytesPerRow:N * 4 sourceBytesPerImage:N * N * 4 sourceSize:MTLSizeMake(N, N, 1) toTexture:t destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)];
  [e endEncoding]; [c commit]; [c waitUntilCompleted];
}
// Left edge and width of the bright square in its middle row
static void find(id<MTLTexture> t, double *x, double *w) {
  id<MTLBuffer> b = [dev newBufferWithLength:N * N * 4 options:0];
  id<MTLCommandBuffer> c = [q3 commandBuffer]; id<MTLBlitCommandEncoder> e = [c blitCommandEncoder];
  [e copyFromTexture:t sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(N, N, 1) toBuffer:b destinationOffset:0 destinationBytesPerRow:N * 4 destinationBytesPerImage:N * N * 4];
  [e endEncoding]; [c commit]; [c waitUntilCompleted];
  const uint8_t *p = (const uint8_t *)b.contents + (N / 2) * N * 4;
  int first = -1, n = 0;
  for (int i = 0; i < N; i++) if (p[i * 4 + 1] > 140) { if (first < 0) first = i; n++; }
  *x = first; *w = n; [b release];
}
int main(void) {
  @autoreleasepool {
    dev = MTLCreateSystemDefaultDevice(); q3 = [dev newCommandQueue];
    id<MTL4CommandQueue> q4 = [dev newMTL4CommandQueue];
    id<MTLSharedEvent> ready = [dev newSharedEvent], img = [dev newSharedEvent], gone = [dev newSharedEvent];
    id<MTLResidencySet> rs = [dev newResidencySetWithDescriptor:[[MTLResidencySetDescriptor new] autorelease] error:nil];
    id<MTLBuffer> bc = [dev newBufferWithLength:N * N * 4 options:0], bd = [dev newBufferWithLength:N * N * 4 options:0], bm = [dev newBufferWithLength:N * N * 4 options:0];
    Scaler *s = [Scaler new];
    s.depthTexture = tex(MTLPixelFormatDepth32Float); s.motionTexture = tex(MTLPixelFormatRG16Float);
    s.colorTexture = tex(MTLPixelFormatBGRA8Unorm); s.outputTexture = s.colorTexture;
    for (id a in @[s.depthTexture, s.motionTexture]) [rs addAllocation:a];
    [rs commit]; [q4 addResidencySet:rs];
    s.inputContentWidth = s.inputContentHeight = s.outputWidth = s.outputHeight = N;
    s.motionVectorScaleX = s.motionVectorScaleY = 1.0f;
    d3dm_fgw_set_active(true);
    uint64_t f = 0;
    int x = 40;
    // 2x, 4x, back to 2x, 3x: a change of the number must not disturb the pair it happens in
    // The square has a texture: one flat colour looks like a still HUD to the warp where it overlaps itself.
    unsigned plan[] = {1, 3, 1, 2};
    if (getenv("ONLY_2X")) plan[1] = plan[3] = 1;
    for (int k = 0; k < 4; k++) for (int i = 0; i < 6; i++) {
      @autoreleasepool {
        x = x + STEP + SQ + 24 > N ? 40 : x + STEP; f++;
        s.reset = x == 40;
        for (int r = 0; r < N; r++) for (int c = 0; c < N; c++) {
          bool in = c >= x && c < x + SQ && r >= (N - SQ) / 2 && r < (N + SQ) / 2;
          ((uint32_t *)bc.contents)[r * N + c] = in ? 0xff000000 | (170 + ((c - x) * 37 + r * 53) % 80) * 0x010101 : 0xff000000 | (40 + ((r / 8 + c / 8) & 1) * 30) * 0x010101;
          ((float *)bd.contents)[r * N + c] = in ? 0.2f : 0.9f;
          __fp16 *m = (__fp16 *)bm.contents + 2 * (r * N + c); m[0] = in ? -STEP : 0; m[1] = 0;
        }
        fill(s.colorTexture, bc); fill(s.depthTexture, bd); fill(s.motionTexture, bm);
        id<MTL4CommandAllocator> al = [[dev newCommandAllocator] autorelease]; id<MTL4CommandBuffer> cb = [[dev newCommandBuffer] autorelease];
        [cb beginCommandBufferWithAllocator:al]; d3dm_fgw_upscale(s, cb, false); [cb endCommandBuffer];
        [q4 commit:&cb count:1]; d3dm_fgw_commit(q4, &cb, 1); [q4 signalEvent:gone value:f];
        ready.signaledValue = f;
        struct d3dm_fgw_out o;
        // The third frame of each round is a stutter: only the real frame, and the next pair must start from it.
        const unsigned want = i == 2 ? 0 : plan[k];
        OK(d3dm_fgw_frame(d3dm_fgw_take(), s.colorTexture, ready, f, img, f, want, &o), "frame %llu", f);
        OK(o.gens == (s.reset || f == 1 ? 0 : want), "frame %llu: %u of %u", f, o.gens, want);
        double px, pw;
        for (unsigned g = 0; g < o.gens; g++) {
          OK([o.gen_ev waitUntilSignaledValue:o.gen_val[g] timeoutMS:3000], "run");
          find(o.gen[g], &px, &pw);
          double at = x - STEP + (double)STEP * (g + 1) / (o.gens + 1);
          if (i == 5) fprintf(stderr, "%ux frame %u: square at %.0f, belongs at %.1f, %.0f wide\n", want + 1, g + 1, px, at, pw);
          // The place is what counts here. The edges are filled from both frames: 2x is 3 pixels off there, 3x and 4x up to 5.
          OK(fabs(px - at) <= 1.5 && fabs(pw - SQ) <= 5, "%ux frame %u of %llu: at %.0f not %.1f, %.0f wide", want + 1, g + 1, f, px, at, pw);
          o.gen_free.signaledValue = o.gen_free_val[g];
        }
        OK([o.real_ev waitUntilSignaledValue:o.real_val timeoutMS:3000], "copy");
        find(o.real, &px, &pw); OK(px == x && pw == SQ, "real at %.0f not %d", px, x);
        o.real_free.signaledValue = o.real_free_val;
        OK([img waitUntilSignaledValue:f timeoutMS:3000] && [gone waitUntilSignaledValue:f timeoutMS:3000], "image given back");
      }
    }
    // An FPS cap or 4x: the next one or two frames' upscales are recorded, but not committed, when this frame is presented. After
    // frame 100 one present has no upscale at all, and the pairs must find each other again.
    s.reset = NO; memset(bm.contents, 0, N * N * 4); fill(s.motionTexture, bm);
    for (unsigned ahead = 0; ahead <= 2; ahead++) {
      id<MTL4CommandBuffer> cbs[4] = {nil}; unsigned n = 0, made = 0, late = 0;
      for (int i = 0; i < 160; i++) {
        @autoreleasepool {
          for (; n <= ahead; n++) {
            cbs[n] = [dev newCommandBuffer]; [cbs[n] beginCommandBufferWithAllocator:[dev newCommandAllocator]];
            d3dm_fgw_upscale(s, cbs[n], false); [cbs[n] endCommandBuffer];
          }
          [q4 commit:&cbs[0] count:1]; d3dm_fgw_commit(q4, &cbs[0], 1);
          for (int p = 0; p < (i == 100 ? 2 : 1); p++) {
            f++; ready.signaledValue = f;
            struct d3dm_fgw_out o;
            if (d3dm_fgw_frame(d3dm_fgw_take(), s.colorTexture, ready, f, img, f, 2, &o)) {
              if (o.gens) { [o.gen_ev waitUntilSignaledValue:o.gen_val[o.gens - 1] timeoutMS:3000]; o.gen_free.signaledValue = o.gen_free_val[o.gens - 1]; }
              [o.real_ev waitUntilSignaledValue:o.real_val timeoutMS:3000]; o.real_free.signaledValue = o.real_free_val;
            } else img.signaledValue = f;
            if (i > 5 && i < 100) made += o.gens == 2;
            if (i >= 120) late += o.gens == 2;
          }
          [q4 signalEvent:gone value:f]; [gone waitUntilSignaledValue:f timeoutMS:3000];
          [cbs[0] release]; for (unsigned k = 1; k < n; k++) cbs[k - 1] = cbs[k]; n--;
        }
      }
      for (unsigned k = 0; k < n; k++) { [q4 commit:&cbs[k] count:1]; d3dm_fgw_commit(q4, &cbs[k], 1); }
      fprintf(stderr, "game %u ahead: %u of 94 frames, after a present without an upscale %u of 40\n", ahead, made, late);
      OK(made == 94 && late == 40, "pairs lost");
      d3dm_fgw_set_active(false); d3dm_fgw_set_active(true);
    }
    fprintf(stderr, "fgwarp_test: %d failed\n", fails);
    return fails != 0;
  }
}
