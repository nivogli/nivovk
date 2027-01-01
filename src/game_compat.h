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

static NSString *const kDllSuffix = @".dll";

static NSString *nivoNormalizeDllKey(NSString *name) {
  NSString *key = name.lowercaseString;
  if ([key hasSuffix:kDllSuffix] && key.length > kDllSuffix.length) {
    key = [key substringToIndex:key.length - kDllSuffix.length];
  }
  return key;
}

// Merges semicolon-separated Wine DLL override pairs (e.g. "nvapi64=n" + "gameoverlayrenderer64=d")
// without duplicate keys; later entries override earlier ones for the same DLL name, including
// comma-separated LHS lists (e.g. "a,b=n,b" followed by "a=b").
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
      if (eq.location == NSNotFound) {
        NSString *key = nivoNormalizeDllKey(t);
        if (!map[key]) [order addObject:key];
        map[key] = t;
        continue;
      }
      NSString *lhs = [t substringToIndex:eq.location];
      NSString *rhs = [[t substringFromIndex:eq.location + 1] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
      for (NSString *name in [lhs componentsSeparatedByString:@","]) {
        NSString *n = [name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (!n.length) continue;
        NSString *key = nivoNormalizeDllKey(n);
        if (!map[key]) [order addObject:key];
        map[key] = [NSString stringWithFormat:@"%@=%@", n, rhs];
      }
    }
  }
  NSMutableArray<NSString *> *out = [NSMutableArray arrayWithCapacity:order.count];
  for (NSString *k in order) [out addObject:map[k]];
  return [out componentsJoinedByString:@";"];
}

// Sanitizes a user-entered WINEDLLOVERRIDES string (e.g. "winhttp=n,b;*=b").
// Allows comma-separated DLL names ([A-Za-z0-9_.-]+ or "*") and valid Wine modes
// (empty/disabled, n, b, d, native, builtin, disabled; at most 2 distinct modes per entry).
// Drops malformed or degenerate tokens safely.
static NSString *nivoSanitizeDllOverrides(NSString *raw) {
  if (![raw isKindOfClass:NSString.class] || !raw.length) return @"";
  NSCharacterSet *ws = NSCharacterSet.whitespaceAndNewlineCharacterSet;
  NSCharacterSet *badNameChars = [[NSCharacterSet characterSetWithCharactersInString:
    @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_.-"] invertedSet];
  static NSSet<NSString *> *validModes;
  static const NSUInteger kMaxWineOverrideModes = 2;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    validModes = [NSSet setWithArray:@[@"n", @"b", @"d", @"native", @"builtin", @"disabled"]];
  });

  NSMutableArray<NSString *> *clean = [NSMutableArray array];
  for (NSString *tok in [raw componentsSeparatedByString:@";"]) {
    NSString *t = [tok stringByTrimmingCharactersInSet:ws];
    if (!t.length) continue;
    NSRange eq = [t rangeOfString:@"="];
    if (eq.location == NSNotFound || eq.location == 0) continue;
    NSString *lhs = [t substringToIndex:eq.location];
    NSString *rhs = [[t substringFromIndex:eq.location + 1] stringByTrimmingCharactersInSet:ws];

    NSMutableArray<NSString *> *names = [NSMutableArray array];
    BOOL lhsOk = YES;
    for (NSString *part in [lhs componentsSeparatedByString:@","]) {
      NSString *n = [part stringByTrimmingCharactersInSet:ws];
      if (!n.length) { lhsOk = NO; break; }
      if (![n isEqualToString:@"*"]) {
        NSString *low = n.lowercaseString;
        if ([n hasPrefix:@"-"] || [n hasPrefix:@"."] || [low isEqualToString:kDllSuffix] ||
            [n containsString:@".."] || [n rangeOfCharacterFromSet:badNameChars].location != NSNotFound) {
          lhsOk = NO;
          break;
        }
      }
      [names addObject:n];
    }
    if (!lhsOk || !names.count) continue;

    NSMutableArray<NSString *> *modes = [NSMutableArray array];
    BOOL rhsOk = YES;
    if (rhs.length > 0) {
      for (NSString *mp in [rhs componentsSeparatedByString:@","]) {
        NSString *m = [[mp stringByTrimmingCharactersInSet:ws] lowercaseString];
        if (!m.length || ![validModes containsObject:m]) { rhsOk = NO; break; }
        if (![modes containsObject:m]) [modes addObject:m];
      }
      if (modes.count > kMaxWineOverrideModes) rhsOk = NO;
    }
    if (!rhsOk) continue;

    NSString *modeStr = [modes componentsJoinedByString:@","];
    [clean addObject:[NSString stringWithFormat:@"%@=%@", [names componentsJoinedByString:@","], modeStr]];
  }
  return [clean componentsJoinedByString:@";"];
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

  // User per-game DLL overrides (e.g. "winhttp=n,b" for BepInEx / Risk of Rain 2 mods)
  NSString *userDlls = nivoSanitizeDllOverrides(profile[@"dll_overrides"]);
  if (userDlls.length) {
    env[@"WINEDLLOVERRIDES"] = nivoMergeDllOverrides(env[@"WINEDLLOVERRIDES"], userDlls);
  }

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
