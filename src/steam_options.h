// Per-game Steam options: start Steam in the background, and Steam's overlay on or off.
// Copyright 2027 Sercan Firat (Nivogli) · SPDX-License-Identifier: Apache-2.0
//
// The overlay is Steam's own per-game setting, apps/<id>/OverlayAppEnable in userdata/<account>/config/localconfig.vdf
// (missing = on; not the longer list of games under Software/Valve/Steam/apps). Steam keeps that file in memory and
// writes it when it closes, so change it only while Steam is closed.

#pragma once
#import <Foundation/Foundation.h>

// Finds `path` (section names, outermost first) in VDF text. Returns the range of the value when the last name is a key
// with a value, or the empty range right behind the "{" when it is a section. NSNotFound when it isn't there or the
// text is broken. Names are compared without case, as Steam does.
static NSRange nivoVdfFind(NSString *s, NSArray<NSString *> *path) {
  NSRange none = NSMakeRange(NSNotFound, 0), found = none;
  NSUInteger n = s.length, depth = 0, matched = 0;   // matched: how many of the open sections are on the path
  NSString *name = nil;
  for (NSUInteger i = 0; i < n; i++) {
    unichar c = [s characterAtIndex:i];
    if (c == '"') {
      NSUInteger from = ++i;
      while (i < n && [s characterAtIndex:i] != '"') i += [s characterAtIndex:i] == '\\' ? 2 : 1;
      if (i >= n) return none;
      NSRange r = NSMakeRange(from, i - from);
      if (!name) { name = [s substringWithRange:r]; continue; }
      if (found.location == NSNotFound && matched == depth && depth + 1 == path.count && [name caseInsensitiveCompare:path[depth]] == NSOrderedSame) found = r;
      name = nil;
    } else if (c == '{') {
      if (!name) return none;
      if (matched == depth && depth < path.count && [name caseInsensitiveCompare:path[depth]] == NSOrderedSame) {
        matched++;
        if (found.location == NSNotFound && matched == path.count) found = NSMakeRange(i + 1, 0);
      }
      depth++;
      name = nil;
    } else if (c == '}') {
      if (!depth || name) return none;
      depth--;
      matched = MIN(matched, depth);
    } else if (c == '/' && i + 1 < n && [s characterAtIndex:i + 1] == '/') {
      while (i < n && [s characterAtIndex:i] != '\n') i++;
    }
  }
  return depth || name ? none : found;
}

static NSArray<NSString *> *nivoSteamAppsPath(void) { return @[@"UserLocalConfigStore", @"apps"]; }

static BOOL nivoOverlayOnInText(NSString *s, NSString *appid) {
  NSRange r = nivoVdfFind(s, [nivoSteamAppsPath() arrayByAddingObjectsFromArray:@[appid, @"OverlayAppEnable"]]);
  return r.location == NSNotFound || ![[s substringWithRange:r] isEqualToString:@"0"];
}

// The text with the overlay of this game on or off, or nil when the file isn't laid out as expected.
static NSString *nivoTextWithOverlay(NSString *s, NSString *appid, BOOL on) {
  NSArray *apps = nivoSteamAppsPath(), *app = [apps arrayByAddingObject:appid];
  NSString *v = on ? @"1" : @"0";
  NSRange r = nivoVdfFind(s, [app arrayByAddingObject:@"OverlayAppEnable"]);
  if (r.location != NSNotFound) return [s stringByReplacingCharactersInRange:r withString:v];
  NSString *line = [NSString stringWithFormat:@"\n\t\t\t\"OverlayAppEnable\"\t\t\"%@\"", v];
  r = nivoVdfFind(s, app);
  if (r.location != NSNotFound) return [s stringByReplacingCharactersInRange:r withString:line];
  NSString *section = [NSString stringWithFormat:@"\n\t\t\"%@\"\n\t\t{%@\n\t\t}", appid, line];
  r = nivoVdfFind(s, apps);
  if (r.location != NSNotFound) return [s stringByReplacingCharactersInRange:r withString:section];
  r = nivoVdfFind(s, @[apps[0]]);   // no game has a setting of its own yet
  if (r.location == NSNotFound) return nil;
  return [s stringByReplacingCharactersInRange:r withString:[NSString stringWithFormat:@"\n\t\"apps\"\n\t{%@\n\t}", section]];
}

static BOOL nivoIsSteamAppid(NSString *appid) {
  return appid.length && [appid rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"0123456789"].invertedSet].location == NSNotFound;
}

// The settings file of every account that has signed in, newest first.
static NSArray<NSString *> *nivoSteamLocalConfigs(NSString *steamDir) {
  NSFileManager *fm = NSFileManager.defaultManager;
  NSString *users = [steamDir stringByAppendingPathComponent:@"userdata"];
  NSMutableArray *out = [NSMutableArray array];
  for (NSString *u in [fm contentsOfDirectoryAtPath:users error:nil]) {
    NSString *f = [users stringByAppendingPathComponent:[u stringByAppendingPathComponent:@"config/localconfig.vdf"]];
    if ([fm fileExistsAtPath:f]) [out addObject:f];
  }
  return [out sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
    return [[fm attributesOfItemAtPath:b error:nil].fileModificationDate compare:[fm attributesOfItemAtPath:a error:nil].fileModificationDate];
  }];
}

// What Steam has now, for the account used last.
static BOOL nivoSteamOverlayOn(NSString *steamDir, NSString *appid) {
  NSString *f = nivoSteamLocalConfigs(steamDir).firstObject;
  NSString *s = f ? [NSString stringWithContentsOfFile:f encoding:NSUTF8StringEncoding error:nil] : nil;
  return !s || nivoOverlayOnInText(s, appid);
}

// The choice made in NivoVK, or nil: then Steam's own setting is left alone.
static NSNumber *nivoOverlayChoice(NSDictionary *profile) {
  return [profile[@"steam_overlay"] isKindOfClass:NSNumber.class] ? profile[@"steam_overlay"] : nil;
}

static BOOL nivoStartsSteamInBackground(NSDictionary *profile) {
  return ![profile[@"steam_background"] isKindOfClass:NSNumber.class] || [profile[@"steam_background"] boolValue];
}

static BOOL nivoSteamOverlayNeedsChange(NSString *steamDir, NSString *appid, NSDictionary *profile) {
  NSNumber *want = nivoOverlayChoice(profile);
  if (!want || !nivoIsSteamAppid(appid)) return NO;
  for (NSString *f in nivoSteamLocalConfigs(steamDir)) {
    NSString *s = [NSString stringWithContentsOfFile:f encoding:NSUTF8StringEncoding error:nil];
    if (s && nivoOverlayOnInText(s, appid) != want.boolValue && nivoTextWithOverlay(s, appid, want.boolValue)) return YES;
  }
  return NO;
}

// Only while Steam is closed. Returns NO when a file could not be changed; the game can start anyway.
static BOOL nivoApplySteamOverlay(NSString *steamDir, NSString *appid, NSDictionary *profile) {
  NSNumber *want = nivoOverlayChoice(profile);
  if (!want || !nivoIsSteamAppid(appid)) return YES;
  BOOL ok = YES;
  for (NSString *f in nivoSteamLocalConfigs(steamDir)) {
    NSString *s = [NSString stringWithContentsOfFile:f encoding:NSUTF8StringEncoding error:nil];
    if (s && nivoOverlayOnInText(s, appid) == want.boolValue) continue;
    NSString *t = s ? nivoTextWithOverlay(s, appid, want.boolValue) : nil;
    if (!t || nivoOverlayOnInText(t, appid) != want.boolValue) { ok = NO; continue; }
    NSString *bak = [f stringByAppendingString:@".nivovk.bak"];   // the file as it was before NivoVK's first change
    if (![NSFileManager.defaultManager fileExistsAtPath:bak]) [NSFileManager.defaultManager copyItemAtPath:f toPath:bak error:nil];
    if (![t writeToFile:f atomically:YES encoding:NSUTF8StringEncoding error:nil]) ok = NO;
  }
  return ok;
}

// Without a saved sign-in Steam has to show its sign-in window. `reg` is the prefix's user.reg.
static BOOL nivoSteamSignsInByItself(NSString *reg) {
  NSRange h = reg ? [reg rangeOfString:@"\n[Software\\\\Valve\\\\Steam]"] : NSMakeRange(NSNotFound, 0);
  if (h.location == NSNotFound) return NO;
  NSUInteger from = NSMaxRange(h);
  NSRange next = [reg rangeOfString:@"\n[" options:0 range:NSMakeRange(from, reg.length - from)];
  NSRange in = NSMakeRange(from, (next.location == NSNotFound ? reg.length : next.location) - from);
  return [reg rangeOfString:@"\n\"AutoLoginUser\"=\"[^\"]+\"" options:NSRegularExpressionSearch range:in].location != NSNotFound;
}
