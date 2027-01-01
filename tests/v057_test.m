// NivoVK 0.5.7 unit tests: external APFS prefix, per-game DLL overrides, and companion eligibility.
// Copyright 2027 Sercan Firat (Nivogli) · SPDX-License-Identifier: Apache-2.0

#import <Foundation/Foundation.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
#include <sys/stat.h>

#define main nivo_launcher_main
#include "../src/nivovk_launcher.m"
#undef main

static int g_pass = 0;
static char g_cleanup_dir[PATH_MAX] = "";

static void cleanup_test_dir(void) {
  if (g_cleanup_dir[0]) {
    @autoreleasepool {
      [NSFileManager.defaultManager removeItemAtPath:@(g_cleanup_dir) error:nil];
    }
  }
}

#define CHECK(cond, msg) do { \
  if (!(cond)) { fprintf(stderr, "FAIL: %s (line %d)\n", msg, __LINE__); exit(1); } \
  g_pass++; \
} while (0)

static void test_dll_overrides(void) {
  CHECK([nivoSanitizeDllOverrides(@"winhttp=n,b") isEqualToString:@"winhttp=n,b"], "basic BepInEx override");
  CHECK([nivoSanitizeDllOverrides(@"  winhttp = n, b ; *=b ") isEqualToString:@"winhttp=n,b;*=b"], "whitespace + wildcard");
  CHECK([nivoSanitizeDllOverrides(@"a,b=n,b;foo=") isEqualToString:@"a,b=n,b;foo="], "multi-name + disable");
  CHECK([nivoSanitizeDllOverrides(@"badtoken;winhttp=n,b;foo=invalid;bar$1=n") isEqualToString:@"winhttp=n,b"], "malformed tokens dropped");
  CHECK([nivoSanitizeDllOverrides(@"..=n;.dll=n;-bad=n;winhttp=n,b,d") isEqualToString:@""], "degenerate names and >2 modes rejected");
  CHECK([nivoSanitizeDllOverrides(@"winhttp=n,n,b") isEqualToString:@"winhttp=n,b"], "duplicate modes deduplicated");
  CHECK([nivoSanitizeDllOverrides(@"") isEqualToString:@""], "empty string");

  NSString *m1 = nivoMergeDllOverrides(@"a,b=n,b;nvapi64=n", @"a=b;winhttp=n,b");
  CHECK([m1 isEqualToString:@"a=b;b=n,b;nvapi64=n;winhttp=n,b"], "comma LHS deduplication");
  NSString *m2 = nivoMergeDllOverrides(@"winhttp.dll=b", @"winhttp=n,b");
  CHECK([m2 isEqualToString:@"winhttp=n,b"], ".dll suffix deduplication");

  NSMutableDictionary *env = [NSMutableDictionary dictionary];
  env[@"WINEDLLOVERRIDES"] = @"nvapi64=n";
  nivoApplyCompatEnv(env, @{@"dll_overrides": @"winhttp=n,b;nvapi64=b;EOSOVH-Win64-Shipping=n,b"});
  nivoBlockEpicOverlay(env);
  CHECK([env[@"WINEDLLOVERRIDES"] isEqualToString:@"nvapi64=b;winhttp=n,b;EOSOVH-Win64-Shipping=;EOSOVH-Win32-Shipping="], "user dll_overrides applied and EOSOVH block always wins");
}

static void test_companion_eligibility(void) {
  NSDictionary *localApp = @{@"appid": @"local-1234", @"exe": @"/tmp/overlay.exe", @"dir": @"/tmp"};
  NSDictionary *gogGame  = @{@"appid": @"gog-5678",   @"exe": @"/tmp/game.exe",    @"dir": @"/tmp"};
  NSDictionary *epicGame = @{@"appid": @"local-9999", @"exe": @"/tmp/e.exe",       @"epic": @"foo"};
  NSDictionary *bnetGame = @{@"appid": @"local-8888", @"exe": @"/tmp/b.exe",       @"bnet": @"bar"};
  NSDictionary *steamApp = @{@"appid": @"1203620",    @"dir": @"/tmp/enshrouded"};

  CHECK(nivoCanLaunchAsCompanion(@"local-1234", localApp), "custom local-* exe eligible");
  CHECK(!nivoCanLaunchAsCompanion(@"gog-5678", gogGame), "gog-* game NOT eligible as companion");
  CHECK(!nivoCanLaunchAsCompanion(@"local-9999", epicGame), "epic game NOT eligible");
  CHECK(!nivoCanLaunchAsCompanion(@"local-8888", bnetGame), "bnet game NOT eligible");
  CHECK(!nivoCanLaunchAsCompanion(@"1203620", steamApp), "steam game NOT eligible");
}

static void test_external_prefix(void) {
  // Use a temp dir under current working dir (APFS, outside /tmp which is rejected as a system dir).
  NSString *base = [[NSFileManager.defaultManager currentDirectoryPath] stringByAppendingPathComponent:
    [NSString stringWithFormat:@"build/.nivovk-test-057-%d", getpid()]];
  snprintf(g_cleanup_dir, sizeof(g_cleanup_dir), "%s", base.fileSystemRepresentation);
  atexit(cleanup_test_dir);

  NSFileManager *fm = NSFileManager.defaultManager;
  [fm removeItemAtPath:base error:nil];
  NSString *sup = [base stringByAppendingPathComponent:@"support"];
  NSString *extDir = [base stringByAppendingPathComponent:@"ext-prefix"];
  NSString *nonEmpty = [base stringByAppendingPathComponent:@"non-empty"];
  NSString *symLink = [base stringByAppendingPathComponent:@"sym-prefix"];
  [fm createDirectoryAtPath:sup withIntermediateDirectories:YES attributes:nil error:nil];
  [fm createDirectoryAtPath:extDir withIntermediateDirectories:YES attributes:nil error:nil];
  [fm createDirectoryAtPath:nonEmpty withIntermediateDirectories:YES attributes:nil error:nil];
  [@"x" writeToFile:[nonEmpty stringByAppendingPathComponent:@"foo.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
  [fm createSymbolicLinkAtPath:symLink withDestinationPath:extDir error:nil];

  const char *prevHome = getenv("NIVOVK_HOME");
  NSString *savedHome = prevHome ? @(prevHome) : nil;
  setenv("NIVOVK_HOME", sup.UTF8String, 1);
  setenv("NIVOVK_PREFIX", "", 1);
  CHECK(nivoPrefixEnvOverride() == nil, "empty NIVOVK_PREFIX treated as unset");
  unsetenv("NIVOVK_PREFIX");

  CHECK(nivoMainPrefixIsEmpty(), "fresh main prefix is empty");
  CHECK(nivoIsVolumeRoot(@"/Volumes/MySSD"), "detects bare /Volumes/<Drive>");
  CHECK(!nivoIsVolumeRoot(@"/Volumes/MySSD/NivoVK"), "subfolder is not volume root");

  NSString *err = nil;
  CHECK(!nivoValidateExternalPrefixLocation(@"/System/NivoVK", &err), "rejects /System");
  CHECK(!nivoValidateExternalPrefixLocation(@"/tmp/NivoVK", &err), "rejects /tmp");
  CHECK(!nivoValidateExternalPrefixLocation(@"/private/var/NivoVK", &err), "rejects /private/var");
  CHECK(!nivoValidateExternalPrefixLocation(@"/Volumes/MySSD", &err), "rejects bare /Volumes/<Vol>");
  CHECK(!nivoValidateExternalPrefixLocation(@"/Volumes/NoSuchDrive_057Test/NivoVK", &err), "rejects unmounted /Volumes/<Vol>/sub");
  CHECK(!nivoValidateExternalPrefixLocation([extDir stringByAppendingString:@"/../ext-prefix"], &err), "rejects .. traversal");
  CHECK(!nivoValidateExternalPrefixLocation([sup stringByAppendingPathComponent:@"sub"], &err), "rejects inside support dir");
  CHECK(!nivoValidateExternalPrefixLocation(nonEmpty, &err), "rejects non-empty folder");
  CHECK(!nivoValidateExternalPrefixLocation(symLink, &err), "rejects symlink");

  err = nil;
  CHECK(nivoSetMainPrefixLocation(extDir, &err), "accepts empty APFS folder");
  CHECK([[nivoMainBottleDir() stringByStandardizingPath] isEqualToString:[extDir stringByStandardizingPath]], "main bottle dir updated");
  CHECK(nivoPrefixAvailable(&err), "mounted APFS external prefix is available");

  NSString *actPrefix = [[NSString stringWithContentsOfFile:nivoActivePrefixFile() encoding:NSUTF8StringEncoding error:nil]
                         stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  CHECK([actPrefix isEqualToString:[extDir stringByStandardizingPath]], "active_prefix written for nivovk-panel");

  // Simulate disconnected drive (wrong volume UUID)
  NSDictionary *fakeLoc = @{@"path": @"/Volumes/NoSuchDrive_057Test/NivoVK", @"volume_uuid": @"00000000-0000-0000-0000-000000000000", @"volume_name": @"NoSuchDrive"};
  [fakeLoc writeToFile:nivoPrefixLocationFile() atomically:YES];
  err = nil;
  CHECK(!nivoPrefixAvailable(&err) && [err containsString:@"NoSuchDrive"], "disconnected external drive detected with clear message");
  CHECK(!nivoMainPrefixAvailable(&err), "nivoMainPrefixAvailable detects disconnected main");
  CHECK(!nivoValidateExternalPrefixLocation(extDir, &err), "refuses replacing disconnected external prefix without reset");

  // Activate a secondary bottle: active prefix is available, but main prefix is STILL detected as disconnected.
  NSString *b2 = nivoCreateBottle(@"Second", &err);
  CHECK(b2 != nil, "created secondary bottle");
  CHECK(nivoUseBottle(b2, &err), "switched to secondary bottle");
  CHECK(nivoPrefixAvailable(nil), "secondary bottle is available while main external drive is disconnected");
  CHECK(!nivoMainPrefixAvailable(nil), "nivoMainPrefixAvailable STILL reports disconnected main while secondary bottle active");
  CHECK(nivoUseBottle(kMainBottle, &err), "switched back to main bottle");

  // Storage helper reports missing without walking (main + secondary bottle = 2)
  NSArray<NSDictionary *> *st = nivoStorageBottlesWithMain(sup, @"/Volumes/NoSuchDrive_057Test/NivoVK", YES);
  CHECK(st.count == 2 && [st[0][@"missing"] boolValue], "storage marks disconnected main prefix");

  // Reset to default allowed while disconnected
  err = nil;
  CHECK(nivoSetMainPrefixLocation(nil, &err), "reset to default succeeds when disconnected");
  CHECK(nivoPrefixLocationInfo() == nil, "prefix_location.plist removed on reset");

  // Partial prefix (only user.reg) must still count as non-empty
  [fm createDirectoryAtPath:nivoMainBottleDir() withIntermediateDirectories:YES attributes:nil error:nil];
  [@"WINE REGISTRY" writeToFile:[nivoMainBottleDir() stringByAppendingPathComponent:@"user.reg"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
  CHECK(!nivoMainPrefixIsEmpty(), "partial user.reg prefix is not empty");
  err = nil;
  CHECK(!nivoValidateExternalPrefixLocation(extDir, &err), "refuses location change when partial install exists");

  if (savedHome) setenv("NIVOVK_HOME", savedHome.UTF8String, 1);
  else unsetenv("NIVOVK_HOME");
}

static void test_steam_options(void) {
  NSString *s = @"\"UserLocalConfigStore\"\n{\n\t\"system\"\n\t{\n\t\t\"note\"\t\t\"a \\\" } quote\"\n\t}\n"
                 "\t\"Software\"\n\t{\n\t\t\"Valve\"\n\t\t{\n\t\t\t\"Steam\"\n\t\t\t{\n\t\t\t\t\"apps\"\n\t\t\t\t{\n\t\t\t\t\t\"42\"\n\t\t\t\t\t{\n\t\t\t\t\t\t\"OverlayAppEnable\"\t\t\"0\"\n\t\t\t\t\t}\n\t\t\t\t}\n\t\t\t}\n\t\t}\n\t}\n"
                 "\t\"Apps\"\n\t{\n\t\t\"42\"\n\t\t{\n\t\t\t\"Playtime\"\t\t\"7\"\n\t\t}\n\t\t\"420\"\n\t\t{\n\t\t\t\"OverlayAppEnable\"\t\t\"0\"\n\t\t}\n\t}\n}\n";
  CHECK(nivoOverlayOnInText(s, @"42"), "missing key means on, and the same id elsewhere or a longer id is not used");
  CHECK(!nivoOverlayOnInText(s, @"420"), "0 means off");
  CHECK(nivoOverlayOnInText(s, @"7"), "unknown game means on");
  NSString *off = nivoTextWithOverlay(s, @"42", NO);
  CHECK(off && !nivoOverlayOnInText(off, @"42") && [off containsString:@"\"Playtime\"\t\t\"7\""], "turned off, the game's other values kept");
  CHECK([nivoTextWithOverlay(off, @"42", YES) isEqualToString:[off stringByReplacingCharactersInRange:nivoVdfFind(off, [nivoSteamAppsPath() arrayByAddingObjectsFromArray:@[@"42", @"OverlayAppEnable"]]) withString:@"1"]], "back on changes one value only");
  NSString *fresh = nivoTextWithOverlay(s, @"99", NO);
  CHECK(fresh && !nivoOverlayOnInText(fresh, @"99") && !nivoOverlayOnInText(fresh, @"420") && nivoOverlayOnInText(fresh, @"42"), "a game without a section gets one");
  CHECK(!nivoTextWithOverlay([s substringToIndex:s.length - 4], @"42", NO), "a cut-off file is left alone");
  NSString *first = nivoTextWithOverlay(@"\"UserLocalConfigStore\"\n{\n}\n", @"42", NO);
  CHECK(first && !nivoOverlayOnInText(first, @"42"), "the first game with a setting of its own");
  CHECK(!nivoTextWithOverlay(@"\"Other\"\n{\n}\n", @"42", NO), "another kind of file: left alone");

  NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:[@"nivovk-steam-" stringByAppendingString:NSUUID.UUID.UUIDString]];
  NSString *cfgDir = [dir stringByAppendingPathComponent:@"userdata/1/config"], *f = [cfgDir stringByAppendingPathComponent:@"localconfig.vdf"];
  [NSFileManager.defaultManager createDirectoryAtPath:cfgDir withIntermediateDirectories:YES attributes:nil error:nil];
  [s writeToFile:f atomically:YES encoding:NSUTF8StringEncoding error:nil];
  CHECK(!nivoSteamOverlayNeedsChange(dir, @"420", @{}) && nivoApplySteamOverlay(dir, @"420", @{}), "already off: nothing to change");
  CHECK([[NSString stringWithContentsOfFile:f encoding:NSUTF8StringEncoding error:nil] isEqualToString:s], "file untouched when nothing changes");
  CHECK(nivoSteamOverlayNeedsChange(dir, @"42", @{}) && !nivoSteamOverlayNeedsChange(dir, @"42", @{@"steam_overlay": @YES}), "off is the default");
  CHECK(nivoApplySteamOverlay(dir, @"42", @{}) && !nivoOverlayOnInText([NSString stringWithContentsOfFile:f encoding:NSUTF8StringEncoding error:nil], @"42"), "turned off");
  CHECK(!nivoSteamOverlayNeedsChange(dir, @"42", @{}), "applied once, no second restart");
  CHECK([[NSString stringWithContentsOfFile:[f stringByAppendingString:@".nivovk.bak"] encoding:NSUTF8StringEncoding error:nil] isEqualToString:s], "backup of the original");
  CHECK(nivoSteamOverlayNeedsChange(dir, @"42", @{@"steam_overlay": @YES}) && nivoApplySteamOverlay(dir, @"42", @{@"steam_overlay": @YES}) && nivoOverlayOnInText([NSString stringWithContentsOfFile:f encoding:NSUTF8StringEncoding error:nil], @"42"), "turned on again");
  CHECK(!nivoSteamOverlayNeedsChange(dir, @"local-1", @{}), "only Steam games");
  [NSFileManager.defaultManager removeItemAtPath:dir error:nil];

  CHECK(!nivoStartsSteamInBackground(@{}) && nivoStartsSteamInBackground(@{@"steam_background": @YES}), "background start is off by default");
  CHECK(nivoSteamSignsInByItself(@"x\n[Software\\\\Valve\\\\Steam] 1\n#time=1\n\"AutoLoginUser\"=\"me\"\n\n[Other]\n"), "saved sign-in");
  CHECK(!nivoSteamSignsInByItself(@"x\n[Software\\\\Valve\\\\Steam] 1\n\"AutoLoginUser\"=\"\"\n\n[Other]\n\"AutoLoginUser\"=\"me\"\n"), "no saved sign-in: show the window");
}

static void test_shared_images(void) {
  NSFileManager *fm = NSFileManager.defaultManager;
  NSString *home = [NSTemporaryDirectory() stringByAppendingPathComponent:[@"nivovk-share-" stringByAppendingString:NSUUID.UUID.UUIDString]];
  NSString *saved = NSProcessInfo.processInfo.environment[@"NIVOVK_HOME"];
  setenv("NIVOVK_HOME", home.UTF8String, 1);
  NSString *wine = [nivoInstalledWineDir() stringByAppendingPathComponent:@"bin/wine"];
  NSString *unixDir = [nivoInstalledWineDir() stringByAppendingPathComponent:@"lib/wine/aarch64-unix"];
  [fm createDirectoryAtPath:wine.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
  [fm createDirectoryAtPath:unixDir withIntermediateDirectories:YES attributes:nil error:nil];
  [fm copyItemAtPath:@"/bin/sleep" toPath:wine error:nil];
  [@"original" writeToFile:[unixDir stringByAppendingPathComponent:@"ntdll.so"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
  CHECK(!nivoCanShareImages() && !nivoSharesImages(@{kShareImagesKey: @YES}, wine), "not with a Wine that has no matching part");
  CHECK(!nivoPrepareSharedWine() && ![fm fileExistsAtPath:nivoSharedWineDir()], "without the part: no copy left behind");

  NSString *tag = @"test-tag", *own = NSBundle.mainBundle.executablePath.stringByResolvingSymlinksInPath.stringByDeletingLastPathComponent;
  NSString *partDir = [NSString pathWithComponents:@[own, @"wine", tag]];
  [fm createDirectoryAtPath:partDir withIntermediateDirectories:YES attributes:nil error:nil];
  [fm copyItemAtPath:@"/bin/sleep" toPath:[partDir stringByAppendingPathComponent:@"ntdll.so"] error:nil];   // any file that can be signed
  [[tag stringByAppendingString:@"\n"] writeToFile:[nivoInstalledWineDir() stringByAppendingPathComponent:@"NIVOVK-SOURCE.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
  CHECK(!nivoSharesImages(@{}, wine) && nivoSharesImages(@{kShareImagesKey: @YES}, wine), "off unless turned on");
  CHECK(!nivoSharesImages(@{kShareImagesKey: @YES}, @"/opt/other/bin/wine"), "only with the installed Wine");

  NSString *shared = nivoPrepareSharedWine(), *copy = [nivoSharedWineDir() stringByAppendingPathComponent:@"lib/wine/aarch64-unix/ntdll.so"];
  CHECK(shared && [fm isExecutableFileAtPath:shared], "the copy is there");
  CHECK([[NSString stringWithContentsOfFile:[unixDir stringByAppendingPathComponent:@"ntdll.so"] encoding:NSUTF8StringEncoding error:nil] isEqualToString:@"original"], "the installed Wine is not changed");
  CHECK([NSData dataWithContentsOfFile:copy].length > 1000, "the copy has the part");
  CHECK([[fm attributesOfItemAtPath:nivoSharedImagesDir() error:nil][NSFilePosixPermissions] intValue] == 0700, "nobody else can write shared files");

  NSString *old = [nivoSharedImagesDir() stringByAppendingPathComponent:@"old"], *recent = [nivoSharedImagesDir() stringByAppendingPathComponent:@"recent"];
  for (NSString *f in @[old, recent]) [@"x" writeToFile:f atomically:YES encoding:NSUTF8StringEncoding error:nil];
  [fm setAttributes:@{NSFileModificationDate: [NSDate dateWithTimeIntervalSinceNow:-kSharedImageMaxAge - 60]} ofItemAtPath:old error:nil];
  [@"new" writeToFile:[nivoInstalledWineDir() stringByAppendingPathComponent:@"new"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
  CHECK([nivoPrepareSharedWine() isEqualToString:shared] && [fm fileExistsAtPath:[nivoSharedWineDir() stringByAppendingPathComponent:@"new"]], "made again with what changed in the installed Wine");
  CHECK(![fm fileExistsAtPath:old] && [fm fileExistsAtPath:recent], "only files unused for 30 days are removed");

  NSTask *t = [[NSTask alloc] init];
  t.executableURL = [NSURL fileURLWithPath:shared];
  t.arguments = @[@"30"];
  CHECK([t launchAndReturnError:nil] && nivoRunsFromDir(nivoSharedWineDir()), "sees a program that runs from the copy");
  nivoRemoveSharedWine();
  CHECK([nivoPrepareSharedWine() isEqualToString:shared] && [fm fileExistsAtPath:recent], "a copy in use is neither removed nor replaced");
  [t terminate];
  [t waitUntilExit];
  nivoRemoveSharedWine();
  CHECK(![fm fileExistsAtPath:nivoSharedWineDir()] && ![fm fileExistsAtPath:nivoSharedImagesDir()] && [fm fileExistsAtPath:wine], "turned off: copy and shared files are gone, the installed Wine stays");

  [fm removeItemAtPath:partDir error:nil];
  [fm removeItemAtPath:home error:nil];
  if (saved) setenv("NIVOVK_HOME", saved.UTF8String, 1);
  else unsetenv("NIVOVK_HOME");
}

int main(void) {
  @autoreleasepool {
    test_dll_overrides();
    test_companion_eligibility();
    test_steam_options();
    test_shared_images();
    test_external_prefix();
    printf("v057_test: %d/%d checks PASS\n", g_pass, g_pass);
  }
  return 0;
}
