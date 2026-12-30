/*
 * NivoVK Clean-Room Intel XeSS 1.3/2.0 Stand-In (libxess.dll)
 * Copyright 2026 Sercan Firat, Nivogli · SPDX-License-Identifier: Apache-2.0
 *
 * Clean-room implementation of the public Intel XeSS C API (Vulkan + D3D12)
 * routing XeSS upscaling calls to MetalFX Temporal, FSR 4, and NivoFG:
 * - Vulkan (xessVK*): emits NivoVK's existing 88-byte KK_MFX_MAGIC struct via
 *   vkCmdPushConstants (resolved from vulkan-1.dll so winevulkan unwraps handles),
 *   handled identically to DLSS in KosmicKrisp's kk_cmd_metalfx.c.
 * - D3D12 (xessD3D12*): forwards to Apple's nvngx.dll (nvngx-on-metalfx.dll) on
 *   D3DMetal 4, which NivoVK's d3dm_mako_hook.m already intercepts for FSR 4 & NivoFG.
 *
 * Zero Intel or NVIDIA SDK files or proprietary binaries are included or shipped.
 *
 * Build (x86_64 Windows PE builtin for Mach9 Wine):
 *   x86_64-w64-mingw32-clang -O2 -Wall -Werror -shared -o dlss/xess/libxess.dll dlss/xess/libxess.c
 *   python3 dlss/xess/mark_wine_builtin.py dlss/xess/libxess.dll
 */

#include <windows.h>
#include <math.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define XESS_API __declspec(dllexport)

/* ---- Public XeSS 1.3 / 2.0 ABI enums & structs ---- */

typedef int32_t xess_result_t;
enum {
  XESS_RESULT_SUCCESS = 0,
  XESS_RESULT_WARNING_NONEXISTING_FOLDER = 1,
  XESS_RESULT_WARNING_OLD_DRIVER = 2,
  XESS_RESULT_ERROR_UNSUPPORTED_DEVICE = -1,
  XESS_RESULT_ERROR_UNSUPPORTED_DRIVER = -2,
  XESS_RESULT_ERROR_UNINITIALIZED = -3,
  XESS_RESULT_ERROR_INVALID_ARGUMENT = -4,
  XESS_RESULT_ERROR_DEVICE_OUT_OF_MEMORY = -5,
  XESS_RESULT_ERROR_DEVICE = -6,
  XESS_RESULT_ERROR_NOT_IMPLEMENTED = -7,
  XESS_RESULT_ERROR_INVALID_CONTEXT = -8,
  XESS_RESULT_ERROR_OPERATION_IN_PROGRESS = -9,
  XESS_RESULT_ERROR_UNSUPPORTED = -10,
  XESS_RESULT_ERROR_CANT_LOAD_LIBRARY = -11,
  XESS_RESULT_ERROR_UNKNOWN = -1000,
};

enum {
  XESS_QUALITY_SETTING_ULTRA_PERFORMANCE = 100,
  XESS_QUALITY_SETTING_PERFORMANCE = 101,
  XESS_QUALITY_SETTING_BALANCED = 102,
  XESS_QUALITY_SETTING_QUALITY = 103,
  XESS_QUALITY_SETTING_ULTRA_QUALITY = 104,
  XESS_QUALITY_SETTING_ULTRA_QUALITY_PLUS = 105,
  XESS_QUALITY_SETTING_AA = 106,
};

enum {
  XESS_INIT_FLAG_NONE = 0,
  XESS_INIT_FLAG_INVERTED_DEPTH = 1 << 0,
  XESS_INIT_FLAG_HIGH_RES_MV = 1 << 1,
  XESS_INIT_FLAG_JITTERED_MV = 1 << 2,
  XESS_INIT_FLAG_EXPOSURE_SCALE_TEXTURE = 1 << 3,
  XESS_INIT_FLAG_RESPONSIVE_PIXEL_MASK = 1 << 4,
  XESS_INIT_FLAG_USE_NDC_VELOCITY = 1 << 5,
  XESS_INIT_FLAG_EXTERNAL_DESCRIPTOR_HEAP = 1 << 6,
  XESS_INIT_FLAG_LDR_INPUT_COLOR = 1 << 7,
  XESS_INIT_FLAG_ENABLE_AUTOEXPOSURE = 1 << 8,
};

typedef struct {
  uint16_t major;
  uint16_t minor;
  uint16_t patch;
  uint16_t reserved;
} xess_version_t;

typedef struct {
  uint32_t x;
  uint32_t y;
} xess_2d_t;

typedef struct {
  uint32_t requiredDescriptorCount;
  uint64_t tempBufferHeapSize;
  uint64_t tempTextureHeapSize;
} xess_properties_t;
_Static_assert(sizeof(xess_properties_t) == 24, "xess_properties_t ABI size");
_Static_assert(offsetof(xess_properties_t, tempBufferHeapSize) == 8, "tempBufferHeapSize offset");
_Static_assert(offsetof(xess_properties_t, tempTextureHeapSize) == 16, "tempTextureHeapSize offset");

typedef void (*xess_app_log_callback_t)(const char *message, int32_t level);

/* Vulkan structs (public XeSS 1.3 ABI) */
typedef struct {
  uint64_t imageView;
  uint64_t image;
  struct {
    uint32_t aspectMask;
    uint32_t baseMipLevel;
    uint32_t levelCount;
    uint32_t baseArrayLayer;
    uint32_t layerCount;
  } subresourceRange;
  int32_t format;
  uint32_t width;
  uint32_t height;
} xess_vk_image_view_info;

typedef struct {
  xess_2d_t outputResolution;
  int32_t qualitySetting;
  uint32_t initFlags;
  uint32_t creationNodeMask;
  uint32_t visibleNodeMask;
  uint64_t tempBufferHeap;
  uint64_t bufferHeapOffset;
  uint64_t tempTextureHeap;
  uint64_t textureHeapOffset;
  uint64_t pipelineCache;
} xess_vk_init_params_t;

typedef struct {
  xess_vk_image_view_info colorTexture;
  xess_vk_image_view_info velocityTexture;
  xess_vk_image_view_info depthTexture;
  xess_vk_image_view_info exposureScaleTexture;
  xess_vk_image_view_info responsivePixelMaskTexture;
  xess_vk_image_view_info outputTexture;
  float jitterOffsetX;
  float jitterOffsetY;
  float exposureScale;
  uint32_t resetHistory;
  uint32_t inputWidth;
  uint32_t inputHeight;
  xess_2d_t inputColorBase;
  xess_2d_t inputMotionVectorBase;
  xess_2d_t inputDepthBase;
  xess_2d_t inputResponsiveMaskBase;
  xess_2d_t reservedMask;
  xess_2d_t outputColorBase;
} xess_vk_execute_params_t;

/* D3D12 structs (public XeSS 1.3 ABI) */
typedef struct {
  xess_2d_t outputResolution;
  int32_t qualitySetting;
  uint32_t initFlags;
  uint32_t creationNodeMask;
  uint32_t visibleNodeMask;
  void *pTempBufferHeap;
  uint64_t bufferHeapOffset;
  void *pTempTextureHeap;
  uint64_t textureHeapOffset;
  void *pPipelineLibrary;
} xess_d3d12_init_params_t;

typedef struct {
  void *pColorTexture;
  void *pVelocityTexture;
  void *pDepthTexture;
  void *pExposureScaleTexture;
  void *pResponsivePixelMaskTexture;
  void *pOutputTexture;
  float jitterOffsetX;
  float jitterOffsetY;
  float exposureScale;
  uint32_t resetHistory;
  uint32_t inputWidth;
  uint32_t inputHeight;
  xess_2d_t inputColorBase;
  xess_2d_t inputMotionVectorBase;
  xess_2d_t inputDepthBase;
  xess_2d_t inputResponsiveMaskBase;
  xess_2d_t reservedMask;
  xess_2d_t outputColorBase;
  void *pDescriptorHeap;
  uint32_t descriptorHeapOffset;
} xess_d3d12_execute_params_t;
_Static_assert(offsetof(xess_d3d12_execute_params_t, jitterOffsetX) == 48, "d3d12 jitterOffsetX offset");
_Static_assert(offsetof(xess_d3d12_execute_params_t, inputWidth) == 64, "d3d12 inputWidth offset");
_Static_assert(offsetof(xess_d3d12_execute_params_t, outputColorBase) == 112, "d3d12 outputColorBase offset");
_Static_assert(offsetof(xess_vk_execute_params_t, jitterOffsetX) == 288, "vk jitterOffsetX offset");
_Static_assert(offsetof(xess_vk_execute_params_t, inputWidth) == 304, "vk inputWidth offset");
_Static_assert(offsetof(xess_vk_execute_params_t, outputColorBase) == 352, "vk outputColorBase offset");

/* ---- KosmicKrisp MetalFX private push-constants ABI (matches kk_cmd_metalfx.c) ---- */
#define KK_MFX_LAYOUT             0x4D564B4D46583100ull /* "MVKMFX1" */
#define KK_MFX_MAGIC              0x3158464Du           /* "MFX1" */
#define KK_MFX_FLAG_DEPTH_INV     8u
#define KK_MFX_FLAG_OUTPUT_RES_MV (1u << 16)
#define KK_MFX_FLAG_JITTERED_MV   (1u << 17)
#define KK_MFX_FLAG_AUTO_EXPOSURE (1u << 18)

struct kk_mfx_info {
  uint32_t magic;
  uint32_t size;
  uint64_t color;
  uint64_t output;
  uint64_t depth;
  uint64_t motion;
  uint32_t in_width, in_height, out_width, out_height;
  float jitter_x, jitter_y, mv_scale_x, mv_scale_y;
  uint32_t reset, flags;
  float sharpness, pre_exposure;
};
_Static_assert(sizeof(struct kk_mfx_info) == 88, "kk_mfx_info must be 88 bytes");

typedef void (WINAPI *pfn_vkCmdPushConstants)(void *cmdBuf, uint64_t layout,
                                              uint32_t stageFlags, uint32_t offset,
                                              uint32_t size, const void *pValues);

/* ---- Minimal D3D12 NGX bridge declarations (for Apple's nvngx-on-metalfx.dll) ---- */
typedef uint32_t ngx_res_t;
#define NGX_OK 1u
#define NGX_FEATURE_SUPER_SAMPLING 1

typedef struct ngx_param_vtbl {
  void (__cdecl *SetVoidPtr)(void *thisp, const char *name, void *v);
  void (__cdecl *SetD3D12Res)(void *thisp, const char *name, void *v);
  void (__cdecl *SetD3D11Res)(void *thisp, const char *name, void *v);
  void (__cdecl *SetI)(void *thisp, const char *name, int32_t v);
  void (__cdecl *SetUI)(void *thisp, const char *name, uint32_t v);
  void (__cdecl *SetD)(void *thisp, const char *name, double v);
  void (__cdecl *SetF)(void *thisp, const char *name, float v);
  void (__cdecl *SetULL)(void *thisp, const char *name, uint64_t v);
} ngx_param_vtbl;

typedef struct ngx_param {
  const ngx_param_vtbl *vtbl;
} ngx_param;

typedef ngx_res_t (__cdecl *pfn_ngx_d3d12_init_ext)(uint64_t app_id, const wchar_t *data_path,
                                                    void *d3d12_dev, uint32_t sdk_ver,
                                                    const void *feat_info);
typedef ngx_res_t (__cdecl *pfn_ngx_d3d12_init_basic)(uint64_t app_id, const wchar_t *data_path,
                                                      void *d3d12_dev, uint32_t sdk_ver);
typedef ngx_res_t (__cdecl *pfn_ngx_d3d12_alloc_params)(ngx_param **out);
typedef ngx_res_t (__cdecl *pfn_ngx_d3d12_destroy_params)(ngx_param *p);
typedef ngx_res_t (__cdecl *pfn_ngx_d3d12_create_feat)(void *cmd_list, int feat,
                                                       ngx_param *params, void **out_handle);
typedef ngx_res_t (__cdecl *pfn_ngx_d3d12_eval_feat)(void *cmd_list, void *handle,
                                                     ngx_param *params, void *cb);
typedef ngx_res_t (__cdecl *pfn_ngx_d3d12_release_feat)(void *handle);
typedef ngx_res_t (__cdecl *pfn_ngx_d3d12_shutdown1)(void *d3d12_dev);

/* ---- Context ---- */
typedef struct xess_context_t {
  bool is_d3d12;
  bool initialized;
  bool legacy_scales;
  bool logged_subrect;
  xess_2d_t out_res;
  int32_t quality;
  uint32_t init_flags;
  float vel_scale_x, vel_scale_y;
  float jit_scale_x, jit_scale_y;
  float exposure_mul;
  float max_resp_mask;
  xess_app_log_callback_t log_cb;
  uint32_t eval_count;

  /* Vulkan */
  void *vk_device;
  pfn_vkCmdPushConstants vk_push_constants;
  xess_vk_init_params_t vk_init_params;

  /* D3D12 (D3DMetal 4 nvngx-on-metalfx bridge) */
  void *d3d12_device;
  xess_d3d12_init_params_t d3d12_init_params;
  HMODULE ngx_mod;
  pfn_ngx_d3d12_alloc_params ngx_alloc_params;
  pfn_ngx_d3d12_destroy_params ngx_destroy_params;
  pfn_ngx_d3d12_create_feat ngx_create_feat;
  pfn_ngx_d3d12_eval_feat ngx_eval_feat;
  pfn_ngx_d3d12_release_feat ngx_release_feat;
  pfn_ngx_d3d12_shutdown1 ngx_shutdown1;
  ngx_param *ngx_params;
  void *ngx_handle;
  bool ngx_ready;
  bool ngx_tried;
} xess_context_t;

static void xess_log(const xess_context_t *ctx, const char *fmt, ...) {
  static int enabled = -1;
  if (enabled < 0) {
    char v[16];
    DWORD n = GetEnvironmentVariableA("NIVOVK_XESS_LOG", v, sizeof(v));
    enabled = (n > 0 && v[0] != '0') ? 1 : 0;
  }
  if (!enabled && !(ctx && ctx->log_cb)) return;
  char buf[512];
  va_list ap;
  va_start(ap, fmt);
  vsnprintf(buf, sizeof(buf), fmt, ap);
  va_end(ap);
  if (enabled) fprintf(stderr, "[nivovk-xess] %s\n", buf);
  if (ctx && ctx->log_cb) ctx->log_cb(buf, 1);
}

static double scale_factor_for(int32_t quality, bool legacy) {
  if (legacy) {
    switch (quality) {
    case XESS_QUALITY_SETTING_ULTRA_PERFORMANCE: return 3.0;
    case XESS_QUALITY_SETTING_PERFORMANCE:       return 2.0;
    case XESS_QUALITY_SETTING_BALANCED:          return 1.7;
    case XESS_QUALITY_SETTING_QUALITY:           return 1.5;
    case XESS_QUALITY_SETTING_ULTRA_QUALITY:     return 1.3;
    case XESS_QUALITY_SETTING_ULTRA_QUALITY_PLUS:return 1.3;
    case XESS_QUALITY_SETTING_AA:                return 1.0;
    default:                                     return 1.5;
    }
  }
  /* XeSS 1.3+ default scale factors */
  switch (quality) {
  case XESS_QUALITY_SETTING_ULTRA_PERFORMANCE: return 3.0;
  case XESS_QUALITY_SETTING_PERFORMANCE:       return 2.3;
  case XESS_QUALITY_SETTING_BALANCED:          return 2.0;
  case XESS_QUALITY_SETTING_QUALITY:           return 1.7;
  case XESS_QUALITY_SETTING_ULTRA_QUALITY:     return 1.5;
  case XESS_QUALITY_SETTING_ULTRA_QUALITY_PLUS:return 1.3;
  case XESS_QUALITY_SETTING_AA:                return 1.0;
  default:                                     return 1.7;
  }
}

static xess_context_t *alloc_ctx(bool is_d3d12) {
  xess_context_t *ctx = (xess_context_t *)calloc(1, sizeof(*ctx));
  if (!ctx) return NULL;
  ctx->is_d3d12 = is_d3d12;
  ctx->vel_scale_x = 1.0f;
  ctx->vel_scale_y = 1.0f;
  ctx->jit_scale_x = 1.0f;
  ctx->jit_scale_y = 1.0f;
  ctx->exposure_mul = 1.0f;
  ctx->max_resp_mask = 0.8f;
  return ctx;
}

/* ---- Core XeSS C API ---- */

XESS_API xess_result_t xessGetVersion(xess_version_t *pVersion) {
  if (!pVersion) return XESS_RESULT_ERROR_INVALID_ARGUMENT;
  pVersion->major = 1;
  pVersion->minor = 3;
  pVersion->patch = 1;
  pVersion->reserved = 0;
  return XESS_RESULT_SUCCESS;
}

XESS_API xess_result_t xessGetIntelXeFXVersion(xess_context_t *hContext, xess_version_t *pVersion) {
  (void)hContext;
  return xessGetVersion(pVersion);
}

XESS_API xess_result_t xessIsOptimalDriver(xess_context_t *hContext) {
  if (!hContext) return XESS_RESULT_ERROR_INVALID_CONTEXT;
  return XESS_RESULT_SUCCESS;
}

XESS_API xess_result_t xessGetProperties(xess_context_t *hContext, const xess_2d_t *pOutputResolution,
                                         xess_properties_t *pBindingProperties) {
  if (!hContext) return XESS_RESULT_ERROR_INVALID_CONTEXT;
  if (!pOutputResolution || !pBindingProperties) return XESS_RESULT_ERROR_INVALID_ARGUMENT;
  memset(pBindingProperties, 0, sizeof(*pBindingProperties));
  pBindingProperties->requiredDescriptorCount = 1;
  pBindingProperties->tempBufferHeapSize = 65536;
  pBindingProperties->tempTextureHeapSize = 65536;
  return XESS_RESULT_SUCCESS;
}

XESS_API xess_result_t xessGetOptimalInputResolution(xess_context_t *hContext,
                                                     const xess_2d_t *pOutputResolution,
                                                     int32_t qualitySettings,
                                                     xess_2d_t *pInputResolutionOptimal,
                                                     xess_2d_t *pInputResolutionMin,
                                                     xess_2d_t *pInputResolutionMax) {
  if (!hContext) return XESS_RESULT_ERROR_INVALID_CONTEXT;
  if (!pOutputResolution || !pInputResolutionOptimal) return XESS_RESULT_ERROR_INVALID_ARGUMENT;
  double r = scale_factor_for(qualitySettings, hContext->legacy_scales);
  uint32_t ow = (uint32_t)((double)pOutputResolution->x / r + 0.5);
  uint32_t oh = (uint32_t)((double)pOutputResolution->y / r + 0.5);
  if (ow < 64) ow = 64;
  if (oh < 64) oh = 64;
  ow &= ~1u;
  oh &= ~1u;
  pInputResolutionOptimal->x = ow;
  pInputResolutionOptimal->y = oh;
  if (pInputResolutionMin) {
    pInputResolutionMin->x = (pOutputResolution->x / 3) & ~1u;
    pInputResolutionMin->y = (pOutputResolution->y / 3) & ~1u;
    if (pInputResolutionMin->x < 64) pInputResolutionMin->x = 64;
    if (pInputResolutionMin->y < 64) pInputResolutionMin->y = 64;
  }
  if (pInputResolutionMax) {
    *pInputResolutionMax = *pOutputResolution;
  }
  return XESS_RESULT_SUCCESS;
}

XESS_API xess_result_t xessGetInputResolution(xess_context_t *hContext,
                                              const xess_2d_t *pOutputResolution,
                                              int32_t qualitySettings,
                                              xess_2d_t *pInputResolution) {
  return xessGetOptimalInputResolution(hContext, pOutputResolution, qualitySettings,
                                       pInputResolution, NULL, NULL);
}

XESS_API xess_result_t xessForceLegacyScaleFactors(xess_context_t *hContext, bool force) {
  if (!hContext) return XESS_RESULT_ERROR_INVALID_CONTEXT;
  hContext->legacy_scales = force;
  return XESS_RESULT_SUCCESS;
}

XESS_API xess_result_t xessSetVelocityScale(xess_context_t *hContext, float x, float y) {
  if (!hContext) return XESS_RESULT_ERROR_INVALID_CONTEXT;
  hContext->vel_scale_x = x;
  hContext->vel_scale_y = y;
  return XESS_RESULT_SUCCESS;
}

XESS_API xess_result_t xessGetVelocityScale(xess_context_t *hContext, float *px, float *py) {
  if (!hContext) return XESS_RESULT_ERROR_INVALID_CONTEXT;
  if (!px || !py) return XESS_RESULT_ERROR_INVALID_ARGUMENT;
  *px = hContext->vel_scale_x;
  *py = hContext->vel_scale_y;
  return XESS_RESULT_SUCCESS;
}

XESS_API xess_result_t xessSetJitterScale(xess_context_t *hContext, float x, float y) {
  if (!hContext) return XESS_RESULT_ERROR_INVALID_CONTEXT;
  hContext->jit_scale_x = x;
  hContext->jit_scale_y = y;
  return XESS_RESULT_SUCCESS;
}

XESS_API xess_result_t xessGetJitterScale(xess_context_t *hContext, float *px, float *py) {
  if (!hContext) return XESS_RESULT_ERROR_INVALID_CONTEXT;
  if (!px || !py) return XESS_RESULT_ERROR_INVALID_ARGUMENT;
  *px = hContext->jit_scale_x;
  *py = hContext->jit_scale_y;
  return XESS_RESULT_SUCCESS;
}

XESS_API xess_result_t xessSetExposureMultiplier(xess_context_t *hContext, float scale) {
  if (!hContext) return XESS_RESULT_ERROR_INVALID_CONTEXT;
  hContext->exposure_mul = (scale > 0.0f) ? scale : 1.0f;
  return XESS_RESULT_SUCCESS;
}

XESS_API xess_result_t xessGetExposureMultiplier(xess_context_t *hContext, float *pScale) {
  if (!hContext) return XESS_RESULT_ERROR_INVALID_CONTEXT;
  if (!pScale) return XESS_RESULT_ERROR_INVALID_ARGUMENT;
  *pScale = hContext->exposure_mul;
  return XESS_RESULT_SUCCESS;
}

XESS_API xess_result_t xessSetMaxResponsiveMaskValue(xess_context_t *hContext, float value) {
  if (!hContext) return XESS_RESULT_ERROR_INVALID_CONTEXT;
  hContext->max_resp_mask = value;
  return XESS_RESULT_SUCCESS;
}

XESS_API xess_result_t xessGetMaxResponsiveMaskValue(xess_context_t *hContext, float *pValue) {
  if (!hContext) return XESS_RESULT_ERROR_INVALID_CONTEXT;
  if (!pValue) return XESS_RESULT_ERROR_INVALID_ARGUMENT;
  *pValue = hContext->max_resp_mask;
  return XESS_RESULT_SUCCESS;
}

XESS_API xess_result_t xessSetLoggingCallback(xess_context_t *hContext, int32_t level,
                                              xess_app_log_callback_t cb) {
  (void)level;
  if (!hContext) return XESS_RESULT_ERROR_INVALID_CONTEXT;
  hContext->log_cb = cb;
  return XESS_RESULT_SUCCESS;
}

XESS_API xess_result_t xessDestroyContext(xess_context_t *hContext) {
  if (!hContext) return XESS_RESULT_ERROR_INVALID_CONTEXT;
  if (hContext->is_d3d12) {
    if (hContext->ngx_handle && hContext->ngx_release_feat)
      hContext->ngx_release_feat(hContext->ngx_handle);
    if (hContext->ngx_params && hContext->ngx_destroy_params)
      hContext->ngx_destroy_params(hContext->ngx_params);
    if (hContext->ngx_ready && hContext->ngx_shutdown1 && hContext->d3d12_device)
      hContext->ngx_shutdown1(hContext->d3d12_device);
    if (hContext->ngx_mod)
      FreeLibrary(hContext->ngx_mod);
  }
  free(hContext);
  return XESS_RESULT_SUCCESS;
}

/* ---- Vulkan XeSS Entry Points ---- */

XESS_API xess_result_t xessVKGetRequiredInstanceExtensions(uint32_t *instanceExtensionsCount,
                                                           const char *const **instanceExtensions,
                                                           uint32_t *minVkApiVersion) {
  static const char *const none[1] = { NULL };
  if (instanceExtensionsCount) *instanceExtensionsCount = 0;
  if (instanceExtensions) *instanceExtensions = none;
  if (minVkApiVersion) *minVkApiVersion = (1u << 22) | (1u << 12); /* VK 1.1 */
  return XESS_RESULT_SUCCESS;
}

XESS_API xess_result_t xessVKGetRequiredDeviceExtensions(void *instance, void *physicalDevice,
                                                         uint32_t *deviceExtensionsCount,
                                                         const char *const **deviceExtensions) {
  (void)instance; (void)physicalDevice;
  static const char *const none[1] = { NULL };
  if (deviceExtensionsCount) *deviceExtensionsCount = 0;
  if (deviceExtensions) *deviceExtensions = none;
  return XESS_RESULT_SUCCESS;
}

XESS_API xess_result_t xessVKGetRequiredDeviceFeatures(void *instance, void *physicalDevice,
                                                       void **features) {
  (void)instance; (void)physicalDevice; (void)features;
  return XESS_RESULT_SUCCESS;
}

XESS_API xess_result_t xessVKCreateContext(void *instance, void *physicalDevice,
                                           void *device, xess_context_t **phContext) {
  (void)instance; (void)physicalDevice;
  if (!device || !phContext) return XESS_RESULT_ERROR_INVALID_ARGUMENT;
  xess_context_t *ctx = alloc_ctx(false);
  if (!ctx) return XESS_RESULT_ERROR_DEVICE_OUT_OF_MEMORY;
  ctx->vk_device = device;
  /* Resolve vkCmdPushConstants from vulkan-1.dll so winevulkan unwraps handles. */
  HMODULE vk = GetModuleHandleA("vulkan-1.dll");
  if (!vk) vk = LoadLibraryA("vulkan-1.dll");
  if (vk) ctx->vk_push_constants = (pfn_vkCmdPushConstants)GetProcAddress(vk, "vkCmdPushConstants");
  *phContext = ctx;
  xess_log(ctx, "xessVKCreateContext dev=%p push=%p", device, (void *)ctx->vk_push_constants);
  return XESS_RESULT_SUCCESS;
}

XESS_API xess_result_t xessVKBuildPipelines(xess_context_t *hContext, uint64_t pipelineCache,
                                            bool blocking, uint32_t initFlags) {
  (void)pipelineCache; (void)blocking; (void)initFlags;
  if (!hContext) return XESS_RESULT_ERROR_INVALID_CONTEXT;
  return XESS_RESULT_SUCCESS;
}

XESS_API xess_result_t xessVKInit(xess_context_t *hContext, const xess_vk_init_params_t *pInitParams) {
  if (!hContext) return XESS_RESULT_ERROR_INVALID_CONTEXT;
  if (!pInitParams || !pInitParams->outputResolution.x || !pInitParams->outputResolution.y)
    return XESS_RESULT_ERROR_INVALID_ARGUMENT;
  hContext->vk_init_params = *pInitParams;
  hContext->out_res = pInitParams->outputResolution;
  hContext->quality = pInitParams->qualitySetting;
  hContext->init_flags = pInitParams->initFlags;
  hContext->initialized = true;
  xess_log(hContext, "xessVKInit %ux%u q=%d flags=0x%x",
           hContext->out_res.x, hContext->out_res.y, hContext->quality, hContext->init_flags);
  return XESS_RESULT_SUCCESS;
}

XESS_API xess_result_t xessVKGetInitParams(xess_context_t *hContext, xess_vk_init_params_t *pInitParams) {
  if (!hContext) return XESS_RESULT_ERROR_INVALID_CONTEXT;
  if (!pInitParams) return XESS_RESULT_ERROR_INVALID_ARGUMENT;
  if (!hContext->initialized) return XESS_RESULT_ERROR_UNINITIALIZED;
  *pInitParams = hContext->vk_init_params;
  return XESS_RESULT_SUCCESS;
}

XESS_API xess_result_t xessVKExecute(xess_context_t *hContext, void *commandBuffer,
                                     const xess_vk_execute_params_t *pExecParams) {
  if (!hContext) return XESS_RESULT_ERROR_INVALID_CONTEXT;
  if (!hContext->initialized) return XESS_RESULT_ERROR_UNINITIALIZED;
  if (!commandBuffer || !pExecParams) return XESS_RESULT_ERROR_INVALID_ARGUMENT;
  if (!hContext->vk_push_constants) return XESS_RESULT_ERROR_DEVICE;

  if (!hContext->logged_subrect &&
      (pExecParams->inputColorBase.x || pExecParams->inputColorBase.y ||
       pExecParams->inputDepthBase.x || pExecParams->inputDepthBase.y ||
       pExecParams->inputMotionVectorBase.x || pExecParams->inputMotionVectorBase.y ||
       pExecParams->outputColorBase.x || pExecParams->outputColorBase.y)) {
    hContext->logged_subrect = true;
    xess_log(hContext, "warning: non-zero subrect base offset passed to xessVKExecute");
  }

  uint32_t iw = pExecParams->inputWidth ? pExecParams->inputWidth : pExecParams->colorTexture.width;
  uint32_t ih = pExecParams->inputHeight ? pExecParams->inputHeight : pExecParams->colorTexture.height;
  uint32_t ow = hContext->out_res.x ? hContext->out_res.x : pExecParams->outputTexture.width;
  uint32_t oh = hContext->out_res.y ? hContext->out_res.y : pExecParams->outputTexture.height;

  float mv_sx = hContext->vel_scale_x;
  float mv_sy = hContext->vel_scale_y;
  if (hContext->init_flags & XESS_INIT_FLAG_USE_NDC_VELOCITY) {
    float ref_w = (hContext->init_flags & XESS_INIT_FLAG_HIGH_RES_MV) ? (float)ow : (float)iw;
    float ref_h = (hContext->init_flags & XESS_INIT_FLAG_HIGH_RES_MV) ? (float)oh : (float)ih;
    mv_sx = hContext->vel_scale_x * ref_w * 0.5f;
    mv_sy = -hContext->vel_scale_y * ref_h * 0.5f;
  }

  uint32_t flags = 0;
  if (hContext->init_flags & XESS_INIT_FLAG_INVERTED_DEPTH)
    flags |= KK_MFX_FLAG_DEPTH_INV;
  if (hContext->init_flags & XESS_INIT_FLAG_HIGH_RES_MV)
    flags |= KK_MFX_FLAG_OUTPUT_RES_MV;
  if (hContext->init_flags & XESS_INIT_FLAG_JITTERED_MV)
    flags |= KK_MFX_FLAG_JITTERED_MV;
  if (hContext->init_flags & XESS_INIT_FLAG_ENABLE_AUTOEXPOSURE)
    flags |= KK_MFX_FLAG_AUTO_EXPOSURE;

  float pre_exp = (pExecParams->exposureScale > 0.0f ? pExecParams->exposureScale : 1.0f) *
                  hContext->exposure_mul;

  struct kk_mfx_info info = {
    .magic = KK_MFX_MAGIC,
    .size = sizeof(info),
    .color = pExecParams->colorTexture.image,
    .output = pExecParams->outputTexture.image,
    .depth = pExecParams->depthTexture.image,
    .motion = pExecParams->velocityTexture.image,
    .in_width = iw,
    .in_height = ih,
    .out_width = ow,
    .out_height = oh,
    .jitter_x = pExecParams->jitterOffsetX * hContext->jit_scale_x,
    .jitter_y = pExecParams->jitterOffsetY * hContext->jit_scale_y,
    .mv_scale_x = mv_sx,
    .mv_scale_y = mv_sy,
    .reset = pExecParams->resetHistory ? 1u : 0u,
    .flags = flags,
    .sharpness = 0.0f,
    .pre_exposure = pre_exp,
  };

  if (hContext->eval_count++ < 3) {
    xess_log(hContext, "xessVKExecute #%u %ux%u -> %ux%u jit=(%g,%g) mv=(%g,%g) flags=0x%x",
             hContext->eval_count, iw, ih, ow, oh,
             info.jitter_x, info.jitter_y, info.mv_scale_x, info.mv_scale_y, flags);
  }

  /* VK_SHADER_STAGE_COMPUTE_BIT = 0x20 */
  hContext->vk_push_constants(commandBuffer, KK_MFX_LAYOUT, 0x20u, 0, sizeof(info), &info);
  return XESS_RESULT_SUCCESS;
}

/* ---- D3D12 XeSS Entry Points (D3DMetal 4 nvngx-on-metalfx.dll bridge) ---- */

static int32_t xess_quality_to_ngx_perf_quality(int32_t q) {
  switch (q) {
    case XESS_QUALITY_SETTING_ULTRA_PERFORMANCE: return 3; /* UltraPerformance */
    case XESS_QUALITY_SETTING_PERFORMANCE:       return 0; /* MaxPerf */
    case XESS_QUALITY_SETTING_BALANCED:          return 1; /* Balanced */
    case XESS_QUALITY_SETTING_QUALITY:           return 2; /* MaxQuality */
    case XESS_QUALITY_SETTING_ULTRA_QUALITY:
    case XESS_QUALITY_SETTING_ULTRA_QUALITY_PLUS:return 4; /* UltraQuality */
    case XESS_QUALITY_SETTING_AA:                return 5; /* DLAA */
    default:                                     return 2; /* MaxQuality */
  }
}

static bool d3d12_ensure_ngx(xess_context_t *ctx) {
  if (ctx->ngx_ready) return true;
  if (ctx->ngx_tried) return false;
  ctx->ngx_tried = true;

  HMODULE m = LoadLibraryA("nvngx.dll");
  if (!m) m = LoadLibraryA("_nvngx.dll");
  if (!m) {
    xess_log(ctx, "xessD3D12: nvngx.dll not available (requires D3DMetal 4 + Upscaler hook)");
    return false;
  }

  pfn_ngx_d3d12_init_ext fn_init_ext = (pfn_ngx_d3d12_init_ext)GetProcAddress(m, "NVSDK_NGX_D3D12_Init_Ext");
  pfn_ngx_d3d12_init_basic fn_init = (pfn_ngx_d3d12_init_basic)GetProcAddress(m, "NVSDK_NGX_D3D12_Init");
  ctx->ngx_alloc_params = (pfn_ngx_d3d12_alloc_params)GetProcAddress(m, "NVSDK_NGX_D3D12_AllocateParameters");
  ctx->ngx_destroy_params = (pfn_ngx_d3d12_destroy_params)GetProcAddress(m, "NVSDK_NGX_D3D12_DestroyParameters");
  ctx->ngx_create_feat = (pfn_ngx_d3d12_create_feat)GetProcAddress(m, "NVSDK_NGX_D3D12_CreateFeature");
  ctx->ngx_eval_feat = (pfn_ngx_d3d12_eval_feat)GetProcAddress(m, "NVSDK_NGX_D3D12_EvaluateFeature");
  ctx->ngx_release_feat = (pfn_ngx_d3d12_release_feat)GetProcAddress(m, "NVSDK_NGX_D3D12_ReleaseFeature");
  ctx->ngx_shutdown1 = (pfn_ngx_d3d12_shutdown1)GetProcAddress(m, "NVSDK_NGX_D3D12_Shutdown1");

  if ((!fn_init_ext && !fn_init) || !ctx->ngx_alloc_params || !ctx->ngx_create_feat || !ctx->ngx_eval_feat) {
    FreeLibrary(m);
    return false;
  }

  /* Match nvsdk_ngx.h ABI: InSDKVersion is arg 4, InParameters is arg 5 (Init_Ext). */
  ngx_res_t init_res = fn_init_ext
    ? fn_init_ext(0x4E565853ull, L".", ctx->d3d12_device, 0x00000015u, NULL)
    : fn_init(0x4E565853ull, L".", ctx->d3d12_device, 0x00000015u);
  if (init_res != NGX_OK) {
    FreeLibrary(m);
    return false;
  }
  if (ctx->ngx_alloc_params(&ctx->ngx_params) != NGX_OK || !ctx->ngx_params) {
    if (ctx->ngx_shutdown1) ctx->ngx_shutdown1(ctx->d3d12_device);
    FreeLibrary(m);
    return false;
  }

  ctx->ngx_mod = m;
  ctx->ngx_ready = true;
  xess_log(ctx, "xessD3D12: bridged to D3DMetal nvngx.dll");
  return true;
}

XESS_API xess_result_t xessD3D12CreateContext(void *pDevice, xess_context_t **phContext) {
  if (!pDevice || !phContext) return XESS_RESULT_ERROR_INVALID_ARGUMENT;
  xess_context_t *ctx = alloc_ctx(true);
  if (!ctx) return XESS_RESULT_ERROR_DEVICE_OUT_OF_MEMORY;
  ctx->d3d12_device = pDevice;
  *phContext = ctx;
  return XESS_RESULT_SUCCESS;
}

XESS_API xess_result_t xessD3D12BuildPipelines(xess_context_t *hContext, void *pPipelineLibrary,
                                               bool blocking, uint32_t initFlags) {
  (void)pPipelineLibrary; (void)blocking; (void)initFlags;
  if (!hContext) return XESS_RESULT_ERROR_INVALID_CONTEXT;
  return XESS_RESULT_SUCCESS;
}

XESS_API xess_result_t xessD3D12Init(xess_context_t *hContext, const xess_d3d12_init_params_t *pInitParams) {
  if (!hContext) return XESS_RESULT_ERROR_INVALID_CONTEXT;
  if (!pInitParams || !pInitParams->outputResolution.x || !pInitParams->outputResolution.y)
    return XESS_RESULT_ERROR_INVALID_ARGUMENT;
  if (hContext->ngx_handle && hContext->ngx_release_feat) {
    hContext->ngx_release_feat(hContext->ngx_handle);
    hContext->ngx_handle = NULL;
  }
  hContext->d3d12_init_params = *pInitParams;
  hContext->out_res = pInitParams->outputResolution;
  hContext->quality = pInitParams->qualitySetting;
  hContext->init_flags = pInitParams->initFlags;
  hContext->initialized = true;
  d3d12_ensure_ngx(hContext);
  return XESS_RESULT_SUCCESS;
}

XESS_API xess_result_t xessD3D12GetInitParams(xess_context_t *hContext, xess_d3d12_init_params_t *pInitParams) {
  if (!hContext) return XESS_RESULT_ERROR_INVALID_CONTEXT;
  if (!pInitParams) return XESS_RESULT_ERROR_INVALID_ARGUMENT;
  if (!hContext->initialized) return XESS_RESULT_ERROR_UNINITIALIZED;
  *pInitParams = hContext->d3d12_init_params;
  return XESS_RESULT_SUCCESS;
}

XESS_API xess_result_t xessD3D12Execute(xess_context_t *hContext, void *pCommandList,
                                        const xess_d3d12_execute_params_t *pExecParams) {
  if (!hContext) return XESS_RESULT_ERROR_INVALID_CONTEXT;
  if (!hContext->initialized) return XESS_RESULT_ERROR_UNINITIALIZED;
  if (!pCommandList || !pExecParams) return XESS_RESULT_ERROR_INVALID_ARGUMENT;
  if (!d3d12_ensure_ngx(hContext)) return XESS_RESULT_ERROR_UNSUPPORTED;

  if (!hContext->logged_subrect &&
      (pExecParams->inputColorBase.x || pExecParams->inputColorBase.y ||
       pExecParams->inputDepthBase.x || pExecParams->inputDepthBase.y ||
       pExecParams->inputMotionVectorBase.x || pExecParams->inputMotionVectorBase.y ||
       pExecParams->outputColorBase.x || pExecParams->outputColorBase.y)) {
    hContext->logged_subrect = true;
    xess_log(hContext, "warning: non-zero subrect base offset passed to xessD3D12Execute");
  }

  ngx_param *p = hContext->ngx_params;
  const ngx_param_vtbl *v = p->vtbl;

  xess_2d_t opt = { hContext->out_res.x, hContext->out_res.y };
  xessGetOptimalInputResolution(hContext, &hContext->out_res, hContext->quality, &opt, NULL, NULL);
  uint32_t iw = pExecParams->inputWidth ? pExecParams->inputWidth : opt.x;
  uint32_t ih = pExecParams->inputHeight ? pExecParams->inputHeight : opt.y;

  if (!hContext->ngx_handle) {
    int32_t dlss_flags = 0;
    if (!(hContext->init_flags & XESS_INIT_FLAG_LDR_INPUT_COLOR)) dlss_flags |= (1 << 0); /* IsHDR */
    if (!(hContext->init_flags & XESS_INIT_FLAG_HIGH_RES_MV))     dlss_flags |= (1 << 1); /* MVLowRes */
    if (hContext->init_flags & XESS_INIT_FLAG_JITTERED_MV)        dlss_flags |= (1 << 2); /* MVJittered */
    if (hContext->init_flags & XESS_INIT_FLAG_INVERTED_DEPTH)     dlss_flags |= (1 << 3); /* DepthInverted */
    if (hContext->init_flags & XESS_INIT_FLAG_ENABLE_AUTOEXPOSURE)dlss_flags |= (1 << 6); /* AutoExposure */

    uint32_t create_w = iw > opt.x ? iw : opt.x;
    uint32_t create_h = ih > opt.y ? ih : opt.y;
    if (create_w > hContext->out_res.x) create_w = hContext->out_res.x;
    if (create_h > hContext->out_res.y) create_h = hContext->out_res.y;
    uint32_t c_mask = hContext->d3d12_init_params.creationNodeMask ? hContext->d3d12_init_params.creationNodeMask : 1u;
    uint32_t v_mask = hContext->d3d12_init_params.visibleNodeMask ? hContext->d3d12_init_params.visibleNodeMask : 1u;
    v->SetUI(p, "CreationNodeMask", c_mask);
    v->SetUI(p, "VisibilityNodeMask", v_mask);
    v->SetUI(p, "Width", create_w);
    v->SetUI(p, "Height", create_h);
    v->SetUI(p, "OutWidth", hContext->out_res.x);
    v->SetUI(p, "OutHeight", hContext->out_res.y);
    v->SetI(p, "PerfQualityValue", xess_quality_to_ngx_perf_quality(hContext->quality));
    v->SetI(p, "DLSS.Feature.Create.Flags", dlss_flags);
    if (hContext->ngx_create_feat(pCommandList, NGX_FEATURE_SUPER_SAMPLING, p, &hContext->ngx_handle) != NGX_OK ||
        !hContext->ngx_handle) {
      return XESS_RESULT_ERROR_DEVICE;
    }
  }

  float mv_sx = hContext->vel_scale_x;
  float mv_sy = hContext->vel_scale_y;
  if (hContext->init_flags & XESS_INIT_FLAG_USE_NDC_VELOCITY) {
    float ref_w = (hContext->init_flags & XESS_INIT_FLAG_HIGH_RES_MV) ? (float)hContext->out_res.x : (float)iw;
    float ref_h = (hContext->init_flags & XESS_INIT_FLAG_HIGH_RES_MV) ? (float)hContext->out_res.y : (float)ih;
    mv_sx = hContext->vel_scale_x * ref_w * 0.5f;
    mv_sy = -hContext->vel_scale_y * ref_h * 0.5f;
  }
  float pre_exp = (pExecParams->exposureScale > 0.0f ? pExecParams->exposureScale : 1.0f) *
                  hContext->exposure_mul;

  v->SetD3D12Res(p, "Color", pExecParams->pColorTexture);
  v->SetD3D12Res(p, "Output", pExecParams->pOutputTexture);
  v->SetD3D12Res(p, "Depth", pExecParams->pDepthTexture);
  v->SetD3D12Res(p, "MotionVectors", pExecParams->pVelocityTexture);
  v->SetD3D12Res(p, "ExposureTexture", pExecParams->pExposureScaleTexture);
  v->SetUI(p, "DLSS.Render.Subrect.Dimensions.Width", iw);
  v->SetUI(p, "DLSS.Render.Subrect.Dimensions.Height", ih);
  v->SetF(p, "Jitter.Offset.X", pExecParams->jitterOffsetX * hContext->jit_scale_x);
  v->SetF(p, "Jitter.Offset.Y", pExecParams->jitterOffsetY * hContext->jit_scale_y);
  v->SetF(p, "MV.Scale.X", mv_sx);
  v->SetF(p, "MV.Scale.Y", mv_sy);
  v->SetI(p, "Reset", pExecParams->resetHistory ? 1 : 0);
  v->SetF(p, "DLSS.Pre.Exposure", pre_exp);

  return hContext->ngx_eval_feat(pCommandList, hContext->ngx_handle, p, NULL) == NGX_OK
           ? XESS_RESULT_SUCCESS
           : XESS_RESULT_ERROR_DEVICE;
}

XESS_API xess_result_t xessD3D12GetResourcesToDump(xess_context_t *hContext, void **pOut) {
  (void)hContext;
  if (pOut) *pOut = NULL;
  return XESS_RESULT_SUCCESS;
}

BOOL WINAPI DllMain(HINSTANCE hinst, DWORD reason, LPVOID reserved) {
  (void)hinst; (void)reason; (void)reserved;
  return TRUE;
}
