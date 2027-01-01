// Vulkan drivers of earlier NivoVK versions, for a game that an update made worse. Only the driver changes:
// the panel, frame generation and the add-ons stay the installed ones.
// Copyright 2026 Sercan Firat, Nivogli · SPDX-License-Identifier: Apache-2.0

// Newest first: version and SHA-256 of its nivovk-runtime-<version>.tar.gz on GitHub. Add the outgoing version at each
// release whose driver differs. Not older than 0.5.0: before that, driver and launcher used other settings.
static NSArray<NSArray<NSString *> *> *nivoOlderDrivers(void) {
  return @[@[@"0.5.6", @"988c256fde779e6beb10c70680a10cf9e2a9b742fe4233736c787f0a02ebadd2"],
           @[@"0.5.5", @"98682d27afa5b80794a2791e7717e62cb98d2ab8af73fea44be3d89fe543f327"],
           @[@"0.5.4", @"20d669e12d876b7ae6b2d003d748533116301bcea6253f617f40a7c00dc7dab4"],
           @[@"0.5.2", @"620b0a0c6cd231f3c63e494fcea93b3d522e479c93d639cfec12f3cffdc68d3d"],
           @[@"0.5.1", @"5b3cf5bafb8ab9e8e75038c0038a2955035c8afa56ca96724af05610bc24c570"],
           @[@"0.5.0", @"a93e682d574ee9928537f5da07bad5d5f5a8691cf1b2a703097b2b98ba8728e6"]];
}

static NSString *nivoDriversDir(void) { return [nivoSupportDir() stringByAppendingPathComponent:@"drivers"]; }

// The description file for Vulkan of the driver in that folder, nil if it is not there or not complete
static NSString *nivoDriverFolderIcd(NSString *name) {
  NSString *kk = [nivoDriversDir() stringByAppendingPathComponent:name];
  NSString *icd = [kk stringByAppendingPathComponent:@"share/vulkan/icd.d/kosmickrisp_mesa_icd.aarch64.json"];
  NSFileManager *fm = NSFileManager.defaultManager;
  return [fm isReadableFileAtPath:icd] && [fm isReadableFileAtPath:[kk stringByAppendingPathComponent:@"lib/libvulkan_kosmickrisp.dylib"]] ? icd : nil;
}

// Drivers to try out: complete folders named "test-..." that you put into the drivers folder yourself. Never downloaded.
static NSArray<NSString *> *nivoTestDrivers(void) {
  NSMutableArray<NSString *> *a = [NSMutableArray array];
  for (NSString *n in [NSFileManager.defaultManager contentsOfDirectoryAtPath:nivoDriversDir() error:nil])
    if ([n hasPrefix:@"test-"] && nivoDriverFolderIcd(n)) [a addObject:n];
  return [a sortedArrayUsingSelector:@selector(localizedStandardCompare:)];
}

// Everything to choose from besides the installed driver
static NSArray<NSString *> *nivoOtherDrivers(void) {
  NSMutableArray<NSString *> *a = [NSMutableArray array];
  for (NSArray *d in nivoOlderDrivers()) [a addObject:d[0]];
  return [a arrayByAddingObjectsFromArray:nivoTestDrivers()];
}

// Its description file, nil if that driver is unknown or not (completely) installed
static NSString *nivoOlderDriverIcd(NSString *version) {
  return [nivoOtherDrivers() containsObject:version] ? nivoDriverFolderIcd(version) : nil;
}

// The older or test driver a game is set to, nil for the installed one. Only NivoVK's own Vulkan driver has versions.
static NSString *nivoChosenDriver(NSDictionary *profile) {
  NSString *v = profile[@"driver"];
  return [profile[@"gfx_backend"] ?: @"auto" isEqual:@"auto"] && [v isKindOfClass:NSString.class] && v.length ? v : nil;
}

// Unpacks the driver from a runtime archive whose checksum has been compared.
static BOOL nivoUnpackDriver(NSString *archive, NSString *version, NSString * __autoreleasing *outMsg) {
  NSFileManager *fm = NSFileManager.defaultManager;
  NSString *stage = [nivoDriversDir() stringByAppendingPathComponent:@"staging"], *dest = [nivoDriversDir() stringByAppendingPathComponent:version];
  [fm removeItemAtPath:stage error:nil];
  BOOL ok = [fm createDirectoryAtPath:stage withIntermediateDirectories:YES attributes:nil error:nil] &&
            nivoRunTask(@"/usr/bin/tar", @[@"-xzf", archive, @"-C", stage, @"--strip-components", @"2", @"nivovk-runtime/kk"], nil, nil) == 0;
  NSDirectoryEnumerator *en = [fm enumeratorAtPath:stage];
  while (ok && [en nextObject])
    if ([en.fileAttributes[NSFileType] isEqual:NSFileTypeSymbolicLink]) ok = NO;
  if (ok) {
    [fm removeItemAtPath:dest error:nil];
    ok = [fm moveItemAtPath:stage toPath:dest error:nil] && nivoOlderDriverIcd(version);
    if (!ok) [fm removeItemAtPath:dest error:nil];
  }
  [fm removeItemAtPath:stage error:nil];
  if (!ok && outMsg) *outMsg = @"The download could not be unpacked. Nothing was changed.";
  return ok;
}

static BOOL nivoDownloadDriver(NSString *version, NSString * __autoreleasing *outMsg) {
  NSString *want = nil;
  for (NSArray *d in nivoOlderDrivers()) if ([d[0] isEqual:version]) want = d[1];
  if (!want) { if (outMsg) *outMsg = @"NivoVK doesn't know this driver version."; return NO; }
  NSFileManager *fm = NSFileManager.defaultManager;
  [fm createDirectoryAtPath:nivoDriversDir() withIntermediateDirectories:YES attributes:nil error:nil];
  NSString *part = [nivoDriversDir() stringByAppendingPathComponent:@"download.part"];
  NSString *url = [NSString stringWithFormat:@"https://github.com/nivogli/nivovk/releases/download/v%@/nivovk-runtime-%@.tar.gz", version, version];
  [fm removeItemAtPath:part error:nil];
  int rc = nivoRunTask(@"/usr/bin/curl", @[@"-fsSL", @"--proto", @"=https", @"--proto-redir", @"=https", @"--retry", @"2", @"-o", part, url], nil, nil);
  BOOL ok = NO;
  if (rc != 0) { if (outMsg) *outMsg = [NSString stringWithFormat:@"Download failed (curl %d). Check the internet connection.", rc]; }
  else if (![nivoSha256File(part) isEqual:want]) { if (outMsg) *outMsg = @"The downloaded file is not the expected one. Nothing was changed."; }
  else ok = nivoUnpackDriver(part, version, outMsg);
  [fm removeItemAtPath:part error:nil];
  return ok;
}
