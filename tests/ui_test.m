// Drives the real Launcher window on a throwaway NIVOVK_HOME: no clicks, no Steam, no network.
// Copyright 2026 Sercan Firat, Nivogli · SPDX-License-Identifier: Apache-2.0
// build: see `make ui-test`. Usage: NIVOVK_HOME=<copy> ui_test <output dir>
#define main nivovk_main
#include "../src/nivovk_launcher.m"
#undef main
#include "test_home.h"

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
// Direct launch: off until a program inside the game's folder is chosen; only for games that start through Steam
- (void)testDirectLaunch {
  NSString *appid = [self selectedAppId], *dir = [self selectedGame][@"dir"];
  NSString *exe = [dir stringByAppendingPathComponent:@"DirectTest/Real.exe"], *out = [nivoSupportDir() stringByAppendingPathComponent:@"outside.exe"];
  [NSFileManager.defaultManager createDirectoryAtPath:exe.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
  for (NSString *f in @[exe, out]) [@"MZ" writeToFile:f atomically:YES encoding:NSUTF8StringEncoding error:nil];
  OK(!rowDirect.hidden && swDirect.state == NSControlStateValueOff && !saved(appid)[kDirectExeKey] && rowVDesk.hidden);
  swDirect.state = NSControlStateValueOn; [self onOptionChanged:swDirect]; spinFor(0.5);
  OK(win.attachedSheet && swDirect.state == NSControlStateValueOff && !saved(appid)[kDirectExeKey]);   // nothing is on before a file is chosen
  if (win.attachedSheet) [win endSheet:win.attachedSheet returnCode:NSModalResponseCancel];
  spinFor(0.5); OK(!win.attachedSheet && !saved(appid)[kDirectExeKey]);
  [self setDirectExe:exe dir:dir for:[self profile]];
  OK([saved(appid)[kDirectExeKey] isEqual:@"DirectTest/Real.exe"] && swDirect.state == NSControlStateValueOn && [capDirect.stringValue containsString:@"Real.exe"] && !rowVDesk.hidden);
  shot(win, @"launcher-direct");
  [NSFileManager.defaultManager removeItemAtPath:exe error:nil]; [self showSelectedGame];
  OK([capDirect.stringValue containsString:@"missing"]);
  swDirect.state = NSControlStateValueOff; [self onOptionChanged:swDirect];
  OK(!saved(appid)[kDirectExeKey] && rowVDesk.hidden);
  [self setDirectExe:out dir:dir for:[self profile]]; spinFor(0.5);
  OK(!saved(appid)[kDirectExeKey] && win.attachedSheet);
  if (win.attachedSheet) [win endSheet:win.attachedSheet returnCode:NSAlertFirstButtonReturn];
  for (NSString *f in @[exe.stringByDeletingLastPathComponent, out]) [NSFileManager.defaultManager removeItemAtPath:f error:nil];
  spinFor(0.5);
}
// The collapsed section at the bottom, only for games that start through Steam
- (void)testSteamSection {
  NSString *appid = [self selectedAppId];
  OK(!secSteamRow.hidden && gSteam.hidden && !steamExpanded);
  [self onToggleSteam:nil]; OK(!gSteam.hidden);
  OK(swSteamBackground.state == NSControlStateValueOff && swSteamOverlay.state == NSControlStateValueOff && lbSteamBadge.hidden && !saved(appid)[@"steam_overlay"]);
  swSteamBackground.state = NSControlStateValueOn; [self onOptionChanged:swSteamBackground];
  OK([saved(appid)[@"steam_background"] isEqual:@YES] && !saved(appid)[@"steam_overlay"]);
  swSteamOverlay.state = NSControlStateValueOn; [self onOptionChanged:swSteamOverlay];
  OK([saved(appid)[@"steam_overlay"] isEqual:@YES] && [lbSteamBadge.stringValue isEqual:@"Set here: 2"]);
  [self showSelectedGame]; OK(swSteamBackground.state == NSControlStateValueOn && swSteamOverlay.state == NSControlStateValueOn);
  swSteamBackground.state = NSControlStateValueOff; [self onOptionChanged:swSteamBackground];
  OK(NSContainsRect(NSInsetRect(gSteam.visibleRect, -1, -1), gSteam.bounds)); shot(win, @"launcher-steam");
  [[self profile] removeObjectForKey:@"steam_overlay"]; [[self profile] removeObjectForKey:@"steam_background"]; nivoSaveConfig(cfg);
  [self showSelectedGame]; [self onToggleSteam:nil]; OK(gSteam.hidden && lbSteamBadge.hidden);
}
// The switch for all Steam games, in Settings. Off and disabled without NivoVK's own ntdll.so for the installed Wine.
- (void)testShareSwitch {
  [self openSettingsTab:0];
  OK(swShareImages.enabled == nivoCanShareImages() && (swShareImages.enabled || swShareImages.state == NSControlStateValueOff));
  NSControlStateValue was = swShareImages.state;
  for (NSNumber *on in @[@YES, @NO]) {
    swShareImages.state = on.boolValue; [self onToggleShareImages:swShareImages];
    OK([nivoLoadConfig()[kShareImagesKey] isEqual:on]);
  }
  swShareImages.state = was; [self onToggleShareImages:swShareImages];
  shot(settingsWin, @"settings-general"); [settingsWin orderOut:nil];
}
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
  if (!rowDirect.hidden) [self testDirectLaunch];
  if (!secSteamRow.hidden) [self testSteamSection];
  [self testShareSwitch];
  // Every pop-up choice round-trips
  NSArray *gfx = @[@"auto", @"d3dmetal", @"wined3d", @"mach9_kk"];
  for (NSInteger i = 0; i < 4; i++) {
    [popGfx selectItemAtIndex:i]; [self onOptionChanged:popGfx];
    OK([saved(appid)[@"gfx_backend"] isEqual:gfx[(NSUInteger)i]]);
    [self showSelectedGame];
    OK(popGfx.indexOfSelectedItem == i && swHdr.enabled == (i == 0) && popCompiler.enabled == (i == 0));
  }
  [popGfx selectItemAtIndex:0]; [self onOptionChanged:popGfx];
  for (NSInteger i = 1; i >= 0; i--) {
    [popCompiler selectItemAtIndex:i]; [self onOptionChanged:popCompiler];
    OK([saved(appid)[@"shader_compiler"] isEqual:i ? @"air" : @"msl"]);
  }
  // Arguments belong to the game that was selected while typing
  [win makeFirstResponder:tfArgs]; [(NSTextView *)win.firstResponder insertText:@"-test" replacementRange:NSMakeRange(0, 0)];
  NSString *typed = tfArgs.currentEditor.string.copy;
  [tblGames selectRowIndexes:[NSIndexSet indexSetWithIndex:tblGames.selectedRow == 1 ? 2 : 1] byExtendingSelection:NO];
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
  startingAppid = nil; startNote = nil; [cfg removeObjectForKey:@"last_run"]; [cfg removeObjectForKey:@"dismissed_tips"]; nivoSaveConfig(cfg); [self refreshState];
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
  // Games without Steam: a GOG game by itself, another one by hand, both with options of their own
  NSString *c = [nivoPrefixDir() stringByAppendingPathComponent:@"drive_c"], *gog = [c stringByAppendingPathComponent:@"GOG Games/Test Quest"], *own = [c stringByAppendingPathComponent:@"Games/Über Game"];
  NSMutableData *pe = [NSMutableData dataWithLength:512]; memcpy(pe.mutableBytes, "MZ", 2); ((uint8_t *)pe.mutableBytes)[0x3C] = 0x80; memcpy((char *)pe.mutableBytes + 0x80, "PE\0\0", 4);
  for (NSString *d in @[[gog stringByAppendingPathComponent:@"bin"], own]) [fm createDirectoryAtPath:d withIntermediateDirectories:YES attributes:nil error:nil];
  NSString *gogExe = [gog stringByAppendingPathComponent:@"bin/quest.exe"], *ownExe = [own stringByAppendingPathComponent:@"Play Me.exe"], *info = [gog stringByAppendingPathComponent:@"goggame-777.info"];
  [pe writeToFile:gogExe atomically:YES]; [pe writeToFile:ownExe atomically:YES];
  BOOL (^gogIs)(NSDictionary *) = ^BOOL(NSDictionary *j) {
    [[NSJSONSerialization dataWithJSONObject:j options:0 error:nil] writeToFile:info atomically:YES];
    return nivoLocalGame(@"gog-777") != nil;
  };
  NSDictionary *task = @{@"isPrimary": @YES, @"path": @"bin\\quest.exe", @"workingDir": @"bin", @"arguments": @"-a \"b c\""};
  OK(!gogIs(@{@"gameId": @"777", @"rootGameId": @"1", @"name": @"Extra", @"playTasks": @[task]}));
  OK(!gogIs(@{@"gameId": @"777", @"name": @"X", @"playTasks": @[@{@"isPrimary": @YES, @"path": @"..\\..\\x.exe"}]}) && !gogIs(@{@"gameId": @"../7", @"playTasks": @[task]}));
  OK(!gogIs(@{@"gameId": @777, @"name": @5, @"playTasks": @"x"}));
  OK(gogIs(@{@"gameId": @"777", @"rootGameId": @"777", @"name": @"Test Quest", @"playTasks": @[@{@"isPrimary": @NO, @"path": @"x.exe"}, task]}));
  NSDictionary *gg = nivoLocalGame(@"gog-777");
  OK([gg[@"exe"] isEqual:gogExe] && [gg[@"workdir"] isEqual:[gog stringByAppendingPathComponent:@"bin"]] && [gg[@"dir"] isEqual:gog]);
  OK([nivoSplitArgs(gg[@"args"]) isEqual:(@[@"-a", @"b c"])] && [nivoSplitArgs(@"  -x=\"a b\"c  \"\" ") isEqual:(@[@"-x=a bc", @""])] && !nivoSplitArgs(@"").count);
  OK([nivoPosixToWinePath(gogExe) isEqual:@"C:\\GOG Games\\Test Quest\\bin\\quest.exe"] && [nivoPosixToWinePath(@"/Applications/x.exe") isEqual:@"Z:\\Applications\\x.exe"]);
  OK(!nivoWhyNotAddable(ownExe) && nivoWhyNotAddable(info) && nivoWhyNotAddable([own stringByAppendingPathComponent:@"none.exe"]));
  [pe writeToFile:[c stringByAppendingPathComponent:@"loose.exe"] atomically:YES]; OK(nivoWhyNotAddable([c stringByAppendingPathComponent:@"loose.exe"])); [fm removeItemAtPath:[c stringByAppendingPathComponent:@"loose.exe"] error:nil];
  OK(!nivoLooseFolderWarning(ownExe) && !nivoLooseFolderWarning([NSHomeDirectory() stringByAppendingPathComponent:@"Downloads/Game/x.exe"]));
  OK([nivoLooseFolderWarning([NSHomeDirectory() stringByAppendingPathComponent:@"Downloads/x.exe"]) containsString:@"Downloads"] && [nivoLooseFolderWarning([NSHomeDirectory() stringByAppendingPathComponent:@"x.exe"]) containsString:@"home"]);
  // Installers: known by name, by maker or as .msi; the shortcut they make leads to the game
  NSString *inst = [own stringByAppendingPathComponent:@"setup_quest.exe"], *inno = [own stringByAppendingPathComponent:@"quest.bin.exe"], *msi = [own stringByAppendingPathComponent:@"quest.msi"];
  NSMutableData *innoPe = [pe mutableCopy], *ole = [NSMutableData dataWithLength:1024]; [innoPe appendData:[@"Inno Setup" dataUsingEncoding:NSASCIIStringEncoding]]; memcpy(ole.mutableBytes, "\xD0\xCF\x11\xE0\xA1\xB1\x1A\xE1", 8);
  [pe writeToFile:inst atomically:YES]; [innoPe writeToFile:inno atomically:YES]; [ole writeToFile:msi atomically:YES];
  OK(nivoLooksLikeInstaller(inst) && nivoLooksLikeInstaller(inno) && nivoLooksLikeInstaller(msi) && !nivoLooksLikeInstaller(ownExe) && !nivoLooksLikeInstaller(info));
  [self addOrInstall:inst]; shot(win, @"add-installer"); OK(win.attachedSheet); [win endSheet:win.attachedSheet returnCode:NSAlertSecondButtonReturn]; spinFor(0.5); OK(!win.attachedSheet && !installing);
  NSString *desk = [c stringByAppendingPathComponent:@"users/tester/Desktop"], *lnk = [desk stringByAppendingPathComponent:@"Über Quest.lnk"]; [fm createDirectoryAtPath:desk withIntermediateDirectories:YES attributes:nil error:nil];
  NSMutableData *lk = [NSMutableData dataWithLength:0x4C + 0x1C]; uint8_t *sb = lk.mutableBytes; sb[0] = 0x4C; sb[0x14] = 2; sb[0x4C + 8] = 1; sb[0x4C + 16] = 0x1C;
  [lk appendData:[[nivoPosixToWinePath(ownExe) stringByAppendingString:@"\0"] dataUsingEncoding:NSWindowsCP1252StringEncoding]]; [lk writeToFile:lnk atomically:YES];
  OK([nivoLnkTarget(lnk) isEqual:ownExe] && !nivoLnkTarget(info) && !nivoNewShortcuts([NSDate dateWithTimeIntervalSinceNow:60]).count);
  OK([nivoNewShortcuts([NSDate dateWithTimeIntervalSinceNow:-60]) isEqual:(@[@{@"name": @"Über Quest", @"exe": ownExe}])]);
  for (NSUInteger cut = 0; cut < lk.length; cut += 3) { [[lk subdataWithRange:NSMakeRange(0, cut)] writeToFile:lnk atomically:YES]; nivoLnkTarget(lnk); }   // cut-off files must not crash
  [self installerClosed:YES error:nil newGame:nil shortcut:@{@"name": @"Über Quest", @"exe": ownExe}]; shot(win, @"installed-game"); OK(win.attachedSheet); [win endSheet:win.attachedSheet returnCode:NSAlertSecondButtonReturn]; spinFor(0.5);
  for (NSString *f in @[inst, inno, msi, lnk]) [fm removeItemAtPath:f error:nil];
  [self askNameFor:info]; OK(win.attachedSheet); [win endSheet:win.attachedSheet]; spinFor(0.5);
  [self askNameFor:ownExe]; shot(win, @"add-game"); OK(win.attachedSheet); [win endSheet:win.attachedSheet returnCode:NSAlertSecondButtonReturn]; spinFor(0.5);
  OK(!nivoGameIdForExe(ownExe));
  [self addGame:ownExe name:@"  Über Game "]; spinFor(1);
  NSString *mine = [self selectedAppId];
  OK(games.count == 4 && [mine hasPrefix:@"local-"] && [[self selectedGame][@"name"] isEqual:@"Über Game"] && [nivoGameIdForExe(ownExe) isEqual:mine] && art.hidden);
  [self askNameFor:ownExe]; spinFor(1); OK(!win.attachedSheet && games.count == 4);   // already there
  segHud.selectedSegment = 2; [self onOptionChanged:segHud]; OK([saved(mine)[@"hud"] isEqual:@"full"]);
  OK([self canDo:@selector(onRemoveGame:)] && btnPlay.enabled); shot(win, @"launcher-added-game");
  startingAppid = mine; startingSince = [NSDate dateWithTimeIntervalSinceNow:-20]; [self noteStartOf:mine ended:NO steam:NO]; OK(startingAppid);
  startingSince = [NSDate dateWithTimeIntervalSinceNow:-40]; [self noteStartOf:mine ended:NO steam:NO]; OK(!startingAppid && [startNote containsString:@"did not start"]); startNote = nil;
  NSString *why = nil; [fm moveItemAtPath:ownExe toPath:[ownExe stringByAppendingString:@".x"] error:nil];
  OK(!nivoLaunchSteamOrGame(mine, @{}, &why) && [why containsString:@"missing"] && !nivoLaunchSteamOrGame(@"local-none", @{}, &why) && [why containsString:@"list"]);
  [fm moveItemAtPath:[ownExe stringByAppendingString:@".x"] toPath:ownExe error:nil];
  [self installerClosed:YES error:nil newGame:@"gog-777" shortcut:nil]; spinFor(1); OK([[self selectedAppId] isEqual:@"gog-777"] && ![self canDo:@selector(onRemoveGame:)]);
  [self installerClosed:YES error:nil newGame:nil shortcut:nil]; shot(win, @"installer-closed"); OK(win.attachedSheet); [win endSheet:win.attachedSheet returnCode:NSAlertSecondButtonReturn]; spinFor(0.5);
  installing = YES; [self refreshSubtitle]; OK([win.subtitle containsString:@"Installer open"] && ![self canDo:@selector(onRunInstaller:)]); installing = NO; [self refreshSubtitle];
  [self refreshGamesSelecting:mine automatic:NO]; spinFor(1);
  [win makeFirstResponder:tfArgs]; [(NSTextView *)win.firstResponder insertText:@"-gone" replacementRange:NSMakeRange(0, 0)];
  [self removeGame:mine]; spinFor(1);
  OK(games.count == 3 && !nivoIsCustomGame(nivoLoadConfig(), mine) && !nivoLoadConfig()[@"games"][mine] && [fm fileExistsAtPath:ownExe]);
  [fm removeItemAtPath:[c stringByAppendingPathComponent:@"GOG Games"] error:nil]; [fm removeItemAtPath:[c stringByAppendingPathComponent:@"Games"] error:nil];
  [self refreshGamesSelecting:other automatic:NO]; spinFor(1); OK(games.count == 2 && [[self selectedAppId] isEqual:other]);
  // Report a Problem: personal things are taken out, what helps stays
  NSString *home = NSHomeDirectory(), *me = NSUserName();
  NSString *dirty = [NSString stringWithFormat:@"%@/Games/a.exe C:\\users\\%@\\AppData Z:\\Users\\Other Name\\x hello %@ from %@\n"
    "game.exe -AUTH_LOGIN=unused -AUTH_PASSWORD=b8fe52 -epicusername=\"Some One\" -epicuserid=0123456789abcdef0123456789abcdef -fullscreen\n"
    "GET https://x.example/a/b?code=SECRET1&x=2 bob@example.org 76561198000000001 192.168.1.20 [U:1:12345] /Volumes/My Disk/Games\n"
    "\"refresh_token\": \"SECRET2\", Bearer SECRET3abcdef\nfixme:ntdll:NtQuery 1.2.3 stub, exit code 5", home, me, me.uppercaseString, NSFullUserName()];
  NSString *clean = nivoRedact(dirty);
  for (NSString *gone in @[home, me, me.uppercaseString, NSFullUserName(), @"Other Name", @"b8fe52", @"Some One", @"0123456789abcdef", @"SECRET1", @"SECRET2", @"SECRET3", @"bob@", @"76561198", @"192.168", @"12345]", @"My Disk"])
    if (gone.length > 2 && [clean containsString:gone]) { fails++; fprintf(stderr, "FAIL still in the report: %s\n", gone.UTF8String); }
  for (NSString *kept in @[@"~/Games/a.exe", @"-fullscreen", @"https://x.example/a/b", @"fixme:ntdll:NtQuery 1.2.3 stub, exit code 5", @"AppData"])
    if (![clean containsString:kept]) { fails++; fprintf(stderr, "FAIL not in the report: %s\n", kept.UTF8String); }
  OK([nivoTrimLog(@"a\nb\nb\nb\nc\nd\ne\nf", 2, 2) isEqual:@"a\nb\n… 3 lines left out …\ne\nf"]);
  NSDictionary *about = @{@"appid": @"1203620", @"name": @"C&A + Über"};
  NSURLComponents *issue = [NSURLComponents componentsWithURL:nivoReportURL(about, @"r.zip", @"It froze") resolvingAgainstBaseURL:NO];
  OK([issue.host isEqual:@"github.com"] && [issue.path isEqual:@"/nivogli/nivovk/issues/new"] && [issue.queryItems[0].value isEqual:@"C&A + Über: "] &&
     [issue.queryItems[1].value containsString:@"Steam 1203620"] && [issue.percentEncodedQuery containsString:@"%2B"] && ![issue.percentEncodedQuery containsString:@"+"]);
  NSURL *repo = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:@"nivovk-report.zip"]];
  [self showError:@"It broke" title:@"Oh no" in:win]; [win endSheet:win.attachedSheet]; spinFor(0.5);
  __block BOOL done = NO; [self saveReportAbout:about happened:@"It froze" to:repo then:^{ done = YES; }]; for (int i = 0; i < 60 && !done; i++) spinFor(0.5);
  NSString *repDir = [NSTemporaryDirectory() stringByAppendingPathComponent:@"nivovk-report"];
  nivoRunTask(@"/usr/bin/ditto", @[@"-x", @"-k", repo.path, repDir], nil, nil);
  NSString *rep = [NSString stringWithContentsOfFile:[repDir stringByAppendingPathComponent:@"NivoVK report/report.txt"] encoding:NSUTF8StringEncoding error:nil];
  OK(done && [rep containsString:@"== What happened ==\nIt froze"] && [rep containsString:@"== System =="] && [rep containsString:@"Oh no: It broke"] && [rep containsString:kNivoVKVersion] && ![rep containsString:home] && ![rep containsString:@"Games:  "]);
  [fm removeItemAtURL:repo error:nil]; [fm removeItemAtPath:repDir error:nil];
  startNote = @"x"; [self refreshState]; OK(!btnReport.hidden); startNote = nil; [self refreshState]; OK(btnReport.hidden);
  [self reportGame:about]; spinFor(1); shot(win, @"report"); OK(win.attachedSheet); [(NSSavePanel *)win.attachedSheet cancel:nil]; spinFor(1); OK(!win.attachedSheet);
  // How games run: the list from compat/build.py, and the form NivoVK fills in
  NSData *list = [@"{\"version\":1,\"games\":[{\"name\":\"\u00dcber Quest\",\"key\":\"uberquest\",\"ids\":[\"steam:77\"],\"reports\":12,\"verdict\":\"good\",\"chips\":{\"M5\":{\"reports\":4,\"verdict\":\"ok\"},\"M3\":{\"reports\":1,\"verdict\":\"good\"}}},{\"name\":3}]}" dataUsingEncoding:NSUTF8StringEncoding];
  NSArray *cg = nivoCompatGames(list);
  OK(cg.count == 1 && !nivoCompatGames([@"[]" dataUsingEncoding:NSUTF8StringEncoding]) && !nivoCompatGames([@"<html>" dataUsingEncoding:NSUTF8StringEncoding]) && !nivoCompatGames(nil));
  OK([nivoCompatKey(@"\u00dcBER  Quest\u2122: II") isEqual:@"uberquesttmii"] && [nivoCompatKey(nil) isEqual:@""]);
  OK(nivoCompatFor(@{@"appid": @"77", @"name": @"x"}, cg) && nivoCompatFor(@{@"appid": @"local-1", @"name": @"Uber Quest!"}, cg) && !nivoCompatFor(@{@"appid": @"78", @"name": @"y"}, cg) && !nivoCompatFor(@{@"appid": @"local-2", @"name": @"!"}, cg));
  OK([nivoCompatText(cg[0], @"M5") isEqual:@"Runs well · 12 ratings · 4 on M5: Playable with problems"] && [nivoCompatText(cg[0], @"M3") isEqual:@"Runs well · 12 ratings · 1 on M3"] && [nivoCompatText(cg[0], @"M1") isEqual:@"Runs well · 12 ratings"] && [nivoCompatText(nil, @"M5") isEqual:@"No ratings yet"]);
  OK([nivoChipFamily(@"Apple M5 Pro") isEqual:@"M5"] && !nivoChipFamily(@"Intel Core i7"));
  OK([nivoCompatId(@{@"appid": @"epic-ab"}) isEqual:@"epic:ab"] && [nivoCompatId(@{@"appid": @"gog-12"}) isEqual:@"gog:12"] && [nivoCompatId(@{@"appid": @"12"}) isEqual:@"steam:12"] && [nivoCompatId(@{@"appid": @"local-x"}) isEqual:@""]);
  OK([nivoCompatSettings(@{@"retina": @NO, @"dlss_hook": @YES, @"extra_args": @"-secret"}, @"mode=on\nfg=2x\n") isEqual:@"Graphics: Automatic, Retina off, DLSS on, Frame generation"] && [nivoCompatSettings(@{}, @"mode=off\nfg=2x") isEqual:@"Graphics: Automatic, Retina on"]);
  // The settings in a rating are the rated game's, not those of the game that was started last
  NSString *preset = [nivoSupportDir() stringByAppendingPathComponent:@"presets/local-rated.txt"];
  [NSFileManager.defaultManager createDirectoryAtPath:preset.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
  [@"mode=on\nfg=x2\n" writeToFile:preset atomically:YES encoding:NSUTF8StringEncoding error:nil];
  OK([nivoCompatFormURL(@{@"appid": @"local-rated", @"name": @"R"}, @{}, @"Runs well", @"").absoluteString containsString:@"Frame%20generation"]);
  [NSFileManager.defaultManager removeItemAtPath:preset error:nil];
  // Programs that NivoVK may close by itself
  for (NSString *x in @[@"C:\\windows\\system32\\services.exe", @"C:\\Program Files (x86)\\Steam\\bin\\cef\\steamwebhelper.exe", @"C:\\ProgramData\\Battle.net\\Agent\\Agent.exe",
                         @"C:\\Program Files\\Electronic Arts\\EA Desktop\\EA Desktop\\EABackgroundService.exe", @"C:\\Program Files\\Rockstar Games\\Launcher\\RockstarService.exe"])
    OK(nivoIsHelperProgram(x));
  for (NSString *x in @[@"C:\\Program Files (x86)\\Overwatch\\_retail_\\Overwatch.exe", @"C:\\Program Files\\Rockstar Games\\Grand Theft Auto V\\GTA5.exe",
                         @"Z:\\Volumes\\X\\Steam\\steamapps\\common\\G\\g.exe", @"Z:\\Users\\me\\Downloads\\setup.exe", @"C:\\Program Files\\Microsoft Flight Simulator\\FlightSimulator.exe"])
    OK(!nivoIsHelperProgram(x));
  NSURL *form = nivoCompatFormURL(@{@"appid": @"77", @"name": @"C&A + \u00dcber"}, @{}, @"Doesn't start", @"60+");
  OK([form.path isEqual:@"/nivogli/nivovk-compat/issues/new"] && ![form.query containsString:@"+"]);
  if (getenv("FORM_OUT")) [form.absoluteString writeToFile:@(getenv("FORM_OUT")) atomically:YES encoding:NSUTF8StringEncoding error:nil];
  NSDictionary *cur = [self selectedGame];
  if (cur) {
    runningAppid = nil;
    compat = @[@{@"name": cur[@"name"], @"key": nivoCompatKey(cur[@"name"]), @"ids": @[], @"reports": @3, @"verdict": @"good", @"chips": @{}}];
    [self refreshRating]; OK(!ratingRow.hidden && !btnRatings.hidden && [lbRating.stringValue isEqual:@"Runs well · 3 ratings"]); shot(win, @"rating");
    { NSString *gid = [self selectedGame][@"appid"];
      OK(!lbLast.hidden && [lbLast.stringValue hasPrefix:@"Play it once"] && tipBox.hidden);
      cfg[@"last_run"] = @{gid: @{@"nr": @"metal3", @"fg": @"noupscale"}}; [self refreshRating];
      OK([lbLast.stringValue containsString:@"NivoFG didn't"] && [lbLast.stringValue containsString:@"NivoANE didn't"]); shot(win, @"last-run");
      cfg[@"last_run"] = @{gid: @{@"nr": @"ok"}}; [self refreshRating]; OK(lbLast.hidden && tipBox.hidden);
      // API & route line + ratings inclusion + post-first-launch suggestions (Apply / Not Now)
      OK([nivoApiRouteText(@{@"api": @"dx11", @"route": @"dxmt"}) isEqual:@"DirectX 11 · DXMT"]);
      OK([nivoApiRouteText(@{@"api": @"dx12", @"route": @"d3dmetal"}) isEqual:@"DirectX 12 · D3DMetal"]);
      cfg[@"last_run"] = @{gid: @{@"api": @"dx11", @"route": @"dxmt", @"upscale": @"no"}}; nivoSaveConfig(cfg); [self refreshRating];
      OK([lbLast.stringValue isEqual:@"DirectX 11 · DXMT"] && !tipBox.hidden && ![lbTip.stringValue containsString:@"D3DMetal"]);
      OK([nivoCompatFormURL(cur, @{}, @"Runs well", @"").absoluteString containsString:@"DirectX%2011"]);
      [self onDismissTip:nil]; OK(tipBox.hidden);
      // DX12 on Auto suggests D3DMetal 4 (or GPTK in Settings); Apply switches backend
      [cfg removeObjectForKey:@"dismissed_tips"];
      cfg[@"last_run"] = @{gid: @{@"api": @"dx12", @"route": @"kosmickrisp"}}; [self profile][@"gfx_backend"] = @"auto"; [self showSelectedGame];
      OK(!tipBox.hidden && [lbTip.stringValue containsString:@"D3DMetal 4"]); shot(win, @"tip-dx12");
      cfg[@"last_run"] = @{gid: @{@"api": @"dx12", @"route": @"d3dmetal"}}; [self refreshRating]; OK(tipBox.hidden);
      cfg[@"last_run"] = @{gid: @{@"api": @"dx12", @"route": @"kosmickrisp"}}; [self refreshRating];
      if (nivoHasGptk4D3DMetal()) {
        [self onApplyTip:nil]; OK([saved(gid)[@"gfx_backend"] isEqual:@"d3dmetal"] && tipBox.hidden);
        // Reverting the setting must let the suggestion reappear (Apply does not permanently blacklist it)
        [self profile][@"gfx_backend"] = @"auto"; nivoSaveConfig(cfg); [self showSelectedGame];
        OK(!tipBox.hidden && [lbTip.stringValue containsString:@"D3DMetal 4"]);
      } else { [self onDismissTip:nil]; }
      [self profile][@"gfx_backend"] = @"auto"; nivoSaveConfig(cfg); [self showSelectedGame];
      // Low FPS at full Retina: only suggested after 3 min (>=180 s) of play (when uncapped)
      [cfg removeObjectForKey:@"dismissed_tips"];
      NSString *actSaved = [NSString stringWithContentsOfFile:[nivoSupportDir() stringByAppendingPathComponent:@"active_appid"] encoding:NSUTF8StringEncoding error:nil];
      [@"" writeToFile:[nivoSupportDir() stringByAppendingPathComponent:@"active_appid"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
      [self profile][@"retina"] = @YES;
      cfg[@"last_run"] = @{gid: @{@"fps": @"30", @"play_s": @"60"}}; [self refreshRating]; OK(tipBox.hidden);
      cfg[@"last_run"] = @{gid: @{@"fps": @"30", @"play_s": @"240"}}; [self refreshRating];
      OK(!tipBox.hidden && [lbTip.stringValue containsString:@"Retina"]);
      [self onApplyTip:nil]; OK(![saved(gid)[@"retina"] boolValue] && tipBox.hidden);
      [self profile][@"retina"] = @YES;
      if (actSaved) [actSaved writeToFile:[nivoSupportDir() stringByAppendingPathComponent:@"active_appid"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
      // Start failure suggests trying the other graphics option
      [cfg removeObjectForKey:@"dismissed_tips"];
      cfg[@"last_run"] = @{gid: @{@"start_failed": @YES}}; [self refreshRating];
      OK(!tipBox.hidden && [lbTip.stringValue containsString:@"didn't start"]);
      [cfg removeObjectForKey:@"last_run"]; [cfg removeObjectForKey:@"dismissed_tips"]; nivoSaveConfig(cfg); [self showSelectedGame]; }
    [cfg removeObjectForKey:@"compat_asked"];
    for (int pass = 0; pass < 3; pass++) {   // too short; long enough; only once
      askAppid = nil; [self notePlaying:cur[@"appid"]]; playedSince = [NSDate dateWithTimeIntervalSinceNow:pass ? -700 : -60];
      [self notePlaying:cur[@"appid"]]; [self notePlaying:nil]; OK((askAppid != nil) == (pass == 1));
      if (pass == 1) { [self refreshRating]; OK([lbRating.stringValue isEqual:@"How did it run?"]); }
    }
    [self onRate:nil]; spinFor(1); shot(win, @"rate"); OK(win.attachedSheet && !btnRateOK.enabled && !btnRateMail.enabled);
    NSPopUpButton *pop = nil; NSMutableArray *todo = [NSMutableArray arrayWithObject:win.attachedSheet.contentView];
    while (todo.count) { NSView *v = todo.lastObject; [todo removeLastObject]; if ([v isKindOfClass:NSPopUpButton.class]) pop = (id)v; [todo addObjectsFromArray:v.subviews]; }
    OK(pop.numberOfItems == 5); [pop selectItemAtIndex:1]; [self onRatingChosen:pop]; OK(btnRateOK.enabled && btnRateMail.enabled);
    [win endSheet:win.attachedSheet returnCode:NSAlertThirdButtonReturn]; spinFor(1); OK(!win.attachedSheet);
    NSURL *rmail = nivoCompatMailURL(cur, nivoGameProfile(cfg, cur[@"appid"]), @"Runs well", @"60");
    NSURL *pmail = nivoReportMailURL(cur, @"report.txt", nil);
    OK([rmail.absoluteString hasPrefix:@"mailto:nivogli.nivovk@gmail.com?"] && [rmail.absoluteString containsString:@"Runs%20well"]);
    OK([pmail.absoluteString hasPrefix:@"mailto:nivogli.nivovk@gmail.com?"] && [pmail.absoluteString containsString:@"report.txt"]);
  } else { fails++; fprintf(stderr, "FAIL no game selected for the rating test\n"); }
  // The corrections to Wine's ntdll.so: wherever the bytes are, but only when they are there exactly once
  NSMutableData *one = [NSMutableData dataWithBytes:"xabcdefgh" length:9], *two = [NSMutableData dataWithBytes:"abcdabcd" length:8];
  OK(nivoPatchCode(one, "abcdefgh", 8, 4, "1234") && !memcmp(one.bytes, "xabcd1234", 9) && !nivoPatchCode(one, "abcdefgh", 8, 4, "1234"));
  OK(!nivoPatchCode(two, "abcd", 4, 0, "1234") && !memcmp(two.bytes, "abcdabcd", 8));
  // Epic's games and the store apps appear by themselves, each under its own heading
  NSString *items = [c stringByAppendingPathComponent:@"ProgramData/Epic/EpicGamesLauncher/Data/Manifests"];
  for (NSString *f in @[@"Program Files/Epic Games/Launcher/Portal/Binaries/Win64/EpicGamesLauncher.exe", @"Program Files/Epic Games/Quest/Win64/Quest.exe",
                        @"Program Files (x86)/GOG Galaxy/GalaxyClient.exe", @"GOG Games/Test Quest/quest.exe"]) {
    NSString *to = [c stringByAppendingPathComponent:f];
    [fm createDirectoryAtPath:to.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil]; [pe writeToFile:to atomically:YES];
  }
  [fm createDirectoryAtPath:items withIntermediateDirectories:YES attributes:nil error:nil];
  [[NSJSONSerialization dataWithJSONObject:@{@"gameId": @"777", @"name": @"Test Quest", @"playTasks": @[@{@"isPrimary": @YES, @"path": @"quest.exe"}]} options:0 error:nil]
    writeToFile:[c stringByAppendingPathComponent:@"GOG Games/Test Quest/goggame-777.info"] atomically:YES];
  BOOL (^epicIs)(NSDictionary *) = ^BOOL(NSDictionary *change) {
    NSMutableDictionary *j = [@{@"AppName": @"abc123", @"MainGameAppName": @"abc123", @"DisplayName": @"Epic Quest", @"CatalogNamespace": @"ns1", @"CatalogItemId": @"it1",
      @"InstallLocation": @"C:\\Program Files\\Epic Games/Quest", @"LaunchExecutable": @"Win64/Quest.exe", @"bIsIncompleteInstall": @NO, @"AppCategories": @[@"public", @"games"]} mutableCopy];
    [j addEntriesFromDictionary:change];
    [[NSJSONSerialization dataWithJSONObject:j options:0 error:nil] writeToFile:[items stringByAppendingPathComponent:@"1.item"] atomically:YES];
    return nivoScanEpicGames().count == 1;
  };
  OK(!epicIs(@{@"bIsIncompleteInstall": @YES}) && !epicIs(@{@"AppCategories": @[@"addons"]}) && !epicIs(@{@"MainGameAppName": @"other"}) && !epicIs(@{@"AppName": @"../x"}));
  OK(!epicIs(@{@"InstallLocation": @"C:\\..\\..\\x"}) && !epicIs(@{@"LaunchExecutable": @"..\\..\\Launcher\\x.exe"}) && !epicIs(@{@"LaunchExecutable": @5}) && epicIs(@{}));
  NSDictionary *eg = nivoLocalGame(@"epic-abc123");
  OK([eg[@"epic"] isEqual:@"com.epicgames.launcher://apps/ns1%3Ait1%3Aabc123?action=launch&silent=true"] && !nivoIsStoreApp(eg) && nivoIsStoreApp(nivoLocalGame(@"store-epic")));
  [self refreshGamesSelecting:@"epic-abc123" automatic:NO]; spinFor(1);
  OK(games.count == 6 && listRows.count == 9 && [[listRows filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(id x, id b) { (void)b; return [x isKindOfClass:NSString.class]; }]] isEqual:(@[@"Steam", @"Epic", @"GOG"])]);
  OK([[[listRows subarrayWithRange:NSMakeRange(4, 2)] valueForKey:@"appid"] isEqual:(@[@"store-epic", @"epic-abc123"])] && [[self selectedAppId] isEqual:@"epic-abc123"] && swRetina.state);
  OK(![self tableView:tblGames shouldSelectRow:3] && [self tableView:tblGames isGroupRow:3] && ![self gameAtRow:3] && ![self canDo:@selector(onRemoveGame:)]);
  shot(win, @"launcher-groups");
  [self refreshGamesSelecting:@"store-gog" automatic:NO]; spinFor(1); OK(!swRetina.state && btnPlay.enabled && gPerf.hidden && gCompat.hidden && !gStore.hidden);   // Retina is off in a store app until the user turns it on
  shot(win, @"launcher-store-app");
  // Uninstalling GOG with deleteGames=NO removes GalaxyClient.exe but preserves GOG Galaxy/Games/
  NSString *gogGamesKeep = [c stringByAppendingPathComponent:@"Program Files (x86)/GOG Galaxy/Games/KeepMe/game.exe"];
  [fm createDirectoryAtPath:gogGamesKeep.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
  [@"" writeToFile:gogGamesKeep atomically:YES encoding:NSUTF8StringEncoding error:nil];
  OK(nivoUninstallStore(@"store-gog", NO, nil));
  OK(![fm fileExistsAtPath:[c stringByAppendingPathComponent:@"Program Files (x86)/GOG Galaxy/GalaxyClient.exe"]] && [fm fileExistsAtPath:gogGamesKeep]);
  OK(nivoUninstallStore(@"store-gog", YES, nil));
  OK(![fm fileExistsAtPath:gogGamesKeep]);
  [self profile][@"retina"] = @YES; [self showSelectedGame]; OK(swRetina.state); [[self profile] removeObjectForKey:@"retina"];
  OK(nivo_is_store_app("C:\\Program Files (x86)\\GOG Galaxy\\GalaxyClient Helper.exe") && nivo_is_store_app("\"C:\\x\\epicwebhelper.EXE\" --type=gpu") && nivo_is_store_app("upc.exe"));
  OK(nivo_is_store_app("C:\\Program Files\\Rockstar Games\\Launcher\\Launcher.exe") && !nivo_is_store_app("C:\\Games\\X\\Launcher.exe") && !nivo_is_store_app("C:\\GOG Galaxy\\Games\\a.exe") && !nivo_is_store_app(NULL));
  for (NSString *d in @[@"Program Files/Epic Games", @"Program Files (x86)/GOG Galaxy", @"GOG Games", @"ProgramData/Epic"]) [fm removeItemAtPath:[c stringByAppendingPathComponent:d] error:nil];
  [self refreshGamesSelecting:other automatic:NO]; spinFor(1); OK(games.count == 2 && [[self selectedAppId] isEqual:other]);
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
  cfg[@"addons_hidden"] = @[@"fsr4", @"mako", @"gptk", @"fsr4 crossover-v4.2", @"mako 1.34", @"gptk 4.0b3"];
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
  OK([NSURL URLWithString:kGptk4Url] && [kGptk4Url containsString:kGptk4Version] && [NSURL URLWithString:kMakoLicenceUrl]);
  NSAlert *lic = [self askGptkLicenceIn:win then:^{ OK(0); }];   // Apple's licence, in full, before the download
  NSTextView *licText = (NSTextView *)((NSScrollView *)lic.accessoryView).documentView;
  OK([licText.string containsString:@"distribute the Apple Software solely for non-commercial purposes"] && [licText.string containsString:@"EA18380"]);
  OK([lic.buttons[0].title isEqual:@"Agree and Download"] && [lic.buttons[1].title isEqual:@"Cancel"]);
  spinFor(1); shot(win, @"gptk-licence"); OK(NSMinY(licText.visibleRect) < 1); [win endSheet:lic.window]; spinFor(0.5); OK(!win.attachedSheet);
  NSString *gm = nil; OK(!nivoDownloadGptk4(@"/etc/hosts", &gm) && [gm containsString:@"SHA-256"]);   // a wrong file installs nothing
  OK(![kAddons containsObject:@"mono"] && [[self addonName:@"mono"] isEqual:@"Wine Mono (.NET)"] && ![self hasAddonUpdate:@"mono"] && ![self hasAddon:@"mono"]);
  NSString *monoDir = [nivoPrefixDir() stringByAppendingPathComponent:@"drive_c/windows/mono/mono-2.0"];
  [fm createDirectoryAtPath:monoDir withIntermediateDirectories:YES attributes:nil error:nil];
  why = nil; OK([self hasAddon:@"mono"] && nivoEnsureMono(@"/nowhere/wine", &why) && !why);   // nothing to get
  [self refreshAddons]; [self onSettings:nil]; shot(settingsWin, @"settings-mono"); [settingsWin close];
  [fm removeItemAtPath:monoDir.stringByDeletingLastPathComponent error:nil];
  nivoMonoProblem = @"Wine Mono (.NET) could not be downloaded. Check your internet connection, then try again.";
  [self installerClosed:YES error:nil newGame:nil shortcut:nil]; spinFor(1);
  OK(win.attachedSheet && !nivoMonoProblem); shot(win, @"installer-no-mono"); [win endSheet:win.attachedSheet]; spinFor(0.5);
  // States
  launching = YES; startingAppid = other; [self refreshState]; OK(!btnPlay.enabled && !spin.hidden); shot(win, @"launcher-starting");
  launching = NO; startingAppid = nil; runningAppid = other; [self refreshState]; OK([btnPlay.title isEqual:@"Playing"]); 
  runningAppid = nil; [self refreshState]; OK(btnPlay.enabled && spin.hidden);
  NSScrollView *sc = (NSScrollView *)detailPane;
  [sc.contentView scrollToPoint:NSMakePoint(0, sc.documentView.frame.size.height - sc.contentSize.height)]; [sc reflectScrolledClipView:sc.contentView];
  shot(win, @"launcher-bottom");
  [win setContentSize:NSMakeSize(740, 560)]; [sc.contentView scrollToPoint:NSMakePoint(0, -sc.contentInsets.top)]; shot(win, @"launcher-small"); [win setContentSize:NSMakeSize(860, 780)];
  [self onSettings:nil]; OK(settingsWin.visible); shot(settingsWin, @"settings");
  // Controller setting in Settings persists cleanly without blocking (regardless of initial TEST_HOME value)
  OK(popController && popController.numberOfItems == 2);
  NSString *ctrlModeWas = cfg[@"controller_mode"];
  [popController selectItemAtIndex:1]; [self onControllerModeChanged:popController];
  OK([nivoControllerMode(nivoLoadConfig()) isEqual:kControllerModePsUsb]);
  [popController selectItemAtIndex:0]; [self onControllerModeChanged:popController];
  OK([nivoControllerMode(nivoLoadConfig()) isEqual:kControllerModeCompat]);
  if (ctrlModeWas) cfg[@"controller_mode"] = ctrlModeWas; else [cfg removeObjectForKey:@"controller_mode"];
  nivoSaveConfig(cfg); [self refreshControllerRow];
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
    OK([txt containsString:@"Update FSR 4?"] && [txt containsString:@"OmniScale"] && [txt containsString:@"[Update]"] && ![txt containsString:@"DLL"]);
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
  games = @[]; listRows = @[]; [tblGames reloadData]; [self showSelectedGame]; OK(!emptyPane.hidden && detailPane.hidden); shot(win, @"launcher-empty");
  OK([btnEmpty.title isEqual:@"Open Steam"] && setupList.hidden && btnEmpty.keyEquivalent.length == 0);
  BOOL co = [fm fileExistsAtPath:nivoCrossOverBottles()];
  OK(!btnAdd.hidden && btnAdd.enabled && !btnEmptyAdd.hidden && btnEmptyImport.hidden == !co && btnEmptyImport.enabled);
  OK(btnAdd.action == @selector(onAddMenu:) && btnEmptyAdd.action == @selector(onAddGame:) && btnEmptyImport.action == @selector(onImportGame:));
  OK([self addMenu].numberOfItems == (co ? 3 : 2) + ![[games valueForKey:@"appid"] containsObject:@"store-epic"] + ![[games valueForKey:@"appid"] containsObject:@"store-gog"] + ![[games valueForKey:@"appid"] containsObject:@"store-battlenet"]);
  importing = @"Some Game"; [self refreshSubtitle]; OK(!btnEmptyImport.enabled && btnAdd.enabled); importing = nil; [self refreshSubtitle]; OK(btnEmptyImport.enabled);
  // First start, in a folder of its own: nothing there, a download that is not the pinned file, then each part arriving
  const char *homeWas = strdup(getenv("NIVOVK_HOME"));
  NSString *fresh = [NSTemporaryDirectory() stringByAppendingPathComponent:@"nivovk-first-start"], *bogus = [fresh stringByAppendingPathComponent:@"bogus"];
  [fm removeItemAtPath:fresh error:nil]; [fm createDirectoryAtPath:fresh withIntermediateDirectories:YES attributes:nil error:nil];
  [@"not wine" writeToFile:bogus atomically:YES encoding:NSUTF8StringEncoding error:nil];
  setenv("NIVOVK_HOME", fresh.UTF8String, 1); setenv("NIVOVK_WINE_TARBALL", bogus.UTF8String, 1);
  [self showSelectedGame];
  OK(setupPending && !setupList.hidden && btnEmptyImport.hidden && btnEmptyAdd.hidden && ![self canDo:@selector(onRunInstaller:)] && [btnEmpty.title isEqual:@"Set Up NivoVK"] && btnEmpty.enabled);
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
  NSString *appTest = [NSTemporaryDirectory() stringByAppendingPathComponent:@"nivovk-shortcut-test.app"];
  [fm removeItemAtPath:appTest error:nil];
  nivoCreateSpotlightShortcutAt(appTest);
  NSString *appExec = [appTest stringByAppendingPathComponent:@"Contents/MacOS/nivovk-launch"];
  NSDictionary *appPlist = [NSDictionary dictionaryWithContentsOfFile:[appTest stringByAppendingPathComponent:@"Contents/Info.plist"]];
  OK([fm isExecutableFileAtPath:appExec] && [appPlist[@"CFBundleExecutable"] isEqual:@"nivovk-launch"] && [appPlist[@"CFBundleIdentifier"] isEqual:@"com.nivogli.nivovk.launcher"]);
  NSString *appScript = [NSString stringWithContentsOfFile:appExec encoding:NSUTF8StringEncoding error:nil];
  OK(nivoShortcutTarget(appScript).length > 0 && [fm isExecutableFileAtPath:nivoShortcutTarget(appScript)]);
  // Broken Cellar target is repaired; a valid target is left alone
  [@"#!/bin/zsh\nexec \"/opt/homebrew/Cellar/nivovk/0.0.1/bin/nivovk\" ui\n" writeToFile:appExec atomically:YES encoding:NSUTF8StringEncoding error:nil];
  nivoRepairSpotlightShortcutAt(appTest);
  appScript = [NSString stringWithContentsOfFile:appExec encoding:NSUTF8StringEncoding error:nil];
  OK([fm isExecutableFileAtPath:nivoShortcutTarget(appScript)] && ![nivoShortcutTarget(appScript) containsString:@"0.0.1"]);
  [@"#!/bin/zsh\nexec \"/bin/sh\" ui\n" writeToFile:appExec atomically:YES encoding:NSUTF8StringEncoding error:nil];
  nivoRepairSpotlightShortcutAt(appTest);
  OK([nivoShortcutTarget([NSString stringWithContentsOfFile:appExec encoding:NSUTF8StringEncoding error:nil]) isEqual:@"/bin/sh"]);
  [fm removeItemAtPath:appTest error:nil];
  // Ratings list fetch is throttled to once a day even when offline (compat.json missing)
  OK(nivoShouldFetchCompat(@{}, NO, 100000.0));
  OK(!nivoShouldFetchCompat(@{@"last_compat_check": @100000.0}, NO, 100500.0));
  OK(nivoShouldFetchCompat(@{@"last_compat_check": @100000.0}, NO, 186401.0));
  OK(!nivoShouldFetchCompat(@{@"auto_check_updates": @NO}, NO, 200000.0));
  // Brand-new games start from clean defaults instead of inheriting the previous game's ctrl.txt
  NSString *ctrlWas = [NSString stringWithContentsOfFile:nivoCtrlPath() encoding:NSUTF8StringEncoding error:nil];
  NSString *actPath = [nivoSupportDir() stringByAppendingPathComponent:@"active_appid"];
  NSString *actWas = [NSString stringWithContentsOfFile:actPath encoding:NSUTF8StringEncoding error:nil];
  [@"game-a-test" writeToFile:actPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
  [@"mode=off\nfg=on\nfps_cap=60\n" writeToFile:nivoCtrlPath() atomically:YES encoding:NSUTF8StringEncoding error:nil];
  nivoSwitchGamePreset(@"game-b-brandnew");
  NSString *bCtrl = [NSString stringWithContentsOfFile:nivoCtrlPath() encoding:NSUTF8StringEncoding error:nil];
  OK([bCtrl containsString:@"fps_cap=0\n"] && [bCtrl containsString:@"fg=off\n"] && [bCtrl containsString:@"mode=on\n"]);
  nivoSwitchGamePreset(@"game-a-test");
  NSString *aCtrl = [NSString stringWithContentsOfFile:nivoCtrlPath() encoding:NSUTF8StringEncoding error:nil];
  OK([aCtrl containsString:@"fps_cap=60\n"] && [aCtrl containsString:@"fg=on\n"] && [aCtrl containsString:@"mode=off\n"]);
  for (NSString *gid in @[@"game-a-test", @"game-b-brandnew"])
    [fm removeItemAtPath:[nivoSupportDir() stringByAppendingFormat:@"/presets/%@.txt", gid] error:nil];
  if (ctrlWas) [ctrlWas writeToFile:nivoCtrlPath() atomically:YES encoding:NSUTF8StringEncoding error:nil];
  if (actWas) [actWas writeToFile:actPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
  // Graphics menu labels are plain-English and pre-launch scan detects deep UE5 DX12 + DLSS files
  OK([[popGfx itemAtIndex:0].title isEqual:@"Vulkan / DX 11 & 12"]);
  OK([[popGfx itemAtIndex:2].title isEqual:@"Legacy (WineD3D)"] && [[popGfx itemAtIndex:3].title isEqual:@"Fallback (Stock Vulkan)"]);
  NSString *probeDir = [NSTemporaryDirectory() stringByAppendingPathComponent:@"nivovk-probe-test"];
  [fm removeItemAtPath:probeDir error:nil];
  NSString *deepDlss = [probeDir stringByAppendingPathComponent:@"Engine/Plugins/Runtime/Nvidia/DLSS/Binaries/ThirdParty/Win64"];
  [fm createDirectoryAtPath:deepDlss withIntermediateDirectories:YES attributes:nil error:nil];
  [fm createDirectoryAtPath:[probeDir stringByAppendingPathComponent:@"Binaries"] withIntermediateDirectories:YES attributes:nil error:nil];
  [@"" writeToFile:[probeDir stringByAppendingPathComponent:@"Binaries/D3D12Core.dll"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
  [@"" writeToFile:[deepDlss stringByAppendingPathComponent:@"nvngx_dlss.dll"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
  NSDictionary *pr = nivoProbeGameFiles(probeDir);
  OK([pr[@"dx12"] boolValue] && [pr[@"dlss"] boolValue] && ![pr[@"vulkan"] boolValue]);
  nivoGameProfile(cfg, @"local-pre-test")[@"dlss_hook"] = @NO;   // on by default, and then there is nothing to suggest
  NSArray *preTips = [self suggestedTipsFor:@{@"appid": @"local-pre-test", @"name": @"PreTest", @"dir": probeDir}];
  OK(preTips.count == 2 && [preTips[0][@"id"] isEqual:@"pre_dx12_d3dmetal"] && [preTips[1][@"id"] isEqual:@"pre_dlss"]);
  // KosmicKrisp last_run (no observed api/upscale) still shows file-based DLSS hint, and low_fps_retina respects fps_cap=30
  NSDictionary *lrWas = cfg[@"last_run"];
  cfg[@"last_run"] = @{@"local-pre-test": @{@"route": @"kosmickrisp", @"play_s": @"240", @"fps": @"30"}};
  NSString *capPreset = [nivoSupportDir() stringByAppendingPathComponent:@"presets/local-pre-test.txt"];
  [fm createDirectoryAtPath:capPreset.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
  [@"fps_cap=30\n" writeToFile:capPreset atomically:YES encoding:NSUTF8StringEncoding error:nil];
  NSArray *kkTips = [self suggestedTipsFor:@{@"appid": @"local-pre-test", @"name": @"PreTest", @"dir": probeDir}];
  BOOL hasPreDlss = NO, hasLowFps = NO;
  for (NSDictionary *t in kkTips) {
    if ([t[@"id"] isEqual:@"pre_dlss"]) hasPreDlss = YES;
    if ([t[@"id"] isEqual:@"low_fps_retina"]) hasLowFps = YES;
  }
  OK(hasPreDlss && !hasLowFps);
  [fm removeItemAtPath:capPreset error:nil];
  cfg[@"last_run"] = lrWas ?: @{};
  [fm removeItemAtPath:probeDir error:nil];
  // Epic MSI ProductCode GUID extraction from system.reg (used to unregister before reinstall/uninstall)
  NSString *regPath = [nivoPrefixDir() stringByAppendingPathComponent:@"system.reg"];
  NSData *regWas = [NSData dataWithContentsOfFile:regPath];
  NSString *fakeReg = @"[Software\\\\Microsoft\\\\Windows\\\\CurrentVersion\\\\Uninstall\\\\{0716D12C-C7A6-4C1B-A5BB-E23B7160250D}]\n"
                      @"\"DisplayName\"=\"Epic Games Launcher\"\n"
                      @"\"ModifyPath\"=str(2):\"MsiExec.exe /X{0716D12C-C7A6-4C1B-A5BB-E23B7160250D}\"\n";
  [fakeReg writeToFile:regPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
  NSArray<NSString *> *epicGuids = nivoFindEpicMsiGuids();
  OK(epicGuids.count == 1 && [epicGuids[0] isEqual:@"{0716D12C-C7A6-4C1B-A5BB-E23B7160250D}"]);
  if (regWas) [regWas writeToFile:regPath atomically:YES]; else [fm removeItemAtPath:regPath error:nil];
  // Battle.net product.db protobuf scanner detects installed games and maps launch codes
  NSString *bnExe = [c stringByAppendingPathComponent:@"Program Files (x86)/Battle.net/Battle.net.exe"];
  NSString *hsDir = [c stringByAppendingPathComponent:@"Program Files (x86)/Hearthstone"];
  NSString *hsExe = [hsDir stringByAppendingPathComponent:@"Hearthstone.exe"];
  NSString *bnDb  = [c stringByAppendingPathComponent:@"ProgramData/Battle.net/Agent/product.db"];
  [fm createDirectoryAtPath:bnExe.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
  [fm createDirectoryAtPath:hsDir withIntermediateDirectories:YES attributes:nil error:nil];
  [fm createDirectoryAtPath:bnDb.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
  [pe writeToFile:bnExe atomically:YES]; [pe writeToFile:hsExe atomically:YES];
  // Protobuf: f1(msg){ f1="hs_beta", f2="hsb", f3(msg){ f1="C:/Program Files (x86)/Hearthstone" }, f4(msg){ f1(msg){ f1=1, f2=1 } } }
  const uint8_t pbEntry[] = {
    0x0a, 59,
      0x0a, 7, 'h','s','_','b','e','t','a',
      0x12, 3, 'h','s','b',
      0x1a, 36, 0x0a, 34, 'C',':','/','P','r','o','g','r','a','m',' ','F','i','l','e','s',' ','(','x','8','6',')','/','H','e','a','r','t','h','s','t','o','n','e',
      0x22, 6, 0x0a, 4, 0x08, 1, 0x10, 1
  };
  [[NSData dataWithBytes:pbEntry length:sizeof(pbEntry)] writeToFile:bnDb atomically:YES];
  NSArray<NSDictionary *> *bnGames = nivoScanBattleNetGames();
  OK(bnGames.count == 1 && [bnGames[0][@"appid"] isEqual:@"bnet-hs_beta"] &&
     [bnGames[0][@"name"] isEqual:@"Hearthstone"] && [bnGames[0][@"bnet"] isEqual:@"WTCG"]);
  [fm removeItemAtPath:bnDb error:nil]; [fm removeItemAtPath:hsDir error:nil]; [fm removeItemAtPath:bnExe.stringByDeletingLastPathComponent error:nil];
  // Wine's lost floating-point mode: corrected once, in place, only where the code is as expected
  NSString *nt = [nivoInstalledWineDir() stringByAppendingPathComponent:@"lib/wine/aarch64-unix/ntdll.so"];
  NSData *ntWas = [NSData dataWithContentsOfFile:nt]; nivoFixWineNtdll(); NSData *ntNow = [NSData dataWithContentsOfFile:nt];
  const uint32_t fpWord[] = {0xd53b4401, 0xd53b4422, 0xb3607c41};
  OK([ntNow rangeOfData:[NSData dataWithBytes:fpWord length:12] options:0 range:NSMakeRange(0, ntNow.length)].location != NSNotFound && ntWas.length);
  OK(nivoRunTask(@"/usr/bin/codesign", @[@"-v", nt], nil, nil) == 0 && [fm isExecutableFileAtPath:nt]);
  nivoFixWineNtdll(); OK([[NSData dataWithContentsOfFile:nt] isEqual:ntNow]);
  // The table of memory names is changed only when Battle.net is there
  const uint8_t wcopy[] = {0x40, 0x40, 8, 8, 8, 8, 0x80, 0x80}, rwrite[] = {0x40, 0x40, 4, 4, 4, 4, 0x80, 0x80};
  BOOL (^has)(const uint8_t *) = ^BOOL(const uint8_t *b) { NSData *d = [NSData dataWithContentsOfFile:nt];
    return [d rangeOfData:[NSData dataWithBytes:b length:8] options:0 range:NSMakeRange(0, d.length)].location != NSNotFound; };
  OK(has(wcopy) && !has(rwrite)); nivoInstallingBattleNet = YES; nivoFixWineNtdll(); nivoInstallingBattleNet = NO; OK(has(rwrite) && !has(wcopy));
  // NivoVK's own parts of Wine: only for the Wine they were built for (they are in build/ after scripts/build_wine_parts.sh)
  NSString *from = [nivoInstalledWineDir() stringByAppendingPathComponent:@"NIVOVK-SOURCE.txt"], *fromWas = [NSString stringWithContentsOfFile:from encoding:NSUTF8StringEncoding error:nil];
  if ([fromWas hasPrefix:@"mach9-v0.8.0"]) { nivoSyncNcrypt(); OK(nivoFindWinePart(@"wineserver") && [[NSData dataWithContentsOfFile:nivoFindWinePart(@"ncrypt.dll")]
    isEqual:[NSData dataWithContentsOfFile:[nivoInstalledWineDir() stringByAppendingPathComponent:@"lib/wine/aarch64-windows/ncrypt.dll"]]]); }
  [@"mach9-v0.4.0\n" writeToFile:from atomically:YES encoding:NSUTF8StringEncoding error:nil]; OK(!nivoFindWinePart(@"wineserver"));
  [fromWas writeToFile:from atomically:YES encoding:NSUTF8StringEncoding error:nil];
  // Games get the Mac's time zone, unless the user set one
  unsetenv("TZ"); nivoSetTimeZone(); OK([NSProcessInfo.processInfo.environment[@"TZ"] isEqual:NSTimeZone.systemTimeZone.name]);
  setenv("TZ", "Asia/Tokyo", 1); nivoSetTimeZone(); OK([NSProcessInfo.processInfo.environment[@"TZ"] isEqual:@"Asia/Tokyo"]); unsetenv("TZ");
  for (NSMenuItem *top in NSApp.mainMenu.itemArray) for (NSMenuItem *i in top.submenu.itemArray)
    if (i.target == self && ![self respondsToSelector:i.action]) { fails++; fprintf(stderr, "FAIL menu: %s\n", i.title.UTF8String); }
  fprintf(stderr, "%s (%d failures)\n", fails ? "FAILED" : "PASS", fails); exit(fails != 0);
}
@end
int main(int argc, const char *argv[]) {
  @autoreleasepool {
    if (argc < 2) return 2;
    testRequireHome();
    NSProcessInfo.processInfo.processName = @"NivoVK";
    [NSApplication.sharedApplication setActivationPolicy:NSApplicationActivationPolicyRegular];
    NivoLauncherApp *d = [[NivoLauncherApp alloc] init];
    NSApp.delegate = d;
    [d performSelector:@selector(test) withObject:nil afterDelay:1];   // not a main-queue block: those would hold back the app's own
    [NSApp run];
  }
  return 0;
}
