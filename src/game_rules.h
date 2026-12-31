// NivoVK — Declarative game rules (instead redirect, anti-cheat, DLL/INI overrides) & Compat helpers
// Copyright 2026 Sercan Firat (Nivogli) · SPDX-License-Identifier: Apache-2.0
//
// Included by nivovk_launcher.m (and unit tests). Clean-room rules based on public Wine/Proton knowledge.

#pragma once
#import <Foundation/Foundation.h>

enum {
  kAntiCheatMaxDepth = 2,       // max directory depth scanned inside a game folder
  kAntiCheatMaxEntries = 512,   // max filesystem entries inspected per anti-cheat scan
  kMaxCpuCoreCap = 16,          // highest configurable logical core cap in UI
  kMinFpsLimit = 15,            // lowest sane FPS cap accepted
  kMaxFpsLimit = 360,           // highest sane FPS cap accepted
};

typedef NS_ENUM(NSInteger, NivoAntiCheatState) {
  NivoAntiCheatNone = 0,
  NivoAntiCheatOfflinePossible = 1,  // kernel anti-cheat present, but game can run offline via instead redirect
  NivoAntiCheatBlocked = 2,          // kernel anti-cheat required; online/launch likely blocked
};

typedef struct {
  const char *steamAppId;      // NULL if matched by exeName only
  const char *exeName;         // lowercase basename, or NULL
  const char *insteadTo;       // relative path from game dir to direct executable, or NULL
  BOOL offlineOnly;            // YES when skipping anti-cheat wrapper (offline single-player only)
  BOOL antiCheatBlocked;       // YES when online-only kernel anti-cheat blocks play
  const char *dllOverrides;    // Wine WINEDLLOVERRIDES fragment, e.g. "gameoverlayrenderer64=d", or NULL
  const char *extraEnv;        // semicolon-separated KEY=VAL pairs, or NULL
  int recommendedCores;        // 0 = no recommendation
  const char *note;            // short plain-English explanation shown in UI, or NULL
} NivoGameRule;

static const NivoGameRule kNivoGameRules[] = {
  // Games with kernel anti-cheat that support direct offline single-player launch
  { "1245620", "start_protected_game.exe", "Game/eldenring.exe", YES, NO, NULL, NULL, 0,
    "Starts Elden Ring directly without Easy Anti-Cheat (offline single-player only)." },
  { "2622380", "start_protected_game.exe", "Game/nightreign.exe", YES, NO, NULL, NULL, 0,
    "Starts Elden Ring Nightreign directly without Easy Anti-Cheat (offline only)." },
  { "1888160", "start_protected_game.exe", "Game/armoredcore6.exe", YES, NO, NULL, NULL, 0,
    "Starts Armored Core VI directly without Easy Anti-Cheat (offline single-player only)." },
  { "3240220", "gta5_enhanced_be.exe", "GTA5_Enhanced.exe", YES, NO, NULL, NULL, 0,
    "Starts GTA V Enhanced directly without BattlEye (story mode / offline only)." },

  // Games with sluggish or Wine-unfriendly pre-launchers
  { "1086940", "larilauncher.exe", "bin/bg3_dx11.exe", NO, NO, NULL, NULL, 0,
    "Skips Larian Launcher and starts Baldur's Gate 3 directly." },
  { "292030",  "redprelauncher.exe", "bin/x64/witcher3.exe", NO, NO, NULL, NULL, 0,
    "Skips REDprelauncher and starts The Witcher 3 directly." },
  { "1091500", "redprelauncher.exe", "bin/x64/Cyberpunk2077.exe", NO, NO, NULL, NULL, 0,
    "Skips REDprelauncher and starts Cyberpunk 2077 directly." },
  { "990080",  "hogwartslegacy.exe", "Phoenix/Binaries/Win64/HogwartsLegacy.exe", NO, NO, NULL, NULL, 0,
    "Starts Hogwarts Legacy's main binary directly." },
  { "489830",  "skyrimselauncher.exe", "SkyrimSE.exe", NO, NO, NULL, NULL, 0,
    "Skips Skyrim SE Launcher and starts the game directly." },
  { "261550",  "taleworlds.mountandblade.launcher.exe", "bin/Win64_Shipping_Client/Bannerlord.exe", NO, NO, NULL, NULL, 0,
    "Skips the Bannerlord launcher and starts the game directly." },

  // Known DLL / overlay compatibility fixes
  { "2322010", NULL, NULL, NO, NO, "gameoverlayrenderer64=d;gameoverlayrenderer=d", "SteamDeck=1", 0,
    "Disables Steam overlay (prevents DX12 crash) and enables Steam Deck PlayStation SDK path." },
  { "3393110", NULL, NULL, NO, NO, "gameoverlayrenderer64=d;gameoverlayrenderer=d", NULL, 0,
    "Disables Steam overlay to prevent startup crash." },
  { "2012840", NULL, NULL, NO, NO, "gameoverlayrenderer64=d", "RTX_SPARSE_RENDERING_ENABLE=0", 0,
    "Disables Steam overlay and sparse rendering glitches." },

  // Online-only kernel anti-cheat titles
  { "1097150", NULL, NULL, NO, YES, NULL, NULL, 0,
    "Requires Windows kernel Easy Anti-Cheat; online play is blocked on macOS." },
  { "2073850", NULL, NULL, NO, YES, NULL, NULL, 0,
    "Requires Windows kernel Easy Anti-Cheat; launch/online play is blocked on macOS." },
  { "2290180", NULL, NULL, NO, YES, NULL, NULL, 0,
    "Requires Windows kernel BattlEye; launch/online play is blocked on macOS." },
  { "2943650", NULL, NULL, NO, YES, NULL, NULL, 0,
    "Requires Windows kernel anti-cheat; launch/online play is blocked on macOS." },
};

static const NivoGameRule *nivoFindGameRule(NSString *appid, NSString *exePath) {
  NSString *exeLow = exePath.lastPathComponent.lowercaseString;
  const size_t count = sizeof(kNivoGameRules) / sizeof(kNivoGameRules[0]);
  if (appid.length > 0) {
    for (size_t i = 0; i < count; i++) {
      if (kNivoGameRules[i].steamAppId && [appid isEqualToString:@(kNivoGameRules[i].steamAppId)]) {
        return &kNivoGameRules[i];
      }
    }
  }
  if (exeLow.length > 0) {
    for (size_t i = 0; i < count; i++) {
      if (kNivoGameRules[i].exeName && [exeLow isEqualToString:@(kNivoGameRules[i].exeName)]) {
        return &kNivoGameRules[i];
      }
    }
  }
  return NULL;
}

// Resolves a rule's `insteadTo` target inside `gameDir`, rejecting symlinks or path traversal outside `gameDir`.
static NSString *nivoResolveInsteadTarget(NSString *gameDir, const NivoGameRule *rule) {
  if (!gameDir.length || !rule || !rule->insteadTo) return nil;
  NSString *rel = @(rule->insteadTo);
  if ([rel hasPrefix:@"/"] || [rel containsString:@".."] || [rel containsString:@"\\"]) return nil;
  NSString *rootReal = gameDir.stringByResolvingSymlinksInPath;
  NSString *cand = [rootReal stringByAppendingPathComponent:rel];
  NSFileManager *fm = NSFileManager.defaultManager;
  if (![fm isReadableFileAtPath:cand]) return nil;
  NSString *candReal = cand.stringByResolvingSymlinksInPath;
  NSString *prefix = [rootReal hasSuffix:@"/"] ? rootReal : [rootReal stringByAppendingString:@"/"];
  if (![candReal hasPrefix:prefix]) return nil;
  return candReal;
}

// Bounded read-only scan of `gameDir` for common kernel anti-cheat markers.
static NivoAntiCheatState nivoDetectAntiCheat(NSString *gameDir, NSString *appid, NSString *exePath) {
  const NivoGameRule *rule = nivoFindGameRule(appid, exePath);
  if (rule) {
    if (rule->antiCheatBlocked) return NivoAntiCheatBlocked;
    if (rule->offlineOnly) return NivoAntiCheatOfflinePossible;
  }
  if (!gameDir.length) return NivoAntiCheatNone;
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
      return NivoAntiCheatBlocked;
    }
  }
  return NivoAntiCheatNone;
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

// Applies per-game rule overrides & compat controls (FPS cap, CPU topology, resolution/window mode) to `env`.
static void nivoApplyCompatAndRuleEnv(NSMutableDictionary<NSString *, NSString *> *env,
                                      NSDictionary *profile,
                                      const NivoGameRule *rule) {
  if (!env) return;

  // Game rule DLL overrides and extra env
  if (rule) {
    if (rule->dllOverrides) {
      env[@"WINEDLLOVERRIDES"] = nivoMergeDllOverrides(env[@"WINEDLLOVERRIDES"], @(rule->dllOverrides));
    }
    if (rule->extraEnv) {
      for (NSString *pair in [@(rule->extraEnv) componentsSeparatedByString:@";"]) {
        NSRange eq = [pair rangeOfString:@"="];
        if (eq.location == NSNotFound || eq.location == 0) continue;
        NSString *k = [pair substringToIndex:eq.location];
        NSString *v = [pair substringFromIndex:eq.location + 1];
        if (!env[k]) env[k] = v;
      }
    }
  }

  if (!profile) return;

  // FPS cap
  NSInteger fps = [profile[@"fps_limit"] integerValue];
  if (fps >= kMinFpsLimit && fps <= kMaxFpsLimit) {
    NSString *fpsStr = @(fps).stringValue;
    env[@"DXVK_FRAME_RATE"] = fpsStr;
    env[@"VKD3D_FRAME_RATE"] = fpsStr;
    env[@"MESA_KK_FPS_LIMIT"] = fpsStr;
  }

  // Processor core cap
  NSInteger cores = [profile[@"cpu_cores"] integerValue];
  NSString *topo = nivoCpuTopologyString(cores);
  if (topo) env[@"WINE_CPU_TOPOLOGY"] = topo;

  // Window mode & resolution
  NSString *wmode = [profile[@"window_mode"] isKindOfClass:NSString.class] ? profile[@"window_mode"] : @"game";
  NSString *res = [profile[@"resolution"] isKindOfClass:NSString.class] ? profile[@"resolution"] : @"";
  if ([wmode isEqualToString:@"windowed"]) {
    env[@"NIVOVK_WINDOW_MODE"] = @"windowed";
    env[@"WINE_VIRTUAL_DESKTOP"] = nivoIsValidResolution(res) ? res : @"1280x720";
  } else if ([wmode isEqualToString:@"fullscreen"]) {
    env[@"NIVOVK_WINDOW_MODE"] = @"fullscreen";
    if (nivoIsValidResolution(res)) env[@"NIVOVK_RESOLUTION"] = res;
  } else if (nivoIsValidResolution(res)) {
    env[@"NIVOVK_RESOLUTION"] = res;
  }
}

// Safely patches a single key=value line in an INI file inside `allowedRoot` (never touches Steam game dirs).
__attribute__((unused)) static BOOL nivoPatchIniFileSafely(NSString *iniPath, NSString *allowedRoot, NSString *findLine, NSString *replaceLine) {
  if (!iniPath.length || !allowedRoot.length || !findLine.length || !replaceLine.length) return NO;
  NSString *rootReal = allowedRoot.stringByResolvingSymlinksInPath;
  NSString *fileReal = iniPath.stringByResolvingSymlinksInPath;
  NSString *prefix = [rootReal hasSuffix:@"/"] ? rootReal : [rootReal stringByAppendingString:@"/"];
  if (![fileReal hasPrefix:prefix]) return NO;
  NSError *err = nil;
  NSString *text = [NSString stringWithContentsOfFile:fileReal encoding:NSUTF8StringEncoding error:&err];
  if (!text || ![text containsString:findLine]) return NO;
  NSString *updated = [text stringByReplacingOccurrencesOfString:findLine withString:replaceLine];
  if ([updated isEqualToString:text]) return NO;
  return [updated writeToFile:fileReal atomically:YES encoding:NSUTF8StringEncoding error:nil];
}
