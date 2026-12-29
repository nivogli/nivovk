// Copyright 2026 Sercan Firat, Nivogli
// SPDX-License-Identifier: Apache-2.0
// mfx_hook_test <libnivovk_d3dm_mako.dylib>: encodes with a real MetalFX scaler while the hook swaps in FSR 4.
// Fails if a MetalFX class lacks a method the hook calls, or if the GPU work doesn't finish.
#import <Metal/Metal.h>
#import <MetalFX/MetalFX.h>
#import <objc/runtime.h>
#include <dlfcn.h>
#include <stdio.h>

int main(int argc, char **argv) {
  @autoreleasepool {
    if (argc < 2 || !dlopen(argv[1], RTLD_NOW)) { printf("FAIL: hook not loaded: %s\n", dlerror()); return 1; }
    id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
    NSError *e = nil;
    id<MTL4Compiler> comp = [dev newCompilerWithDescriptor:[MTL4CompilerDescriptor new] error:&e];
    MTLFXTemporalScalerDescriptor *d = [MTLFXTemporalScalerDescriptor new];
    d.inputWidth = 877; d.inputHeight = 570; d.outputWidth = 1512; d.outputHeight = 982;
    d.colorTextureFormat = d.outputTextureFormat = MTLPixelFormatRGBA16Float;
    d.depthTextureFormat = MTLPixelFormatDepth32Float; d.motionTextureFormat = MTLPixelFormatRG16Float;
    id<MTL4FXTemporalScaler> s = [d newTemporalScalerWithDevice:dev compiler:comp];
    if (!s) { printf("FAIL: no scaler\n"); return 1; }
    printf("class %s\n", class_getName(object_getClass(s)));
    id<MTLResidencySet> rs = [dev newResidencySetWithDescriptor:[MTLResidencySetDescriptor new] error:&e];
    id<MTLTexture> (^tex)(MTLPixelFormat, NSUInteger, NSUInteger) = ^(MTLPixelFormat f, NSUInteger w, NSUInteger h) {
      MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:f width:w height:h mipmapped:NO];
      t.storageMode = MTLStorageModePrivate;
      t.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget | (f == MTLPixelFormatDepth32Float ? 0 : MTLTextureUsageShaderWrite);
      id<MTLTexture> r = [dev newTextureWithDescriptor:t];
      [rs addAllocation:r];
      return r;
    };
    s.colorTexture = tex(d.colorTextureFormat, 877, 570); s.depthTexture = tex(d.depthTextureFormat, 877, 570);
    s.motionTexture = tex(d.motionTextureFormat, 877, 570); s.outputTexture = tex(d.outputTextureFormat, 1512, 982);
    s.inputContentWidth = 877; s.inputContentHeight = 570; s.motionVectorScaleX = s.motionVectorScaleY = 1; s.preExposure = 1;
    s.depthReversed = YES;
    s.fence = [dev newFence];
    [rs commit];
    id<MTL4CommandQueue> q = [dev newMTL4CommandQueue];
    [q addResidencySet:rs];
    id<MTL4CommandAllocator> al = [dev newCommandAllocator];
    id<MTL4CommandBuffer> cb = [dev newCommandBuffer];
    id<MTLSharedEvent> ev = [dev newSharedEvent];
    for (int n = 1; n <= 3; n++) {
      [al reset];
      [cb beginCommandBufferWithAllocator:al];
      [s encodeToCommandBuffer:cb];
      [cb endCommandBuffer];
      [q commit:&cb count:1];
      [q signalEvent:ev value:n];
      if (![ev waitUntilSignaledValue:n timeoutMS:5000]) { printf("FAIL: frame %d not finished\n", n); return 1; }
    }
    printf("PASS: 3 frames\n");
  }
  return 0;
}
