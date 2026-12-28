// Tested games (compat/known.json) and the Ray tracing option. Makes its own empty settings folder and never uses yours.
// Copyright 2026 Sercan Firat, Nivogli · SPDX-License-Identifier: Apache-2.0
// build: see `make known-test`. With an output folder as argument it also opens the window and takes pictures of it.
#define main nivovk_main
#include "../src/nivovk_launcher.m"
#undef main

static int fails;
#define OK(c) do { if (!(c)) { fails++; fprintf(stderr, "FAIL %d: %s\n", __LINE__, #c); } } while (0)

static NSMutableDictionary *entry(void) {
  return [@{@"name": @"Test Quest", @"key": @"testquest", @"ids": @[@"steam:1"], @"rev": @1, @"verdict": @"good",
            @"set": @{@"gfx_backend": @"auto", @"ray_tracing": @NO, @"args": @[@"-vulkan"]},
            @"tested": @{@"nivovk": @"0.5.0", @"chip": @"M5 Pro", @"macos": @"27.2", @"date": @"2026-12-22"}} mutableCopy];
}
static NSData *file(NSArray *known) {
  return [NSJSONSerialization dataWithJSONObject:@{@"version": @1, @"games": @[], @"known": known} options:0 error:nil];
}
static NSArray *load(NSDictionary *e) { return nivoKnownGames(file(@[e]), @"0.5.0", 27); }
static NSDictionary *with(NSString *k, id v) { NSMutableDictionary *e = entry(); e[k] = v; return e; }
static NSDictionary *setTo(NSDictionary *s) { return with(@"set", s); }
static NSDictionary *tip(NSDictionary *k, NSDictionary *game, NSDictionary *p) { return nivoKnownTip(k, game, p, YES, YES, YES); }

static void testList(void) {
  OK(load(entry()).count == 1 && [load(entry())[0][@"set"] count] == 3);
  OK(!nivoKnownGames(nil, @"0.5.0", 27) && !nivoKnownGames([@"{\"version\":1," dataUsingEncoding:NSUTF8StringEncoding], @"0.5.0", 27));
  OK(!nivoKnownGames([@"{\"version\":1,\"games\":[]}" dataUsingEncoding:NSUTF8StringEncoding], @"0.5.0", 27));   // today's list
  OK(nivoCompatGames(file(@[entry()])));   // the ratings are read as before
  // Left out: wrong or missing fields, and entries for another NivoVK or macOS
  for (NSArray *b in @[@[@"key", @1], @[@"key", @""], @[@"ids", @"steam:1"], @[@"rev", @"1"], @[@"verdict", @"great"], @[@"tested", @{}], @[@"note", @1],
                       @[@"note", [@"" stringByPaddingToLength:201 withString:@"x" startingAtIndex:0]], @[@"min_nivovk", @"0.6.0"], @[@"min_nivovk", @6], @[@"macos", @[@26]], @[@"macos", @27]])
    OK(load(with(b[0], b[1])).count == 0);
  OK(nivoKnownGames(file(@[@1, @[], entry()]), @"0.5.0", 27).count == 1);
  OK(load(with(@"min_nivovk", @"0.5.0")).count == 1 && load(with(@"macos", @[@26, @27])).count == 1);
  // A setting this version doesn't know: the rating stays, no half recommendation
  for (NSDictionary *s in @[@{@"gfx_backend": @"auto", @"new": @1}, @{@"gfx_backend": @"dxvk"}, @{@"ray_tracing": @0}, @{@"ray_tracing": @"off"}, @{@"gfx_backend": @YES},
                            @{@"args": @[]}, @{@"args": @[@"a"]}, @{@"args": @[@"-a b"]}, @{@"args": @[@"-a\n"]}, @{@"args": @[@"-1", @"-2", @"-3", @"-4", @"-5"]}]) {
    NSArray *l = load(setTo(s));
    OK(l.count == 1 && !l[0][@"set"] && !tip(l[0], @{}, @{}));
  }
}

static void testCard(void) {
  NSDictionary *k = load(entry())[0];
  NSDictionary *steam = @{@"appid": @"1", @"name": @"x"}, *bnet = @{@"appid": @"bnet-x", @"bnet": @"x"};
  NSMutableDictionary *p = [@{@"gfx_backend": @"d3dmetal", @"ray_tracing": @YES, @"extra_args": @"-skip \"two words\""} mutableCopy];
  NSDictionary *t = tip(k, steam, p);
  OK([t[@"id"] isEqual:@"known:testquest:1"] && [t[@"action"] isEqual:@"known"]);
  OK([t[@"text"] isEqual:@"Tested settings for this game: Ray tracing: off, Graphics: Vulkan / DX 11 & 12, launch argument -vulkan (takes effect next launch)."]);
  nivoKnownApply(p, k[@"set"], NO);
  OK([p[@"ray_tracing"] isEqual:@NO] && [p[@"gfx_backend"] isEqual:@"auto"] && [p[@"extra_args"] isEqual:@"-skip \"two words\" -vulkan"]);
  OK(!tip(k, steam, p));
  nivoKnownApply(p, k[@"set"], NO);
  OK([p[@"extra_args"] isEqual:@"-skip \"two words\" -vulkan"]);   // once is enough
  // Nothing saved counts as the default
  OK(!tip(load(setTo(@{@"gfx_backend": @"auto", @"cpu_emu": @"crossarch", @"shader_compiler": @"air", @"retina": @YES, @"ray_tracing": @NO}))[0], steam, @{}));
  // Epic and Battle.net: their arguments are only named, and never written
  NSMutableDictionary *q = [@{@"ray_tracing": @YES} mutableCopy];
  OK([tip(k, bnet, q)[@"action"] isEqual:@"known"] && [tip(k, bnet, q)[@"text"] containsString:@"Set the launch argument -vulkan in Battle.net."]);
  nivoKnownApply(q, k[@"set"], YES);
  OK(!q[@"extra_args"] && [tip(k, bnet, q)[@"action"] isEqual:@"none"] && [tip(k, @{@"epic": @"x"}, q)[@"text"] containsString:@"in Epic."]);
  // Missing add-ons
  NSDictionary *d = load(setTo(@{@"gfx_backend": @"d3dmetal"}))[0], *m = load(setTo(@{@"mako_fg": @YES}))[0], *c = load(setTo(@{@"cpu_emu": @"crossarch"}))[0];
  NSDictionary *need = nivoKnownTip(d, steam, @{}, NO, YES, YES);
  OK([need[@"action"] isEqual:@"settings"] && ![need[@"id"] isEqual:tip(d, steam, @{})[@"id"]] && [need[@"text"] containsString:@"Game Porting Toolkit"]);
  OK([nivoKnownTip(m, steam, @{}, YES, YES, NO)[@"text"] containsString:@"MAKO FG"] && [nivoKnownTip(c, steam, @{}, YES, NO, YES)[@"action"] isEqual:@"settings"]);
  // Notes: always with a problem, only with the settings when it runs well
  NSMutableDictionary *n = [entry() mutableCopy];
  n[@"note"] = @"Slow menus."; n[@"verdict"] = @"ok";
  OK([tip(load(n)[0], steam, p)[@"text"] isEqual:@"Tested by NivoVK: Playable with problems. Slow menus."]);
  n[@"verdict"] = @"good";
  OK(!tip(load(n)[0], steam, p) && [tip(load(n)[0], steam, @{})[@"text"] hasSuffix:@"(takes effect next launch). Slow menus."]);
  // General suggestions that would go against the entry
  OK(nivoKnownOverrides(k, @{@"id": @"dx12_d3dmetal", @"action": @"gfx"}) && !nivoKnownOverrides(k, @{@"id": @"start_failed", @"action": @"gfx"}));
  OK(!nivoKnownOverrides(k, @{@"id": @"upscale_yes", @"action": @"dlss_on"}) && !nivoKnownOverrides(k, @{@"id": @"low_fps_retina", @"action": @"retina_off"}));
  NSDictionary *r = load(setTo(@{@"retina": @YES, @"dlss_hook": @NO, @"mako_fg": @NO}))[0];
  OK(nivoKnownOverrides(r, @{@"id": @"low_fps_retina", @"action": @"retina_off"}) && nivoKnownOverrides(r, @{@"id": @"pre_dlss", @"action": @"dlss_on"}));
  OK(nivoKnownOverrides(r, @{@"id": @"upscale_no", @"action": @"mako_on"}) && !nivoKnownOverrides(r, @{@"id": @"upscale_yes", @"action": @"panel"}));
  // Ratings say when ray tracing was on
  OK([nivoCompatSettings(@{@"ray_tracing": @YES}, nil) containsString:@"Ray tracing on"] && ![nivoCompatSettings(@{@"ray_tracing": @NO}, nil) containsString:@"Ray"] && ![nivoCompatSettings(@{}, nil) containsString:@"Ray"]);
  OK(nivoIsManagedEnvKey(@"MESA_KK_RT")
     && ![nivoCompatSettings(@{@"ray_tracing": @YES, @"gfx_backend": @"d3dmetal"}, nil) containsString:@"Ray"]);   // changing it restarts a running Steam
  // Metal 3 only counts with D3DMetal
  OK(nivoIsManagedEnvKey(@"D3DM_MTL4") && nivoKnownSetOK(@{@"metal3": @YES}) && !nivoKnownSetOK(@{@"metal3": @"on"}));
  OK([nivoCompatSettings(@{@"metal3": @YES, @"gfx_backend": @"d3dmetal"}, nil) containsString:@"Metal 3"]
     && ![nivoCompatSettings(@{@"metal3": @YES}, nil) containsString:@"Metal 3"]
     && ![nivoCompatSettings(@{@"metal3": @NO, @"gfx_backend": @"d3dmetal"}, nil) containsString:@"Metal 3"]);
}

// Off unless the game needs it. A choice that was made stays, also in settings from before 0.5.1.
static void testRayTracing(void) {
  NSMutableDictionary *c = [@{@"games": [@{@"old": [@{@"hud": @"off"} mutableCopy], @"bnet-aris": [@{@"hud": @"off"} mutableCopy],
                                         @"on": [@{@"ray_tracing": @YES} mutableCopy]} mutableCopy]} mutableCopy];
  OK([nivoGameProfile(c, @"new")[@"ray_tracing"] isEqual:@NO] && [nivoGameProfile(c, @"3017860")[@"ray_tracing"] isEqual:@YES]);
  OK([nivoGameProfile(c, @"old")[@"ray_tracing"] isEqual:@NO] && [nivoGameProfile(c, @"bnet-aris")[@"ray_tracing"] isEqual:@YES]);
  OK([nivoGameProfile(c, @"on")[@"ray_tracing"] isEqual:@YES] && [nivoGameProfile(c, @"old")[@"hud"] isEqual:@"off"]);
  nivoGameProfile(c, @"bnet-aris")[@"ray_tracing"] = @NO;
  OK([nivoGameProfile(c, @"bnet-aris")[@"ray_tracing"] isEqual:@NO]);
}

static void spinFor(double s) { [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:s]]; }

@interface NivoLauncherApp (KnownTest)
@end
@implementation NivoLauncherApp (KnownTest)
- (void)shot:(NSString *)name {
  spinFor(0.6);
  [[NSTask launchedTaskWithLaunchPath:@"/usr/sbin/screencapture" arguments:@[@"-x", @"-o", @"-l", @(win.windowNumber).stringValue,
    [NSProcessInfo.processInfo.arguments[1] stringByAppendingFormat:@"/%@.png", name]]] waitUntilExit];
}
- (NSArray *)tipIds { return [[self suggestedTipsFor:[self selectedGame]] valueForKey:@"id"]; }
- (void)testWindow {
  NSDictionary *g = [self selectedGame];
  OK(g && nivoCompatFor(g, known));
  NSString *app = g[@"appid"];
  if (offerSheet) [self onCloseOffer:nil];
  OK([[self tipIds] containsObject:@"known:testquest:1"] && [lbRating.stringValue isEqual:@"Tested by NivoVK: Runs well"] && !btnRatings.hidden);
  [self shot:@"known-1"];
  // A failed start: first the tested settings, then a report, but no other graphics option
  cfg[@"last_run"] = [@{app: @{@"start_failed": @YES}} mutableCopy];
  OK(![[self tipIds] containsObject:@"start_failed"]);
  [self refreshTip]; [self onApplyTip:nil];
  NSDictionary *p = nivoGameProfile(nivoLoadConfig(), app);
  OK([p[@"ray_tracing"] isEqual:@NO] && [p[@"extra_args"] isEqual:@"-vulkan"] && swRt.state == NSControlStateValueOff && [tfArgs.stringValue isEqual:@"-vulkan"]);
  NSArray *tips = [self suggestedTipsFor:g];
  OK([tips.firstObject[@"action"] isEqual:@"report"] && ![[self tipIds] containsObject:@"known:testquest:1"]);
  [self shot:@"known-2"];
  // The switch
  swRt.state = NSControlStateValueOn; [self onOptionChanged:swRt];
  OK([nivoGameProfile(nivoLoadConfig(), app)[@"ray_tracing"] isEqual:@YES] && [[self tipIds] containsObject:@"known:testquest:1"]);
  for (NSInteger i = 0; i < 4; i++) { [popGfx selectItemAtIndex:i]; [self syncOptions]; OK(swRt.enabled == (i == 0)); }
  [self showSelectedGame];
  // Turned down: gone, and a new rev brings it back
  [self dismissTipId:@"known:testquest:1" forApp:app];
  OK(![[self tipIds] containsObject:@"known:testquest:1"] && [[self tipIds] containsObject:@"start_failed"]);
  known = load(setTo(@{@"gfx_backend": @"d3dmetal"}));   // the Toolkit is missing here
  OK([[self suggestedTipsFor:g].firstObject[@"action"] isEqual:@"settings"] && ![[self tipIds] containsObject:@"start_failed"]);
  known = load(with(@"rev", @2));
  OK([[self tipIds] containsObject:@"known:testquest:2"]);
  compat = @[@{@"name": @"Test Quest", @"key": @"testquest", @"ids": @[], @"reports": @3, @"verdict": @"ok", @"chips": @{}}];
  [self refreshRating];
  OK([lbRating.stringValue isEqual:@"Tested by NivoVK: Runs well · Playable with problems · 3 ratings"] && [lbRating.toolTip containsString:@"M5 Pro, macOS 27.2"]);
  fprintf(stderr, "known_test: %d failed\n", fails);
  [NSFileManager.defaultManager removeItemAtPath:nivoSupportDir() error:nil];
  exit(fails ? 1 : 0);
}
@end

// The old shader cache: sizes and deleting, on folders of its own
static void testShaderCache(void) {
  NSFileManager *fm = NSFileManager.defaultManager;
  NSString *t = [NSTemporaryDirectory() stringByAppendingPathComponent:[@"nivovk-cache-test." stringByAppendingString:NSUUID.UUID.UUIDString]];
  NSString *cache = [t stringByAppendingPathComponent:@"old"], *other = [t stringByAppendingPathComponent:@"other"], *link = [t stringByAppendingPathComponent:@"link"];
  for (NSString *d in @[[cache stringByAppendingPathComponent:@"sub"], other]) [fm createDirectoryAtPath:d withIntermediateDirectories:YES attributes:nil error:nil];
  [[NSMutableData dataWithLength:200000] writeToFile:[cache stringByAppendingPathComponent:@"sub/a"] atomically:YES];
  [[NSMutableData dataWithLength:900000] writeToFile:[other stringByAppendingPathComponent:@"b"] atomically:YES];
  [fm createSymbolicLinkAtPath:[cache stringByAppendingPathComponent:@"out"] withDestinationPath:other error:nil];
  [fm createSymbolicLinkAtPath:link withDestinationPath:other error:nil];
  unsigned long long n = nivoDiskUse(cache);
  OK(n >= 200000 && n < 400000);   // without what the link points to
  OK(nivoDiskUse(nil) == 0 && nivoDiskUse([t stringByAppendingPathComponent:@"none"]) == 0);
  NSString *msg = nil;
  if (nivoFindWineProc(nil, ^BOOL(NSString *exe) { (void)exe; return YES; }, nil)) {
    OK(!nivoDeleteOldShaderCache(cache, &msg) && msg && [fm fileExistsAtPath:cache]);
    printf("a Windows program runs: only the refusal was tested\n");
  } else {
    OK(!nivoDeleteOldShaderCache(link, &msg) && msg && [fm fileExistsAtPath:link]);
    OK(nivoDeleteOldShaderCache(cache, &msg) && ![fm fileExistsAtPath:cache]);
    OK(nivoDeleteOldShaderCache(cache, &msg));   // already gone
  }
  OK([fm fileExistsAtPath:[other stringByAppendingPathComponent:@"b"]]);
  [fm removeItemAtPath:t error:nil];
}

int main(int argc, const char *argv[]) {
  @autoreleasepool {
    char home[] = "/tmp/nivovk-known-test.XXXXXX";
    if (!mkdtemp(home)) return 2;
    setenv("NIVOVK_HOME", home, 1);
    testList();
  testShaderCache();
    testCard();
  testRayTracing();
    if (argc < 2) {
      [NSFileManager.defaultManager removeItemAtPath:@(home) error:nil];
      fprintf(stderr, "known_test: %d failed\n", fails);
      return fails ? 1 : 0;
    }
    NSString *exe = [@(home) stringByAppendingPathComponent:@"game/test.exe"];
    [NSFileManager.defaultManager createDirectoryAtPath:exe.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    [NSData.data writeToFile:exe atomically:YES];
    NSMutableDictionary *c = nivoLoadConfig();
    c[@"auto_check_updates"] = @NO;
    c[@"addons_hidden"] = @[@"fsr4", @"mako", @"gptk"];
    c[@"custom_games"] = @[@{@"appid": @"local-test", @"name": @"Test Quest", @"exe": exe}];
    c[@"last_selected"] = @"local-test";
    nivoSaveConfig(c);
    [file(@[entry()]) writeToFile:nivoCompatFile() atomically:YES];
    [NSApplication.sharedApplication setActivationPolicy:NSApplicationActivationPolicyRegular];
    NivoLauncherApp *d = [[NivoLauncherApp alloc] init];
    NSApp.delegate = d;
    [d performSelector:@selector(testWindow) withObject:nil afterDelay:3];
    [NSApp run];
  }
  return 0;
}
