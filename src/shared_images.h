// Experimental: all Steam processes share one copy of their large DLLs (wine-patches/0004 says how and why).
// Copyright 2027 Sercan Firat (Nivogli) · SPDX-License-Identifier: Apache-2.0
//
// This needs NivoVK's own ntdll.so. Steam and its games then run from a second copy of Wine, which takes hardly any space
// (APFS clones it), so the installed Wine keeps Mach9's file. The copy is made again each time Steam starts, so it always
// has what the launcher changed in the installed one. Both use the same Wine server: it is the same Wine release.

#pragma once
#import <Foundation/Foundation.h>
#include <libproc.h>

static NSString *const kShareImagesKey = @"steam_share_images";
static NSString *const kImageCacheEnv = @"NIVOVK_IMAGE_CACHE";
static const NSTimeInterval kSharedImageMaxAge = 30 * 24 * 3600;   // Wine renews a file's date whenever it uses it

static NSString *nivoSharedWineDir(void) { return [nivoSupportDir() stringByAppendingPathComponent:@"runtime/wine-shared"]; }
static NSString *nivoSharedImagesDir(void) { return [nivoSupportDir() stringByAppendingPathComponent:@"runtime/images"]; }

static BOOL nivoCanShareImages(void) { return nivoFindWinePart(@"ntdll.so") != nil; }

static BOOL nivoSharesImages(NSDictionary *cfg, NSString *wine) {
  return [cfg[kShareImagesKey] isKindOfClass:NSNumber.class] && [cfg[kShareImagesKey] boolValue] &&
         [wine hasPrefix:[nivoInstalledWineDir() stringByAppendingString:@"/"]] && nivoCanShareImages();
}

// Whether a program runs from this folder. YES also when that can't be found out.
static BOOL nivoRunsFromDir(NSString *dir) {
  char real[PATH_MAX], path[PROC_PIDPATHINFO_MAXSIZE];
  if (!realpath(dir.fileSystemRepresentation, real)) return errno != ENOENT;
  size_t len = strlen(real);
  int n = proc_listallpids(NULL, 0);
  NSMutableData *pids = [NSMutableData dataWithLength:(NSUInteger)(MAX(n, 0) + 64) * sizeof(pid_t)];
  n = proc_listallpids(pids.mutableBytes, (int)pids.length);
  if (n <= 0) return YES;
  for (int i = 0; i < n; i++)
    if (proc_pidpath(((pid_t *)pids.mutableBytes)[i], path, sizeof path) > 0 && !strncmp(path, real, len) && path[len] == '/') return YES;
  return NO;
}

// Makes the folder for the shared files. Wine ignores it when others could write to it.
static BOOL nivoMakeSharedImagesDir(void) {
  NSString *dir = nivoSharedImagesDir();
  NSFileManager *fm = NSFileManager.defaultManager;
  NSDictionary *priv = @{NSFilePosixPermissions: @0700};
  if (![fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:priv error:nil] ||
      ![fm setAttributes:priv ofItemAtPath:dir error:nil]) return NO;
  [[NSURL fileURLWithPath:dir] setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];   // made again when missing
  return YES;
}

// Removes shared files that no start has used for a while, such as those of an older Steam version.
static void nivoCleanSharedImages(NSDate *now) {
  NSFileManager *fm = NSFileManager.defaultManager;
  NSString *dir = nivoSharedImagesDir();
  for (NSString *name in [fm contentsOfDirectoryAtPath:dir error:nil]) {
    NSString *f = [dir stringByAppendingPathComponent:name];
    NSDate *used = [fm attributesOfItemAtPath:f error:nil][NSFileModificationDate];
    if (used && [now timeIntervalSinceDate:used] > kSharedImageMaxAge) [fm removeItemAtPath:f error:nil];
  }
}

// The Wine that Steam should be started with. Steam must be closed. nil: use the installed one.
static NSString *nivoPrepareSharedWine(void) {
  NSFileManager *fm = NSFileManager.defaultManager;
  NSString *dir = nivoSharedWineDir(), *wine = [dir stringByAppendingPathComponent:@"bin/wine"];
  if (!nivoMakeSharedImagesDir()) return nil;
  if (nivoRunsFromDir(dir)) return [fm isExecutableFileAtPath:wine] ? wine : nil;   // another bottle's Steam, for example
  nivoCleanSharedImages(NSDate.date);

  NSMutableData *ntdll = [NSMutableData dataWithContentsOfFile:nivoFindWinePart(@"ntdll.so") ?: @""];
  NSString *tmp = [dir stringByAppendingFormat:@".new-%d", (int)getpid()];
  [fm removeItemAtPath:tmp error:nil];
  BOOL ok = ntdll.length && [fm copyItemAtPath:nivoInstalledWineDir() toPath:tmp error:nil];
  if (ok) {
    nivoFixNtdllCode(ntdll);
    ok = nivoReplaceWineFile([tmp stringByAppendingPathComponent:@"lib/wine/aarch64-unix/ntdll.so"], ntdll, YES);
  }
  if (ok) {
    [fm removeItemAtPath:dir error:nil];
    ok = rename(tmp.fileSystemRepresentation, dir.fileSystemRepresentation) == 0;
  }
  if (!ok) [fm removeItemAtPath:tmp error:nil];
  return ok ? wine : nil;
}

// After the switch was turned off: removes the copy and the shared files, once nothing uses them.
static void nivoRemoveSharedWine(void) {
  if (nivoRunsFromDir(nivoSharedWineDir())) return;
  [NSFileManager.defaultManager removeItemAtPath:nivoSharedWineDir() error:nil];
  [NSFileManager.defaultManager removeItemAtPath:nivoSharedImagesDir() error:nil];
}
