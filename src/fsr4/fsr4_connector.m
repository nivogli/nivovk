/*
 * NivoVK: runs the FSR 4 models of OmniScale 5 (.mfxplugin) behind the interface of the older FSR 4 library
 * Copyright 2026 Sercan Firat, Nivogli · SPDX-License-Identifier: Apache-2.0
 *
 * NivoVK's KosmicKrisp and its D3DMetal hook both hand a frame to fsr4_encode_live_frame_v2(). Up to 4.8.3 the
 * downloaded library answered that call itself. From 5.0 on each model is a plugin that wants a MetalFX scaler and its
 * descriptor instead, and weights supplied by the program that loads it. This library sits in between: it describes the
 * frame with two small objects that have the MetalFX property names the plugins read, and gives them the weights.
 *
 * FSR4_ROOT            the downloaded folder: lite, lite-rg, full and full-rg (.mfxplugin), and weights/
 * MESA_KK_FSR4_CTRL    ctrl.txt; fsr_model=lite|lite-rg|full|full-rg picks the model, also while a game runs
 *
 * The plugin interface is mfxswitch's MFXSwitchPlugin.h (ABI 1, MIT); the structures below repeat it.
 */

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <dlfcn.h>
#include <pthread.h>
#include <stddef.h>
#include <stdio.h>
#include <sys/stat.h>

#define EXPORT __attribute__((visibility("default")))

#pragma mark - The frame, as the driver and the hook send it

typedef struct { uint32_t width, height, offsetX, offsetY; } NivoSurface;

typedef struct {
  uint32_t structSize, abiVersion;
  struct {
    void *device, *commandBuffer, *owner;
    void *color, *depth, *motion, *output, *exposure;
    uint32_t rw, rh, uw, uh;
    float jitterX, jitterY, mvScaleX, mvScaleY, preExposure;
    int reset, depthReversed, jitteredMV, outputResMV, autoExposure;
    uint32_t mvOffX, mvOffY;
  } frame;
  struct {
    NivoSurface color, depth, motion, output;
    uint32_t maxInputWidth, maxInputHeight;
  } geometry;
  int inputContentProperties;
  uint32_t reserved;
} NivoFrame;

_Static_assert(sizeof(NivoFrame) == 216 && offsetof(NivoFrame, geometry) == 136, "live frame ABI 2");

#pragma mark - The plugin interface

typedef struct {
  uint32_t structSize;
  const char *resourceDirectory;
  void *context;
  const void *(*weight)(void *context, const char *sha256, size_t *bytes);
} PluginContext;

typedef struct {
  uint32_t structSize;
  void *descriptor, *scaler, *commandBuffer;
  bool metal4, reset;
  void (*encodeSystem)(void *, void *, bool);
  void *context;
} PluginFrame;

typedef struct {
  uint32_t structSize, abiVersion;
  const char *pluginID, *modelID;
  bool (*encode)(const PluginFrame *frame, void **state);
  void (*releaseState)(void *state);
} PluginAPI;

typedef const PluginAPI *(*PluginEntry)(uint32_t abi, const PluginContext *context);

#pragma mark - What the plugins read from a MetalFX descriptor and scaler

@interface NivoFsrDescriptor : NSObject
@property (nonatomic, getter=isJitteredMotionVectorsEnabled) BOOL jitteredMotionVectorsEnabled;
@property (nonatomic, getter=isOutputResolutionMotionVectorsEnabled) BOOL outputResolutionMotionVectorsEnabled;
@property (nonatomic, getter=isAutoExposureEnabled) BOOL autoExposureEnabled;
@property (nonatomic, getter=isInputContentPropertiesEnabled) BOOL inputContentPropertiesEnabled;
@end
@implementation NivoFsrDescriptor
@end

@interface NivoFsrScaler : NSObject
@property (nonatomic, strong) id<MTLTexture> colorTexture, depthTexture, motionTexture, outputTexture, exposureTexture;
@property (nonatomic) NSUInteger inputContentWidth, inputContentHeight, inputWidth, inputHeight, outputWidth, outputHeight;
@property (nonatomic) NSUInteger colorContentOffsetX, colorContentOffsetY, depthContentOffsetX, depthContentOffsetY;
@property (nonatomic) NSUInteger motionContentOffsetX, motionContentOffsetY, outputOffsetX, outputOffsetY;
@property (nonatomic) float jitterOffsetX, jitterOffsetY, motionVectorScaleX, motionVectorScaleY, preExposure;
@property (nonatomic) BOOL reset;
@property (nonatomic, getter=isDepthReversed) BOOL depthReversed;
@end
@implementation NivoFsrScaler
@end

#pragma mark - Models

enum { kModels = 4, kLite = 0 };

// `tried` keeps a model that cannot load from being tried again on every frame.
static struct {
  const char *name;
  bool tried;
  const PluginAPI *api;
  PluginContext context;
} g_models[kModels] = { { "lite" }, { "lite-rg" }, { "full" }, { "full-rg" } };

static const struct { const char *sha256, *file; } kWeights[] = {
  { "4b9898da719dc2dca5dc45fd71dec5f80bdb9886a580fe3038af59efe637d55e", "initializers-lite.bin" },
  { "4c57292d9963e82dec86134060eef0c2b66214cd1a31a9e9bc73739b5fe2d1d7", "initializers-lite-ultraperformance.bin" },
  { "a54e552ff69a3f7199861417f7ae461d1f67f636ab532c6ec9d8ea5d2963735a", "initializers.bin" },
  { "3c42fc6eabfa9b5b1e489df0e9b2f58e3f9fa22048c584f6839bb27d32a0640e", "initializers-ultraperformance.bin" },
};
enum { kWeightCount = sizeof(kWeights) / sizeof(kWeights[0]) };

static NSString *fsrRoot(void) {
  const char *root = getenv("FSR4_ROOT");
  return root && root[0] == '/' ? @(root) : nil;
}

// The plugin checks size and SHA-256 itself, and keeps using the bytes: they stay loaded until the process ends.
static const void *weightBytes(void *context, const char *sha256, size_t *bytes) {
  static NSData *loaded[kWeightCount];
  (void)context;
  *bytes = 0;
  for (int i = 0; sha256 && i < kWeightCount; i++) {
    if (strcmp(sha256, kWeights[i].sha256) != 0) continue;
    if (!loaded[i])
      loaded[i] = [NSData dataWithContentsOfFile:[fsrRoot() stringByAppendingFormat:@"/weights/%s", kWeights[i].file]];
    *bytes = loaded[i].length;
    return loaded[i].bytes;
  }
  return NULL;
}

static const PluginAPI *loadModel(int m) {
  if (g_models[m].tried) return g_models[m].api;
  g_models[m].tried = true;
  NSString *root = fsrRoot();
  if (!root) { fprintf(stderr, "[nivovk-fsr4] FSR4_ROOT is not set\n"); return NULL; }
  NSString *bundle = [root stringByAppendingFormat:@"/%s.mfxplugin/Contents", g_models[m].name];
  NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:[bundle stringByAppendingPathComponent:@"Info.plist"]];
  NSString *exe = info[@"CFBundleExecutable"];
  const char *why = "its Info.plist is missing";
  if ([exe isKindOfClass:NSString.class] && exe.length && ![exe containsString:@"/"]) {
    void *h = dlopen([bundle stringByAppendingFormat:@"/MacOS/%@", exe].fileSystemRepresentation, RTLD_LOCAL | RTLD_FIRST | RTLD_NOW);
    PluginEntry entry = h ? (PluginEntry)dlsym(h, "mfxswitch_get_upscaler") : NULL;
    why = h ? "it has no entry point" : dlerror();
    if (entry) {
      g_models[m].context = (PluginContext){
        .structSize = sizeof(PluginContext),
        .resourceDirectory = strdup([bundle stringByAppendingPathComponent:@"Resources"].fileSystemRepresentation),
        .weight = weightBytes,
      };
      const PluginAPI *api = entry(1, &g_models[m].context);
      if (api && api->abiVersion == 1 && api->structSize >= sizeof(PluginAPI) && api->encode && api->releaseState) {
        g_models[m].api = api;
        fprintf(stderr, "[nivovk-fsr4] loaded %s (%s)\n", g_models[m].name, api->modelID);
        return api;
      }
      why = "it refused its weights or resources";
    }
  }
  fprintf(stderr, "[nivovk-fsr4] cannot load %s: %s\n", g_models[m].name, why);
  return NULL;
}

// The model picked in NivoVK. Looks at ctrl.txt at most twice a second.
static int chosenModel(void) {
  static int model = kLite;
  static CFAbsoluteTime next;
  static struct timespec seen;
  static ino_t inode;
  const char *path = getenv("MESA_KK_FSR4_CTRL");
  CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
  if (!path || now < next) return model;
  next = now + 0.5;
  struct stat st;
  if (stat(path, &st) != 0 || (st.st_ino == inode && !memcmp(&st.st_mtimespec, &seen, sizeof(seen)))) return model;
  FILE *f = fopen(path, "r");
  if (!f) return model;
  inode = st.st_ino;
  seen = st.st_mtimespec;
  int want = kLite;
  char line[256];
  while (fgets(line, sizeof(line), f)) {
    if (strncmp(line, "fsr_model=", 10) != 0) continue;
    line[strcspn(line, "\r\n")] = 0;
    for (int m = 0; m < kModels; m++)
      if (!strcmp(line + 10, g_models[m].name)) want = m;
  }
  fclose(f);
  return model = want;
}

#pragma mark - One upscaler of the game

@interface NivoFsrStream : NSObject {
@public
  NivoFsrScaler *scaler;
  NivoFsrDescriptor *descriptor;
  const PluginAPI *api;   // owner of `state`
  void *state;
  int wanted;             // the choice `failed` belongs to
  uint32_t uw, uh;
  unsigned failed;        // models that could not do this size, one bit each
  double used;
}
@end

static double fsr4_monotonic_s(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
}

@implementation NivoFsrStream
- (instancetype)init {
  if ((self = [super init])) { scaler = [NivoFsrScaler new]; descriptor = [NivoFsrDescriptor new]; wanted = -1; }
  return self;
}
- (void)drop {
  if (state) api->releaseState(state);
  state = NULL;
  api = NULL;
}
- (void)dealloc { [self drop]; }   // before the scaler goes: the plugin files its history under that address
@end

static pthread_mutex_t g_lock = PTHREAD_MUTEX_INITIALIZER;
static NSMutableDictionary<NSValue *, NivoFsrStream *> *g_streams;
static NSValue *g_last_stream_key;

static NSValue *keyFor(void *device, void *owner) {
  struct { void *device, *owner; } k = { device, owner };
  return [NSValue valueWithBytes:&k objCType:"{?=^v^v}"];
}

// The D3DMetal hook never says that a scaler is gone, and each one holds full-size textures. One that was not used for
// half a minute is dropped; should the game come back to it, the picture starts from a clean frame.
static void dropIdleStreams(double now) {
  static double next;
  if (now < next) return;
  next = now + 10.0;
  for (NSValue *k in g_streams.allKeys) {
    if (g_last_stream_key && [k isEqual:g_last_stream_key]) continue;
    if (now - g_streams[k]->used > 30.0) [g_streams removeObjectForKey:k];
  }
}

static bool encodeWith(NivoFsrStream *s, int m, const PluginFrame *frame) {
  const PluginAPI *api = loadModel(m);
  if (!api) return false;
  if (s->api != api) [s drop];
  s->api = api;
  if (api->encode(frame, &s->state)) return true;
  [s drop];
  return false;
}

EXPORT int fsr4_encode_live_frame_v2(const NivoFrame *v2) {
  if (!v2 || v2->structSize < sizeof(*v2) || v2->abiVersion != 2) return 0;
  const __typeof__(v2->frame) *f = &v2->frame;
  const __typeof__(v2->geometry) *g = &v2->geometry;
  if (!f->device || !f->commandBuffer || !f->owner || !f->color || !f->depth || !f->motion || !f->output) return 0;

  int done = 0;
  pthread_mutex_lock(&g_lock);
  @autoreleasepool {
    double now = fsr4_monotonic_s();
    if (!g_streams) g_streams = [NSMutableDictionary dictionary];
    NSValue *key = keyFor(f->device, f->owner);
    NivoFsrStream *s = g_streams[key];
    if (!s) g_streams[key] = s = [NivoFsrStream new];
    s->used = now;
    g_last_stream_key = key;
    dropIdleStreams(now);

    // Lite does every size the others do, so it steps in when the picked model cannot.
    const int want = chosenModel();
    if (s->wanted != want || s->uw != f->uw || s->uh != f->uh) {
      s->wanted = want;
      s->uw = f->uw;
      s->uh = f->uh;
      s->failed = 0;
    }
    const int first = s->failed & (1u << want) ? kLite : want;

    // The plugin reads these once, when its history starts. A change means a new history anyway, except for dynamic
    // resolution (inputContentProperties), which may come and go from frame to frame.
    NivoFsrDescriptor *d = s->descriptor;
    const BOOL jittered = f->jitteredMV == 1, outputRes = f->outputResMV == 1, autoExposure = f->autoExposure == 1;
    if (s->state && (d.isJitteredMotionVectorsEnabled != jittered || d.isOutputResolutionMotionVectorsEnabled != outputRes ||
                     d.isAutoExposureEnabled != autoExposure)) [s drop];
    if (!s->state) {
      d.jitteredMotionVectorsEnabled = jittered;
      d.outputResolutionMotionVectorsEnabled = outputRes;
      d.autoExposureEnabled = autoExposure;
      d.inputContentPropertiesEnabled = v2->inputContentProperties == 1;
    }

    NivoFsrScaler *c = s->scaler;
    c.colorTexture = (__bridge id)f->color;
    c.depthTexture = (__bridge id)f->depth;
    c.motionTexture = (__bridge id)f->motion;
    c.outputTexture = (__bridge id)f->output;
    c.exposureTexture = (__bridge id)f->exposure;
    c.inputContentWidth = f->rw;
    c.inputContentHeight = f->rh;
    c.inputWidth = g->maxInputWidth ?: f->rw;
    c.inputHeight = g->maxInputHeight ?: f->rh;
    c.outputWidth = f->uw;
    c.outputHeight = f->uh;
    c.colorContentOffsetX = g->color.offsetX;
    c.colorContentOffsetY = g->color.offsetY;
    c.depthContentOffsetX = g->depth.offsetX;
    c.depthContentOffsetY = g->depth.offsetY;
    c.motionContentOffsetX = g->motion.offsetX;
    c.motionContentOffsetY = g->motion.offsetY;
    c.outputOffsetX = g->output.offsetX;
    c.outputOffsetY = g->output.offsetY;
    c.jitterOffsetX = f->jitterX;
    c.jitterOffsetY = f->jitterY;
    c.motionVectorScaleX = f->mvScaleX;
    c.motionVectorScaleY = f->mvScaleY;
    c.preExposure = f->preExposure;
    c.reset = f->reset != 0;
    c.depthReversed = f->depthReversed != 0;

    PluginFrame frame = {
      .structSize = sizeof(frame),
      .descriptor = (__bridge void *)d,
      .scaler = (__bridge void *)c,
      .commandBuffer = f->commandBuffer,
      .metal4 = [(__bridge id)f->commandBuffer conformsToProtocol:@protocol(MTL4CommandBuffer)],
      .reset = f->reset != 0,
    };
    done = encodeWith(s, first, &frame);
    if (!done && first != kLite) {
      s->failed |= 1u << first;
      fprintf(stderr, "[nivovk-fsr4] %s cannot do %ux%u -> %ux%u, using lite\n", g_models[first].name, f->rw, f->rh, f->uw, f->uh);
      done = encodeWith(s, kLite, &frame);
    }
    c.colorTexture = c.depthTexture = c.motionTexture = c.outputTexture = c.exposureTexture = nil;
  }
  pthread_mutex_unlock(&g_lock);
  return done;
}

EXPORT void fsr4_release_live_owner(void *device, void *owner) {
  pthread_mutex_lock(&g_lock);
  @autoreleasepool {
    NSValue *k = keyFor(device, owner);
    [g_streams removeObjectForKey:k];
    if (g_last_stream_key && [g_last_stream_key isEqual:k]) g_last_stream_key = nil;
  }
  pthread_mutex_unlock(&g_lock);
}

// The caller went back to MetalFX. The next FSR 4 frame starts a new history.
EXPORT void fsr4_invalidate_live_owner(void *device, void *owner) { fsr4_release_live_owner(device, owner); }

// Drop only non-active streams that have been idle for at least max_idle_s (clamped >= 5 s
// so an active or in-flight stream on Metal 4 can never be freed while executing on the GPU).
EXPORT uint32_t fsr4_trim_idle_streams(double max_idle_s) {
  if (max_idle_s < 5.0) max_idle_s = 5.0;
  uint32_t freed = 0;
  pthread_mutex_lock(&g_lock);
  @autoreleasepool {
    if (g_streams.count > 0) {
      double now = fsr4_monotonic_s();
      for (NSValue *k in g_streams.allKeys) {
        if (g_last_stream_key && [k isEqual:g_last_stream_key]) continue;
        NivoFsrStream *s = g_streams[k];
        if (s && (now - s->used) >= max_idle_s) {
          [g_streams removeObjectForKey:k];
          freed++;
        }
      }
    }
  }
  pthread_mutex_unlock(&g_lock);
  return freed;
}
