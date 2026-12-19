// Drives the real Launcher window on a throwaway NIVOVK_HOME: no clicks, no Steam, no network.
// Copyright 2026 Sercan Firat, Nivogli · SPDX-License-Identifier: Apache-2.0
// build: see `make ui-test`. Usage: NIVOVK_HOME=<copy> ui_test <output dir>
#define main nivovk_main
#include "../src/nivovk_launcher.m"
#undef main

static int fails;
#define OK(c) do { if (!(c)) { fails++; fprintf(stderr, "FAIL %d: %s\n", __LINE__, #c); } } while (0)
static void spinFor(double s) { [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:s]]; }
static void shot(NSWindow *w, NSString *name) {
  spinFor(0.6);
  NSTask *t = [NSTask launchedTaskWithLaunchPath:@"/usr/sbin/screencapture" arguments:@[@"-x", @"-o", @"-l", @(w.windowNumber).stringValue,
    [@(NSProcessInfo.processInfo.arguments[1].UTF8String) stringByAppendingFormat:@"/%@.png", name]]];
  [t waitUntilExit];
}
static NSDictionary *saved(NSString *appid) { return nivoGameProfile(nivoLoadConfig(), appid); }

@interface NivoLauncherApp (Test)
@end
@implementation NivoLauncherApp (Test)
- (void)test {
  // Options: only the changed key is written
  NSString *appid = [self selectedAppId];
  OK(appid && games.count == 2);
  for (NSDictionary *g in games) nivoGameProfile(cfg, g[@"appid"])[@"extra_args"] = @"";   // left over from an earlier run
  nivoSaveConfig(cfg); [self showSelectedGame];
  NSMutableDictionary *before = [saved(appid) mutableCopy];
  swHdr.state = !swHdr.state; [self onOptionChanged:swHdr];
  NSMutableDictionary *after = [saved(appid) mutableCopy];
  OK([after[@"hdr_linear"] boolValue] != [before[@"hdr_linear"] boolValue]);
  [before removeObjectForKey:@"hdr_linear"]; [after removeObjectForKey:@"hdr_linear"];
  OK([before isEqual:after]);
  swHdr.state = !swHdr.state; [self onOptionChanged:swHdr];
  // A saved choice whose add-on is missing survives other edits
  [self profile][@"mako_fg"] = @YES; hasMako = NO; [self showSelectedGame];
  OK(swMako.hidden && !btnGetMako.hidden);
  segHud.selectedSegment = 2; [self onOptionChanged:segHud];
  OK([saved(appid)[@"mako_fg"] boolValue] && [saved(appid)[@"hud"] isEqual:@"full"]);
  hasMako = YES; segHud.selectedSegment = 1; [self onOptionChanged:segHud]; [self showSelectedGame];
  // Every pop-up choice round-trips
  NSArray *gfx = @[@"auto", @"d3dmetal", @"wined3d", @"mach9_kk"];
  for (NSInteger i = 0; i < 4; i++) {
    [popGfx selectItemAtIndex:i]; [self onOptionChanged:popGfx];
    OK([saved(appid)[@"gfx_backend"] isEqual:gfx[(NSUInteger)i]]);
    [self showSelectedGame];
    OK(popGfx.indexOfSelectedItem == i && swHdr.enabled == (i != 3) && popCompiler.enabled == (i != 3));
  }
  [popGfx selectItemAtIndex:0]; [self onOptionChanged:popGfx];
  for (NSInteger i = 1; i >= 0; i--) {
    [popCompiler selectItemAtIndex:i]; [self onOptionChanged:popCompiler];
    OK([saved(appid)[@"shader_compiler"] isEqual:i ? @"air" : @"msl"]);
  }
  // Arguments belong to the game that was selected while typing
  [win makeFirstResponder:tfArgs]; [(NSTextView *)win.firstResponder insertText:@"-test" replacementRange:NSMakeRange(0, 0)];
  NSString *typed = tfArgs.currentEditor.string.copy;
  [tblGames selectRowIndexes:[NSIndexSet indexSetWithIndex:tblGames.selectedRow ? 0 : 1] byExtendingSelection:NO];
  NSString *other = [self selectedAppId];
  OK(![other isEqual:appid] && [saved(appid)[@"extra_args"] isEqual:typed]);
  OK(![saved(other)[@"extra_args"] ?: @"" isEqual:typed]);
  shot(win, @"launcher-2");
  // The launch uses what the window shows, also when the add-on of a saved choice is missing
  NSDictionary *want = @{@"gfx_backend": @"mach9_kk", @"hdr_linear": @YES, @"dlss_hook": @YES, @"mako_fg": @YES, @"shader_compiler": @"air", @"hud": @"full"};
  NSDictionary *eff = nivoEffectiveProfile(want);
  OK(![eff[@"hdr_linear"] boolValue] && ![eff[@"dlss_hook"] boolValue] && ![eff[@"mako_fg"] boolValue]);
  OK([eff[@"shader_compiler"] isEqual:@"msl"] && [eff[@"hud"] isEqual:@"full"] && [want[@"mako_fg"] boolValue]);
  NSDictionary *apple = @{@"gfx_backend": @"d3dmetal", @"cpu_emu": @"crossarch", @"dlss_hook": @YES};
  if (nivoHasGptk4D3DMetal() && nivoHasGptk4CrossArch()) OK([nivoEffectiveProfile(apple) isEqual:apple]);
  NSString *kit = nivoGptk4Dir(), *away = [kit stringByAppendingString:@".away"];
  BOOL moved = [NSFileManager.defaultManager moveItemAtPath:kit toPath:away error:nil];
  eff = nivoEffectiveProfile(apple);
  OK([eff[@"gfx_backend"] isEqual:@"auto"] && [eff[@"cpu_emu"] isEqual:@"fex"] && [eff[@"dlss_hook"] boolValue]);
  if (moved) OK([NSFileManager.defaultManager moveItemAtPath:away toPath:kit error:nil]);
  OK([nivoEffectiveProfile(nil)[@"cpu_emu"] ?: @"fex" isEqual:@"fex"]);
  // Steam's process log
  NSString *log = [NSTemporaryDirectory() stringByAppendingPathComponent:@"nivovk-ui-test.log"];
  NSString *old = @"[t] AppID 42 adding PID 7 as a tracked process \"a\"\n";
  BOOL (^ended)(NSString *) = ^BOOL(NSString *t) {
    [[old stringByAppendingString:t] writeToFile:log atomically:YES encoding:NSUTF8StringEncoding error:nil];
    return nivoGameEndedInLog(log, old.length, @"42");
  };
  OK(!ended(@"") && !ended(@"[t] AppID 42 no longer tracking PID 7, exit code 0\n"));
  OK(!ended(@"[t] AppID 42 adding PID 8 as\n") && ended(@"[t] AppID 42 adding PID 8 as\n[t] AppID 42 no longer tracking PID 8, exit code 3\n"));
  OK(!ended(@"[t] AppID 42 adding PID 8 as\n[t] AppID 42 adding PID 9 as\n[t] AppID 42 no longer tracking PID 8, exit code 0\n"));
  OK(!ended(@"[t] AppID 421 adding PID 8 as\n[t] AppID 421 no longer tracking PID 8, exit code 0\n"));
  OK(!nivoGameEndedInLog(@"/nonexistent", 0, @"42"));
  [NSFileManager.defaultManager removeItemAtPath:log error:nil];
  // Play comes back when the game ends, Steam goes away or nothing happens
  for (int i = 0; i < 4; i++) {
    startingAppid = other; startNote = nil; endedPolls = 0; startingSince = steamSeen = NSDate.date;
    if (i == 1) steamSeen = [NSDate dateWithTimeIntervalSinceNow:-30];
    if (i == 2) startingSince = [NSDate dateWithTimeIntervalSinceNow:-200];
    [self noteStartOf:other ended:i == 0 steam:i != 1]; OK((startingAppid != nil) == (i == 0 || i == 3));
    if (i == 0) { [self noteStartOf:other ended:YES steam:YES]; OK(!startingAppid); }
    [self refreshState]; OK(btnPlay.enabled == (i != 3) && lbStatus.hidden == NO);
    OK([lbStatus.stringValue isEqual:i == 3 ? @"Starting…" : startNote]);
    if (i == 0) shot(win, @"launcher-start-failed");
  }
  startingAppid = nil; startNote = nil; [self refreshState];
  // The title bar keeps one job's text when another ends, and quitting or importing again is guarded
  OK(![self hasUnfinishedWork] && [self canDo:@selector(onImportGame:)]);
  importing = @"Some Game"; updating = YES; [self refreshSubtitle];
  OK([win.subtitle containsString:@"Importing Some Game"] && [win.subtitle containsString:@"Updating"]);
  updating = NO; [self refreshSubtitle]; OK([win.subtitle isEqual:@"Importing Some Game…"] && [self hasUnfinishedWork]);
  OK(![self canDo:@selector(onImportGame:)]);
  importing = nil; [self refreshSubtitle]; OK(![win.subtitle containsString:@"Importing"]);
  // Refreshing in the background finds the same list, keeps the selection and loads the icons
  [self refreshGamesSelecting:nil automatic:YES]; spinFor(1);
  OK(games.count == 2 && [[self selectedAppId] isEqual:other] && icons.count == 2);
  [self refreshGamesSelecting:appid automatic:NO]; spinFor(1); OK([[self selectedAppId] isEqual:appid]);
  [self refreshGamesSelecting:other automatic:NO]; spinFor(1); OK([[self selectedAppId] isEqual:other]);
  // An import arrives whole or not at all
  NSString *src = [NSTemporaryDirectory() stringByAppendingPathComponent:@"nivovk-import-src"], *common =
    [nivoPrefixDir() stringByAppendingPathComponent:@"drive_c/Program Files (x86)/Steam/steamapps/common"];
  NSFileManager *fm = NSFileManager.defaultManager;
  [fm createDirectoryAtPath:[src stringByAppendingPathComponent:@"Test Game"] withIntermediateDirectories:YES attributes:nil error:nil];
  [@"x" writeToFile:[src stringByAppendingPathComponent:@"Test Game/a.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
  NSMutableDictionary *imp = [@{@"name": @"Test Game", @"installdir": @"Test Game", @"game_dir": [src stringByAppendingPathComponent:@"Test Game"],
                                @"acf_path": [src stringByAppendingPathComponent:@"appmanifest_99.acf"]} mutableCopy];
  NSString *dst = [common stringByAppendingPathComponent:@"Test Game"], *partial = [common stringByAppendingPathComponent:@".nivovk-import-Test Game"];
  [fm createDirectoryAtPath:partial withIntermediateDirectories:YES attributes:nil error:nil];   // left by an import that was cut off
  OK(!nivoImportGameFromCrossOver(imp, NULL) && ![fm fileExistsAtPath:dst] && ![fm fileExistsAtPath:partial]);   // no manifest
  [@"\"AppState\" {}" writeToFile:imp[@"acf_path"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
  OK(nivoImportGameFromCrossOver(imp, NULL) && [fm fileExistsAtPath:[dst stringByAppendingPathComponent:@"a.txt"]] && ![fm fileExistsAtPath:partial]);
  [fm removeItemAtPath:src error:nil]; [fm removeItemAtPath:dst error:nil]; [fm removeItemAtPath:[common.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"appmanifest_99.acf"] error:nil];
  // The add-ons sheet: only while something is missing, and gone for good once turned down
  if (offerSheet) [self onCloseOffer:nil];
  NSMutableArray<NSArray *> *put = [NSMutableArray array];
  for (NSString *d in @[@"fsr4", @"gptk4", @"mako-fg"]) {
    NSString *from = [nivoSupportDir() stringByAppendingPathComponent:d], *to = [from stringByAppendingString:@".away"];
    if ([fm moveItemAtPath:from toPath:to error:nil]) [put addObject:@[to, from]];
  }
  BOOL all = put.count == 3;
  [cfg removeObjectForKey:@"addons_hidden"]; [self refreshAddons];
  OK([[self addonsToOffer] isEqual:kAddons]);
  [self offerAddons]; OK(win.attachedSheet == offerSheet && offerSheet != nil && [offerClose.title isEqual:@"Not Now"] && !offerHide.hidden);
  shot(offerSheet, @"addons-dark"); shot(win, @"addons-in-window");
  OK([self addonWindowFor:offerClose] == offerSheet && !settingsWin.visible);
  addonBusy[@"fsr4"] = @"Downloading about 38 MB…";
  for (NSArray *a in put) if ([a[1] hasSuffix:@"mako-fg"]) [fm moveItemAtPath:a[0] toPath:a[1] error:nil];
  [self refreshAddons]; OK([offerClose.title isEqual:@"Done"] && (!all || hasMako) && !offerHide.hidden);
  NSApp.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua]; shot(offerSheet, @"addons-light-busy"); NSApp.appearance = nil;
  [self onCloseOffer:nil]; spinFor(0.5);
  OK(!win.attachedSheet && [win.subtitle isEqual:@"Installing an add-on…"] && !nivoLoadConfig()[@"addons_hidden"]);
  [addonBusy removeAllObjects]; [self refreshAddons];
  [self offerAddons]; OK(offerSheet && offered.count == (all ? 2 : 3));
  offerHide.state = NSControlStateValueOn; [self onCloseOffer:nil]; spinFor(0.5);
  OK([nivoLoadConfig()[@"addons_hidden"] isEqual:offered] && ![self addonsToOffer].count);
  [self offerAddons]; OK(!offerSheet);
  cfg[@"addons_hidden"] = @[@"fsr4", @"mako"]; OK([[self addonsToOffer] isEqual:@[@"gptk"]]);   // a new kind of add-on is shown
  [self onSettings:nil]; shot(settingsWin, @"settings-missing"); [settingsWin close];
  // Older versions of all three: offered once per version, also when missing add-ons were turned down
  OK(nivoGptk4IsOlder(@"4.0b2", @"4.0b4") && nivoGptk4IsOlder(@"4.0b9", @"4.0b10") && nivoGptk4IsOlder(@"4.0b4", @"4.0") && nivoGptk4IsOlder(@"3.0", @"4.0b4"));
  OK(!nivoGptk4IsOlder(@"4.0b4", @"4.0b4") && !nivoGptk4IsOlder(@"4.0", @"4.0b4") && !nivoGptk4IsOlder(@"4.1b1", @"4.0") && !nivoGptk4IsOlder(@"4.0b10", @"4.0b9"));
  OK(!nivoGptk4IsOlder(nil, @"4.0b4") && !nivoGptk4IsOlder(@"", @"4.0b4") && !nivoGptk4IsOlder(@"seed 3", @"4.0b4"));
  for (NSArray *a in put) if ([a[1] hasSuffix:@"mako-fg"] && ![fm fileExistsAtPath:a[0]]) [fm moveItemAtPath:a[1] toPath:a[0] error:nil];
  NSString *sup = nivoSupportDir(), *kitPlist = [sup stringByAppendingPathComponent:@"gptk4/external/D3DMetal.framework/Resources/Info.plist"];
  void (^touch)(NSString *, NSData *) = ^(NSString *rel, NSData *d) {
    NSString *p = [sup stringByAppendingPathComponent:rel];
    [fm createDirectoryAtPath:p.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    OK([fm createFileAtPath:p contents:d ?: [NSData data] attributes:@{NSFilePosixPermissions: @0755}]);
  };
  touch(@"fsr4/fsr4_meta.json", [@"{\"release\": \"crossover-v4.2\"}" dataUsingEncoding:NSUTF8StringEncoding]);
  touch(@"mako-fg/MAKOFGHost.xpc/Contents/MacOS/mako-fg-host", nil);
  for (NSString *f in @[@"external/CrossArchitecture.framework/CrossArchitecture", @"crossarch/libcrossarchitecture.dll", @"crossarch/libcrossarchitecture.so"])
    touch([@"gptk4" stringByAppendingPathComponent:f], nil);
  touch(@"gptk4/external/D3DMetal.framework/Resources/Info.plist", nil);
  [@{@"CFBundleShortVersionString": @"4.0b2"} writeToFile:kitPlist atomically:YES];
  cfg[@"addons_hidden"] = kAddons; [self refreshAddons];
  OK(!hasMako && oldMako && [self hasAddonUpdate:@"fsr4"] && [self hasAddonUpdate:@"gptk"] && [[self addonsToOffer] isEqual:kAddons]);
  OK([win.subtitle isEqual:@"Add-on updates available in Settings"] && [btnGetMako.title isEqual:@"Update…"]);
  [self offerAddons]; OK(offerSheet && [offerSheet.title isEqual:@"Update Your Add-ons"] && [offerClose.title isEqual:@"Not Now"]);
  shot(offerSheet, @"addons-updates");
  offerHide.state = NSControlStateValueOn; [self onCloseOffer:nil]; spinFor(0.5);
  OK([nivoLoadConfig()[@"addons_hidden"] count] == 6 && ![self addonsToOffer].count);
  cfg[@"addons_hidden"] = @[@"fsr4", @"mako", @"gptk", @"fsr4 crossover-v4.2", @"mako 1.30", @"gptk 4.0b3"];
  OK([[self addonsToOffer] isEqual:(@[@"fsr4", @"gptk"])]);   // turned down for an earlier version only
  [self onSettings:nil]; shot(settingsWin, @"settings-updates"); [settingsWin close];
  [@{@"CFBundleShortVersionString": kGptk4Version} writeToFile:kitPlist atomically:YES];
  [fm removeItemAtPath:[sup stringByAppendingPathComponent:@"fsr4"] error:nil]; [self refreshAddons];
  OK(![self hasAddonUpdate:@"gptk"] && [[self addonTip:@"gptk"] isEqual:@"Installed: 4.0 beta 4"] && [win.subtitle isEqual:@"MAKO FG update available in Settings"]);
  [cfg removeObjectForKey:@"addons_hidden"]; [self offerAddons];   // one missing, one old
  OK([offered isEqual:(@[@"fsr4", @"mako"])] && ![offerSheet.title isEqual:@"Update Your Add-ons"]); shot(offerSheet, @"addons-mixed");
  [self onCloseOffer:nil]; spinFor(0.5);
  for (NSString *d in @[@"fsr4", @"gptk4", @"mako-fg"]) [fm removeItemAtPath:[sup stringByAppendingPathComponent:d] error:nil];
  for (NSArray *a in put) if ([fm fileExistsAtPath:a[0]]) {
    [fm removeItemAtPath:a[1] error:nil];   // an empty folder the app made meanwhile
    OK([fm moveItemAtPath:a[0] toPath:a[1] error:nil]);
  }
  [cfg removeObjectForKey:@"addons_hidden"]; nivoSaveConfig(cfg); [self refreshAddons];
  if (all) { OK(![self addonsToOffer].count); [self offerAddons]; OK(!offerSheet && !win.attachedSheet); }
  OK([NSURL URLWithString:kGptkDownloadUrl] && [NSURL URLWithString:kMakoLicenceUrl]);
  // States
  launching = YES; startingAppid = other; [self refreshState]; OK(!btnPlay.enabled && !spin.hidden); shot(win, @"launcher-starting");
  launching = NO; startingAppid = nil; runningAppid = other; [self refreshState]; OK([btnPlay.title isEqual:@"Playing"]); 
  runningAppid = nil; [self refreshState]; OK(btnPlay.enabled && spin.hidden);
  NSScrollView *sc = (NSScrollView *)detailPane;
  [sc.contentView scrollToPoint:NSMakePoint(0, sc.documentView.frame.size.height - sc.contentSize.height)]; [sc reflectScrolledClipView:sc.contentView];
  shot(win, @"launcher-bottom");
  [win setContentSize:NSMakeSize(740, 560)]; [sc.contentView scrollToPoint:NSMakePoint(0, -sc.contentInsets.top)]; shot(win, @"launcher-small"); [win setContentSize:NSMakeSize(860, 780)];
  [self onSettings:nil]; OK(settingsWin.visible); shot(settingsWin, @"settings"); 
  addonBusy[@"fsr4"] = @"Downloading about 38 MB…"; [self refreshAddons]; shot(settingsWin, @"settings-busy"); [addonBusy removeAllObjects]; [self refreshAddons];
  // An older FSR 4 package is announced, and the notice goes away once the pinned release is installed
  NSString *metaPath = [nivoSupportDir() stringByAppendingPathComponent:@"fsr4/fsr4_meta.json"];
  NSData *metaWas = [NSData dataWithContentsOfFile:metaPath];
  if (metaWas) {
    NSMutableDictionary *m = [[NSJSONSerialization JSONObjectWithData:metaWas options:0 error:nil] mutableCopy];
    m[@"release"] = @"crossover-v4.2";
    [[NSJSONSerialization dataWithJSONObject:m options:0 error:nil] writeToFile:metaPath atomically:YES];
    [self refreshAddons];
    OK([win.subtitle hasPrefix:@"FSR 4 update"]); shot(settingsWin, @"settings-fsr4-update"); shot(win, @"launcher-fsr4-update");
    [self onGetFsr4:nil]; spinFor(0.5);
    OK([settingsWin.attachedSheet isKindOfClass:[NSPanel class]]); 
    NSMutableString *txt = [NSMutableString string]; NSMutableArray<NSView *> *q = [NSMutableArray arrayWithObject:settingsWin.attachedSheet.contentView];
    while (q.count) { NSView *v = q.lastObject; [q removeLastObject]; [q addObjectsFromArray:v.subviews];
      if ([v isKindOfClass:[NSTextField class]]) [txt appendFormat:@"%@\n", ((NSTextField *)v).stringValue]; else if ([v isKindOfClass:[NSButton class]]) [txt appendFormat:@"[%@]\n", ((NSButton *)v).title]; }
    OK([txt containsString:@"Update FSR 4?"] && [txt containsString:@"omniscale"] && [txt containsString:@"[Update]"] && ![txt containsString:@"DLL"]);
    [settingsWin endSheet:settingsWin.attachedSheet returnCode:NSAlertSecondButtonReturn]; spinFor(0.5);
    m[@"release"] = kFsr4ReleaseTag;
    [[NSJSONSerialization dataWithJSONObject:m options:0 error:nil] writeToFile:metaPath atomically:YES];
    [self refreshAddons]; OK(!win.subtitle.length);
    [metaWas writeToFile:metaPath atomically:YES]; [self refreshAddons];
  } else fprintf(stderr, "skip FSR 4 notice (not installed)\n");
  [settingsWin close];
  NSApp.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
  [sc.contentView scrollToPoint:NSMakePoint(0, -sc.contentInsets.top)]; shot(win, @"launcher-light");
  // No games
  games = @[]; [tblGames reloadData]; [self showSelectedGame]; OK(!emptyPane.hidden && detailPane.hidden); shot(win, @"launcher-empty");
  OK([btnEmpty.title isEqual:@"Open Steam"] && setupList.hidden && btnEmpty.keyEquivalent.length == 0);
  BOOL co = [fm fileExistsAtPath:nivoCrossOverBottles()];
  OK(btnImport.hidden == !co && btnEmptyImport.hidden == !co && btnImport.enabled && btnEmptyImport.enabled);
  OK(btnImport.action == @selector(onImportGame:) && btnEmptyImport.action == @selector(onImportGame:));
  importing = @"Some Game"; [self refreshSubtitle]; OK(!btnImport.enabled && !btnEmptyImport.enabled); importing = nil; [self refreshSubtitle]; OK(btnImport.enabled);
  // First start, in a folder of its own: nothing there, a download that is not the pinned file, then each part arriving
  const char *homeWas = strdup(getenv("NIVOVK_HOME"));
  NSString *fresh = [NSTemporaryDirectory() stringByAppendingPathComponent:@"nivovk-first-start"], *bogus = [fresh stringByAppendingPathComponent:@"bogus"];
  [fm removeItemAtPath:fresh error:nil]; [fm createDirectoryAtPath:fresh withIntermediateDirectories:YES attributes:nil error:nil];
  [@"not wine" writeToFile:bogus atomically:YES encoding:NSUTF8StringEncoding error:nil];
  setenv("NIVOVK_HOME", fresh.UTF8String, 1); setenv("NIVOVK_WINE_TARBALL", bogus.UTF8String, 1);
  [self showSelectedGame];
  OK(setupPending && !setupList.hidden && btnEmptyImport.hidden && !btnImport.enabled && [btnEmpty.title isEqual:@"Set Up NivoVK"] && btnEmpty.enabled);
  OK([lbEmptyTitle.stringValue isEqual:@"Welcome to NivoVK"] && ![self canDo:@selector(onImportGame:)]);
  shot(win, @"first-start-light"); NSApp.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua]; shot(win, @"first-start");
  [self onLaunchSteam:nil];
  OK(gettingWine && !btnEmpty.enabled && [self hasUnfinishedWork] && ![self canDo:@selector(onLaunchSteam:)] && ![self canDo:@selector(onCheckUpdates:)] && [win.subtitle containsString:@"Downloading Wine"]);
  spinFor(1.5);
  OK(!gettingWine && !wineTimer && !launching && btnEmpty.enabled && win.attachedSheet && [fm fileExistsAtPath:bogus] && !nivoFindWine());
  shot(win, @"first-start-failed"); [win endSheet:win.attachedSheet]; spinFor(0.5);
  unsetenv("NIVOVK_WINE_TARBALL");
  [fm createDirectoryAtPath:[fresh stringByAppendingPathComponent:@"runtime"] withIntermediateDirectories:YES attributes:nil error:nil];
  NSMutableData *half = [NSMutableData dataWithLength:45000000];
  [half writeToFile:[fresh stringByAppendingPathComponent:@"runtime/wine.tar.xz.part"] atomically:YES];
  gettingWine = YES; [self refreshState]; OK([capWine.stringValue hasPrefix:@"Downloading… 45 of "]); shot(win, @"first-start-downloading"); gettingWine = NO;
  NSString *wineBin = [fresh stringByAppendingPathComponent:@"runtime/wine/bin/wine"], *steamExe = [nivoPrefixDir() stringByAppendingPathComponent:@"drive_c/Program Files (x86)/Steam/steam.exe"];
  for (NSString *f in @[wineBin, steamExe]) {
    [fm createDirectoryAtPath:f.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    if (f == steamExe) {
      launching = YES; [self refreshState]; OK(!btnEmpty.enabled); shot(win, @"first-start-steam-busy");
      launching = NO; installerOpened = YES; [self refreshState]; OK([btnEmpty.title isEqual:@"Install Steam"] && btnEmpty.enabled); shot(win, @"first-start-steam");
    }
    [fm createFileAtPath:f contents:[NSData data] attributes:@{NSFilePosixPermissions: @0755}];
  }
  [cfg removeObjectForKey:@"addons_hidden"]; [self refreshAddons];
  [self pollState]; OK(!setupPending && setupList.hidden && [btnEmpty.title isEqual:@"Open Steam"] && btnEmptyImport.hidden == !co);
  spinFor(1); OK(offerSheet && win.attachedSheet == offerSheet); [self onCloseOffer:nil]; spinFor(0.5);   // the add-ons follow by themselves
  setenv("NIVOVK_HOME", homeWas, 1); [fm removeItemAtPath:fresh error:nil]; installerOpened = NO; [self refreshAddons]; [self showSelectedGame];
  // The app in ~/Applications starts the link Homebrew keeps, not the version folder it deletes
  OK([nivoStableBinary(@"/nowhere/Cellar/nivovk/0.1/bin/nivovk") isEqual:@"/nowhere/Cellar/nivovk/0.1/bin/nivovk"] && [nivoStableBinary(@"/x/nivovk") isEqual:@"/x/nivovk"]);
  if ([fm isExecutableFileAtPath:@"/opt/homebrew/bin/nivovk"]) OK([nivoStableBinary(@"/opt/homebrew/Cellar/nivovk/0.1/bin/nivovk") isEqual:@"/opt/homebrew/bin/nivovk"]);
  OK([nivoShortcutTarget(@"#!/bin/zsh\nexec \"/a b/nivovk\" ui\n") isEqual:@"/a b/nivovk"] && !nivoShortcutTarget(@"") && !nivoShortcutTarget(@"exec \"\" ui"));
  for (NSMenuItem *top in NSApp.mainMenu.itemArray) for (NSMenuItem *i in top.submenu.itemArray)
    if (i.target == self && ![self respondsToSelector:i.action]) { fails++; fprintf(stderr, "FAIL menu: %s\n", i.title.UTF8String); }
  fprintf(stderr, "%s (%d failures)\n", fails ? "FAILED" : "PASS", fails); exit(fails != 0);
}
@end
int main(int argc, const char *argv[]) {
  @autoreleasepool {
    if (argc < 2 || !getenv("NIVOVK_HOME")) return 2;
    NSProcessInfo.processInfo.processName = @"NivoVK";
    [NSApplication.sharedApplication setActivationPolicy:NSApplicationActivationPolicyRegular];
    NivoLauncherApp *d = [[NivoLauncherApp alloc] init];
    NSApp.delegate = d;
    [d performSelector:@selector(test) withObject:nil afterDelay:1];   // not a main-queue block: those would hold back the app's own
    [NSApp run];
  }
  return 0;
}
