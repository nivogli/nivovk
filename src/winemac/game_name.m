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
 */

#import <Cocoa/Cocoa.h>
#import <dlfcn.h>
#import <sys/sysctl.h>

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
  if (!line || common.location == NSNotFound) return nil;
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

// Runs while Windows code is still loading its libraries, so it only queues the work: the main queue starts
// to run once Wine has handed the main thread to Cocoa.
__attribute__((constructor)) static void nivovk_game_name_init(void) {
  dispatch_async_f(dispatch_get_main_queue(), NULL, setGameName);
}
