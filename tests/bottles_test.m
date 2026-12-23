// Bottles (src/bottles.h). Makes its own empty NivoVK folder and never uses yours. What it puts in the Trash it takes out again.
// Copyright 2026 Sercan Firat, Nivogli · SPDX-License-Identifier: Apache-2.0
// build: see `make bottles-test`. With an output folder as argument it also opens the window and takes pictures of it.
#define main nivovk_main
#include "../src/nivovk_launcher.m"
#undef main

static int fails;
#define OK(c) do { if (!(c)) { fails++; fprintf(stderr, "FAIL %d: %s\n", __LINE__, #c); } } while (0)
static NSFileManager *fm;
static NSString *home;
static BOOL there(NSString *p) { return [fm attributesOfItemAtPath:p error:nil] != nil; }
static void put(NSString *p, NSString *text) {
  [fm createDirectoryAtPath:p.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
  [text writeToFile:p atomically:YES encoding:NSUTF8StringEncoding error:nil];
}
static NSString *text(NSString *p) { return [NSString stringWithContentsOfFile:p encoding:NSUTF8StringEncoding error:nil]; }

static void testAll(void) {
  NSString *m = nil, *mainDir = [home stringByAppendingPathComponent:@"prefix"], *mac = [home stringByAppendingPathComponent:@"mac/Documents"];
  // Nothing there yet: the first bottle, at the place 0.5.0 uses
  OK([nivoPrefixDir() isEqual:mainDir] && nivoBottles().count == 1 && [nivoBottles()[0][@"name"] isEqual:@"Main"]);
  OK(!nivoRenameBottle(kMainBottle, @"x", &m) && !nivoDuplicateBottle(kMainBottle, @"x", &m));
  put([mainDir stringByAppendingPathComponent:@"system.reg"], @"reg");
  put([mainDir stringByAppendingPathComponent:@"drive_c/Program Files (x86)/Steam/steam.exe"], @"exe");
  put([mainDir stringByAppendingPathComponent:@"drive_c/Program Files (x86)/Steam/steamapps/appmanifest_1.acf"], @"\"AppState\"\n{\n\t\"appid\"\t\"1\"\n\t\"name\"\t\t\"Test Quest\"\n}");
  put([mainDir stringByAppendingPathComponent:@"drive_c/Games/a.exe"], @"exe");
  put([mac stringByAppendingPathComponent:@"save.txt"], @"mac");
  [fm createDirectoryAtPath:[mainDir stringByAppendingPathComponent:@"drive_c/users/me"] withIntermediateDirectories:YES attributes:nil error:nil];
  [fm createSymbolicLinkAtPath:[mainDir stringByAppendingPathComponent:@"drive_c/users/me/Documents"] withDestinationPath:mac error:nil];
  // Names
  OK(!nivoCreateBottle(@"  \n", &m) && !nivoCreateBottle(@"MAIN", &m) && !there(nivoBottlesDir()));
  NSString *a = nivoCreateBottle(@" Old\nGames ", &m), *dirA = nivoBottleDir(a);
  OK(a.length == 8 && dirA && [nivoBottle(a)[@"name"] isEqual:@"Old Games"] && nivoBottle(a)[@"created"]);
  OK(nivoRenameBottle(a, @"Old", &m) && nivoBottle(a)[@"created"] && !nivoRenameBottle(a, @"main", &m) && nivoRenameBottle(kMainBottle, @"Games", &m));
  OK([nivoCleanBottleName([@"" stringByPaddingToLength:61 withString:@"é" startingAtIndex:0]) length] == 60);
  // Duplicate: a real copy, but links stay links
  NSMutableDictionary *cfg = nivoLoadConfig();
  NSString *exe = [mainDir stringByAppendingPathComponent:@"drive_c/Games/a.exe"], *app = nivoAddCustomGame(cfg, @"A", exe), *out = nivoAddCustomGame(cfg, @"Outside", @"/tmp/b.exe");
  nivoGameProfile(cfg, app)[@"hud"] = @"off";
  nivoSaveConfig(cfg);
  NSString *b = nivoDuplicateBottle(kMainBottle, @"Copy", &m), *dirB = nivoBottleDir(b);
  OK(dirB && [text([dirB stringByAppendingPathComponent:@"system.reg"]) isEqual:@"reg"] && [nivoBottle(b)[@"name"] isEqual:@"Copy"] && [nivoBottle(kMainBottle)[@"name"] isEqual:@"Games"]);
  NSString *link = [dirB stringByAppendingPathComponent:@"drive_c/users/me/Documents"];
  OK([[fm attributesOfItemAtPath:link error:nil].fileType isEqual:NSFileTypeSymbolicLink]);
  put([dirB stringByAppendingPathComponent:@"system.reg"], @"changed");
  OK([text([mainDir stringByAppendingPathComponent:@"system.reg"]) isEqual:@"reg"]);
  nivoCopyBottleGames(cfg, kMainBottle, b);
  nivoSaveConfig(cfg);
  OK([cfg[@"custom_games"] count] == 3 && [[cfg[@"custom_games"] lastObject][@"exe"] isEqual:[dirB stringByAppendingPathComponent:@"drive_c/Games/a.exe"]]);
  OK([nivoGameProfile(cfg, [cfg[@"custom_games"] lastObject][@"appid"])[@"hud"] isEqual:@"off"]);
  OK([nivoBottleContents(mainDir) isEqual:(@{@"stores": @[@"Steam"], @"games": @[@"A", @"Test Quest"]})]);
  // Each bottle shows its own games, and those from elsewhere on the Mac
  NSArray *(^shown)(void) = ^{ return [[nivoScanLocalGames() valueForKey:@"appid"] copy]; };
  OK([shown() isEqual:(@[app, out])]);
  OK(nivoUseBottle(b, &m) && [nivoPrefixDir() isEqual:dirB] && [shown() isEqual:(@[out, [cfg[@"custom_games"] lastObject][@"appid"]])]);
  OK([nivoRetinaStamp() isEqual:[dirB stringByAppendingPathComponent:@".nivovk-retina"]]);
  // Trash: not the first, not the one in use, nothing outside, no links
  for (NSString *x in @[kMainBottle, b, @"", @"..", @"../prefix", @"/", @"abcdefgh", @"01234567"]) OK(!nivoTrashBottle(x, &m) && m);
  [fm createSymbolicLinkAtPath:[nivoBottlesDir() stringByAppendingPathComponent:@"0000000a"] withDestinationPath:mac error:nil];
  OK(!nivoBottleDir(@"0000000a") && !nivoTrashBottle(@"0000000a", &m) && !nivoUseBottle(@"0000000a", &m) && there([mac stringByAppendingPathComponent:@"save.txt"]));
  OK(there(mainDir) && there(dirB) && nivoBottles().count == 3);
  // The bottle in use is gone or the file holds nonsense: the first one
  for (NSString *x in @[@"../../x", @"01234567", @"", @"0000000a"]) {
    [x writeToFile:nivoActiveBottleFile() atomically:YES encoding:NSUTF8StringEncoding error:nil];
    OK([nivoPrefixDir() isEqual:mainDir]);
  }
  OK(nivoUseBottle(kMainBottle, &m) && [nivoRetinaStamp() isEqual:[home stringByAppendingPathComponent:@"active_retina"]]);
  setenv("NIVOVK_PREFIX", "/tmp/elsewhere", 1);
  OK(!nivoUseBottle(b, &m) && [nivoPrefixDir() isEqual:@"/tmp/elsewhere"]);
  unsetenv("NIVOVK_PREFIX");
  // A real trash run
  NSString *trash = [NSString stringWithFormat:@"%@/.Trash/NivoVK bottle Old %@", NSHomeDirectory(), a];
  OK(nivoTrashBottle(a, &m) && !there(dirA));
  if (!there(trash)) printf("the Trash could not be looked into\n");
  else [fm removeItemAtPath:trash error:nil];   // made by this test, with an id of its own
  OK(there([mac stringByAppendingPathComponent:@"save.txt"]) && nivoBottles().count == 2);
}

// A running program keeps its bottle: a stand-in that has the bottle in its environment
static void testBusy(void) {
  NSString *m = nil, *b = nivoBottles().lastObject[@"id"];
  NSTask *t = [[NSTask alloc] init];
  t.executableURL = [NSURL fileURLWithPath:[home stringByAppendingPathComponent:@"wine-stand-in"]];
  [fm copyItemAtPath:NSProcessInfo.processInfo.arguments[0] toPath:t.executableURL.path error:nil];
  t.arguments = @[@"--wait", @"C:\\Games\\test.exe"];
  t.environment = @{@"WINEPREFIX": nivoBottleDir(b)};
  if (![t launchAndReturnError:nil]) { OK(!"the stand-in could not start"); return; }
  usleep(500000);
  BOOL seen = nivoBottleBusy(b);
  if (seen) OK(!nivoBottleBusy(kMainBottle) && !nivoUseBottle(b, &m) && !nivoTrashBottle(b, &m) && !nivoDuplicateBottle(b, @"n", &m));
  OK(seen);
  [t terminate]; [t waitUntilExit];
  OK(!nivoBottleBusy(b));
}

static void spinFor(double s) { [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:s]]; }
@interface NivoLauncherApp (BottlesTest)
@end
@implementation NivoLauncherApp (BottlesTest)
- (void)testWindow {
  if (offerSheet) [self onCloseOffer:nil];
  [self onBottles:nil];
  NSWindow *w = [bottlesWin valueForKey:@"w"]; NSTableView *t = [bottlesWin valueForKey:@"table"];
  for (NSInteger i = 0; i < t.numberOfRows; i++) {
    [t selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)i] byExtendingSelection:NO];
    spinFor(1);
    [[NSTask launchedTaskWithLaunchPath:@"/usr/sbin/screencapture" arguments:@[@"-x", @"-o", @"-l", @(w.windowNumber).stringValue,
      [NSProcessInfo.processInfo.arguments[1] stringByAppendingFormat:@"/bottles-%ld.png", (long)i]]] waitUntilExit];
  }
  NSButton *use = [bottlesWin valueForKey:@"btnUse"];
  OK(!use.hidden && use.enabled);
  [use performClick:nil]; spinFor(1.5);
  OK([nivoActiveBottle() isEqual:nivoBottles()[1][@"id"]] && use.hidden && !w.attachedSheet);
  [NSApp stop:nil];
  [NSApp postEvent:[NSEvent otherEventWithType:NSEventTypeApplicationDefined location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:0 context:nil subtype:0 data1:0 data2:0] atStart:YES];
}
@end

int main(int argc, const char *argv[]) {
  if (argc > 1 && !strcmp(argv[1], "--wait")) { sleep(20); return 0; }
  @autoreleasepool {
    char h[] = "/tmp/nivovk-bottles-test.XXXXXX";
    if (!mkdtemp(h)) return 2;
    setenv("NIVOVK_HOME", h, 1);
    unsetenv("NIVOVK_PREFIX");
    fm = NSFileManager.defaultManager; home = @(h);
    if (![nivoSupportDir() isEqual:home]) { fprintf(stderr, "REFUSED: not in the test folder\n"); return 2; }
    testAll();
    testBusy();
    if (argc > 1) {
      NSMutableDictionary *c = nivoLoadConfig();
      c[@"auto_check_updates"] = @NO; c[@"addons_hidden"] = @[@"fsr4", @"mako", @"gptk"];
      nivoSaveConfig(c);
      [NSApplication.sharedApplication setActivationPolicy:NSApplicationActivationPolicyRegular];
      NivoLauncherApp *d = [[NivoLauncherApp alloc] init];
      NSApp.delegate = d;
      [d performSelector:@selector(testWindow) withObject:nil afterDelay:3];
      [NSApp run];
    }
    [fm removeItemAtPath:home error:nil];
    fprintf(stderr, "bottles_test: %d failed\n", fails);
    return fails ? 1 : 0;
  }
}
