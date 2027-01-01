// The Bottles window: a list of all bottles, and what is in the selected one
// Copyright 2026 Sercan Firat, Nivogli · SPDX-License-Identifier: Apache-2.0

@interface NivoBottlesWindow : NSObject <NSTableViewDataSource, NSTableViewDelegate>
- (instancetype)initWithApp:(NivoLauncherApp *)app;
- (void)show;
@end

@interface NivoLauncherApp (BottlesPrivate)
- (NSString *)whyNoBottleChange;
- (NSString *)gamesFromBottle:(NSString *)from to:(NSString *)to;
- (void)bottleChanged;
@end

@implementation NivoBottlesWindow {
  __weak NivoLauncherApp *app;
  NSWindow *w;
  NSTableView *table;
  NSArray<NSDictionary *> *list;
  NSMutableDictionary<NSString *, NSNumber *> *sizes;   // by id, once counted
  NSMutableSet<NSString *> *counting;
  NSTextField *lbName, *lbState, *capGames, *capSize, *capTools;
  NSButton *btnUse, *btnRename, *btnCopy, *btnTrash;
  NSPopUpButton *popTools;
  NSProgressIndicator *spin;
  NSString *working;   // what is being done, nil when idle
}

- (instancetype)initWithApp:(NivoLauncherApp *)a {
  if (!(self = [super init])) return nil;
  app = a;
  sizes = [NSMutableDictionary dictionary];
  counting = [NSMutableSet set];
  return self;
}

- (NSButton *)button:(NSString *)title action:(SEL)a { return [NSButton buttonWithTitle:title target:self action:a]; }

- (void)build {
  w = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 760, 420)
                                  styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable
                                    backing:NSBackingStoreBuffered defer:YES];
  w.title = @"Bottles";
  w.releasedWhenClosed = NO;

  table = [[NSTableView alloc] init];
  table.style = NSTableViewStyleInset;
  table.headerView = nil;
  table.rowHeight = 44;
  table.allowsEmptySelection = NO;
  [table addTableColumn:[[NSTableColumn alloc] initWithIdentifier:@"name"]];
  table.dataSource = self;
  table.delegate = self;
  table.accessibilityLabel = @"Bottles";
  NSScrollView *scroll = [[NSScrollView alloc] init];
  scroll.documentView = table;
  scroll.hasVerticalScroller = YES;
  scroll.borderType = NSBezelBorder;
  scroll.translatesAutoresizingMaskIntoConstraints = NO;
  NSButton *add = [self button:@"New Bottle…" action:@selector(onNew:)];
  NSStackView *left = nuiStack(NSUserInterfaceLayoutOrientationVertical, 10, @[scroll, add]);

  lbName = nuiLabel(@"", 17, NSFontWeightSemibold, nil);
  lbName.lineBreakMode = NSLineBreakByTruncatingTail;
  lbState = nuiCaption(@"");
  capGames = nuiCaption(@"");
  capSize = nuiCaption(@"");
  capTools = nuiCaption(@"");
  btnUse = [self button:@"Use This Bottle" action:@selector(onUse:)];
  btnUse.keyEquivalent = @"\r";
  btnRename = [self button:@"Rename…" action:@selector(onRename:)];
  btnCopy = [self button:@"Duplicate…" action:@selector(onDuplicate:)];
  btnTrash = [self button:@"Move to Trash…" action:@selector(onTrash:)];
  popTools = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:YES];
  [popTools addItemWithTitle:@"Open"];
  for (NSArray *t in @[@[@"Wine Settings", @"winecfg"], @[@"Task Manager", @"taskmgr"], @[@"Registry Editor", @"regedit"], @[@"Uninstall Programs", @"uninstaller"]]) {
    [popTools addItemWithTitle:t[0]];
    popTools.lastItem.representedObject = t[1];
    popTools.lastItem.target = self;
    popTools.lastItem.action = @selector(onTool:);
  }
  spin = [[NSProgressIndicator alloc] init];
  spin.style = NSProgressIndicatorStyleSpinning;
  spin.controlSize = NSControlSizeSmall;
  spin.displayedWhenStopped = NO;

  NSView *card = [app groupWithRows:@[
    [app rowTitle:@"Stores and games" caption:capGames control:[[NSView alloc] init]],
    [app rowTitle:@"Windows drive C:" caption:capSize control:[self button:@"Show in Finder" action:@selector(onShow:)]],
    [app rowTitle:@"Windows tools" caption:capTools control:popTools],
    [app rowTitle:@"Copy" caption:nuiCaption(@"With all games, saves and sign-ins. Takes seconds, and space only for what changes later. Useful before you try something risky.") control:btnCopy],
  ]];
  NSTextField *note = nuiCaption(@"Windows' Documents, Desktop and Downloads are the ones of your Mac. All bottles share them, with the saves that games keep there.");
  NSStackView *title = nuiStack(NSUserInterfaceLayoutOrientationHorizontal, 8, @[lbName, spin]);
  NSStackView *buttons = nuiStack(NSUserInterfaceLayoutOrientationHorizontal, 8, @[btnUse, btnRename, btnTrash]);
  NSStackView *right = nuiStack(NSUserInterfaceLayoutOrientationVertical, 10, @[title, lbState, card, note, buttons]);
  [right setCustomSpacing:2 afterView:title];

  NSView *v = w.contentView;
  [v addSubview:left];
  [v addSubview:right];
  [NSLayoutConstraint activateConstraints:@[
    [left.leadingAnchor constraintEqualToAnchor:v.leadingAnchor constant:20],
    [left.topAnchor constraintEqualToAnchor:v.topAnchor constant:20],
    [left.bottomAnchor constraintEqualToAnchor:v.bottomAnchor constant:-20],
    [scroll.widthAnchor constraintEqualToConstant:220],
    [right.leadingAnchor constraintEqualToAnchor:left.trailingAnchor constant:20],
    [right.trailingAnchor constraintEqualToAnchor:v.trailingAnchor constant:-20],
    [right.topAnchor constraintEqualToAnchor:v.topAnchor constant:20],
    [right.bottomAnchor constraintLessThanOrEqualToAnchor:v.bottomAnchor constant:-20],
    [right.widthAnchor constraintEqualToConstant:480],
    [card.widthAnchor constraintEqualToAnchor:right.widthAnchor],
    [note.widthAnchor constraintEqualToAnchor:right.widthAnchor],
    [v.heightAnchor constraintGreaterThanOrEqualToConstant:420],
  ]];
}

- (void)show {
  if (!w) { [self build]; [self reload:nivoActiveBottle()]; [w layoutIfNeeded]; [w center]; }
  else [self reload:nil];
  [w makeKeyAndOrderFront:nil];
}

- (NSDictionary *)selected { return table.selectedRow >= 0 && table.selectedRow < (NSInteger)list.count ? list[(NSUInteger)table.selectedRow] : nil; }

- (void)reload:(NSString *)select {
  NSString *want = select ?: [self selected][@"id"];
  list = nivoBottles();
  [table reloadData];
  NSUInteger row = [list indexOfObjectPassingTest:^BOOL(NSDictionary *b, NSUInteger i, BOOL *stop) { (void)i; (void)stop; return [b[@"id"] isEqual:want]; }];
  [table selectRowIndexes:[NSIndexSet indexSetWithIndex:row == NSNotFound ? 0 : row] byExtendingSelection:NO];
  [self showSelected];
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)t { (void)t; return (NSInteger)list.count; }

- (NSView *)tableView:(NSTableView *)t viewForTableColumn:(NSTableColumn *)c row:(NSInteger)row {
  (void)t; (void)c;
  NSDictionary *b = list[(NSUInteger)row];
  BOOL used = [b[@"id"] isEqual:nivoActiveBottle()];
  NSTextField *n = nuiLabel(b[@"name"], 13, used ? NSFontWeightSemibold : NSFontWeightRegular, nil);
  n.lineBreakMode = NSLineBreakByTruncatingTail;
  [n setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
  NSStackView *s = nuiStack(NSUserInterfaceLayoutOrientationVertical, 1, used ? @[n, nuiCaption(@"In use")] : @[n]);
  NSTableCellView *cell = [[NSTableCellView alloc] init];
  [cell addSubview:s];
  [NSLayoutConstraint activateConstraints:@[
    [s.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor constant:4],
    [s.trailingAnchor constraintEqualToAnchor:cell.trailingAnchor constant:-4],
    [s.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor],
  ]];
  return cell;
}

- (void)tableViewSelectionDidChange:(NSNotification *)n { (void)n; [self showSelected]; }

- (void)showSelected {
  NSDictionary *b = [self selected];
  if (!b) return;
  NSString *bottle = b[@"id"], *dir = b[@"dir"];
  BOOL used = [bottle isEqual:nivoActiveBottle()], first = [bottle isEqual:kMainBottle], exists = nivoIsRealDir(dir), idle = !working;
  BOOL ready = [NSFileManager.defaultManager fileExistsAtPath:[dir stringByAppendingPathComponent:@"system.reg"]];
  lbName.stringValue = b[@"name"];
  NSString *made = b[@"created"] ? [@"Created " stringByAppendingString:[NSDateFormatter localizedStringFromDate:b[@"created"] dateStyle:NSDateFormatterMediumStyle timeStyle:NSDateFormatterNoStyle]] : nil;
  lbState.stringValue = working ?: [[used ? @[@"In use"] : @[] arrayByAddingObjectsFromArray:made ? @[made] : first ? @[@"The first bottle"] : @[]] componentsJoinedByString:@" · "];
  capTools.stringValue = used ? @"For this bottle's Windows." : @"Use this bottle first to open them.";
  btnUse.hidden = used;
  btnUse.enabled = idle;
  btnRename.enabled = idle && exists;
  btnCopy.enabled = idle && ready;
  btnTrash.hidden = first;
  btnTrash.enabled = idle && !used;
  popTools.enabled = idle && used && ready;
  if (working) [spin startAnimation:nil]; else [spin stopAnimation:nil];
  NSNumber *size = sizes[bottle];
  capSize.stringValue = !ready ? @"Set up when you first use it." : size ? [NSByteCountFormatter stringFromByteCount:size.longLongValue countStyle:NSByteCountFormatterCountStyleFile] : @"Counting…";
  capGames.stringValue = ready ? @"…" : @"Nothing yet.";
  if (!ready) return;
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSDictionary *in = nivoBottleContents(dir);
    dispatch_async(dispatch_get_main_queue(), ^{
      if (![[self selected][@"id"] isEqual:bottle]) return;
      NSArray *g = in[@"games"], *some = g.count > 6 ? [g subarrayWithRange:NSMakeRange(0, 6)] : g;
      NSString *s = [in[@"stores"] count] ? [in[@"stores"] componentsJoinedByString:@", "] : @"No store";
      if (g.count) s = [s stringByAppendingFormat:@"\n%@%@", [some componentsJoinedByString:@", "], g.count > 6 ? [NSString stringWithFormat:@" and %lu more", (unsigned long)(g.count - 6)] : @""];
      self->capGames.stringValue = s;
    });
  });
  if (size || [counting containsObject:bottle]) return;
  [counting addObject:bottle];
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
    unsigned long long n = nivoDiskUse(dir);
    dispatch_async(dispatch_get_main_queue(), ^{
      [self->counting removeObject:bottle];
      self->sizes[bottle] = @(n);
      if ([[self selected][@"id"] isEqual:bottle]) [self showSelected];
    });
  });
}

// ---- Actions --------------------------------------------------------------------------------

- (void)fail:(NSString *)why title:(NSString *)title { [app showError:why title:title in:w]; }

// Runs `work` off the main thread. It returns the bottle to select, or nil with a reason.
- (void)doing:(NSString *)text failed:(NSString *)title work:(NSString *(^)(NSString *__autoreleasing *))work then:(void (^)(NSString *))then {
  if (working) return;
  working = text;
  [self showSelected];
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSString *msg = nil, *b = work(&msg);
    dispatch_async(dispatch_get_main_queue(), ^{
      self->working = nil;
      if (b && then) then(b);
      [self reload:b];
      if (!b) [self fail:msg title:title];
    });
  });
}

- (void)askName:(NSString *)title text:(NSString *)text name:(NSString *)name button:(NSString *)button then:(void (^)(NSString *))then {
  NSAlert *al = [[NSAlert alloc] init];
  al.messageText = title;
  al.informativeText = text;
  NSTextField *f = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 260, 24)];
  f.stringValue = name;
  f.accessibilityLabel = @"Name";
  al.accessoryView = f;
  [al addButtonWithTitle:button];
  [al addButtonWithTitle:@"Cancel"];
  al.window.initialFirstResponder = f;
  [al beginSheetModalForWindow:w completionHandler:^(NSModalResponse r) {
    if (r == NSAlertFirstButtonReturn) dispatch_async(dispatch_get_main_queue(), ^{ then(f.stringValue); });   // once this sheet is gone
  }];
}

- (void)onNew:(id)sender {
  (void)sender;
  if (working) return;
  [self askName:@"New bottle" text:@"An empty Windows folder with its own stores, games and settings of Windows. Steam is installed when you first use it." name:@"" button:@"Create"
           then:^(NSString *n) {
    [self doing:@"Creating…" failed:@"The bottle could not be created" work:^NSString *(NSString *__autoreleasing *m) { return nivoCreateBottle(n, m); } then:nil];
  }];
}

- (void)onDuplicate:(id)sender {
  (void)sender;
  NSDictionary *b = [self selected];
  if (!b || working) return;
  NSString *why = [b[@"id"] isEqual:nivoActiveBottle()] ? [app whyNoBottleChange] : nil;
  if (why) { [self fail:why title:@"NivoVK is busy"]; return; }
  [self askName:[NSString stringWithFormat:@"Duplicate %@?", b[@"name"]]
           text:@"The copy is signed in to the same accounts. Games on other disks are not copied: both bottles use the same files there."
           name:[b[@"name"] stringByAppendingString:@" copy"] button:@"Duplicate" then:^(NSString *n) {
    [self doing:@"Copying…" failed:@"The bottle could not be duplicated" work:^NSString *(NSString *__autoreleasing *m) { return nivoDuplicateBottle(b[@"id"], n, m); }
           then:^(NSString *new) { [self->app gamesFromBottle:b[@"id"] to:new]; }];
  }];
}

- (void)onRename:(id)sender {
  (void)sender;
  NSDictionary *b = [self selected];
  if (!b || working) return;
  [self askName:@"Rename bottle" text:@"" name:b[@"name"] button:@"Rename" then:^(NSString *n) {
    NSString *m = nil;
    if (nivoRenameBottle(b[@"id"], n, &m)) { [self reload:b[@"id"]]; [self->app bottleChanged]; }
    else [self fail:m title:@"The bottle could not be renamed"];
  }];
}

- (void)onUse:(id)sender {
  (void)sender;
  NSDictionary *b = [self selected];
  NSString *why = [app whyNoBottleChange];
  if (why) { [self fail:why title:@"NivoVK is busy"]; return; }
  [self doing:@"Switching…" failed:@"The bottle could not be changed"
         work:^NSString *(NSString *__autoreleasing *m) { return nivoUseBottle(b[@"id"], m) ? b[@"id"] : nil; } then:^(NSString *n) { (void)n; [self->app bottleChanged]; }];
}

- (void)onTrash:(id)sender {
  (void)sender;
  NSDictionary *b = [self selected];
  if (!b || working) return;
  NSAlert *al = [[NSAlert alloc] init];
  al.messageText = [NSString stringWithFormat:@"Move %@ to the Trash?", b[@"name"]];
  al.informativeText = @"With all its stores, games and the saves in it. Until you empty the Trash you can take the folder out again. Your Mac's Documents folder is not touched.";
  [al addButtonWithTitle:@"Move to Trash"].hasDestructiveAction = YES;
  [al addButtonWithTitle:@"Cancel"];
  [al beginSheetModalForWindow:w completionHandler:^(NSModalResponse r) {
    if (r != NSAlertFirstButtonReturn) return;
    [self doing:@"Moving to the Trash…" failed:@"The bottle could not be moved to the Trash"
           work:^NSString *(NSString *__autoreleasing *m) { return nivoTrashBottle(b[@"id"], m) ? nivoActiveBottle() : nil; } then:nil];
  }];
}

- (void)onShow:(id)sender {
  (void)sender;
  NSString *dir = [self selected][@"dir"], *c = [dir stringByAppendingPathComponent:@"drive_c"];
  BOOL ready = [NSFileManager.defaultManager fileExistsAtPath:c];
  if (ready || nivoIsRealDir(dir)) [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:ready ? c : dir]];
}

- (void)onTool:(NSMenuItem *)item {
  NSString *tool = item.representedObject, *wine = nivoFindWine(), *why = [app whyNoBottleChange];
  if (!wine || why) { [self fail:why ?: @"Mach9 Wine is not installed yet." title:@"The tool could not be opened"]; return; }
  if (![[self selected][@"id"] isEqual:nivoActiveBottle()]) return;
  NSString *availErr = nil;
  if (!nivoPrefixAvailable(&availErr)) { [self fail:availErr title:@"External drive not connected"]; return; }
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ nivoRunWine(wine, @[tool]); });
}

@end

@implementation NivoLauncherApp (Bottles)

- (void)onBottles:(id)sender {
  (void)sender;
  if (!bottlesWin) bottlesWin = [[NivoBottlesWindow alloc] initWithApp:self];
  [bottlesWin show];
}

// Everything that works in the bottle in use has to be done first.
- (NSString *)whyNoBottleChange {
  if (gettingWine || launching || stopping || askingStop || updating || installing) return @"Wait until NivoVK has finished what it is doing.";
  if (importing || uninstallingStore) return @"Wait until the game is copied or the store app is removed.";
  for (NSString *k in addonBusy) if (addonBusy[k].length) return @"Wait until the add-on is installed.";
  return nil;
}

- (NSString *)gamesFromBottle:(NSString *)from to:(NSString *)to {
  nivoCopyBottleGames(cfg, from, to);
  nivoSaveConfig(cfg);
  return to;
}

- (void)bottleChanged {
  runningAppid = nil;
  runningLocalAppids = nil;
  [self refreshSubtitle];
  [self refreshSteamItem];
  [self refreshGamesSelecting:nil automatic:NO];
  [self refreshState];
}

@end
