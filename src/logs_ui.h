// NivoVK — Logs Browser, Redacted Log Reader, PE "See what it needs" card, and Storage Manager tab
// Copyright 2026 Sercan Firat (Nivogli) · SPDX-License-Identifier: Apache-2.0
//
// Included by launcher_ui.h. Uses only system AppKit controls and runs all file/PE/sizing I/O off main thread.

#pragma once
#import "nivo_ui_kit.h"

enum {
  kLogReaderMaxChars = 512 * 1024,      // max redacted characters loaded into the in-app log viewer
  kMaxCrashLogEntries = 30,             // max user DiagnosticReports .ips files shown in Crashes
  kMaxMacOSLogEntries = 20,             // max system gpuEvent/JetsamEvent .ips files shown in macOS
  kCrashMaxAgeDays = 14,                // days of user crash reports to list
  kMacOSMaxAgeDays = 7,                 // days of system GPU/memory events to list
  kSettingsTabWidth = 620,              // fixed comfortable Settings window width (pt)
  kSettingsTabHeight = 560,             // fixed comfortable Settings window height (pt)
};

// Enumerates NivoVK logs, user crash reports, and macOS GPU/memory events off the main thread.
static NSArray<NSDictionary *> *nivoEnumerateLogItems(void) {
  NSMutableArray<NSDictionary *> *items = [NSMutableArray array];
  NSFileManager *fm = NSFileManager.defaultManager;

  // 1. NivoVK logs (Watched vs Engines)
  for (NSString *path in nivoLogs()) {
    NSDictionary *at = [fm attributesOfItemAtPath:path error:nil];
    NSDate *date = at[NSFileModificationDate] ?: NSDate.distantPast;
    unsigned long long bytes = [at[NSFileSize] unsignedLongLongValue];
    for (NSString *ext in @[@".mid", @".0", @".1"]) {
      NSDictionary *sub = [fm attributesOfItemAtPath:[path stringByAppendingString:ext] error:nil];
      if (sub) bytes += [sub[NSFileSize] unsignedLongLongValue];
    }
    BOOL watched = nivoLogFileIsWatched(path);
    [items addObject:@{
      @"path": path,
      @"name": path.lastPathComponent,
      @"category": watched ? @"watched" : @"engines",
      @"label": watched ? @"Watched game" : @"Engine log",
      @"date": date,
      @"bytes": @(bytes),
    }];
  }

  // 2. User crash reports (~/Library/Logs/DiagnosticReports/*.ips belonging to NivoVK/Wine)
  NSString *crashDir = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Logs/DiagnosticReports"];
  NSMutableArray<NSArray *> *crashes = [NSMutableArray array];
  for (NSString *n in [fm contentsOfDirectoryAtPath:crashDir error:nil] ?: @[]) {
    if (![n.pathExtension isEqualToString:@"ips"]) continue;
    NSString *p = [crashDir stringByAppendingPathComponent:n];
    NSDictionary *at = [fm attributesOfItemAtPath:p error:nil];
    NSDate *d = at[NSFileModificationDate];
    if (d && -d.timeIntervalSinceNow < kCrashMaxAgeDays * 86400.0) [crashes addObject:@[d, p, at[NSFileSize] ?: @0]];
  }
  [crashes sortUsingComparator:^(NSArray *a, NSArray *b) { return [b[0] compare:a[0]]; }];
  NSUInteger addedCrashes = 0;
  for (NSArray *r in crashes) {
    if (addedCrashes >= kMaxCrashLogEntries) break;
    if (!nivoCrashText(r[1])) continue;   // only NivoVK/Wine crashes
    addedCrashes++;
    [items addObject:@{
      @"path": r[1],
      @"name": [r[1] lastPathComponent],
      @"category": @"crashes",
      @"label": @"Stopped program",
      @"date": r[0],
      @"bytes": r[2],
    }];
  }

  // 3. System GPU resets & Jetsam memory events (/Library/Logs/DiagnosticReports)
  NSString *sysDir = @"/Library/Logs/DiagnosticReports";
  NSMutableArray<NSArray *> *sys = [NSMutableArray array];
  for (NSString *n in [fm contentsOfDirectoryAtPath:sysDir error:nil] ?: @[]) {
    if (![n hasSuffix:@".ips"] || !([n hasPrefix:@"gpuEvent"] || [n hasPrefix:@"JetsamEvent"])) continue;
    NSString *p = [sysDir stringByAppendingPathComponent:n];
    NSDictionary *at = [fm attributesOfItemAtPath:p error:nil];
    NSDate *d = at[NSFileModificationDate];
    if (d && -d.timeIntervalSinceNow < kMacOSMaxAgeDays * 86400.0) [sys addObject:@[d, p, at[NSFileSize] ?: @0]];
  }
  [sys sortUsingComparator:^(NSArray *a, NSArray *b) { return [b[0] compare:a[0]]; }];
  for (NSUInteger i = 0; i < MIN(sys.count, (NSUInteger)kMaxMacOSLogEntries); i++) {
    NSArray *r = sys[i];
    [items addObject:@{
      @"path": r[1],
      @"name": [r[1] lastPathComponent],
      @"category": @"macos",
      @"label": @"macOS",
      @"date": r[0],
      @"bytes": r[2],
    }];
  }

  [items sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
    return [b[@"date"] compare:a[@"date"]];
  }];
  return items;
}

// Loads and redacts a single log item safely (uses structured .ips formatters so unrelated apps/UUIDs never leak).
static NSString *nivoLoadRedactedLogItem(NSDictionary *item) {
  NSString *path = item[@"path"];
  NSString *cat = item[@"category"];
  if (!path.length) return @"";
  NSString *raw = nil;
  if ([cat isEqualToString:@"crashes"]) {
    raw = nivoCrashText(path) ?: @"Could not read this crash report.";
  } else if ([cat isEqualToString:@"macos"]) {
    raw = nivoSingleSystemReportText(path, [NSSet set]);
  } else {
    raw = nivoReadLog(path);
    if (raw.length > kLogReaderMaxChars) {
      NSUInteger cut = raw.length - kLogReaderMaxChars;
      NSRange r = [raw rangeOfComposedCharacterSequenceAtIndex:cut];
      raw = [@"… (earlier lines omitted for in-app preview) …\n" stringByAppendingString:[raw substringFromIndex:r.location]];
    }
  }
  return nivoRedact(raw ?: @"");
}

// Deletes all NivoVK-owned log files in nivoLogsDir() (never touches macOS DiagnosticReports).
static BOOL nivoDeleteAllOwnLogs(BOOL wineRunning, NSString * __autoreleasing *outErr) {
  NSString *dir = nivoLogsDir();
  if (![NSFileManager.defaultManager fileExistsAtPath:dir]) return YES;
  return nivoSafeClearCacheDir(dir, @[dir], wineRunning, outErr);
}

// Small card helper matching System Settings style for Logs and Storage tabs.
static NSBox *nivoCardBox(NSArray<NSView *> *rows) {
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

static NSView *nivoCardRow(NSString *title, NSView *caption, NSView *control) {
  NSTextField *t = nuiLabel(title, 13, NSFontWeightRegular, nil);
  NSStackView *left = caption ? nuiStack(NSUserInterfaceLayoutOrientationVertical, 2, @[t, caption])
                              : nuiStack(NSUserInterfaceLayoutOrientationVertical, 0, @[t]);
  [left setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
  [left setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
  NSView *gap = [[NSView alloc] init];
  [gap setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
  control.translatesAutoresizingMaskIntoConstraints = NO;
  [control setContentHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
  [control setContentCompressionResistancePriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
  NSStackView *row = nuiStack(NSUserInterfaceLayoutOrientationHorizontal, 12, @[left, gap, control]);
  row.edgeInsets = NSEdgeInsetsMake(10, 14, 10, 14);
  return row;
}

// ---- Logs Tab Controller --------------------------------------------------------------------

@interface NivoLogsTabController : NSObject <NSTableViewDataSource, NSTableViewDelegate> {
  NSSwitch *swWatch, *swWatchGfx, *swWatchHud, *swWatchNet;
  NSSegmentedControl *segWineLevel, *segCategory;
  NSBox *watchBanner;
  NSTextView *peTextView;
  NSButton *btnPeCopy, *btnPeRedist;
  NSString *lastPeRedistPath;
  NSTableView *tblLogs;
  NSArray<NSDictionary *> *allLogs;
  NSArray<NSDictionary *> *filteredLogs;
  NSWindow *activeReaderSheet;
  NSTextView *activeReaderTextView;
  NSUInteger refreshGen, peGen;
}
@property(nonatomic, weak) NSWindow *hostWindow;
@property(nonatomic, copy) void (^onWatchChanged)(void);
@property(nonatomic, copy) NSString *(^selectedExeProvider)(void);
- (NSView *)buildView;
- (void)refresh;
@end

@implementation NivoLogsTabController

- (NSView *)buildView {
  // 1. Watch the next game
  swWatch = [[NSSwitch alloc] init];
  swWatch.controlSize = NSControlSizeSmall;
  swWatch.target = self; swWatch.action = @selector(onWatchOptionChanged:);

  segWineLevel = [NSSegmentedControl segmentedControlWithLabels:@[@"Only errors", @"Important", @"All"]
                                                   trackingMode:NSSegmentSwitchTrackingSelectOne
                                                         target:self action:@selector(onWatchOptionChanged:)];

  swWatchGfx = [[NSSwitch alloc] init];
  swWatchGfx.controlSize = NSControlSizeSmall;
  swWatchGfx.target = self; swWatchGfx.action = @selector(onWatchOptionChanged:);

  swWatchHud = [[NSSwitch alloc] init];
  swWatchHud.controlSize = NSControlSizeSmall;
  swWatchHud.target = self; swWatchHud.action = @selector(onWatchOptionChanged:);

  swWatchNet = [[NSSwitch alloc] init];
  swWatchNet.controlSize = NSControlSizeSmall;
  swWatchNet.target = self; swWatchNet.action = @selector(onWatchOptionChanged:);

  NSBox *watchCard = nivoCardBox(@[
    nivoCardRow(@"Write down what the next game does",
                nuiCaption(@"Captures extra diagnostic details for the next game launch, then turns off automatically."),
                swWatch),
    nivoCardRow(@"Calls to Windows",
                nuiCaption(@"“All” logs every Windows call (+relay); games run slower and logs get large."),
                segWineLevel),
    nivoCardRow(@"Detailed graphics log",
                nuiCaption(@"Verbose Vulkan loader, KosmicKrisp, DXVK, and VKD3D diagnostics."),
                swWatchGfx),
    nivoCardRow(@"Network log",
                nuiCaption(@"Records which servers the next game contacts and their answers, without sign-in data."),
                swWatchNet),
    nivoCardRow(@"Metal HUD",
                nuiCaption(@"Shows FPS, frame time, and memory over the watched game."),
                swWatchHud),
  ]);

  watchBanner = [[NSBox alloc] init];
  watchBanner.boxType = NSBoxCustom;
  watchBanner.titlePosition = NSNoTitle;
  watchBanner.cornerRadius = 8;
  watchBanner.borderWidth = 1;
  watchBanner.borderColor = NSColor.controlAccentColor;
  watchBanner.fillColor = [NSColor.controlAccentColor colorWithAlphaComponent:0.10];
  watchBanner.translatesAutoresizingMaskIntoConstraints = NO;
  NSTextField *bannerLbl = [NSTextField wrappingLabelWithString:@"The next game is watched — start it now. Turns off automatically after one launch."];
  bannerLbl.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
  bannerLbl.textColor = NSColor.labelColor;
  bannerLbl.translatesAutoresizingMaskIntoConstraints = NO;
  [bannerLbl setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
  [watchBanner.contentView addSubview:bannerLbl];
  [NSLayoutConstraint activateConstraints:@[
    [bannerLbl.leadingAnchor constraintEqualToAnchor:watchBanner.contentView.leadingAnchor constant:12],
    [bannerLbl.trailingAnchor constraintEqualToAnchor:watchBanner.contentView.trailingAnchor constant:-12],
    [bannerLbl.topAnchor constraintEqualToAnchor:watchBanner.contentView.topAnchor constant:8],
    [bannerLbl.bottomAnchor constraintEqualToAnchor:watchBanner.contentView.bottomAnchor constant:-8],
  ]];

  // 2. See what it needs (PE / DLL checker)
  NSButton *btnPickExe = [NSButton buttonWithTitle:@"Choose .exe…" target:self action:@selector(onPickPeExe:)];
  NSButton *btnCheckSel = [NSButton buttonWithTitle:@"Check Selected Game" target:self action:@selector(onCheckSelectedGame:)];
  btnPeCopy = [NSButton buttonWithTitle:@"Copy" target:self action:@selector(onCopyPeResult:)];
  btnPeCopy.enabled = NO;
  btnPeRedist = [NSButton buttonWithTitle:@"Show Redistributable" target:self action:@selector(onShowPeRedist:)];
  btnPeRedist.hidden = YES;

  peTextView = [[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, 520, 120)];
  peTextView.editable = NO;
  peTextView.selectable = YES;
  peTextView.autoresizingMask = NSViewWidthSizable;
  peTextView.textContainer.widthTracksTextView = YES;
  peTextView.font = [NSFont monospacedSystemFontOfSize:11 weight:NSFontWeightRegular];
  peTextView.string = @"Choose a Windows .exe or click “Check Selected Game” to inspect its architecture, graphics APIs, missing DLLs, and local redistributables without launching it.";
  NSScrollView *peScroll = [[NSScrollView alloc] init];
  peScroll.documentView = peTextView;
  peScroll.hasVerticalScroller = YES;
  peScroll.borderType = NSBezelBorder;
  peScroll.translatesAutoresizingMaskIntoConstraints = NO;
  [peScroll.heightAnchor constraintEqualToConstant:120].active = YES;

  NSStackView *peBtns = nuiStack(NSUserInterfaceLayoutOrientationHorizontal, 8, @[btnCheckSel, btnPickExe, btnPeCopy, btnPeRedist]);
  NSStackView *peBoxInner = nuiStack(NSUserInterfaceLayoutOrientationVertical, 8, @[peBtns, peScroll]);
  peBoxInner.edgeInsets = NSEdgeInsetsMake(10, 14, 10, 14);
  [peScroll.widthAnchor constraintEqualToAnchor:peBoxInner.widthAnchor constant:-28].active = YES;
  NSBox *peCard = nivoCardBox(@[peBoxInner]);

  // 3. Files browser
  segCategory = [NSSegmentedControl segmentedControlWithLabels:@[@"All", @"Watched", @"Crashes", @"Engines", @"macOS"]
                                                  trackingMode:NSSegmentSwitchTrackingSelectOne
                                                        target:self action:@selector(onCategoryChanged:)];
  segCategory.selectedSegment = 0;

  tblLogs = [[NSTableView alloc] init];
  tblLogs.headerView = nil;
  tblLogs.rowHeight = 36;
  tblLogs.dataSource = self;
  tblLogs.delegate = self;
  tblLogs.doubleAction = @selector(onReadSelectedLog:);
  tblLogs.target = self;
  NSTableColumn *col = [[NSTableColumn alloc] initWithIdentifier:@"log"];
  [tblLogs addTableColumn:col];
  tblLogs.columnAutoresizingStyle = NSTableViewFirstColumnOnlyAutoresizingStyle;

  NSScrollView *logScroll = [[NSScrollView alloc] init];
  logScroll.documentView = tblLogs;
  logScroll.hasVerticalScroller = YES;
  logScroll.borderType = NSBezelBorder;
  logScroll.translatesAutoresizingMaskIntoConstraints = NO;
  [logScroll.heightAnchor constraintEqualToConstant:170].active = YES;

  NSButton *btnRead = [NSButton buttonWithTitle:@"Read" target:self action:@selector(onReadSelectedLog:)];
  NSButton *btnReveal = [NSButton buttonWithTitle:@"Show in Finder" target:self action:@selector(onRevealSelectedLog:)];
  NSButton *btnRefresh = [NSButton buttonWithTitle:@"Refresh" target:self action:@selector(onRefreshLogs:)];
  NSButton *btnDelete = [NSButton buttonWithTitle:@"Delete All Logs…" target:self action:@selector(onDeleteAllLogs:)];
  NSStackView *fileBtns = nuiStack(NSUserInterfaceLayoutOrientationHorizontal, 8, @[btnRead, btnReveal, btnRefresh, btnDelete]);

  NSTextField *privacy = nuiCaption(@"Personal names, folders, addresses, and sign-in details are hidden here and in what you copy. Finder shows the raw files.");
  NSStackView *filesInner = nuiStack(NSUserInterfaceLayoutOrientationVertical, 8, @[privacy, segCategory, logScroll, fileBtns]);
  filesInner.edgeInsets = NSEdgeInsetsMake(10, 14, 10, 14);
  [logScroll.widthAnchor constraintEqualToAnchor:filesInner.widthAnchor constant:-28].active = YES;
  NSBox *filesCard = nivoCardBox(@[filesInner]);

  NSStackView *root = nuiStack(NSUserInterfaceLayoutOrientationVertical, 8, @[
    nuiLabel(@"Watch the next game", 13, NSFontWeightSemibold, nil), watchCard, watchBanner,
    nuiLabel(@"See what it needs", 13, NSFontWeightSemibold, nil), peCard,
    nuiLabel(@"Files", 13, NSFontWeightSemibold, nil), filesCard,
  ]);
  [root setCustomSpacing:16 afterView:watchBanner];
  [root setCustomSpacing:16 afterView:peCard];

  NivoFlippedView *doc = [[NivoFlippedView alloc] init];
  doc.translatesAutoresizingMaskIntoConstraints = NO;
  [doc addSubview:root];
  NSScrollView *sc = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, kSettingsTabWidth, kSettingsTabHeight)];
  sc.documentView = doc;
  sc.drawsBackground = NO;
  sc.hasVerticalScroller = YES;
  sc.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;

  [NSLayoutConstraint activateConstraints:@[
    [doc.leadingAnchor constraintEqualToAnchor:sc.contentView.leadingAnchor],
    [doc.trailingAnchor constraintEqualToAnchor:sc.contentView.trailingAnchor],
    [doc.topAnchor constraintEqualToAnchor:sc.contentView.topAnchor],
    [root.topAnchor constraintEqualToAnchor:doc.topAnchor constant:14],
    [root.bottomAnchor constraintEqualToAnchor:doc.bottomAnchor constant:-18],
    [root.leadingAnchor constraintEqualToAnchor:doc.leadingAnchor constant:18],
    [root.trailingAnchor constraintEqualToAnchor:doc.trailingAnchor constant:-18],
    [watchCard.widthAnchor constraintEqualToAnchor:root.widthAnchor],
    [watchBanner.widthAnchor constraintEqualToAnchor:root.widthAnchor],
    [peCard.widthAnchor constraintEqualToAnchor:root.widthAnchor],
    [filesCard.widthAnchor constraintEqualToAnchor:root.widthAnchor],
  ]];

  [self syncWatchControls];
  [self refresh];
  return sc;
}

- (void)syncWatchControls {
  NSDictionary *st = nivoLoadWatchState(nivoSupportDir());
  BOOL armed = [st[kWatchKeyArmed] boolValue];
  swWatch.state = armed ? NSControlStateValueOn : NSControlStateValueOff;
  NSString *lvl = st[kWatchKeyWineLevel];
  segWineLevel.selectedSegment = [lvl isEqualToString:kWatchLevelErrors] ? 0 : ([lvl isEqualToString:kWatchLevelAll] ? 2 : 1);
  swWatchGfx.state = [st[kWatchKeyGfxDetail] boolValue] ? NSControlStateValueOn : NSControlStateValueOff;
  swWatchHud.state = [st[kWatchKeyMetalHud] boolValue] ? NSControlStateValueOn : NSControlStateValueOff;
  swWatchNet.state = [st[kWatchKeyNetLog] boolValue] ? NSControlStateValueOn : NSControlStateValueOff;
  watchBanner.hidden = !armed;
}

- (void)onWatchOptionChanged:(id)sender {
  (void)sender;
  NSArray<NSString *> *levels = @[kWatchLevelErrors, kWatchLevelImportant, kWatchLevelAll];
  NSUInteger idx = (NSUInteger)MAX(0, MIN(2, segWineLevel.selectedSegment));
  NSDictionary *st = @{
    kWatchKeyArmed: @(swWatch.state == NSControlStateValueOn),
    kWatchKeyWineLevel: levels[idx],
    kWatchKeyGfxDetail: @(swWatchGfx.state == NSControlStateValueOn),
    kWatchKeyMetalHud: @(swWatchHud.state == NSControlStateValueOn),
    kWatchKeyNetLog: @(swWatchNet.state == NSControlStateValueOn),
  };
  nivoSaveWatchState(nivoSupportDir(), st);
  watchBanner.hidden = ![st[kWatchKeyArmed] boolValue];
  if (self.onWatchChanged) self.onWatchChanged();
}

- (void)refresh {
  [self syncWatchControls];
  NSUInteger gen = ++refreshGen;
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
    NSArray<NSDictionary *> *items = nivoEnumerateLogItems();
    dispatch_async(dispatch_get_main_queue(), ^{
      if (gen != self->refreshGen) return;
      self->allLogs = items;
      [self applyFilter];
    });
  });
}

- (void)applyFilter {
  NSArray<NSString *> *cats = @[@"all", @"watched", @"crashes", @"engines", @"macos"];
  NSUInteger idx = (NSUInteger)MAX(0, MIN(4, segCategory.selectedSegment));
  NSString *want = cats[idx];
  if ([want isEqualToString:@"all"]) {
    filteredLogs = allLogs ?: @[];
  } else {
    NSMutableArray *out = [NSMutableArray array];
    for (NSDictionary *it in allLogs) if ([it[@"category"] isEqualToString:want]) [out addObject:it];
    filteredLogs = out;
  }
  [tblLogs reloadData];
}

- (void)onCategoryChanged:(id)sender { (void)sender; [self applyFilter]; }
- (void)onRefreshLogs:(id)sender { (void)sender; [self refresh]; }

- (void)runPeCheckOnPath:(NSString *)exePath {
  if (!exePath.length) {
    peTextView.string = @"No executable found for the selected game. Click “Choose .exe…” to pick one directly.";
    btnPeCopy.enabled = NO;
    btnPeRedist.hidden = YES;
    return;
  }
  NSUInteger gen = ++peGen;
  peTextView.string = [NSString stringWithFormat:@"Inspecting %@…", exePath.lastPathComponent];
  btnPeCopy.enabled = NO;
  btnPeRedist.hidden = YES;
  NSString *prefix = nivoPrefixDir(), *wine = nivoFindWine();
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSDictionary *res = nivoInspectPE(exePath, prefix, wine);
    dispatch_async(dispatch_get_main_queue(), ^{
      if (gen != self->peGen) return;
      if (res[@"error"]) {
        self->peTextView.string = res[@"error"];
        self->btnPeCopy.enabled = NO;
        self->btnPeRedist.hidden = YES;
        return;
      }
      self->peTextView.string = nivoRedact(res[@"reportText"] ?: @"");
      self->btnPeCopy.enabled = YES;
      NSArray<NSString *> *redists = res[@"redistInstallers"];
      self->lastPeRedistPath = redists.firstObject;
      self->btnPeRedist.hidden = (self->lastPeRedistPath == nil);
    });
  });
}

- (void)onCheckSelectedGame:(id)sender {
  (void)sender;
  [self runPeCheckOnPath:self.selectedExeProvider ? self.selectedExeProvider() : nil];
}

- (void)onPickPeExe:(id)sender {
  (void)sender;
  NSOpenPanel *op = [NSOpenPanel openPanel];
  op.title = @"Choose Windows Executable";
  op.allowedContentTypes = @[[UTType typeWithFilenameExtension:@"exe"]];
  op.canChooseDirectories = NO;
  [op beginSheetModalForWindow:self.hostWindow completionHandler:^(NSModalResponse r) {
    if (r == NSModalResponseOK && op.URL.path.length) [self runPeCheckOnPath:op.URL.path];
  }];
}

- (void)onCopyPeResult:(id)sender {
  (void)sender;
  [NSPasteboard.generalPasteboard clearContents];
  [NSPasteboard.generalPasteboard setString:peTextView.string ?: @"" forType:NSPasteboardTypeString];
}

- (void)onShowPeRedist:(id)sender {
  (void)sender;
  if (lastPeRedistPath.length) [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[[NSURL fileURLWithPath:lastPeRedistPath]]];
}

- (NSDictionary *)selectedLogItem {
  NSInteger r = tblLogs.selectedRow;
  return (r >= 0 && (NSUInteger)r < filteredLogs.count) ? filteredLogs[(NSUInteger)r] : nil;
}

- (void)onReadSelectedLog:(id)sender {
  (void)sender;
  if (activeReaderSheet) return;
  NSDictionary *item = [self selectedLogItem];
  if (!item) return;
  NSWindow *sheet = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 660, 480)
                                                styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskResizable
                                                  backing:NSBackingStoreBuffered defer:YES];
  sheet.title = item[@"name"] ?: @"Log";
  NSTextView *tv = [[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, 620, 380)];
  tv.editable = NO;
  tv.selectable = YES;
  tv.autoresizingMask = NSViewWidthSizable;
  tv.textContainer.widthTracksTextView = YES;
  tv.font = [NSFont monospacedSystemFontOfSize:11 weight:NSFontWeightRegular];
  tv.string = @"Loading and redacting…";
  NSScrollView *sc = [[NSScrollView alloc] init];
  sc.documentView = tv;
  sc.hasVerticalScroller = YES;
  sc.borderType = NSBezelBorder;
  sc.translatesAutoresizingMaskIntoConstraints = NO;

  NSTextField *note = nuiCaption(@"Redacted preview: personal names, folders, addresses, and sign-in details are removed.");
  NSButton *btnCopy = [NSButton buttonWithTitle:@"Copy Redacted Text" target:nil action:nil];
  btnCopy.enabled = NO;
  NSButton *btnClose = [NSButton buttonWithTitle:@"Done" target:nil action:nil];
  btnClose.keyEquivalent = @"\r";
  NSView *gap = [[NSView alloc] init];
  [gap setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
  NSStackView *bar = nuiStack(NSUserInterfaceLayoutOrientationHorizontal, 8, @[note, gap, btnCopy, btnClose]);

  NSView *v = sheet.contentView;
  [v addSubview:sc]; [v addSubview:bar];
  [NSLayoutConstraint activateConstraints:@[
    [sc.topAnchor constraintEqualToAnchor:v.topAnchor constant:14],
    [sc.leadingAnchor constraintEqualToAnchor:v.leadingAnchor constant:14],
    [sc.trailingAnchor constraintEqualToAnchor:v.trailingAnchor constant:-14],
    [sc.bottomAnchor constraintEqualToAnchor:bar.topAnchor constant:-10],
    [bar.leadingAnchor constraintEqualToAnchor:v.leadingAnchor constant:14],
    [bar.trailingAnchor constraintEqualToAnchor:v.trailingAnchor constant:-14],
    [bar.bottomAnchor constraintEqualToAnchor:v.bottomAnchor constant:-14],
  ]];

  activeReaderSheet = sheet;
  activeReaderTextView = tv;
  __weak NSWindow *weakSheet = sheet;
  __weak NSWindow *weakHost = self.hostWindow;
  btnClose.target = self;
  btnClose.action = @selector(onCloseReaderSheet:);
  btnCopy.target = self;
  btnCopy.action = @selector(onCopyReaderText:);

  [self.hostWindow beginSheet:sheet completionHandler:nil];
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSString *redacted = nivoLoadRedactedLogItem(item);
    dispatch_async(dispatch_get_main_queue(), ^{
      if (!weakHost || !weakSheet) return;
      tv.string = redacted.length ? redacted : @"(Empty log)";
      btnCopy.enabled = YES;
    });
  });
}

- (void)onCloseReaderSheet:(NSButton *)sender {
  (void)sender;
  if (activeReaderSheet && self.hostWindow) [self.hostWindow endSheet:activeReaderSheet];
  activeReaderSheet = nil;
  activeReaderTextView = nil;
}

- (void)onCopyReaderText:(NSButton *)sender {
  (void)sender;
  if (!activeReaderTextView) return;
  [NSPasteboard.generalPasteboard clearContents];
  [NSPasteboard.generalPasteboard setString:activeReaderTextView.string ?: @"" forType:NSPasteboardTypeString];
}

- (void)onRevealSelectedLog:(id)sender {
  (void)sender;
  NSDictionary *item = [self selectedLogItem];
  if (item[@"path"]) [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[[NSURL fileURLWithPath:item[@"path"]]]];
}

- (void)onDeleteAllLogs:(id)sender {
  (void)sender;
  NSAlert *al = [[NSAlert alloc] init];
  al.alertStyle = NSAlertStyleWarning;
  al.messageText = @"Delete all NivoVK logs?";
  al.informativeText = @"Removes saved game and engine logs in NivoVK's logs folder. macOS system crash reports are untouched.";
  [al addButtonWithTitle:@"Delete Logs"];
  [al addButtonWithTitle:@"Cancel"];
  [al beginSheetModalForWindow:self.hostWindow completionHandler:^(NSModalResponse r) {
    if (r != NSAlertFirstButtonReturn) return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
      BOOL busy = nivoFindWineProc(nil, ^BOOL(NSString *exe) { (void)exe; return YES; }, nil) != 0;
      NSString *err = nil;
      BOOL ok = nivoDeleteAllOwnLogs(busy, &err);
      dispatch_async(dispatch_get_main_queue(), ^{
        if (!ok && self.hostWindow) {
          NSAlert *fail = [[NSAlert alloc] init];
          fail.messageText = @"Could not delete logs";
          fail.informativeText = err ?: @"Unknown error.";
          [fail beginSheetModalForWindow:self.hostWindow completionHandler:nil];
        }
        [self refresh];
      });
    });
  }];
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)t { (void)t; return (NSInteger)filteredLogs.count; }

- (NSView *)tableView:(NSTableView *)t viewForTableColumn:(NSTableColumn *)c row:(NSInteger)row {
  (void)t; (void)c;
  NSDictionary *it = filteredLogs[(NSUInteger)row];
  NSTableCellView *cell = [[NSTableCellView alloc] initWithFrame:NSMakeRect(0, 0, 500, 36)];
  NSTextField *name = nuiLabel(it[@"name"], 12, NSFontWeightMedium, nil);
  NSString *when = [NSDateFormatter localizedStringFromDate:it[@"date"] dateStyle:NSDateFormatterMediumStyle timeStyle:NSDateFormatterShortStyle];
  NSString *sub = [NSString stringWithFormat:@"%@ · %@ · %@", it[@"label"], when, nivoFormatByteSize([it[@"bytes"] unsignedLongLongValue])];
  NSTextField *meta = nuiCaption(sub);
  NSStackView *st = nuiStack(NSUserInterfaceLayoutOrientationVertical, 1, @[name, meta]);
  [cell addSubview:st];
  [NSLayoutConstraint activateConstraints:@[
    [st.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor constant:8],
    [st.trailingAnchor constraintEqualToAnchor:cell.trailingAnchor constant:-8],
    [st.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor],
  ]];
  return cell;
}

@end

// ---- Storage Tab Controller -----------------------------------------------------------------

@interface NivoStorageTabController : NSObject {
  NSTextField *capShaders, *capOldShaders, *capArtwork, *capLogs;
  NSButton *btnClearShaders, *btnClearOld, *btnClearArtwork;
  NSStackView *bottlesBox;
  NSUInteger refreshGen;
}
@property(nonatomic, weak) NSWindow *hostWindow;
@property(nonatomic, copy) void (^onOpenLogs)(void);
@property(nonatomic, copy) void (^onManageBottles)(void);
@property(nonatomic, copy) void (^onChoosePrefixLocation)(NSWindow *sheetWin);
@property(nonatomic, copy) void (^onResetPrefixLocation)(NSWindow *sheetWin);
- (NSView *)buildView;
- (void)refresh;
@end

@implementation NivoStorageTabController

- (NSString *)artworkCacheDir {
  return [nivoPrefixDir() stringByAppendingPathComponent:@"drive_c/Program Files (x86)/Steam/appcache/librarycache"];
}

- (NSView *)buildView {
  capShaders = nuiCaption(@"Counting…");
  capOldShaders = nuiCaption(@"Counting…");
  capArtwork = nuiCaption(@"Counting…");
  capLogs = nuiCaption(@"Counting…");

  btnClearShaders = [NSButton buttonWithTitle:@"Clear…" target:self action:@selector(onClearShaders:)];
  btnClearOld = [NSButton buttonWithTitle:@"Clear…" target:self action:@selector(onClearOldShaders:)];
  btnClearArtwork = [NSButton buttonWithTitle:@"Clear…" target:self action:@selector(onClearArtwork:)];

  NSButton *btnShowShaders = [NSButton buttonWithTitle:@"Show in Finder" target:self action:@selector(onShowShaders:)];
  NSButton *btnShowOld = [NSButton buttonWithTitle:@"Show in Finder" target:self action:@selector(onShowOldShaders:)];
  NSButton *btnOpenLogs = [NSButton buttonWithTitle:@"Open Logs" target:self action:@selector(onOpenLogsClicked:)];

  NSBox *cachesCard = nivoCardBox(@[
    nivoCardRow(@"Shader cache", capShaders, nuiStack(NSUserInterfaceLayoutOrientationHorizontal, 6, @[btnClearShaders, btnShowShaders])),
    nivoCardRow(@"Old shader cache", capOldShaders, nuiStack(NSUserInterfaceLayoutOrientationHorizontal, 6, @[btnClearOld, btnShowOld])),
    nivoCardRow(@"Game artwork cache", capArtwork, btnClearArtwork),
    nivoCardRow(@"Logs", capLogs, btnOpenLogs),
  ]);

  NSButton *btnShowData = [NSButton buttonWithTitle:@"Show in Finder" target:self action:@selector(onShowNivoFiles:)];
  NSBox *filesCard = nivoCardBox(@[
    nivoCardRow(@"NivoVK's files", nuiCaption(@"Steam, games, presets, LUTs, and settings."), btnShowData),
  ]);

  NSButton *btnBottles = [NSButton buttonWithTitle:@"Manage Bottles…" target:self action:@selector(onManageBottlesClicked:)];
  NSView *bottlesHead = nuiStack(NSUserInterfaceLayoutOrientationHorizontal, 8, @[
    nuiLabel(@"Prefix & Bottles", 13, NSFontWeightSemibold, nil),
    ({ NSView *g = [[NSView alloc] init]; [g setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal]; g; }),
    btnBottles,
  ]);
  bottlesBox = nuiStack(NSUserInterfaceLayoutOrientationVertical, 0, @[]);

  NSStackView *root = nuiStack(NSUserInterfaceLayoutOrientationVertical, 8, @[
    nuiLabel(@"Caches", 13, NSFontWeightSemibold, nil), cachesCard,
    nuiLabel(@"Files", 13, NSFontWeightSemibold, nil), filesCard,
    bottlesHead, bottlesBox,
  ]);
  [root setCustomSpacing:18 afterView:cachesCard];
  [root setCustomSpacing:18 afterView:filesCard];
  [filesCard.widthAnchor constraintEqualToAnchor:root.widthAnchor].active = YES;
  [bottlesHead.widthAnchor constraintEqualToAnchor:root.widthAnchor].active = YES;

  NivoFlippedView *doc = [[NivoFlippedView alloc] init];
  doc.translatesAutoresizingMaskIntoConstraints = NO;
  [doc addSubview:root];
  NSScrollView *sc = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, kSettingsTabWidth, kSettingsTabHeight)];
  sc.documentView = doc;
  sc.drawsBackground = NO;
  sc.hasVerticalScroller = YES;
  sc.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;

  [NSLayoutConstraint activateConstraints:@[
    [doc.leadingAnchor constraintEqualToAnchor:sc.contentView.leadingAnchor],
    [doc.trailingAnchor constraintEqualToAnchor:sc.contentView.trailingAnchor],
    [doc.topAnchor constraintEqualToAnchor:sc.contentView.topAnchor],
    [root.topAnchor constraintEqualToAnchor:doc.topAnchor constant:14],
    [root.bottomAnchor constraintEqualToAnchor:doc.bottomAnchor constant:-18],
    [root.leadingAnchor constraintEqualToAnchor:doc.leadingAnchor constant:18],
    [root.trailingAnchor constraintEqualToAnchor:doc.trailingAnchor constant:-18],
    [cachesCard.widthAnchor constraintEqualToAnchor:root.widthAnchor],
    [bottlesBox.widthAnchor constraintEqualToAnchor:root.widthAnchor],
  ]];

  [self refresh];
  return sc;
}

- (void)refresh {
  NSUInteger gen = ++refreshGen;
  NSString *shDir = nivoShaderCacheDir(), *oldDir = nivoOldShaderCacheDir();
  NSString *artDir = [self artworkCacheDir], *logDir = nivoLogsDir(), *supDir = nivoSupportDir();
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
    NSString *mainDir = nivoMainBottleDir();
    BOOL mainMissing = !nivoMainPrefixAvailable(nil);
    BOOL activeMissing = !nivoPrefixAvailable(nil);
    BOOL canChoose = !mainMissing && nivoMainPrefixIsEmpty() && !nivoPrefixEnvOverride();
    BOOL hasExt = nivoPrefixLocationInfo() != nil;
    unsigned long long bSh = nivoDirSizeNoSymlinks(shDir);
    unsigned long long bOld = nivoDirSizeNoSymlinks(oldDir);
    unsigned long long bArt = activeMissing ? 0 : nivoDirSizeNoSymlinks(artDir);
    unsigned long long bLog = nivoDirSizeNoSymlinks(logDir);
    NSArray<NSDictionary *> *bottles = nivoStorageBottlesWithMain(supDir, mainDir, mainMissing);
    dispatch_async(dispatch_get_main_queue(), ^{
      if (gen != self->refreshGen) return;
      self->capShaders.stringValue = [NSString stringWithFormat:@"%@ · Rebuilt automatically as you play; saves stay untouched.", nivoFormatByteSize(bSh)];
      self->btnClearShaders.enabled = (bSh > 0);
      self->capOldShaders.stringValue = [NSString stringWithFormat:@"%@ · Legacy cache from earlier versions.", nivoFormatByteSize(bOld)];
      self->btnClearOld.enabled = (bOld > 0);
      self->capArtwork.stringValue = activeMissing
        ? @"External drive disconnected."
        : [NSString stringWithFormat:@"%@ · Steam covers and icons; re-downloaded automatically.", nivoFormatByteSize(bArt)];
      self->btnClearArtwork.enabled = (!activeMissing && bArt > 0);
      self->capLogs.stringValue = [NSString stringWithFormat:@"%@ · Game and diagnostic logs.", nivoFormatByteSize(bLog)];

      for (NSView *v in self->bottlesBox.arrangedSubviews.copy) [v removeFromSuperview];
      NSMutableArray<NSView *> *rows = [NSMutableArray array];
      NSButton *btnChoose = [NSButton buttonWithTitle:@"Choose location…" target:self action:@selector(onChooseLocationClicked:)];
      btnChoose.enabled = canChoose;
      NSMutableArray<NSView *> *locBtns = [NSMutableArray arrayWithObject:btnChoose];
      if (hasExt && (canChoose || mainMissing)) {
        NSButton *btnReset = [NSButton buttonWithTitle:@"Reset to Default" target:self action:@selector(onResetLocationClicked:)];
        [locBtns addObject:btnReset];
      }
      NSString *locCap = [NSString stringWithFormat:@"%@%@",
        mainDir,
        canChoose ? @" · Choose an empty folder on an external APFS drive before installing Steam."
                  : @" · Only available for a new, empty install."];
      [rows addObject:nivoCardRow(@"Windows folder location (experimental)", nuiCaption(locCap),
                                  nuiStack(NSUserInterfaceLayoutOrientationHorizontal, 6, locBtns))];
      for (NSDictionary *b in bottles) {
        BOOL missing = [b[@"missing"] boolValue];
        NSButton *reveal = [NSButton buttonWithTitle:@"Show in Finder" target:self action:@selector(onRevealPath:)];
        reveal.identifier = b[@"path"];
        reveal.enabled = !missing;
        NSString *sub = missing ? [NSString stringWithFormat:@"Drive not connected (%@)", b[@"path"]]
                                : nivoFormatByteSize([b[@"bytes"] unsignedLongLongValue]);
        [rows addObject:nivoCardRow(b[@"name"], nuiCaption(sub), reveal)];
      }
      NSBox *card = nivoCardBox(rows);
      [self->bottlesBox addArrangedSubview:card];
      [card.widthAnchor constraintEqualToAnchor:self->bottlesBox.widthAnchor].active = YES;
    });
  });
}

- (void)confirmClearDir:(NSString *)dir allowed:(NSArray<NSString *> *)allowed title:(NSString *)title {
  NSAlert *al = [[NSAlert alloc] init];
  al.alertStyle = NSAlertStyleWarning;
  al.messageText = title;
  al.informativeText = @"Saves and installed games are never touched. Games may briefly compile shaders again on next launch.";
  [al addButtonWithTitle:@"Clear"];
  [al addButtonWithTitle:@"Cancel"];
  [al beginSheetModalForWindow:self.hostWindow completionHandler:^(NSModalResponse r) {
    if (r != NSAlertFirstButtonReturn) return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
      BOOL busy = nivoFindWineProc(nil, ^BOOL(NSString *exe) { (void)exe; return YES; }, nil) != 0;
      NSString *err = nil;
      BOOL ok = nivoSafeClearCacheDir(dir, allowed, busy, &err);
      dispatch_async(dispatch_get_main_queue(), ^{
        if (!ok && self.hostWindow) {
          NSAlert *fail = [[NSAlert alloc] init];
          fail.messageText = @"Could not clear cache";
          fail.informativeText = err ?: @"Unknown error.";
          [fail beginSheetModalForWindow:self.hostWindow completionHandler:nil];
        }
        [self refresh];
      });
    });
  }];
}

- (void)onClearShaders:(id)sender { (void)sender; [self confirmClearDir:nivoShaderCacheDir() allowed:@[nivoShaderCacheDir()] title:@"Clear Shader Cache?"]; }
- (void)onClearOldShaders:(id)sender { (void)sender; [self confirmClearDir:nivoOldShaderCacheDir() allowed:@[nivoOldShaderCacheDir()] title:@"Clear Old Shader Cache?"]; }
- (void)onClearArtwork:(id)sender { (void)sender; [self confirmClearDir:[self artworkCacheDir] allowed:@[[self artworkCacheDir]] title:@"Clear Game Artwork Cache?"]; }
- (void)onShowShaders:(id)sender { (void)sender; [NSWorkspace.sharedWorkspace selectFile:nil inFileViewerRootedAtPath:nivoShaderCacheDir()]; }
- (void)onShowOldShaders:(id)sender { (void)sender; [NSWorkspace.sharedWorkspace selectFile:nil inFileViewerRootedAtPath:nivoOldShaderCacheDir()]; }
- (void)onShowNivoFiles:(id)sender { (void)sender; [NSWorkspace.sharedWorkspace selectFile:nil inFileViewerRootedAtPath:nivoSupportDir()]; }
- (void)onOpenLogsClicked:(id)sender { (void)sender; if (self.onOpenLogs) self.onOpenLogs(); }
- (void)onManageBottlesClicked:(id)sender { (void)sender; if (self.onManageBottles) self.onManageBottles(); }
- (void)onChooseLocationClicked:(id)sender { (void)sender; if (self.onChoosePrefixLocation) self.onChoosePrefixLocation(self.hostWindow); }
- (void)onResetLocationClicked:(id)sender { (void)sender; if (self.onResetPrefixLocation) self.onResetPrefixLocation(self.hostWindow); }
- (void)onRevealPath:(NSButton *)sender {
  NSString *p = sender.identifier;
  if (p.length) [NSWorkspace.sharedWorkspace selectFile:nil inFileViewerRootedAtPath:p];
}

@end
