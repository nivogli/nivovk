// NivoVK Panel — small floating control window for the running game
// Copyright 2026 Sercan Firat (Nivogli) · SPDX-License-Identifier: Apache-2.0
//
// Rows that do not apply (MAKO options, NivoANE sliders, LUT strength) are hidden, and the window
// grows and shrinks with them. Controls:
//   - Upscaler:         MetalFX | FSR 4 with a choice of model (unlocked after Get FSR 4… in the Launcher)
//   - Frame Gen:        Off | MFX 2× | MAKO FG (MAKO FG by Eugenio Segala, optional download)
//                       | NivoFG (NivoVK's own, fg_engine=warp, warp_factor=2, 3 or 4; drivers without it run MetalFX)
//   - Open NivoANE v1.0: Off | On + Strength, Tone, GI/AO, Specular
//   - Color & Clarity:  Saturation, Contrast, Detail (+ Reset)
//   - LUT (.cube):      Picker + Open Folder + Strength

#import "nivo_ui_kit.h"
#include "mako_pin.h"
#include "thermal.h"
#include "phone.h"
#include <libproc.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

@interface NivoStickyPanel : NSPanel
@end
@implementation NivoStickyPanel
- (void)cancelOperation:(id)sender { (void)sender; /* Ignore Esc so it never closes the panel */ }
@end

// Double-click puts a slider back to its default.
@interface NivoSlider : NSSlider
@property(nonatomic) double defaultValue;
@end
@implementation NivoSlider
- (void)mouseDown:(NSEvent *)e {
  if (e.clickCount == 2) { self.doubleValue = _defaultValue; [self sendAction:self.action to:self.target]; }
  else [super mouseDown:e];
}
@end

// A pop-up button that shows its choices in a small window of its own while a game is in front. A macOS menu takes the
// keyboard focus away from the window that has it, even from another program's, and a full-screen game such as DOOM: The
// Dark Ages then minimizes itself. With the panel itself in front, the normal menu opens.
@interface NivoListPanel : NSPanel
@end
@implementation NivoListPanel
- (BOOL)canBecomeKeyWindow { return NO; }
@end

@interface NivoListRow : NSView
@property(nonatomic, strong) NSMenuItem *item;
@property(nonatomic) BOOL checked, hot;
@property(nonatomic, copy) void (^onPick)(NSMenuItem *);
@end
@implementation NivoListRow
- (void)setHot:(BOOL)hot { if (_hot != hot) { _hot = hot; self.needsDisplay = YES; } }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { (void)e; return YES; }
- (void)updateTrackingAreas {
  [super updateTrackingAreas];
  for (NSTrackingArea *t in self.trackingAreas.copy) [self removeTrackingArea:t];
  [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect
                                                     options:NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways | NSTrackingInVisibleRect
                                                       owner:self userInfo:nil]];
}
- (void)mouseEntered:(NSEvent *)e { (void)e; self.hot = _item.enabled && !_item.separatorItem; }
- (void)mouseExited:(NSEvent *)e { (void)e; self.hot = NO; }
- (void)mouseDown:(NSEvent *)e { (void)e; }
- (void)mouseUp:(NSEvent *)e {
  if (!_item.enabled || _item.separatorItem || !NSPointInRect([self convertPoint:e.locationInWindow fromView:nil], self.bounds)) return;
  void (^pick)(NSMenuItem *) = _onPick;
  NSMenuItem *it = _item;
  dispatch_async(dispatch_get_main_queue(), ^{ pick(it); });   // it closes the window that this row is in
}
- (void)drawRect:(NSRect)dirty {
  (void)dirty;
  NSRect b = self.bounds;
  if (_item.separatorItem) {
    [NSColor.separatorColor setFill];
    NSRectFill(NSMakeRect(10, NSMidY(b), b.size.width - 20, 1));
    return;
  }
  if (_hot) {
    [NSColor.controlAccentColor setFill];
    [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b, 5, 0) xRadius:4 yRadius:4] fill];
  }
  NSMutableParagraphStyle *ps = [[NSMutableParagraphStyle alloc] init];
  ps.lineBreakMode = NSLineBreakByTruncatingMiddle;
  NSColor *c = !_item.enabled ? NSColor.disabledControlTextColor : _hot ? NSColor.alternateSelectedControlTextColor : NSColor.labelColor;
  NSDictionary *at = @{NSFontAttributeName: [NSFont menuFontOfSize:NSFont.smallSystemFontSize], NSForegroundColorAttributeName: c,
                       NSParagraphStyleAttributeName: ps};
  CGFloat h = [@"X" sizeWithAttributes:at].height, y = (b.size.height - h) / 2;
  if (_checked) [@"\u2713" drawInRect:NSMakeRect(10, y, 14, h) withAttributes:at];
  [_item.title drawInRect:NSMakeRect(25, y, b.size.width - 35, h) withAttributes:at];
}
@end

@interface NivoPopUp : NSPopUpButton
@end
@implementation NivoPopUp {
  NivoListPanel *list;
  NSArray<NivoListRow *> *rows;
  id inside, outside, moved;
}
- (void)closeList {
  if (inside) [NSEvent removeMonitor:inside];
  if (outside) [NSEvent removeMonitor:outside];
  if (moved) [NSNotificationCenter.defaultCenter removeObserver:moved];
  inside = outside = moved = nil;
  [self.window removeChildWindow:list];
  [list orderOut:nil];
  list = nil; rows = nil;
}
- (void)pick:(NSMenuItem *)item {
  [self closeList];
  [self selectItem:item];
  [self sendAction:self.action to:self.target];
}
- (void)openList {
  id<NSMenuDelegate> del = self.menu.delegate;
  if ([del respondsToSelector:@selector(menuNeedsUpdate:)]) [del menuNeedsUpdate:self.menu];
  NSRect at = [self.window convertRectToScreen:[self convertRect:self.bounds toView:nil]];
  NSRect scr = (self.window.screen ?: NSScreen.mainScreen).frame;
  const CGFloat rowH = 20, pad = 5, width = MAX(at.size.width, 170);
  CGFloat total = 0;
  for (NSMenuItem *it in self.itemArray) total += it.separatorItem ? 9 : rowH;
  NSView *doc = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, width, total)];
  NSMutableArray *all = [NSMutableArray array];
  CGFloat y = total, selY = total;
  __weak NivoPopUp *me = self;
  for (NSMenuItem *it in self.itemArray) {
    CGFloat h = it.separatorItem ? 9 : rowH;
    y -= h;
    NivoListRow *r = [[NivoListRow alloc] initWithFrame:NSMakeRect(0, y, width, h)];
    r.item = it; r.toolTip = it.toolTip; r.checked = it == self.selectedItem;
    r.onPick = ^(NSMenuItem *picked) { [me pick:picked]; };
    if (r.checked) selY = y;
    [doc addSubview:r]; [all addObject:r];
  }
  rows = all;
  // Below the button, or above it when there is more room.
  CGFloat below = NSMinY(at) - NSMinY(scr) - 8, above = NSMaxY(scr) - NSMaxY(at) - 8, want = total + 2 * pad;
  BOOL down = want <= below || below >= above;
  CGFloat h = MIN(want, down ? below : above);
  NSRect f = NSMakeRect(MIN(NSMinX(at), NSMaxX(scr) - width - 4), down ? NSMinY(at) - h - 2 : NSMaxY(at) + 2, width, h);
  list = [[NivoListPanel alloc] initWithContentRect:f styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                            backing:NSBackingStoreBuffered defer:NO];
  list.releasedWhenClosed = NO; list.opaque = NO; list.backgroundColor = NSColor.clearColor; list.hasShadow = YES;
  list.hidesOnDeactivate = NO; list.collectionBehavior = self.window.collectionBehavior; list.appearance = self.window.effectiveAppearance;
  NSVisualEffectView *bg = [[NSVisualEffectView alloc] initWithFrame:NSMakeRect(0, 0, width, h)];
  bg.material = NSVisualEffectMaterialMenu; bg.state = NSVisualEffectStateActive; bg.wantsLayer = YES;
  bg.layer.cornerRadius = 7; bg.layer.masksToBounds = YES;
  NSScrollView *sv = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, pad, width, h - 2 * pad)];
  sv.drawsBackground = NO; sv.hasVerticalScroller = want > h; sv.documentView = doc;
  [bg addSubview:sv];
  list.contentView = bg;
  [doc scrollRectToVisible:NSMakeRect(0, selY, 1, rowH)];
  [self.window addChildWindow:list ordered:NSWindowAbove];
  list.level = self.window.level + 1;

  inside = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown handler:^NSEvent *(NSEvent *e) {
    NivoPopUp *p = me;
    if (!p || e.window == p->list) return e;
    [p closeList];
    BOOL again = e.window == p.window && NSPointInRect([p convertPoint:e.locationInWindow fromView:nil], p.bounds);
    return again ? nil : e;   // a second click on the button only closes the list
  }];
  outside = [NSEvent addGlobalMonitorForEventsMatchingMask:NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown handler:^(NSEvent *e) {
    (void)e; [me closeList];
  }];
  moved = [NSNotificationCenter.defaultCenter addObserverForName:NSWindowWillCloseNotification object:self.window queue:nil
                                                      usingBlock:^(NSNotification *n) { (void)n; [me closeList]; }];
}
- (void)mouseDown:(NSEvent *)e {
  if (NSApp.active) { [super mouseDown:e]; return; }
  if (!self.enabled) return;
  [self openList];
  // Holding the button, moving to a choice and letting go works as in a menu.
  for (;;) {
    NSEvent *n = [self.window nextEventMatchingMask:NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp];
    NSPoint at = [list convertPointFromScreen:NSEvent.mouseLocation];
    NivoListRow *over = nil;
    for (NivoListRow *r in rows) {
      BOOL hit = r.item.enabled && !r.item.separatorItem && NSPointInRect([r convertPoint:at fromView:nil], r.visibleRect);
      r.hot = hit;
      if (hit) over = r;
    }
    if (n.type != NSEventTypeLeftMouseUp) continue;
    if (over) [self pick:over.item];
    return;
  }
}
@end

@interface NivoPanelController : NSObject <NSApplicationDelegate, NSWindowDelegate> {
  NSPanel *win;
  NSStackView *stack, *rowFsrModel, *rowSpatialSharp, *rowSpatialWhy, *rowsMako, *rowWarp, *rowFpsCap, *rowTranslate, *rowsAne, *rowsPic, *rowLutStr, *rowFgWhy, *rowAneWhy, *rowMemWhy, *rowHeatWhy;
  NSString *savedVramBudgetMB;
  NSTextField *lbGame;
  NSImageView *ivGame;
  NSButton *btnReset, *btnResetAne, *btnAneFold, *btnPicFold;
  BOOL aneFolded, picFolded;
  NSString *activeApp;   // app id of the game the panel controls
  NSString *activePrefix;   // active bottle/external prefix directory
  NSString *ctrlPath;
  NSString *lutDir;
  NSString *backendPath;
  NSString *activeAppPath;
  NSString *presetsDir;
  NSString *activeBackend;
  BOOL hasFsr4;
  BOOL hasFsrModels;  // the four models; an FSR 4 from an earlier NivoVK has only Lite
  BOOL makoOld;  // installed, but not the version NivoVK runs
  BOOL hasMako;  // MAKO FG by Eugenio Segala (optional macOS runtime in Application Support/NivoVK/mako-fg)

  NSButton *btnPin;
  NSSegmentedControl *segUpscaler, *segSpatial, *segWarpFactor, *segMakoFactor, *segMakoFlow, *segMakoRes;
  NSPopUpButton *popFsrModel, *popFg, *popMakoPeriod, *popFpsCap;
  NSSwitch *swAne;
  NSSlider *slStr, *slTone, *slGi, *slSpec;
  NSSlider *slSat, *slCon, *slDet;
  NSPopUpButton *popLut;
  NSMutableArray<NSString *> *lutNames;
  NSSlider *slLutStr, *slSplit, *slSpatialSharp;
  NSPopUpButton *popTranslate;
  NSArray<NSString *> *translateTo;   // languages in popTranslate, from its second item on
  NSTask *translator;

  NSTextField *lbStr, *lbTone, *lbGi, *lbSpec;
  NSTextField *lbSat, *lbCon, *lbDet, *lbLutStr, *lbSplit, *lbSpatialSharp, *lbSpatialWhy, *lbStatus, *lbFgWhy, *lbAneWhy, *lbMemWhy, *lbHeatWhy;

  NSTimer *syncTimer;
  ino_t lastIno;
  time_t lastMtSec;
  long lastMtNsec;
  BOOL loading;

  NivoPhone *phone;
  NSButton *btnPhone;
  NSPopover *popPhone;
  NSButton *btnPhoneOff;
  NSImageView *ivPhone;
  NSTextField *lbPhone;
  NSString *support;       // NivoVK's folder
  BOOL sawWine, sawOwner;  // a game or store ran, or the launcher was open, since the panel started
  int noWine, noOwner;     // checks in a row without them
  BOOL closed;             // the window is closed, but a phone still uses the panel
}
@end

// In the order of popFsrModel; the names that libnivovk_fsr4.dylib reads from ctrl.txt.
static NSString *const kFsrModels[4] = {@"lite-rg", @"lite", @"full-rg", @"full"};
enum { kFsrLite = 1 };
static const int kFpsCaps[7] = {0, 30, 40, 45, 60, 90, 120};

@implementation NivoPanelController

// A label on the left, a control that fills the rest.
- (NSStackView *)row:(NSString *)title control:(NSView *)c {
  NSTextField *t = nuiLabel(title, 12, NSFontWeightRegular, nil);
  [t.widthAnchor constraintEqualToConstant:88].active = YES;
  c.accessibilityLabel = title;
  [c setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
  return nuiStack(NSUserInterfaceLayoutOrientationHorizontal, 8, @[t, c]);
}

- (NSStackView *)sliderRow:(NSString *)title min:(double)mn max:(double)mx val:(double)val help:(NSString *)help
                    slider:(NSSlider * __strong *)outS label:(NSTextField * __strong *)outL {
  NivoSlider *sl = [[NivoSlider alloc] init];
  sl.minValue = mn; sl.maxValue = mx; sl.doubleValue = sl.defaultValue = val;
  sl.continuous = YES; sl.controlSize = NSControlSizeSmall;
  sl.target = self; sl.action = @selector(onChanged:);
  sl.toolTip = [help stringByAppendingString:@" Double-click to reset."];
  NSTextField *lb = nuiLabel(@"", 11, NSFontWeightRegular, NSColor.secondaryLabelColor);
  lb.font = [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightRegular];
  lb.alignment = NSTextAlignmentRight;
  [lb.widthAnchor constraintEqualToConstant:36].active = YES;
  NSStackView *r = [self row:title control:sl];
  [r addArrangedSubview:lb];
  *outS = sl; *outL = lb;
  return r;
}

- (NSSegmentedControl *)segments:(NSArray<NSString *> *)labels {
  NSSegmentedControl *s = [NSSegmentedControl segmentedControlWithLabels:labels trackingMode:NSSegmentSwitchTrackingSelectOne
                                                                  target:self action:@selector(onChanged:)];
  s.controlSize = NSControlSizeSmall;
  s.segmentDistribution = NSSegmentDistributionFillEqually;
  s.selectedSegment = 0;
  return s;
}

- (NSPopUpButton *)popup:(NSArray<NSString *> *)titles {
  NSPopUpButton *p = [[NivoPopUp alloc] initWithFrame:NSZeroRect pullsDown:NO];
  p.controlSize = NSControlSizeSmall;
  p.font = [NSFont systemFontOfSize:[NSFont systemFontSizeForControlSize:NSControlSizeSmall]];
  p.autoenablesItems = NO;
  [p addItemsWithTitles:titles];
  p.target = self; p.action = @selector(onChanged:);
  [p setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
  return p;
}

- (NSButton *)iconButton:(NSString *)symbol help:(NSString *)help action:(SEL)a {
  NSButton *b = [NSButton buttonWithImage:nuiSymbol(symbol, help) target:self action:a];
  b.bordered = NO;
  b.contentTintColor = NSColor.secondaryLabelColor;
  b.toolTip = help;
  b.accessibilityLabel = help;
  return b;
}

- (NSStackView *)header:(NSString *)title accessories:(NSArray<NSView *> *)views {
  NSView *gap = [[NSView alloc] init];
  [gap setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
  NSStackView *s = nuiStack(NSUserInterfaceLayoutOrientationHorizontal, 6, @[nuiLabel(title, 12, NSFontWeightSemibold, nil), gap]);
  for (NSView *v in views) [s addArrangedSubview:v];
  return s;
}

- (NSView *)line {
  NSBox *b = [[NSBox alloc] init];
  b.boxType = NSBoxSeparator;
  b.translatesAutoresizingMaskIntoConstraints = NO;
  return b;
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
  lbSplit.stringValue = slSplit.doubleValue > 0.0 ? [NSString stringWithFormat:@"%.0f%%", slSplit.doubleValue * 100] : @"Off";
  lbSpatialSharp.stringValue = [NSString stringWithFormat:@"%.0f%%", slSpatialSharp.doubleValue * 100.0];

  // Only Mach9 Stock KK swaps out NivoVK's KosmicKrisp; D3DMetal 4 / WineD3D only override DirectX,
  // so Vulkan games (and dual-API games running Vulkan) still use NivoVK KosmicKrisp live controls.
  BOOL kkActive = ![activeBackend isEqualToString:@"mach9_kk"];
  for (NSControl *c in @[segUpscaler, popFsrModel, segSpatial, slSpatialSharp, popFg, segWarpFactor, segMakoFactor, segMakoFlow, segMakoRes, popMakoPeriod, popFpsCap, swAne, popLut, slStr, slTone, slGi,
                         slSpec, slSat, slCon, slDet, slLutStr, slSplit, btnReset, btnResetAne]) c.enabled = kkActive;
  [segUpscaler setEnabled:kkActive && hasFsr4 forSegment:1];

  rowFsrModel.hidden = !(hasFsrModels && segUpscaler.selectedSegment == 1);
  rowSpatialSharp.hidden = (segSpatial.selectedSegment != 2);
  rowsMako.hidden = !(popFg.indexOfSelectedItem == 2 && hasMako);
  rowWarp.hidden = popFg.indexOfSelectedItem != 3;
  rowFpsCap.hidden = [activeApp hasPrefix:@"store-"];
  BOOL aneOn = (swAne.state == NSControlStateValueOn);
  btnAneFold.hidden = !aneOn;
  btnAneFold.image = nuiSymbol(aneFolded ? @"chevron.right" : @"chevron.down", aneFolded ? @"Expand NivoANE" : @"Collapse NivoANE");
  rowsAne.hidden = !aneOn || aneFolded;
  btnResetAne.hidden = !aneOn;
  if (!btnResetAne.hidden)
    btnResetAne.hidden = slStr.doubleValue == 1.0 && slTone.doubleValue == 1.0 && slGi.doubleValue == 1.0 && slSpec.doubleValue == 1.0;
  btnPicFold.image = nuiSymbol(picFolded ? @"chevron.right" : @"chevron.down", picFolded ? @"Expand Picture" : @"Collapse Picture");
  rowsPic.hidden = picFolded;
  btnReset.hidden = slSat.doubleValue == 1.0 && slCon.doubleValue == 1.0 && slDet.doubleValue == 1.0;
  rowLutStr.hidden = popLut.indexOfSelectedItem <= 0;

  lbStatus.hidden = kkActive;
  lbStatus.stringValue = kkActive ? @"" : @"This game uses Mach9's own driver, so these controls have no effect.";
  [self fitWindow];
}

// Keep the top edge where the user put it while rows appear and disappear.
- (void)fitWindow {
  [stack layoutSubtreeIfNeeded];
  CGFloat h = ceil(stack.fittingSize.height);
  NSRect f = win.frame, want = [win frameRectForContentRect:NSMakeRect(0, 0, win.contentView.frame.size.width, h)];
  if (fabs(f.size.height - want.size.height) < 0.5) return;
  f.origin.y += f.size.height - want.size.height;
  f.size.height = want.size.height;
  [win setFrame:f display:YES animate:win.visible && !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion];
}

// The name and icon of the game whose settings these are.
- (void)loadGameIfChanged {
  NSString *app = [[NSString stringWithContentsOfFile:activeAppPath encoding:NSUTF8StringEncoding error:nil]
                    stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: @"";
  NSString *supportDir = activeAppPath.stringByDeletingLastPathComponent;
  NSString *rawPrefix = [[NSString stringWithContentsOfFile:[supportDir stringByAppendingPathComponent:@"active_prefix"]
                                                   encoding:NSUTF8StringEncoding error:nil]
                         stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  BOOL validPrefix = rawPrefix.length > 0 && [rawPrefix hasPrefix:@"/"] &&
                     ![rawPrefix.pathComponents containsObject:@".."] &&
                     ![rawPrefix.pathComponents containsObject:@"."];
  NSString *prefixDir = validPrefix ? rawPrefix : [supportDir stringByAppendingPathComponent:@"prefix"];
  if ([app isEqualToString:activeApp ?: @"?"] && [prefixDir isEqualToString:activePrefix ?: @"?"]) return;
  activeApp = app;
  activePrefix = prefixDir;
  NSString *steam = [prefixDir stringByAppendingPathComponent:@"drive_c/Program Files (x86)/Steam"];
  NSString *acf = app.length ? [NSString stringWithContentsOfFile:[steam stringByAppendingFormat:@"/steamapps/appmanifest_%@.acf", app]
                                                         encoding:NSUTF8StringEncoding error:nil] : nil;
  NSString *name = nil;
  NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"\"name\"\\s+\"([^\"]+)\"" options:0 error:nil];
  NSTextCheckingResult *m = acf ? [re firstMatchInString:acf options:0 range:NSMakeRange(0, acf.length)] : nil;
  if (m) name = [acf substringWithRange:[m rangeAtIndex:1]];
  if ([app hasPrefix:@"local-"] || [app hasPrefix:@"gog-"] || [app hasPrefix:@"epic-"] || [app hasPrefix:@"bnet-"] || [app hasPrefix:@"store-"])   // not from Steam: the launcher wrote its name down
    name = [NSString stringWithContentsOfFile:[activeAppPath.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"active_name"]
                                     encoding:NSUTF8StringEncoding error:nil];
  lbGame.stringValue = name.length ? name : @"All games";
  NSImage *icon = nil;
  NSString *dir = [steam stringByAppendingFormat:@"/appcache/librarycache/%@", app];
  if (app.length)
    for (NSString *f in [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil])
      if (f.length == 44 && [f hasSuffix:@".jpg"]) icon = [[NSImage alloc] initWithContentsOfFile:[dir stringByAppendingPathComponent:f]];
  ivGame.image = icon ?: nuiSymbol(@"gamecontroller", nil);
  [self updateLabels];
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

// The game writes status.txt every 2 seconds (d3dm_mako_hook.m). An older one is from a game that has ended or is paused.
- (void)loadWhy {
  NSString *path = [ctrlPath.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"status.txt"];
  struct stat st;
  NSString *txt = nil;
  if (stat(path.fileSystemRepresentation, &st) == 0 && time(NULL) - st.st_mtimespec.tv_sec <= 6)
    txt = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
  NSArray *lines = [txt componentsSeparatedByString:@"\n"];
  // fg.txt: how many frames NivoFG shows for each real one, and why (warp_report in the driver's and our mtl_mako_fg.m)
  NSInteger factor = segWarpFactor.selectedSegment + 2;
  int shown = 0, real = 0, hz = 0;
  NSString *fgPath = [ctrlPath.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"fg.txt"];
  if (stat(fgPath.fileSystemRepresentation, &st) == 0 && time(NULL) - st.st_mtimespec.tv_sec <= 6)
    sscanf([NSString stringWithContentsOfFile:fgPath encoding:NSUTF8StringEncoding error:nil].UTF8String ?: "", "shown=%d real=%d hz=%d", &shown, &real, &hz);
  NSString *fg = @"", *ane = @"", *sp = @"";
  if (segSpatial.selectedSegment > 0 && [lines containsObject:@"upscale=yes"]) {
    sp = @"Spatial skipped while DLSS/XeSS is active.";
  }
  if (popFg.indexOfSelectedItem == 3) {
    if ([lines containsObject:@"fg=noupscale"]) fg = [@"Not running: " stringByAppendingString:nuiFgWhyText(@"noupscale")];
    else if (shown >= 2 && shown < factor && hz > 0) {
      // The highest cap that leaves room on the screen for this many frames
      int cap = 0;
      for (NSInteger i = 1; i < 7; i++) if (kFpsCaps[i] * factor <= hz * 1.03) cap = MAX(cap, kFpsCaps[i]);
      NSInteger fi = popFpsCap.indexOfSelectedItem;
      BOOL capped = fi > 0 && kFpsCaps[fi] <= cap;
      fg = [NSString stringWithFormat:@"Running at %d×: %d real FPS leave no room for %ld× on a %d Hz screen.", shown, real, (long)factor, hz];
      if (capped) fg = @"";   // the cap is about to take effect
      else if (cap) fg = [fg stringByAppendingFormat:@" Set Real FPS cap to %d for %ld×.", cap, (long)factor];
    }
  }
  if (swAne.state == NSControlStateValueOn) {
    NSString *w = [lines containsObject:@"nr=metal3"] ? nuiAneWhyText(@"metal3")
                : [lines containsObject:@"nr=failed"] ? nuiAneWhyText(@"failed") : nil;
    if (w) ane = [@"Not running: " stringByAppendingString:w];
  }
  NSString *mem = @"";
  NSString *memPath = [ctrlPath.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"mem.txt"];
  if (stat(memPath.fileSystemRepresentation, &st) == 0 && time(NULL) - st.st_mtimespec.tv_sec <= 6) {
    NSString *mtxt = [NSString stringWithContentsOfFile:memPath encoding:NSUTF8StringEncoding error:nil];
    NSArray *mlines = [mtxt componentsSeparatedByString:@"\n"];
    if ([mlines containsObject:@"pressure=critical"]) mem = @"Memory pressure: Critical — lowering VRAM budget and trimming idle caches.";
    else if ([mlines containsObject:@"pressure=warn"]) mem = @"Memory pressure: High — trimming idle caches.";
  }
  NSProcessInfo *pi = NSProcessInfo.processInfo;
  NSString *heat = nivoHeatText(pi.thermalState, pi.lowPowerModeEnabled, popFpsCap.indexOfSelectedItem > 0) ?: @"";
  if ([heat isEqualToString:lbHeatWhy.stringValue] && [fg isEqualToString:lbFgWhy.stringValue] && [ane isEqualToString:lbAneWhy.stringValue] &&
      [mem isEqualToString:lbMemWhy.stringValue] && [sp isEqualToString:lbSpatialWhy.stringValue]) return;
  lbFgWhy.stringValue = fg;
  lbAneWhy.stringValue = ane;
  lbMemWhy.stringValue = mem;
  lbHeatWhy.stringValue = heat;
  lbSpatialWhy.stringValue = sp;
  rowFgWhy.hidden = lbFgWhy.hidden = !fg.length;
  rowAneWhy.hidden = lbAneWhy.hidden = !ane.length;
  rowMemWhy.hidden = lbMemWhy.hidden = !mem.length;
  rowHeatWhy.hidden = lbHeatWhy.hidden = !heat.length;
  rowSpatialWhy.hidden = lbSpatialWhy.hidden = !sp.length;
  [self fitWindow];
}

- (void)loadCtrlIfChanged {
  struct stat st;
  if (stat(ctrlPath.UTF8String, &st) != 0) return;
  if (st.st_ino == lastIno && st.st_mtimespec.tv_sec == lastMtSec && st.st_mtimespec.tv_nsec == lastMtNsec) return;
  lastIno = st.st_ino; lastMtSec = st.st_mtimespec.tv_sec; lastMtNsec = st.st_mtimespec.tv_nsec;

  NSString *txt = [NSString stringWithContentsOfFile:ctrlPath encoding:NSUTF8StringEncoding error:nil];
  if (!txt) return;
  loading = YES;

  [popFsrModel selectItemAtIndex:kFsrLite];   // a file from before the model choice: what the driver uses then
  [popFpsCap selectItemAtIndex:0];
  segSpatial.selectedSegment = 0;
  slSpatialSharp.doubleValue = 0.5;
  segMakoRes.selectedSegment = 0;
  savedVramBudgetMB = nil;
  BOOL fgOn = NO;
  NSInteger warpFactor = 2;
  NSString *fgEngVal = @"metalfx";
  for (NSString *raw in [txt componentsSeparatedByString:@"\n"]) {
    NSString *line = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSRange eq = [line rangeOfString:@"="];
    if (eq.location == NSNotFound) continue;
    NSString *k = [line substringToIndex:eq.location];
    NSString *val = [line substringFromIndex:eq.location + 1];

    if ([k isEqualToString:@"mode"]) swAne.state = [val isEqualToString:@"on"] ? NSControlStateValueOn : NSControlStateValueOff;
    else if ([k isEqualToString:@"upscaler"]) segUpscaler.selectedSegment = ([val isEqualToString:@"fsr4"] && hasFsr4) ? 1 : 0;
    else if ([k isEqualToString:@"spatial_upscale"]) segSpatial.selectedSegment = [val isEqualToString:@"metalfx"] ? 1 : ([val isEqualToString:@"cas"] ? 2 : 0);
    else if ([k isEqualToString:@"spatial_sharpness"]) slSpatialSharp.doubleValue = MIN(1.0, MAX(0.0, val.doubleValue));
    else if ([k isEqualToString:@"fsr_model"]) {
      for (NSInteger i = 0; i < 4; i++) if ([val isEqualToString:kFsrModels[i]]) [popFsrModel selectItemAtIndex:i];
    }
    else if ([k isEqualToString:@"fg"]) fgOn = ([val isEqualToString:@"on"] || val.intValue != 0);
    else if ([k isEqualToString:@"fg_engine"]) fgEngVal = val;
    else if ([k isEqualToString:@"warp_factor"]) warpFactor = MIN(4, MAX(2, val.integerValue));
    else if ([k isEqualToString:@"mako_factor"]) segMakoFactor.selectedSegment = (val.intValue == 4) ? 1 : 0;
    else if ([k isEqualToString:@"mako_flow"]) {
      double fv = val.doubleValue;
      segMakoFlow.selectedSegment = (fv < 0.65) ? 0 : ((fv < 0.90) ? 1 : 2);
    }
    else if ([k isEqualToString:@"mako_res"]) segMakoRes.selectedSegment = [val isEqualToString:@"half"] ? 1 : 0;
    else if ([k isEqualToString:@"mako_period"]) [popMakoPeriod selectItemAtIndex:MIN(3, MAX(0, val.intValue - 1))];
    else if ([k isEqualToString:@"fps_cap"]) {
      int fv = val.intValue;
      for (NSInteger i = 0; i < 7; i++) if (kFpsCaps[i] == fv) [popFpsCap selectItemAtIndex:i];
    }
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
    } else if ([k isEqualToString:@"split"]) {
      slSplit.doubleValue = MIN(1.0, MAX(0.0, val.doubleValue));
    } else if ([k isEqualToString:@"vram_budget_mb"]) {
      savedVramBudgetMB = val.length ? val : nil;
    }
  }
  segWarpFactor.selectedSegment = warpFactor - 2;
  if (!fgOn) [popFg selectItemAtIndex:0];
  else if ([fgEngVal isEqualToString:@"mako"] && hasMako) [popFg selectItemAtIndex:2];
  else if ([fgEngVal isEqualToString:@"warp"]) [popFg selectItemAtIndex:3];
  else [popFg selectItemAtIndex:1];
  [self updateLabels];
  loading = NO;
}

- (void)writeCtrl {
  if (loading) return;
  [self updateLabels];

  NSString *dir = [ctrlPath stringByDeletingLastPathComponent];
  [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];

  BOOL fgOn = (popFg.indexOfSelectedItem > 0);
  NSString *fgEng = @"metalfx";
  if (popFg.indexOfSelectedItem == 2 && hasMako) fgEng = @"mako";
  else if (popFg.indexOfSelectedItem == 3) fgEng = @"warp";
  NSString *upscaler = (segUpscaler.selectedSegment == 1 && hasFsr4) ? @"fsr4" : @"metalfx";
  NSInteger li = popLut.indexOfSelectedItem;
  NSString *lval = (li >= 0 && li < (NSInteger)lutNames.count) ? lutNames[li] : @"off";
  static const double kMakoFlows[3] = {0.50, 0.80, 1.00};
  double mflow = (segMakoFlow.selectedSegment >= 0 && segMakoFlow.selectedSegment < 3) ? kMakoFlows[segMakoFlow.selectedSegment] : 0.50;
  int mfactor = (segMakoFactor.selectedSegment == 1) ? 4 : 2;
  int mperiod = (int)(popMakoPeriod.indexOfSelectedItem + 1);
  NSInteger fi = popFpsCap.indexOfSelectedItem;
  int fpsCap = (fi >= 0 && fi < 7) ? kFpsCaps[fi] : 0;

  NSMutableString *out = [NSMutableString string];
  [out appendFormat:@"mode=%@\n", swAne.state == NSControlStateValueOn ? @"on" : @"off"];
  [out appendString:@"model=open-ane6\n"];
  [out appendFormat:@"upscaler=%@\n", upscaler];
  [out appendFormat:@"fsr_model=%@\n", kFsrModels[MIN(3, MAX(0, popFsrModel.indexOfSelectedItem))]];
  [out appendFormat:@"spatial_upscale=%@\n", @[@"off", @"metalfx", @"cas"][(NSUInteger)MAX(0, MIN(2, segSpatial.selectedSegment))]];
  [out appendFormat:@"spatial_sharpness=%.2f\n", slSpatialSharp.doubleValue];
  [out appendFormat:@"fg_engine=%@\n", fgEng];
  [out appendFormat:@"fg=%@\n", fgOn ? @"on" : @"off"];
  [out appendFormat:@"mako_factor=%d\n", mfactor];
  [out appendFormat:@"warp_factor=%ld\n", (long)MAX(0, segWarpFactor.selectedSegment) + 2];
  [out appendFormat:@"mako_flow=%.2f\n", mflow];
  [out appendFormat:@"mako_period=%d\n", mperiod];
  [out appendFormat:@"mako_res=%@\n", segMakoRes.selectedSegment == 1 ? @"half" : @"full"];
  [out appendFormat:@"fps_cap=%d\n", fpsCap];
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
  [out appendFormat:@"split=%.3f\n", slSplit.doubleValue];
  if (savedVramBudgetMB.length) [out appendFormat:@"vram_budget_mb=%@\n", savedVramBudgetMB];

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
  }
}

- (void)onChanged:(id)sender {
  // A LUT at strength 0 looks like it does not work: start a newly chosen one at full strength.
  if (sender == popLut && popLut.indexOfSelectedItem > 0 && slLutStr.doubleValue == 0.0) slLutStr.doubleValue = 1.0;
  [self writeCtrl];
}

// Live translation (nivovk-translate, beside this program): the languages that this Mac has installed.
- (NSString *)translatorPath {
  NSString *p = [NSBundle.mainBundle.executablePath.stringByResolvingSymlinksInPath.stringByDeletingLastPathComponent
                  stringByAppendingPathComponent:@"nivovk-translate"];
  return [NSFileManager.defaultManager isExecutableFileAtPath:p] ? p : nil;
}

- (void)loadTranslateLanguages {
  NSString *bin = [self translatorPath];
  rowTranslate.hidden = bin == nil;
  if (!bin) return;
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
    NSTask *t = [NSTask new]; NSPipe *out = [NSPipe pipe];
    t.executableURL = [NSURL fileURLWithPath:bin]; t.arguments = @[@"--languages"]; t.standardOutput = out;
    if (![t launchAndReturnError:nil]) return;
    NSData *d = [out.fileHandleForReading readDataToEndOfFile];
    [t waitUntilExit];
    NSMutableArray *codes = [NSMutableArray array];
    for (NSString *l in [[[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] componentsSeparatedByString:@"\n"]) {
      NSArray *f = [l componentsSeparatedByString:@" "];
      // de-AT, de-CH, ...: the language itself is enough. Chinese has two scripts.
      if (f.count == 2 && [f[1] isEqual:@"installed"] && (![f[0] containsString:@"-"] || [f[0] isEqual:@"zh-TW"])) [codes addObject:f[0]];
    }
    NSString *(^name)(NSString *) = ^(NSString *c) { return [NSLocale.currentLocale localizedStringForLocaleIdentifier:c] ?: c; };
    [codes sortUsingComparator:^(NSString *a, NSString *b) { return [name(a) localizedCompare:name(b)]; }];
    dispatch_async(dispatch_get_main_queue(), ^{
      self->translateTo = codes;
      for (NSString *c in codes) [self->popTranslate addItemWithTitle:name(c)];
      [self->popTranslate.menu addItem:NSMenuItem.separatorItem];
      [self->popTranslate addItemWithTitle:@"Add languages…"];
    });
  });
}

- (void)stopTranslator {
  if (translator.running) [translator terminate];
  translator = nil;
}

// Off at every start of the panel: it reads the screen, so it runs only when asked for.
- (void)onTranslate:(id)sender {
  (void)sender;
  [self stopTranslator];
  NSInteger i = popTranslate.indexOfSelectedItem;
  if (i <= 0) return;
  if (i > (NSInteger)translateTo.count) {
    [popTranslate selectItemAtIndex:0];
    [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.Localization-Settings.extension"]];
    return;
  }
  NSTask *t = [NSTask new];
  t.executableURL = [NSURL fileURLWithPath:[self translatorPath]];
  t.arguments = @[@"auto", translateTo[(NSUInteger)i - 1]];
  __weak typeof(self) me = self;
  t.terminationHandler = ^(NSTask *done) {
    int rc = done.terminationReason == NSTaskTerminationReasonExit ? done.terminationStatus : 0;
    dispatch_async(dispatch_get_main_queue(), ^{
      typeof(self) s = me;
      if (!s || s->translator != done) return;
      s->translator = nil;
      [s->popTranslate selectItemAtIndex:0];
      if (rc == 4) [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"]];
    });
  };
  if ([t launchAndReturnError:nil]) translator = t;
  else [popTranslate selectItemAtIndex:0];
}

- (void)onToggleAneFold:(id)sender { (void)sender; aneFolded = !aneFolded; [self updateLabels]; }
- (void)onTogglePicFold:(id)sender { (void)sender; picFolded = !picFolded; [self updateLabels]; }

- (void)onResetColor:(id)sender {
  (void)sender;
  slSat.doubleValue = slCon.doubleValue = slDet.doubleValue = 1.0;
  [self writeCtrl];
}

- (void)onResetAne:(id)sender {
  (void)sender;
  slStr.doubleValue = slTone.doubleValue = slGi.doubleValue = slSpec.doubleValue = 1.0;
  [self writeCtrl];
}

- (void)onOpenLutFolder:(id)sender {
  (void)sender;
  [[NSWorkspace sharedWorkspace] openURL:[NSURL fileURLWithPath:lutDir]];
  [self scanLuts];
}

// ---- Phone ----------------------------------------------------------------------------------

// What the phone shows: name in ctrl.txt, title, control, the row that hides it. Everything goes through the panel's own controls.
- (NSArray<NSArray *> *)phoneRows {
  return @[
    @[@"upscaler", @"Upscaler", segUpscaler, segUpscaler], @[@"fsr_model", @"FSR 4 model", popFsrModel, rowFsrModel],
    @[@"spatial_upscale", @"Spatial upscale", segSpatial, segSpatial], @[@"spatial_sharpness", @"Sharpness", slSpatialSharp, rowSpatialSharp],
    @[@"fg", @"Frame gen", popFg, popFg], @[@"warp_factor", @"Frames", segWarpFactor, rowWarp], @[@"mako_factor", @"Frames", segMakoFactor, rowsMako], @[@"mako_res", @"Resolution", segMakoRes, rowsMako],
    @[@"mako_flow", @"Motion detail", segMakoFlow, rowsMako], @[@"mako_period", @"Mode", popMakoPeriod, rowsMako],
    @[@"fps_cap", @"Real FPS cap", popFpsCap, rowFpsCap],
    @[@"NivoANE"], @[@"mode", @"On", swAne, swAne], @[@"strength", @"Strength", slStr, rowsAne], @[@"vx_tone", @"Tone", slTone, rowsAne],
    @[@"vx_gi", @"Shading", slGi, rowsAne], @[@"vx_spec", @"Highlights", slSpec, rowsAne],
    @[@"Picture"], @[@"sat", @"Saturation", slSat, slSat], @[@"contrast", @"Contrast", slCon, slCon], @[@"detail", @"Detail", slDet, slDet],
    @[@"lut", @"LUT", popLut, popLut], @[@"lut_str", @"LUT strength", slLutStr, rowLutStr],
  ];
}

- (NSDictionary *)phoneState {
  NSMutableArray *rows = [NSMutableArray array];
  for (NSArray *r in [self phoneRows]) {
    if (r.count == 1) { [rows addObject:@{@"type": @"head", @"label": r[0]}]; continue; }
    if ([r[3] isHidden]) continue;
    NSMutableDictionary *d = [@{@"k": r[0], @"label": r[1]} mutableCopy];
    NSMutableArray *opts = [NSMutableArray array], *on = [NSMutableArray array];
    if ([r[2] isKindOfClass:NSSegmentedControl.class]) {
      NSSegmentedControl *s = r[2];
      for (NSInteger i = 0; i < s.segmentCount; i++) { [opts addObject:[s labelForSegment:i] ?: @""]; [on addObject:@(s.enabled && [s isEnabledForSegment:i])]; }
      [d addEntriesFromDictionary:@{@"type": @"seg", @"v": @(s.selectedSegment), @"opts": opts, @"on": on}];
    } else if ([r[2] isKindOfClass:NSPopUpButton.class]) {
      NSPopUpButton *p = r[2];
      for (NSMenuItem *it in p.itemArray) { [opts addObject:it.title]; [on addObject:@(p.enabled && it.enabled)]; }
      [d addEntriesFromDictionary:@{@"type": @"list", @"v": @(p.indexOfSelectedItem), @"opts": opts, @"on": on}];
    } else if ([r[2] isKindOfClass:NSSwitch.class]) {
      [d addEntriesFromDictionary:@{@"type": @"switch", @"v": @([(NSSwitch *)r[2] state] == NSControlStateValueOn)}];
    } else {
      NSSlider *s = r[2];
      [d addEntriesFromDictionary:@{@"type": @"range", @"v": @(round(s.doubleValue * 100) / 100), @"min": @(s.minValue), @"max": @(s.maxValue)}];
    }
    [rows addObject:d];
  }
  NSMutableArray *note = [NSMutableArray array];
  for (NSTextField *l in @[lbStatus, lbFgWhy, lbAneWhy, lbMemWhy, lbHeatWhy, lbSpatialWhy]) if (!l.hidden && l.stringValue.length) [note addObject:l.stringValue];
  return @{@"game": lbGame.stringValue, @"note": [note componentsJoinedByString:@" "], @"rows": rows};
}

- (BOOL)phoneSet:(NSString *)key value:(double)v title:(NSString *)title {
  for (NSArray *r in [self phoneRows]) {
    if (r.count == 1 || ![r[0] isEqual:key]) continue;
    NSControl *c = r[2];
    if (!c.enabled || [r[3] isHidden]) return NO;
    if ([c isKindOfClass:NSSlider.class]) {
      NSSlider *s = (NSSlider *)c;
      s.doubleValue = MIN(s.maxValue, MAX(s.minValue, v));
    } else if ([c isKindOfClass:NSSwitch.class]) {
      ((NSSwitch *)c).state = v != 0 ? NSControlStateValueOn : NSControlStateValueOff;
    } else {   // the title too: the list of LUTs may have changed since the phone read it
      if (v < 0 || v > 9999 || v != floor(v)) return NO;
      NSInteger i = (NSInteger)v;
      if ([c isKindOfClass:NSSegmentedControl.class]) {
        NSSegmentedControl *s = (NSSegmentedControl *)c;
        if (i >= s.segmentCount || ![s isEnabledForSegment:i] || ![[s labelForSegment:i] isEqual:title]) return NO;
        s.selectedSegment = i;
      } else {
        NSPopUpButton *p = (NSPopUpButton *)c;
        if (i >= p.numberOfItems || ![p itemAtIndex:i].enabled || ![[p itemTitleAtIndex:i] isEqual:title]) return NO;
        [p selectItemAtIndex:i];
      }
    }
    [self onChanged:c];
    return YES;
  }
  return NO;
}

// NivoVK's Wine: its server runs as long as a game or a store is open. Another app's Wine (CrossOver) doesn't count.
static BOOL nivoWineRuns(NSString *support) {
  static pid_t pids[8192];
  int n = proc_listallpids(pids, sizeof pids);
  const char *own = getenv("NIVOVK_WINE");   // a Wine chosen by hand
  char home[PATH_MAX], mine[PATH_MAX];
  if (realpath(support.fileSystemRepresentation, home)) support = @(home);
  NSString *ownDir = own && own[0] ? [@(realpath(own, mine) ?: own).stringByDeletingLastPathComponent stringByAppendingString:@"/"] : nil;
  for (int i = 0; i < n; i++) {
    char path[PROC_PIDPATHINFO_MAXSIZE], real[PATH_MAX];
    if (proc_pidpath(pids[i], path, sizeof path) <= 0) continue;
    const char *name = strrchr(path, '/');
    if (!name || (strcmp(name + 1, "nivovk-wineserver") && strcmp(name + 1, "wineserver"))) continue;
    NSString *f = @(realpath(path, real) ?: path);
    if ([f hasPrefix:[support stringByAppendingString:@"/"]] || (ownDir && [f hasPrefix:ownDir])) return YES;
  }
  return NO;
}

static BOOL nivoLauncherRuns(void) {
  return [NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.nivogli.nivovk.launcher"].count > 0;
}

// The button shows the code in a bubble, which closes when a phone has connected. While it is on, the button is coloured
// and shows the code again.
- (void)onPhone:(id)sender {
  (void)sender;
  if (popPhone.shown) { [popPhone close]; return; }
  if (phone.address) { [self showPhone]; return; }
  if (!phone) {
    phone = [[NivoPhone alloc] init];
    __weak NivoPanelController *me = self;
    phone.state = ^NSDictionary *{ return [me phoneState] ?: @{}; };
    phone.set = ^BOOL(NSString *k, double v, NSString *t) { return [me phoneSet:k value:v title:t]; };
    phone.changed = ^{ [me phoneChanged]; };
    phone.connected = ^{ NivoPanelController *o = me; if (o) [o->popPhone close]; };
  }
  if (![phone startOn:nil]) [self showPhone];
}

- (void)onPhoneOff:(id)sender { (void)sender; [phone stop]; }

- (void)phoneChanged {
  BOOL on = phone.address != nil;
  btnPhone.contentTintColor = on ? NSColor.controlAccentColor : NSColor.secondaryLabelColor;
  btnPhone.accessibilityValue = on ? @"On" : @"Off";
  if (on) [self showPhone]; else [popPhone close];
  if (!on && closed) [NSApp terminate:nil];   // only the phone still needed this process
}

- (void)showPhone {
  BOOL on = phone.address != nil;
  ivPhone.hidden = btnPhoneOff.hidden = !on;
  ivPhone.image = on ? nivoQrImage(phone.address, 150) : nil;
  lbPhone.stringValue = on ? @"Scan with your phone's camera. It must be on the same Wi-Fi network. It keeps working when you close this panel, until you quit the game."
                           : @"Connect this Mac to your home network, then try again.";
  NSView *v = popPhone.contentViewController.view;
  [v layoutSubtreeIfNeeded];
  popPhone.contentSize = v.fittingSize;
  [popPhone showRelativeToRect:btnPhone.bounds ofView:btnPhone preferredEdge:NSRectEdgeMinY];
}

- (void)checkSession {
  static int tick;
  if (++tick % 10) return;
  if (phone.address && phone.networkIsGone) [phone stop];
  [self session:nivoWineRuns(support) launcher:nivoLauncherRuns()];
}

// Every five seconds. Nothing of the panel stays behind: the phone page ends with the last game or store, and the whole panel
// once the launcher is closed too. Three checks in a row, because Wine is restarted between two games now and then.
// A panel opened on its own, with neither of them, stays until its window is closed.
- (void)session:(BOOL)wine launcher:(BOOL)launcher {
  sawWine |= wine;
  sawOwner |= wine || launcher;
  noWine = wine ? 0 : noWine + 1;
  noOwner = wine || launcher ? 0 : noOwner + 1;
  if (sawWine && noWine >= 3) {
    sawWine = NO;
    nivoEndMakoHelper();
    if (phone.address) [phone stop];   // this ends a panel whose window is closed
  }
  if ((sawOwner || closed) && noOwner >= 3) { sawOwner = NO; [NSApp terminate:nil]; }
}

- (void)onOpenSupport:(id)sender {
  (void)sender;
  [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:@"https://ko-fi.com/nivogli"]];
}

- (void)applyPin {
  BOOL on = ![NSUserDefaults.standardUserDefaults boolForKey:@"NivoPanelUnpinned"];
  win.level = on ? NSFloatingWindowLevel : NSNormalWindowLevel;
  btnPin.image = nuiSymbol(on ? @"pin.fill" : @"pin", @"Keep on top");
  btnPin.contentTintColor = on ? NSColor.controlAccentColor : NSColor.secondaryLabelColor;
  btnPin.toolTip = on ? @"Stays above the game. Click to let it go behind." : @"Click to keep it above the game.";
  btnPin.accessibilityValue = on ? @"On" : @"Off";
}

- (void)onPin:(id)sender {
  (void)sender;
  NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
  [d setBool:![d boolForKey:@"NivoPanelUnpinned"] forKey:@"NivoPanelUnpinned"];
  [self applyPin];
}

// A LUT copied into the folder shows up when the list is opened.
- (void)menuNeedsUpdate:(NSMenu *)menu { (void)menu; [self scanLuts]; }

- (void)buildMenus {
  NSMenu *bar = [[NSMenu alloc] init];
  const NSEventModifierFlags cmd = NSEventModifierFlagCommand;
  NSMenu *m = nuiSubmenu(bar, @"NivoVK");
  nuiAddHideItems(m);
  [m addItem:NSMenuItem.separatorItem];
  nuiItem(m, @"Quit NivoVK Panel", @selector(terminate:), @"q", cmd, NSApp);
  m = nuiSubmenu(bar, @"Window");
  nuiItem(m, @"Minimize", @selector(performMiniaturize:), @"m", cmd, nil);
  nuiItem(m, @"Close", @selector(performClose:), @"w", cmd, nil);
  NSApp.windowsMenu = m;
  m = nuiSubmenu(bar, @"Help");
  nuiItem(m, @"Support NivoVK on Ko-fi", @selector(onOpenSupport:), nil, 0, self);
  NSApp.mainMenu = bar;
}

- (void)applicationDidFinishLaunching:(NSNotification *)n {
  (void)n;
  const char *envHome = getenv("NIVOVK_HOME");
  support = (envHome && envHome[0]) ? @(envHome)
                        : [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/NivoVK"];
  const char *envCtrl = getenv("MESA_KK_NR_CTRL");
  ctrlPath = (envCtrl && envCtrl[0]) ? @(envCtrl) : [support stringByAppendingPathComponent:@"ctrl.txt"];
  const char *envLut = getenv("NIVOVK_LUTS_DIR");
  lutDir = (envLut && envLut[0]) ? @(envLut) : [support stringByAppendingPathComponent:@"luts"];
  backendPath = [support stringByAppendingPathComponent:@"active_backend"];
  activeAppPath = [support stringByAppendingPathComponent:@"active_appid"];
  presetsDir = [support stringByAppendingPathComponent:@"presets"];
  activeBackend = @"auto";

  // The launcher writes down which folder it installed. Without the four models in it, FSR 4 is from an earlier NivoVK.
  NSFileManager *fm = [NSFileManager defaultManager];
  NSString *fsrDir = [support stringByAppendingPathComponent:@"fsr4"];
  NSData *fsrMeta = [NSData dataWithContentsOfFile:[fsrDir stringByAppendingPathComponent:@"fsr4_meta.json"]];
  NSDictionary *fsrInfo = fsrMeta ? [NSJSONSerialization JSONObjectWithData:fsrMeta options:0 error:nil] : nil;
  NSString *fsrFolder = [fsrInfo isKindOfClass:[NSDictionary class]] ? fsrInfo[@"root"] : nil;
  const char *fsrLibEnv = getenv("MESA_KK_FSR4_LIB"), *fsrRootEnv = getenv("FSR4_ROOT");
  NSString *fsrRoot = (fsrRootEnv && fsrRootEnv[0]) ? @(fsrRootEnv)
                      : [fsrFolder isKindOfClass:[NSString class]] ? [fsrDir stringByAppendingPathComponent:fsrFolder.lastPathComponent] : nil;
  hasFsrModels = fsrRoot && [fm fileExistsAtPath:[fsrRoot stringByAppendingPathComponent:@"lite.mfxplugin/Contents/Info.plist"]];
  NSString *fsrLib = (fsrLibEnv && fsrLibEnv[0]) ? @(fsrLibEnv) : [fsrDir stringByAppendingPathComponent:@"lib/libfsr4_kk.dylib"];
  hasFsr4 = hasFsrModels || ([fm fileExistsAtPath:fsrLib] && (fsrMeta || (fsrRootEnv && fsrRootEnv[0])));

  const char *makoEnv = getenv("NIVOVK_MAKO_HOST");
  NSString *makoHost = (makoEnv && makoEnv[0]) ? @(makoEnv)
                       : [support stringByAppendingPathComponent:@"mako-fg/MAKOFGHost.xpc/Contents/MacOS/mako-fg-host"];
  hasMako = [[NSFileManager defaultManager] isExecutableFileAtPath:makoHost];
  // The launcher does not run an older helper, so don't offer it here. One set by hand is the user's own choice.
  makoOld = hasMako && !(makoEnv && makoEnv[0]) && ![nivoSha256File(makoHost) isEqualToString:kMakoHostBinSha];
  if (makoOld) hasMako = NO;

  const CGFloat W = 320.0;
  win = [[NivoStickyPanel alloc] initWithContentRect:NSMakeRect(80, 320, W, 400)
                                           styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskUtilityWindow | NSWindowStyleMaskNonactivatingPanel | NSWindowStyleMaskFullSizeContentView)
                                             backing:NSBackingStoreBuffered defer:NO];
  win.title = @"NivoVK Panel";
  win.releasedWhenClosed = NO;   // it can come back while a phone uses the panel
  win.titleVisibility = NSWindowTitleHidden;
  win.titlebarAppearsTransparent = YES;
  win.movableByWindowBackground = YES;
  win.hidesOnDeactivate = NO;
  win.floatingPanel = YES;
  win.becomesKeyOnlyIfNeeded = YES;
  win.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary;
  win.delegate = self;
  // Always dark, like the system's own controls over video and games: it sits on top of a game.
  win.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
  NSVisualEffectView *glass = [[NSVisualEffectView alloc] initWithFrame:NSMakeRect(0, 0, W, 400)];
  glass.material = NSVisualEffectMaterialHUDWindow;
  glass.blendingMode = NSVisualEffectBlendingModeBehindWindow;
  glass.state = NSVisualEffectStateActive;   // the game is the active app, not the panel
  win.contentView = glass;

  // Which game, and the pin
  ivGame = [NSImageView imageViewWithImage:nuiSymbol(@"gamecontroller", nil)];
  ivGame.wantsLayer = YES;
  ivGame.layer.cornerRadius = 4;
  ivGame.layer.masksToBounds = YES;
  [ivGame.widthAnchor constraintEqualToConstant:18].active = YES;
  [ivGame.heightAnchor constraintEqualToConstant:18].active = YES;
  lbGame = nuiLabel(@"", 13, NSFontWeightSemibold, nil);
  lbGame.lineBreakMode = NSLineBreakByTruncatingTail;
  [lbGame setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
  [lbGame setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
  btnPin = [self iconButton:@"pin.fill" help:@"Keep on top" action:@selector(onPin:)];
  btnPhone = [self iconButton:@"iphone" help:@"Use your phone as the panel" action:@selector(onPhone:)];
  NSStackView *head = nuiStack(NSUserInterfaceLayoutOrientationHorizontal, 6, @[ivGame, lbGame, btnPhone, btnPin]);
  ivPhone = [[NSImageView alloc] init];
  ivPhone.accessibilityLabel = @"QR code for your phone";
  lbPhone = nuiCaption(@"");
  lbPhone.alignment = NSTextAlignmentCenter;
  [lbPhone.widthAnchor constraintEqualToConstant:190].active = YES;
  btnPhoneOff = [NSButton buttonWithTitle:@"Turn Off" target:self action:@selector(onPhoneOff:)];
  btnPhoneOff.controlSize = NSControlSizeSmall;
  NSStackView *box = nuiStack(NSUserInterfaceLayoutOrientationVertical, 8, @[ivPhone, lbPhone, btnPhoneOff]);
  box.alignment = NSLayoutAttributeCenterX;
  box.edgeInsets = NSEdgeInsetsMake(14, 14, 14, 14);
  popPhone = [[NSPopover alloc] init];
  popPhone.behavior = NSPopoverBehaviorSemitransient;
  popPhone.appearance = win.appearance;
  popPhone.contentViewController = [[NSViewController alloc] init];
  popPhone.contentViewController.view = box;
  lbStatus = nuiCaption(@"");
  lbStatus.textColor = NSColor.systemOrangeColor;
  lbFgWhy = nuiCaption(@"");
  lbAneWhy = nuiCaption(@"");
  lbMemWhy = nuiCaption(@"");
  lbMemWhy.textColor = NSColor.systemOrangeColor;
  lbHeatWhy = nuiCaption(@"");
  lbHeatWhy.textColor = NSColor.systemOrangeColor;
  lbSpatialWhy = nuiCaption(@"");
  lbFgWhy.hidden = lbAneWhy.hidden = lbMemWhy.hidden = lbHeatWhy.hidden = lbSpatialWhy.hidden = YES;
  NSStackView *(^whyRow)(NSTextField *) = ^(NSTextField *lb) {
    NSImageView *ic = [NSImageView imageViewWithImage:nuiSymbol(@"info.circle", nil)];
    ic.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:11 weight:NSFontWeightRegular];
    ic.contentTintColor = NSColor.secondaryLabelColor;
    [ic setContentHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
    NSStackView *r = nuiStack(NSUserInterfaceLayoutOrientationHorizontal, 5, @[ic, lb]);
    r.alignment = NSLayoutAttributeFirstBaseline;
    r.hidden = YES;
    return r;
  };
  rowFgWhy = whyRow(lbFgWhy);
  rowAneWhy = whyRow(lbAneWhy);
  rowMemWhy = whyRow(lbMemWhy);
  rowHeatWhy = whyRow(lbHeatWhy);
  rowSpatialWhy = whyRow(lbSpatialWhy);

  // Performance
  segUpscaler = [self segments:@[@"MetalFX", @"FSR 4"]];
  segUpscaler.toolTip = hasFsr4 ? nil : @"Download FSR 4 in the NivoVK Launcher: Settings, Add-ons.";
  popFsrModel = [self popup:@[@"Lite, Reduced Grid", @"Lite", @"Full, Reduced Grid", @"Full"]];
  [popFsrModel selectItemAtIndex:kFsrLite];
  popFsrModel.toolTip = @"Fastest first. Full is AMD's larger model. Reduced Grid takes less GPU time. A model that can't do the game's resolution runs as Lite. The first time you pick one, the game can pause for a few seconds.";
  rowFsrModel = [self row:@"FSR 4 model" control:popFsrModel];
  segSpatial = [self segments:@[@"Off", @"MetalFX", @"CAS"]];
  segSpatial.segmentDistribution = NSSegmentDistributionFillProportionally;
  segSpatial.toolTip = @"For non-DLSS/XeSS games rendered below Retina resolution. Auto-skipped while DLSS/XeSS is active.";
  rowSpatialSharp = [self sliderRow:@"Sharpness" min:0.0 max:1.0 val:0.5 help:@"CAS contrast-adaptive sharpening strength." slider:&slSpatialSharp label:&lbSpatialSharp];
  popFg = [self popup:@[@"Off", @"MetalFX 2×", hasMako ? @"MAKO" : makoOld ? @"MAKO (update needed)" : @"MAKO (not installed)", @"NivoFG"]];
  [popFg itemAtIndex:2].enabled = hasMako;
  [popFg itemAtIndex:3].toolTip = @"NivoFG: NivoVK's own frame generation, the cheapest on the GPU. Drivers that don't have it run MetalFX 2× instead.";
  popFg.toolTip = hasMako ? @"MAKO FG is by Eugenio Segala. Turn it on for the game in the Launcher before you press Play."
                          : makoOld ? @"Update MAKO FG in the NivoVK Launcher: Settings, Add-ons."
                                    : @"Download MAKO FG in the NivoVK Launcher: Settings, Add-ons.";
  segWarpFactor = [self segments:@[@"2×", @"3×", @"4×"]];
  segWarpFactor.toolTip = @"Frames shown for each real one. On a 120 Hz screen 3× needs 40 real FPS or less and 4× needs 30 or less; above that it runs 2×.";
  rowWarp = [self row:@"Frames" control:segWarpFactor];
  segMakoFactor = [self segments:@[@"2×", @"4×"]];
  segMakoFlow = [self segments:@[@"50%", @"80%", @"100%"]];
  segMakoFlow.selectedSegment = 2;
  segMakoFlow.toolTip = @"Resolution at which motion is measured. Higher is cleaner, lower is faster.";
  segMakoRes = [self segments:@[@"Full", @"Half"]];
  segMakoRes.toolTip = @"Half makes the in-between frames at half width and height and restores the detail afterwards. It is faster; fast motion and fine edges can look worse.";
  popMakoPeriod = [self popup:@[@"Quality", @"Balanced", @"Performance", @"Extra Performance"]];
  rowsMako = nuiStack(NSUserInterfaceLayoutOrientationVertical, 8, @[
    [self row:@"Frames" control:segMakoFactor], [self row:@"Resolution" control:segMakoRes], [self row:@"Motion detail" control:segMakoFlow], [self row:@"Mode" control:popMakoPeriod]]);
  popFpsCap = [self popup:@[@"Off", @"30 FPS", @"40 FPS", @"45 FPS", @"60 FPS", @"90 FPS", @"120 FPS"]];
  popFpsCap.toolTip = @"Caps real rendered frames per second before frame generation. With 2× frame gen, 60 gives a steady 120 FPS.";
  rowFpsCap = [self row:@"Real FPS cap" control:popFpsCap];

  // NivoANE
  swAne = [[NSSwitch alloc] init];
  swAne.controlSize = NSControlSizeMini;
  swAne.state = NSControlStateValueOn;
  swAne.target = self;
  swAne.action = @selector(onChanged:);
  swAne.accessibilityLabel = @"NivoANE";
  btnResetAne = [self iconButton:@"arrow.counterclockwise" help:@"Reset NivoANE" action:@selector(onResetAne:)];
  btnAneFold = [self iconButton:@"chevron.down" help:@"Collapse or expand NivoANE sliders" action:@selector(onToggleAneFold:)];
  rowsAne = nuiStack(NSUserInterfaceLayoutOrientationVertical, 6, @[
    [self sliderRow:@"Strength" min:0.0 max:1.0 val:1.0 help:@"How much of the effect is mixed in." slider:&slStr label:&lbStr],
    [self sliderRow:@"Tone" min:0.0 max:1.5 val:1.0 help:@"Light and dark balance." slider:&slTone label:&lbTone],
    [self sliderRow:@"Shading" min:0.0 max:1.5 val:1.0 help:@"Bounced light and contact shadows (GI and AO)." slider:&slGi label:&lbGi],
    [self sliderRow:@"Highlights" min:0.0 max:1.5 val:1.0 help:@"Reflections on shiny surfaces." slider:&slSpec label:&lbSpec]]);

  // Picture
  btnReset = [self iconButton:@"arrow.counterclockwise" help:@"Reset picture" action:@selector(onResetColor:)];
  btnPicFold = [self iconButton:@"chevron.down" help:@"Collapse or expand Picture & Color settings" action:@selector(onTogglePicFold:)];
  popLut = [self popup:@[@"Off"]];
  popLut.menu.delegate = (id<NSMenuDelegate>)self;
  NSStackView *lutRow = [self row:@"LUT" control:popLut];
  [lutRow addArrangedSubview:[self iconButton:@"folder" help:@"Show the LUT folder. Put .cube files there." action:@selector(onOpenLutFolder:)]];
  rowLutStr = [self sliderRow:@"LUT strength" min:0.0 max:1.0 val:0.0 help:@"How much of the LUT is mixed in." slider:&slLutStr label:&lbLutStr];
  ((NivoSlider *)slLutStr).defaultValue = 1.0;
  rowsPic = nuiStack(NSUserInterfaceLayoutOrientationVertical, 6, @[
    [self sliderRow:@"Saturation" min:0.5 max:1.5 val:1.0 help:@"Colour intensity." slider:&slSat label:&lbSat],
    [self sliderRow:@"Contrast" min:0.5 max:1.5 val:1.0 help:@"Difference between light and dark." slider:&slCon label:&lbCon],
    [self sliderRow:@"Detail" min:0.0 max:1.5 val:1.0 help:@"Sharpness of fine detail." slider:&slDet label:&lbDet],
    lutRow, rowLutStr,
    [self sliderRow:@"Before / after" min:0.0 max:1.0 val:0.0 help:@"Draws a line across the game: left without NivoANE and these picture settings, right with them. All the way left is off." slider:&slSplit label:&lbSplit]]);

  popTranslate = [self popup:@[@"Off"]];
  popTranslate.target = self; popTranslate.action = @selector(onTranslate:);
  rowTranslate = [self row:@"Translate" control:popTranslate];
  popTranslate.toolTip = @"Translates English text in the game and shows it over the game. Everything happens on this Mac. macOS asks once for screen recording, which reading the text needs.";
  [self loadTranslateLanguages];

  NSView *l1 = [self line], *l2 = [self line];
  stack = nuiStack(NSUserInterfaceLayoutOrientationVertical, 8, @[
    head, lbStatus, rowMemWhy, rowHeatWhy,
    [self row:@"Upscaler" control:segUpscaler], rowFsrModel, [self row:@"Spatial" control:segSpatial], rowSpatialSharp, rowSpatialWhy, [self row:@"Frame gen" control:popFg], rowWarp, rowFgWhy, rowsMako, rowFpsCap, rowTranslate, l1,
    [self header:@"NivoANE" accessories:@[btnResetAne, btnAneFold, swAne]], rowAneWhy, rowsAne, l2,
    [self header:@"Picture" accessories:@[btnReset, btnPicFold]], rowsPic]);
  stack.edgeInsets = NSEdgeInsetsMake(26, 14, 14, 14);
  [stack setCustomSpacing:12 afterView:head];
  [glass addSubview:stack];
  [NSLayoutConstraint activateConstraints:@[
    [stack.leadingAnchor constraintEqualToAnchor:glass.leadingAnchor],
    [stack.trailingAnchor constraintEqualToAnchor:glass.trailingAnchor],
    [stack.topAnchor constraintEqualToAnchor:glass.topAnchor],
  ]];
  for (NSStackView *group in @[stack, rowsMako, rowsAne, rowsPic])
    for (NSView *v in group.arrangedSubviews)
      [v.widthAnchor constraintEqualToAnchor:group.widthAnchor constant:group == stack ? -28 : 0].active = YES;
  [self scanLuts];
  [self buildMenus];
  [self applyPin];
  [win setFrameAutosaveName:@"NivoVKPanel"];

  if ([[NSFileManager defaultManager] fileExistsAtPath:ctrlPath]) {
    [self loadCtrlIfChanged];
  } else {
    [self writeCtrl];
  }
  [self loadGameIfChanged];
  [self loadBackendIfChanged];
  [self updateLabels];

  syncTimer = [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *t) {
    (void)t;
    [self loadGameIfChanged];
    [self loadCtrlIfChanged];
    [self loadBackendIfChanged];
    [self loadWhy];
    [self checkSession];
  }];

  // The launcher's Control Panel button, when this panel is already running
  [NSDistributedNotificationCenter.defaultCenter addObserver:self selector:@selector(showWindow) name:@"NivoVKPanelShow" object:nil
                                          suspensionBehavior:NSNotificationSuspensionBehaviorDeliverImmediately];

  [win makeKeyAndOrderFront:nil];
  [NSApp activateIgnoringOtherApps:YES];
}

- (void)windowWillClose:(NSNotification *)n {
  if (n.object != win) return;
  if (!phone.address) { [NSApp terminate:nil]; return; }
  [popPhone close];
  [self stopTranslator];   // the phone can't turn it off
  if (popTranslate.numberOfItems) [popTranslate selectItemAtIndex:0];
  closed = YES;
  noOwner = 0;
}

- (void)showWindow {
  closed = NO;
  if (win.miniaturized) [win deminiaturize:nil];
  [win makeKeyAndOrderFront:nil];
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)app {
  (void)app;
  return NO;
}

// Cmd-Tab / Dock click: bring the panel back even after it was closed or minimised.
- (BOOL)applicationShouldHandleReopen:(NSApplication *)app hasVisibleWindows:(BOOL)flag {
  (void)app; (void)flag;
  [self showWindow];
  return YES;
}

@end

int main(int argc, const char *argv[]) {
  (void)argc; (void)argv;
  @autoreleasepool {
    NSProcessInfo.processInfo.processName = @"NivoVK Panel";
    NSApplication *app = [NSApplication sharedApplication];
    // Regular app: shows in Cmd-Tab and the Dock, so it can be reached over a fullscreen game.
    [app setActivationPolicy:NSApplicationActivationPolicyRegular];
    NSString *selfDir = [[[[NSBundle mainBundle] executablePath] stringByResolvingSymlinksInPath] stringByDeletingLastPathComponent];
    for (NSString *p in @[
           [[selfDir stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"assets/nivovk-icon.png"],
           [[selfDir stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"share/nivovk/assets/nivovk-icon.png"]]) {
      NSImage *icon = nuiAppIcon(p);
      if (icon) { app.applicationIconImage = icon; break; }
    }
    NivoPanelController *del = [[NivoPanelController alloc] init];
    app.delegate = del;
    [app run];
  }
  return 0;
}
