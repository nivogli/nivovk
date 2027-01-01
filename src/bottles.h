// Bottles: separate Windows folders, each with its own Steam, stores and games. One is in use at a time, and
// nivoPrefixDir() names it, so everything else works on that one.
// Copyright 2026 Sercan Firat, Nivogli · SPDX-License-Identifier: Apache-2.0
//
// The first bottle is <support>/prefix and has the id "main". The others are <support>/bottles/<id>. The one in use is
// the id in <support>/active_bottle. Every bottle keeps its name in .nivovk-bottle.plist.

#include <copyfile.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <unistd.h>

static NSString *const kMainBottle = @"main";
static NSString *const kVolumesPrefix = @"/Volumes/";
static NSString *const kDefaultExternalFolderName = @"NivoVK";
static const NSUInteger kVolumeRootComponentCount = 3;   // @[@"/", @"Volumes", @"<Drive>"]

static NSString *nivoPrefixEnvOverride(void) {
  const char *env = getenv("NIVOVK_PREFIX");
  return (env && env[0]) ? @(env) : nil;
}

// Extracts "/Volumes/<Drive>" for paths under /Volumes/, or nil for other paths.
static NSString *nivoVolumeMountRoot(NSString *path) {
  if (![path hasPrefix:kVolumesPrefix]) return nil;
  NSArray<NSString *> *comps = path.pathComponents;
  if (comps.count < kVolumeRootComponentCount) return nil;
  return [@"/Volumes" stringByAppendingPathComponent:comps[kVolumeRootComponentCount - 1]];
}

// YES when `path` is a bare external volume root ("/Volumes/<Drive>").
static BOOL nivoIsVolumeRoot(NSString *path) {
  return [path hasPrefix:kVolumesPrefix] && path.pathComponents.count == kVolumeRootComponentCount;
}

static NSString *nivoBottlesDir(void) { return [nivoSupportDir() stringByAppendingPathComponent:@"bottles"]; }
static NSString *nivoActiveBottleFile(void) { return [nivoSupportDir() stringByAppendingPathComponent:@"active_bottle"]; }
static NSString *nivoPrefixLocationFile(void) { return [nivoSupportDir() stringByAppendingPathComponent:@"prefix_location.plist"]; }
static NSString *nivoActivePrefixFile(void) { return [nivoSupportDir() stringByAppendingPathComponent:@"active_prefix"]; }

static BOOL nivoIsRealDir(NSString *p) {
  return [[NSFileManager.defaultManager attributesOfItemAtPath:p error:nil].fileType isEqual:NSFileTypeDirectory];   // a link is none
}

static NSDictionary *nivoPrefixLocationInfo(void) {
  NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:nivoPrefixLocationFile()];
  if (![d isKindOfClass:NSDictionary.class] || ![d[@"path"] isKindOfClass:NSString.class] || ![d[@"path"] length]) return nil;
  return d;
}

static NSString *nivoDefaultMainBottleDir(void) { return [nivoSupportDir() stringByAppendingPathComponent:@"prefix"]; }

// nil unless `id` is the name of a real folder in bottles/: only such a folder is ever renamed or put in the Trash.
static NSString *nivoOtherBottleDir(NSString *bottle) {
  if (bottle.length != 8 || [bottle rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdef"].invertedSet].location != NSNotFound) return nil;
  NSString *d = [nivoBottlesDir() stringByAppendingPathComponent:bottle];
  return nivoIsRealDir(nivoBottlesDir()) && nivoIsRealDir(d) ? d : nil;
}

static NSString *nivoMainBottleDir(void) {
  NSDictionary *loc = nivoPrefixLocationInfo();
  if (loc) return [loc[@"path"] stringByStandardizingPath];
  return nivoDefaultMainBottleDir();
}
static NSString *nivoBottleDir(NSString *bottle) { return [bottle isEqual:kMainBottle] ? nivoMainBottleDir() : nivoOtherBottleDir(bottle); }

static void nivoWriteActivePrefix(void) {
  if (nivoPrefixEnvOverride()) return;   // never persist a transient env override
  NSString *dir = nivoPrefixDir();
  if (dir.length) {
    [NSFileManager.defaultManager createDirectoryAtPath:nivoSupportDir() withIntermediateDirectories:YES attributes:nil error:nil];
    [dir writeToFile:nivoActivePrefixFile() atomically:YES encoding:NSUTF8StringEncoding error:nil];
  }
}

// Checks every existing component along raw `path` (from `/` downward) and returns YES if any is a symlink or `..`.
static BOOL nivoPathHasSymlinkComponent(NSString *path) {
  if (!path.length || ![path hasPrefix:@"/"]) return YES;
  NSArray<NSString *> *parts = [path pathComponents];
  NSString *cur = @"";
  for (NSString *part in parts) {
    if ([part isEqualToString:@"/"]) { cur = @"/"; continue; }
    if ([part isEqualToString:@".."] || [part isEqualToString:@"."]) return YES;
    cur = [cur isEqualToString:@"/"] ? [@"/" stringByAppendingString:part] : [cur stringByAppendingPathComponent:part];
    struct stat st;
    if (lstat(cur.fileSystemRepresentation, &st) != 0) break;   // remaining suffix does not exist yet
    if (S_ISLNK(st.st_mode)) return YES;
  }
  return NO;
}

static NSString *nivoNearestExistingDir(NSString *path) {
  NSString *cur = [path stringByStandardizingPath];
  while (cur.length > 0) {
    struct stat st;
    if (lstat(cur.fileSystemRepresentation, &st) == 0) {
      return S_ISDIR(st.st_mode) ? cur : nil;
    }
    NSString *parent = cur.stringByDeletingLastPathComponent;
    if ([parent isEqualToString:cur]) break;
    cur = parent;
  }
  return nil;
}

static NSString *nivoVolumeUUIDForPath(NSString *path, NSString *__autoreleasing *outName) {
  NSString *probe = nivoNearestExistingDir(path);
  if (!probe.length) return nil;
  NSURL *u = [NSURL fileURLWithPath:probe];
  NSString *uuid = nil, *name = nil;
  [u getResourceValue:&uuid forKey:NSURLVolumeUUIDStringKey error:nil];
  [u getResourceValue:&name forKey:NSURLVolumeNameKey error:nil];
  if (outName) *outName = [name isKindOfClass:NSString.class] ? name : nil;
  return [uuid isKindOfClass:NSString.class] && uuid.length ? uuid : nil;
}

static BOOL nivoDirIsEffectivelyEmpty(NSString *dir) {
  NSFileManager *fm = NSFileManager.defaultManager;
  NSArray<NSString *> *items = [fm contentsOfDirectoryAtPath:dir error:nil];
  if (!items) return NO;
  for (NSString *f in items) {
    if ([f isEqualToString:@".DS_Store"] || [f isEqualToString:@".localized"]) continue;
    return NO;
  }
  return YES;
}

// YES when the main prefix has no existing Wine/Steam install (never moves an existing install).
static BOOL nivoMainPrefixIsEmpty(void) {
  NSString *dir = nivoMainBottleDir();
  if (![NSFileManager.defaultManager fileExistsAtPath:dir]) return YES;
  return nivoDirIsEffectivelyEmpty(dir);
}

static BOOL nivoCheckApfsWritable(NSString *probe, NSString *label, NSString *__autoreleasing *outErr) {
  struct statfs sfs;
  if (statfs(probe.fileSystemRepresentation, &sfs) != 0 || strcmp(sfs.f_fstypename, "apfs") != 0) {
    if (outErr) *outErr = label.length
      ? [NSString stringWithFormat:@"The drive (%@) is not APFS-formatted. NivoVK requires APFS for Windows folders.", label]
      : @"NivoVK requires an APFS-formatted drive for Windows folders (ExFAT/FAT32/NTFS are not supported).";
    return NO;
  }
  if ((sfs.f_flags & MNT_RDONLY) != 0 || access(probe.fileSystemRepresentation, W_OK) != 0) {
    if (outErr) *outErr = label.length
      ? [NSString stringWithFormat:@"The drive (%@) is read-only or not writable.", label]
      : @"The chosen drive is read-only or not writable.";
    return NO;
  }
  return YES;
}

static BOOL nivoDriveMissing(NSString *name, NSString *__autoreleasing *outErr) {
  if (outErr) *outErr = [NSString stringWithFormat:@"The external drive (%@) for your Windows folder is not connected. Connect the drive and try again.", name];
  return NO;
}

// Verifies that if `path` is under /Volumes/<Vol>, /Volumes/<Vol> is a real mounted volume (distinct f_fsid from /Volumes).
static BOOL nivoVolumesMountRootValid(NSString *path, NSString *volName, NSString *__autoreleasing *outErr) {
  if (![path hasPrefix:kVolumesPrefix]) return YES;
  NSString *mountRoot = nivoVolumeMountRoot(path);
  if (!mountRoot.length) return NO;
  NSString *display = volName.length ? volName : mountRoot.lastPathComponent;
  struct stat mst;
  if (lstat(mountRoot.fileSystemRepresentation, &mst) != 0 || !S_ISDIR(mst.st_mode)) {
    return nivoDriveMissing(display, outErr);
  }
  struct statfs rootFs, volFs;
  if (statfs("/Volumes", &rootFs) != 0 || statfs(mountRoot.fileSystemRepresentation, &volFs) != 0 ||
      memcmp(&rootFs.f_fsid, &volFs.f_fsid, sizeof(fsid_t)) == 0) {
    return nivoDriveMissing(display, outErr);
  }
  return YES;
}

// Always checks the Main prefix's configured external drive (regardless of which bottle is currently active).
static BOOL nivoMainPrefixAvailable(NSString *__autoreleasing *outErr) {
  if (nivoPrefixEnvOverride()) return YES;
  NSDictionary *loc = nivoPrefixLocationInfo();
  if (!loc) return YES;

  NSString *path = [loc[@"path"] stringByStandardizingPath];
  NSString *wantUuid = [loc[@"volume_uuid"] isKindOfClass:NSString.class] ? loc[@"volume_uuid"] : nil;
  NSString *volName = [loc[@"volume_name"] isKindOfClass:NSString.class] && [loc[@"volume_name"] length] ? loc[@"volume_name"] : @"external drive";

  if (nivoPathHasSymlinkComponent(path)) {
    if (outErr) *outErr = [NSString stringWithFormat:@"The Windows folder path (%@) contains a symlink and cannot be used.", path];
    return NO;
  }
  if (!nivoVolumesMountRootValid(path, volName, outErr)) return NO;
  NSString *probe = nivoNearestExistingDir(path);
  if (!probe.length) {
    return nivoDriveMissing(volName, outErr);
  }
  if (!wantUuid.length) {
    if (outErr) *outErr = [NSString stringWithFormat:@"The external drive (%@) metadata is incomplete. Reset the location and choose it again.", volName];
    return NO;
  }
  NSString *curUuid = nivoVolumeUUIDForPath(probe, nil);
  if (!curUuid || ![curUuid isEqualToString:wantUuid]) {
    return nivoDriveMissing(volName, outErr);
  }
  return nivoCheckApfsWritable(probe, volName, outErr);
}

// Verifies the active prefix is accessible (specifically, that any configured external APFS drive is mounted).
static NSString *nivoActiveBottle(void);
static BOOL nivoPrefixAvailable(NSString *__autoreleasing *outErr) {
  if (nivoPrefixEnvOverride()) return YES;
  if (![nivoActiveBottle() isEqualToString:kMainBottle]) return YES;
  return nivoMainPrefixAvailable(outErr);
}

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
    id volA = nil, volB = nil;
    BOOL sameVol = [[NSURL fileURLWithPath:src] getResourceValue:&volA forKey:NSURLVolumeIdentifierKey error:nil] &&
                   [[NSURL fileURLWithPath:nivoBottlesDir()] getResourceValue:&volB forKey:NSURLVolumeIdentifierKey error:nil] &&
                   [volA isEqual:volB];
    nivoBottleFail(outMsg, sameVol
      ? @"The disk can't make instant copies. NivoVK needs an APFS disk for this."
      : @"Instant bottle copies only work on the same APFS volume. Your Main bottle is on another drive.");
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
  if (nivoPrefixEnvOverride()) return nivoBottleFail(outMsg, @"NIVOVK_PREFIX is set and decides which Windows folder NivoVK uses.");
  if (!nivoBottleDir(bottle)) return nivoBottleFail(outMsg, @"This bottle is gone.");
  if ([nivoActiveBottle() isEqual:bottle]) return YES;
  if (nivoBottleBusy(nil)) return nivoBottleFail(outMsg, @"A Windows program is still running. Quit your game, Steam and the other store apps first.");
  nivoEndBottleServer(nivoPrefixDir());
  NSError *err = nil;
  if (![bottle writeToFile:nivoActiveBottleFile() atomically:YES encoding:NSUTF8StringEncoding error:&err])
    return nivoBottleFail(outMsg, err.localizedDescription);
  nivoWriteActivePrefix();
  return YES;
}

// Validates a candidate location for a new, empty external APFS Main prefix.
static BOOL nivoValidateExternalPrefixLocation(NSString *rawPath, NSString *__autoreleasing *outErr) {
  if (nivoPrefixEnvOverride()) return nivoBottleFail(outErr, @"NIVOVK_PREFIX is set and decides which Windows folder NivoVK uses.");
  if (nivoBottleBusy(nil)) return nivoBottleFail(outErr, @"Quit Steam and all running games before changing the Windows folder location.");
  NSString *availErr = nil;
  if (!nivoMainPrefixAvailable(&availErr))
    return nivoBottleFail(outErr, availErr ?: @"Your external Windows folder drive is unavailable. Reconnect it or click Reset to Default first.");
  if (!nivoMainPrefixIsEmpty()) return nivoBottleFail(outErr, @"Location can only be chosen for a new, empty install. Existing installs are not moved.");

  NSString *rawTrim = [rawPath ?: @"" stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  if (!rawTrim.length || ![rawTrim hasPrefix:@"/"]) return nivoBottleFail(outErr, @"Choose a valid folder path.");
  if (nivoPathHasSymlinkComponent(rawTrim)) return nivoBottleFail(outErr, @"The chosen folder path contains a symlink or relative segment. Choose a real folder on an APFS drive.");
  NSString *path = [rawTrim stringByStandardizingPath];

  NSString *sup = [nivoSupportDir() stringByStandardizingPath];
  if ([path isEqualToString:sup] || [path hasPrefix:[sup stringByAppendingString:@"/"]])
    return nivoBottleFail(outErr, @"Choose a folder outside NivoVK's internal support directory.");
  static NSArray<NSString *> *kSystemRootPrefixes;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    kSystemRootPrefixes = @[@"/System", @"/Library", @"/Applications", @"/usr", @"/bin", @"/sbin",
                            @"/tmp", @"/private", @"/var", @"/etc", @"/dev"];
  });
  for (NSString *sys in kSystemRootPrefixes) {
    if ([path isEqualToString:sys] || [path hasPrefix:[sys stringByAppendingString:@"/"]])
      return nivoBottleFail(outErr, @"System folders cannot be used for a Windows prefix.");
  }
  if ([path isEqualToString:@"/"] || [path isEqualToString:@"/Volumes"])
    return nivoBottleFail(outErr, @"Choose a subfolder on the drive rather than the volume root.");
  if ([path hasPrefix:kVolumesPrefix] && path.pathComponents.count <= kVolumeRootComponentCount)
    return nivoBottleFail(outErr, @"Choose a subfolder inside the external drive (for example, /Volumes/Drive/NivoVK).");
  if (!nivoVolumesMountRootValid(path, nil, outErr)) return NO;

  struct stat st;
  NSString *probe = nil;
  if (lstat(path.fileSystemRepresentation, &st) == 0) {
    if (!S_ISDIR(st.st_mode)) return nivoBottleFail(outErr, @"The chosen path is not a folder.");
    if (!nivoDirIsEffectivelyEmpty(path)) return nivoBottleFail(outErr, @"The chosen folder is not empty. Choose a new or empty folder.");
    probe = path;
  } else {
    NSString *parent = path.stringByDeletingLastPathComponent;
    struct stat pst;
    if (lstat(parent.fileSystemRepresentation, &pst) != 0 || !S_ISDIR(pst.st_mode))
      return nivoBottleFail(outErr, @"The parent folder does not exist.");
    probe = parent;
  }

  return nivoCheckApfsWritable(probe, nil, outErr);
}

// Sets (or resets when rawPath == nil) the external APFS location for a new, empty Main prefix.
static BOOL nivoSetMainPrefixLocation(NSString *rawPath, NSString *__autoreleasing *outErr) {
  if (!rawPath.length) {
    if (nivoPrefixEnvOverride()) return nivoBottleFail(outErr, @"NIVOVK_PREFIX is set and decides which Windows folder NivoVK uses.");
    if (nivoBottleBusy(nil)) return nivoBottleFail(outErr, @"Quit Steam and all running games before changing the Windows folder location.");
    // Allow resetting back to default when external prefix is empty or disconnected.
    if (nivoMainPrefixAvailable(nil) && !nivoMainPrefixIsEmpty())
      return nivoBottleFail(outErr, @"Cannot reset location while the external Windows folder contains an existing install.");
    NSError *rmErr = nil;
    if (![NSFileManager.defaultManager removeItemAtPath:nivoPrefixLocationFile() error:&rmErr] &&
        rmErr && !([rmErr.domain isEqualToString:NSCocoaErrorDomain] && rmErr.code == NSFileNoSuchFileError))
      return nivoBottleFail(outErr, rmErr.localizedDescription ?: @"Could not reset Windows folder location.");
    if ([nivoActiveBottle() isEqualToString:kMainBottle]) nivoWriteActivePrefix();
    return YES;
  }

  if (!nivoValidateExternalPrefixLocation(rawPath, outErr)) return NO;
  NSString *rawTrim = [rawPath stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  NSString *path = [rawTrim stringByStandardizingPath];
  struct stat preSt;
  BOOL existed = (lstat(path.fileSystemRepresentation, &preSt) == 0);
  NSError *err = nil;
  if (!existed && ![NSFileManager.defaultManager createDirectoryAtPath:path withIntermediateDirectories:NO attributes:nil error:&err])
    return nivoBottleFail(outErr, err.localizedDescription ?: @"Could not create the chosen folder.");
  if (nivoPathHasSymlinkComponent(rawTrim) || !nivoIsRealDir(path)) {
    if (!existed) rmdir(path.fileSystemRepresentation);
    return nivoBottleFail(outErr, @"The chosen folder path is not a real directory.");
  }
  NSString *volName = nil;
  NSString *volUuid = nivoVolumeUUIDForPath(path, &volName);
  if (!volUuid.length) {
    if (!existed) rmdir(path.fileSystemRepresentation);
    return nivoBottleFail(outErr, @"Could not read the drive's APFS volume UUID. Choose a folder on a standard APFS volume.");
  }
  NSDictionary *info = @{
    @"path": path,
    @"volume_uuid": volUuid,
    @"volume_name": volName ?: path.lastPathComponent,
  };
  [NSFileManager.defaultManager createDirectoryAtPath:nivoSupportDir() withIntermediateDirectories:YES attributes:nil error:nil];
  if (![info writeToFile:nivoPrefixLocationFile() atomically:YES]) {
    if (!existed) rmdir(path.fileSystemRepresentation);
    return nivoBottleFail(outErr, @"Could not save the chosen Windows folder location.");
  }
  if ([nivoActiveBottle() isEqualToString:kMainBottle]) nivoWriteActivePrefix();
  return YES;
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
