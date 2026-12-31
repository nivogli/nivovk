// The label of a game that has a DXMT layer besides KosmicKrisp (Gears 5): KosmicKrisp's frames win. No game needed.
//   status_route_test <libnivovk_d3dm_mako.dylib> <a copy of this file built as libvulkan_kosmickrisp_test.dylib>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#include <dlfcn.h>
#include <unistd.h>

__attribute__((visibility("default"), noinline)) void present(id<MTL4CommandQueue> q, CAMetalLayer *l) {
  @autoreleasepool {
    id<CAMetalDrawable> d = [l nextDrawable];
    if (!d) return;
    [q waitForDrawable:d];
    [q signalDrawable:d];
    [d present];
  }
}

#ifndef AS_LIB
static int failed;
static void check(bool ok, const char *what) { printf("%s: %s\n", ok ? "ok" : "FAILED", what); failed += !ok; }

int main(int argc, char **argv) {
  if (argc < 3) return 2;
  @autoreleasepool {
    char dir[] = "/tmp/nivo-route-XXXXXX", ctrl[64], st[64];
    if (!mkdtemp(dir)) return 2;
    snprintf(ctrl, sizeof ctrl, "%s/ctrl.txt", dir); snprintf(st, sizeof st, "%s/status.txt", dir);
    fclose(fopen(ctrl, "w"));
    setenv("MESA_KK_NR_CTRL", ctrl, 1); setenv("NIVOVK_DXMT_HOOK", "1", 1);
    id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
    void *h = dlopen(argv[1], RTLD_NOW | RTLD_GLOBAL), *k = dlopen(argv[2], RTLD_NOW);
    void (*init)(void) = h ? dlsym(h, "nivovk_d3dm_mako_init") : NULL;
    void (*kk)(id, CAMetalLayer *) = k ? dlsym(k, "present") : NULL;
    if (!init || !kk) { printf("FAILED: %s\n", dlerror()); return 1; }
    init();
    id<MTL4CommandQueue> q = [dev newMTL4CommandQueue];
    CAMetalLayer *a = [CAMetalLayer layer], *b = [CAMetalLayer layer];
    for (CAMetalLayer *l in @[a, b]) { l.device = dev; l.drawableSize = CGSizeMake(640, 400); [q addResidencySet:l.residencySet]; }
    #define RUN(sec, dx, vk) for (int i = 0; i < (sec) * 20; i++) { if (dx) present(q, a); if (vk) kk(q, b); usleep(50000); }
    #define THERE (access(st, F_OK) == 0)
    RUN(5, 1, 0); check(THERE, "a DXMT game reports itself");
    RUN(1, 0, 1); check(!THERE, "KosmicKrisp's frames remove that report");
    RUN(5, 1, 1); check(!THERE, "it stays away while both present");
    RUN(9, 1, 0); check(THERE, "DXMT reports again once KosmicKrisp stopped");
    unlink(st); unlink(ctrl); rmdir(dir);
  }
  printf("%d failed\n", failed);
  return failed != 0;
}
#endif
