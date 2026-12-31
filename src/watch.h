// NivoVK — One-shot "Watch the next game", next-launch override, and plain-English failure parser
// Copyright 2026 Sercan Firat (Nivogli) · SPDX-License-Identifier: Apache-2.0
//
// Included by nivovk_launcher.m (and unit tests). No network calls.

#pragma once
#import <Foundation/Foundation.h>

enum {
  kWatchHeaderPeekBytes = 512,          // bytes peeked from log head to detect "Watched: yes"
  kFailureScanTailBytes = 64 * 1024,    // max tail bytes scanned when summarizing a launch failure
  kFailureDetailMaxChars = 220,         // max chars for a single matched diagnostic line
};

static NSString *const kWatchFileName = @"watch_next.plist";
static NSString *const kWatchLogMarker = @"Watched: yes";

static NSString *const kWatchLevelErrors = @"errors";
static NSString *const kWatchLevelImportant = @"important";
static NSString *const kWatchLevelAll = @"all";

static NSString *const kWatchKeyArmed = @"armed";
static NSString *const kWatchKeyWineLevel = @"wine_level";
static NSString *const kWatchKeyGfxDetail = @"graphics_detail";
static NSString *const kWatchKeyMetalHud = @"metal_hud";
static NSString *const kWatchKeyNetLog = @"network_log";

static NSString *const kNextOverrideKey = @"next_launch_override";

static NSString *nivoWatchStatePath(NSString *supportDir) {
  return [supportDir stringByAppendingPathComponent:kWatchFileName];
}

static NSDictionary *nivoDefaultWatchState(void) {
  return @{
    kWatchKeyArmed: @NO,
    kWatchKeyWineLevel: kWatchLevelImportant,
    kWatchKeyGfxDetail: @YES,
    kWatchKeyMetalHud: @YES,
    kWatchKeyNetLog: @NO,
  };
}

static NSDictionary *nivoLoadWatchState(NSString *supportDir) {
  NSDictionary *raw = [NSDictionary dictionaryWithContentsOfFile:nivoWatchStatePath(supportDir)];
  if (![raw isKindOfClass:NSDictionary.class]) return nivoDefaultWatchState();
  NSMutableDictionary *d = [nivoDefaultWatchState() mutableCopy];
  if ([raw[kWatchKeyArmed] isKindOfClass:NSNumber.class]) d[kWatchKeyArmed] = raw[kWatchKeyArmed];
  NSString *lvl = [raw[kWatchKeyWineLevel] isKindOfClass:NSString.class] ? raw[kWatchKeyWineLevel] : nil;
  if ([lvl isEqualToString:kWatchLevelErrors] || [lvl isEqualToString:kWatchLevelImportant] || [lvl isEqualToString:kWatchLevelAll]) {
    d[kWatchKeyWineLevel] = lvl;
  }
  if ([raw[kWatchKeyGfxDetail] isKindOfClass:NSNumber.class]) d[kWatchKeyGfxDetail] = raw[kWatchKeyGfxDetail];
  if ([raw[kWatchKeyMetalHud] isKindOfClass:NSNumber.class]) d[kWatchKeyMetalHud] = raw[kWatchKeyMetalHud];
  if ([raw[kWatchKeyNetLog] isKindOfClass:NSNumber.class]) d[kWatchKeyNetLog] = raw[kWatchKeyNetLog];
  return d;
}

static BOOL nivoSaveWatchState(NSString *supportDir, NSDictionary *state) {
  if (!supportDir.length) return NO;
  [NSFileManager.defaultManager createDirectoryAtPath:supportDir withIntermediateDirectories:YES attributes:nil error:nil];
  NSMutableDictionary *clean = [nivoDefaultWatchState() mutableCopy];
  if ([state[kWatchKeyArmed] isKindOfClass:NSNumber.class]) clean[kWatchKeyArmed] = state[kWatchKeyArmed];
  NSString *lvl = [state[kWatchKeyWineLevel] isKindOfClass:NSString.class] ? state[kWatchKeyWineLevel] : nil;
  if ([lvl isEqualToString:kWatchLevelErrors] || [lvl isEqualToString:kWatchLevelImportant] || [lvl isEqualToString:kWatchLevelAll]) {
    clean[kWatchKeyWineLevel] = lvl;
  }
  if ([state[kWatchKeyGfxDetail] isKindOfClass:NSNumber.class]) clean[kWatchKeyGfxDetail] = state[kWatchKeyGfxDetail];
  if ([state[kWatchKeyMetalHud] isKindOfClass:NSNumber.class]) clean[kWatchKeyMetalHud] = state[kWatchKeyMetalHud];
  if ([state[kWatchKeyNetLog] isKindOfClass:NSNumber.class]) clean[kWatchKeyNetLog] = state[kWatchKeyNetLog];
  return [clean writeToFile:nivoWatchStatePath(supportDir) atomically:YES];
}

static BOOL nivoIsWatchArmed(NSString *supportDir) {
  return [nivoLoadWatchState(supportDir)[kWatchKeyArmed] boolValue];
}

// Peek active Watch options without consuming them (returns nil if not armed or not a game launch).
// Call nivoDisarmWatch() only after the game process has actually launched.
static NSDictionary *nivoPeekWatchOptions(NSString *supportDir, BOOL isGameLaunch) {
  if (!isGameLaunch) return nil;
  NSDictionary *state = nivoLoadWatchState(supportDir);
  return [state[kWatchKeyArmed] boolValue] ? state : nil;
}

// Disarms Watch while preserving the user's chosen level/toggles for the next time they arm it.
static BOOL nivoDisarmWatch(NSString *supportDir) {
  NSMutableDictionary *state = [nivoLoadWatchState(supportDir) mutableCopy];
  if (![state[kWatchKeyArmed] boolValue]) return YES;
  state[kWatchKeyArmed] = @NO;
  return nivoSaveWatchState(supportDir, state);
}

static NSString *nivoWineDebugForWatchLevel(NSString *level) {
  if ([level isEqualToString:kWatchLevelAll]) return @"+relay,+loaddll,+seh";
  if ([level isEqualToString:kWatchLevelErrors]) return @"fixme-all,err+all";
  return @"err+all,warn+loaddll,warn+module,fixme+seh";
}

// Applies Watch options to the launch environment.
// Wine evaluates WINEDEBUG left-to-right, so global Watch channels are prepended before any
// per-exe channels (such as net_log) so per-exe channels are not overridden.
static void nivoApplyWatchEnv(NSMutableDictionary<NSString *, NSString *> *env, NSDictionary *watch) {
  if (!env || !watch) return;
  NSString *globalDebug = nivoWineDebugForWatchLevel(watch[kWatchKeyWineLevel]);
  NSString *existing = env[@"WINEDEBUG"];
  if (existing.length > 0) {
    env[@"WINEDEBUG"] = [NSString stringWithFormat:@"%@,%@", globalDebug, existing];
  } else {
    env[@"WINEDEBUG"] = globalDebug;
  }
  if ([watch[kWatchKeyGfxDetail] boolValue]) {
    env[@"VK_LOADER_DEBUG"] = @"warn,error";
    env[@"DXVK_LOG_LEVEL"] = @"debug";
    env[@"VKD3D_DEBUG"] = @"warn";
    env[@"MESA_KK_MAKO_LOG"] = @"1";
    env[@"NIVOVK_WATCH_GFX"] = @"1";
  }
  if ([watch[kWatchKeyMetalHud] boolValue]) {
    env[@"MTL_HUD_ENABLED"] = @"1";
    [env removeObjectForKey:@"MTL_HUD_ELEMENTS"];
  }
}

// Fast off-main-thread check: reads at most kWatchHeaderPeekBytes to see if a log was a Watched run.
static BOOL nivoLogFileIsWatched(NSString *path) {
  if (!path.length) return NO;
  NSFileHandle *fh = [NSFileHandle fileHandleForReadingAtPath:path];
  if (!fh) return NO;
  NSData *head = [fh readDataOfLength:kWatchHeaderPeekBytes];
  [fh closeFile];
  if (!head.length) return NO;
  NSString *s = [[NSString alloc] initWithData:head encoding:NSUTF8StringEncoding]
             ?: [[NSString alloc] initWithData:head encoding:NSISOLatin1StringEncoding];
  return [s containsString:kWatchLogMarker];
}

// --- One-shot "Only for the next game" override ---

static NSDictionary *nivoPeekNextLaunchOverride(NSDictionary *cfg, NSString *appid) {
  if (!appid.length) return nil;
  NSDictionary *ov = [cfg[kNextOverrideKey] isKindOfClass:NSDictionary.class] ? cfg[kNextOverrideKey] : nil;
  if (!ov) return nil;
  NSString *target = [ov[@"appid"] isKindOfClass:NSString.class] ? ov[@"appid"] : nil;
  if (!target.length || (![target isEqualToString:@"*"] && ![target isEqualToString:appid])) return nil;
  return ov;
}

static NSDictionary *nivoApplyNextLaunchOverride(NSDictionary *profile, NSDictionary *ov) {
  if (!ov) return profile;
  NSMutableDictionary *merged = [profile ?: @{} mutableCopy];
  if ([ov[@"gfx_backend"] isKindOfClass:NSString.class] && [ov[@"gfx_backend"] length]) {
    merged[@"gfx_backend"] = ov[@"gfx_backend"];
  }
  if ([ov[@"driver"] isKindOfClass:NSString.class]) {
    merged[@"driver"] = ov[@"driver"];
  }
  return merged;
}

static void nivoClearNextLaunchOverride(NSMutableDictionary *cfg) {
  [cfg removeObjectForKey:kNextOverrideKey];
}

// --- Plain-English failure parser ---

static NSString *nivoTruncateLine(NSString *s, NSUInteger maxChars) {
  NSString *trimmed = [s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  if (trimmed.length <= maxChars) return trimmed;
  NSRange r = [trimmed rangeOfComposedCharacterSequenceAtIndex:maxChars];
  return [[trimmed substringToIndex:r.location] stringByAppendingString:@"…"];
}

// Scans the tail of a game log and returns @{@"kind": ..., @"summary": ..., @"detail": ...} or nil.
static NSDictionary<NSString *, NSString *> *nivoParseLaunchFailure(NSString *logText) {
  if (!logText.length) return nil;
  NSString *tail = logText;
  if (tail.length > kFailureScanTailBytes) {
    NSUInteger start = tail.length - kFailureScanTailBytes;
    NSRange r = [tail rangeOfComposedCharacterSequenceAtIndex:start];
    tail = [tail substringFromIndex:r.location];
  }

  static NSRegularExpression *reDll, *reUnimpl, *reExcept, *reGpu, *reStatus;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    reDll = [NSRegularExpression regularExpressionWithPattern:
      @"err:module:import_dll\\s+Library\\s+([^\\s(]+\\.dll)\\s+.*not found"
      options:NSRegularExpressionCaseInsensitive error:nil];
    reUnimpl = [NSRegularExpression regularExpressionWithPattern:
      @"unimplemented function\\s+([A-Za-z0-9_.-]+\\.[A-Za-z0-9_@?$]+)"
      options:NSRegularExpressionCaseInsensitive error:nil];
    reExcept = [NSRegularExpression regularExpressionWithPattern:
      @"Unhandled exception:\\s+([^\\r\\n]+)"
      options:NSRegularExpressionCaseInsensitive error:nil];
    reGpu = [NSRegularExpression regularExpressionWithPattern:
      @"(VK_ERROR_DEVICE_LOST|GPU error\\s+[^\\r\\n]*|device lost)"
      options:NSRegularExpressionCaseInsensitive error:nil];
    reStatus = [NSRegularExpression regularExpressionWithPattern:
      @"(0xc0000135|STATUS_DLL_NOT_FOUND|0xc0000005)"
      options:NSRegularExpressionCaseInsensitive error:nil];
  });

  // Search from bottom to top so the fatal failure near exit wins over earlier non-fatal warnings.
  NSArray<NSString *> *lines = [tail componentsSeparatedByString:@"\n"];
  NSDictionary<NSString *, NSString *> *gpuHit = nil;
  NSDictionary<NSString *, NSString *> *exceptHit = nil;
  NSDictionary<NSString *, NSString *> *statusHit = nil;

  for (NSString *line in lines.reverseObjectEnumerator) {
    if (!line.length) continue;
    NSRange full = NSMakeRange(0, line.length);

    NSTextCheckingResult *m = [reDll firstMatchInString:line options:0 range:full];
    if (m && m.numberOfRanges >= 2) {
      NSString *dll = [line substringWithRange:[m rangeAtIndex:1]];
      return @{
        @"kind": @"missing_dll",
        @"summary": [NSString stringWithFormat:@"Missing Windows library (%@). Open Logs → See what it needs to check for a redistributable installer.", dll],
        @"detail": nivoTruncateLine(line, kFailureDetailMaxChars),
      };
    }

    m = [reUnimpl firstMatchInString:line options:0 range:full];
    if (m && m.numberOfRanges >= 2) {
      NSString *sym = [line substringWithRange:[m rangeAtIndex:1]];
      return @{
        @"kind": @"missing_export",
        @"summary": [NSString stringWithFormat:@"The game called %@, which this Wine version does not implement yet.", sym],
        @"detail": nivoTruncateLine(line, kFailureDetailMaxChars),
      };
    }

    if (!gpuHit && (m = [reGpu firstMatchInString:line options:0 range:full])) {
      gpuHit = @{
        @"kind": @"gpu_reset",
        @"summary": @"The graphics chip stopped responding (GPU reset). Try Standard (MSL) shader compiler or send a report.",
        @"detail": nivoTruncateLine(line, kFailureDetailMaxChars),
      };
    }

    if (!exceptHit && (m = [reExcept firstMatchInString:line options:0 range:full]) && m.numberOfRanges >= 2) {
      NSString *why = nivoTruncateLine([line substringWithRange:[m rangeAtIndex:1]], 100);
      exceptHit = @{
        @"kind": @"exception",
        @"summary": [NSString stringWithFormat:@"The game crashed with a Windows exception (%@).", why],
        @"detail": nivoTruncateLine(line, kFailureDetailMaxChars),
      };
    }

    if (!statusHit && (m = [reStatus firstMatchInString:line options:0 range:full])) {
      NSString *code = [[line substringWithRange:[m rangeAtIndex:1]] lowercaseString];
      BOOL isDll = [code containsString:@"135"] || [code containsString:@"dll_not_found"];
      statusHit = @{
        @"kind": isDll ? @"missing_dll" : @"exception",
        @"summary": isDll
          ? @"The game could not start because a required Windows DLL is missing (0xc0000135)."
          : @"The game crashed with a memory access violation (0xc0000005).",
        @"detail": nivoTruncateLine(line, kFailureDetailMaxChars),
      };
    }
  }

  return gpuHit ?: exceptHit ?: statusHit;
}
