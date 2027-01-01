// NivoVK — Anti-cheat detection, Wine DLL overrides & per-game Compat helpers
// Copyright 2026 Sercan Firat (Nivogli) · SPDX-License-Identifier: Apache-2.0
//
// Included by nivovk_launcher.m (and unit tests).

#pragma once
#import <Foundation/Foundation.h>

enum {
  kAntiCheatMaxDepth = 2,       // max directory depth scanned inside a game folder
  kAntiCheatMaxEntries = 512,   // max filesystem entries inspected per anti-cheat scan
  kMaxCpuCoreCap = 16,          // highest configurable logical core cap in UI
  kMinFpsLimit = 15,            // lowest sane FPS cap accepted
  kMaxFpsLimit = 360,           // highest sane FPS cap accepted
};

// Bounded read-only scan of `gameDir` for common kernel anti-cheat markers.
static BOOL nivoDetectAntiCheat(NSString *gameDir) {
  if (!gameDir.length) return NO;
  NSFileManager *fm = NSFileManager.defaultManager;
  NSDirectoryEnumerator *en = [fm enumeratorAtPath:gameDir];
  int seen = 0;
  for (NSString *rel in en) {
    if (++seen > kAntiCheatMaxEntries) break;
    if (en.level > kAntiCheatMaxDepth) {
      [en skipDescendants];
      continue;
    }
    NSString *low = rel.lastPathComponent.lowercaseString;
    if ([low containsString:@"easyanticheat"] ||
        [low containsString:@"battleye"] ||
        [low containsString:@"eaanticheat"] ||
        [low isEqualToString:@"start_protected_game.exe"] ||
        [low isEqualToString:@"vgc.exe"]) {
      return YES;
    }
  }
  return NO;
}

// Direct launch: the player picks a program in the game's folder, and Play starts it without Steam's launch entry.
static NSString *const kDirectExeKey = @"direct_exe";   // path inside the game's folder; absent = off

// The path of `exe` inside `gameDir`, or nil if it is not an .exe file in there (links are followed first).
static NSString *nivoDirectExePath(NSString *gameDir, NSString *exe) {
  if (!gameDir.length || !exe.length || [exe.pathExtension caseInsensitiveCompare:@"exe"] != NSOrderedSame) return nil;
  NSString *root = [gameDir.stringByResolvingSymlinksInPath stringByAppendingString:@"/"], *real = exe.stringByResolvingSymlinksInPath;
  BOOL isDir = NO;
  if (![real hasPrefix:root] || ![NSFileManager.defaultManager fileExistsAtPath:real isDirectory:&isDir] || isDir) return nil;
  return [real substringFromIndex:root.length];
}

// The saved choice, nil = off.
static NSString *nivoDirectExeChoice(NSDictionary *profile) {
  NSString *rel = profile[kDirectExeKey];
  return [rel isKindOfClass:NSString.class] && rel.length ? rel : nil;
}

// The program to start for a saved choice, nil if it is gone or not inside the game's folder.
static NSString *nivoResolveDirectExe(NSString *gameDir, NSString *rel) {
  if (!gameDir.length || !rel.length) return nil;
  NSString *inside = nivoDirectExePath(gameDir, [gameDir stringByAppendingPathComponent:rel]);
  return inside ? [gameDir.stringByResolvingSymlinksInPath stringByAppendingPathComponent:inside] : nil;
}

// Merges semicolon-separated Wine DLL override pairs (e.g. "nvapi64=n" + "gameoverlayrenderer64=d")
// without duplicate keys; later entries override earlier ones for the same DLL name.
static NSString *nivoMergeDllOverrides(NSString *existing, NSString *extra) {
  if (!extra.length) return existing ?: @"";
  if (!existing.length) return extra;
  NSMutableArray<NSString *> *order = [NSMutableArray array];
  NSMutableDictionary<NSString *, NSString *> *map = [NSMutableDictionary dictionary];
  for (NSString *src in @[existing, extra]) {
    for (NSString *tok in [src componentsSeparatedByString:@";"]) {
      NSString *t = [tok stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
      if (!t.length) continue;
      NSRange eq = [t rangeOfString:@"="];
      NSString *key = eq.location != NSNotFound ? [t substringToIndex:eq.location].lowercaseString : t.lowercaseString;
      if (!map[key]) [order addObject:key];
      map[key] = t;
    }
  }
  NSMutableArray<NSString *> *out = [NSMutableArray arrayWithCapacity:order.count];
  for (NSString *k in order) [out addObject:map[k]];
  return [out componentsJoinedByString:@";"];
}

// Builds Wine's WINE_CPU_TOPOLOGY value ("N:0,1,...,N-1") for 1 <= cores <= kMaxCpuCoreCap, else nil.
static NSString *nivoCpuTopologyString(NSInteger cores) {
  if (cores < 1 || cores > kMaxCpuCoreCap) return nil;
  NSMutableArray<NSString *> *ids = [NSMutableArray arrayWithCapacity:(NSUInteger)cores];
  for (NSInteger i = 0; i < cores; i++) [ids addObject:@(i).stringValue];
  return [NSString stringWithFormat:@"%ld:%@", (long)cores, [ids componentsJoinedByString:@","]];
}

// Validates a "WxH" resolution string (e.g. "1920x1080") within sane display bounds.
static BOOL nivoIsValidResolution(NSString *res) {
  if (!res.length) return NO;
  NSArray<NSString *> *parts = [[res lowercaseString] componentsSeparatedByString:@"x"];
  if (parts.count != 2) return NO;
  NSInteger w = [parts[0] integerValue], h = [parts[1] integerValue];
  if (w < 640 || w > 7680 || h < 480 || h > 4320) return NO;
  return [[NSString stringWithFormat:@"%ldx%ld", (long)w, (long)h] isEqualToString:res.lowercaseString];
}

// Validates a Wine Windows version token.
static BOOL nivoIsValidWinVersion(NSString *v) {
  if (!v.length) return NO;
  static NSSet<NSString *> *allowed;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    allowed = [NSSet setWithArray:@[@"win11", @"win10", @"win81", @"win8", @"win7", @"winxp"]];
  });
  return [allowed containsObject:v];
}

// Sanitizes a Windows executable basename for safe Wine registry AppDefaults key naming.
static NSString *nivoSanitizeExeName(NSString *name) {
  if (!name.length) return nil;
  NSString *base = name.lastPathComponent;
  if (!base.length || [base containsString:@"\\"] || [base containsString:@"/"] ||
      [base rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound) return nil;
  if (![base.lowercaseString hasSuffix:@".exe"]) return nil;
  return base;
}

// Applies per-game DLL overrides & compat controls (FPS cap, CPU topology, resolution/window mode) to `env`.
static void nivoApplyCompatEnv(NSMutableDictionary<NSString *, NSString *> *env, NSDictionary *profile) {
  if (!env || !profile) return;

  // Processor core cap
  NSInteger cores = [profile[@"cpu_cores"] integerValue];
  NSString *topo = nivoCpuTopologyString(cores);
  if (topo) env[@"WINE_CPU_TOPOLOGY"] = topo;

  // Virtual desktop (windowed mode for direct/local executables)
  NSString *wmode = [profile[@"window_mode"] isKindOfClass:NSString.class] ? profile[@"window_mode"] : @"game";
  NSString *res = [profile[@"resolution"] isKindOfClass:NSString.class] ? profile[@"resolution"] : @"";
  if ([wmode isEqualToString:@"windowed"]) {
    env[@"NIVOVK_WINDOW_MODE"] = @"windowed";
    env[@"WINE_VIRTUAL_DESKTOP"] = nivoIsValidResolution(res) ? res : @"1280x720";
  }
}
