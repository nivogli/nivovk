// Bottles: separate Windows folders, each with its own Steam, stores and games. One is in use at a time, and
// nivoPrefixDir() names it, so everything else works on that one.
// Copyright 2026 Sercan Firat, Nivogli · SPDX-License-Identifier: Apache-2.0
//
// The first bottle is <support>/prefix and has the id "main". The others are <support>/bottles/<id>. The one in use is
// the id in <support>/active_bottle. Every bottle keeps its name in .nivovk-bottle.plist.

#include <copyfile.h>

static NSString *const kMainBottle = @"main";

static NSString *nivoBottlesDir(void) { return [nivoSupportDir() stringByAppendingPathComponent:@"bottles"]; }
static NSString *nivoActiveBottleFile(void) { return [nivoSupportDir() stringByAppendingPathComponent:@"active_bottle"]; }

static BOOL nivoIsRealDir(NSString *p) {
  return [[NSFileManager.defaultManager attributesOfItemAtPath:p error:nil].fileType isEqual:NSFileTypeDirectory];   // a link is none
}

// nil unless `id` is the name of a real folder in bottles/: only such a folder is ever renamed or put in the Trash.
static NSString *nivoOtherBottleDir(NSString *bottle) {
  if (bottle.length != 8 || [bottle rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdef"].invertedSet].location != NSNotFound) return nil;
  NSString *d = [nivoBottlesDir() stringByAppendingPathComponent:bottle];
  return nivoIsRealDir(nivoBottlesDir()) && nivoIsRealDir(d) ? d : nil;
}

static NSString *nivoMainBottleDir(void) { return [nivoSupportDir() stringByAppendingPathComponent:@"prefix"]; }
static NSString *nivoBottleDir(NSString *bottle) { return [bottle isEqual:kMainBottle] ? nivoMainBottleDir() : nivoOtherBottleDir(bottle); }

// A bottle that is gone counts as the first one.
static NSString *nivoActiveBottle(void) {
  NSString *s = [[NSString stringWithContentsOfFile:nivoActiveBottleFile() encoding:NSUTF8StringEncoding error:nil]
                 stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  return s && nivoOtherBottleDir(s) ? s : kMainBottle;
}

static NSString *nivoBottleInfoFile(NSString *dir) { return [dir stringByAppendingPathComponent:@".nivovk-bottle.plist"]; }

static NSString *nivoCleanBottleName(NSString *name) {
  NSString *s = [[name componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet] componentsJoinedByString:@" "];
  s = [s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
  return s.length > 60 ? [s substringToIndex:[s rangeOfComposedCharacterSequenceAtIndex:60].location] : s;
}

// {id, name, dir, created}: the first bottle, then the others by name
static NSArray<NSDictionary *> *nivoBottles(void) {
  NSFileManager *fm = NSFileManager.defaultManager;
  NSMutableArray *out = [NSMutableArray array];
  for (NSString *b in [@[kMainBottle] arrayByAddingObjectsFromArray:[fm contentsOfDirectoryAtPath:nivoBottlesDir() error:nil] ?: @[]]) {
    NSString *dir = nivoBottleDir(b);
    if (!dir) continue;
    NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:nivoBottleInfoFile(dir)];
    NSString *name = [info[@"name"] isKindOfClass:NSString.class] ? nivoCleanBottleName(info[@"name"]) : @"";
    if (!name.length) name = [b isEqual:kMainBottle] ? @"Main" : @"Unnamed";
    NSMutableDictionary *d = [@{@"id": b, @"name": name, @"dir": dir} mutableCopy];
    if ([info[@"created"] isKindOfClass:NSDate.class]) d[@"created"] = info[@"created"];
    [out addObject:d];
  }
  NSArray *rest = [[out subarrayWithRange:NSMakeRange(1, out.count - 1)] sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *x, NSDictionary *y) {
    return [x[@"name"] localizedStandardCompare:y[@"name"]];
  }];
  return [@[out[0]] arrayByAddingObjectsFromArray:rest];
}

static NSDictionary *nivoBottle(NSString *bottle) {
  for (NSDictionary *b in nivoBottles()) if ([b[@"id"] isEqual:bottle]) return b;
  return nil;
}

static BOOL nivoWriteBottleInfo(NSString *dir, NSString *name, NSDate *created) {
  NSMutableDictionary *d = [@{@"name": name} mutableCopy];
  if (created) d[@"created"] = created;
  return [d writeToFile:nivoBottleInfoFile(dir) atomically:YES];
}

static BOOL nivoBottleFail(NSString *__autoreleasing *outMsg, NSString *why) { if (outMsg) *outMsg = why; return NO; }

// The new name, or nil with the reason why not
static NSString *nivoNewBottleName(NSString *name, NSString *exceptBottle, NSString *__autoreleasing *outMsg) {
  NSString *n = nivoCleanBottleName(name ?: @"");
  if (!n.length) { nivoBottleFail(outMsg, @"Enter a name."); return nil; }
  for (NSDictionary *b in nivoBottles())
    if (![b[@"id"] isEqual:exceptBottle ?: @""] && [b[@"name"] localizedCaseInsensitiveCompare:n] == NSOrderedSame) {
      nivoBottleFail(outMsg, [NSString stringWithFormat:@"There already is a bottle named %@.", b[@"name"]]);
      return nil;
    }
  return n;
}

// Any program of this bottle, or of any bottle (nil). Wine's own server ends a few seconds after the last program.
static BOOL nivoBottleBusy(NSString *bottle) {
  for (NSDictionary *b in nivoBottles())
    if ((!bottle || [b[@"id"] isEqual:bottle]) &&
        nivoFindWineProc([b[@"dir"] stringByStandardizingPath], ^BOOL(NSString *exe) { (void)exe; return YES; }, nil)) return YES;
  return NO;
}

static NSString *nivoFreeBottleId(void) {
  for (;;) {
    NSString *b = [NSString stringWithFormat:@"%08x", arc4random()];
    if (![NSFileManager.defaultManager fileExistsAtPath:[nivoBottlesDir() stringByAppendingPathComponent:b]]) return b;
  }
}

static BOOL nivoMakeBottlesDir(NSString *__autoreleasing *outMsg) {
  NSError *err = nil;
  if (![NSFileManager.defaultManager createDirectoryAtPath:nivoBottlesDir() withIntermediateDirectories:YES attributes:nil error:&err])
    return nivoBottleFail(outMsg, err.localizedDescription);
  return nivoIsRealDir(nivoBottlesDir()) || nivoBottleFail(outMsg, @"NivoVK's bottles folder is a link. Replace it with a normal folder first.");
}

// Wine's server outlives the last program and writes the registry when it ends.
static void nivoEndBottleServer(NSString *dir) {
  NSString *wine = nivoFindWine();
  NSString *server = [wine.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"wineserver"];
  if (!wine || ![NSFileManager.defaultManager isExecutableFileAtPath:server] ||
      ![NSFileManager.defaultManager fileExistsAtPath:[dir stringByAppendingPathComponent:@"system.reg"]]) return;
  NSMutableDictionary *env = [NSProcessInfo.processInfo.environment mutableCopy];
  env[@"WINEPREFIX"] = dir;
  nivoRunTask(server, @[@"-k"], env, nil);
  nivoRunTask(server, @[@"-w"], env, nil);
}

// An empty bottle. Wine and Steam are set up in it at its first use, like after installing NivoVK.
static NSString *nivoCreateBottle(NSString *name, NSString *__autoreleasing *outMsg) {
  NSString *n = nivoNewBottleName(name, nil, outMsg);
  if (!n || !nivoMakeBottlesDir(outMsg)) return nil;
  NSString *b = nivoFreeBottleId(), *dir = [nivoBottlesDir() stringByAppendingPathComponent:b];
  NSError *err = nil;
  if (![NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:NO attributes:nil error:&err] ||
      !nivoWriteBottleInfo(dir, n, NSDate.date)) {
    nivoBottleFail(outMsg, err.localizedDescription ?: @"The new bottle could not be written.");
    return nil;
  }
  return b;
}

// Everything in it, as an APFS clone: done in seconds, and the copy takes space only for what changes later.
// Links stay links, so the Mac's own folders behind them are not copied. COPYFILE_CLONE would make a real copy of tens of
// gigabytes where a disk can't clone, so that is checked first.
static BOOL nivoCanClone(NSString *from, NSString *to) {
  id can = nil, a = nil, b = nil;
  NSURL *f = [NSURL fileURLWithPath:from], *t = [NSURL fileURLWithPath:to];
  return [f getResourceValue:&can forKey:NSURLVolumeSupportsFileCloningKey error:nil] && [can boolValue] &&
         [f getResourceValue:&a forKey:NSURLVolumeIdentifierKey error:nil] && [t getResourceValue:&b forKey:NSURLVolumeIdentifierKey error:nil] && [a isEqual:b];
}

static NSString *nivoDuplicateBottle(NSString *bottle, NSString *name, NSString *__autoreleasing *outMsg) {
  NSString *src = nivoBottleDir(bottle), *n = nivoNewBottleName(name, nil, outMsg);
  if (!n) return nil;
  if (!src || !nivoIsRealDir(src)) { nivoBottleFail(outMsg, @"This bottle is not a normal folder, so it can't be duplicated."); return nil; }
  if (nivoBottleBusy(bottle)) { nivoBottleFail(outMsg, @"A program is running in this bottle. Quit your game, Steam and the other store apps first."); return nil; }
  if (!nivoMakeBottlesDir(outMsg)) return nil;
  nivoEndBottleServer(src);
  NSString *b = nivoFreeBottleId(), *part = [nivoBottlesDir() stringByAppendingPathComponent:[@".copy-" stringByAppendingString:b]];
  if (!nivoCanClone(src, nivoBottlesDir())) {
    nivoBottleFail(outMsg, @"The disk can't make instant copies. NivoVK needs an APFS disk for this.");
    return nil;
  }
  if (copyfile(src.fileSystemRepresentation, part.fileSystemRepresentation, NULL, COPYFILE_CLONE | COPYFILE_ACL | COPYFILE_RECURSIVE) != 0) {
    nivoBottleFail(outMsg, [NSString stringWithFormat:@"The copy failed: %s.", strerror(errno)]);
    [NSFileManager.defaultManager removeItemAtPath:part error:nil];   // our own unfinished copy
    return nil;
  }
  NSError *err = nil;
  if (nivoWriteBottleInfo(part, n, NSDate.date) &&
      [NSFileManager.defaultManager moveItemAtPath:part toPath:[nivoBottlesDir() stringByAppendingPathComponent:b] error:&err]) return b;
  [NSFileManager.defaultManager removeItemAtPath:part error:nil];   // our own new clone
  nivoBottleFail(outMsg, err.localizedDescription ?: @"The copy could not be finished.");
  return nil;
}

static BOOL nivoRenameBottle(NSString *bottle, NSString *name, NSString *__autoreleasing *outMsg) {
  NSDictionary *b = nivoBottle(bottle);
  NSString *n = nivoNewBottleName(name, bottle, outMsg);
  if (!n) return NO;
  if (!b || ![NSFileManager.defaultManager fileExistsAtPath:b[@"dir"]]) return nivoBottleFail(outMsg, @"This bottle does not exist yet.");
  return nivoWriteBottleInfo(b[@"dir"], n, b[@"created"]) || nivoBottleFail(outMsg, @"The name could not be saved.");
}

// Only while nothing runs in any bottle: NivoVK follows the programs of the bottle in use and would lose sight of others.
static BOOL nivoUseBottle(NSString *bottle, NSString *__autoreleasing *outMsg) {
  const char *env = getenv("NIVOVK_PREFIX");
  if (env && env[0]) return nivoBottleFail(outMsg, @"NIVOVK_PREFIX is set and decides which Windows folder NivoVK uses.");
  if (!nivoBottleDir(bottle)) return nivoBottleFail(outMsg, @"This bottle is gone.");
  if ([nivoActiveBottle() isEqual:bottle]) return YES;
  if (nivoBottleBusy(nil)) return nivoBottleFail(outMsg, @"A Windows program is still running. Quit your game, Steam and the other store apps first.");
  nivoEndBottleServer(nivoPrefixDir());
  NSError *err = nil;
  return [bottle writeToFile:nivoActiveBottleFile() atomically:YES encoding:NSUTF8StringEncoding error:&err] || nivoBottleFail(outMsg, err.localizedDescription);
}

// Never the first one or the one in use, and never deleted for good.
static BOOL nivoTrashBottle(NSString *bottle, NSString *__autoreleasing *outMsg) {
  NSString *dir = nivoOtherBottleDir(bottle);
  if (!dir) return nivoBottleFail(outMsg, [bottle isEqual:kMainBottle] ? @"The first bottle can't be deleted." : @"This bottle is gone.");
  if ([nivoActiveBottle() isEqual:bottle] || [[dir stringByStandardizingPath] isEqual:[nivoPrefixDir() stringByStandardizingPath]])
    return nivoBottleFail(outMsg, @"This bottle is in use. Use another one first.");
  if (nivoBottleBusy(bottle)) return nivoBottleFail(outMsg, @"A program is still running in this bottle.");
  nivoEndBottleServer(dir);
  // In the Trash it should be recognisable, so it gets its name first
  NSString *name = [[nivoBottle(bottle)[@"name"] stringByReplacingOccurrencesOfString:@"/" withString:@"-"] stringByReplacingOccurrencesOfString:@":" withString:@"-"];
  NSString *named = [nivoBottlesDir() stringByAppendingPathComponent:[NSString stringWithFormat:@"NivoVK bottle %@ %@", name, bottle]];
  NSFileManager *fm = NSFileManager.defaultManager;
  NSError *err = nil;
  if (![fm moveItemAtPath:dir toPath:named error:&err]) return nivoBottleFail(outMsg, err.localizedDescription);
  if ([fm trashItemAtURL:[NSURL fileURLWithPath:named] resultingItemURL:nil error:&err]) return YES;
  [fm moveItemAtPath:named toPath:dir error:nil];
  return nivoBottleFail(outMsg, err.localizedDescription);
}

// The bottle a file is in, nil when it is in none (a game added from somewhere else on the Mac)
static NSString *nivoBottleOfFile(NSString *path) {
  for (NSDictionary *b in nivoBottles())
    if ([path.stringByStandardizingPath hasPrefix:[[b[@"dir"] stringByStandardizingPath] stringByAppendingString:@"/"]]) return b[@"id"];
  return nil;
}

// Games added by hand carry their path. The copy gets entries of its own, with the same settings. The caller saves cfg.
static void nivoCopyBottleGames(NSMutableDictionary *cfg, NSString *from, NSString *to) {
  NSString *src = [nivoBottleDir(from) stringByStandardizingPath], *dst = nivoBottleDir(to);
  if (!src || !dst || ![cfg[@"custom_games"] isKindOfClass:NSArray.class]) return;
  for (NSDictionary *g in [cfg[@"custom_games"] copy]) {
    if (![g isKindOfClass:NSDictionary.class] || ![g[@"exe"] isKindOfClass:NSString.class] || ![g[@"name"] isKindOfClass:NSString.class]) continue;
    NSString *exe = [g[@"exe"] stringByStandardizingPath];
    if (![exe hasPrefix:[src stringByAppendingString:@"/"]]) continue;
    NSString *b = nivoAddCustomGame(cfg, g[@"name"], [dst stringByAppendingString:[exe substringFromIndex:src.length]]);
    id p = [cfg[@"games"] isKindOfClass:NSDictionary.class] && [g[@"appid"] isKindOfClass:NSString.class] ? cfg[@"games"][g[@"appid"]] : nil;
    if ([p isKindOfClass:NSDictionary.class]) nivoGameProfile(cfg, b), cfg[@"games"][b] = [p mutableCopy];
  }
}

static NSArray<NSDictionary *> *nivoCustomGamesIn(NSString *dir) {
  NSMutableArray *out = [NSMutableArray array];
  id all = nivoLoadConfig()[@"custom_games"];
  for (NSDictionary *g in [all isKindOfClass:NSArray.class] ? all : @[])
    if ([g isKindOfClass:NSDictionary.class] && [g[@"name"] isKindOfClass:NSString.class] && [g[@"exe"] isKindOfClass:NSString.class] &&
        [[g[@"exe"] stringByStandardizingPath] hasPrefix:[dir.stringByStandardizingPath stringByAppendingString:@"/"]]) [out addObject:g];
  return out;
}

// {stores, games}: names for the overview, read from the folders without starting anything
static NSDictionary *nivoBottleContents(NSString *dir) {
  NSFileManager *fm = NSFileManager.defaultManager;
  NSString *c = [dir stringByAppendingPathComponent:@"drive_c"];
  NSMutableArray *stores = [NSMutableArray array];
  NSMutableSet *games = [NSMutableSet set];
  for (NSArray *s in @[@[@"Steam", @"Program Files (x86)/Steam/steam.exe"], @[@"Epic Games", @"Program Files (x86)/Epic Games/Launcher"],
                       @[@"Epic Games", @"Program Files/Epic Games/Launcher"], @[@"GOG Galaxy", @"Program Files (x86)/GOG Galaxy/GalaxyClient.exe"],
                       @[@"GOG Galaxy", @"Program Files/GOG Galaxy/GalaxyClient.exe"], @[@"Battle.net", @"Program Files (x86)/Battle.net/Battle.net.exe"]])
    if (![stores containsObject:s[0]] && [fm fileExistsAtPath:[c stringByAppendingPathComponent:s[1]]]) [stores addObject:s[0]];
  NSString *sa = [c stringByAppendingPathComponent:@"Program Files (x86)/Steam/steamapps"];
  NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"\"name\"\\s+\"([^\"\\n]{1,200})\"" options:0 error:nil];
  for (NSString *f in [fm contentsOfDirectoryAtPath:sa error:nil]) {
    if (![f hasPrefix:@"appmanifest_"] || ![f hasSuffix:@".acf"] || [f isEqual:@"appmanifest_228980.acf"]) continue;   // Steam's own runtimes
    NSString *t = [NSString stringWithContentsOfFile:[sa stringByAppendingPathComponent:f] encoding:NSUTF8StringEncoding error:nil];
    NSTextCheckingResult *m = t ? [re firstMatchInString:t options:0 range:NSMakeRange(0, t.length)] : nil;
    if (m) [games addObject:[t substringWithRange:[m rangeAtIndex:1]]];
  }
  for (NSDictionary *g in nivoCustomGamesIn(dir)) [games addObject:g[@"name"]];
  return @{@"stores": stores, @"games": [games.allObjects sortedArrayUsingSelector:@selector(localizedStandardCompare:)]};
}
