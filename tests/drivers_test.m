// Older drivers (src/drivers.h), in a folder of its own. Never uses your NivoVK folder.
// Copyright 2026 Sercan Firat, Nivogli · SPDX-License-Identifier: Apache-2.0
#define main nivovk_main
#include "../src/nivovk_launcher.m"
#undef main
#include <dlfcn.h>
static int fails;
#define OK(c) do { if (!(c)) { fails++; fprintf(stderr, "FAIL %d: %s\n", __LINE__, #c); } } while (0)

// An archive with the files given, below nivovk-runtime/kk
static NSString *archive(NSString *home, NSArray *files, BOOL link) {
  NSFileManager *fm = NSFileManager.defaultManager;
  NSString *src = [home stringByAppendingPathComponent:@"src"], *kk = [src stringByAppendingPathComponent:@"nivovk-runtime/kk"], *out = [home stringByAppendingPathComponent:@"a.tar.gz"];
  [fm removeItemAtPath:src error:nil]; [fm removeItemAtPath:out error:nil];
  [fm createDirectoryAtPath:kk withIntermediateDirectories:YES attributes:nil error:nil];
  for (NSString *f in files) {
    NSString *p = [kk stringByAppendingPathComponent:f];
    [fm createDirectoryAtPath:p.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    [@"x" writeToFile:p atomically:YES encoding:NSUTF8StringEncoding error:nil];
  }
  if (link) [fm createSymbolicLinkAtPath:[kk stringByAppendingPathComponent:@"lib/out"] withDestinationPath:@"/etc" error:nil];
  OK(nivoRunTask(@"/usr/bin/tar", @[@"-czf", out, @"-C", src, @"nivovk-runtime"], nil, nil) == 0);
  return out;
}

int main(int argc, const char *argv[]) {
  (void)argv;
  @autoreleasepool {
    char h[] = "/tmp/nivovk-drivers-test.XXXXXX";
    if (!mkdtemp(h)) return 2;
    setenv("NIVOVK_HOME", h, 1);
    NSFileManager *fm = NSFileManager.defaultManager; NSString *home = @(h), *v = nivoOlderDrivers()[0][0], *m = nil;
    if (![nivoSupportDir() isEqual:home]) return 2;
    NSString *json = @"share/vulkan/icd.d/kosmickrisp_mesa_icd.aarch64.json", *lib = @"lib/libvulkan_kosmickrisp.dylib";
    for (NSArray *d in nivoOlderDrivers()) OK([d[1] length] == 64 && ![d[0] isEqual:@""]);
    OK(!nivoOlderDriverIcd(v) && !nivoOlderDriverIcd(@"../x") && !nivoOlderDriverIcd(@"0.4.6"));
    // Choice
    OK(!nivoChosenDriver(@{}) && !nivoChosenDriver(@{@"driver": @""}) && !nivoChosenDriver(@{@"driver": @5}));
    OK([nivoChosenDriver(@{@"driver": v}) isEqual:v] && !nivoChosenDriver(@{@"driver": v, @"gfx_backend": @"d3dmetal"}));
    OK([nivoCompatSettings(@{@"driver": v}, nil) containsString:[@"Driver " stringByAppendingString:v]]);
    // Archives: a part missing, a link in it, not an archive, a good one
    OK(!nivoUnpackDriver(archive(home, @[json], NO), v, &m) && m && !nivoOlderDriverIcd(v));
    OK(!nivoUnpackDriver(archive(home, @[json, lib], YES), v, &m) && !nivoOlderDriverIcd(v));
    [@"no" writeToFile:[home stringByAppendingPathComponent:@"bad"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    OK(!nivoUnpackDriver([home stringByAppendingPathComponent:@"bad"], v, &m));
    OK(nivoUnpackDriver(archive(home, @[json, lib], NO), v, &m) && [nivoOlderDriverIcd(v) hasPrefix:home]);
    // A failed second try keeps the driver that is there
    OK(!nivoUnpackDriver([home stringByAppendingPathComponent:@"bad"], v, &m) && nivoOlderDriverIcd(v));
    OK([[fm contentsOfDirectoryAtPath:nivoDriversDir() error:nil] isEqual:@[v]]);
    OK(!nivoDownloadDriver(@"0.4.6", &m));
    // Test drivers: only complete folders named test-...
    for (NSString *n in @[@"test-a", @"mine", @"test-half"])
      for (NSString *f in [n isEqual:@"test-half"] ? @[json] : @[json, lib]) {
        NSString *p = [NSString pathWithComponents:@[nivoDriversDir(), n, f]];
        [fm createDirectoryAtPath:p.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
        [@"x" writeToFile:p atomically:YES encoding:NSUTF8StringEncoding error:nil];
      }
    OK([nivoTestDrivers() isEqual:@[@"test-a"]] && nivoOtherDrivers().count == nivoOlderDrivers().count + 1);
    OK(nivoOlderDriverIcd(@"test-a") && !nivoOlderDriverIcd(@"mine") && !nivoOlderDriverIcd(@"test-half") && !nivoOlderDriverIcd(@"test-a/../mine"));
    OK(!nivoDownloadDriver(@"test-a", &m));
    if (argc > 1) {
      [fm removeItemAtPath:nivoDriversDir() error:nil];
      OK(nivoDownloadDriver(v, &m) && nivoOlderDriverIcd(v));
      NSString *dylib = [nivoDriversDir() stringByAppendingFormat:@"/%@/%@", v, lib];
      OK([[fm attributesOfItemAtPath:dylib error:nil] fileSize] > 1000000 && dlopen(dylib.UTF8String, RTLD_NOW | RTLD_LOCAL));
    }
    [fm removeItemAtPath:home error:nil];
    fprintf(stderr, "drivers_test: %d failed\n", fails);
    return fails ? 1 : 0;
  }
}
