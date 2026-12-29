/* Copyright 2026 Sercan Firat, Nivogli
 * SPDX-License-Identifier: Apache-2.0 */
#pragma once
#import <Foundation/Foundation.h>
#import <objc/message.h>

/* MetalFX declares depthReversed with the getter isDepthReversed, but some of its classes, like
 * _M4FXTemporalScalingEffectBBR on M5, only have a method named depthReversed. */
static inline bool mfx_depth_reversed(id effect)
{
   SEL get = @selector(isDepthReversed);
   if (![effect respondsToSelector:get])
      get = sel_registerName("depthReversed");
   return [effect respondsToSelector:get] && ((BOOL (*)(id, SEL))objc_msgSend)(effect, get);
}
