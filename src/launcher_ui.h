// NivoVK Launcher window: game list on the left, the selected game's settings on the right.
// Copyright 2026 Sercan Firat (Nivogli) · SPDX-License-Identifier: Apache-2.0
//
// Included once by nivovk_launcher.m, after the launch, download and import helpers it calls.

#pragma once
#import "nivo_ui_kit.h"

@interface NivoFlippedView : NSView
@end
@implementation NivoFlippedView
- (BOOL)isFlipped { return YES; }
@end

#import "logs_ui.h"

// The game's library artwork, scaled to fill a rounded card.
@interface NivoArtView : NSView
@property(nonatomic, strong) NSImage *image;
@end
@implementation NivoArtView
- (instancetype)initWithFrame:(NSRect)f {
  if ((self = [super initWithFrame:f])) {
    self.wantsLayer = YES;
    self.layer.cornerRadius = 12;
    self.layer.cornerCurve = kCACornerCurveContinuous;
    self.layer.masksToBounds = YES;
    self.layer.contentsGravity = kCAGravityResizeAspectFill;
    self.translatesAutoresizingMaskIntoConstraints = NO;
    self.accessibilityElement = NO;
  }
  return self;
}
- (BOOL)wantsUpdateLayer { return YES; }
- (void)setImage:(NSImage *)image { _image = image; self.needsDisplay = YES; }
- (void)updateLayer {
  self.layer.backgroundColor = NSColor.quaternarySystemFillColor.CGColor;
  self.layer.contents = _image ? [_image layerContentsForContentsScale:self.window.backingScaleFactor ?: 2.0] : nil;
}
@end

// Steam keeps artwork in appcache/librarycache/<appid>/[<hash>/]<name>. Returns nil if it has none.
static NSString *nivoSteamArtPath(NSString *appid, NSString *name) {
  NSString *dir = [[nivoPrefixDir() stringByAppendingPathComponent:
                    @"drive_c/Program Files (x86)/Steam/appcache/librarycache"] stringByAppendingPathComponent:appid];
  NSFileManager *fm = NSFileManager.defaultManager;
  for (NSString *e in [[fm contentsOfDirectoryAtPath:dir error:nil] sortedArrayUsingSelector:@selector(compare:)]) {
    if (!name) {  // the small list icon is a <sha1>.jpg directly in the folder
      if (e.length == 44 && [e hasSuffix:@".jpg"]) return [dir stringByAppendingPathComponent:e];
      continue;
    }
    if ([e isEqualToString:name]) return [dir stringByAppendingPathComponent:e];
    NSString *p = [[dir stringByAppendingPathComponent:e] stringByAppendingPathComponent:name];
    if ([fm fileExistsAtPath:p]) return p;
  }
  return nil;
}

static NSToolbarItemIdentifier const kTbSteam = @"steam", kTbPanel = @"panel", kTbBottles = @"bottles", kTbLogs = @"logs", kTbStop = @"stop", kTbSupport = @"support", kTbSettings = @"settings";

@class NivoBottlesWindow;
@interface NivoLauncherApp : NSObject <NSApplicationDelegate, NSTableViewDataSource, NSTableViewDelegate,
                                       NSToolbarDelegate, NSTextFieldDelegate, NSMenuItemValidation, NSToolbarItemValidation> {
  NSWindow *win, *settingsWin;
  NSTableView *tblGames;
  NSArray<NSDictionary *> *games;
  NSArray *listRows;   // what the list shows: a store's name, then its games
  NSMutableDictionary *cfg;

  // Selected game
  NSView *detailPane, *emptyPane;
  NivoArtView *art;
  NSButton *btnReport;               // after a game did not start
  NSTextField *lbLast;               // API/route and what did not run in the game's last session
  NSBox *tipBox;                     // post-first-launch setting suggestion with Apply / Not Now
  NSTextField *lbTip;
  NSButton *btnTipApply, *btnTipDismiss;
  NSDictionary *activeTip;
  NSTextField *lbRating;             // how the game runs for others
  NSButton *btnRatings, *btnRate, *btnRateOK, *btnRateMail;
  NSStackView *ratingRow;
  NSArray<NSDictionary *> *compat;   // the public list
  NSArray<NSDictionary *> *known;    // the games tested by NivoVK, from the same file
  NSString *playedAppid, *askAppid;  // the running game; the one to ask about
  NSDate *playedSince, *playedLast, *lastPoll;
  NSTimeInterval playedHot, playedLowPower;   // seconds of this session
  NSTextField *lbGame, *lbStatus, *lbEmptyTitle, *lbEmptyText;
  NSProgressIndicator *spin;
  NSButton *btnPlay, *btnEmpty, *btnEmptyImport, *btnEmptyAdd, *btnAdd;

  // First start: Wine and Steam, shown in the empty pane until both are there
  NSStackView *setupList;
  NSTextField *capWine;              // counts the megabytes while Wine downloads
  NSString *setupShown;              // the state the rows were built for
  BOOL setupPending, gettingWine, installerOpened;
  NSTimer *wineTimer;
  NSSegmentedControl *segHud;
  NSSwitch *swRetina, *swHdr, *swDlss, *swMako, *swRt, *swMetal3, *swMemGuard;
  NSPopUpButton *popDriver;
  NSTextField *capDriver;
  BOOL gettingDriver;
  NSButton *btnGetMako;
  NSPopUpButton *popGfx, *popCompiler, *popCpu, *popMemGuard, *popSpatial;
  NSPopUpButton *popNextGfx, *popRes, *popWinVer, *popCores;
  NSSwitch *swDirect, *swVirtualDesktop;
  NSString *shownAppid;   // the game whose options are on screen; the table's selection changes first
  NSTextField *tfArgs, *tfDllOverrides, *lbArgsNote, *capGfx, *capCpu, *capCompiler, *capRt, *capMetal3, *capDlss, *capMako, *capHdr, *capMemGuard, *capSpatial;
  NSTextField *lbAntiCheat, *capDirect, *capNextGfx, *lbAdvBadge;
  NSButton *btnAdvToggle, *btnSteamToggle;
  BOOL advExpanded, steamExpanded;
  NSSwitch *swSteamBackground, *swSteamOverlay;
  NSTextField *lbSteamBadge;
  NSView *rowHdr, *rowVDesk, *rowRes, *rowDlss, *rowMako, *rowRt, *rowMetal3, *rowCompiler, *rowDriver, *rowMemGuard, *rowMemLimit, *rowSpatial, *rowDirect, *rowNextGfx, *rowDllOverrides;
  NSView *gDisplay, *gPerf, *gCompat, *gAdv, *gStore, *secAdvRow, *gSteam, *secSteamRow;
  NSTextField *secPerf, *secCompat, *secStore;
  NSStackView *tipRows;
  NSTextField *lbTipHead;
  NSArray<NSDictionary *> *activeTips;

  // Settings window (tabbed: General / Add-ons / Storage / Logs)
  NSTabView *settingsTabs;
  NSSegmentedControl *segSettingsTabs;
  NSStackView *addonList, *steamLibsBox;
  NivoStorageTabController *storageCtrl;
  NivoLogsTabController *logsCtrl;
  NSSwitch *swAutoUpdate, *swShareImages;
  NSButton *btnUpdate;
  NSTextField *capUpdate, *capController;
  NSButton *btnControllerRestart;
  NSPopUpButton *popController;
  BOOL restartingController;
  NSUInteger controllerScan;
  NSArray<NSDictionary *> *connectedControllers;
  NSMutableDictionary<NSString *, NSString *> *addonBusy;   // add-on id -> what it is doing

  // Add-ons sheet shown at start while something is missing
  NSWindow *offerSheet;
  NSArray<NSString *> *offered;      // the add-ons that were missing when it opened
  NSStackView *offerList;
  NSButton *offerHide, *offerClose;

  NSString *availReleaseTag, *availReleaseUrl;
  BOOL checkingUpdates, updating, restartNeeded, launching, stopping, hasMako, oldMako;
  BOOL askingStop, scanningCrossOver;
  BOOL installing;                   // an installer's window is open
  NSString *uninstallingStore;       // store name while uninstalling
  NSString *importing;               // name of the game being copied from CrossOver
  NSString *startingAppid, *runningAppid;
  NSSet<NSString *> *runningLocalAppids;
  BOOL prefixStateKnown, prefixAvailable, mainPrefixEmpty;
  NSString *prefixUnavailableErr, *cachedMainPrefixDir;
  BOOL startingDirect;               // Direct launch: Steam does not start this game
  NSDate *startingSince, *steamSeen;
  unsigned long long steamLogStart;  // size of Steam's process log when the game was started
  int endedPolls;
  NSMutableArray<NSString *> *shownMessages;   // for the report
  NSString *startNote;               // why the last start did not end in a running game
  NSMutableDictionary<NSString *, NSImage *> *icons;
  NSCache<NSString *, NSImage *> *heroes;
  NSUInteger gamesScan;
  BOOL askedScan;                    // a refresh the user asked for is running: automatic ones must not replace it
  NSTimer *stateTimer;
  NivoBottlesWindow *bottlesWin;
}
@end

// A web link in a row: lines up with the text above it and shows the hand pointer, as links do.
@interface NivoLinkButton : NSButton
@end
@implementation NivoLinkButton
- (NSEdgeInsets)alignmentRectInsets { return NSEdgeInsetsMake(0, 2, 0, 0); }
- (void)resetCursorRects { [self addCursorRect:self.bounds cursor:NSCursor.pointingHandCursor]; }
@end

static NSArray<NSString *> *const kAddons = @[@"fsr4", @"mako", @"gptk"];   // offered at start. Wine Mono ("mono") is only in Settings: it comes by itself when needed

@interface NivoLauncherApp (Bottles)
- (void)onBottles:(id)sender;
@end

@implementation NivoLauncherApp

// ---- Building blocks ------------------------------------------------------------------------

- (NSView *)rowTitle:(NSString *)title caption:(NSTextField *)caption control:(NSView *)control {
  NSView *row = [[NSView alloc] init];
  row.translatesAutoresizingMaskIntoConstraints = NO;
  NSTextField *t = nuiLabel(title, 13, NSFontWeightRegular, nil);
  NSStackView *text = nuiStack(NSUserInterfaceLayoutOrientationVertical, 2, caption ? @[t, caption] : @[t]);
  control.translatesAutoresizingMaskIntoConstraints = NO;
  control.accessibilityLabel = title;
  if (caption) control.accessibilityHelp = caption.stringValue;
  [control setContentHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
  [control setContentCompressionResistancePriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
  [row addSubview:text];
  [row addSubview:control];
  [NSLayoutConstraint activateConstraints:@[
    [text.leadingAnchor constraintEqualToAnchor:row.leadingAnchor constant:12],
    [text.topAnchor constraintGreaterThanOrEqualToAnchor:row.topAnchor constant:9],
    [text.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
    [text.trailingAnchor constraintLessThanOrEqualToAnchor:control.leadingAnchor constant:-16],
    [control.trailingAnchor constraintEqualToAnchor:row.trailingAnchor constant:-12],
    [control.topAnchor constraintGreaterThanOrEqualToAnchor:row.topAnchor constant:9],
    [control.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
    [row.heightAnchor constraintGreaterThanOrEqualToConstant:40],
  ]];
  return row;
}

// A System Settings style group: rounded card, hairlines between rows.
- (NSView *)groupWithRows:(NSArray<NSView *> *)rows {
  NSBox *box = [[NSBox alloc] init];
  box.boxType = NSBoxCustom;
  box.titlePosition = NSNoTitle;
  box.cornerRadius = 10;
  box.borderWidth = 0;
  box.fillColor = NSColor.quaternarySystemFillColor;
  box.contentViewMargins = NSZeroSize;
  box.translatesAutoresizingMaskIntoConstraints = NO;
  NSStackView *s = nuiStack(NSUserInterfaceLayoutOrientationVertical, 0, @[]);
  for (NSView *r in rows) {
    if (r != rows.firstObject) {
      NSBox *line = [[NSBox alloc] init];
      line.boxType = NSBoxSeparator;
      line.translatesAutoresizingMaskIntoConstraints = NO;
      [s addArrangedSubview:line];
      [line.leadingAnchor constraintEqualToAnchor:s.leadingAnchor constant:12].active = YES;
      [line.trailingAnchor constraintEqualToAnchor:s.trailingAnchor constant:-12].active = YES;
    }
    [s addArrangedSubview:r];
    [r.widthAnchor constraintEqualToAnchor:s.widthAnchor].active = YES;
  }
  [box.contentView addSubview:s];
  [NSLayoutConstraint activateConstraints:@[
    [s.leadingAnchor constraintEqualToAnchor:box.contentView.leadingAnchor],
    [s.trailingAnchor constraintEqualToAnchor:box.contentView.trailingAnchor],
    [s.topAnchor constraintEqualToAnchor:box.contentView.topAnchor],
    [s.bottomAnchor constraintEqualToAnchor:box.contentView.bottomAnchor],
  ]];
  return box;
}

// Hides separator hairlines in a group whenever adjacent rows are hidden; returns YES if any row is visible.
- (BOOL)syncGroupHairlines:(NSView *)group {
  NSStackView *s = (NSStackView *)((NSBox *)group).contentView.subviews.firstObject;
  if (![s isKindOfClass:NSStackView.class]) return YES;
  NSArray<NSView *> *views = s.arrangedSubviews;
  BOOL seenVisibleRow = NO;
  for (NSUInteger i = 0; i < views.count; i++) {
    NSView *v = views[i];
    BOOL isSep = [v isKindOfClass:NSBox.class] && ((NSBox *)v).boxType == NSBoxSeparator;
    if (!isSep) {
      if (!v.hidden) seenVisibleRow = YES;
      continue;
    }
    BOOL hasVisibleAfter = NO;
    for (NSUInteger j = i + 1; j < views.count; j++) {
      NSView *nxt = views[j];
      BOOL nxtSep = [nxt isKindOfClass:NSBox.class] && ((NSBox *)nxt).boxType == NSBoxSeparator;
      if (!nxtSep && !nxt.hidden) { hasVisibleAfter = YES; break; }
    }
    v.hidden = !(seenVisibleRow && hasVisibleAfter);
  }
  return seenVisibleRow;
}

- (NSSwitch *)makeSwitch {
  NSSwitch *s = [[NSSwitch alloc] init];
  s.controlSize = NSControlSizeSmall;
  s.target = self;
  s.action = @selector(onOptionChanged:);
  return s;
}

- (NSPopUpButton *)makePopup:(NSArray<NSString *> *)titles {
  NSPopUpButton *p = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
  p.autoenablesItems = NO;
  [p addItemsWithTitles:titles];
  p.target = self;
  p.action = @selector(onOptionChanged:);
  [p.widthAnchor constraintEqualToConstant:190].active = YES;
  return p;
}

- (void)showError:(NSString *)text title:(NSString *)title in:(NSWindow *)w {
  NSAlert *al = [[NSAlert alloc] init];
  al.alertStyle = NSAlertStyleWarning;
  al.messageText = title;
  al.informativeText = text ?: @"";
  [self noteForReport:[NSString stringWithFormat:@"%@: %@", title, text]];
  [al beginSheetModalForWindow:w ?: win completionHandler:nil];
}

// ---- Report a Problem -----------------------------------------------------------------------

// The last messages that the window showed, for the report.
- (void)noteForReport:(NSString *)text {
  if (!shownMessages) shownMessages = [NSMutableArray array];
  [shownMessages addObject:[NSString stringWithFormat:@"%@  %@", [NSDateFormatter localizedStringFromDate:NSDate.date
    dateStyle:NSDateFormatterShortStyle timeStyle:NSDateFormatterMediumStyle], text]];
  if (shownMessages.count > 10) [shownMessages removeObjectAtIndex:0];
}

- (void)onReport:(id)sender { [self reportGame:[self gameFor:sender]]; }

// The user picks where the file goes, so macOS doesn't have to ask for access to that folder.
- (void)reportGame:(NSDictionary *)g {
  NSSavePanel *sp = [NSSavePanel savePanel];
  sp.title = @"Report a Problem";
  sp.message = [NSString stringWithFormat:@"Saves a report about %@ and opens a new GitHub issue (or an email draft to %@ if you don't have a GitHub account). Attach the ZIP file there. Names, folders and sign-in details are taken out.", g ? g[@"name"] : @"NivoVK", kSupportEmail];
  sp.prompt = @"Save Report";
  NSButton *chkEmail = [NSButton checkboxWithTitle:@"Send by email instead (no GitHub account)" target:nil action:nil];
  chkEmail.state = NSControlStateValueOff;
  NSView *acc = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 420, 136)];
  NSTextField *ask = nuiLabel(@"What happened? What did you do just before?", 12, NSFontWeightRegular, NSColor.labelColor);
  ask.translatesAutoresizingMaskIntoConstraints = YES;
  ask.frame = NSMakeRect(12, 112, 396, 18);
  NSScrollView *box = [[NSScrollView alloc] initWithFrame:NSMakeRect(12, 30, 396, 78)];
  box.borderType = NSBezelBorder;
  box.hasVerticalScroller = YES;
  NSTextView *happened = [[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, box.contentSize.width, box.contentSize.height)];
  happened.richText = NO;
  happened.font = [NSFont systemFontOfSize:12];
  happened.autoresizingMask = NSViewWidthSizable;
  happened.verticallyResizable = YES;
  happened.accessibilityLabel = ask.stringValue;
  box.documentView = happened;
  [acc addSubview:ask];
  [acc addSubview:box];
  chkEmail.frame = NSMakeRect(12, 4, 396, 20);
  [acc addSubview:chkEmail];
  sp.accessoryView = acc;
  sp.allowedContentTypes = @[UTTypeZIP];
  NSString *safe = [[g[@"name"] componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"/:\\"]] componentsJoinedByString:@"-"];
  sp.nameFieldStringValue = safe.length ? [NSString stringWithFormat:@"NivoVK report - %@.zip", safe] : @"NivoVK report.zip";
  sp.directoryURL = [NSFileManager.defaultManager URLsForDirectory:NSDesktopDirectory inDomains:NSUserDomainMask].firstObject;
  [sp beginSheetModalForWindow:win completionHandler:^(NSModalResponse r) {
    if (r != NSModalResponseOK || !sp.URL) return;
    NSURL *to = sp.URL;
    BOOL useMail = (chkEmail.state == NSControlStateValueOn);
    NSString *said = [happened.string copy];
    [self saveReportAbout:g happened:said to:to then:^{
      [NSWorkspace.sharedWorkspace openURL:useMail ? nivoReportMailURL(g, to.lastPathComponent, said) : nivoReportURL(g, to.lastPathComponent, said)];
      [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[to]];
    }];
  }];
}

- (void)saveReportAbout:(NSDictionary *)g happened:(NSString *)happened to:(NSURL *)to then:(void (^)(void))then {
  NSDictionary *c = [[NSDictionary alloc] initWithDictionary:cfg copyItems:YES];
  NSArray *said = [shownMessages copy] ?: @[];
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSError *e = nil;
    BOOL ok = nivoSaveReport(g, c, said, happened, to, &e);
    dispatch_async(dispatch_get_main_queue(), ^{
      if (ok) then();
      else [self showError:e.localizedDescription title:@"The report could not be saved" in:self->win];
    });
  });
}

// ---- Games ----------------------------------------------------------------------------------

// Reads the game list and the missing icons off the main thread. `automatic` refreshes change nothing on
// screen unless something is new, and never interrupt typing.
- (void)refreshGamesSelecting:(NSString *)select automatic:(BOOL)automatic {
  if (automatic && askedScan) return;
  if (!automatic) askedScan = YES;
  NSUInteger scan = ++gamesScan;
  NSSet<NSString *> *have = [NSSet setWithArray:icons.allKeys];
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSArray<NSDictionary *> *list = nivoScanGames();
    NSMutableDictionary<NSString *, NSImage *> *fresh = [NSMutableDictionary dictionary];
    for (NSDictionary *g in list) {
      if ([have containsObject:g[@"appid"]]) continue;
      NSString *path = [g[@"icon"] length] ? g[@"icon"] : nivoSteamArtPath(g[@"appid"], nil);
      NSImage *im = path ? [[NSImage alloc] initWithContentsOfFile:path] : nil;
      if (im) fresh[g[@"appid"]] = im;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
      if (scan != self->gamesScan) return;   // a newer refresh is on its way
      self->askedScan = NO;
      if (automatic && [self->win.firstResponder isKindOfClass:[NSTextView class]]) return;
      [self showGames:list icons:fresh selecting:select automatic:automatic];
    });
  });
}

- (void)showGames:(NSArray<NSDictionary *> *)list icons:(NSDictionary<NSString *, NSImage *> *)fresh
        selecting:(NSString *)select automatic:(BOOL)automatic {
  [icons addEntriesFromDictionary:fresh];
  BOOL same = [list isEqual:games];
  if (same && automatic && !select) {
    if (fresh.count) {
      NSMutableIndexSet *changed = [NSMutableIndexSet indexSet];
      for (NSString *app in fresh) if ([self rowOf:app] >= 0) [changed addIndex:(NSUInteger)[self rowOf:app]];
      [tblGames reloadDataForRowIndexes:changed columnIndexes:[NSIndexSet indexSetWithIndex:0]];
    }
    if (!list.count || !art.image) [self showSelectedGame];   // Steam got installed, or the artwork arrived
    return;
  }
  if (!automatic) [win makeFirstResponder:tblGames];   // commits a half-typed launch argument first
  NSString *keep = select ?: shownAppid ?: cfg[@"last_selected"];
  games = list;
  NSMutableArray *all = [NSMutableArray array];
  NSString *group = nil;
  for (NSDictionary *g in games) {   // already in the order of their groups
    if (![nivoGroupFor(g) isEqualToString:group ?: @""]) [all addObject:group = nivoGroupFor(g)];
    [all addObject:g];
  }
  listRows = all;
  [tblGames reloadData];
  NSInteger sel = [self rowOf:keep];
  if (sel < 0 && games.count) {   // a game rather than a store app, if there is one
    NSDictionary *first = games[0];
    for (NSDictionary *g in games) if (!nivoIsStoreApp(g)) { first = g; break; }
    sel = [self rowOf:first[@"appid"]];
  }
  if (sel >= 0) [tblGames selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)sel] byExtendingSelection:NO];
  [self showSelectedGame];
}

- (void)onRefresh:(id)sender { (void)sender; [self refreshGamesSelecting:nil automatic:NO]; }

- (NSInteger)rowOf:(NSString *)appid {
  for (NSUInteger i = 0; i < listRows.count; i++)
    if ([listRows[i] isKindOfClass:NSDictionary.class] && [listRows[i][@"appid"] isEqualToString:appid ?: @""]) return (NSInteger)i;
  return -1;
}

// nil for a heading or no row.
- (NSDictionary *)gameAtRow:(NSInteger)r {
  id x = (r < 0 || r >= (NSInteger)listRows.count) ? nil : listRows[(NSUInteger)r];
  return [x isKindOfClass:NSDictionary.class] ? x : nil;
}

- (NSDictionary *)selectedGame { return [self gameAtRow:tblGames.selectedRow]; }

- (NSString *)selectedAppId { return [self selectedGame][@"appid"]; }

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tv { (void)tv; return (NSInteger)listRows.count; }
- (BOOL)tableView:(NSTableView *)tv isGroupRow:(NSInteger)row { (void)tv; return ![self gameAtRow:row]; }
- (BOOL)tableView:(NSTableView *)tv shouldSelectRow:(NSInteger)row { (void)tv; return [self gameAtRow:row] != nil; }
- (CGFloat)tableView:(NSTableView *)tv heightOfRow:(NSInteger)row { return [self gameAtRow:row] ? tv.rowHeight : 24; }

- (NSView *)tableView:(NSTableView *)tv viewForTableColumn:(NSTableColumn *)col row:(NSInteger)row {
  (void)col;
  NSDictionary *g = [self gameAtRow:row];
  if (!g) {
    NSTableCellView *h = [tv makeViewWithIdentifier:@"group" owner:self];
    if (!h) {
      h = [[NSTableCellView alloc] init];
      h.identifier = @"group";
      NSTextField *t = nuiLabel(@"", 11, NSFontWeightSemibold, NSColor.secondaryLabelColor);
      [h addSubview:t];
      h.textField = t;
      [NSLayoutConstraint activateConstraints:@[
        [t.leadingAnchor constraintEqualToAnchor:h.leadingAnchor constant:2],
        [t.centerYAnchor constraintEqualToAnchor:h.centerYAnchor],
      ]];
    }
    h.textField.stringValue = listRows[(NSUInteger)row];
    return h;
  }
  NSTableCellView *c = [tv makeViewWithIdentifier:@"game" owner:self];
  if (!c) {
    c = [[NSTableCellView alloc] init];
    c.identifier = @"game";
    NSImageView *iv = [[NSImageView alloc] init];
    iv.translatesAutoresizingMaskIntoConstraints = NO;
    iv.wantsLayer = YES;
    iv.layer.cornerRadius = 5;
    iv.layer.masksToBounds = YES;
    NSTextField *t = nuiLabel(@"", 13, NSFontWeightRegular, nil);
    t.lineBreakMode = NSLineBreakByTruncatingTail;
    [c addSubview:iv];
    [c addSubview:t];
    c.imageView = iv;
    c.textField = t;
    [NSLayoutConstraint activateConstraints:@[
      [iv.leadingAnchor constraintEqualToAnchor:c.leadingAnchor constant:2],
      [iv.centerYAnchor constraintEqualToAnchor:c.centerYAnchor],
      [iv.widthAnchor constraintEqualToConstant:22],
      [iv.heightAnchor constraintEqualToConstant:22],
      [t.leadingAnchor constraintEqualToAnchor:iv.trailingAnchor constant:8],
      [t.trailingAnchor constraintEqualToAnchor:c.trailingAnchor constant:-2],
      [t.centerYAnchor constraintEqualToAnchor:c.centerYAnchor],
    ]];
  }
  c.imageView.image = icons[g[@"appid"]] ?: nuiSymbol(nivoIsStoreApp(g) ? @"bag" : @"gamecontroller", nil);
  c.textField.stringValue = g[@"name"];
  c.toolTip = g[@"name"];
  return c;
}

- (NSString *)tableView:(NSTableView *)tv typeSelectStringForTableColumn:(NSTableColumn *)col row:(NSInteger)row {
  (void)tv; (void)col;
  return [self gameAtRow:row][@"name"];
}

- (void)tableViewSelectionDidChange:(NSNotification *)n {
  (void)n;
  [win makeFirstResponder:tblGames];   // commits a half-typed launch argument to the game it belongs to
  [self showSelectedGame];
}

- (NSMutableDictionary *)profile {
  return shownAppid ? nivoGameProfile(cfg, shownAppid) : nil;
}

- (void)showSelectedGame {
  NSDictionary *g = [self selectedGame];
  if (startNote && ![shownAppid isEqual:g[@"appid"]]) startNote = nil;
  shownAppid = g[@"appid"];
  detailPane.hidden = (g == nil);
  emptyPane.hidden = (g != nil);
  if (!g) {
    win.title = @"NivoVK";
    [self refreshState];
    return;
  }
  win.title = @"NivoVK";
  lbGame.stringValue = g[@"name"];
  BOOL isStore = nivoIsStoreApp(g);
  NSStackView *dispStack = (NSStackView *)((NSBox *)gDisplay).contentView.subviews.firstObject;
  if ([dispStack isKindOfClass:NSStackView.class])
    for (NSUInteger i = 1; i < dispStack.arrangedSubviews.count; i++) dispStack.arrangedSubviews[i].hidden = isStore;
  secPerf.hidden = gPerf.hidden = secCompat.hidden = gCompat.hidden = secAdvRow.hidden = isStore;
  if (isStore) gAdv.hidden = YES;
  secStore.hidden = gStore.hidden = !isStore;
  NSImage *hero = [heroes objectForKey:shownAppid];
  if (!hero) {
    NSString *path = nivoSteamArtPath(shownAppid, @"library_hero.jpg") ?: nivoSteamArtPath(shownAppid, @"library_header.jpg");
    hero = path ? [[NSImage alloc] initWithContentsOfFile:path] : nil;
    if (hero) [heroes setObject:hero forKey:shownAppid];
  }
  art.image = hero;
  art.hidden = (art.image == nil);
  if (![cfg[@"last_selected"] isEqual:g[@"appid"]]) cfg[@"last_selected"] = g[@"appid"];   // saved with the next change

  NSDictionary *p = [self profile];
  NSString *hud = p[@"hud"] ?: @"slim";
  segHud.selectedSegment = [hud isEqualToString:@"off"] ? 0 : ([hud isEqualToString:@"full"] ? 2 : 1);
  swRetina.state = p[@"retina"] ? [p[@"retina"] boolValue] : !nivoIsStoreApp(g);   // same default as the launch code
  swHdr.state = [p[@"hdr_linear"] boolValue];
  swDlss.state = [p[@"dlss_hook"] boolValue];
  swMako.state = [p[@"mako_fg"] boolValue] && hasMako;
  swRt.state = [p[@"ray_tracing"] boolValue];
  swMetal3.state = [p[@"metal3"] boolValue];
  NSString *gfx = p[@"gfx_backend"] ?: @"auto";
  NSInteger gi = 0;
  if ([gfx isEqualToString:@"d3dmetal"] && nivoHasGptk4D3DMetal()) gi = 1;
  else if ([gfx isEqualToString:@"wined3d"]) gi = 2;
  else if ([gfx isEqualToString:@"mach9_kk"]) gi = 3;
  [popGfx selectItemAtIndex:gi];
  [popCompiler selectItemAtIndex:[[p[@"shader_compiler"] ?: @"air" lowercaseString] isEqualToString:@"msl"] ? 0 : 1];
  BOOL ca = [[p[@"cpu_emu"] ?: @"crossarch" lowercaseString] isEqualToString:@"crossarch"] && nivoHasGptk4CrossArch();
  [popCpu selectItemAtIndex:ca ? 1 : 0];
  NSString *mgMode = [(p[@"mem_guard"] ?: @"off") lowercaseString];
  BOOL mgOn = ![mgMode isEqualToString:@"off"];
  swMemGuard.state = mgOn ? NSControlStateValueOn : NSControlStateValueOff;
  NSArray<NSString *> *mgVals = @[@"trim", @"auto", @"6gb", @"8gb", @"10gb", @"12gb", @"16gb"];
  NSUInteger mgi = [mgVals indexOfObject:mgMode];
  [popMemGuard selectItemAtIndex:(mgi == NSNotFound ? 0 : (NSInteger)mgi)];
  NSString *sp = [(p[@"spatial_upscale"] ?: @"off") lowercaseString];
  [popSpatial selectItemAtIndex:[sp isEqualToString:@"metalfx"] ? 1 : ([sp isEqualToString:@"cas"] ? 2 : 0)];

  NSString *wmode = [p[@"window_mode"] isKindOfClass:NSString.class] ? p[@"window_mode"] : @"game";
  swVirtualDesktop.state = [wmode isEqualToString:@"windowed"] ? NSControlStateValueOn : NSControlStateValueOff;

  NSString *res = [p[@"resolution"] isKindOfClass:NSString.class] ? p[@"resolution"] : @"1280x720";
  NSUInteger ri = [@[@"1280x720", @"1600x900", @"1920x1080", @"2560x1440"] indexOfObject:res];
  [popRes selectItemAtIndex:ri == NSNotFound ? 0 : (NSInteger)ri];

  NSString *wver = [p[@"win_version"] isKindOfClass:NSString.class] ? p[@"win_version"] : @"";
  NSUInteger wi = [@[@"", @"win11", @"win10", @"win81", @"win7", @"winxp"] indexOfObject:wver];
  [popWinVer selectItemAtIndex:wi == NSNotFound ? 0 : (NSInteger)wi];

  NSInteger cores = [p[@"cpu_cores"] integerValue];
  NSUInteger ci = [@[@0, @1, @2, @4, @6, @8, @12, @16] indexOfObject:@(cores)];
  [popCores selectItemAtIndex:ci == NSNotFound ? 0 : (NSInteger)ci];

  swDirect.state = nivoDirectExeChoice(p) ? NSControlStateValueOn : NSControlStateValueOff;

  NSDictionary *nextOv = nivoPeekNextLaunchOverride(cfg, shownAppid);
  NSString *nextGfx = nextOv[@"gfx_backend"] ?: @"";
  NSUInteger ni = [@[@"", @"auto", @"d3dmetal", @"wined3d", @"mach9_kk"] indexOfObject:nextGfx];
  [popNextGfx selectItemAtIndex:ni == NSNotFound ? 0 : (NSInteger)ni];

  BOOL antiCheat = !isStore && nivoDetectAntiCheat(g[@"dir"]);
  lbAntiCheat.stringValue = antiCheat ? @"Kernel anti-cheat detected — online play or launch may be blocked on macOS." : @"";
  lbAntiCheat.hidden = !antiCheat;

  BOOL storeManaged = (g[@"epic"] != nil || g[@"bnet"] != nil);
  tfArgs.stringValue = storeManaged ? @"" : p[@"extra_args"] ?: @"";
  tfArgs.hidden = storeManaged;
  lbArgsNote.hidden = !storeManaged;   // Epic / Battle.net start their games, with arguments set there
  if (storeManaged) lbArgsNote.stringValue = g[@"bnet"] ? @"Set in Battle.net" : @"Set in Epic";
  tfDllOverrides.stringValue = [p[@"dll_overrides"] isKindOfClass:NSString.class] ? p[@"dll_overrides"] : @"";
  rowDllOverrides.hidden = isStore;
  swSteamBackground.state = nivoStartsSteamInBackground(p) ? NSControlStateValueOn : NSControlStateValueOff;
  NSNumber *overlay = nivoOverlayChoice(p);
  NSString *steamDir = [nivoPrefixDir() stringByAppendingPathComponent:@"drive_c/Program Files (x86)/Steam"];
  swSteamOverlay.state = (overlay ? overlay.boolValue : nivoSteamOverlayOn(steamDir, g[@"appid"])) ? NSControlStateValueOn : NSControlStateValueOff;
  [self syncOptions];
  [self refreshSteamItem];
  [self refreshState];
}

// Captions and visibility that depend on the other choices and on the installed add-ons.
// Non-applicable backend rows are hidden (with hairlines collapsed) instead of left grayed out.
- (void)syncOptions {
  NSDictionary *g = [self selectedGame];
  BOOL isStore = g && nivoIsStoreApp(g);
  NSInteger gi = popGfx.indexOfSelectedItem;
  BOOL stock = (gi == 3);
  BOOL legacy = (gi == 2);
  BOOL isKk = (gi == 0);
  BOOL isD3dm = (gi == 1);

  [popGfx itemAtIndex:1].enabled = nivoHasGptk4D3DMetal();
  [popGfx itemAtIndex:1].title = nivoHasGptk4D3DMetal() ? @"D3DMetal 4 (DX12)" : @"D3DMetal 4 (not installed)";
  [popNextGfx itemAtIndex:2].enabled = nivoHasGptk4D3DMetal();
  [popNextGfx itemAtIndex:2].title = nivoHasGptk4D3DMetal() ? @"D3DMetal 4 (DX12)" : @"D3DMetal 4 (not installed)";
  [popCpu itemAtIndex:1].enabled = nivoHasGptk4CrossArch();

  rowHdr.hidden = isStore || stock || legacy || isD3dm;
  swHdr.enabled = !stock && !legacy && !isD3dm;
  capHdr.stringValue = @"Also turn on HDR in the game's own settings.";

  BOOL steamGame = g && !isStore && !g[@"exe"] && !g[@"epic"] && !g[@"bnet"] && [g[@"dir"] length];
  NSString *direct = steamGame ? nivoDirectExeChoice([self profile]) : nil;
  rowDirect.hidden = !steamGame;
  capDirect.stringValue = !direct ? @"Starts an .exe you choose, without the game's launcher. Open Steam first if the game needs it."
    : nivoResolveDirectExe(g[@"dir"], direct) ? [NSString stringWithFormat:@"Starts %@. Open Steam first if the game needs it. Some games go back to their launcher anyway, and online play may not work.", direct]
    : [NSString stringWithFormat:@"%@ is missing. Turn this off and on to choose another file.", direct];
  BOOL isDirectExe = (g[@"exe"] != nil && !g[@"epic"] && !g[@"bnet"]) || direct;
  rowVDesk.hidden = isStore || !isDirectExe;
  rowRes.hidden = rowVDesk.hidden || (swVirtualDesktop.state != NSControlStateValueOn);

  rowDlss.hidden = stock || legacy;
  swDlss.enabled = !stock && !legacy;
  rowMako.hidden = stock || legacy;
  swMako.enabled = !stock && !legacy;
  rowRt.hidden = !isKk;
  swRt.enabled = isKk;
  swMako.hidden = !hasMako;
  btnGetMako.hidden = hasMako;
  btnGetMako.title = oldMako ? @"Update…" : @"Get…";
  btnGetMako.accessibilityLabel = oldMako ? @"Update MAKO FG" : @"Get MAKO FG";

  rowMetal3.hidden = !isD3dm;
  swMetal3.enabled = isD3dm;
  capMetal3.stringValue = @"Try it if a game crashes with D3DMetal 4. It can be slower, and some NivoVK extras may do nothing.";
  rowCompiler.hidden = !isKk;
  popCompiler.enabled = isKk;
  rowDriver.hidden = !isKk;
  rowMemGuard.hidden = stock;
  swMemGuard.enabled = !stock;
  BOOL mgOn = !stock && (swMemGuard.state == NSControlStateValueOn);
  rowMemLimit.hidden = !mgOn;
  popMemGuard.enabled = mgOn;
  rowSpatial.hidden = stock;
  popSpatial.enabled = !stock;

  NSString *gfx[] = {
    @"Default for Vulkan, DirectX 11, and DirectX 12 using NivoVK's drivers.",
    @"Apple's DirectX 12 and 11 driver from Game Porting Toolkit 4. Turn HDR on or off in the game's own settings.",
    @"Legacy fallback for older DirectX 9/10/11 games. Disables NivoVK panel features.",
    @"Troubleshooting fallback using Mach9's unmodified Vulkan driver. Disables NivoVK panel features.",
  };
  capGfx.stringValue = gfx[MAX(0, MIN(3, gi))];
  capCpu.stringValue = nivoHasGptk4CrossArch()
    ? (popCpu.indexOfSelectedItem == 1 ? @"Default. Apple's x86-64 translator from your Game Porting Toolkit."
                                       : @"Open-source translator that comes with NivoVK. Try if a game has issues with CrossArch.")
    : @"CrossArch needs the Game Porting Toolkit add-on. Using FEX.";
  NSString *older = nivoChosenDriver([self profile]);
  NSUInteger di = 0;
  if (older && [popDriver itemWithTitle:older]) di = (NSUInteger)[popDriver indexOfItemWithTitle:older];
  [popDriver selectItemAtIndex:(NSInteger)di];
  popDriver.enabled = isKk && !gettingDriver;
  capDriver.stringValue = gettingDriver ? @"Downloading…"
    : [older hasPrefix:@"test-"] ? @"A driver to try out, from your NivoVK drivers folder."
    : older ? @"The Vulkan driver of an older NivoVK. Newer options may do nothing with it."
            : @"Choose an older driver if this game got worse after an update.";
  capRt.stringValue = @"Slows most games down. Games that require ray tracing won't start without it.";
  capCompiler.stringValue = popCompiler.indexOfSelectedItem == 1
        ? @"Default. Prepares Vulkan shaders faster for shorter first loads."
        : @"Fallback compiler if a Vulkan game has visual glitches with Fast (AIR).";
  capNextGfx.stringValue = popNextGfx.indexOfSelectedItem > 0
    ? @"Armed for the next launch only — resets automatically after you press Play."
    : @"Try another graphics engine once without changing this game's saved settings.";
  uint64_t wsMB = nivoRecommendedWorkingSetMB();
  static const uint64_t kMgCapsMB[] = {0, 0, 6144, 8192, 10240, 12288, 16384};
  for (NSInteger i = 2; i < 7; i++) [popMemGuard itemAtIndex:i].enabled = (wsMB > kMgCapsMB[i]);
  uint64_t effMB = nivoMemoryGuardBudgetMB([self profile]);
  capMemGuard.stringValue = effMB > 0
    ? [NSString stringWithFormat:@"Reports a %.1f GB soft VRAM budget (of %.1f GB GPU working set) and trims idle caches on macOS memory pressure.", effMB / 1024.0, wsMB / 1024.0]
    : (popMemGuard.indexOfSelectedItem == 1
        ? @"Auto: caps VRAM budget automatically on 8–16 GB Macs to prevent swap; trim-only on 24 GB+ Macs."
        : @"Trims idle caches and temporarily lowers VRAM budget only under macOS memory pressure.");
  capSpatial.stringValue = @"For games without DLSS or XeSS: lower in-game resolution to upscale cleanly to Retina. Skips automatically when DLSS/XeSS runs.";

  // Count non-default overrides inside Advanced & Troubleshooting for the collapsed badge.
  int advCount = 0;
  if (popNextGfx.indexOfSelectedItem > 0) advCount++;
  if (!rowMetal3.hidden && swMetal3.state == NSControlStateValueOn) advCount++;
  if (!rowDriver.hidden && popDriver.indexOfSelectedItem > 0) advCount++;
  if (popWinVer.indexOfSelectedItem > 0) advCount++;
  if (popCores.indexOfSelectedItem > 0) advCount++;
  lbAdvBadge.stringValue = advCount > 0 ? [NSString stringWithFormat:@"Set here: %d", advCount] : @"";
  lbAdvBadge.hidden = (advCount == 0);
  btnAdvToggle.image = nuiSymbol(advExpanded ? @"chevron.down" : @"chevron.right", @"Advanced & Troubleshooting");
  secAdvRow.hidden = isStore;
  gAdv.hidden = isStore || !advExpanded;

  BOOL viaSteam = g && !isStore && !g[@"exe"] && nivoIsSteamAppid(g[@"appid"]);
  int steamCount = (swSteamBackground.state == NSControlStateValueOff) + (swSteamOverlay.state == NSControlStateValueOff);
  lbSteamBadge.stringValue = steamCount ? [NSString stringWithFormat:@"Set here: %d", steamCount] : @"";
  lbSteamBadge.hidden = !steamCount;
  btnSteamToggle.image = nuiSymbol(steamExpanded ? @"chevron.down" : @"chevron.right", @"Steam Optimizations");
  secSteamRow.hidden = !viaSteam;
  gSteam.hidden = !viaSteam || !steamExpanded;

  [self syncGroupHairlines:gDisplay];
  BOOL anyPerf = !isStore && [self syncGroupHairlines:gPerf];
  secPerf.hidden = gPerf.hidden = !anyPerf;
  if (!isStore) {
    [self syncGroupHairlines:gCompat];
    [self syncGroupHairlines:gAdv];
  }
}

- (void)onToggleAdvanced:(id)sender {
  (void)sender;
  advExpanded = !advExpanded;
  [self syncOptions];
}

- (void)onToggleSteam:(id)sender {
  (void)sender;
  steamExpanded = !steamExpanded;
  [self syncOptions];
  if (gSteam.hidden) return;
  [win.contentView layoutSubtreeIfNeeded];   // it is the last section: bring the new rows into view
  [gSteam scrollRectToVisible:gSteam.bounds];
}

- (void)onOptionChanged:(id)sender {
  NSMutableDictionary *p = [self profile];
  if (!p) return;
  // Write only what was changed: a choice that needs a missing add-on must survive editing the others.
  if (sender == segHud) p[@"hud"] = @[@"off", @"slim", @"full"][(NSUInteger)segHud.selectedSegment];
  else if (sender == swRetina) p[@"retina"] = @(swRetina.state == NSControlStateValueOn);
  else if (sender == swHdr) p[@"hdr_linear"] = @(swHdr.state == NSControlStateValueOn);
  else if (sender == swDlss) p[@"dlss_hook"] = @(swDlss.state == NSControlStateValueOn);
  else if (sender == swMako) p[@"mako_fg"] = @(swMako.state == NSControlStateValueOn);
  else if (sender == swMetal3) p[@"metal3"] = @(swMetal3.state == NSControlStateValueOn);
  else if (sender == swRt) p[@"ray_tracing"] = @(swRt.state == NSControlStateValueOn);
  else if (sender == popGfx) p[@"gfx_backend"] = @[@"auto", @"d3dmetal", @"wined3d", @"mach9_kk"][(NSUInteger)popGfx.indexOfSelectedItem];
  else if (sender == popCompiler) p[@"shader_compiler"] = popCompiler.indexOfSelectedItem == 1 ? @"air" : @"msl";
  else if (sender == popDriver) {
    NSString *v = popDriver.indexOfSelectedItem > 0 ? popDriver.titleOfSelectedItem : nil;
    if (v && ![v hasPrefix:@"test-"] && !nivoOlderDriverIcd(v)) { [self getDriver:v for:p]; return; }
    p[@"driver"] = v;
  }
  else if (sender == popCpu) p[@"cpu_emu"] = popCpu.indexOfSelectedItem == 1 ? @"crossarch" : @"fex";
  else if (sender == swMemGuard) {
    if (swMemGuard.state == NSControlStateValueOff) {
      p[@"mem_guard"] = @"off";
    } else {
      NSArray<NSString *> *mgVals = @[@"trim", @"auto", @"6gb", @"8gb", @"10gb", @"12gb", @"16gb"];
      NSInteger idx = popMemGuard.indexOfSelectedItem;
      p[@"mem_guard"] = (idx >= 0 && idx < (NSInteger)mgVals.count) ? mgVals[(NSUInteger)idx] : @"trim";
    }
  }
  else if (sender == popMemGuard) {
    NSArray<NSString *> *mgVals = @[@"trim", @"auto", @"6gb", @"8gb", @"10gb", @"12gb", @"16gb"];
    NSInteger idx = popMemGuard.indexOfSelectedItem;
    p[@"mem_guard"] = (idx >= 0 && idx < (NSInteger)mgVals.count) ? mgVals[(NSUInteger)idx] : @"trim";
  }
  else if (sender == popSpatial) p[@"spatial_upscale"] = @[@"off", @"metalfx", @"cas"][(NSUInteger)MAX(0, MIN(2, popSpatial.indexOfSelectedItem))];
  else if (sender == swDirect) {
    if (swDirect.state == NSControlStateValueOn) { [self chooseDirectExe]; return; }
    [p removeObjectForKey:kDirectExeKey];
  }
  else if (sender == swVirtualDesktop) p[@"window_mode"] = (swVirtualDesktop.state == NSControlStateValueOn) ? @"windowed" : @"game";
  else if (sender == popRes) p[@"resolution"] = @[@"1280x720", @"1600x900", @"1920x1080", @"2560x1440"][(NSUInteger)popRes.indexOfSelectedItem];
  else if (sender == popWinVer) p[@"win_version"] = @[@"", @"win11", @"win10", @"win81", @"win7", @"winxp"][(NSUInteger)popWinVer.indexOfSelectedItem];
  else if (sender == popCores) p[@"cpu_cores"] = @[@0, @1, @2, @4, @6, @8, @12, @16][(NSUInteger)popCores.indexOfSelectedItem];
  else if (sender == popNextGfx) {
    NSInteger idx = popNextGfx.indexOfSelectedItem;
    if (idx <= 0) nivoClearNextLaunchOverride(cfg);
    else cfg[kNextOverrideKey] = @{@"appid": shownAppid ?: @"*", @"gfx_backend": @[@"", @"auto", @"d3dmetal", @"wined3d", @"mach9_kk"][(NSUInteger)idx]};
  }
  else if (sender == swSteamBackground) p[@"steam_background"] = @(swSteamBackground.state == NSControlStateValueOn);
  else if (sender == swSteamOverlay) p[@"steam_overlay"] = @(swSteamOverlay.state == NSControlStateValueOn);
  else if (sender == tfArgs) p[@"extra_args"] = tfArgs.stringValue ?: @"";
  else if (sender == tfDllOverrides) {
    NSString *norm = nivoSanitizeDllOverrides(tfDllOverrides.stringValue ?: @"");
    p[@"dll_overrides"] = norm;
    if (![tfDllOverrides.stringValue isEqualToString:norm]) tfDllOverrides.stringValue = norm;
  }
  nivoSaveConfig(cfg);
  [self syncOptions];
  [self refreshTip];
  [self refreshState];
}

// Direct launch turns on only once a program in the game's folder is chosen.
- (void)chooseDirectExe {
  swDirect.state = NSControlStateValueOff;
  NSDictionary *g = [self selectedGame];
  NSMutableDictionary *p = [self profile];
  NSString *dir = g[@"dir"];
  if (!p || !dir.length) return;
  [self pickFile:[NSString stringWithFormat:@"Choose the program that starts %@.", g[@"name"]] type:@"exe" from:dir in:win then:^(NSString *path) {
    [self setDirectExe:path dir:dir for:p];
  }];
}

- (void)setDirectExe:(NSString *)path dir:(NSString *)dir for:(NSMutableDictionary *)p {
  NSString *rel = nivoDirectExePath(dir, path);
  if (!rel) { [self showError:@"Choose an .exe file inside the game's own folder." title:@"This file can't be used" in:win]; return; }
  p[kDirectExeKey] = rel;
  nivoSaveConfig(cfg);
  [self showSelectedGame];
}

// Older drivers are downloaded when a game first uses them. The choice is saved once the driver is there.
- (void)getDriver:(NSString *)version for:(NSMutableDictionary *)p {
  gettingDriver = YES;
  [self syncOptions];
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSString *msg = nil;
    BOOL ok = nivoDownloadDriver(version, &msg);
    dispatch_async(dispatch_get_main_queue(), ^{
      self->gettingDriver = NO;
      if (ok) { p[@"driver"] = version; nivoSaveConfig(self->cfg); }
      [self syncOptions];
      [self refreshState];
      if (!ok) [self showError:msg title:@"The driver could not be downloaded" in:self->win];
    });
  });
}

- (void)controlTextDidEndEditing:(NSNotification *)n {
  if (n.object == tfArgs && ![tfArgs.stringValue isEqualToString:[self profile][@"extra_args"] ?: @""]) [self onOptionChanged:tfArgs];
  if (n.object == tfDllOverrides && ![tfDllOverrides.stringValue isEqualToString:[self profile][@"dll_overrides"] ?: @""]) [self onOptionChanged:tfDllOverrides];
}

// ---- Running state --------------------------------------------------------------------------

- (NSString *)nameFor:(NSString *)appid {
  for (NSDictionary *g in games) if ([g[@"appid"] isEqualToString:appid]) return g[@"name"];
  return @"The game";
}

- (void)refreshState {
  NSString *sel = [self selectedAppId];
  NSDictionary *selGame = [self selectedGame];
  BOOL selRunning = sel && ([sel isEqualToString:runningAppid ?: @""] || [runningLocalAppids containsObject:sel]);
  BOOL selCanCompanion = runningAppid && sel && !selRunning && nivoCanLaunchAsCompanion(sel, selGame);
  BOOL prefixOk = !prefixStateKnown || prefixAvailable;
  NSString *prefixErr = prefixUnavailableErr;
  BOOL busy = gettingWine || launching || stopping || restartingController || startingAppid != nil;
  NSString *text = @"";
  if (stopping) text = @"Stopping Steam and games…";
  else if (restartingController) text = @"Applying controller setting…";
  else if (gettingWine) text = @"Downloading Wine…";
  else if (!prefixOk) text = prefixErr ?: @"The external drive for your Windows folder is not connected.";
  else if (launching && !startingAppid) text = nivoSteamInstalled() ? @"Opening Steam…" : @"Preparing the Steam installer…";
  else if (startingAppid) text = [startingAppid isEqualToString:sel ?: @""]
    ? @"Starting…" : [NSString stringWithFormat:@"Starting %@…", [self nameFor:startingAppid]];
  else if (selRunning) text = @"Running. Changes apply the next time you start it.";
  else if (selCanCompanion) text = [NSString stringWithFormat:@"%@ is running. You can run this app alongside it.", [self nameFor:runningAppid]];
  else if (runningAppid) text = [NSString stringWithFormat:@"%@ is running.", [self nameFor:runningAppid]];
  else if (startNote) text = startNote;
  else if (sel && NSProcessInfo.processInfo.lowPowerModeEnabled) text = nivoHeatText(NSProcessInfoThermalStateNominal, YES, NO);
  lbStatus.stringValue = text;
  lbStatus.hidden = !text.length;
  btnReport.hidden = !startNote || text != startNote;
  [self refreshRating];
  spin.hidden = !busy;
  if (busy) [spin startAnimation:nil]; else [spin stopAnimation:nil];
  btnPlay.enabled = sel && !busy && prefixOk && (!runningAppid || selCanCompanion);
  btnPlay.title = selRunning ? @"Playing" : (selCanCompanion ? @"Run Alongside" : @"Play");
  btnEmpty.enabled = !busy && !updating && prefixOk;
  if (!sel) [self refreshEmpty];
  [self refreshImport];
  [win.toolbar validateVisibleItems];
  if (btnControllerRestart) btnControllerRestart.enabled = ![self wineBusyForController];
}

- (void)refreshImport {
  BOOL crossOver = [NSFileManager.defaultManager fileExistsAtPath:nivoCrossOverBottles()];
  btnEmptyImport.hidden = !crossOver || setupPending;
  btnEmptyImport.enabled = [self canDo:@selector(onImportGame:)];
  btnEmptyAdd.hidden = !nivoFindWine();   // a game without Steam needs only Wine
}

// ---- First start ----------------------------------------------------------------------------

- (NSView *)setupRow:(NSString *)title caption:(NSTextField *)caption done:(BOOL)done busy:(BOOL)busy {
  NSView *mark;
  if (busy) {
    NSProgressIndicator *p = [[NSProgressIndicator alloc] init];
    p.style = NSProgressIndicatorStyleSpinning;
    p.controlSize = NSControlSizeSmall;
    [p startAnimation:nil];
    mark = p;
  } else {
    NSImageView *iv = [NSImageView imageViewWithImage:nuiSymbol(done ? @"checkmark.circle.fill" : @"circle", done ? @"Done" : @"Not done yet")];
    iv.contentTintColor = done ? NSColor.systemGreenColor : NSColor.tertiaryLabelColor;
    mark = iv;
  }
  return [self rowTitle:title caption:caption control:mark];
}

// The pane without a selected game: what is still missing, or how to get the first game.
- (void)refreshEmpty {
  BOOL wine = nivoFindWine() != nil, steam = nivoSteamInstalled(), was = setupPending;
  BOOL steamBusy = launching && !startingAppid && !steam;
  setupPending = !wine || !steam;
  BOOL crossOver = [NSFileManager.defaultManager fileExistsAtPath:nivoCrossOverBottles()];
  lbEmptyTitle.stringValue = setupPending ? @"Welcome to NivoVK" : @"No Games Yet";
  lbEmptyText.stringValue = setupPending
    ? @"NivoVK plays Windows games from Steam and other stores. It needs two things first, and gets both for you."
    : crossOver ? @"Install a game in Steam, import one you already have in CrossOver, or add a game that doesn't use Steam."
                : @"Install a game in Steam, or add a game that doesn't use Steam.";
  btnEmpty.title = !wine ? @"Set Up NivoVK" : steam ? @"Open Steam" : @"Install Steam";
  btnEmpty.keyEquivalent = setupPending ? @"\r" : @"";
  setupList.hidden = !setupPending;
  if (was && !setupPending) {   // Steam just arrived: the add-ons are the last step
    [self refreshSteamItem];
    [self performSelector:@selector(offerAddons) withObject:nil afterDelay:0.4];
  }
  NSString *prefixLoc = cachedMainPrefixDir.length ? cachedMainPrefixDir : nivoDefaultMainBottleDir();
  BOOL canLoc = prefixStateKnown && mainPrefixEmpty && !nivoPrefixEnvOverride();
  NSString *now = [NSString stringWithFormat:@"%d%d%d%d%d|%@|%d", wine, steam, gettingWine, steamBusy, installerOpened, prefixLoc, canLoc];
  if (!setupPending || [now isEqualToString:setupShown ?: @""]) return;
  setupShown = now;
  for (NSView *v in setupList.arrangedSubviews.copy) [v removeFromSuperview];
  capWine = nuiCaption(wine ? @"Installed." : gettingWine ? [self wineProgress]
                       : [NSString stringWithFormat:@"Runs Windows programs on your Mac. Downloads about %d MB.", nivoWineMegabytes()]);
  NSString *st = steam ? @"Installed." : steamBusy ? @"Preparing Steam's installer. This can take a minute."
    : installerOpened ? @"Follow the steps in Steam's installer window, then sign in."
    : @"Valve's own installer opens after that. Sign in with your Steam account.";
  NSMutableArray<NSView *> *setupRows = [@[
    [self setupRow:@"Wine" caption:capWine done:wine busy:gettingWine],
    [self setupRow:@"Steam" caption:nuiCaption(st) done:steam busy:steamBusy],
  ] mutableCopy];
  if (canLoc) {
    NSButton *btnLoc = [NSButton buttonWithTitle:@"Choose location…" target:self action:@selector(onChoosePrefixLocationFromWelcome:)];
    [setupRows addObject:[self rowTitle:@"Windows folder (experimental)" caption:nuiCaption(prefixLoc) control:btnLoc]];
  }
  NSView *g = [self groupWithRows:setupRows];
  [setupList addArrangedSubview:g];
  [g.widthAnchor constraintEqualToAnchor:setupList.widthAnchor].active = YES;
}

- (void)onChoosePrefixLocationFromWelcome:(id)sender {
  (void)sender;
  [self choosePrefixLocationInWindow:win];
}

- (void)choosePrefixLocationInWindow:(NSWindow *)sheetWin {
  NSOpenPanel *p = [NSOpenPanel openPanel];
  p.canChooseFiles = NO;
  p.canChooseDirectories = YES;
  p.canCreateDirectories = YES;
  p.allowsMultipleSelection = NO;
  p.message = @"Choose an empty folder on an APFS drive for NivoVK's Windows folder (Steam and games).";
  p.prompt = @"Choose Location";
  [p beginSheetModalForWindow:sheetWin ?: win completionHandler:^(NSModalResponse r) {
    if (r != NSModalResponseOK || !p.URL.path.length) return;
    NSString *chosen = p.URL.path.stringByStandardizingPath;
    // If user selected a bare external volume root (/Volumes/<Drive>), place the prefix in a subfolder.
    if (nivoIsVolumeRoot(chosen)) {
      chosen = [chosen stringByAppendingPathComponent:kDefaultExternalFolderName];
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
      NSString *err = nil;
      BOOL ok = nivoSetMainPrefixLocation(chosen, &err);
      NSString *availErr = nil;
      BOOL avail = nivoPrefixAvailable(&availErr);
      BOOL empty = nivoMainPrefixIsEmpty();
      NSString *mainDir = nivoMainBottleDir();
      dispatch_async(dispatch_get_main_queue(), ^{
        if (!ok) {
          [self showError:err ?: @"Could not use this location." title:@"Location could not be set" in:sheetWin ?: self->win];
          return;
        }
        self->prefixStateKnown = YES;
        self->prefixAvailable = avail;
        self->prefixUnavailableErr = availErr;
        self->mainPrefixEmpty = empty;
        self->cachedMainPrefixDir = mainDir;
        self->setupShown = nil;
        [self refreshEmpty];
        [self refreshState];
        if (self->storageCtrl) [self->storageCtrl refresh];
      });
    });
  }];
}

- (void)resetPrefixLocationInWindow:(NSWindow *)sheetWin {
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSString *err = nil;
    BOOL ok = nivoSetMainPrefixLocation(nil, &err);
    NSString *availErr = nil;
    BOOL avail = nivoPrefixAvailable(&availErr);
    BOOL empty = nivoMainPrefixIsEmpty();
    NSString *mainDir = nivoMainBottleDir();
    dispatch_async(dispatch_get_main_queue(), ^{
      if (!ok) {
        [self showError:err ?: @"Could not reset location." title:@"Location could not be reset" in:sheetWin ?: self->win];
        return;
      }
      self->prefixStateKnown = YES;
      self->prefixAvailable = avail;
      self->prefixUnavailableErr = availErr;
      self->mainPrefixEmpty = empty;
      self->cachedMainPrefixDir = mainDir;
      self->setupShown = nil;
      [self refreshEmpty];
      [self refreshState];
      if (self->storageCtrl) [self->storageCtrl refresh];
    });
  });
}

- (NSString *)wineProgress {
  NSString *rt = [nivoSupportDir() stringByAppendingPathComponent:@"runtime"];
  if ([NSFileManager.defaultManager fileExistsAtPath:[rt stringByAppendingPathComponent:@"wine-staging"]]) return @"Unpacking…";
  unsigned long long mb = nivoFileSize([rt stringByAppendingPathComponent:@"wine.tar.xz.part"]) / 1000000;
  return mb ? [NSString stringWithFormat:@"Downloading… %llu of %d MB", mb, nivoWineMegabytes()] : @"Downloading…";
}

// Same download as `nivovk setup`. Then goes on with what was asked for: Steam (or its installer), or a game.
- (void)getWineThenLaunch:(NSString *)appid {
  if (gettingWine || updating) return;
  gettingWine = YES;
  wineTimer = [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *t) {
    (void)t;
    self->capWine.stringValue = [self wineProgress];
  }];
  [self refreshSubtitle];
  [self refreshState];
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSString *msg = nil;
    BOOL ok = nivoDownloadWine(&msg);
    if (ok && !getenv("NIVOVK_HOME")) nivoCreateSpotlightShortcut();   // not for a test copy of the settings
    dispatch_async(dispatch_get_main_queue(), ^{ [self gotWine:ok message:msg thenLaunch:appid]; });
  });
}

- (void)gotWine:(BOOL)ok message:(NSString *)msg thenLaunch:(NSString *)appid {
  [wineTimer invalidate];
  wineTimer = nil;
  gettingWine = NO;
  [self refreshSubtitle];
  [self refreshState];
  if (ok && nivoFindWine()) [self launch:appid];
  else [self showError:msg title:@"Wine could not be installed" in:win];
}

// Looks through the process list off the main thread. Only while the Launcher is in front or a game is
// starting, so it costs a running game nothing.
- (void)pollState {
  [self refreshSubtitle];
  if (setupPending && ![self selectedGame] && nivoSteamInstalled() && nivoFindWine()) [self refreshState];   // also while its installer is in front
  // While a game has the screen, look once a minute only: enough to know how long it was played
  if (!startingAppid && !NSApp.active && (!runningAppid || -lastPoll.timeIntervalSinceNow < 60)) return;
  lastPoll = NSDate.date;
  NSArray<NSDictionary *> *list = games;
  NSString *starting = launching ? nil : startingAppid;   // nothing to judge until Steam has been asked
  NSDate *since = startingSince;
  unsigned long long logStart = steamLogStart;
  NSString *prevRun = runningAppid;
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
    NSString *availErr = nil;
    BOOL avail = nivoPrefixAvailable(&availErr);
    BOOL empty = avail && nivoMainPrefixIsEmpty();
    NSString *mainDir = nivoMainBottleDir();
    NSString *run = nil;
    NSMutableSet<NSString *> *localRuns = [NSMutableSet set];
    if (avail && nivoFindGame(@"")) {
      for (NSDictionary *g in list) {
        if (nivoIsStoreApp(g)) continue;
        NSString *gid = g[@"appid"];
        if (nivoCanLaunchAsCompanion(gid, g)) {
          if (nivoFindLocalExeExact(g[@"exe"]) != 0) [localRuns addObject:gid];
          continue;   // companion apps stay in runningLocalAppids so primary games remain launchable
        }
        BOOL isRunning = g[@"exe"] ? (nivoFindLocalGame(g) != 0)
                                   : ([g[@"installdir"] length] && nivoFindGame(g[@"installdir"]) != 0);
        if (isRunning) {
          if (prevRun && [gid isEqualToString:prevRun]) run = gid;
          else if (!run) run = gid;
        }
      }
    }
    BOOL startingIsRunning = starting && ([starting isEqualToString:run ?: @""] || [localRuns containsObject:starting]);
    BOOL watch = starting && !startingIsRunning, opened = NO;
    for (NSDictionary *g in watch ? list : @[])   // a store app never counts as a running game
      if ([g[@"appid"] isEqualToString:starting] && nivoIsStoreApp(g)) opened = nivoFindStoreApp() != 0;
    BOOL startingIsSteam = starting && !nivoIsLocalId(starting);
    BOOL ended = watch && startingIsSteam && !run && nivoGameEndedInLog(nivoSteamProcessLog(), logStart, starting);
    BOOL steam = watch && nivoFindSteam(nil) != 0;
    NSArray<NSDictionary *> *ctrls = nivoConnectedControllers();
    dispatch_async(dispatch_get_main_queue(), ^{
      BOOL ctrlsChanged = ![self->connectedControllers isEqualToArray:ctrls];
      self->connectedControllers = ctrls;
      self->prefixStateKnown = YES;
      self->prefixAvailable = avail;
      self->prefixUnavailableErr = availErr;
      self->mainPrefixEmpty = empty;
      self->cachedMainPrefixDir = mainDir;
      self->runningAppid = run;
      self->runningLocalAppids = localRuns.copy;
      [self notePlaying:run];
      if (startingIsRunning || (opened && since == self->startingSince)) { self->startingAppid = nil; self->startNote = nil; }
      else if (starting && since == self->startingSince) [self noteStartOf:starting ended:ended steam:steam];
      [self refreshState];
      if (ctrlsChanged) [self refreshTip];
      if (self->settingsWin.visible) [self refreshControllerRow];
    });
  });
}

// A game that Steam closed again, a Steam that went away, or three minutes of nothing: give Play back.
// ---- How games run --------------------------------------------------------------------------

static const NSTimeInterval kLongestLook = 60;   // seconds between two looks at the running game

// After a game was played for ten minutes, its page asks once how it ran. No window, no second time.
- (void)notePlaying:(NSString *)run {
  if (run && [run isEqual:playedAppid]) {
    NSTimeInterval gone = MIN(MAX(-playedLast.timeIntervalSinceNow, 0), kLongestLook);   // a Mac that slept is not a hot one
    NSProcessInfo *pi = NSProcessInfo.processInfo;
    if (nivoIsHot(pi.thermalState)) playedHot += gone;
    if (pi.lowPowerModeEnabled) playedLowPower += gone;
    playedLast = NSDate.date;
    [self recordRun:run];
    return;
  }
  NSArray *asked = [cfg[@"compat_asked"] isKindOfClass:NSArray.class] ? cfg[@"compat_asked"] : @[];
  if (playedAppid && [playedLast timeIntervalSinceDate:playedSince] >= 600 && ![asked containsObject:playedAppid]) {
    askAppid = playedAppid;
    cfg[@"compat_asked"] = [asked arrayByAddingObject:playedAppid];
    nivoSaveConfig(cfg);
  }
  if (playedAppid) [self recordRun:playedAppid];   // the last counts, written after the last look
  playedAppid = run;
  playedSince = playedLast = run ? NSDate.date : nil;
  playedHot = playedLowPower = 0;
}

// Keep what the running game says in status.txt (d3dm_mako_hook.m) for its page. Vulkan games write none.
- (void)recordRun:(NSString *)run {
  NSString *path = [nivoSupportDir() stringByAppendingPathComponent:@"status.txt"];
  NSDate *date = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil][NSFileModificationDate];
  NSMutableDictionary *now = [NSMutableDictionary dictionary];
  if (date && [date compare:playedSince] == NSOrderedDescending)
    for (NSString *line in [[NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil] componentsSeparatedByString:@"\n"])
      for (NSString *key in @[@"nr", @"fg", @"route", @"api", @"upscale", @"play_s", @"fps"])
        if ([line hasPrefix:[key stringByAppendingString:@"="]]) now[key] = [line substringFromIndex:key.length + 1];
  NSString *slow = nivoSlowFramesPath();
  date = [NSFileManager.defaultManager attributesOfItemAtPath:slow error:nil][NSFileModificationDate];
  if (date && playedSince && [date compare:playedSince] == NSOrderedDescending)
    now[@"slow_frames"] = nivoSlowFrames([NSData dataWithContentsOfFile:slow]);
  if (playedHot >= kNivoHeatMinSeconds) now[@"hot_s"] = @((NSInteger)playedHot);
  if (playedLowPower >= kNivoHeatMinSeconds) now[@"low_power_s"] = @((NSInteger)playedLowPower);
  if (!now[@"route"]) {
    NSString *gfx = nivoGameProfile(cfg, run)[@"gfx_backend"] ?: @"auto";
    if ([gfx isEqualToString:@"wined3d"]) now[@"route"] = @"wined3d";
    else if ([gfx isEqualToString:@"mach9_kk"]) now[@"route"] = @"kosmickrisp";
    else if ([gfx isEqualToString:@"auto"] && playedSince && [NSDate.date timeIntervalSinceDate:playedSince] >= 15.0)
      now[@"route"] = @"kosmickrisp";
  }
  NSDictionary *all = [cfg[@"last_run"] isKindOfClass:NSDictionary.class] ? cfg[@"last_run"] : @{};
  NSDictionary *prev = [all[run] isKindOfClass:NSDictionary.class] ? all[run] : nil;
  if ([prev isEqual:now] || (!now.count && prev && ![prev[@"start_failed"] boolValue])) return;
  NSMutableDictionary *m = [all mutableCopy];
  m[run] = now;
  cfg[@"last_run"] = m;
  nivoSaveConfig(cfg);
  [self refreshRating];
}

- (NSString *)lastRunText:(NSDictionary *)g {
  NSDictionary *all = [cfg[@"last_run"] isKindOfClass:NSDictionary.class] ? cfg[@"last_run"] : nil, *l = all[g[@"appid"]];
  if (![l isKindOfClass:NSDictionary.class]) return @"Play it once to see suggested settings and whether all features ran.";
  NSMutableArray *t = [NSMutableArray array];
  NSString *ar = nivoApiRouteText(l);
  if (ar.length) [t addObject:ar];
  NSString *fgWhy = nuiFgWhyText(l[@"fg"]);
  if (fgWhy) [t addObject:[@"NivoFG didn't run: " stringByAppendingString:fgWhy]];
  NSString *nrWhy = nuiAneWhyText(l[@"nr"]);
  if (nrWhy) [t addObject:[@"NivoANE didn't run: " stringByAppendingString:nrWhy]];
  NSString *slow = nivoStutterText(l[@"slow_frames"]);
  if (slow) [t addObject:slow];
  NSString *heat = nivoHeatLastText(l);
  if (heat && !(slow && [nivoStutterCause(l[@"slow_frames"]) isEqual:@"heat"])) [t addObject:heat];   // said already
  return [t componentsJoinedByString:@"\n"];
}

// One actionable suggestion after the first launch, never applied without clicking Apply.
// Read only the PE import directory DLL names of a Windows .exe (bounds-checked, < 1 ms).
static void nivoProbePeImports(NSString *exePath, BOOL *outDx12, BOOL *outVk) {
  FILE *fp = fopen(exePath.fileSystemRepresentation, "rb");
  if (!fp) return;
  uint8_t dos[64];
  if (fread(dos, 1, sizeof(dos), fp) != sizeof(dos) || dos[0] != 'M' || dos[1] != 'Z') { fclose(fp); return; }
  uint32_t peOff = (uint32_t)dos[60] | ((uint32_t)dos[61] << 8) | ((uint32_t)dos[62] << 16) | ((uint32_t)dos[63] << 24);
  if (peOff > 0x100000 || fseek(fp, (long)peOff, SEEK_SET) != 0) { fclose(fp); return; }
  uint8_t pe[24];
  if (fread(pe, 1, sizeof(pe), fp) != sizeof(pe) || memcmp(pe, "PE\0\0", 4) != 0) { fclose(fp); return; }
  uint16_t nSec = (uint16_t)pe[6] | ((uint16_t)pe[7] << 8);
  uint16_t optSize = (uint16_t)pe[20] | ((uint16_t)pe[21] << 8);
  if (nSec == 0 || nSec > 96 || optSize < 120 || optSize > 4096) { fclose(fp); return; }
  uint8_t opt[256];
  size_t optRead = optSize < sizeof(opt) ? optSize : sizeof(opt);
  if (fread(opt, 1, optRead, fp) != optRead) { fclose(fp); return; }
  uint16_t magic = (uint16_t)opt[0] | ((uint16_t)opt[1] << 8);
  size_t impDirOff = (magic == 0x20b) ? 120 : (magic == 0x10b ? 104 : 0);   // PE32+ vs PE32
  if (!impDirOff || impDirOff + 8 > optRead) { fclose(fp); return; }
  uint32_t impRva = (uint32_t)opt[impDirOff] | ((uint32_t)opt[impDirOff + 1] << 8) |
                    ((uint32_t)opt[impDirOff + 2] << 16) | ((uint32_t)opt[impDirOff + 3] << 24);
  if (!impRva) { fclose(fp); return; }
  if (fseek(fp, (long)(peOff + 24 + optSize), SEEK_SET) != 0) { fclose(fp); return; }
  struct { uint32_t vaddr, vsize, rawptr, rawsize; } secs[96], *sp = secs;
  for (uint16_t i = 0; i < nSec; i++) {
    uint8_t sh[40];
    if (fread(sh, 1, 40, fp) != 40) { fclose(fp); return; }
    secs[i].vsize   = (uint32_t)sh[8]  | ((uint32_t)sh[9]  << 8) | ((uint32_t)sh[10] << 16) | ((uint32_t)sh[11] << 24);
    secs[i].vaddr   = (uint32_t)sh[12] | ((uint32_t)sh[13] << 8) | ((uint32_t)sh[14] << 16) | ((uint32_t)sh[15] << 24);
    secs[i].rawsize = (uint32_t)sh[16] | ((uint32_t)sh[17] << 8) | ((uint32_t)sh[18] << 16) | ((uint32_t)sh[19] << 24);
    secs[i].rawptr  = (uint32_t)sh[20] | ((uint32_t)sh[21] << 8) | ((uint32_t)sh[22] << 16) | ((uint32_t)sh[23] << 24);
  }
  uint64_t (^rvaToOff)(uint32_t) = ^uint64_t(uint32_t rva) {
    for (uint16_t i = 0; i < nSec; i++) {
      uint32_t span = sp[i].vsize > sp[i].rawsize ? sp[i].vsize : sp[i].rawsize;
      if (rva >= sp[i].vaddr && rva - sp[i].vaddr < span) {
        uint32_t delta = rva - sp[i].vaddr;
        if (delta < sp[i].rawsize) return (uint64_t)sp[i].rawptr + delta;
      }
    }
    return UINT64_MAX;
  };
  uint64_t impOff = rvaToOff(impRva);
  if (impOff == UINT64_MAX) { fclose(fp); return; }
  for (int i = 0; i < 256; i++) {
    uint8_t desc[20];
    if (fseek(fp, (long)(impOff + (uint64_t)i * 20), SEEK_SET) != 0 || fread(desc, 1, 20, fp) != 20) break;
    uint32_t nameRva = (uint32_t)desc[12] | ((uint32_t)desc[13] << 8) | ((uint32_t)desc[14] << 16) | ((uint32_t)desc[15] << 24);
    if (!nameRva) break;
    uint64_t nameOff = rvaToOff(nameRva);
    if (nameOff == UINT64_MAX || fseek(fp, (long)nameOff, SEEK_SET) != 0) continue;
    char nm[64] = {0};
    if (fread(nm, 1, sizeof(nm) - 1, fp) == 0) continue;
    if (strcasecmp(nm, "d3d12.dll") == 0) *outDx12 = YES;
    else if (strcasecmp(nm, "vulkan-1.dll") == 0) *outVk = YES;
  }
  fclose(fp);
}

// Fast, bounded, breadth-first read-only scan of a game folder before first launch to spot DLSS / DX12 / Vulkan.
static NSDictionary *nivoProbeGameFiles(NSString *gameDir) {
  if (!gameDir.length) return @{};
  static NSMutableDictionary<NSString *, NSDictionary *> *cache;
  if (!cache) cache = [NSMutableDictionary dictionary];
  if (cache[gameDir]) return cache[gameDir];
  NSFileManager *fm = NSFileManager.defaultManager;
  BOOL isDir = NO;
  if (![fm fileExistsAtPath:gameDir isDirectory:&isDir] || !isDir) return @{};
  BOOL dlss = NO, dx12 = NO, vk = NO;
  NSSet<NSString *> *skipDirs = [NSSet setWithArray:@[
    @"art", @"bundles2", @"content", @"assets", @"data", @"media", @"movies", @"videos",
    @"audio", @"sound", @"fmod", @"textures", @"shaders", @"localization", @"locale",
    @"saves", @"logs", @"backup", @"crash_dumps", @"redist", @"_commonredist"
  ]];
  NSString *bestExe = nil;
  unsigned long long bestExeSize = 0;
  NSMutableArray<NSArray *> *queue = [NSMutableArray arrayWithObject:@[gameDir, @0]];
  int dirsScanned = 0;
  for (NSUInteger qi = 0; qi < queue.count && dirsScanned < 120; qi++) {
    NSString *cur = queue[qi][0];
    int depth = [queue[qi][1] intValue];
    dirsScanned++;
    NSArray<NSURL *> *items = [fm contentsOfDirectoryAtURL:[NSURL fileURLWithPath:cur]
                                includingPropertiesForKeys:@[NSURLIsDirectoryKey, NSURLFileSizeKey]
                                                   options:NSDirectoryEnumerationSkipsHiddenFiles
                                                     error:nil];
    int inDir = 0;
    for (NSURL *u in items) {
      if (++inDir > 250) break;
      NSString *name = u.lastPathComponent.lowercaseString;
      NSNumber *sub = nil;
      [u getResourceValue:&sub forKey:NSURLIsDirectoryKey error:nil];
      if (sub.boolValue) {
        if (depth < 9 && ![skipDirs containsObject:name]) [queue addObject:@[u.path, @(depth + 1)]];
        continue;
      }
      if ([name isEqualToString:@"nvngx_dlss.dll"] || [name isEqualToString:@"sl.dlss.dll"] || [name isEqualToString:@"sl.interposer.dll"] ||
          [name isEqualToString:@"libxess.dll"] || [name isEqualToString:@"amd_fidelityfx_vk.dll"] ||
          [name isEqualToString:@"amd_fidelityfx_dx12.dll"] || [name isEqualToString:@"amd_fidelityfx_upscaler_dx12.dll"]) dlss = YES;
      else if ([name isEqualToString:@"d3d12.dll"] || [name isEqualToString:@"d3d12core.dll"]) dx12 = YES;
      else if ([name isEqualToString:@"vulkan-1.dll"]) vk = YES;
      else if (depth <= 3 && [name hasSuffix:@".exe"] && ![name containsString:@"crash"] && ![name containsString:@"unins"]) {
        NSNumber *sz = nil;
        [u getResourceValue:&sz forKey:NSURLFileSizeKey error:nil];
        if (sz.unsignedLongLongValue > bestExeSize) { bestExeSize = sz.unsignedLongLongValue; bestExe = u.path; }
      }
    }
  }
  if (bestExe && (!dx12 || !vk)) nivoProbePeImports(bestExe, &dx12, &vk);
  NSDictionary *res = @{@"dlss": @(dlss), @"dx12": @(dx12), @"vulkan": @(vk)};
  cache[gameDir] = res;
  return res;
}

static int nivoSavedFpsCapFor(NSString *appid) {
  if (!appid.length) return 0;
  NSString *home = nivoSupportDir();
  NSString *act = [[NSString stringWithContentsOfFile:[home stringByAppendingPathComponent:@"active_appid"] encoding:NSUTF8StringEncoding error:nil]
                    stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  NSString *path = [act isEqualToString:appid] ? nivoCtrlPath() : [home stringByAppendingFormat:@"/presets/%@.txt", appid];
  NSString *txt = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
  for (NSString *line in [txt componentsSeparatedByString:@"\n"])
    if ([line hasPrefix:@"fps_cap="]) return [line substringFromIndex:8].intValue;
  return 0;
}

- (NSArray<NSDictionary *> *)suggestedTipsFor:(NSDictionary *)g {
  if (!g || nivoIsStoreApp(g)) return @[];
  NSString *appid = g[@"appid"];
  NSDictionary *disAll = [cfg[@"dismissed_tips"] isKindOfClass:NSDictionary.class] ? cfg[@"dismissed_tips"] : nil;
  NSArray *dis = [disAll[appid] isKindOfClass:NSArray.class] ? disAll[appid] : @[];
  NSDictionary *p = nivoGameProfile(cfg, appid);
  NSString *gfx = p[@"gfx_backend"] ?: @"auto";
  BOOL dlssOn = [p[@"dlss_hook"] boolValue];
  NSMutableArray<NSDictionary *> *tips = [NSMutableArray array];

  NSDictionary *btTip = nivoControllerBtMismatchTip(nivoControllerMode(cfg), connectedControllers ?: @[]);
  if (btTip && ![dis containsObject:btTip[@"id"]]) [tips addObject:btTip];

  NSDictionary *all = [cfg[@"last_run"] isKindOfClass:NSDictionary.class] ? cfg[@"last_run"] : nil;
  NSDictionary *l = [all[appid] isKindOfClass:NSDictionary.class] ? all[appid] : nil;
  NSString *api = [l[@"api"] isKindOfClass:NSString.class] ? l[@"api"] : @"";
  NSString *route = [l[@"route"] isKindOfClass:NSString.class] ? l[@"route"] : @"";
  NSString *up = [l[@"upscale"] isKindOfClass:NSString.class] ? l[@"upscale"] : @"";
  BOOL hasObsUp = ([up isEqualToString:@"yes"] || [up isEqualToString:@"no"]);

  if (l) {
    BOOL retinaOn = (p[@"retina"] == nil || [p[@"retina"] boolValue]);
    BOOL makoOn = [p[@"mako_fg"] boolValue];
    int playS = [l[@"play_s"] intValue], fps = [l[@"fps"] intValue];
    int fpsCap = nivoSavedFpsCapFor(appid);

    if ([l[@"start_failed"] boolValue] && ![dis containsObject:@"start_failed"]) {
      NSString *alt = [gfx isEqualToString:@"auto"] ? (nivoHasGptk4D3DMetal() ? @"d3dmetal" : @"wined3d") : @"auto";
      NSString *altName = [alt isEqualToString:@"d3dmetal"] ? @"D3DMetal 4 (DX12)"
                        : [alt isEqualToString:@"wined3d"] ? @"Legacy (WineD3D)"
                        : @"Vulkan / DX 11 & 12";
      [tips addObject:@{@"id": @"start_failed", @"action": @"gfx", @"value": alt, @"apply": @"Apply",
                        @"text": [NSString stringWithFormat:@"This game didn't start last time. Try switching Graphics to %@ (takes effect next launch).", altName]}];
    }
    // Off by default since 0.5.1; a few games don't start without it
    if ([l[@"start_failed"] boolValue] && [gfx isEqualToString:@"auto"] && ![p[@"ray_tracing"] boolValue] && ![dis containsObject:@"start_failed_rt"])
      [tips addObject:@{@"id": @"start_failed_rt", @"action": @"rt_on", @"apply": @"Apply",
                        @"text": @"If this game needs ray tracing, turn on Ray tracing (takes effect next launch)."}];
    if ([api isEqualToString:@"vulkan"] && [gfx isEqualToString:@"d3dmetal"] && ![dis containsObject:@"vk_auto"]) {
      [tips addObject:@{@"id": @"vk_auto", @"action": @"gfx", @"value": @"auto", @"apply": @"Apply",
                        @"text": @"This game uses Vulkan. Switch Graphics to Vulkan / DX 11 & 12 (takes effect next launch)."}];
    }
    if ([api isEqualToString:@"dx12"] && [gfx isEqualToString:@"auto"] && ![route isEqualToString:@"d3dmetal"] && ![dis containsObject:@"dx12_d3dmetal"]) {
      if (nivoHasGptk4D3DMetal())
        [tips addObject:@{@"id": @"dx12_d3dmetal", @"action": @"gfx", @"value": @"d3dmetal", @"apply": @"Apply",
                          @"text": @"This game uses DirectX 12. Try D3DMetal 4 for this game (takes effect next launch)."}];
      else
        [tips addObject:@{@"id": @"dx12_d3dmetal", @"action": @"settings", @"apply": @"Open Settings",
                          @"text": @"This game uses DirectX 12. Add the Game Porting Toolkit in Settings to try D3DMetal 4."}];
    }
    if (playS >= 180 && fps > 0 && fps < 45 && (fpsCap <= 0 || fpsCap > 45) && retinaOn && ![dis containsObject:@"low_fps_retina"]) {
      NSString *msg = dlssOn
        ? [NSString stringWithFormat:@"Frame rate was around %d FPS at full Retina. Turn off Full Retina resolution for more speed (takes effect next launch).", fps]
        : [NSString stringWithFormat:@"Frame rate was around %d FPS at full Retina. Turn off Full Retina resolution or enable DLSS in the game (takes effect next launch).", fps];
      [tips addObject:@{@"id": @"low_fps_retina", @"action": @"retina_off", @"apply": @"Apply", @"text": msg}];
    }
    if ([up isEqualToString:@"yes"] && ![dis containsObject:@"upscale_yes"]) {
      if (!dlssOn)
        [tips addObject:@{@"id": @"upscale_yes", @"action": @"dlss_on", @"apply": @"Apply",
                          @"text": @"Upscaling was seen. Turn on DLSS upscaling to use NivoFG, MetalFX, or FSR 4 (takes effect next launch)."}];
      else
        [tips addObject:@{@"id": @"upscale_yes", @"action": @"panel", @"apply": @"Open Panel",
                          @"text": @"Upscaling was seen. You can pick NivoFG, MetalFX, or FSR 4 in the Control Panel."}];
    }
    if ([up isEqualToString:@"no"] && ![dis containsObject:@"upscale_no"]) {
      if (hasMako && !makoOn)
        [tips addObject:@{@"id": @"upscale_no", @"action": @"mako_on", @"apply": @"Apply",
                          @"text": @"No upscaler was seen. Check DLSS in the game's menu, or turn on MAKO frame generation (takes effect next launch)."}];
      else
        [tips addObject:@{@"id": @"upscale_no", @"action": @"none",
                          @"text": @"No upscaler was seen. Check DLSS in the game's own settings if it has one."}];
    }
  }
  if (!api.length || !hasObsUp) {
    NSDictionary *probe = nivoProbeGameFiles(g[@"dir"]);
    if (!api.length) {
      if ([probe[@"vulkan"] boolValue] && ![probe[@"dx12"] boolValue] && [gfx isEqualToString:@"d3dmetal"] && ![dis containsObject:@"pre_vk_auto"]) {
        [tips addObject:@{@"id": @"pre_vk_auto", @"action": @"gfx", @"value": @"auto", @"apply": @"Apply",
                          @"text": @"Detected from game files: this game uses Vulkan. Switch Graphics to Vulkan / DX 11 & 12."}];
      }
      if ([probe[@"dx12"] boolValue] && [gfx isEqualToString:@"auto"] && ![dis containsObject:@"pre_dx12_d3dmetal"]) {
        if (nivoHasGptk4D3DMetal())
          [tips addObject:@{@"id": @"pre_dx12_d3dmetal", @"action": @"gfx", @"value": @"d3dmetal", @"apply": @"Apply",
                            @"text": @"Detected from game files: this game may use DirectX 12. Try D3DMetal 4 (DX12)."}];
        else
          [tips addObject:@{@"id": @"pre_dx12_d3dmetal", @"action": @"settings", @"apply": @"Open Settings",
                            @"text": @"Detected from game files: this game may use DirectX 12. Add Game Porting Toolkit 4 in Settings for D3DMetal 4."}];
      }
    }
    if (!hasObsUp && [probe[@"dlss"] boolValue] && !dlssOn && ![dis containsObject:@"pre_dlss"]) {
      [tips addObject:@{@"id": @"pre_dlss", @"action": @"dlss_on", @"apply": @"Apply",
                        @"text": @"Detected from game files: this game may support DLSS. Turn on DLSS upscaling to use MetalFX, FSR 4, or NivoFG."}];
    }
  }

  NSDictionary *k = nivoCompatFor(g, known);
  if (!k) return tips;
  NSDictionary *tip = nivoKnownTip(k, g, p, nivoHasGptk4D3DMetal(), nivoHasGptk4CrossArch(), hasMako);
  BOOL offers = [@[@"known", @"settings"] containsObject:tip[@"action"] ?: @""], show = tip && ![dis containsObject:tip[@"id"]];
  NSMutableArray<NSDictionary *> *out = [NSMutableArray array];
  if (show) [out addObject:tip];
  for (NSDictionary *t in tips) {
    if (nivoKnownOverrides(k, t)) continue;
    if ([t[@"id"] isEqual:@"start_failed"] && k[@"set"][@"gfx_backend"]) {
      if (offers && show) continue;   // the tested settings are the better try
      if (!offers) {   // it has them already
        [out addObject:@{@"id": @"start_failed", @"action": @"report", @"apply": @"Report a Problem…",
                          @"text": @"This game didn't start last time, although its settings are the tested ones."}];
        continue;
      }
    }
    [out addObject:t];
  }
  return out;
}

- (NSDictionary *)suggestedTipFor:(NSDictionary *)g { return [self suggestedTipsFor:g].firstObject; }

- (void)refreshTip {
  NSDictionary *g = [self selectedGame];
  activeTips = [self suggestedTipsFor:g];
  activeTip = activeTips.firstObject;
  tipBox.hidden = (activeTips.count == 0);
  if (!activeTips.count) return;
  lbTipHead.stringValue = activeTips.count > 1 ? @"Suggestions" : @"Suggestion";
  lbTip.stringValue = activeTip[@"text"] ?: @"";
  for (NSView *v in [tipRows.arrangedSubviews copy]) { [tipRows removeArrangedSubview:v]; [v removeFromSuperview]; }
  [tipRows addArrangedSubview:lbTipHead];
  for (NSUInteger i = 0; i < activeTips.count; i++) {
    if (i > 0) {
      NSBox *sep = [[NSBox alloc] init];
      sep.boxType = NSBoxSeparator;
      sep.translatesAutoresizingMaskIntoConstraints = NO;
      [tipRows addArrangedSubview:sep];
      [sep.widthAnchor constraintEqualToAnchor:tipRows.widthAnchor].active = YES;
    }
    NSDictionary *tip = activeTips[i];
    NSTextField *lb = nuiLabel(tip[@"text"] ?: @"", 12, NSFontWeightRegular, nil);
    lb.lineBreakMode = NSLineBreakByWordWrapping;
    lb.maximumNumberOfLines = 0;
    [lb setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
    NSButton *bDis = [NSButton buttonWithTitle:@"Not Now" target:self action:@selector(onDismissTip:)];
    bDis.controlSize = NSControlSizeSmall;
    bDis.tag = (NSInteger)i;
    NSMutableArray<NSView *> *btns = [NSMutableArray arrayWithObject:bDis];
    NSString *apply = tip[@"apply"];
    if (apply.length) {
      NSButton *bApp = [NSButton buttonWithTitle:apply target:self action:@selector(onApplyTip:)];
      bApp.controlSize = NSControlSizeSmall;
      bApp.bezelColor = NSColor.controlAccentColor;
      bApp.tag = (NSInteger)i;
      [btns addObject:bApp];
      if (i == 0) btnTipApply = bApp;
    }
    if (i == 0) btnTipDismiss = bDis;
    NSStackView *btnBox = nuiStack(NSUserInterfaceLayoutOrientationHorizontal, 6, btns);
    [btnBox setHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
    [btnBox setContentCompressionResistancePriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
    NSStackView *row = nuiStack(NSUserInterfaceLayoutOrientationHorizontal, 12, @[lb, btnBox]);
    [tipRows addArrangedSubview:row];
    [row.widthAnchor constraintEqualToAnchor:tipRows.widthAnchor].active = YES;
  }
}

- (void)dismissTipId:(NSString *)tipId forApp:(NSString *)appid {
  if (!tipId.length || !appid.length) return;
  NSMutableDictionary *all = [cfg[@"dismissed_tips"] isKindOfClass:NSDictionary.class] ? [cfg[@"dismissed_tips"] mutableCopy] : [NSMutableDictionary dictionary];
  NSMutableArray *arr = [all[appid] isKindOfClass:NSArray.class] ? [all[appid] mutableCopy] : [NSMutableArray array];
  if (![arr containsObject:tipId]) [arr addObject:tipId];
  all[appid] = arr;
  cfg[@"dismissed_tips"] = all;
  nivoSaveConfig(cfg);
  [self refreshTip];
}

- (void)onApplyTip:(id)sender {
  NSUInteger idx = [sender isKindOfClass:NSButton.class] ? (NSUInteger)((NSButton *)sender).tag : 0;
  NSDictionary *tip = idx < activeTips.count ? activeTips[idx] : activeTip;
  NSString *appid = [self selectedAppId];
  if (!tip || !appid) return;
  NSString *act = tip[@"action"];
  NSMutableDictionary *p = [self profile];
  if ([act isEqualToString:@"gfx"] && p && tip[@"value"]) {
    p[@"gfx_backend"] = tip[@"value"];
    nivoSaveConfig(cfg);
    [self showSelectedGame];
  } else if ([act isEqualToString:@"retina_off"] && p) {
    p[@"retina"] = @NO;
    nivoSaveConfig(cfg);
    [self showSelectedGame];
  } else if ([act isEqualToString:@"dlss_on"] && p) {
    p[@"dlss_hook"] = @YES;
    nivoSaveConfig(cfg);
    [self showSelectedGame];
  } else if ([act isEqualToString:@"rt_on"] && p) {
    p[@"ray_tracing"] = @YES;
    nivoSaveConfig(cfg);
    [self showSelectedGame];
  } else if ([act isEqualToString:@"mako_on"] && p) {
    p[@"mako_fg"] = @YES;
    nivoSaveConfig(cfg);
    [self showSelectedGame];
  } else if ([act isEqualToString:@"known"] && p) {
    NSDictionary *g = [self selectedGame];
    nivoKnownApply(p, tip[@"value"], g[@"epic"] || g[@"bnet"]);
    nivoSaveConfig(cfg);
    [self showSelectedGame];
    [self refreshTip];
  } else if ([act isEqualToString:@"controller_compat"]) {
    cfg[@"controller_mode"] = kControllerModeCompat;
    nivoSaveConfig(cfg);
    [self refreshTip];
    if (settingsWin.visible) [self refreshControllerRow];
  } else if ([act isEqualToString:@"report"]) {
    [self dismissTipId:tip[@"id"] forApp:appid];
    [self reportGame:[self selectedGame]];
  } else if ([act isEqualToString:@"settings"]) {
    [self onSettings:nil];
    [self dismissTipId:tip[@"id"] forApp:appid];
  } else if ([act isEqualToString:@"panel"]) {
    [self onOpenPanel:nil];
    [self dismissTipId:tip[@"id"] forApp:appid];
  } else if ([act isEqualToString:@"none"]) {
    [self dismissTipId:tip[@"id"] forApp:appid];
  }
}

- (void)onDismissTip:(id)sender {
  NSUInteger idx = [sender isKindOfClass:NSButton.class] ? (NSUInteger)((NSButton *)sender).tag : 0;
  NSDictionary *tip = idx < activeTips.count ? activeTips[idx] : activeTip;
  [self dismissTipId:tip[@"id"] forApp:[self selectedAppId]];
}

- (void)refreshRating {
  NSDictionary *g = [self selectedGame];
  ratingRow.hidden = !g || nivoIsStoreApp(g);
  lbLast.stringValue = !g ? @"" : nivoIsStoreApp(g)
    ? @"Use this to install or update games. Launch games from NivoVK's sidebar so their own graphics and Retina settings apply."
    : [self lastRunText:g];
  lbLast.hidden = !lbLast.stringValue.length;
  [self refreshTip];
  if (ratingRow.hidden) return;
  BOOL ask = [askAppid isEqual:g[@"appid"]] && !runningAppid;
  NSDictionary *entry = nivoCompatFor(g, compat), *k = nivoCompatFor(g, known);
  NSString *ratings = nivoCompatText(entry, nivoChipFamily(nivoSysctl("machdep.cpu.brand_string")));
  lbRating.stringValue = ask ? @"How did it run?" : !k ? ratings : !entry ? nivoKnownText(k)
    : [NSString stringWithFormat:@"%@ · %@", nivoKnownText(k), ratings];
  // cut off in a small window
  lbRating.toolTip = k && !ask ? [NSString stringWithFormat:@"%@\n%@", lbRating.stringValue, nivoKnownTested(k)] : lbRating.stringValue;
  lbRating.textColor = ask ? NSColor.labelColor : NSColor.secondaryLabelColor;
  btnRatings.hidden = !(entry || k) || ask;
  [btnRatings.cell setRepresentedObject:nivoCompatPage(entry ?: k).absoluteString];
}

- (void)loadCompat:(BOOL)fetch {
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
    if (fetch) nivoFetchCompat();
    NSData *d = [NSData dataWithContentsOfFile:nivoCompatFile()];
    NSArray *l = nivoCompatGames(d);
    NSArray *t = nivoKnownGames(d, kNivoVKVersion, NSProcessInfo.processInfo.operatingSystemVersion.majorVersion);
    dispatch_async(dispatch_get_main_queue(), ^{ self->compat = l; self->known = t; [self refreshRating]; });
  });
}

- (void)onRatingChosen:(NSPopUpButton *)pop {
  BOOL ok = pop.indexOfSelectedItem > 0;
  btnRateOK.enabled = ok;
  btnRateMail.enabled = ok;
}

- (void)onRate:(id)sender {
  NSDictionary *g = [self gameFor:sender];
  if (!g || nivoIsStoreApp(g) || win.attachedSheet) return;
  NSAlert *al = [[NSAlert alloc] init];
  al.messageText = [NSString stringWithFormat:@"How does %@ run on this Mac?", g[@"name"]];
  al.informativeText = [NSString stringWithFormat:@"Opens a pre-filled form on GitHub (needs a free GitHub account; public) or an email draft to %@. Nothing is sent until you submit.", kSupportEmail];
  btnRateOK = [al addButtonWithTitle:@"Open GitHub"];
  btnRateOK.enabled = NO;
  btnRateMail = [al addButtonWithTitle:@"Send by Email"];
  btnRateMail.enabled = NO;
  [al addButtonWithTitle:@"Cancel"];
  NSPopUpButton *pop = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0, 32, 260, 26) pullsDown:NO];
  [pop addItemsWithTitles:[@[@"Choose…"] arrayByAddingObjectsFromArray:nivoRatings()]];
  pop.target = self;
  pop.action = @selector(onRatingChosen:);
  pop.accessibilityLabel = @"Rating";
  NSTextField *fps = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 260, 24)];
  fps.placeholderString = @"FPS, if you know (optional)";
  fps.accessibilityLabel = @"FPS";
  NSView *box = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 260, 60)];
  box.subviews = @[pop, fps];
  al.accessoryView = box;
  NSDictionary *p = [nivoGameProfile(cfg, g[@"appid"]) copy];
  [al beginSheetModalForWindow:win completionHandler:^(NSModalResponse r) {
    if ((r != NSAlertFirstButtonReturn && r != NSAlertSecondButtonReturn) || pop.indexOfSelectedItem < 1) return;
    if ([self->askAppid isEqual:g[@"appid"]]) self->askAppid = nil;
    [self refreshRating];
    NSURL *url = (r == NSAlertSecondButtonReturn)
      ? nivoCompatMailURL(g, p, pop.titleOfSelectedItem, fps.stringValue)
      : nivoCompatFormURL(g, p, pop.titleOfSelectedItem, fps.stringValue);
    [NSWorkspace.sharedWorkspace openURL:url];
  }];
}

- (void)noteStartOf:(NSString *)appid ended:(BOOL)ended steam:(BOOL)steam {
  if (!startingAppid) return;
  if (steam) steamSeen = NSDate.date;
  endedPolls = ended ? endedPolls + 1 : 0;   // twice in a row: some games start themselves again
  NSString *name = [self nameFor:appid], *note = nil;
  if ([appid hasPrefix:@"epic-"]) {   // Epic may update itself or the game first
    if (-startingSince.timeIntervalSinceNow > 180) note = [NSString stringWithFormat:@"%@ has not started. Check the Epic Games Launcher for a message.", name];
  } else if ([appid hasPrefix:@"bnet-"]) {
    if (-startingSince.timeIntervalSinceNow > 180) note = [NSString stringWithFormat:@"%@ has not started. Check Battle.net for a message.", name];
  } else if (nivoIsLocalId(appid) || startingDirect) {   // no Steam that could still be busy with it
    if (-startingSince.timeIntervalSinceNow > 30) note = [NSString stringWithFormat:@"%@ did not start, or closed right away.", name];
  } else if (endedPolls >= 2) note = [NSString stringWithFormat:@"%@ closed right after it started.", name];
  else if (-steamSeen.timeIntervalSinceNow > 25) note = [NSString stringWithFormat:@"Steam closed before %@ started.", name];
  else if (-startingSince.timeIntervalSinceNow > 180) note = [NSString stringWithFormat:@"%@ has not started. Check Steam for a message.", name];
  if (!note) return;
  [self noteForReport:note];
  NSMutableDictionary *all = [cfg[@"last_run"] isKindOfClass:NSDictionary.class] ? [cfg[@"last_run"] mutableCopy] : [NSMutableDictionary dictionary];
  NSMutableDictionary *lr = [all[appid] isKindOfClass:NSDictionary.class] ? [all[appid] mutableCopy] : [NSMutableDictionary dictionary];
  lr[@"start_failed"] = @YES;
  all[appid] = lr;
  cfg[@"last_run"] = all;
  nivoSaveConfig(cfg);
  startingAppid = nil;
  startNote = note;
  NSDate *launchedAt = startingSince;
  NSString *targetAppid = appid;
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
    NSString *newestLog = nivoLogs().firstObject;
    if (!newestLog) return;
    NSDate *mtime = [NSFileManager.defaultManager attributesOfItemAtPath:newestLog error:nil][NSFileModificationDate];
    if (launchedAt && mtime && [mtime compare:launchedAt] == NSOrderedAscending) return;
    NSString *txt = nivoReadLog(newestLog);
    if (targetAppid.length && ![txt containsString:targetAppid]) return;
    NSDictionary *parsed = nivoParseLaunchFailure(txt);
    if (!parsed[@"summary"]) return;
    dispatch_async(dispatch_get_main_queue(), ^{
      if (self->startNote == note) {
        self->startNote = parsed[@"summary"];
        [self refreshState];
      }
    });
  });
}

- (void)launch:(NSString *)appid {
  if (launching || gettingWine || restartingController) return;
  [win makeFirstResponder:tblGames];
  if (!nivoFindWine()) { [self getWineThenLaunch:appid]; return; }
  BOOL installer = !appid && !nivoSteamInstalled();
  NSDictionary *nextOv = appid ? nivoPeekNextLaunchOverride(cfg, appid) : nil;
  NSDictionary *baseProf = appid ? nivoGameProfile(cfg, appid) : @{@"hud": @"off"};
  NSDictionary *p = [[NSDictionary alloc] initWithDictionary:(nextOv ? nivoApplyNextLaunchOverride(baseProf, nextOv) : baseProf) copyItems:YES];
  if (appid) nivoSaveConfig(cfg);
  launching = YES;
  startingDirect = appid && !nivoIsLocalId(appid) && nivoDirectExeChoice(p);
  startingAppid = appid;
  startingSince = NSDate.date;
  startNote = nil;
  askAppid = nil;
  steamLogStart = nivoFileSize(nivoSteamProcessLog());
  [self refreshState];
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSString *err = nil;
    BOOL ok = nivoLaunchSteamOrGame(appid, p, &err);
    dispatch_async(dispatch_get_main_queue(), ^{
      self->launching = NO;
      self->startingSince = self->steamSeen = NSDate.date;
      self->endedPolls = 0;
      if (ok && installer) self->installerOpened = YES;
      if (ok) {
        if (nextOv) {
          nivoClearNextLaunchOverride(self->cfg);
          nivoSaveConfig(self->cfg);
          [self->popNextGfx selectItemAtIndex:0];
          [self syncOptions];
        }
        [self refreshLogsToolbarItem];
        if (self->logsCtrl) [self->logsCtrl refresh];
      }
      if (!ok) {
        self->startingAppid = nil;
        [self showError:err title:appid ? [NSString stringWithFormat:@"%@ could not start", [self nameFor:appid]]
                                        : @"Steam could not start" in:self->win];
      }
      else [self showMonoProblem:@"Epic can't install games yet"];
      [self refreshState];
      if (self->settingsWin.visible) [self refreshControllerRow];
    });
  });
}

- (void)showMonoProblem:(NSString *)title {
  NSString *why = nivoMonoProblem;
  nivoMonoProblem = nil;
  if (why) [self showError:[why stringByAppendingString:@"\n\nYou can also get it in Settings, under Add-ons."] title:title in:win];
}

- (void)onPlayGame:(id)sender { (void)sender; if (btnPlay.enabled) [self launch:[self selectedAppId]]; }
- (void)onLaunchSteam:(id)sender { (void)sender; [self launch:nil]; }

- (void)onRowDoubleClick:(id)sender { (void)sender; if ([self gameAtRow:tblGames.clickedRow]) [self onPlayGame:nil]; }

- (void)onOpenPanel:(id)sender {
  (void)sender;
  if (!nivoLaunchPanel(YES)) [self showError:@"Reinstall NivoVK with Homebrew to get it back." title:@"The control panel is missing" in:win];
}

- (void)stopWine {
  stopping = YES;
  startingAppid = nil;
  [self refreshState];
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSString *msg = nil;
    BOOL ok = nivoQuitWine(&msg);
    dispatch_async(dispatch_get_main_queue(), ^{
      self->stopping = NO;
      self->runningAppid = nil;
      self->runningLocalAppids = nil;
      if (!ok) [self showError:msg title:@"Steam could not be stopped" in:self->win];
      [self refreshState];
      if (self->settingsWin.visible) [self refreshControllerRow];
    });
  });
}

- (void)onQuitWine:(id)sender {
  (void)sender;
  if (askingStop || stopping || restartingController) return;
  askingStop = YES;
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    BOOL game = nivoFindGame(@"") != 0 || nivoInstallerOpen || nivoOpenProgram();
    dispatch_async(dispatch_get_main_queue(), ^{
      if (game) { [self confirmStop]; return; }
      self->askingStop = NO;
      [self stopWine];
    });
  });
}

- (void)confirmStop {
  NSAlert *al = [[NSAlert alloc] init];
  al.messageText = @"Force quit everything?";
  al.informativeText = @"This closes the running game or installer, Steam and the other store apps. Progress you have not saved is lost. To keep it, quit from the game's own menu first.";
  [al addButtonWithTitle:@"Force Quit"].hasDestructiveAction = YES;
  [al addButtonWithTitle:@"Cancel"];
  [al beginSheetModalForWindow:win completionHandler:^(NSModalResponse r) {
    self->askingStop = NO;
    if (r == NSAlertFirstButtonReturn) [self stopWine];
  }];
}

// The game a menu command is for: the row under the pointer in the list's own menu, else the selected one.
- (NSDictionary *)gameFor:(id)sender {
  NSInteger r = tblGames.clickedRow;
  if ([sender isKindOfClass:NSMenuItem.class] && ((NSMenuItem *)sender).menu == tblGames.menu && r >= 0)
    return [self gameAtRow:r];
  return [self selectedGame];
}

- (void)onShowGameFiles:(id)sender {
  NSDictionary *g = [self gameFor:sender];
  if (!g) return;
  if (g[@"exe"]) {
    if ([NSFileManager.defaultManager fileExistsAtPath:g[@"exe"]])
      [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[[NSURL fileURLWithPath:g[@"exe"]]]];
    else [self showError:g[@"exe"] title:@"The game's program is missing" in:win];
    return;
  }
  NSString *sa = [nivoPrefixDir() stringByAppendingPathComponent:@"drive_c/Program Files (x86)/Steam/steamapps/common"];
  NSString *dir = [g[@"dir"] length] ? g[@"dir"] : [sa stringByAppendingPathComponent:g[@"installdir"] ?: @""];
  if ([NSFileManager.defaultManager fileExistsAtPath:dir])
    [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[[NSURL fileURLWithPath:dir]]];
}

// ---- Games without Steam --------------------------------------------------------------------

- (NSMenu *)addMenu {
  NSMenu *m = [[NSMenu alloc] init];
  nuiItem(m, @"Add Game…", @selector(onAddGame:), nil, 0, self);
  nuiItem(m, @"Run Installer…", @selector(onRunInstaller:), nil, 0, self);
  NSArray *have = [games valueForKey:@"appid"];
  if (![have containsObject:@"store-epic"]) nuiItem(m, @"Get Epic Games…", @selector(onGetEpic:), nil, 0, self);
  if (![have containsObject:@"store-gog"]) nuiItem(m, @"Get GOG Galaxy…", @selector(onGetGog:), nil, 0, self);
  if (![have containsObject:@"store-battlenet"]) nuiItem(m, @"Get Battle.net…", @selector(onGetBattleNet:), nil, 0, self);
  if ([NSFileManager.defaultManager fileExistsAtPath:nivoCrossOverBottles()])
    nuiItem(m, @"Import from CrossOver…", @selector(onImportGame:), nil, 0, self);
  return m;
}

- (void)onAddMenu:(NSView *)sender {
  [[self addMenu] popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, sender.flipped ? NSMaxY(sender.bounds) + 4 : -4) inView:sender];
}

- (void)onAddGame:(id)sender {
  (void)sender;
  NSString *c = [nivoPrefixDir() stringByAppendingPathComponent:@"drive_c"];
  [self pickFile:@"Choose the program that starts the game, or its installer." type:@"exe,msi"
            from:[NSFileManager.defaultManager fileExistsAtPath:c] ? c : NSHomeDirectory()
              in:win then:^(NSString *path) { [self addOrInstall:path]; }];
}

// The player may have chosen the installer instead of the game
- (void)addOrInstall:(NSString *)path {
  if (nivoGameIdForExe(path) || !nivoLooksLikeInstaller(path)) { [self askNameFor:path]; return; }
  BOOL msi = nivoIsMsi(path);   // can only be installed
  NSAlert *al = [[NSAlert alloc] init];
  al.messageText = @"Install this game?";
  al.informativeText = [NSString stringWithFormat:@"%@ looks like an installer. NivoVK runs it, then adds the game to your list.", path.lastPathComponent];
  [al addButtonWithTitle:@"Run Installer"].enabled = [self canDo:@selector(onRunInstaller:)];
  [al addButtonWithTitle:@"Cancel"];
  if (!msi) [al addButtonWithTitle:@"Add as Game"];
  [al beginSheetModalForWindow:win completionHandler:^(NSModalResponse r) {
    if (r == NSAlertFirstButtonReturn) [self runInstaller:path];
    else if (r == NSAlertThirdButtonReturn) [self performSelector:@selector(askNameFor:) withObject:path afterDelay:0];   // once this sheet is gone
  }];
}

- (void)askNameFor:(NSString *)exe { [self askNameFor:exe name:nil]; }

// `name` is set for a program that an installer just added
- (void)askNameFor:(NSString *)exe name:(NSString *)name {
  NSString *why = nivoWhyNotAddable(exe);
  if (why) { [self showError:why title:@"This program can't be added" in:win]; return; }
  NSString *have = nivoGameIdForExe(exe);
  if (have) { [self refreshGamesSelecting:have automatic:NO]; return; }
  NSAlert *al = [[NSAlert alloc] init];
  al.messageText = @"Add this game?";
  al.informativeText = [NSString stringWithFormat:@"NivoVK adds %@ as its own game, with its own graphics options.", exe.lastPathComponent];
  NSString *loose = nivoLooseFolderWarning(exe);
  if (loose) al.informativeText = [al.informativeText stringByAppendingFormat:@"\n\n%@", loose];
  [al addButtonWithTitle:@"Add"];
  [al addButtonWithTitle:@"Cancel"];
  if (name) [al addButtonWithTitle:@"Choose Another…"];
  NSTextField *tf = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 260, 24)];
  tf.stringValue = name ?: nivoNameForExe(exe);
  tf.placeholderString = @"Name";
  tf.accessibilityLabel = @"Name";
  al.accessoryView = tf;
  al.window.initialFirstResponder = tf;
  [al beginSheetModalForWindow:win completionHandler:^(NSModalResponse r) {
    if (r == NSAlertFirstButtonReturn) [self addGame:exe name:tf.stringValue];
    else if (r == NSAlertThirdButtonReturn) [self performSelector:@selector(onAddGame:) withObject:nil afterDelay:0];   // once this sheet is gone
  }];
}

- (void)addGame:(NSString *)exe name:(NSString *)name {
  name = [name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  NSString *appid = nivoAddCustomGame(cfg, name.length ? name : nivoNameForExe(exe), exe);
  nivoSaveConfig(cfg);
  [self refreshGamesSelecting:appid automatic:NO];
}

- (void)onRemoveGame:(id)sender {
  NSDictionary *g = [self gameFor:sender];
  if (!nivoIsCustomGame(cfg, g[@"appid"])) return;
  NSAlert *al = [[NSAlert alloc] init];
  al.messageText = [NSString stringWithFormat:@"Remove %@ from NivoVK?", g[@"name"]];
  al.informativeText = @"NivoVK forgets its options. The game and its saves stay on your Mac.";
  [al addButtonWithTitle:@"Remove"];
  [al addButtonWithTitle:@"Cancel"];
  [al beginSheetModalForWindow:win completionHandler:^(NSModalResponse r) {
    if (r == NSAlertFirstButtonReturn) [self removeGame:g[@"appid"]];
  }];
}

- (void)removeGame:(NSString *)appid {
  [win makeFirstResponder:tblGames];   // saves a half-typed launch argument now, not after the game is gone
  nivoRemoveCustomGame(cfg, appid);
  nivoSaveConfig(cfg);
  [self refreshGamesSelecting:nil automatic:NO];
}

- (void)onRunInstaller:(id)sender {
  (void)sender;
  [self pickFile:@"Choose the game's installer, for example one you downloaded from GOG." type:@"exe,msi"
            from:nil in:win then:^(NSString *path) { [self runInstaller:path]; }];
}

- (void)onGetEpic:(id)sender { (void)sender; [self getStore:kStoreEpic]; }
- (void)onGetGog:(id)sender { (void)sender; [self getStore:kStoreGog]; }
- (void)onGetBattleNet:(id)sender { (void)sender; [self getStore:kStoreBattleNet]; }

- (void)onReinstallStore:(id)sender {
  (void)sender;
  NSString *appid = [self selectedAppId];
  if ([appid isEqualToString:@"store-epic"]) [self getStore:kStoreEpic];
  else if ([appid isEqualToString:@"store-gog"]) [self getStore:kStoreGog];
  else if ([appid isEqualToString:@"store-battlenet"]) [self getStore:kStoreBattleNet];
}

- (void)onUninstallStore:(id)sender {
  (void)sender;
  NSDictionary *g = [self selectedGame];
  NSString *appid = g[@"appid"];
  if (!g || !nivoIsStoreApp(g) || win.attachedSheet) return;
  if (runningAppid || launching || installing || updating || restartingController) {
    [self showError:@"Close any running game or installer first." title:@"NivoVK is busy" in:win];
    return;
  }
  NSString *name = g[@"name"] ?: @"this store";
  BOOL hasGamesOpt = ([appid isEqualToString:@"store-epic"] || [appid isEqualToString:@"store-gog"] || [appid isEqualToString:@"store-battlenet"]);
  NSAlert *al = [[NSAlert alloc] init];
  al.alertStyle = NSAlertStyleWarning;
  al.messageText = [NSString stringWithFormat:@"Uninstall %@?", name];
  al.informativeText = hasGamesOpt
    ? [NSString stringWithFormat:@"Removes %@ from NivoVK. Your installed games stay unless you check the box below.", name]
    : [NSString stringWithFormat:@"Removes %@ from NivoVK. Games installed in other folders stay untouched.", name];
  NSButton *delCheck = nil;
  if (hasGamesOpt) {
    delCheck = [NSButton checkboxWithTitle:[NSString stringWithFormat:@"Also delete games installed in %@", name] target:nil action:nil];
    delCheck.state = NSControlStateValueOff;   // safe default: keep games
    al.accessoryView = delCheck;
  }
  NSButton *bUninst = [al addButtonWithTitle:@"Uninstall"];
  bUninst.hasDestructiveAction = YES;
  [al addButtonWithTitle:@"Cancel"];
  [al beginSheetModalForWindow:win completionHandler:^(NSModalResponse r) {
    if (r != NSAlertFirstButtonReturn) return;
    BOOL delGames = (delCheck && delCheck.state == NSControlStateValueOn);
    self->installing = YES;
    self->uninstallingStore = name;
    [self refreshSubtitle];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
      NSString *err = nil;
      BOOL ok = NO;
      if (nivoFindGame(@"") != 0) {
        err = @"A game is running. Quit it first, then uninstall.";
      } else {
        nivoQuitWine(NULL);
        ok = nivoUninstallStore(appid, delGames, &err);
      }
      dispatch_async(dispatch_get_main_queue(), ^{
        self->installing = NO;
        self->uninstallingStore = nil;
        [self refreshSubtitle];
        [self refreshGamesSelecting:nil automatic:NO];
        if (!ok && err) [self showError:err title:[NSString stringWithFormat:@"Could not uninstall %@", name] in:self->win];
      });
    });
  }];
}

- (void)getStore:(int)kind {
  if (![self canDo:@selector(onRunInstaller:)] || win.attachedSheet) return;
  BOOL gog = (kind == kStoreGog), bnet = (kind == kStoreBattleNet);
  NSString *storeName = gog ? @"GOG Galaxy" : bnet ? @"Battle.net" : @"Epic Games";
  NSString *vendor = gog ? @"GOG" : bnet ? @"Blizzard" : @"Epic";
  NSString *mbText = gog ? @"340" : bnet ? @"5" : @"260";
  int totalMB = gog ? 342 : bnet ? 5 : 264;
  NSAlert *al = [[NSAlert alloc] init];
  al.messageText = [NSString stringWithFormat:@"Get %@?", storeName];
  al.informativeText = [NSString stringWithFormat:@"NivoVK downloads the newest installer from %@, about %@ MB, and opens it. Wine Mono (.NET) comes with it if it's missing, about 170 MB.",
                                                  vendor, mbText];
  [al addButtonWithTitle:@"Download"];
  [al addButtonWithTitle:@"Cancel"];
  [al beginSheetModalForWindow:win completionHandler:^(NSModalResponse r) {
    if (r != NSAlertFirstButtonReturn || ![self canDo:@selector(onRunInstaller:)]) return;
    self->installing = YES;
    nivoSetStoreDownload(storeName, nil, NO);
    [self refreshSubtitle];

    // Live download progress sheet (MB downloaded + progress bar)
    NSWindow *dlSheet = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 360, 108)
                                                    styleMask:NSWindowStyleMaskTitled
                                                      backing:NSBackingStoreBuffered defer:NO];
    NSTextField *lbTitle = nuiLabel([NSString stringWithFormat:@"Downloading %@…", storeName], 13, NSFontWeightSemibold, nil);
    NSProgressIndicator *bar = [[NSProgressIndicator alloc] init];
    bar.style = NSProgressIndicatorStyleBar;
    bar.indeterminate = YES;
    bar.minValue = 0;
    bar.maxValue = totalMB;
    [bar startAnimation:nil];
    NSTextField *lbProg = nuiCaption([NSString stringWithFormat:@"0 of %d MB", totalMB]);
    NSStackView *box = nuiStack(NSUserInterfaceLayoutOrientationVertical, 8, @[lbTitle, bar, lbProg]);
    box.edgeInsets = NSEdgeInsetsMake(18, 20, 18, 20);
    dlSheet.contentView = box;
    [bar.widthAnchor constraintEqualToConstant:320].active = YES;
    [self->win beginSheet:dlSheet completionHandler:nil];

    NSTimer *progTimer = [NSTimer scheduledTimerWithTimeInterval:0.25 repeats:YES block:^(NSTimer *t) {
      (void)t;
      if (atomic_load(&nivoStoreDownloadVerifying)) {
        bar.indeterminate = YES;
        [bar startAnimation:nil];
        lbProg.stringValue = @"Verifying download…";
        return;
      }
      NSString *p = nivoStoreDownloadFilePath();
      struct stat st;
      if (p.length && stat(p.fileSystemRepresentation, &st) == 0 && st.st_size > 0) {
        double mb = (double)st.st_size / 1048576.0;
        if (bar.indeterminate) { [bar stopAnimation:nil]; bar.indeterminate = NO; }
        bar.doubleValue = MIN((double)totalMB, mb);
        lbProg.stringValue = totalMB < 20
          ? [NSString stringWithFormat:@"%.1f of %d MB", mb, totalMB]
          : [NSString stringWithFormat:@"%d of %d MB", (int)mb, totalMB];
      }
    }];

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
      NSString *err = nil, *file = nivoGetStoreInstaller(kind, &err);
      dispatch_async(dispatch_get_main_queue(), ^{
        [progTimer invalidate];
        [self->win endSheet:dlSheet];
        self->installing = NO;
        [self refreshSubtitle];
        if (file) [self runInstaller:file];
        else [self showError:err title:[NSString stringWithFormat:@"%@ could not be downloaded", storeName] in:self->win];
      });
    });
  }];
}

// A GOG game appears by itself when its installer is done. For others NivoVK suggests the program that the new
// shortcut starts, or the user shows which one it is.
- (void)runInstaller:(NSString *)path {
  if (![self canDo:@selector(onRunInstaller:)]) return;
  installing = YES;
  [self refreshSubtitle];
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSSet *before = [NSSet setWithArray:[nivoScanLocalGames() valueForKey:@"appid"]];
    NSDate *start = NSDate.date;
    NSString *err = nil;
    BOOL ok = nivoRunInstaller(path, &err);
    if ([path hasPrefix:[nivoSupportDir() stringByAppendingPathComponent:@"installers/"]]) [NSFileManager.defaultManager removeItemAtPath:path error:nil];
    NSString *new = nil;
    for (NSDictionary *g in ok ? nivoScanLocalGames() : @[]) if (![before containsObject:g[@"appid"]]) new = g[@"appid"];
    NSDictionary *found = ok && !new ? nivoNewShortcuts(start).firstObject : nil;
    dispatch_async(dispatch_get_main_queue(), ^{ [self installerClosed:ok error:err newGame:new shortcut:found]; });
  });
}

- (void)installerClosed:(BOOL)ok error:(NSString *)err newGame:(NSString *)appid shortcut:(NSDictionary *)found {
  installing = NO;
  [self refreshSubtitle];
  if (!ok) { [self showError:err title:@"The installer could not start" in:win]; return; }
  NSString *noMono = nivoMonoProblem;   // only matters when nothing was installed
  nivoMonoProblem = nil;
  if (appid) { [self refreshGamesSelecting:appid automatic:NO]; return; }
  if (stopping || win.attachedSheet) return;
  if (found) { [self askNameFor:found[@"exe"] name:found[@"name"]]; return; }
  NSAlert *al = [[NSAlert alloc] init];
  if (noMono) {
    al.alertStyle = NSAlertStyleWarning;
    al.messageText = @"Wine Mono (.NET) could not be downloaded";
    al.informativeText = [noMono stringByAppendingString:@"\n\nYou can retry in Settings under Add-ons. If the installer still finished, choose the game's .exe to add it."];
    [al addButtonWithTitle:@"Open Settings"];
    [al addButtonWithTitle:@"Choose Game…"];
    [al addButtonWithTitle:@"Not Now"];
    [al beginSheetModalForWindow:win completionHandler:^(NSModalResponse r) {
      if (r == NSAlertFirstButtonReturn) [self performSelector:@selector(onSettings:) withObject:nil afterDelay:0];
      else if (r == NSAlertSecondButtonReturn) [self performSelector:@selector(onAddGame:) withObject:nil afterDelay:0];
    }];
    return;
  }
  al.messageText = @"Is the game installed?";
  al.informativeText = @"Choose the program that starts it, usually in Program Files, and NivoVK adds it to your games.";
  [al addButtonWithTitle:@"Choose…"];
  [al addButtonWithTitle:@"Not Now"];
  [al beginSheetModalForWindow:win completionHandler:^(NSModalResponse r) {
    if (r == NSAlertFirstButtonReturn) [self performSelector:@selector(onAddGame:) withObject:nil afterDelay:0];   // once this sheet is gone
  }];
}

// ---- Import from CrossOver ------------------------------------------------------------------

- (void)onImportGame:(id)sender {
  (void)sender;
  if (importing || scanningCrossOver) return;
  scanningCrossOver = YES;
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSArray<NSDictionary *> *cands = nivoScanCrossOverGames();
    dispatch_async(dispatch_get_main_queue(), ^{ [self offerImport:cands]; });
  });
}

// scanningCrossOver stays set until the sheet is answered, so there is only ever one import
- (void)offerImport:(NSArray<NSDictionary *> *)cands {
  NSAlert *al = [[NSAlert alloc] init];
  if (!cands.count) {
    al.messageText = @"No games to import";
    al.informativeText = @"NivoVK found no Steam games in your CrossOver bottles that are not already here.";
    [al beginSheetModalForWindow:win completionHandler:nil];
    scanningCrossOver = NO;
    return;
  }
  al.messageText = @"Import a game from CrossOver";
  al.informativeText = @"NivoVK makes its own copy and leaves your CrossOver bottle alone. On the same disk the copy is instant and takes no extra space.";
  [al addButtonWithTitle:@"Import"];
  [al addButtonWithTitle:@"Cancel"];
  NSPopUpButton *pop = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0, 0, 260, 26) pullsDown:NO];
  for (NSDictionary *g in cands) {
    // menu items directly: addItemWithTitle: on the button drops an earlier game with the same title
    [pop.menu addItemWithTitle:[NSString stringWithFormat:@"%@ (%@)", g[@"name"], g[@"bottle"]] action:nil keyEquivalent:@""];
  }
  al.accessoryView = pop;
  [al beginSheetModalForWindow:win completionHandler:^(NSModalResponse r) {
    self->scanningCrossOver = NO;
    NSInteger i = pop.indexOfSelectedItem;
    if (r != NSAlertFirstButtonReturn || i < 0) return;
    NSDictionary *g = cands[(NSUInteger)i];
    self->importing = g[@"name"];
    [self refreshSubtitle];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
      NSString *msg = nil;
      BOOL ok = nivoImportGameFromCrossOver(g, &msg);
      dispatch_async(dispatch_get_main_queue(), ^{
        self->importing = nil;
        [self refreshSubtitle];
        [self refreshGamesSelecting:ok ? g[@"appid"] : nil automatic:NO];
        if (!ok) [self showError:msg title:@"The game could not be imported" in:self->win];
      });
    });
  }];
}

// ---- Add-ons (Settings window) --------------------------------------------------------------

// The title bar's second line. Always worked out from the current state, so one job cannot wipe another's.
- (void)refreshSubtitle {
  NSMutableArray<NSString *> *now = [NSMutableArray array];
  if (updating) [now addObject:@"Updating…"];
  if (gettingWine) [now addObject:@"Downloading Wine…"];
  if (restartingController) [now addObject:@"Applying controller setting…"];
  BOOL gettingMono = atomic_load(&nivoGettingMono);
  NSString *storeDl = nivoStoreDownloadName();
  if (gettingMono) [now addObject:@"Getting Wine Mono (.NET), about 170 MB…"];
  else if (uninstallingStore) [now addObject:[NSString stringWithFormat:@"Uninstalling %@…", uninstallingStore]];
  else if (storeDl) [now addObject:[NSString stringWithFormat:@"Downloading %@…", storeDl]];
  else if (installing) [now addObject:@"Installer open"];
  if (importing) [now addObject:[NSString stringWithFormat:@"Importing %@…", importing]];
  if (addonBusy.count && !gettingMono && !offerSheet && !settingsWin.visible) [now addObject:@"Installing an add-on…"];
  if (!now.count) {
    if (restartNeeded) [now addObject:@"Open NivoVK again to use the new version"];
    else if ([self hasAppUpdate] || [self hasWineUpdate]) [now addObject:@"Update available"];
    else {
      NSMutableArray<NSString *> *old = [NSMutableArray array];
      for (NSString *key in kAddons) if ([self hasAddonUpdate:key]) [old addObject:[self addonName:key]];
      if (old.count) [now addObject:old.count > 1 ? @"Add-on updates available in Settings"
                                                  : [old[0] stringByAppendingString:@" update available in Settings"]];
    }
  }
  NSArray *bottles = nivoBottles();
  if (bottles.count > 1) {
    for (NSDictionary *b in bottles) if ([b[@"id"] isEqual:nivoActiveBottle()]) [now addObject:[@"Bottle: " stringByAppendingString:b[@"name"]]];
  }
  win.subtitle = [now componentsJoinedByString:@"  ·  "];
  [self refreshImport];
}

- (void)refreshAddons {
  hasMako = (nivoMakoHostPath() != nil);   // checks the file's SHA-256, so not on every redraw
  oldMako = !hasMako && nivoMakoUpdateAvailable();
  [self refreshSubtitle];
  if (addonList) {
    for (NSView *v in addonList.arrangedSubviews.copy) [v removeFromSuperview];
    NSArray *rows = @[
      [self addonRow:@"fsr4" text:@"AMD's upscaler. Adds FSR 4 next to MetalFX in the control panel." action:@selector(onGetFsr4:) verb:@"Download…"],
      [self addonRow:@"mako" text:@"Frame generation by Eugenio Segala, up to 4×. Non-commercial licence." action:@selector(onGetMako:) verb:@"Download…"],
      [self addonRow:@"gptk" text:@"Apple's D3DMetal and CrossArch, for some DirectX games. Under Apple's licence." action:@selector(onGetGptk4:) verb:@"Download…"],
      [self addonRow:@"mono" text:@"The Wine project's .NET, for installers, launchers and games that ask for it." action:@selector(onGetMono:) verb:@"Download…"],
    ];
    NSView *g = [self groupWithRows:rows];
    [addonList addArrangedSubview:g];
    [g.widthAnchor constraintEqualToAnchor:addonList.widthAnchor].active = YES;
  }
  [self refreshOffer];
  [self syncOptions];
}

- (NSView *)addonRow:(NSString *)key text:(NSString *)text action:(SEL)act verb:(NSString *)verb {
  NSString *title = [self addonName:key];
  BOOL on = [self hasAddon:key], update = [self hasAddonUpdate:key], gptk = [key isEqualToString:@"gptk"];
  if (update) text = [self updateText:key];
  NSString *busy = addonBusy[key];
  NSView *control;
  if (busy) {
    NSProgressIndicator *p = [[NSProgressIndicator alloc] init];
    p.style = NSProgressIndicatorStyleSpinning;
    p.controlSize = NSControlSizeSmall;
    [p startAnimation:nil];
    control = p;
  } else {
    NSButton *b = [NSButton buttonWithTitle:update ? @"Update…" : on ? @"Reinstall…" : verb target:self action:act];
    BOOL mono = [key isEqualToString:@"mono"];
    b.enabled = !mono || nivoFindWine();
    NSMutableArray<NSView *> *parts = on && mono ? [NSMutableArray array] : [@[b] mutableCopy];
    if (on && !update) {
      NSImageView *ok = [NSImageView imageViewWithImage:nuiSymbol(@"checkmark.circle.fill", @"Installed")];
      ok.contentTintColor = NSColor.systemGreenColor;
      ok.toolTip = [self addonTip:key];
      [parts insertObject:ok atIndex:0];
    }
    if (gptk) {   // for another version, or a file that is already here
      NSButton *own = [NSButton buttonWithTitle:@"Use a File…" target:self action:@selector(onImportGptk4:)];
      own.toolTip = @"Use a Game Porting Toolkit 4 disk image you downloaded from Apple";
      [parts insertObject:own atIndex:parts.count - 1];
    }
    control = parts.count > 1 ? nuiStack(NSUserInterfaceLayoutOrientationHorizontal, 8, parts) : parts[0];
  }
  return [self rowTitle:title caption:nuiCaption(busy ?: text) control:control];
}

// Add-on jobs report in the window they were started from, or in whichever is still open.
- (NSWindow *)addonWindowFor:(id)sender {
  if (offerSheet && [sender isKindOfClass:[NSView class]] && [sender window] == offerSheet) return offerSheet;
  [self onSettings:nil];
  return settingsWin;
}

- (void)runAddon:(NSString *)key doing:(NSString *)doing failed:(NSString *)failed work:(BOOL (^)(NSString *__autoreleasing *))work {
  if (addonBusy[key]) return;
  addonBusy[key] = doing;
  [self refreshAddons];
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSString *msg = nil;
    BOOL ok = work(&msg);
    dispatch_async(dispatch_get_main_queue(), ^{
      [self->addonBusy removeObjectForKey:key];
      [self refreshAddons];
      [self showSelectedGame];
      if (!ok) [self showError:msg title:failed in:self->offerSheet ?: self->settingsWin.visible ? self->settingsWin : self->win];
    });
  });
}

- (void)onGetMako:(id)sender {
  (void)sender;
  [self onSettings:nil];
  NSAlert *al = [[NSAlert alloc] init];
  al.messageText = oldMako ? @"Update MAKO FG?" : @"Download MAKO FG?";
  al.informativeText = @"About 2 MB, from Eugenio Segala's page on Hugging Face. NivoVK checks the file before installing it.\n\nMAKO FG has its own licence: non-commercial use only. Its model and shaders are CC BY-NC 4.0.";
  [al addButtonWithTitle:oldMako ? @"Update" : @"Download"];
  [al addButtonWithTitle:@"Cancel"];
  [al addButtonWithTitle:@"Read the Licence"];
  [al beginSheetModalForWindow:settingsWin completionHandler:^(NSModalResponse r) {
    if (r == NSAlertThirdButtonReturn)
      [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:kMakoLicenceUrl]];
    if (r == NSAlertFirstButtonReturn) [self installMako:nil];
  }];
}

- (void)installMako:(id)sender {
  (void)sender;
  [self runAddon:@"mako" doing:@"Downloading about 2 MB…" failed:@"MAKO FG could not be installed"
            work:^BOOL(NSString *__autoreleasing *m) { return nivoDownloadMako(m); }];
}

- (void)onGetMono:(id)sender {
  (void)sender;
  [self onSettings:nil];
  NSAlert *al = [[NSAlert alloc] init];
  al.messageText = @"Download Wine Mono?";
  al.informativeText = @"About 170 MB, from the Wine project. NivoVK checks the files before installing them.\n\nGet it if a game or its launcher asks for .NET Framework. Run Installer and Epic get it by themselves.";
  [al addButtonWithTitle:@"Download"];
  [al addButtonWithTitle:@"Cancel"];
  [al beginSheetModalForWindow:settingsWin completionHandler:^(NSModalResponse r) {
    if (r == NSAlertFirstButtonReturn)
      [self runAddon:@"mono" doing:@"Downloading about 170 MB…" failed:@"Wine Mono could not be installed"
                work:^BOOL(NSString *__autoreleasing *m) { return nivoGetMono(m); }];
  }];
}

- (void)onReinstallSteam:(id)sender {
  (void)sender;
  [self onSettings:nil];
  NSAlert *al = [[NSAlert alloc] init];
  al.messageText = @"Reinstall Steam?";
  al.informativeText = @"NivoVK closes Steam and the other store apps, then installs a fresh copy from Valve.\n\nKept: your installed games, their settings and saves, and your library folders.\nReset: Steam's own settings. Steam asks you to sign in again.";
  [al addButtonWithTitle:@"Reinstall"];
  [al addButtonWithTitle:@"Cancel"];
  [al beginSheetModalForWindow:settingsWin completionHandler:^(NSModalResponse r) {
    if (r == NSAlertFirstButtonReturn)
      [self runAddon:@"steam" doing:@"Reinstalling Steam…" failed:@"Steam could not be reinstalled"
                work:^BOOL(NSString *__autoreleasing *m) { return nivoReinstallSteam(m); }];
  }];
}

- (void)onGetFsr4:(id)sender {
  (void)sender;
  [self onSettings:nil];
  NSAlert *al = [[NSAlert alloc] init];
  BOOL update = nivoFsr4UpdateAvailable(nivoLoadFsr4Meta());
  al.messageText = update ? @"Update FSR 4?" : @"Download FSR 4?";
  al.informativeText = @"About 38 MB, from the OmniScale project on GitHub. NivoVK checks the file before installing it.\n\nThe models are AMD's, under the MIT licence.";
  [al addButtonWithTitle:update ? @"Update" : @"Download"];
  [al addButtonWithTitle:@"Cancel"];
  [al beginSheetModalForWindow:settingsWin completionHandler:^(NSModalResponse r) {
    if (r == NSAlertFirstButtonReturn) [self installFsr4:nil];
  }];
}

- (void)installFsr4:(id)sender {
  (void)sender;
  [self runAddon:@"fsr4" doing:@"Downloading about 38 MB…" failed:@"FSR 4 could not be installed"
            work:^BOOL(NSString *__autoreleasing *m) { return nivoDownloadFsr4(m); }];
}

- (void)pickFile:(NSString *)message type:(NSString *)ext in:(NSWindow *)w then:(void (^)(NSString *path))then {
  [self pickFile:message type:ext from:nil in:w then:then];
}

// `folder` nil = Downloads; `ext` can be several, with commas
- (void)pickFile:(NSString *)message type:(NSString *)ext from:(NSString *)folder in:(NSWindow *)w then:(void (^)(NSString *path))then {
NSOpenPanel *op = [NSOpenPanel openPanel];
  op.message = message;
  op.directoryURL = folder ? [NSURL fileURLWithPath:folder] : [NSFileManager.defaultManager URLsForDirectory:NSDownloadsDirectory inDomains:NSUserDomainMask].firstObject;
  NSMutableArray<UTType *> *types = [NSMutableArray array];
  for (NSString *e in [ext componentsSeparatedByString:@","]) {
    UTType *t = [UTType typeWithFilenameExtension:e];
    if (t) [types addObject:t];
  }
  op.allowedContentTypes = types;
  [op beginSheetModalForWindow:w completionHandler:^(NSModalResponse r) {
    if (r != NSModalResponseOK || !op.URL) return;
    [op orderOut:nil];   // the next step may open a sheet of its own
    then(op.URL.path);
  }];
}

// Apple's licence has to be accepted before anything is downloaded, so it is shown in full.
- (NSAlert *)askGptkLicenceIn:(NSWindow *)w then:(void (^)(void))then {
  NSString *lic = nivoGptk4LicencePath();
  NSAttributedString *text = lic ? [[NSAttributedString alloc] initWithURL:[NSURL fileURLWithPath:lic] options:@{} documentAttributes:nil error:nil] : nil;
  if (!text.length) return nil;
  NSAlert *al = [[NSAlert alloc] init];
  al.messageText = [NSString stringWithFormat:@"Download Game Porting Toolkit %@?", nivoGptk4VersionName(kGptk4Version)];
  NSString *have = nivoGptk4Version();
  NSString *newer = nivoGptk4IsOlder(kGptk4Version, have) ? [NSString stringWithFormat:@"\n\nThis replaces the newer %@ you have now.", nivoGptk4VersionName(have)] : @"";
  al.informativeText = [NSString stringWithFormat:@"About 28 MB, Apple's files unchanged, from NivoVK's page on GitHub. NivoVK checks the file before installing it.\n\nApple's licence applies, not NivoVK's. It allows the toolkit only for developing, testing or evaluating games.%@", newer];
  NSScrollView *sc = [NSTextView scrollableTextView];
  sc.frame = NSMakeRect(0, 0, 440, 200);
  sc.borderType = NSBezelBorder;
  NSTextView *tv = sc.documentView;
  tv.editable = NO;
  tv.selectable = NO;   // selectable text gets the keyboard focus, and the sheet then opens in its middle
  tv.textContainerInset = NSMakeSize(4, 6);
  tv.accessibilityLabel = @"Apple's licence";
  [tv.textStorage setAttributedString:[[NSAttributedString alloc] initWithString:text.string
    attributes:@{NSFontAttributeName: [NSFont systemFontOfSize:11], NSForegroundColorAttributeName: NSColor.labelColor}]];
  al.accessoryView = sc;
  [al addButtonWithTitle:@"Agree and Download"];
  [al addButtonWithTitle:@"Cancel"];
  [al beginSheetModalForWindow:w completionHandler:^(NSModalResponse r) { if (r == NSAlertFirstButtonReturn) then(); }];
  return al;
}

- (void)onGetGptk4:(id)sender {
  NSWindow *w = [self addonWindowFor:sender];
  NSAlert *al = [self askGptkLicenceIn:w then:^{
    [self runAddon:@"gptk" doing:@"Downloading about 28 MB…" failed:@"Game Porting Toolkit could not be installed"
              work:^BOOL(NSString *__autoreleasing *m) { return nivoDownloadGptk4(nil, m); }];
  }];
  if (!al) [self showError:@"Apple's licence is missing from this copy of NivoVK. Reinstall NivoVK and try again." title:@"Game Porting Toolkit can't be downloaded" in:w];
}

- (void)onImportGptk4:(id)sender {
  [self pickFile:@"Choose the Game Porting Toolkit 4 disk image you downloaded from Apple. It stays on this Mac."
            type:@"dmg" in:[self addonWindowFor:sender] then:^(NSString *path) {
    [self runAddon:@"gptk" doing:@"Copying Apple's libraries…" failed:@"The disk image could not be imported"
              work:^BOOL(NSString *__autoreleasing *m) { return nivoImportGptk4Dmg(path, m); }];
  }];
}

// ---- Add-ons sheet --------------------------------------------------------------------------

- (BOOL)hasAddon:(NSString *)key {
  if ([key isEqualToString:@"fsr4"]) return nivoLoadFsr4Meta() != nil;
  if ([key isEqualToString:@"mako"]) return hasMako;
  if ([key isEqualToString:@"mono"]) return nivoHasMono();
  return nivoHasGptk4CrossArch() || nivoHasGptk4D3DMetal();
}

- (NSString *)addonName:(NSString *)key {
  return [key isEqualToString:@"mono"] ? @"Wine Mono (.NET)" : [key isEqualToString:@"fsr4"] ? @"FSR 4" : [key isEqualToString:@"mako"] ? @"MAKO FG" : @"Game Porting Toolkit 4";
}

// Installed, but not the version this NivoVK was made for.
- (BOOL)hasAddonUpdate:(NSString *)key {
  if ([key isEqualToString:@"fsr4"]) return nivoFsr4UpdateAvailable(nivoLoadFsr4Meta());
  if ([key isEqualToString:@"mako"]) return oldMako;
  if ([key isEqualToString:@"mono"]) return NO;
  return nivoGptk4UpdateAvailable();
}
- (BOOL)needsAddon:(NSString *)key { return ![self hasAddon:key] || [self hasAddonUpdate:key]; }

- (NSString *)updateText:(NSString *)key {
  if ([key isEqualToString:@"fsr4"]) return @"A new version with a choice of four models is available, 38 MB. Your current FSR 4 keeps working until you install it.";
  if ([key isEqualToString:@"mako"]) return [NSString stringWithFormat:@"This NivoVK uses version %@, 2 MB. MAKO FG stays off until you install it.", kMakoVersion];
  return [NSString stringWithFormat:@"You have %@. NivoVK is tested with %@. Your current one keeps working until you update it.",
          nivoGptk4VersionName(nivoGptk4Version()), nivoGptk4VersionName(kGptk4Version)];
}

- (NSString *)addonTip:(NSString *)key {
  if ([key isEqualToString:@"mono"]) return @"Installed";
  id v = [key isEqualToString:@"fsr4"] ? nivoLoadFsr4Meta()[@"release"] : [key isEqualToString:@"mako"] ? kMakoVersion : nivoGptk4VersionName(nivoGptk4Version());
  return [v isKindOfClass:[NSString class]] ? [NSString stringWithFormat:@"Installed: %@", v] : @"Installed";
}

// How a turned-down offer is remembered: a missing add-on for good, an update only for that version.
- (NSString *)offerId:(NSString *)key {
  if (![self hasAddonUpdate:key]) return key;
  NSString *v = [key isEqualToString:@"fsr4"] ? kFsr4ReleaseTag : [key isEqualToString:@"mako"] ? kMakoVersion : kGptk4Version;
  return [NSString stringWithFormat:@"%@ %@", key, v];
}

// What to offer at start: everything missing or out of date that was not turned down before.
- (NSArray<NSString *> *)addonsToOffer {
  NSArray *hidden = [cfg[@"addons_hidden"] isKindOfClass:[NSArray class]] ? cfg[@"addons_hidden"] : @[];
  NSMutableArray<NSString *> *offer = [NSMutableArray array];
  for (NSString *key in kAddons)
    if ([self needsAddon:key] && ![hidden containsObject:[self offerId:key]]) [offer addObject:key];
  return offer;
}

- (NSButton *)linkTitle:(NSString *)title url:(NSString *)url {
  NSButton *b = [NivoLinkButton buttonWithTitle:title target:self action:@selector(openLink:)];
  b.bordered = NO;
  b.attributedTitle = [[NSAttributedString alloc] initWithString:title
    attributes:@{NSFontAttributeName: [NSFont systemFontOfSize:11], NSForegroundColorAttributeName: NSColor.linkColor}];
  b.image = [nuiSymbol(@"arrow.up.forward", nil) imageWithSymbolConfiguration:
    [NSImageSymbolConfiguration configurationWithPointSize:9 weight:NSFontWeightMedium]];
  b.imagePosition = NSImageTrailing;
  b.contentTintColor = NSColor.linkColor;
  b.toolTip = url;
  [b.cell setRepresentedObject:url];
  return b;
}
- (void)openLink:(NSButton *)sender { [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:[sender.cell representedObject]]]; }

- (NSView *)offerRow:(NSString *)key {
  BOOL fsr = [key isEqualToString:@"fsr4"], mako = [key isEqualToString:@"mako"];
  BOOL update = [self hasAddonUpdate:key], on = ![self needsAddon:key];
  NSString *title = [self addonName:key];
  NSString *text = update ? [self updateText:key] : fsr ? @"AMD's upscaler, a second choice next to MetalFX in games with DLSS. 38 MB, from the OmniScale project."
    : mako ? @"Adds frames for smoother motion, up to 4×. 2 MB, by Eugenio Segala. For non-commercial use only."
           : @"Apple's D3DMetal and CrossArch, for games that run poorly with the standard choices. 28 MB, under Apple's licence.";
  NSImageView *icon = [NSImageView imageViewWithImage:nuiSymbol(fsr ? @"sparkles" : mako ? @"film.stack" : @"shippingbox", nil)];
  icon.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:22 weight:NSFontWeightRegular];
  icon.contentTintColor = NSColor.controlAccentColor;
  icon.translatesAutoresizingMaskIntoConstraints = NO;

  NSTextField *cap = nuiCaption(addonBusy[key] ?: text);
  NSMutableArray<NSView *> *lines = [@[nuiLabel(title, 13, NSFontWeightSemibold, nil), cap] mutableCopy];
  if (mako && !on && !addonBusy[key]) [lines addObject:[self linkTitle:@"Read the licence" url:kMakoLicenceUrl]];
  NSStackView *words = nuiStack(NSUserInterfaceLayoutOrientationVertical, 3, lines);

  NSView *control;
  if (addonBusy[key]) {
    NSProgressIndicator *p = [[NSProgressIndicator alloc] init];
    p.style = NSProgressIndicatorStyleSpinning;
    p.controlSize = NSControlSizeSmall;
    [p startAnimation:nil];
    control = p;
  } else if (on) {
    NSImageView *ok = [NSImageView imageViewWithImage:nuiSymbol(@"checkmark.circle.fill", @"Installed")];
    ok.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:16 weight:NSFontWeightRegular];
    ok.contentTintColor = NSColor.systemGreenColor;
    ok.toolTip = [self addonTip:key];
    control = ok;
  } else {
    NSButton *b = [NSButton buttonWithTitle:[update ? @"Update" : @"Download" stringByAppendingString:fsr || mako ? @"" : @"…"] target:self
                                     action:fsr ? @selector(installFsr4:) : mako ? @selector(installMako:) : @selector(onGetGptk4:)];
    b.accessibilityLabel = [NSString stringWithFormat:@"%@ %@", b.title, title];
    control = b;
  }
  control.translatesAutoresizingMaskIntoConstraints = NO;
  [control setContentHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
  [control setContentCompressionResistancePriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];

  NSView *row = [[NSView alloc] init];
  row.translatesAutoresizingMaskIntoConstraints = NO;
  for (NSView *v in @[icon, words, control]) [row addSubview:v];
  [NSLayoutConstraint activateConstraints:@[
    [icon.centerXAnchor constraintEqualToAnchor:row.leadingAnchor constant:30],
    [icon.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
    [words.leadingAnchor constraintEqualToAnchor:row.leadingAnchor constant:58],
    [words.topAnchor constraintEqualToAnchor:row.topAnchor constant:12],
    [words.bottomAnchor constraintEqualToAnchor:row.bottomAnchor constant:-12],
    [control.trailingAnchor constraintEqualToAnchor:row.trailingAnchor constant:-14],
    [control.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
    [words.trailingAnchor constraintEqualToAnchor:row.trailingAnchor constant:-128],   // one text width for every row
  ]];
  return row;
}

- (void)refreshOffer {
  if (!offerSheet) return;
  for (NSView *v in offerList.arrangedSubviews.copy) [v removeFromSuperview];
  NSMutableArray<NSView *> *rows = [NSMutableArray array];
  BOOL left = NO;
  for (NSString *key in offered) {
    [rows addObject:[self offerRow:key]];
    if ([self needsAddon:key]) left = YES;
  }
  NSView *g = [self groupWithRows:rows];
  [offerList addArrangedSubview:g];
  [g.widthAnchor constraintEqualToAnchor:offerList.widthAnchor].active = YES;
  offerHide.hidden = !left;
  BOOL used = !left || addonBusy.count;
  for (NSString *key in offered) if (![self needsAddon:key]) used = YES;
  offerClose.title = used ? @"Done" : @"Not Now";
  [offerSheet layoutIfNeeded];
  [offerSheet setContentSize:offerSheet.contentView.fittingSize];
}

- (void)offerAddons {
  if (offerSheet || win.attachedSheet || !nivoSteamInstalled()) return;
  offered = [self addonsToOffer];
  if (!offered.count) return;
  BOOL updates = YES;   // nothing but updates
  for (NSString *key in offered) if (![self hasAddonUpdate:key]) updates = NO;

  NSImageView *icon = [NSImageView imageViewWithImage:NSApp.applicationIconImage];
  icon.translatesAutoresizingMaskIntoConstraints = NO;
  NSTextField *title = nuiLabel(updates ? @"Update Your Add-ons" : @"Get More from Your Games", 22, NSFontWeightBold, nil);
  NSTextField *text = nuiLabel(updates ? @"This NivoVK works with newer versions. You can also update later in Settings."
                                       : @"These add-ons are optional. You can also get them later in Settings.", 13, NSFontWeightRegular, NSColor.secondaryLabelColor);
  NSStackView *head = nuiStack(NSUserInterfaceLayoutOrientationVertical, 6, @[icon, title, text]);
  head.alignment = NSLayoutAttributeCenterX;
  [head setCustomSpacing:6 afterView:icon];
  offerList = nuiStack(NSUserInterfaceLayoutOrientationVertical, 0, @[]);
  offerHide = [NSButton checkboxWithTitle:@"Don't show this again" target:nil action:nil];
  offerClose = [NSButton buttonWithTitle:@"Not Now" target:self action:@selector(onCloseOffer:)];
  offerClose.controlSize = NSControlSizeLarge;
  offerClose.keyEquivalent = @"\r";
  for (NSView *v in @[offerHide, offerClose]) v.translatesAutoresizingMaskIntoConstraints = NO;

  offerSheet = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 540, 10) styleMask:NSWindowStyleMaskTitled
                                             backing:NSBackingStoreBuffered defer:YES];
  offerSheet.releasedWhenClosed = NO;
  offerSheet.title = title.stringValue;
  offerSheet.preventsApplicationTerminationWhenModal = NO;   // Cmd-Q keeps working
  NSView *v = offerSheet.contentView;
  for (NSView *x in @[head, offerList, offerHide, offerClose]) [v addSubview:x];
  [NSLayoutConstraint activateConstraints:@[
    [v.widthAnchor constraintEqualToConstant:540],
    [icon.widthAnchor constraintEqualToConstant:80],
    [icon.heightAnchor constraintEqualToConstant:80],
    [head.topAnchor constraintEqualToAnchor:v.topAnchor constant:18],
    [head.centerXAnchor constraintEqualToAnchor:v.centerXAnchor],
    [offerList.topAnchor constraintEqualToAnchor:head.bottomAnchor constant:20],
    [offerList.leadingAnchor constraintEqualToAnchor:v.leadingAnchor constant:24],
    [offerList.trailingAnchor constraintEqualToAnchor:v.trailingAnchor constant:-24],
    [offerClose.topAnchor constraintEqualToAnchor:offerList.bottomAnchor constant:20],
    [offerClose.trailingAnchor constraintEqualToAnchor:offerList.trailingAnchor],
    [offerClose.widthAnchor constraintGreaterThanOrEqualToConstant:90],
    [offerClose.bottomAnchor constraintEqualToAnchor:v.bottomAnchor constant:-20],
    [offerHide.leadingAnchor constraintEqualToAnchor:offerList.leadingAnchor],
    [offerHide.centerYAnchor constraintEqualToAnchor:offerClose.centerYAnchor],
  ]];
  [self refreshOffer];
  [win beginSheet:offerSheet completionHandler:nil];
}

- (void)onCloseOffer:(id)sender {
  (void)sender;
  if (!offerHide.hidden && offerHide.state == NSControlStateValueOn) {
    // By name, so an add-on that a later version brings is still shown
    NSArray *was = [cfg[@"addons_hidden"] isKindOfClass:[NSArray class]] ? cfg[@"addons_hidden"] : @[];
    NSMutableOrderedSet *hidden = [NSMutableOrderedSet orderedSetWithArray:was];
    for (NSString *key in offered) if ([self needsAddon:key]) [hidden addObject:[self offerId:key]];
    cfg[@"addons_hidden"] = hidden.array;
    nivoSaveConfig(cfg);
  }
  NSWindow *w = offerSheet;
  offerSheet = nil;
  [win endSheet:w];
  [self refreshSubtitle];
}

// ---- Updates --------------------------------------------------------------------------------

- (BOOL)hasAppUpdate { return !restartNeeded && availReleaseTag.length && nivoCompareSemver(availReleaseTag, kNivoVKVersion) == NSOrderedDescending; }
- (BOOL)hasWineUpdate { return nivoFindWine() != nil && !nivoInstalledWineIsCurrent(); }

- (void)refreshUpdateRow {
  BOOL app = [self hasAppUpdate], wine = [self hasWineUpdate];
  btnUpdate.title = (app || wine) ? @"Update…" : @"Check Now";
  btnUpdate.enabled = !checkingUpdates && !updating && !restartNeeded;
  capUpdate.stringValue = updating ? @"Updating…" : checkingUpdates ? @"Checking…"
    : restartNeeded ? @"Quit and open NivoVK again to use the new version."
    : app ? [NSString stringWithFormat:@"%@ is available.", availReleaseTag]
    : wine ? [NSString stringWithFormat:@"A newer Wine (%@) is available.", nivoWineTag()]
    : [cfg[@"last_update_check"] doubleValue] > 0 ? @"Up to date." : @"Not checked yet.";
}

- (void)onToggleAutoUpdate:(id)sender {
  (void)sender;
  cfg[@"auto_check_updates"] = @(swAutoUpdate.state == NSControlStateValueOn);
  nivoSaveConfig(cfg);
}

- (void)onToggleShareImages:(id)sender {
  (void)sender;
  cfg[kShareImagesKey] = @(swShareImages.state == NSControlStateValueOn);
  nivoSaveConfig(cfg);
}

- (void)offerUpdateIn:(NSWindow *)w {
  BOOL app = [self hasAppUpdate], wine = [self hasWineUpdate];
  if ((!app && !wine) || gettingWine) return;
  NSAlert *al = [[NSAlert alloc] init];
  al.messageText = app ? [NSString stringWithFormat:@"NivoVK %@ is available", availReleaseTag]
                       : [NSString stringWithFormat:@"A newer Wine (%@) is available", nivoWineTag()];
  al.informativeText = app
    ? [NSString stringWithFormat:@"You have %@. NivoVK updates itself with Homebrew. Your games, saves and settings stay as they are.", kNivoVKVersion]
    : @"NivoVK downloads it and checks the file. Your games, saves and settings stay as they are.";
  [al addButtonWithTitle:@"Update"];
  [al addButtonWithTitle:@"Later"];
  [al addButtonWithTitle:@"What's New"];
  [al beginSheetModalForWindow:w completionHandler:^(NSModalResponse r) {
    if (r == NSAlertThirdButtonReturn)
      [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:self->availReleaseUrl ?: kUpdateReleasesUrl]];
    if (r != NSAlertFirstButtonReturn || self->gettingWine) return;
    self->updating = YES;
    [self refreshSubtitle];
    [self refreshState];
    [self refreshUpdateRow];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
      NSString *msg = nil;
      BOOL ok = nivoRunUpdateNow(app, wine, &msg);
      dispatch_async(dispatch_get_main_queue(), ^{
        self->updating = NO;
        if (ok && app) self->restartNeeded = YES;
        [self refreshSubtitle];
        [self refreshState];
        [self refreshUpdateRow];
        NSAlert *done = [[NSAlert alloc] init];
        done.messageText = ok ? @"Update complete" : @"The update failed";
        done.informativeText = ok && app ? @"Quit and open NivoVK again to use the new version." : (msg ?: @"");
        [done beginSheetModalForWindow:self->win completionHandler:nil];
      });
    });
  }];
}

- (void)checkForUpdates:(BOOL)interactive {
  if (checkingUpdates || updating || restartNeeded) return;
  checkingUpdates = YES;
  [self refreshUpdateRow];
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
    NSString *tag = nil, *url = nil, *err = nil;
    BOOL ok = nivoFetchLatestRelease(&tag, &url, &err);
    dispatch_async(dispatch_get_main_queue(), ^{
      self->checkingUpdates = NO;
      if (ok) {
        self->cfg[@"last_update_check"] = @(NSDate.date.timeIntervalSince1970);
        nivoSaveConfig(self->cfg);
        self->availReleaseTag = tag;
        self->availReleaseUrl = url;
      }
      [self refreshUpdateRow];
      BOOL any = [self hasAppUpdate] || [self hasWineUpdate];
      [self refreshSubtitle];
      if (!interactive) return;
      NSWindow *w = self->settingsWin.visible ? self->settingsWin : self->win;
      if (any) { [self offerUpdateIn:w]; return; }
      NSAlert *al = [[NSAlert alloc] init];
      al.messageText = ok ? @"NivoVK is up to date" : @"Could not check for updates";
      al.informativeText = ok ? [NSString stringWithFormat:@"%@ is the newest version.", kNivoVKVersion] : (err ?: @"");
      [al beginSheetModalForWindow:w completionHandler:nil];
    });
  });
}

- (void)onCheckUpdates:(id)sender {
  (void)sender;
  if ([self hasAppUpdate] || [self hasWineUpdate]) [self offerUpdateIn:settingsWin.visible ? settingsWin : win];
  else [self checkForUpdates:YES];
}

- (void)onSupport:(id)sender { (void)sender; [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"https://ko-fi.com/nivogli"]]; }
- (void)openWeb:(NSMenuItem *)sender { [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:sender.representedObject]]; }

- (void)onAbout:(id)sender {
  (void)sender;
  NSAttributedString *credits = [[NSAttributedString alloc] initWithString:
    @"Windows games on Apple silicon.\n\nUses KosmicKrisp, Mach9 Wine and Open NivoANE (CC0 1.0).\nOptional MAKO FG by Eugenio Segala."
    attributes:@{NSFontAttributeName: [NSFont systemFontOfSize:11], NSForegroundColorAttributeName: NSColor.secondaryLabelColor}];
  [NSApp orderFrontStandardAboutPanelWithOptions:@{
    NSAboutPanelOptionApplicationName: @"NivoVK",
    NSAboutPanelOptionApplicationVersion: kNivoVKVersion,
    NSAboutPanelOptionVersion: @"",
    NSAboutPanelOptionCredits: credits,
    @"Copyright": @"© 2026 Sercan Firat, Nivogli. Apache-2.0.",
  }];
}

- (BOOL)wineBusyForController {
  return restartingController || runningAppid != nil || launching || stopping || askingStop || installing ||
         updating || gettingWine || addonBusy[@"steam"] != nil || addonBusy[@"mono"] != nil;
}

- (void)applyControllerRowWithControllers:(NSArray<NSDictionary *> *)ctrls active:(NSString *)active
                              wineRunning:(BOOL)wineRunning openGame:(NSString *)openGame {
  if (!popController || restartingController) return;
  NSString *curWant = nivoControllerMode(cfg);
  NSString *gameName = runningAppid ? [self nameFor:runningAppid] : openGame;
  BOOL pending = nivoControllerModePending(curWant, active, wineRunning);
  NSString *nextCap = nivoControllerCaption(curWant, active, wineRunning, gameName, ctrls);
  if (![capController.stringValue isEqualToString:nextCap]) {
    capController.stringValue = nextCap;
    popController.accessibilityHelp = nextCap;
  }
  btnControllerRestart.hidden = !pending || gameName.length > 0;
  btnControllerRestart.enabled = ![self wineBusyForController];
  popController.enabled = YES;
}

- (void)refreshControllerRow {
  if (!popController) return;
  NSString *want = nivoControllerMode(cfg);
  [popController selectItemAtIndex:[want isEqualToString:kControllerModePsUsb] ? 1 : 0];
  popController.enabled = !restartingController;
  btnControllerRestart.enabled = ![self wineBusyForController];
  if (restartingController) {
    NSString *busyText = @"Closing Steam to apply controller setting…";
    if (![capController.stringValue isEqualToString:busyText]) {
      capController.stringValue = busyText;
      popController.accessibilityHelp = busyText;
    }
    btnControllerRestart.hidden = NO;
    return;
  }
  NSUInteger scan = ++controllerScan;
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
    NSArray<NSDictionary *> *ctrls = nivoConnectedControllers();
    NSString *active = nivoActiveControllerMode();
    BOOL wineRunning = nivoFindPrefixProc(^BOOL(NSString *exe) { (void)exe; return YES; }, nil) != 0;
    NSString *openGame = wineRunning ? nivoOpenProgram() : nil;
    dispatch_async(dispatch_get_main_queue(), ^{
      if (!self->popController || scan != self->controllerScan || self->restartingController) return;
      BOOL ctrlsChanged = ![self->connectedControllers isEqualToArray:ctrls];
      self->connectedControllers = ctrls;
      [self applyControllerRowWithControllers:ctrls active:active wineRunning:wineRunning openGame:openGame];
      if (ctrlsChanged) [self refreshTip];
    });
  });
}

- (void)onControllerModeChanged:(NSPopUpButton *)sender {
  NSString *mode = (sender.indexOfSelectedItem == 1) ? kControllerModePsUsb : kControllerModeCompat;
  cfg[@"controller_mode"] = mode;
  nivoSaveConfig(cfg);
  [self refreshControllerRow];
  [self refreshTip];
}

- (void)onRestartWineForController:(id)sender {
  (void)sender;
  if ([self wineBusyForController]) return;
  NSString *wine = nivoFindWine();
  if (!wine) return;
  NSString *want = nivoControllerMode(cfg);
  restartingController = YES;
  ++controllerScan;   // invalidate any in-flight utility scan before closing Steam
  [self refreshState];
  [self refreshSubtitle];
  [self refreshControllerRow];
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSString *err = nil;
    BOOL ok = nivoSyncControllerModeInPrefix(wine, want, &err);
    dispatch_async(dispatch_get_main_queue(), ^{
      self->restartingController = NO;
      if (!ok) [self showError:err ?: @"Controller setting could not be applied." title:@"Controller setting could not be applied yet" in:self->settingsWin ?: self->win];
      [self refreshState];
      [self refreshSubtitle];
      [self refreshControllerRow];
      [self refreshTip];
    });
  });
}

- (void)refreshLogsToolbarItem {
  BOOL armed = nivoIsWatchArmed(nivoSupportDir());
  for (NSToolbarItem *it in win.toolbar.items) {
    if (![it.itemIdentifier isEqualToString:kTbLogs]) continue;
    it.label = armed ? @"Watching" : @"Logs";
    it.title = armed ? @"Watching" : @"Logs";
    it.image = nuiSymbol(armed ? @"eye.fill" : @"doc.text.magnifyingglass", it.label);
    it.toolTip = armed ? @"Next game launch is being watched (click to open Logs)"
                       : @"Logs, Watch next game, and executable checker";
  }
}

- (void)refreshSteamLibsBox {
  if (!steamLibsBox) return;
  for (NSView *v in steamLibsBox.arrangedSubviews.copy) [v removeFromSuperview];
  NSArray<NSString *> *libs = nivoExtraSteamLibraries(cfg);
  NSMutableArray<NSView *> *rows = [NSMutableArray array];
  for (NSString *lib in libs) {
    BOOL mounted = nivoSteamLibraryIsMounted(lib);
    NSString *status = mounted ? @"Mounted" : @"Disconnected (kept until reconnected)";
    NSButton *rm = [NSButton buttonWithTitle:@"Remove" target:self action:@selector(onRemoveSteamLib:)];
    rm.identifier = lib;
    [rows addObject:[self rowTitle:lib.lastPathComponent caption:nuiCaption([NSString stringWithFormat:@"%@ · %@", status, lib]) control:rm]];
  }
  NSButton *addBtn = [NSButton buttonWithTitle:@"Add Library…" target:self action:@selector(onAddSteamLibrary:)];
  NSButton *folderBtn = [NSButton buttonWithTitle:@"Play from Folder…" target:self action:@selector(onPlayFromFolder:)];
  [rows addObject:[self rowTitle:@"External libraries & folders"
                         caption:nuiCaption(@"Use Steam libraries on external disks (remembered when unplugged) or play a non-Steam folder without copying.")
                         control:nuiStack(NSUserInterfaceLayoutOrientationHorizontal, 6, @[addBtn, folderBtn])]];
  NSView *card = [self groupWithRows:rows];
  [steamLibsBox addArrangedSubview:card];
  [card.widthAnchor constraintEqualToAnchor:steamLibsBox.widthAnchor].active = YES;
}

- (void)onAddSteamLibrary:(id)sender {
  (void)sender;
  NSOpenPanel *op = [NSOpenPanel openPanel];
  op.title = @"Choose Steam Library Folder";
  op.message = @"Select a Steam folder (or steamapps folder) on this Mac or an external drive.";
  op.canChooseFiles = NO;
  op.canChooseDirectories = YES;
  [op beginSheetModalForWindow:(settingsWin.visible ? settingsWin : win) completionHandler:^(NSModalResponse r) {
    if (r != NSModalResponseOK || !op.URL.path.length) return;
    NSString *err = nil;
    if (!nivoAddExtraSteamLibrary(self->cfg, op.URL.path, &err)) {
      [self showError:err title:@"Could not add Steam library" in:(self->settingsWin.visible ? self->settingsWin : self->win)];
      return;
    }
    nivoSaveConfig(self->cfg);
    if (nivoFindSteam(nil) == 0) {
      NSString *norm = nivoNormalizeSteamLibraryRoot(op.URL.path);
      NSString *vdf = [nivoPrefixDir() stringByAppendingPathComponent:@"drive_c/Program Files (x86)/Steam/steamapps/libraryfolders.vdf"];
      if ([NSFileManager.defaultManager fileExistsAtPath:vdf]) nivoRegisterLibraryInSteamVdf(vdf, norm, nil);
    } else {
      NSAlert *info = [[NSAlert alloc] init];
      info.messageText = @"Library added";
      info.informativeText = @"Steam is currently open. Quit Steam once and reopen it so Steam registers this library folder automatically.";
      [info beginSheetModalForWindow:(self->settingsWin.visible ? self->settingsWin : self->win) completionHandler:nil];
    }
    [self refreshSteamLibsBox];
    [self refreshGamesSelecting:nil automatic:NO];
  }];
}

- (void)onRemoveSteamLib:(NSButton *)sender {
  NSString *lib = sender.identifier;
  if (!lib.length) return;
  nivoRemoveExtraSteamLibrary(cfg, lib);
  nivoSaveConfig(cfg);
  [self refreshSteamLibsBox];
  [self refreshGamesSelecting:nil automatic:NO];
}

- (void)onPlayFromFolder:(id)sender {
  (void)sender;
  NSOpenPanel *op = [NSOpenPanel openPanel];
  op.title = @"Play Game from Folder (No Copy)";
  op.message = @"Choose a game's .exe directly (e.g. inside a CrossOver bottle or external drive). NivoVK runs it in place without copying files. For Steam-DRM games, use Add Library instead.";
  op.allowedContentTypes = @[[UTType typeWithFilenameExtension:@"exe"]];
  op.canChooseDirectories = NO;
  [op beginSheetModalForWindow:(settingsWin.visible ? settingsWin : win) completionHandler:^(NSModalResponse r) {
    if (r != NSModalResponseOK || !op.URL.path.length) return;
    NSString *exe = op.URL.path;
    NSString *why = nivoWhyNotAddable(exe);
    if (why) { [self showError:why title:@"Cannot add executable" in:(self->settingsWin.visible ? self->settingsWin : self->win)]; return; }
    NSString *name = nivoNameForExe(exe);
    NSString *appid = nivoAddCustomGame(self->cfg, name, exe);
    if (appid.length) {
      nivoSaveConfig(self->cfg);
      [self refreshGamesSelecting:appid automatic:NO];
    }
  }];
}

- (void)openSettingsTab:(NSInteger)tabIndex {
  if (!settingsWin) {
    settingsWin = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, kSettingsTabWidth, kSettingsTabHeight)
                                              styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable
                                                backing:NSBackingStoreBuffered defer:YES];
    settingsWin.title = @"Settings";
    settingsWin.minSize = NSMakeSize(560, 480);
    settingsWin.releasedWhenClosed = NO;

    swAutoUpdate = [self makeSwitch];
    swAutoUpdate.action = @selector(onToggleAutoUpdate:);
    swAutoUpdate.state = (cfg[@"auto_check_updates"] == nil || [cfg[@"auto_check_updates"] boolValue]);
    swShareImages = [self makeSwitch];
    swShareImages.action = @selector(onToggleShareImages:);
    swShareImages.enabled = nivoCanShareImages();
    swShareImages.state = swShareImages.enabled && [cfg[kShareImagesKey] boolValue];
    btnUpdate = [NSButton buttonWithTitle:@"Check Now" target:self action:@selector(onCheckUpdates:)];
    capUpdate = nuiCaption(@"");
    popController = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    popController.autoenablesItems = NO;
    [popController addItemsWithTitles:@[nivoControllerModeLabel(kControllerModeCompat), nivoControllerModeLabel(kControllerModePsUsb)]];
    popController.target = self;
    popController.action = @selector(onControllerModeChanged:);
    popController.accessibilityLabel = @"Controller";
    [popController.widthAnchor constraintEqualToConstant:160].active = YES;
    [popController selectItemAtIndex:[nivoControllerMode(cfg) isEqualToString:kControllerModePsUsb] ? 1 : 0];
    if (!connectedControllers) connectedControllers = nivoConnectedControllers();
    capController = nuiCaption(nivoControllerCaption(nivoControllerMode(cfg), nivoActiveControllerMode(), NO, nil, connectedControllers));
    popController.accessibilityHelp = capController.stringValue;
    btnControllerRestart = [NSButton buttonWithTitle:@"Close Steam & Apply" target:self action:@selector(onRestartWineForController:)];
    btnControllerRestart.hidden = YES;
    NSStackView *ctrlCol = nuiStack(NSUserInterfaceLayoutOrientationVertical, 6, @[popController, btnControllerRestart]);
    ctrlCol.alignment = NSLayoutAttributeTrailing;
    [ctrlCol setContentHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationVertical];
    NSView *ctrlRow = [self rowTitle:@"Controller" caption:capController control:ctrlCol];
    [ctrlRow setContentHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationVertical];
    ctrlCol.accessibilityHelp = nil;
    addonList = nuiStack(NSUserInterfaceLayoutOrientationVertical, 0, @[]);
    steamLibsBox = nuiStack(NSUserInterfaceLayoutOrientationVertical, 0, @[]);

    NSView *updatesCard = [self groupWithRows:@[
      [self rowTitle:[NSString stringWithFormat:@"NivoVK %@", kNivoVKVersion] caption:capUpdate control:btnUpdate],
      [self rowTitle:@"Check for updates daily" caption:nuiCaption(@"Asks GitHub for the newest version and the list of how games run. Sends nothing about you.") control:swAutoUpdate],
    ]];
    NSView *controllerCard = [self groupWithRows:@[ctrlRow]];
    NSView *steamCard = [self groupWithRows:@[
      [self rowTitle:@"Steam" caption:nuiCaption(@"If Steam's window stays black or Steam won't start. Keeps your games and their settings.")
             control:[NSButton buttonWithTitle:@"Reinstall…" target:self action:@selector(onReinstallSteam:)]],
      [self rowTitle:@"Share Steam's browser files (experimental)"
             caption:nuiCaption(nivoCanShareImages()
               ? @"Steam uses about 1.3 GB less memory, and about 700 MB more on the disk. For all Steam games, from the next time you press Play. Turn it off if Steam or a game doesn't start."
               : @"Steam would use less memory. Not available with the installed version of Wine.")
             control:swShareImages],
    ]];

    NSView *(^scrollWrap)(NSStackView *) = ^NSView *(NSStackView *stack) {
      NivoFlippedView *doc = [[NivoFlippedView alloc] init];
      doc.translatesAutoresizingMaskIntoConstraints = NO;
      [doc addSubview:stack];
      NSScrollView *sc = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, kSettingsTabWidth, kSettingsTabHeight)];
      sc.documentView = doc;
      sc.drawsBackground = NO;
      sc.hasVerticalScroller = YES;
      sc.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
      [NSLayoutConstraint activateConstraints:@[
        [doc.leadingAnchor constraintEqualToAnchor:sc.contentView.leadingAnchor],
        [doc.trailingAnchor constraintEqualToAnchor:sc.contentView.trailingAnchor],
        [doc.topAnchor constraintEqualToAnchor:sc.contentView.topAnchor],
        [stack.topAnchor constraintEqualToAnchor:doc.topAnchor constant:14],
        [stack.bottomAnchor constraintEqualToAnchor:doc.bottomAnchor constant:-18],
        [stack.leadingAnchor constraintEqualToAnchor:doc.leadingAnchor constant:18],
        [stack.trailingAnchor constraintEqualToAnchor:doc.trailingAnchor constant:-18],
      ]];
      return sc;
    };

    NSStackView *genStack = nuiStack(NSUserInterfaceLayoutOrientationVertical, 8, @[
      nuiLabel(@"Updates", 13, NSFontWeightSemibold, nil), updatesCard,
      nuiLabel(@"Controller", 13, NSFontWeightSemibold, nil), controllerCard,
      nuiLabel(@"Steam & Libraries", 13, NSFontWeightSemibold, nil), steamCard, steamLibsBox,
    ]);
    [genStack setCustomSpacing:16 afterView:updatesCard];
    [genStack setCustomSpacing:16 afterView:controllerCard];
    [updatesCard.widthAnchor constraintEqualToAnchor:genStack.widthAnchor].active = YES;
    [controllerCard.widthAnchor constraintEqualToAnchor:genStack.widthAnchor].active = YES;
    [steamCard.widthAnchor constraintEqualToAnchor:genStack.widthAnchor].active = YES;
    [steamLibsBox.widthAnchor constraintEqualToAnchor:genStack.widthAnchor].active = YES;

    NSStackView *addStack = nuiStack(NSUserInterfaceLayoutOrientationVertical, 8, @[
      nuiLabel(@"Optional Add-ons", 13, NSFontWeightSemibold, nil), addonList,
    ]);
    [addonList.widthAnchor constraintEqualToAnchor:addStack.widthAnchor].active = YES;

    storageCtrl = [[NivoStorageTabController alloc] init];
    storageCtrl.hostWindow = settingsWin;
    __weak NivoLauncherApp *weakSelf = self;
    storageCtrl.onOpenLogs = ^{ [weakSelf openSettingsTab:3]; };
    storageCtrl.onManageBottles = ^{ [weakSelf onBottles:nil]; };
    storageCtrl.onChoosePrefixLocation = ^(NSWindow *sw) { [weakSelf choosePrefixLocationInWindow:sw]; };
    storageCtrl.onResetPrefixLocation = ^(NSWindow *sw) { [weakSelf resetPrefixLocationInWindow:sw]; };

    logsCtrl = [[NivoLogsTabController alloc] init];
    logsCtrl.hostWindow = settingsWin;
    logsCtrl.onWatchChanged = ^{ [weakSelf refreshLogsToolbarItem]; };
    logsCtrl.selectedExeProvider = ^NSString *{
      NSDictionary *g = [weakSelf selectedGame];
      if (!g) return nil;
      if ([g[@"exe"] length]) return g[@"exe"];
      return [g[@"dir"] length] ? nivoFindMainExeInDir(g[@"dir"]) : nil;
    };

    segSettingsTabs = [NSSegmentedControl segmentedControlWithLabels:@[@"General", @"Add-ons", @"Storage", @"Logs"]
                                                        trackingMode:NSSegmentSwitchTrackingSelectOne
                                                              target:self action:@selector(onSettingsTabChanged:)];
    segSettingsTabs.translatesAutoresizingMaskIntoConstraints = NO;

    settingsTabs = [[NSTabView alloc] init];
    settingsTabs.tabViewType = NSNoTabsNoBorder;
    settingsTabs.translatesAutoresizingMaskIntoConstraints = NO;
    NSArray<NSArray *> *defs = @[
      @[@"general", @"General", scrollWrap(genStack)],
      @[@"addons",  @"Add-ons", scrollWrap(addStack)],
      @[@"storage", @"Storage", [storageCtrl buildView]],
      @[@"logs",    @"Logs",    [logsCtrl buildView]],
    ];
    for (NSArray *d in defs) {
      NSTabViewItem *item = [[NSTabViewItem alloc] initWithIdentifier:d[0]];
      item.label = d[1];
      item.view = d[2];
      [settingsTabs addTabViewItem:item];
    }

    NSBox *tabSep = [[NSBox alloc] init];
    tabSep.boxType = NSBoxSeparator;
    tabSep.translatesAutoresizingMaskIntoConstraints = NO;

    NSView *v = settingsWin.contentView;
    [v addSubview:segSettingsTabs];
    [v addSubview:tabSep];
    [v addSubview:settingsTabs];
    [NSLayoutConstraint activateConstraints:@[
      [segSettingsTabs.topAnchor constraintEqualToAnchor:v.topAnchor constant:12],
      [segSettingsTabs.centerXAnchor constraintEqualToAnchor:v.centerXAnchor],
      [tabSep.topAnchor constraintEqualToAnchor:segSettingsTabs.bottomAnchor constant:10],
      [tabSep.leadingAnchor constraintEqualToAnchor:v.leadingAnchor],
      [tabSep.trailingAnchor constraintEqualToAnchor:v.trailingAnchor],
      [settingsTabs.topAnchor constraintEqualToAnchor:tabSep.bottomAnchor],
      [settingsTabs.leadingAnchor constraintEqualToAnchor:v.leadingAnchor],
      [settingsTabs.trailingAnchor constraintEqualToAnchor:v.trailingAnchor],
      [settingsTabs.bottomAnchor constraintEqualToAnchor:v.bottomAnchor],
    ]];
    [self refreshAddons];
    [self refreshUpdateRow];
    [self refreshSteamLibsBox];
    [settingsWin center];
  }
  if (tabIndex >= 0 && tabIndex < settingsTabs.numberOfTabViewItems) {
    [settingsTabs selectTabViewItemAtIndex:tabIndex];
    segSettingsTabs.selectedSegment = tabIndex;
  }
  [self refreshUpdateRow];
  [self refreshControllerRow];
  [self refreshSteamLibsBox];
  [storageCtrl refresh];
  [logsCtrl refresh];
  [settingsWin makeKeyAndOrderFront:nil];
}

- (void)onSettingsTabChanged:(NSSegmentedControl *)sender {
  NSInteger idx = sender.selectedSegment;
  if (idx >= 0 && idx < settingsTabs.numberOfTabViewItems) {
    [settingsTabs selectTabViewItemAtIndex:idx];
    if (idx == 2) [storageCtrl refresh];
    else if (idx == 3) [logsCtrl refresh];
  }
}

- (void)onSettings:(id)sender { (void)sender; [self openSettingsTab:0]; }
- (void)onOpenLogs:(id)sender { (void)sender; [self openSettingsTab:3]; }

// ---- Menus and toolbar ----------------------------------------------------------------------

- (void)buildMenus {
  NSMenu *bar = [[NSMenu alloc] init];
  const NSEventModifierFlags cmd = NSEventModifierFlagCommand, shift = NSEventModifierFlagShift, opt = NSEventModifierFlagOption;
  NSMenu *m = nuiSubmenu(bar, @"NivoVK");
  nuiItem(m, @"About NivoVK", @selector(onAbout:), nil, 0, self);
  nuiItem(m, @"Check for Updates…", @selector(onCheckUpdates:), nil, 0, self);
  [m addItem:NSMenuItem.separatorItem];
  nuiItem(m, @"Settings…", @selector(onSettings:), @",", cmd, self);
  [m addItem:NSMenuItem.separatorItem];
  nuiAddHideItems(m);
  [m addItem:NSMenuItem.separatorItem];
  nuiItem(m, @"Quit NivoVK", @selector(terminate:), @"q", cmd, NSApp);

  m = nuiSubmenu(bar, @"File");
  nuiItem(m, @"Add Game…", @selector(onAddGame:), @"n", cmd, self);
  nuiItem(m, @"Run Installer…", @selector(onRunInstaller:), nil, 0, self);
  nuiItem(m, @"Get Epic Games…", @selector(onGetEpic:), nil, 0, self);
  nuiItem(m, @"Get GOG Galaxy…", @selector(onGetGog:), nil, 0, self);
  nuiItem(m, @"Get Battle.net…", @selector(onGetBattleNet:), nil, 0, self);
  nuiItem(m, @"Import from CrossOver…", @selector(onImportGame:), @"i", cmd | shift, self);
  nuiItem(m, @"Add External Steam Library…", @selector(onAddSteamLibrary:), nil, 0, self);
  nuiItem(m, @"Play from Folder (No Copy)…", @selector(onPlayFromFolder:), nil, 0, self);
  nuiItem(m, @"Refresh Games", @selector(onRefresh:), @"r", cmd, self);
  [m addItem:NSMenuItem.separatorItem];
  nuiItem(m, @"Close Window", @selector(performClose:), @"w", cmd, nil);

  nuiAddEditMenu(bar);

  m = nuiSubmenu(bar, @"Game");
  nuiItem(m, @"Play", @selector(onPlayGame:), @"\r", cmd, self);
  nuiItem(m, @"Show Game in Finder", @selector(onShowGameFiles:), nil, 0, self);
  nuiItem(m, @"Remove from NivoVK…", @selector(onRemoveGame:), nil, 0, self);
  [m addItem:NSMenuItem.separatorItem];
  nuiItem(m, @"Bottles…", @selector(onBottles:), @"b", cmd, self);
  nuiItem(m, @"Open Control Panel", @selector(onOpenPanel:), @"p", cmd | opt, self);
  nuiItem(m, @"Open Steam", @selector(onLaunchSteam:), @"s", cmd | opt, self);
  [m addItem:NSMenuItem.separatorItem];
  nuiItem(m, @"Force Quit Steam and Games…", @selector(onQuitWine:), @".", cmd, self);

  m = nuiSubmenu(bar, @"Window");
  nuiItem(m, @"Logs & Diagnostics", @selector(onOpenLogs:), @"l", cmd, self);
  [m addItem:NSMenuItem.separatorItem];
  nuiItem(m, @"Minimize", @selector(performMiniaturize:), @"m", cmd, nil);
  nuiItem(m, @"Zoom", @selector(performZoom:), nil, 0, nil);
  NSApp.windowsMenu = m;

  m = nuiSubmenu(bar, @"Help");
  nuiItem(m, @"NivoVK Guide", @selector(openWeb:), nil, 0, self).representedObject = @"https://github.com/nivogli/nivovk#readme";
  nuiItem(m, @"Report a Problem…", @selector(onReport:), nil, 0, self);
  nuiItem(m, @"Support NivoVK on Ko-fi", @selector(openWeb:), nil, 0, self).representedObject = @"https://ko-fi.com/nivogli";
  NSApp.helpMenu = m;
  NSApp.mainMenu = bar;
}

- (BOOL)canDo:(SEL)a {
  BOOL busy = gettingWine || launching || stopping || askingStop || restartingController;
  if (a == @selector(onImportGame:)) return !importing && !scanningCrossOver && nivoSteamInstalled();   // the copy goes into Steam's folder
  if (a == @selector(onRunInstaller:) || a == @selector(onGetEpic:) || a == @selector(onGetGog:) || a == @selector(onGetBattleNet:)) return !busy && !installing && !updating && nivoFindWine() != nil;
  if (a == @selector(onRemoveGame:)) return nivoIsCustomGame(cfg, [self selectedAppId]);
  if (a == @selector(onPlayGame:)) return btnPlay.enabled;
  if (a == @selector(onLaunchSteam:) || a == @selector(onQuitWine:)) return !busy;
  if (a == @selector(onShowGameFiles:)) return [self selectedGame] != nil;
  if (a == @selector(onCheckUpdates:)) return !checkingUpdates && !updating && !restartNeeded && !gettingWine;
  return YES;
}
- (BOOL)validateMenuItem:(NSMenuItem *)i {
  if (i.action == @selector(onShowGameFiles:)) return [self gameFor:i] != nil;
  if (i.action == @selector(onRemoveGame:)) return nivoIsCustomGame(cfg, [self gameFor:i][@"appid"]);
  return [self canDo:i.action];
}
- (BOOL)validateToolbarItem:(NSToolbarItem *)i { return [self canDo:i.action]; }

- (NSArray *)toolbarDefaultItemIdentifiers:(NSToolbar *)t {
  (void)t;
  return @[NSToolbarFlexibleSpaceItemIdentifier, NSToolbarToggleSidebarItemIdentifier, NSToolbarSidebarTrackingSeparatorItemIdentifier,
           NSToolbarFlexibleSpaceItemIdentifier, kTbSteam, kTbPanel, kTbBottles, kTbLogs, kTbSettings, kTbStop, kTbSupport];
}
- (NSArray *)toolbarAllowedItemIdentifiers:(NSToolbar *)t { return [self toolbarDefaultItemIdentifiers:t]; }

- (NSToolbarItem *)toolbar:(NSToolbar *)t itemForItemIdentifier:(NSToolbarItemIdentifier)k willBeInsertedIntoToolbar:(BOOL)f {
  (void)t; (void)f;
  NSToolbarItem *i = [[NSToolbarItem alloc] initWithItemIdentifier:k];
  i.bordered = YES;
  i.target = self;
  if ([k isEqualToString:kTbSteam]) {
    i.label = i.title = nivoSteamInstalled() ? @"Open Steam" : @"Install Steam";
    i.toolTip = @"Open Steam to download, update or sign in";
    i.action = @selector(onLaunchSteam:);
  } else if ([k isEqualToString:kTbPanel]) {
    i.label = i.title = @"Control Panel";
    i.toolTip = @"Open the control panel for upscaling, frame generation and colour";
    i.action = @selector(onOpenPanel:);
  } else if ([k isEqualToString:kTbBottles]) {
    i.label = @"Bottles";
    i.image = nuiSymbol(@"waterbottle", @"Bottles");
    i.toolTip = @"Bottles: separate Windows folders, each with its own stores and games";
    i.action = @selector(onBottles:);
  } else if ([k isEqualToString:kTbLogs]) {
    BOOL armed = nivoIsWatchArmed(nivoSupportDir());
    i.label = i.title = armed ? @"Watching" : @"Logs";
    i.image = nuiSymbol(armed ? @"eye.fill" : @"doc.text.magnifyingglass", i.label);
    i.toolTip = @"Logs, Watch next game, and executable checker";
    i.action = @selector(onOpenLogs:);
  } else if ([k isEqualToString:kTbSettings]) {
    i.label = @"Settings";
    i.image = nuiSymbol(@"gearshape", @"Settings");
    i.toolTip = @"NivoVK settings: add-ons, controller, Steam and updates";
    i.action = @selector(onSettings:);
  } else if ([k isEqualToString:kTbSupport]) {
    i.label = @"Support";
    i.image = nuiSymbol(@"heart", @"Support NivoVK on Ko-fi");
    i.toolTip = @"Support NivoVK on Ko-fi";
    i.action = @selector(onSupport:);
  } else {
    i.label = @"Force Quit";
    i.image = nuiSymbol(@"xmark.octagon", @"Force quit Steam and games");
    i.toolTip = @"Force quit Steam and all games. Unsaved game progress is lost.";
    i.action = @selector(onQuitWine:);
  }
  return i;
}

// ---- Window ---------------------------------------------------------------------------------

- (NSViewController *)sidebar {
  tblGames = [[NSTableView alloc] init];
  tblGames.style = NSTableViewStyleSourceList;
  tblGames.headerView = nil;
  tblGames.rowHeight = 32;
  tblGames.allowsEmptySelection = YES;
  NSTableColumn *col = [[NSTableColumn alloc] initWithIdentifier:@"name"];
  [tblGames addTableColumn:col];
  tblGames.columnAutoresizingStyle = NSTableViewFirstColumnOnlyAutoresizingStyle;
  tblGames.dataSource = self;
  tblGames.delegate = self;
  tblGames.target = self;
  tblGames.doubleAction = @selector(onRowDoubleClick:);
  tblGames.accessibilityLabel = @"Games";
  NSMenu *ctx = [[NSMenu alloc] init];
  nuiItem(ctx, @"Show Game in Finder", @selector(onShowGameFiles:), nil, 0, self);
  nuiItem(ctx, @"Report a Problem…", @selector(onReport:), nil, 0, self);
  nuiItem(ctx, @"Remove from NivoVK…", @selector(onRemoveGame:), nil, 0, self);
  tblGames.menu = ctx;
  NSScrollView *sc = [[NSScrollView alloc] init];
  sc.documentView = tblGames;
  sc.hasVerticalScroller = YES;
  sc.drawsBackground = NO;
  sc.translatesAutoresizingMaskIntoConstraints = NO;
  NSButton *sup = [NSButton buttonWithTitle:@"Support \u2615" target:self action:@selector(onSupport:)];
  sup.bordered = NO;
  sup.font = [NSFont systemFontOfSize:12];
  sup.contentTintColor = NSColor.secondaryLabelColor;
  sup.toolTip = @"Support NivoVK on Ko-fi";
  sup.translatesAutoresizingMaskIntoConstraints = NO;
  btnAdd = [NSButton buttonWithTitle:@"Add…" image:nuiSymbol(@"plus", nil) target:self action:@selector(onAddMenu:)];
  btnAdd.imagePosition = NSImageLeading;
  btnAdd.bordered = NO;
  btnAdd.font = sup.font;
  btnAdd.toolTip = @"Add a game that doesn't use Steam, or import one from CrossOver";
  btnAdd.accessibilityLabel = @"Add a game";
  btnAdd.translatesAutoresizingMaskIntoConstraints = NO;
  NSView *root = [[NSView alloc] init];
  [root addSubview:sc];
  [root addSubview:sup];
  [root addSubview:btnAdd];
  [NSLayoutConstraint activateConstraints:@[
    [sc.topAnchor constraintEqualToAnchor:root.topAnchor],
    [sc.leadingAnchor constraintEqualToAnchor:root.leadingAnchor],
    [sc.trailingAnchor constraintEqualToAnchor:root.trailingAnchor],
    [sc.bottomAnchor constraintEqualToAnchor:sup.topAnchor constant:-6],
    [sup.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:14],
    [sup.bottomAnchor constraintEqualToAnchor:root.bottomAnchor constant:-12],
    [btnAdd.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-14],
    [btnAdd.centerYAnchor constraintEqualToAnchor:sup.centerYAnchor],
    [btnAdd.leadingAnchor constraintGreaterThanOrEqualToAnchor:sup.trailingAnchor constant:8],
  ]];
  NSViewController *vc = [[NSViewController alloc] init];
  vc.view = root;
  return vc;
}

- (NSViewController *)detail {
  NSView *root = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 620, 620)];

  // Header: artwork, name, state, Play
  art = [[NivoArtView alloc] initWithFrame:NSZeroRect];
  [art setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
  lbGame = nuiLabel(@"", 22, NSFontWeightBold, nil);
  lbGame.lineBreakMode = NSLineBreakByTruncatingTail;
  [lbGame setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
  lbStatus = nuiLabel(@"", 12, NSFontWeightRegular, NSColor.secondaryLabelColor);
  lbStatus.lineBreakMode = NSLineBreakByTruncatingTail;
  [lbStatus setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
  spin = [[NSProgressIndicator alloc] init];
  spin.style = NSProgressIndicatorStyleSpinning;
  spin.controlSize = NSControlSizeSmall;
  spin.translatesAutoresizingMaskIntoConstraints = NO;
  btnReport = [self linkTitle:@"Report…" url:nil];
  btnReport.action = @selector(onReport:);
  btnReport.image = nil;
  btnReport.toolTip = @"Save a report about this and open a GitHub issue";
  lbRating = nuiLabel(@"", 11, NSFontWeightRegular, NSColor.secondaryLabelColor);
  lbRating.lineBreakMode = NSLineBreakByTruncatingTail;
  [lbRating setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
  lbLast = nuiCaption(@"");
  lbAntiCheat = [NSTextField wrappingLabelWithString:@""];
  lbAntiCheat.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
  lbAntiCheat.textColor = NSColor.systemOrangeColor;
  lbAntiCheat.translatesAutoresizingMaskIntoConstraints = NO;
  [lbAntiCheat setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
  lbAntiCheat.hidden = YES;
  btnRatings = [self linkTitle:@"See ratings" url:kCompatPageUrl];
  btnRate = [self linkTitle:@"Rate…" url:nil];
  btnRate.action = @selector(onRate:);
  btnRate.image = nil;
  btnRate.toolTip = @"Tell others how this game runs on your Mac";
  ratingRow = nuiStack(NSUserInterfaceLayoutOrientationHorizontal, 6, @[lbRating, btnRatings, btnRate]);
  btnPlay = [NSButton buttonWithTitle:@"Play" target:self action:@selector(onPlayGame:)];
  btnPlay.image = nuiSymbol(@"play.fill", nil);
  btnPlay.imagePosition = NSImageLeading;
  btnPlay.controlSize = NSControlSizeLarge;
  btnPlay.keyEquivalent = @"\r";
  btnPlay.translatesAutoresizingMaskIntoConstraints = NO;
  NSView *gap = [[NSView alloc] init];
  [gap setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
  NSStackView *names = nuiStack(NSUserInterfaceLayoutOrientationVertical, 2,
    @[lbGame, nuiStack(NSUserInterfaceLayoutOrientationHorizontal, 6, @[spin, lbStatus, btnReport]), lbAntiCheat, ratingRow, lbLast]);
  NSStackView *head = nuiStack(NSUserInterfaceLayoutOrientationHorizontal, 12, @[names, gap, btnPlay]);

  // Display
  segHud = [NSSegmentedControl segmentedControlWithLabels:@[@"Off", @"FPS", @"Full"] trackingMode:NSSegmentSwitchTrackingSelectOne
                                                   target:self action:@selector(onOptionChanged:)];
  swRetina = [self makeSwitch];
  swHdr = [self makeSwitch];
  swVirtualDesktop = [self makeSwitch];
  popRes = [self makePopup:@[@"1280×720", @"1600×900", @"1920×1080", @"2560×1440"]];
  capHdr = nuiCaption(@"");
  rowHdr = [self rowTitle:@"HDR" caption:capHdr control:swHdr];
  rowVDesk = [self rowTitle:@"Run in a virtual desktop" caption:nuiCaption(@"Runs the game inside a Wine desktop window instead of taking over the screen.") control:swVirtualDesktop];
  rowRes = [self rowTitle:@"Window size" caption:nuiCaption(@"Size of the virtual desktop window.") control:popRes];
  gDisplay = [self groupWithRows:@[
    [self rowTitle:@"Full Retina resolution" caption:nuiCaption(@"Lets the game use every pixel. Turn it off for more speed.") control:swRetina],
    rowHdr,
    rowVDesk,
    rowRes,
    [self rowTitle:@"Performance overlay" caption:nuiCaption(@"Shift-F9 shows or hides it while you play.") control:segHud],
  ]];

  // Performance
  swDlss = [self makeSwitch];
  swMako = [self makeSwitch];
  swRt = [self makeSwitch];
  capRt = nuiCaption(@"");
  btnGetMako = [NSButton buttonWithTitle:@"Get…" target:self action:@selector(onGetMako:)];
  capDlss = nuiCaption(@"Answers DLSS and XeSS with MetalFX or FSR 4 (turn off for anti-cheat).");
  capMako = nuiCaption(@"Optional add-on for 2× or 4× frame generation. NivoFG and MetalFX 2× are always available in the control panel.");
  swMemGuard = [self makeSwitch];
  swMemGuard.accessibilityLabel = @"Memory Guard";
  popMemGuard = [self makePopup:@[@"No cap (trim only)", @"Auto (8–16 GB Macs)", @"6 GB", @"8 GB", @"10 GB", @"12 GB", @"16 GB"]];
  popMemGuard.accessibilityLabel = @"VRAM limit";
  popSpatial = [self makePopup:@[@"Off", @"MetalFX Spatial", @"Sharp (CAS)"]];
  popSpatial.accessibilityLabel = @"Spatial scaling";
  capMemGuard = nuiCaption(@"");
  capSpatial = nuiCaption(@"");
  rowDlss = [self rowTitle:@"Upscaler hook (DLSS / XeSS)" caption:capDlss control:swDlss];
  rowSpatial = [self rowTitle:@"Spatial scaling" caption:capSpatial control:popSpatial];
  rowMako = [self rowTitle:@"MAKO frame generation" caption:capMako
                  control:nuiStack(NSUserInterfaceLayoutOrientationHorizontal, 0, @[swMako, btnGetMako])];
  rowRt = [self rowTitle:@"Ray tracing" caption:capRt control:swRt];
  rowMemGuard = [self rowTitle:@"Memory Guard" caption:nuiCaption(@"Trims idle caches and lowers VRAM budget under macOS memory pressure. Turn on if a game runs out of memory.") control:swMemGuard];
  rowMemLimit = [self rowTitle:@"VRAM limit" caption:capMemGuard control:popMemGuard];
  gPerf = [self groupWithRows:@[rowDlss, rowSpatial, rowMako, rowRt, rowMemGuard, rowMemLimit]];
  swMako.accessibilityLabel = @"MAKO frame generation";

  // Engine & Compatibility (always-visible essentials)
  popGfx = [self makePopup:@[@"Vulkan / DX 11 & 12", @"D3DMetal 4 (DX12)", @"Legacy (WineD3D)", @"Fallback (Stock Vulkan)"]];
  popNextGfx = [self makePopup:@[@"Normal (use saved)", @"Vulkan / DX 11 & 12", @"D3DMetal 4 (DX12)", @"Legacy (WineD3D)", @"Fallback (Stock Vulkan)"]];
  capNextGfx = nuiCaption(@"");
  popCompiler = [self makePopup:@[@"Standard (MSL)", @"Fast (AIR)"]];
  NSMutableArray<NSString *> *driverItems = [NSMutableArray arrayWithObject:[NSString stringWithFormat:@"Newest (%@)", kNivoVKVersion]];
  [driverItems addObjectsFromArray:nivoOtherDrivers()];
  popDriver = [self makePopup:driverItems];
  popDriver.accessibilityLabel = @"Driver version";
  capDriver = nuiCaption(@"");
  popCpu = [self makePopup:@[@"FEX", @"CrossArch"]];
  popWinVer = [self makePopup:@[@"Default (Win 10)", @"Windows 11", @"Windows 10", @"Windows 8.1", @"Windows 7", @"Windows XP"]];
  popCores = [self makePopup:@[@"All", @"1", @"2", @"4", @"6", @"8", @"12", @"16"]];
  capGfx = nuiCaption(@"");
  swMetal3 = [self makeSwitch];
  swDirect = [self makeSwitch];
  capMetal3 = nuiCaption(@"");
  capCompiler = nuiCaption(@"");
  capCpu = nuiCaption(@"");
  capDirect = nuiCaption(@"");
  tfArgs = [[NSTextField alloc] init];
  tfArgs.placeholderString = @"-vulkan";
  tfArgs.delegate = self;
  [tfArgs.widthAnchor constraintEqualToConstant:190].active = YES;
  lbArgsNote = nuiLabel(@"Set in Epic", 13, NSFontWeightRegular, NSColor.secondaryLabelColor);
  lbArgsNote.hidden = YES;
  tfDllOverrides = [[NSTextField alloc] init];
  tfDllOverrides.placeholderString = @"winhttp=n,b";
  tfDllOverrides.delegate = self;
  [tfDllOverrides.widthAnchor constraintEqualToConstant:190].active = YES;
  rowDllOverrides = [self rowTitle:@"DLL overrides" caption:nuiCaption(@"Semicolon-separated Wine overrides (e.g. winhttp=n,b for BepInEx mods).") control:tfDllOverrides];
  rowMetal3 = [self rowTitle:@"Metal 3 for D3DMetal" caption:capMetal3 control:swMetal3];
  rowCompiler = [self rowTitle:@"Shader compiler" caption:capCompiler control:popCompiler];
  rowDriver = [self rowTitle:@"Driver version" caption:capDriver control:popDriver];
  rowDirect = [self rowTitle:@"Direct launch (skip launcher)" caption:capDirect control:swDirect];
  rowNextGfx = [self rowTitle:@"Only for the next game" caption:capNextGfx control:popNextGfx];
  gCompat = [self groupWithRows:@[
    [self rowTitle:@"Graphics" caption:capGfx control:popGfx],
    rowCompiler,
    [self rowTitle:@"Processor translation" caption:capCpu control:popCpu],
    rowDirect,
    [self rowTitle:@"Launch arguments" caption:nil control:nuiStack(NSUserInterfaceLayoutOrientationHorizontal, 0, @[tfArgs, lbArgsNote])],
    rowDllOverrides,
  ]];

  // Advanced & Troubleshooting (collapsed by default; shows "Set here: N" badge when non-default)
  btnAdvToggle = [NSButton buttonWithTitle:@"Advanced & Troubleshooting" image:nuiSymbol(@"chevron.right", nil)
                                    target:self action:@selector(onToggleAdvanced:)];
  btnAdvToggle.imagePosition = NSImageLeading;
  btnAdvToggle.bordered = NO;
  btnAdvToggle.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
  lbAdvBadge = nuiLabel(@"", 11, NSFontWeightMedium, NSColor.controlAccentColor);
  lbAdvBadge.hidden = YES;
  NSView *advGap = [[NSView alloc] init];
  [advGap setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
  secAdvRow = nuiStack(NSUserInterfaceLayoutOrientationHorizontal, 8, @[btnAdvToggle, advGap, lbAdvBadge]);
  gAdv = [self groupWithRows:@[
    rowNextGfx,
    rowMetal3,
    rowDriver,
    [self rowTitle:@"Windows version" caption:nuiCaption(@"Per-game Wine version for older titles that reject Windows 10/11.") control:popWinVer],
    [self rowTitle:@"Processor cores" caption:nuiCaption(@"Limits visible CPU cores for older games that crash on high core counts.") control:popCores],
  ]];
  gAdv.hidden = YES;

  // Steam Optimizations (collapsed by default, only for games that start through Steam)
  swSteamBackground = [self makeSwitch];
  swSteamOverlay = [self makeSwitch];
  btnSteamToggle = [NSButton buttonWithTitle:@"Steam Optimizations" image:nuiSymbol(@"chevron.right", nil)
                                      target:self action:@selector(onToggleSteam:)];
  btnSteamToggle.imagePosition = NSImageLeading;
  btnSteamToggle.bordered = NO;
  btnSteamToggle.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
  lbSteamBadge = nuiLabel(@"", 11, NSFontWeightMedium, NSColor.controlAccentColor);
  lbSteamBadge.hidden = YES;
  NSView *steamGap = [[NSView alloc] init];
  [steamGap setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
  secSteamRow = nuiStack(NSUserInterfaceLayoutOrientationHorizontal, 8, @[btnSteamToggle, steamGap, lbSteamBadge]);
  gSteam = [self groupWithRows:@[
    [self rowTitle:@"Start Steam in the background" caption:nuiCaption(@"Play keeps Steam's own window closed. Uses about 250 MB less memory.") control:swSteamBackground],
    [self rowTitle:@"Steam overlay" caption:nuiCaption(@"Off uses about 350 MB less memory, but Shift-Tab, friends and chat don't work in this game. After a change, Play restarts Steam if it's open.") control:swSteamOverlay],
  ]];
  gSteam.hidden = YES;

  // Suggestion card (lists all applicable suggestions stacked vertically)
  tipBox = [[NSBox alloc] init];
  tipBox.boxType = NSBoxCustom;
  tipBox.titlePosition = NSNoTitle;
  tipBox.cornerRadius = 10;
  tipBox.borderWidth = 0;
  tipBox.fillColor = NSColor.quaternarySystemFillColor;
  tipBox.contentViewMargins = NSZeroSize;
  tipBox.translatesAutoresizingMaskIntoConstraints = NO;
  tipBox.hidden = YES;
  lbTipHead = nuiLabel(@"Suggestion", 11, NSFontWeightSemibold, NSColor.secondaryLabelColor);
  lbTip = nuiLabel(@"", 12, NSFontWeightRegular, nil);
  tipRows = nuiStack(NSUserInterfaceLayoutOrientationVertical, 8, @[lbTipHead]);
  [tipBox.contentView addSubview:tipRows];
  [NSLayoutConstraint activateConstraints:@[
    [tipRows.leadingAnchor constraintEqualToAnchor:tipBox.contentView.leadingAnchor constant:12],
    [tipRows.trailingAnchor constraintEqualToAnchor:tipBox.contentView.trailingAnchor constant:-12],
    [tipRows.topAnchor constraintEqualToAnchor:tipBox.contentView.topAnchor constant:10],
    [tipRows.bottomAnchor constraintEqualToAnchor:tipBox.contentView.bottomAnchor constant:-10],
  ]];

  secPerf = nuiLabel(@"Performance", 13, NSFontWeightSemibold, nil);
  secCompat = nuiLabel(@"Engine & Compatibility", 13, NSFontWeightSemibold, nil);
  secStore = nuiLabel(@"Store", 13, NSFontWeightSemibold, nil);
  NSButton *btnReinstStore = [NSButton buttonWithTitle:@"Reinstall…" target:self action:@selector(onReinstallStore:)];
  NSButton *btnUninstStore = [NSButton buttonWithTitle:@"Uninstall…" target:self action:@selector(onUninstallStore:)];
  gStore = [self groupWithRows:@[
    [self rowTitle:@"Reinstall" caption:nuiCaption(@"Downloads the newest installer and repairs this store app. Your games stay untouched.") control:btnReinstStore],
    [self rowTitle:@"Uninstall" caption:nuiCaption(@"Removes this store app from NivoVK. You can choose whether to keep or delete its games.") control:btnUninstStore],
  ]];
  secStore.hidden = gStore.hidden = YES;
  NSStackView *s = nuiStack(NSUserInterfaceLayoutOrientationVertical, 8, @[
    art, head, tipBox,
    nuiLabel(@"Display", 13, NSFontWeightSemibold, nil), gDisplay,
    secStore, gStore,
    secPerf, gPerf,
    secCompat, gCompat,
    secAdvRow, gAdv,
    secSteamRow, gSteam,
  ]);
  [s setCustomSpacing:16 afterView:art];
  [s setCustomSpacing:16 afterView:head];
  [s setCustomSpacing:16 afterView:tipBox];
  [s setCustomSpacing:20 afterView:gDisplay];
  [s setCustomSpacing:20 afterView:gPerf];
  [s setCustomSpacing:20 afterView:gCompat];

  NivoFlippedView *doc = [[NivoFlippedView alloc] init];
  doc.translatesAutoresizingMaskIntoConstraints = NO;
  [doc addSubview:s];
  NSScrollView *sc = [[NSScrollView alloc] init];
  sc.translatesAutoresizingMaskIntoConstraints = NO;
  sc.drawsBackground = NO;
  sc.hasVerticalScroller = YES;
  sc.documentView = doc;
  detailPane = sc;
  [root addSubview:sc];

  // No games yet
  NSImageView *icon = [NSImageView imageViewWithImage:nuiSymbol(@"gamecontroller", nil)];
  icon.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:48 weight:NSFontWeightLight];
  icon.contentTintColor = NSColor.tertiaryLabelColor;
  lbEmptyTitle = nuiLabel(@"", 20, NSFontWeightSemibold, nil);
  lbEmptyText = nuiCaption(@"");
  lbEmptyText.font = [NSFont systemFontOfSize:13];
  lbEmptyText.alignment = NSTextAlignmentCenter;
  btnEmpty = [NSButton buttonWithTitle:@"" target:self action:@selector(onLaunchSteam:)];
  btnEmptyImport = [NSButton buttonWithTitle:@"Import from CrossOver…" target:self action:@selector(onImportGame:)];
  btnEmptyAdd = [NSButton buttonWithTitle:@"Add Game…" target:self action:@selector(onAddGame:)];
  btnEmpty.controlSize = btnEmptyImport.controlSize = btnEmptyAdd.controlSize = NSControlSizeLarge;
  setupList = nuiStack(NSUserInterfaceLayoutOrientationVertical, 0, @[]);
  NSStackView *buttons = nuiStack(NSUserInterfaceLayoutOrientationHorizontal, 10, @[btnEmpty, btnEmptyImport, btnEmptyAdd]);
  [buttons setHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];   // centred, not stretched
  NSStackView *e = nuiStack(NSUserInterfaceLayoutOrientationVertical, 10, @[icon, lbEmptyTitle, lbEmptyText, setupList, buttons]);
  e.alignment = NSLayoutAttributeCenterX;
  [e setCustomSpacing:18 afterView:setupList];
  [e setCustomSpacing:18 afterView:lbEmptyText];
  emptyPane = e;
  [root addSubview:e];

  NSLayoutConstraint *fill = [s.widthAnchor constraintEqualToAnchor:doc.widthAnchor constant:-40];
  fill.priority = NSLayoutPriorityDefaultHigh;
  NSMutableArray *c = [@[
    [sc.leadingAnchor constraintEqualToAnchor:root.leadingAnchor],
    [sc.trailingAnchor constraintEqualToAnchor:root.trailingAnchor],
    [sc.topAnchor constraintEqualToAnchor:root.topAnchor],
    [sc.bottomAnchor constraintEqualToAnchor:root.bottomAnchor],
    [doc.leadingAnchor constraintEqualToAnchor:sc.contentView.leadingAnchor],
    [doc.trailingAnchor constraintEqualToAnchor:sc.contentView.trailingAnchor],
    [doc.topAnchor constraintEqualToAnchor:sc.contentView.topAnchor],
    [s.topAnchor constraintEqualToAnchor:doc.topAnchor constant:16],
    [s.bottomAnchor constraintEqualToAnchor:doc.bottomAnchor constant:-20],
    [s.centerXAnchor constraintEqualToAnchor:doc.centerXAnchor],
    [s.widthAnchor constraintLessThanOrEqualToConstant:720],
    fill,
    [art.heightAnchor constraintEqualToAnchor:art.widthAnchor multiplier:0.26],
    [btnPlay.widthAnchor constraintGreaterThanOrEqualToConstant:104],
    [e.centerXAnchor constraintEqualToAnchor:root.centerXAnchor],
    [e.centerYAnchor constraintEqualToAnchor:root.centerYAnchor],
    [lbEmptyText.widthAnchor constraintEqualToConstant:340],
    [setupList.widthAnchor constraintEqualToConstant:440],
  ] mutableCopy];
  for (NSView *v in @[art, head, tipBox, gDisplay, gStore, gPerf, gCompat, secAdvRow, gAdv]) [c addObject:[v.widthAnchor constraintEqualToAnchor:s.widthAnchor]];
  [NSLayoutConstraint activateConstraints:c];

  NSViewController *vc = [[NSViewController alloc] init];
  vc.view = root;
  return vc;
}

- (void)applicationDidFinishLaunching:(NSNotification *)n {
  (void)n;
  if (!nivoMacOSHasMetal4()) {
    NSAlert *al = [[NSAlert alloc] init];
    al.messageText = @"NivoVK needs macOS 26.4 or newer";
    al.informativeText = @"Its graphics driver is built on Metal 4, which this version of macOS does not have. Update macOS in System Settings → General → Software Update, then open NivoVK again.";
    [al addButtonWithTitle:@"Quit"];
    [al runModal];
    [NSApp terminate:nil];
    return;
  }
  nivoEnsureDirs();
  if (!getenv("NIVOVK_HOME")) nivoRepairSpotlightShortcut();
  cfg = nivoLoadConfig();
  addonBusy = [NSMutableDictionary dictionary];
  icons = [NSMutableDictionary dictionary];
  heroes = [[NSCache alloc] init];
  heroes.countLimit = 6;
  NSImage *appIcon = nuiAppIcon(nivoFindAsset(@"nivovk-icon.png"));
  if (appIcon) NSApp.applicationIconImage = appIcon;
  [self buildMenus];

  NSSplitViewController *split = [[NSSplitViewController alloc] init];
  NSSplitViewItem *side = [NSSplitViewItem sidebarWithViewController:[self sidebar]];
  side.minimumThickness = 190;
  side.maximumThickness = 320;
  side.canCollapse = YES;
  NSSplitViewItem *main = [NSSplitViewItem splitViewItemWithViewController:[self detail]];
  main.minimumThickness = 520;
  [split addSplitViewItem:side];
  [split addSplitViewItem:main];

  win = [NSWindow windowWithContentViewController:split];
  win.styleMask = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable |
                  NSWindowStyleMaskResizable | NSWindowStyleMaskFullSizeContentView;
  win.title = @"NivoVK";
  win.releasedWhenClosed = NO;
  win.toolbarStyle = NSWindowToolbarStyleUnified;
  win.contentMinSize = NSMakeSize(740, 460);
  NSToolbar *tb = [[NSToolbar alloc] initWithIdentifier:@"main"];
  tb.delegate = self;
  tb.displayMode = NSToolbarDisplayModeIconOnly;
  win.toolbar = tb;
  [win setContentSize:NSMakeSize(860, 780)];
  [win center];
  [win setFrameAutosaveName:@"NivoVKLauncher"];
  split.splitView.autosaveName = @"NivoVKLauncherSplit";

  [self refreshAddons];
  [self showGames:nivoScanGames() icons:@{} selecting:nil automatic:NO];   // at once; the icons follow
  [self refreshGamesSelecting:nil automatic:YES];
  [win makeFirstResponder:tblGames];
  [win makeKeyAndOrderFront:nil];
  [NSApp activateIgnoringOtherApps:YES];

  stateTimer = [NSTimer scheduledTimerWithTimeInterval:3 repeats:YES block:^(NSTimer *t) { (void)t; [self pollState]; }];
  stateTimer.tolerance = 1;
  [self pollState];
  [self performSelector:@selector(offerAddons) withObject:nil afterDelay:0.4];   // once the window is on screen

  BOOL autoCheck = cfg[@"auto_check_updates"] == nil || [cfg[@"auto_check_updates"] boolValue];
  double now = NSDate.date.timeIntervalSince1970;
  if (autoCheck && now - [cfg[@"last_update_check"] doubleValue] >= 86400.0) [self checkForUpdates:NO];
  BOOL fetchCompat = nivoShouldFetchCompat(cfg, [NSFileManager.defaultManager fileExistsAtPath:nivoCompatFile()], now);
  if (fetchCompat) {
    cfg[@"last_compat_check"] = @(now);
    nivoSaveConfig(cfg);
  }
  [self loadCompat:fetchCompat];
}

// A download that finished in Steam shows up when the user comes back, without a refresh button.
- (void)applicationDidBecomeActive:(NSNotification *)n {
  (void)n;
  if (!win) return;
  [self refreshGamesSelecting:nil automatic:YES];
  [self refreshSteamItem];
  [self pollState];
}

- (void)refreshSteamItem {
  NSString *title = nivoSteamInstalled() ? @"Open Steam" : @"Install Steam";
  NSString *tip = @"Open Steam to download, update or sign in";
  for (NSToolbarItem *i in win.toolbar.items)
    if ([i.itemIdentifier isEqualToString:kTbSteam]) { i.label = i.title = title; i.toolTip = tip; }
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)app { (void)app; return YES; }

- (void)applicationWillTerminate:(NSNotification *)n {
  (void)n;
  if (!nivoFindPrefixProc(^BOOL(NSString *exe) { (void)exe; return YES; }, nil)) nivoEndMakoHelper();
}

- (BOOL)hasUnfinishedWork { return updating || gettingWine || importing || installing || restartingController || addonBusy.count; }

// Quitting kills a download or an import half way: ask first.
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)app {
  (void)app;
  if (![self hasUnfinishedWork]) return NSTerminateNow;
  NSAlert *al = [[NSAlert alloc] init];
  al.messageText = importing ? @"A game is still being imported"
                 : restartingController ? @"Applying a controller setting"
                 : @"An installation is still running";
  al.informativeText = @"If you quit now, you have to start it again.";
  [al addButtonWithTitle:@"Keep Open"];
  [al addButtonWithTitle:@"Quit"].hasDestructiveAction = YES;
  if ([al runModal] != NSAlertFirstButtonReturn) return NSTerminateNow;
  [win makeKeyAndOrderFront:nil];   // closing the window is what asked to quit
  return NSTerminateCancel;
}

@end

#include "bottles_ui.h"
