/*
 * NivoVK: show the game's name in macOS instead of Wine's
 * Copyright 2026 Sercan Firat (Nivogli) · SPDX-License-Identifier: Apache-2.0
 *
 * Every Wine program runs from the same wine.app, so the Dock, the menu bar and the app switcher call all of
 * them "Mach9". This library takes the place of winemac.so in NivoVK's copy of Wine and passes everything on to
 * the original, kept beside it as winemac-mach9.so (it has to stay in that folder to find Wine's other files).
 * A program in a Steam game's folder gets the game's name, from the list that the launcher keeps beside this
 * library. Steam's SteamAppId variable is no help: Wine passes it to Windows code only, getenv doesn't see it.
 * Other programs keep Wine's name.
 *
 * It gives every game its own folder for Metal's compiled shaders. Metal otherwise keeps them per bundle identifier,
 * so all games share files that hold 1 GiB each. Once those are full, a game's shaders are compiled again at a later
 * start. The folder has to be set before the process opens its first Metal device, and Wine loads this library before any graphics.
 *
 * It also turns Metal's FPS counter on in games that a store app starts. The store app would show the counter too if it
 * had MTL_HUD_ENABLED itself, so the launcher gives it NIVOVK_HUD, which only means something here.
 */

#import <Cocoa/Cocoa.h>
#import <dlfcn.h>
#import <sys/sysctl.h>
#import <limits.h>
#import <unistd.h>

#include "../store_apps.h"

// The launcher looks for this text to recognise the library, whatever its version.
__attribute__((used)) static const char kMarker[] = "nivovk-winemac-game-name";

// The Windows command line, which Wine writes over the process's arguments (the one that ps shows).
static NSString *commandLine(void) {
  int mib[] = {CTL_KERN, KERN_PROCARGS2, getpid()};
  size_t size = 0;
  if (sysctl(mib, 3, NULL, &size, NULL, 0) || size <= sizeof(int)) return nil;
  NSMutableData *data = [NSMutableData dataWithLength:size];
  if (sysctl(mib, 3, data.mutableBytes, &size, NULL, 0) || size <= sizeof(int)) return nil;
  // The argument count, the path of the program file, padding, then the arguments.
  const char *p = (const char *)data.bytes + sizeof(int), *end = (const char *)data.bytes + size;
  while (p < end && *p) p++;
  while (p < end && !*p) p++;
  return p < end ? [[NSString alloc] initWithBytes:p length:strnlen(p, end - p) encoding:NSUTF8StringEncoding] : nil;
}

// "…\\steamapps\\common\\<folder>\\…" gives the folder, which the list turns into the name.
static NSString *gameName(void) {
  Dl_info me;
  if (!dladdr(kMarker, &me) || !me.dli_fname) return nil;
  NSString *list = [@(me.dli_fname).stringByDeletingLastPathComponent stringByAppendingPathComponent:@"nivovk-game-names.plist"];
  NSString *line = [commandLine() stringByReplacingOccurrencesOfString:@"/" withString:@"\\"];
  NSRange common = [line rangeOfString:@"\\steamapps\\common\\" options:NSCaseInsensitiveSearch];
  if (!line) return nil;
  if (common.location == NSNotFound) {
    // A game without Steam: the list has its whole folder, "c:\\gog games\\<folder>\\". The longest match counts.
    NSDictionary *names = [NSDictionary dictionaryWithContentsOfFile:list];
    NSString *best = nil;
    for (NSString *dir in names)
      if ([dir hasSuffix:@"\\"] && dir.length > best.length && [line rangeOfString:dir options:NSCaseInsensitiveSearch].location <= 1) best = dir;
    id own = best ? names[best] : nil;
    return [own isKindOfClass:NSString.class] && [own length] ? own : nil;
  }
  NSArray<NSString *> *rest = [[line substringFromIndex:NSMaxRange(common)] componentsSeparatedByString:@"\\"];
  id name = rest.count > 1 ? [NSDictionary dictionaryWithContentsOfFile:list][rest[0].lowercaseString] : nil;
  return [name isKindOfClass:NSString.class] && [name length] ? name : nil;
}

// The Dock, the app switcher and Activity Monitor use the name in LaunchServices. Changing it needs two
// functions without a public header; WebKit names its helper processes the same way. Without them nothing happens.
static void setLaunchServicesName(NSString *name) {
  void *ls = dlopen("/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/LaunchServices", RTLD_LAZY);
  CFTypeRef (*currentASN)(void) = ls ? dlsym(ls, "_LSGetCurrentApplicationASN") : NULL;
  OSStatus (*setItem)(int, CFTypeRef, CFStringRef, CFTypeRef, CFDictionaryRef *) = ls ? dlsym(ls, "_LSSetApplicationInformationItem") : NULL;
  CFTypeRef asn = currentASN ? currentASN() : NULL;
  if (asn && setItem) setItem(-2 /* this login session */, asn, CFSTR("LSDisplayName"), (__bridge CFStringRef)name, NULL);
}

static void setGameName(void *unused) {
  @autoreleasepool {
    NSString *name = gameName();
    if (!name) return;
    // The menu bar title and "Hide …" / "Quit …" come from the bundle's own entries.
    NSDictionary *info = NSBundle.mainBundle.infoDictionary;
    if ([info isKindOfClass:NSMutableDictionary.class]) {
      ((NSMutableDictionary *)info)[@"CFBundleName"] = name;
      ((NSMutableDictionary *)info)[@"CFBundleDisplayName"] = name;
    }
    setLaunchServicesName(name);
    // Cocoa writes the bundle's name again when it finishes starting or the app comes to the front.
    for (NSNotificationName when in @[NSApplicationDidFinishLaunchingNotification, NSApplicationDidBecomeActiveNotification])
      [NSNotificationCenter.defaultCenter addObserverForName:when object:nil queue:nil
                                                  usingBlock:^(NSNotification *n) { setLaunchServicesName(name); }];
  }
}

// "C:\\Games\\Foo\\foo.exe -arg" gives "foo.exe-<hash of the path>": many games call their program the same.
static NSString *cacheName(NSString *line) {
  NSRange exe = [line rangeOfString:@".exe" options:NSCaseInsensitiveSearch];
  if (exe.location == NSNotFound) return nil;
  NSString *path = [[[line substringToIndex:NSMaxRange(exe)] stringByReplacingOccurrencesOfString:@"/" withString:@"\\"]
    stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"\" "]].lowercaseString;
  NSString *name = [path componentsSeparatedByString:@"\\"].lastObject;
  if (name.length <= 4 || name.length > 100) return nil;
  uint32_t hash = 2166136261u;   // FNV-1a
  for (const char *c = path.UTF8String; c && *c; c++) hash = (hash ^ (uint8_t)*c) * 16777619u;
  return [name stringByAppendingFormat:@"-%08x", hash];
}

// NivoVK turns ray tracing off for whatever Steam and the store apps start. These games don't start without it.
static BOOL needsRayTracing(NSString *line) {
  return [line rangeOfString:@"\\doomthedarkages.exe" options:NSCaseInsensitiveSearch].location != NSNotFound;
}

static void setShaderCache(NSString *line) {
  NSString *name = cacheName(line);
  char base[PATH_MAX];
  size_t n = confstr(_CS_DARWIN_USER_CACHE_DIR, base, sizeof(base));
  if (!name || !n || n > sizeof(base)) return;
  // No public header has this function. DXMT calls it for its own games. Without it nothing changes.
  void *metal = dlopen("/System/Library/Frameworks/Metal.framework/Metal", RTLD_LAZY);
  void (*setPath)(NSString *) = metal ? dlsym(metal, "MTLSetShaderCachePath") : NULL;
  NSString *dir = [@(base) stringByAppendingPathComponent:[@"io.nivovk.shaders" stringByAppendingPathComponent:name]];
  if (setPath && [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil])
    setPath(dir);
}

static BOOL isSteamProcess(NSString *line) {
  NSString *low = [line stringByReplacingOccurrencesOfString:@"/" withString:@"\\"].lowercaseString;
  for (NSString *exe in @[@"\\steam.exe", @"\\steamwebhelper.exe", @"\\steamservice.exe", @"\\gameoverlayui.exe"]) {
    NSRange r = [low rangeOfString:exe];
    if (r.location != NSNotFound) {
      NSUInteger after = NSMaxRange(r);
      if (after >= low.length) return YES;
      unichar c = [low characterAtIndex:after];
      if (c == ' ' || c == '"' || c == '\t') return YES;
    }
  }
  return NO;
}

// Runs while Windows code is still loading its libraries, so it only queues the work: the main queue starts
// to run once Wine has handed the main thread to Cocoa.
__attribute__((constructor)) static void nivovk_game_name_init(void) {
  @autoreleasepool {
    NSString *line = commandLine();
    if (line && !nivo_is_store_app(line.UTF8String) &&
        [line rangeOfString:@":\\windows\\" options:NSCaseInsensitiveSearch].location == NSNotFound) {
      const char *hud = getenv("NIVOVK_HUD");
      if (hud && *hud) {
        setenv("MTL_HUD_ENABLED", "1", 1);
        if (!strcmp(hud, "slim")) setenv("MTL_HUD_ELEMENTS", "fps", 1);
      }
      if (!isSteamProcess(line)) {
        const char *mg = getenv("NIVOVK_MEM_GUARD");
        if (mg && *mg && strcmp(mg, "0") != 0 && !getenv("MESA_KK_MEM_GUARD"))
          setenv("MESA_KK_MEM_GUARD", mg, 1);
        const char *vram = getenv("NIVOVK_VRAM_BUDGET_MB");
        if (vram && *vram && strcmp(vram, "0") != 0 && !getenv("MESA_KK_VRAM_BUDGET_MB"))
          setenv("MESA_KK_VRAM_BUDGET_MB", vram, 1);
        const char *vheap = getenv("NIVOVK_VRAM_REPORT_HEAP");
        if (vheap && *vheap && !getenv("MESA_KK_VRAM_REPORT_HEAP"))
          setenv("MESA_KK_VRAM_REPORT_HEAP", vheap, 1);
        const char *mstat = getenv("NIVOVK_MEM_STATUS");
        if (mstat && *mstat && !getenv("MESA_KK_MEM_STATUS"))
          setenv("MESA_KK_MEM_STATUS", mstat, 1);
      }
      setShaderCache(line);
      if (needsRayTracing(line)) unsetenv("MESA_KK_RT");   // the driver is loaded later
    }
  }
  dispatch_async_f(dispatch_get_main_queue(), NULL, setGameName);
}
