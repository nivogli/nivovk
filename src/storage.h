// NivoVK — Async Storage Manager accounting & symlink-safe cache clearing
// Copyright 2026 Sercan Firat (Nivogli) · SPDX-License-Identifier: Apache-2.0
//
// Included by nivovk_launcher.m (and unit tests). Never follows symlinks during sizing or clearing.

#pragma once
#import <Foundation/Foundation.h>
#include <sys/stat.h>
#include <dirent.h>
#include <unistd.h>

enum {
  kStorageMaxWalkDepth = 16,      // prevents runaway recursion in malformed directory trees
};

// Recursively sums regular file sizes using lstat() so symlinks are never followed or double-counted.
static unsigned long long nivoDirSizeNoSymlinksAtDepth(const char *path, int depth) {
  if (!path || depth > kStorageMaxWalkDepth) return 0;
  struct stat st;
  if (lstat(path, &st) != 0 || !S_ISDIR(st.st_mode)) return 0;
  DIR *d = opendir(path);
  if (!d) return 0;
  unsigned long long total = 0;
  struct dirent *ent;
  while ((ent = readdir(d)) != NULL) {
    if (strcmp(ent->d_name, ".") == 0 || strcmp(ent->d_name, "..") == 0) continue;
    char child[PATH_MAX];
    int n = snprintf(child, sizeof(child), "%s/%s", path, ent->d_name);
    if (n <= 0 || (size_t)n >= sizeof(child)) continue;
    struct stat cst;
    if (lstat(child, &cst) != 0) continue;
    if (S_ISREG(cst.st_mode)) {
      total += (unsigned long long)cst.st_size;
    } else if (S_ISDIR(cst.st_mode)) {
      total += nivoDirSizeNoSymlinksAtDepth(child, depth + 1);
    }
    // Symlinks (S_ISLNK) and special files are deliberately skipped.
  }
  closedir(d);
  return total;
}

static unsigned long long nivoDirSizeNoSymlinks(NSString *dir) {
  if (!dir.length) return 0;
  return nivoDirSizeNoSymlinksAtDepth(dir.fileSystemRepresentation, 0);
}

// Verifies `path` is a real directory (not a symlink) strictly equal to or inside one of `allowedRoots`.
static BOOL nivoPathAllowedForClear(NSString *path, NSArray<NSString *> *allowedRoots) {
  if (!path.length || !allowedRoots.count) return NO;
  struct stat st;
  if (lstat(path.fileSystemRepresentation, &st) != 0 || !S_ISDIR(st.st_mode)) return NO;
  NSString *real = path.stringByResolvingSymlinksInPath;
  for (NSString *root in allowedRoots) {
    if (!root.length) continue;
    NSString *rReal = root.stringByResolvingSymlinksInPath;
    NSString *prefix = [rReal hasSuffix:@"/"] ? rReal : [rReal stringByAppendingString:@"/"];
    if ([real isEqualToString:rReal] || [real hasPrefix:prefix]) return YES;
  }
  return NO;
}

// Recursively deletes contents of `dir` without following symlinks (unlinks symlinks themselves, never targets).
static BOOL nivoClearDirContentsRecursive(const char *dir, int depth) {
  if (!dir || depth > kStorageMaxWalkDepth) return NO;
  struct stat st;
  if (lstat(dir, &st) != 0 || !S_ISDIR(st.st_mode)) return NO;
  DIR *d = opendir(dir);
  if (!d) return NO;
  BOOL allOk = YES;
  struct dirent *ent;
  while ((ent = readdir(d)) != NULL) {
    if (strcmp(ent->d_name, ".") == 0 || strcmp(ent->d_name, "..") == 0) continue;
    char child[PATH_MAX];
    int n = snprintf(child, sizeof(child), "%s/%s", dir, ent->d_name);
    if (n <= 0 || (size_t)n >= sizeof(child)) { allOk = NO; continue; }
    struct stat cst;
    if (lstat(child, &cst) != 0) continue;
    if (S_ISDIR(cst.st_mode)) {
      if (!nivoClearDirContentsRecursive(child, depth + 1)) allOk = NO;
      if (rmdir(child) != 0) allOk = NO;
    } else {
      // Regular file or symlink: unlink removes only the link itself, never its target.
      if (unlink(child) != 0) allOk = NO;
    }
  }
  closedir(d);
  return allOk;
}

// Clears the contents of a NivoVK-owned cache directory safely. Refuses if `wineRunning` is YES.
static BOOL nivoSafeClearCacheDir(NSString *dir, NSArray<NSString *> *allowedRoots, BOOL wineRunning, NSString * __autoreleasing *outErr) {
  if (wineRunning) {
    if (outErr) *outErr = @"Quit Steam and all running games before clearing caches.";
    return NO;
  }
  if (!nivoPathAllowedForClear(dir, allowedRoots)) {
    if (outErr) *outErr = @"Refused to clear: path is missing, a symlink, or outside NivoVK's cache folders.";
    return NO;
  }
  BOOL ok = nivoClearDirContentsRecursive(dir.fileSystemRepresentation, 0);
  if (!ok && outErr) *outErr = @"Some cache files could not be removed.";
  return ok;
}

static NSString *nivoFormatByteSize(unsigned long long bytes) {
  return [NSByteCountFormatter stringFromByteCount:(long long)bytes countStyle:NSByteCountFormatterCountStyleFile];
}

// Enumerates NivoVK's main prefix (default or external APFS path) and any additional bottles under <support>/bottles/<8-hex>.
static NSArray<NSDictionary *> *nivoStorageBottlesWithMain(NSString *supportDir, NSString *mainPrefixOverride, BOOL mainMissing) {
  NSMutableArray<NSDictionary *> *out = [NSMutableArray array];
  NSFileManager *fm = NSFileManager.defaultManager;
  NSString *mainPrefix = mainPrefixOverride.length ? mainPrefixOverride : [supportDir stringByAppendingPathComponent:@"prefix"];
  struct stat st;
  if (mainMissing) {
    [out addObject:@{
      @"id": @"main",
      @"name": @"Main Prefix (Drive not connected)",
      @"path": mainPrefix,
      @"bytes": @0,
      @"missing": @YES,
    }];
  } else if (lstat(mainPrefix.fileSystemRepresentation, &st) == 0 && S_ISDIR(st.st_mode)) {
    [out addObject:@{
      @"id": @"main",
      @"name": @"Main Prefix",
      @"path": mainPrefix,
      @"bytes": @(nivoDirSizeNoSymlinks(mainPrefix)),
    }];
  }
  NSString *bottlesDir = [supportDir stringByAppendingPathComponent:@"bottles"];
  if (lstat(bottlesDir.fileSystemRepresentation, &st) == 0 && S_ISDIR(st.st_mode)) {
    NSCharacterSet *nonHex = [NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdef"].invertedSet;
    for (NSString *b in [fm contentsOfDirectoryAtPath:bottlesDir error:nil] ?: @[]) {
      if (b.length != 8 || [b rangeOfCharacterFromSet:nonHex].location != NSNotFound) continue;
      NSString *p = [bottlesDir stringByAppendingPathComponent:b];
      if (lstat(p.fileSystemRepresentation, &st) != 0 || !S_ISDIR(st.st_mode)) continue;
      NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:[p stringByAppendingPathComponent:@".nivovk-bottle.plist"]];
      NSString *name = [info[@"name"] isKindOfClass:NSString.class] && [info[@"name"] length] ? info[@"name"] : b;
      [out addObject:@{
        @"id": b,
        @"name": name,
        @"path": p,
        @"bytes": @(nivoDirSizeNoSymlinks(p)),
      }];
    }
  }
  return out;
}
