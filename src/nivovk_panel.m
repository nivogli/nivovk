// NivoVK Panel — Slim floating dark macOS live control HUD
// Copyright 2026 Sercan Firat (Nivogli) · SPDX-License-Identifier: Apache-2.0
//
// Controls (zero preset bar, zero dev/debug bloat):
//   - Upscaler:         MetalFX | FSR 4.1.2 (unlocked after Get FSR 4… in the Launcher)
//   - Frame Gen:        Off | MFX 2× | ANR 2× | MAKO FG (MAKO FG by Eugenio Segala, optional download)
//   - Open NivoANE v1.0: Off | On + Strength, Tone, GI/AO, Specular
//   - Color & Clarity:  Saturation, Contrast, Detail (+ Reset)
//   - LUT (.cube):      Picker + Open Folder + Strength

#import <Cocoa/Cocoa.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

@interface NivoStickyPanel : NSPanel
@end
@implementation NivoStickyPanel
- (void)cancelOperation:(id)sender { (void)sender; /* Ignore Esc so it never closes the panel */ }
@end

@interface NivoPanelController : NSObject <NSApplicationDelegate, NSWindowDelegate> {
  NSPanel *win;
  NSString *ctrlPath;
  NSString *lutDir;
  NSString *backendPath;
  NSString *activeAppPath;
  NSString *presetsDir;
  NSString *activeBackend;
  BOOL hasFsr4;
  BOOL hasAnr;   // ANR 2x needs the AMD ANR add-on runtime (build/anr_runtime_v20 in the FSR 4 root)
  BOOL hasMako;  // MAKO FG by Eugenio Segala (optional macOS runtime in Application Support/NivoVK/mako-fg)

  NSButton *btnPin;
  NSSegmentedControl *segUpscaler, *segFg, *segMakoFactor, *segMakoFlow, *segMakoPeriod, *segAneMode;
  NSSlider *slStr, *slTone, *slGi, *slSpec;
  NSSlider *slSat, *slCon, *slDet;
  NSPopUpButton *popLut;
  NSMutableArray<NSString *> *lutNames;
  NSSlider *slLutStr;

  NSTextField *lbStr, *lbTone, *lbGi, *lbSpec;
  NSTextField *lbSat, *lbCon, *lbDet, *lbLutStr, *lbStatus;

  NSTimer *syncTimer;
  ino_t lastIno;
  time_t lastMtSec;
  long lastMtNsec;
  BOOL loading;
}
@end

@implementation NivoPanelController

- (NSTextField *)makeLabel:(NSString *)txt frame:(NSRect)f align:(NSTextAlignment)al size:(CGFloat)sz bold:(BOOL)b {
  NSTextField *t = [[NSTextField alloc] initWithFrame:f];
  t.stringValue = txt; t.editable = NO; t.selectable = NO; t.bezeled = NO; t.drawsBackground = NO;
  t.alignment = al;
  t.font = b ? [NSFont boldSystemFontOfSize:sz] : [NSFont monospacedDigitSystemFontOfSize:sz weight:NSFontWeightRegular];
  t.textColor = b ? [NSColor colorWithWhite:0.93 alpha:1.0] : [NSColor colorWithWhite:0.78 alpha:1.0];
  return t;
}

- (void)addSliderRow:(NSView *)v y:(CGFloat)y title:(NSString *)title min:(double)mn max:(double)mx val:(double)val tag:(NSInteger)tag slider:(NSSlider * __strong *)outS label:(NSTextField * __strong *)outL {
  [v addSubview:[self makeLabel:title frame:NSMakeRect(14, y + 2, 102, 16) align:NSTextAlignmentLeft size:11 bold:NO]];
  NSSlider *sl = [[NSSlider alloc] initWithFrame:NSMakeRect(118, y + 1, 178, 18)];
  sl.minValue = mn; sl.maxValue = mx; sl.doubleValue = val; sl.continuous = YES; sl.controlSize = NSControlSizeSmall;
  sl.target = self; sl.action = @selector(onChanged:); sl.tag = tag;
  [v addSubview:sl];
  NSTextField *lb = [self makeLabel:@"" frame:NSMakeRect(300, y + 2, 46, 16) align:NSTextAlignmentRight size:11 bold:NO];
  [v addSubview:lb];
  *outS = sl; *outL = lb;
}

- (void)seedDefaultLuts {
  NSString *selfDir = [[[[NSBundle mainBundle] executablePath] stringByResolvingSymlinksInPath] stringByDeletingLastPathComponent];
  NSArray<NSString *> *srcDirs = @[
    [[selfDir stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"luts"],
    [[selfDir stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"share/nivovk/luts"],
  ];
  NSFileManager *fm = [NSFileManager defaultManager];
  [fm createDirectoryAtPath:lutDir withIntermediateDirectories:YES attributes:nil error:nil];
  for (NSString *sd in srcDirs) {
    NSArray<NSString *> *files = [fm contentsOfDirectoryAtPath:sd error:nil];
    if (!files.count) continue;
    for (NSString *f in files) {
      if (![[f.pathExtension lowercaseString] isEqualToString:@"cube"]) continue;
      NSString *dst = [lutDir stringByAppendingPathComponent:f];
      if (![fm fileExistsAtPath:dst]) {
        [fm copyItemAtPath:[sd stringByAppendingPathComponent:f] toPath:dst error:nil];
      }
    }
    break;
  }
}

- (void)scanLuts {
  [self seedDefaultLuts];
  NSString *prev = (popLut && popLut.indexOfSelectedItem >= 0 && popLut.indexOfSelectedItem < (NSInteger)lutNames.count)
                     ? lutNames[popLut.indexOfSelectedItem] : @"off";
  lutNames = [NSMutableArray arrayWithObject:@"off"];
  NSArray *files = [[[NSFileManager defaultManager] contentsOfDirectoryAtPath:lutDir error:nil]
                     sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
  for (NSString *f in files) {
    if ([[f.pathExtension lowercaseString] isEqualToString:@"cube"]) {
      [lutNames addObject:[f stringByDeletingPathExtension]];
    }
  }
  if (popLut) {
    [popLut removeAllItems];
    [popLut addItemWithTitle:@"Off"];
    for (NSUInteger i = 1; i < lutNames.count; i++) {
      [popLut addItemWithTitle:lutNames[i]];
    }
    NSUInteger idx = [lutNames indexOfObject:prev];
    [popLut selectItemAtIndex:(idx == NSNotFound ? 0 : (NSInteger)idx)];
  }
}

- (void)updateLabels {
  lbStr.stringValue    = [NSString stringWithFormat:@"%.2f", slStr.doubleValue];
  lbTone.stringValue   = [NSString stringWithFormat:@"%.2f", slTone.doubleValue];
  lbGi.stringValue     = [NSString stringWithFormat:@"%.2f", slGi.doubleValue];
  lbSpec.stringValue   = [NSString stringWithFormat:@"%.2f", slSpec.doubleValue];
  lbSat.stringValue    = [NSString stringWithFormat:@"%.2f", slSat.doubleValue];
  lbCon.stringValue    = [NSString stringWithFormat:@"%.2f", slCon.doubleValue];
  lbDet.stringValue    = [NSString stringWithFormat:@"%.2f", slDet.doubleValue];
  lbLutStr.stringValue = [NSString stringWithFormat:@"%.2f", slLutStr.doubleValue];

  // Only Mach9 Stock KK swaps out NivoVK's KosmicKrisp; D3DMetal 4 / WineD3D only override DirectX,
  // so Vulkan games (and dual-API games running Vulkan) still use NivoVK KosmicKrisp live controls.
  BOOL kkActive = ![activeBackend isEqualToString:@"mach9_kk"];
  BOOL isD3dMetal = [activeBackend isEqualToString:@"d3dmetal"];
  segUpscaler.enabled = kkActive;
  segFg.enabled = kkActive;
  segAneMode.enabled = kkActive;
  popLut.enabled = kkActive;
  slSat.enabled = kkActive;
  slCon.enabled = kkActive;
  slDet.enabled = kkActive;

  BOOL aneOn = kkActive && (segAneMode.selectedSegment == 1);
  slStr.enabled = aneOn; slTone.enabled = aneOn; slGi.enabled = aneOn; slSpec.enabled = aneOn;
  BOOL makoOn = kkActive && (segFg.selectedSegment == 3 && hasMako);
  segMakoFactor.enabled = makoOn;
  segMakoFlow.enabled   = makoOn;
  segMakoPeriod.enabled = makoOn;
  BOOL lutOn = kkActive && (popLut.indexOfSelectedItem > 0);
  slLutStr.enabled = lutOn;

  if (!kkActive) {
    win.title = @"NivoVK Panel — Mach9 Stock KK (Inactive)";
    lbStatus.stringValue = @"Mach9 Stock KK — NivoVK hooks disabled";
    lbStatus.textColor = [NSColor colorWithRed:0.95 green:0.72 blue:0.35 alpha:1.0];
  } else if (isD3dMetal) {
    win.title = @"NivoVK Panel (D3DMetal 4 / Vulkan)";
    lbStatus.stringValue = @"D3DMetal 4 · FSR 4 + MAKO FG + NivoANE active";
    lbStatus.textColor = [NSColor colorWithRed:0.95 green:0.78 blue:0.42 alpha:1.0];
  } else {
    win.title = @"NivoVK Panel";
    lbStatus.textColor = [NSColor colorWithWhite:0.58 alpha:1.0];
  }
}

- (void)loadBackendIfChanged {
  NSString *raw = [NSString stringWithContentsOfFile:backendPath encoding:NSUTF8StringEncoding error:nil];
  NSString *be = raw ? [[raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString] : @"auto";
  if (!be.length) be = @"auto";
  if (![be isEqualToString:activeBackend ?: @""]) {
    activeBackend = be;
    [self updateLabels];
  }
}

- (void)loadCtrlIfChanged {
  struct stat st;
  if (stat(ctrlPath.UTF8String, &st) != 0) return;
  if (st.st_ino == lastIno && st.st_mtimespec.tv_sec == lastMtSec && st.st_mtimespec.tv_nsec == lastMtNsec) return;
  lastIno = st.st_ino; lastMtSec = st.st_mtimespec.tv_sec; lastMtNsec = st.st_mtimespec.tv_nsec;

  NSString *txt = [NSString stringWithContentsOfFile:ctrlPath encoding:NSUTF8StringEncoding error:nil];
  if (!txt) return;
  loading = YES;

  BOOL fgOn = NO;
  NSString *fgEngVal = @"metalfx";
  for (NSString *raw in [txt componentsSeparatedByString:@"\n"]) {
    NSString *line = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSRange eq = [line rangeOfString:@"="];
    if (eq.location == NSNotFound) continue;
    NSString *k = [line substringToIndex:eq.location];
    NSString *val = [line substringFromIndex:eq.location + 1];

    if ([k isEqualToString:@"mode"]) segAneMode.selectedSegment = [val isEqualToString:@"on"] ? 1 : 0;
    else if ([k isEqualToString:@"upscaler"]) segUpscaler.selectedSegment = ([val isEqualToString:@"fsr4"] && hasFsr4) ? 1 : 0;
    else if ([k isEqualToString:@"fg"]) fgOn = ([val isEqualToString:@"on"] || val.intValue != 0);
    else if ([k isEqualToString:@"fg_engine"]) fgEngVal = val;
    else if ([k isEqualToString:@"mako_factor"]) segMakoFactor.selectedSegment = (val.intValue == 4) ? 1 : 0;
    else if ([k isEqualToString:@"mako_flow"]) {
      double fv = val.doubleValue;
      segMakoFlow.selectedSegment = (fv < 0.65) ? 0 : ((fv < 0.90) ? 1 : 2);
    }
    else if ([k isEqualToString:@"mako_period"]) segMakoPeriod.selectedSegment = MIN(3, MAX(0, val.intValue - 1));
    else if ([k isEqualToString:@"strength"]) slStr.doubleValue = MIN(1.0, MAX(0.0, val.doubleValue));
    else if ([k isEqualToString:@"vx_tone"])  slTone.doubleValue = MIN(1.5, MAX(0.0, val.doubleValue));
    else if ([k isEqualToString:@"vx_gi"])    slGi.doubleValue = MIN(1.5, MAX(0.0, val.doubleValue));
    else if ([k isEqualToString:@"vx_spec"])  slSpec.doubleValue = MIN(1.5, MAX(0.0, val.doubleValue));
    else if ([k isEqualToString:@"sat"])      slSat.doubleValue = MIN(1.5, MAX(0.5, val.doubleValue));
    else if ([k isEqualToString:@"contrast"]) slCon.doubleValue = MIN(1.5, MAX(0.5, val.doubleValue));
    else if ([k isEqualToString:@"detail"])   slDet.doubleValue = MIN(1.5, MAX(0.0, val.doubleValue));
    else if ([k isEqualToString:@"lut"]) {
      NSUInteger idx = [lutNames indexOfObject:val];
      [popLut selectItemAtIndex:(idx == NSNotFound ? 0 : (NSInteger)idx)];
    } else if ([k isEqualToString:@"lut_str"]) {
      slLutStr.doubleValue = MIN(1.0, MAX(0.0, val.doubleValue));
    }
  }
  if (!fgOn) segFg.selectedSegment = 0;
  else if ([fgEngVal isEqualToString:@"mako"] && hasMako) segFg.selectedSegment = 3;
  else if ([fgEngVal isEqualToString:@"anr"] && hasAnr) segFg.selectedSegment = 2;
  else segFg.selectedSegment = 1;
  [self updateLabels];
  loading = NO;
}

- (void)writeCtrl {
  if (loading) return;
  [self updateLabels];

  NSString *dir = [ctrlPath stringByDeletingLastPathComponent];
  [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];

  BOOL fgOn = (segFg.selectedSegment > 0);
  NSString *fgEng = @"metalfx";
  if (segFg.selectedSegment == 3 && hasMako) fgEng = @"mako";
  else if (segFg.selectedSegment == 2 && hasAnr) fgEng = @"anr";
  NSString *upscaler = (segUpscaler.selectedSegment == 1 && hasFsr4) ? @"fsr4" : @"metalfx";
  NSInteger li = popLut.indexOfSelectedItem;
  NSString *lval = (li >= 0 && li < (NSInteger)lutNames.count) ? lutNames[li] : @"off";
  static const double kMakoFlows[3] = {0.50, 0.80, 1.00};
  double mflow = (segMakoFlow.selectedSegment >= 0 && segMakoFlow.selectedSegment < 3) ? kMakoFlows[segMakoFlow.selectedSegment] : 0.50;
  int mfactor = (segMakoFactor.selectedSegment == 1) ? 4 : 2;
  int mperiod = (int)(segMakoPeriod.selectedSegment + 1);

  NSMutableString *out = [NSMutableString string];
  [out appendFormat:@"mode=%@\n", segAneMode.selectedSegment == 1 ? @"on" : @"off"];
  [out appendString:@"model=open-ane6\n"];
  [out appendFormat:@"upscaler=%@\n", upscaler];
  [out appendFormat:@"fg_engine=%@\n", fgEng];
  [out appendFormat:@"fg=%@\n", fgOn ? @"on" : @"off"];
  [out appendFormat:@"mako_factor=%d\n", mfactor];
  [out appendFormat:@"mako_flow=%.2f\n", mflow];
  [out appendFormat:@"mako_period=%d\n", mperiod];
  [out appendString:@"fg_slow=100\n"];
  [out appendString:@"placement=post\n"];
  [out appendFormat:@"strength=%.2f\n", slStr.doubleValue];
  [out appendFormat:@"vx_tone=%.2f\n", slTone.doubleValue];
  [out appendFormat:@"vx_gi=%.2f\n", slGi.doubleValue];
  [out appendFormat:@"vx_spec=%.2f\n", slSpec.doubleValue];
  [out appendFormat:@"sat=%.2f\n", slSat.doubleValue];
  [out appendFormat:@"contrast=%.2f\n", slCon.doubleValue];
  [out appendFormat:@"detail=%.2f\n", slDet.doubleValue];
  [out appendFormat:@"lut=%@\n", lval];
  [out appendFormat:@"lut_str=%.2f\n", (li > 0) ? slLutStr.doubleValue : 0.0];

  NSString *tmp = [ctrlPath stringByAppendingString:@".tmp"];
  if ([out writeToFile:tmp atomically:NO encoding:NSUTF8StringEncoding error:nil]) {
    rename(tmp.UTF8String, ctrlPath.UTF8String);
    NSString *appId = [[NSString stringWithContentsOfFile:activeAppPath encoding:NSUTF8StringEncoding error:nil]
                        stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (appId.length > 0) {
      [[NSFileManager defaultManager] createDirectoryAtPath:presetsDir withIntermediateDirectories:YES attributes:nil error:nil];
      NSString *pDst = [presetsDir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.txt", appId]];
      [out writeToFile:pDst atomically:YES encoding:NSUTF8StringEncoding error:nil];
    }
    struct stat st;
    if (stat(ctrlPath.UTF8String, &st) == 0) {
      lastIno = st.st_ino; lastMtSec = st.st_mtimespec.tv_sec; lastMtNsec = st.st_mtimespec.tv_nsec;
    }
    NSString *fgTxt = @"FG Off";
    if (fgOn) {
      if ([fgEng isEqualToString:@"mako"])
        fgTxt = (mfactor == 4) ? @"MAKO 4×" : @"MAKO 2×";
      else
        fgTxt = [fgEng isEqualToString:@"anr"] ? @"ANR 2×" : @"MFX 2×";
    }
    lbStatus.stringValue = [NSString stringWithFormat:@"%@ · %@ · NivoANE %@",
                            [upscaler isEqualToString:@"fsr4"] ? @"FSR 4.1.2" : @"MetalFX",
                            fgTxt,
                            segAneMode.selectedSegment == 1 ? @"ON" : @"OFF"];
  }
}

- (void)onChanged:(id)sender { (void)sender; [self writeCtrl]; }

- (void)onResetColor:(id)sender {
  (void)sender;
  slStr.doubleValue = 1.0;
  slTone.doubleValue = 1.0;
  slGi.doubleValue = 1.0;
  slSpec.doubleValue = 1.0;
  slSat.doubleValue = 1.0;
  slCon.doubleValue = 1.0;
  slDet.doubleValue = 1.0;
  [self writeCtrl];
}

- (void)onOpenLutFolder:(id)sender {
  (void)sender;
  [[NSWorkspace sharedWorkspace] openURL:[NSURL fileURLWithPath:lutDir]];
  [self scanLuts];
}

- (void)onOpenSupport:(id)sender {
  (void)sender;
  [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:@"https://ko-fi.com/nivogli"]];
}

- (void)onPin:(id)sender {
  (void)sender;
  win.level = (btnPin.state == NSControlStateValueOn) ? NSFloatingWindowLevel : NSNormalWindowLevel;
}

- (void)applicationDidFinishLaunching:(NSNotification *)n {
  (void)n;
  const char *envHome = getenv("NIVOVK_HOME");
  NSString *support = (envHome && envHome[0]) ? @(envHome)
                        : [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/NivoVK"];
  const char *envCtrl = getenv("MESA_KK_NR_CTRL");
  ctrlPath = (envCtrl && envCtrl[0]) ? @(envCtrl) : [support stringByAppendingPathComponent:@"ctrl.txt"];
  const char *envLut = getenv("NIVOVK_LUTS_DIR");
  lutDir = (envLut && envLut[0]) ? @(envLut) : [support stringByAppendingPathComponent:@"luts"];
  backendPath = [support stringByAppendingPathComponent:@"active_backend"];
  activeAppPath = [support stringByAppendingPathComponent:@"active_appid"];
  presetsDir = [support stringByAppendingPathComponent:@"presets"];
  activeBackend = @"auto";

  NSString *fsrMeta = [support stringByAppendingPathComponent:@"fsr4/fsr4_meta.json"];
  const char *fsrLibEnv = getenv("MESA_KK_FSR4_LIB");
  // Same library order as the launcher: env, then the copy Get FSR 4… builds on this Mac.
  NSString *builtLib = [support stringByAppendingPathComponent:@"fsr4/lib/libfsr4_kk.dylib"];
  NSString *fsrLib = (fsrLibEnv && fsrLibEnv[0]) ? @(fsrLibEnv) : builtLib;
  const char *fsrRoot = getenv("FSR4_ROOT");
  BOOL hasFsrRuntime = [[NSFileManager defaultManager] fileExistsAtPath:fsrLib];
  hasFsr4 = hasFsrRuntime && ([[NSFileManager defaultManager] fileExistsAtPath:fsrMeta] || (fsrRoot && fsrRoot[0]));

  // Same FSR 4 root order as the launcher: FSR4_ROOT, then the downloaded copy.
  hasAnr = NO;
  if (hasFsr4) {
    NSMutableArray<NSString *> *roots = [NSMutableArray array];
    if (fsrRoot && fsrRoot[0]) [roots addObject:@(fsrRoot)];
    [roots addObjectsFromArray:@[
      [support stringByAppendingPathComponent:@"fsr4/fsr4-mac-v4.2-crossover"]]];
    for (NSString *r in roots) {
      if (![[NSFileManager defaultManager] fileExistsAtPath:r]) continue;
      hasAnr = [[NSFileManager defaultManager] fileExistsAtPath:[r stringByAppendingPathComponent:@"build/anr_runtime_v20"]];
      break;
    }
  }

  const char *makoEnv = getenv("NIVOVK_MAKO_HOST");
  NSString *makoHost = (makoEnv && makoEnv[0]) ? @(makoEnv)
                       : [support stringByAppendingPathComponent:@"mako-fg/MAKOFGHost.xpc/Contents/MacOS/mako-fg-host"];
  hasMako = [[NSFileManager defaultManager] isExecutableFileAtPath:makoHost];

  const CGFloat W = 360.0, H = 508.0;
  win = [[NivoStickyPanel alloc] initWithContentRect:NSMakeRect(80, 320, W, H)
                                           styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskUtilityWindow | NSWindowStyleMaskNonactivatingPanel)
                                             backing:NSBackingStoreBuffered defer:NO];
  win.title = @"NivoVK Panel";
  win.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
  win.backgroundColor = [NSColor colorWithRed:0.11 green:0.11 blue:0.13 alpha:0.96];
  win.level = NSFloatingWindowLevel;
  win.hidesOnDeactivate = NO;
  win.floatingPanel = YES;
  win.becomesKeyOnlyIfNeeded = YES;
  win.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary;
  win.delegate = self;

  NSView *v = win.contentView;
  CGFloat y = H - 30.0;

  // Header: Upscaler & Frame Gen + Pin
  [v addSubview:[self makeLabel:@"Upscaler & Frame Gen" frame:NSMakeRect(14, y, 220, 16) align:NSTextAlignmentLeft size:11 bold:YES]];
  btnPin = [[NSButton alloc] initWithFrame:NSMakeRect(W - 62, y - 2, 50, 20)];
  btnPin.buttonType = NSButtonTypeSwitch; btnPin.title = @"Pin"; btnPin.state = NSControlStateValueOn;
  btnPin.controlSize = NSControlSizeSmall; btnPin.target = self; btnPin.action = @selector(onPin:);
  [v addSubview:btnPin];

  y -= 28;
  [v addSubview:[self makeLabel:@"Upscaler" frame:NSMakeRect(14, y + 3, 100, 16) align:NSTextAlignmentLeft size:11 bold:NO]];
  segUpscaler = [NSSegmentedControl segmentedControlWithLabels:@[@"MetalFX", @"FSR 4.1.2"]
                                                  trackingMode:NSSegmentSwitchTrackingSelectOne
                                                        target:self action:@selector(onChanged:)];
  segUpscaler.frame = NSMakeRect(118, y + 1, 228, 20); segUpscaler.controlSize = NSControlSizeSmall;
  segUpscaler.selectedSegment = 0;
  [segUpscaler setEnabled:hasFsr4 forSegment:1];
  if (!hasFsr4) segUpscaler.toolTip = @"Click Get FSR 4… in the NivoVK Launcher to unlock";
  [v addSubview:segUpscaler];

  y -= 26;
  [v addSubview:[self makeLabel:@"Frame Gen" frame:NSMakeRect(14, y + 3, 86, 16) align:NSTextAlignmentLeft size:11 bold:NO]];
  segFg = [NSSegmentedControl segmentedControlWithLabels:@[@"Off", @"MFX 2×", @"ANR 2×", @"MAKO FG"]
                                            trackingMode:NSSegmentSwitchTrackingSelectOne
                                                  target:self action:@selector(onChanged:)];
  segFg.frame = NSMakeRect(102, y + 1, 244, 20); segFg.controlSize = NSControlSizeSmall;
  segFg.selectedSegment = 0;
  [segFg setEnabled:hasAnr forSegment:2];
  [segFg setEnabled:hasMako forSegment:3];
  segFg.toolTip = hasMako
    ? @"MAKO FG by Eugenio Segala (enable MAKO FG in the NivoVK Launcher before Play)"
    : @"Click Get MAKO… in the NivoVK Launcher (MAKO FG by Eugenio Segala, non-commercial terms)";
  [v addSubview:segFg];

  y -= 24;
  [v addSubview:[self makeLabel:@"MAKO Factor" frame:NSMakeRect(14, y + 3, 100, 16) align:NSTextAlignmentLeft size:11 bold:NO]];
  segMakoFactor = [NSSegmentedControl segmentedControlWithLabels:@[@"2×", @"4×"]
                                                    trackingMode:NSSegmentSwitchTrackingSelectOne
                                                          target:self action:@selector(onChanged:)];
  segMakoFactor.frame = NSMakeRect(118, y + 1, 228, 20); segMakoFactor.controlSize = NSControlSizeSmall;
  segMakoFactor.selectedSegment = 0;
  [v addSubview:segMakoFactor];

  y -= 24;
  [v addSubview:[self makeLabel:@"MAKO Flow" frame:NSMakeRect(14, y + 3, 100, 16) align:NSTextAlignmentLeft size:11 bold:NO]];
  segMakoFlow = [NSSegmentedControl segmentedControlWithLabels:@[@"0.5", @"0.8", @"1.0"]
                                                  trackingMode:NSSegmentSwitchTrackingSelectOne
                                                        target:self action:@selector(onChanged:)];
  segMakoFlow.frame = NSMakeRect(118, y + 1, 228, 20); segMakoFlow.controlSize = NSControlSizeSmall;
  segMakoFlow.selectedSegment = 2;
  [v addSubview:segMakoFlow];

  y -= 24;
  [v addSubview:[self makeLabel:@"MAKO Period" frame:NSMakeRect(14, y + 3, 100, 16) align:NSTextAlignmentLeft size:11 bold:NO]];
  segMakoPeriod = [NSSegmentedControl segmentedControlWithLabels:@[@"Qual", @"Bal", @"Perf", @"Extra"]
                                                    trackingMode:NSSegmentSwitchTrackingSelectOne
                                                          target:self action:@selector(onChanged:)];
  segMakoPeriod.frame = NSMakeRect(118, y + 1, 228, 20); segMakoPeriod.controlSize = NSControlSizeSmall;
  segMakoPeriod.selectedSegment = 0;
  [v addSubview:segMakoPeriod];

  // Open NivoANE v1.0
  y -= 30;
  [v addSubview:[self makeLabel:@"Open NivoANE v1.0" frame:NSMakeRect(14, y + 3, 160, 16) align:NSTextAlignmentLeft size:11 bold:YES]];
  segAneMode = [NSSegmentedControl segmentedControlWithLabels:@[@"Off", @"On"]
                                                 trackingMode:NSSegmentSwitchTrackingSelectOne
                                                       target:self action:@selector(onChanged:)];
  segAneMode.frame = NSMakeRect(226, y + 1, 120, 20); segAneMode.controlSize = NSControlSizeSmall;
  segAneMode.selectedSegment = 1;
  [v addSubview:segAneMode];

  y -= 24; [self addSliderRow:v y:y title:@"Strength" min:0.0 max:1.0 val:1.0 tag:1 slider:&slStr label:&lbStr];
  y -= 23; [self addSliderRow:v y:y title:@"Tone"     min:0.0 max:1.5 val:1.0 tag:2 slider:&slTone label:&lbTone];
  y -= 23; [self addSliderRow:v y:y title:@"GI / AO"  min:0.0 max:1.5 val:1.0 tag:3 slider:&slGi label:&lbGi];
  y -= 23; [self addSliderRow:v y:y title:@"Specular" min:0.0 max:1.5 val:1.0 tag:4 slider:&slSpec label:&lbSpec];

  // Color & Clarity
  y -= 28;
  [v addSubview:[self makeLabel:@"Color & Clarity" frame:NSMakeRect(14, y + 2, 160, 16) align:NSTextAlignmentLeft size:11 bold:YES]];
  NSButton *btnReset = [[NSButton alloc] initWithFrame:NSMakeRect(W - 68, y, 54, 18)];
  btnReset.title = @"Reset"; btnReset.bezelStyle = NSBezelStyleRounded; btnReset.controlSize = NSControlSizeMini;
  btnReset.target = self; btnReset.action = @selector(onResetColor:);
  [v addSubview:btnReset];

  y -= 24; [self addSliderRow:v y:y title:@"Saturation" min:0.5 max:1.5 val:1.0 tag:5 slider:&slSat label:&lbSat];
  y -= 23; [self addSliderRow:v y:y title:@"Contrast"   min:0.5 max:1.5 val:1.0 tag:6 slider:&slCon label:&lbCon];
  y -= 23; [self addSliderRow:v y:y title:@"Detail"     min:0.0 max:1.5 val:1.0 tag:7 slider:&slDet label:&lbDet];

  // LUT (.cube)
  y -= 28;
  [v addSubview:[self makeLabel:@"LUT (.cube)" frame:NSMakeRect(14, y + 2, 120, 16) align:NSTextAlignmentLeft size:11 bold:YES]];
  NSButton *btnFolder = [[NSButton alloc] initWithFrame:NSMakeRect(W - 92, y, 78, 18)];
  btnFolder.title = @"Open Folder"; btnFolder.bezelStyle = NSBezelStyleRounded; btnFolder.controlSize = NSControlSizeMini;
  btnFolder.target = self; btnFolder.action = @selector(onOpenLutFolder:);
  [v addSubview:btnFolder];

  y -= 25;
  [v addSubview:[self makeLabel:@"Active LUT" frame:NSMakeRect(14, y + 3, 100, 16) align:NSTextAlignmentLeft size:11 bold:NO]];
  popLut = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(116, y, 232, 22) pullsDown:NO];
  popLut.controlSize = NSControlSizeSmall;
  popLut.target = self; popLut.action = @selector(onChanged:);
  [v addSubview:popLut];
  [self scanLuts];

  y -= 24; [self addSliderRow:v y:y title:@"LUT Strength" min:0.0 max:1.0 val:0.0 tag:8 slider:&slLutStr label:&lbLutStr];

  // Footer
  lbStatus = [self makeLabel:@"Ready" frame:NSMakeRect(14, 10, W - 134, 16) align:NSTextAlignmentLeft size:10 bold:NO];
  lbStatus.textColor = [NSColor colorWithWhite:0.58 alpha:1.0];
  [v addSubview:lbStatus];

  NSButton *btnSupport = [[NSButton alloc] initWithFrame:NSMakeRect(W - 114, 8, 100, 18)];
  btnSupport.title = @"☕ Support"; btnSupport.bezelStyle = NSBezelStyleRounded; btnSupport.controlSize = NSControlSizeMini;
  btnSupport.target = self; btnSupport.action = @selector(onOpenSupport:);
  [v addSubview:btnSupport];

  if ([[NSFileManager defaultManager] fileExistsAtPath:ctrlPath]) {
    [self loadCtrlIfChanged];
  } else {
    [self writeCtrl];
  }
  [self loadBackendIfChanged];
  [self updateLabels];

  syncTimer = [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *t) {
    (void)t;
    [self loadCtrlIfChanged];
    [self loadBackendIfChanged];
  }];

  [win makeKeyAndOrderFront:nil];
  [NSApp activateIgnoringOtherApps:YES];
}

- (void)windowWillClose:(NSNotification *)n {
  if (n.object == win) [NSApp terminate:nil];
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)app {
  (void)app;
  return NO;
}

// Cmd-Tab / Dock click: bring the panel back even after it was closed or minimised.
- (BOOL)applicationShouldHandleReopen:(NSApplication *)app hasVisibleWindows:(BOOL)flag {
  (void)app; (void)flag;
  if (win.miniaturized) [win deminiaturize:nil];
  [win makeKeyAndOrderFront:nil];
  return YES;
}

@end

int main(int argc, const char *argv[]) {
  (void)argc; (void)argv;
  @autoreleasepool {
    NSApplication *app = [NSApplication sharedApplication];
    // Regular app: shows in Cmd-Tab and the Dock, so it can be reached over a fullscreen game.
    [app setActivationPolicy:NSApplicationActivationPolicyRegular];
    NSString *selfDir = [[[[NSBundle mainBundle] executablePath] stringByResolvingSymlinksInPath] stringByDeletingLastPathComponent];
    for (NSString *p in @[
           [[selfDir stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"assets/nivovk-icon.png"],
           [[selfDir stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"share/nivovk/assets/nivovk-icon.png"]]) {
      NSImage *icon = [[NSImage alloc] initWithContentsOfFile:p];
      if (icon) { app.applicationIconImage = icon; break; }
    }
    NivoPanelController *del = [[NivoPanelController alloc] init];
    app.delegate = del;
    [app run];
  }
  return 0;
}
