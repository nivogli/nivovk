// Drives the real Panel window on a throwaway NIVOVK_HOME and checks every control against ctrl.txt.
// Copyright 2026 Sercan Firat, Nivogli · SPDX-License-Identifier: Apache-2.0
#import <objc/runtime.h>
#define main nivovk_main
#include "../src/nivovk_panel.m"
#undef main
#include "test_home.h"
static int fails;
#define OK(c) do { if (!(c)) { fails++; fprintf(stderr, "FAIL %d: %s\n", __LINE__, #c); } } while (0)
static void spinFor(double s) { [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:s]]; }
@interface NivoPanelController (Test)
@end
@implementation NivoPanelController (Test)
- (NSString *)file { return [NSString stringWithContentsOfFile:ctrlPath encoding:NSUTF8StringEncoding error:nil]; }
- (NSString *)get:(NSString *)k {
  for (NSString *l in [[self file] componentsSeparatedByString:@"\n"]) if ([l hasPrefix:[k stringByAppendingString:@"="]]) return [l substringFromIndex:k.length + 1];
  return nil;
}
- (void)shot:(NSString *)n {
  spinFor(0.6);
  [[NSTask launchedTaskWithLaunchPath:@"/usr/sbin/screencapture" arguments:@[@"-x", @"-o", @"-l", @(win.windowNumber).stringValue,
    [NSProcessInfo.processInfo.arguments[1] stringByAppendingFormat:@"/%@.png", n]]] waitUntilExit];
}
- (void)test {
  OK([lbGame.stringValue isEqual:@"Path of Exile 2"]);
  NSArray *eng = @[@"", @"metalfx", @"mako", @"warp"];
  CGFloat top = NSMaxY(win.frame);
  for (NSInteger i = 0; i < 4; i++) {
    if (![popFg itemAtIndex:i].enabled) { fprintf(stderr, "skip fg %ld (not installed)\n", (long)i); continue; }
    [popFg selectItemAtIndex:i]; [self onChanged:popFg];
    OK([[self get:@"fg"] isEqual:i ? @"on" : @"off"]);
    if (i) OK([[self get:@"fg_engine"] isEqual:eng[(NSUInteger)i]]);
    OK(rowsMako.hidden == (i != 2) && rowWarp.hidden == (i != 3));
  }
  for (NSInteger i = 2; i >= 0; i--) { segWarpFactor.selectedSegment = i; [self onChanged:segWarpFactor]; OK([self get:@"warp_factor"].intValue == i + 2); }
  for (NSInteger i = 0; i < 2; i++) { segMakoFactor.selectedSegment = i; [self onChanged:segMakoFactor]; OK([self get:@"mako_factor"].intValue == (i ? 4 : 2)); }
  NSArray *flow = @[@"0.50", @"0.80", @"1.00"];
  for (NSInteger i = 0; i < 3; i++) { segMakoFlow.selectedSegment = i; [self onChanged:segMakoFlow]; OK([[self get:@"mako_flow"] isEqual:flow[(NSUInteger)i]]); }
  for (NSInteger i = 1; i >= 0; i--) { segMakoRes.selectedSegment = i; [self onChanged:segMakoRes]; OK([[self get:@"mako_res"] isEqual:i ? @"half" : @"full"]); }
  for (NSInteger i = 3; i >= 0; i--) { [popMakoPeriod selectItemAtIndex:i]; [self onChanged:popMakoPeriod]; OK([self get:@"mako_period"].intValue == i + 1); }
  // Real FPS cap: all presets write fps_cap=<N>, tooltip explains real frames, hidden for store apps
  OK([popFpsCap.toolTip containsString:@"real"] && [popFpsCap.toolTip containsString:@"120"]);
  for (NSInteger i = 0; i < 7; i++) { [popFpsCap selectItemAtIndex:i]; [self onChanged:popFpsCap]; OK([self get:@"fps_cap"].intValue == kFpsCaps[i]); }
  [popFpsCap selectItemAtIndex:0]; [self onChanged:popFpsCap]; OK([[self get:@"fps_cap"] isEqual:@"0"] && !rowFpsCap.hidden);
  NSString *appWas = [NSString stringWithContentsOfFile:activeAppPath encoding:NSUTF8StringEncoding error:nil];
  [@"store-epic" writeToFile:activeAppPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
  [self loadGameIfChanged]; [self updateLabels]; OK(rowFpsCap.hidden);
  [appWas writeToFile:activeAppPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
  [self loadGameIfChanged]; [self updateLabels]; OK(!rowFpsCap.hidden);
  segUpscaler.selectedSegment = 0; [self onChanged:segUpscaler]; OK([[self get:@"upscaler"] isEqual:@"metalfx"]);
  if ([segUpscaler isEnabledForSegment:1]) { segUpscaler.selectedSegment = 1; [self onChanged:segUpscaler]; OK([[self get:@"upscaler"] isEqual:@"fsr4"]); }
  OK(rowFsrModel.hidden == !(hasFsrModels && segUpscaler.selectedSegment == 1));
  NSArray *fm = @[@"lite-rg", @"lite", @"full-rg", @"full"];
  for (NSInteger i = 0; i < 4; i++) { [popFsrModel selectItemAtIndex:i]; [self onChanged:popFsrModel]; OK([[self get:@"fsr_model"] isEqual:fm[(NSUInteger)i]]); }
  if (hasFsrModels) [self shot:@"panel-fsr"];
  NSDictionary *sl = @{@"strength": slStr, @"vx_tone": slTone, @"vx_gi": slGi, @"vx_spec": slSpec, @"sat": slSat, @"contrast": slCon, @"detail": slDet};
  for (NSString *k in sl) { NSSlider *s = sl[k]; s.doubleValue = 0.73; [self onChanged:s]; OK([[self get:k] isEqual:@"0.73"]); }
  OK(!btnReset.hidden && !btnResetAne.hidden);
  if (popLut.numberOfItems > 1) {
    slLutStr.doubleValue = 0; [popLut selectItemAtIndex:1]; [self onChanged:popLut];
    OK([[self get:@"lut_str"] isEqual:@"1.00"] && ![[self get:@"lut"] isEqual:@"off"] && !rowLutStr.hidden);
    [self shot:@"panel-all"];
    [popLut selectItemAtIndex:0]; [self onChanged:popLut];
    OK([[self get:@"lut"] isEqual:@"off"] && [[self get:@"lut_str"] isEqual:@"0.00"] && rowLutStr.hidden);
  } else fprintf(stderr, "no LUTs\n");
  slSplit.doubleValue = 0.5; [self onChanged:slSplit]; OK([[self get:@"split"] isEqual:@"0.500"] && [lbSplit.stringValue isEqual:@"50%"]);
  slSplit.doubleValue = 0.0; [self onChanged:slSplit]; OK([[self get:@"split"] isEqual:@"0.000"] && [lbSplit.stringValue isEqual:@"Off"]);
  [self onResetColor:nil];   // must leave NivoANE alone
  OK([[self get:@"sat"] isEqual:@"1.00"] && [[self get:@"detail"] isEqual:@"1.00"] && [[self get:@"vx_tone"] isEqual:@"0.73"] && btnReset.hidden);
  [self onResetAne:nil]; OK([[self get:@"vx_tone"] isEqual:@"1.00"] && [[self get:@"strength"] isEqual:@"1.00"] && btnResetAne.hidden);
  swAne.state = NSControlStateValueOff; [self onChanged:swAne]; OK([[self get:@"mode"] isEqual:@"off"] && rowsAne.hidden);
  [popFg selectItemAtIndex:0]; [self onChanged:popFg];
  spinFor(0.5); OK(fabs(NSMaxY(win.frame) - top) < 1);
  [self shot:@"panel-small"];
  // A change made in the file (by the game side or a preset) shows up, and is not written back differently
  NSString *f = [[self file] stringByReplacingOccurrencesOfString:@"contrast=1.00" withString:@"contrast=1.25"];
  f = [f stringByReplacingOccurrencesOfString:@"fsr_model=full\n" withString:@"fsr_model=unknown\n"];
  f = [f stringByReplacingOccurrencesOfString:@"mode=off" withString:@"mode=on"];
  [f writeToFile:ctrlPath atomically:YES encoding:NSUTF8StringEncoding error:nil]; spinFor(1.3);
  OK(popFsrModel.indexOfSelectedItem == kFsrLite);
  OK(fabs(slCon.doubleValue - 1.25) < 1e-6 && swAne.state == NSControlStateValueOn && !rowsAne.hidden);
  [self writeCtrl]; OK([[self file] isEqual:[f stringByReplacingOccurrencesOfString:@"fsr_model=unknown" withString:@"fsr_model=lite"]]);
  // Why a feature that is on does not run, as the game reports it
  NSString *why = [ctrlPath.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"status.txt"];
  [popFg selectItemAtIndex:3]; [self onChanged:popFg];
  OK(lbFgWhy.hidden && lbAneWhy.hidden);
  [@"nr=metal3\nfg=noupscale\n" writeToFile:why atomically:YES encoding:NSUTF8StringEncoding error:nil]; spinFor(1.3);
  OK(!lbFgWhy.hidden && !lbAneWhy.hidden);
  [self shot:@"panel-why"];
  // Heat and Low Power Mode, whatever this Mac reports now
  Method heat = class_getInstanceMethod(NSProcessInfo.processInfo.class, @selector(thermalState)), low = class_getInstanceMethod(NSProcessInfo.processInfo.class, @selector(isLowPowerModeEnabled));
  __block NSProcessInfoThermalState nowHeat = NSProcessInfoThermalStateFair;
  __block BOOL nowLow = NO;
  IMP heatWas = method_setImplementation(heat, imp_implementationWithBlock(^NSProcessInfoThermalState(id me) { (void)me; return nowHeat; }));
  IMP lowWas = method_setImplementation(low, imp_implementationWithBlock(^BOOL(id me) { (void)me; return nowLow; }));
  [self loadWhy]; OK(lbHeatWhy.hidden && rowHeatWhy.hidden);
  nowLow = YES; [self loadWhy]; OK(!rowHeatWhy.hidden && [lbHeatWhy.stringValue hasPrefix:@"Low Power Mode"]);
  nowHeat = NSProcessInfoThermalStateSerious; [self loadWhy]; OK([lbHeatWhy.stringValue containsString:@"hot"]);
  [self shot:@"panel-heat"];
  method_setImplementation(heat, heatWas); method_setImplementation(low, lowWas); [self loadWhy];
  for (NSView *v in stack.arrangedSubviews) if (!v.hidden) { NSRect r = [v alignmentRectForFrame:v.frame]; OK(NSMaxX(r) <= 320 - 13 && r.origin.x >= 13); }
  [NSFileManager.defaultManager setAttributes:@{NSFileModificationDate: [NSDate dateWithTimeIntervalSinceNow:-60]} ofItemAtPath:why error:nil];
  spinFor(1.3); OK(lbFgWhy.hidden && lbAneWhy.hidden);
  fprintf(stderr, "%s (%d failures)\n", fails ? "FAILED" : "PASS", fails); exit(fails != 0);
}
@end
int main(int argc, const char *argv[]) {
  @autoreleasepool {
    if (argc < 2) return 2;
    testRequireHome();
    [NSApplication.sharedApplication setActivationPolicy:NSApplicationActivationPolicyRegular];
    NivoPanelController *d = [[NivoPanelController alloc] init];
    NSApp.delegate = d;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [d performSelector:@selector(test)]; });
    [NSApp run];
  }
  return 0;
}
