// NivoVK — External/multiple Steam libraries & Play-from-Folder (no-copy) scanner
// Copyright 2026 Sercan Firat (Nivogli) · SPDX-License-Identifier: Apache-2.0
//
// Included by nivovk_launcher.m (and unit tests). Never modifies external game or CrossOver folders.

#pragma once
#import <Foundation/Foundation.h>

static NSString *const kExtraSteamLibsKey = @"extra_steam_libraries";

// Normalizes a user-chosen Steam library path so it points to the parent of `steamapps`.
static NSString *nivoNormalizeSteamLibraryRoot(NSString *path) {
  if (!path.length) return nil;
  NSString *p = path.stringByStandardizingPath;
  while (p.length > 1 && [p hasSuffix:@"/"]) p = [p substringToIndex:p.length - 1];
  if ([p.lastPathComponent.lowercaseString isEqualToString:@"steamapps"]) {
    p = p.stringByDeletingLastPathComponent;
  }
  return p.length ? p : nil;
}

static BOOL nivoSteamLibraryIsMounted(NSString *libRoot) {
  if (!libRoot.length) return NO;
  BOOL isDir = NO;
  NSString *sa = [libRoot stringByAppendingPathComponent:@"steamapps"];
  return [NSFileManager.defaultManager fileExistsAtPath:sa isDirectory:&isDir] && isDir;
}

static NSArray<NSString *> *nivoExtraSteamLibraries(NSDictionary *cfg) {
  NSArray *raw = [cfg[kExtraSteamLibsKey] isKindOfClass:NSArray.class] ? cfg[kExtraSteamLibsKey] : @[];
  NSMutableOrderedSet<NSString *> *out = [NSMutableOrderedSet orderedSet];
  for (id item in raw) {
    if (![item isKindOfClass:NSString.class]) continue;
    NSString *norm = nivoNormalizeSteamLibraryRoot((NSString *)item);
    if (norm.length) [out addObject:norm];
  }
  return out.array;
}

static BOOL nivoAddExtraSteamLibrary(NSMutableDictionary *cfg, NSString *path, NSString * __autoreleasing *outErr) {
  NSString *norm = nivoNormalizeSteamLibraryRoot(path);
  if (!norm.length) {
    if (outErr) *outErr = @"Choose a Steam library folder containing a steamapps directory.";
    return NO;
  }
  if (!nivoSteamLibraryIsMounted(norm)) {
    if (outErr) *outErr = @"This folder does not contain a steamapps directory.";
    return NO;
  }
  NSMutableArray<NSString *> *libs = [nivoExtraSteamLibraries(cfg) mutableCopy];
  if (![libs containsObject:norm]) [libs addObject:norm];
  cfg[kExtraSteamLibsKey] = libs;
  return YES;
}

static void nivoRemoveExtraSteamLibrary(NSMutableDictionary *cfg, NSString *path) {
  NSString *norm = nivoNormalizeSteamLibraryRoot(path);
  if (!norm.length) return;
  NSMutableArray<NSString *> *libs = [nivoExtraSteamLibraries(cfg) mutableCopy];
  [libs removeObject:norm];
  cfg[kExtraSteamLibsKey] = libs;
}

// Read-only discovery of existing Steam libraries on mounted volumes and CrossOver bottles.
__attribute__((unused)) static NSArray<NSString *> *nivoDiscoverExternalSteamLibraries(NSString *excludePrefix) {
  NSMutableOrderedSet<NSString *> *found = [NSMutableOrderedSet orderedSet];
  NSFileManager *fm = NSFileManager.defaultManager;
  NSString *excludeReal = excludePrefix.length ? excludePrefix.stringByResolvingSymlinksInPath : @"";

  // 1. External volumes: /Volumes/<vol>/SteamLibrary or /Volumes/<vol>/Steam
  for (NSString *vol in [fm contentsOfDirectoryAtPath:@"/Volumes" error:nil] ?: @[]) {
    NSString *vpath = [@"/Volumes" stringByAppendingPathComponent:vol];
    for (NSString *sub in @[@"SteamLibrary", @"Steam", @"Games/SteamLibrary"]) {
      NSString *cand = [vpath stringByAppendingPathComponent:sub];
      if (nivoSteamLibraryIsMounted(cand)) [found addObject:cand];
    }
  }

  // 2. CrossOver bottles (read-only)
  NSString *cx = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/CrossOver/Bottles"];
  for (NSString *b in [fm contentsOfDirectoryAtPath:cx error:nil] ?: @[]) {
    NSString *cand = [[cx stringByAppendingPathComponent:b]
                      stringByAppendingPathComponent:@"drive_c/Program Files (x86)/Steam"];
    if (nivoSteamLibraryIsMounted(cand)) {
      NSString *real = cand.stringByResolvingSymlinksInPath;
      if (!excludeReal.length || ![real hasPrefix:excludeReal]) [found addObject:cand];
    }
  }
  return found.array;
}

// Registers a POSIX Steam library path (as Z:\...) inside Steam's libraryfolders.vdf.
// Caller MUST ensure Steam is stopped before calling this. Creates a .bak backup and writes atomically.
static BOOL nivoRegisterLibraryInSteamVdf(NSString *vdfPath, NSString *posixLibRoot, NSString * __autoreleasing *outErr) {
  if (!vdfPath.length || !posixLibRoot.length) return NO;
  NSFileManager *fm = NSFileManager.defaultManager;
  if (![fm fileExistsAtPath:vdfPath]) {
    if (outErr) *outErr = @"Steam's libraryfolders.vdf was not found. Open Steam once first.";
    return NO;
  }
  NSString *orig = [NSString stringWithContentsOfFile:vdfPath encoding:NSUTF8StringEncoding error:nil];
  if (!orig.length) {
    if (outErr) *outErr = @"Could not read Steam's libraryfolders.vdf.";
    return NO;
  }
  // Reject quotes and control chars to prevent VDF injection.
  if ([posixLibRoot containsString:@"\""] ||
      [posixLibRoot rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound) {
    if (outErr) *outErr = @"Library path contains unsupported characters.";
    return NO;
  }
  NSString *escaped = [posixLibRoot stringByReplacingOccurrencesOfString:@"\\" withString:@"\\\\"];
  NSString *winPath = [@"Z:" stringByAppendingString:[escaped stringByReplacingOccurrencesOfString:@"/" withString:@"\\\\"]];
  NSString *quotedWinPath = [NSString stringWithFormat:@"\"%@\"", winPath];
  if ([orig rangeOfString:quotedWinPath options:NSCaseInsensitiveSearch].location != NSNotFound) {
    return YES; // exact quoted path already registered
  }

  // Find next numeric section index
  NSInteger maxIdx = -1;
  NSRegularExpression *reIdx = [NSRegularExpression regularExpressionWithPattern:@"^\\s*\"([0-9]+)\"\\s*$" options:NSRegularExpressionAnchorsMatchLines error:nil];
  for (NSTextCheckingResult *m in [reIdx matchesInString:orig options:0 range:NSMakeRange(0, orig.length)]) {
    NSInteger idx = [[orig substringWithRange:[m rangeAtIndex:1]] integerValue];
    if (idx > maxIdx) maxIdx = idx;
  }
  NSInteger nextIdx = maxIdx + 1;

  NSRange lastBrace = [orig rangeOfString:@"}" options:NSBackwardsSearch];
  if (lastBrace.location == NSNotFound) {
    if (outErr) *outErr = @"Unexpected libraryfolders.vdf format.";
    return NO;
  }

  // Backup original once before modifying
  NSString *bak = [vdfPath stringByAppendingString:@".nivovk.bak"];
  if (![fm fileExistsAtPath:bak]) [fm copyItemAtPath:vdfPath toPath:bak error:nil];

  NSString *entry = [NSString stringWithFormat:
    @"\t\"%ld\"\n\t{\n\t\t\"path\"\t\t\"%@\"\n\t\t\"label\"\t\t\"\"\n\t\t\"apps\"\n\t\t{\n\t\t}\n\t}\n",
    (long)nextIdx, winPath];
  NSMutableString *updated = [orig mutableCopy];
  [updated insertString:entry atIndex:lastBrace.location];

  NSString *tmp = [vdfPath stringByAppendingString:@".nivovk.tmp"];
  NSError *werr = nil;
  if (![updated writeToFile:tmp atomically:YES encoding:NSUTF8StringEncoding error:&werr]) {
    if (outErr) *outErr = werr.localizedDescription ?: @"Could not write libraryfolders.vdf.";
    return NO;
  }
  NSURL *dstUrl = [NSURL fileURLWithPath:vdfPath];
  NSURL *tmpUrl = [NSURL fileURLWithPath:tmp];
  if (![fm replaceItemAtURL:dstUrl withItemAtURL:tmpUrl backupItemName:nil options:0 resultingItemURL:nil error:&werr]) {
    [fm removeItemAtPath:tmp error:nil];
    if (outErr) *outErr = werr.localizedDescription ?: @"Could not update libraryfolders.vdf.";
    return NO;
  }
  return YES;
}

// --- Play from Folder (No Copy) scanner for CrossOver / external drive_c ---

// Scans a `drive_c` directory for installed Steam games (via appmanifest_*.acf) without copying or modifying anything.
// Returns array of @{name, appid, dir, source_label, is_steam_drm}.
__attribute__((unused)) static NSArray<NSDictionary *> *nivoScanDriveCSteamGames(NSString *driveCPath, NSString *sourceLabel) {
  NSMutableArray<NSDictionary *> *found = [NSMutableArray array];
  if (!driveCPath.length) return found;
  NSFileManager *fm = NSFileManager.defaultManager;
  NSString *sa = [driveCPath stringByAppendingPathComponent:@"Program Files (x86)/Steam/steamapps"];
  for (NSString *f in [fm contentsOfDirectoryAtPath:sa error:nil] ?: @[]) {
    if (![f hasPrefix:@"appmanifest_"] || ![f hasSuffix:@".acf"]) continue;
    NSString *txt = [NSString stringWithContentsOfFile:[sa stringByAppendingPathComponent:f] encoding:NSUTF8StringEncoding error:nil];
    if (!txt) continue;
    NSString *appid = nil, *name = nil, *installdir = nil;
    for (NSString *line in [txt componentsSeparatedByString:@"\n"]) {
      NSString *tr = [line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
      NSArray *parts = [tr componentsSeparatedByString:@"\""];
      if (parts.count < 4) continue;
      if ([tr hasPrefix:@"\"appid\""]) appid = parts[3];
      else if ([tr hasPrefix:@"\"name\""]) name = parts[3];
      else if ([tr hasPrefix:@"\"installdir\""]) installdir = parts[3];
    }
    if (!appid.length || !name.length || !installdir.length || [appid isEqualToString:@"228980"]) continue;
    if ([installdir containsString:@"/"] || [installdir containsString:@"\\"] ||
        [installdir isEqualToString:@".."] || [installdir isEqualToString:@"."] || [installdir containsString:@".."]) continue;
    NSString *gdir = [[sa stringByAppendingPathComponent:@"common"] stringByAppendingPathComponent:installdir];
    NSDictionary *at = [fm attributesOfItemAtPath:gdir error:nil];
    if (!at || ![at[NSFileType] isEqualToString:NSFileTypeDirectory]) continue;
    [found addObject:@{
      @"appid": appid,
      @"name": name,
      @"dir": gdir,
      @"source_label": sourceLabel ?: @"External folder",
    }];
  }
  [found sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
    return [a[@"name"] localizedCaseInsensitiveCompare:b[@"name"]];
  }];
  return found;
}
