// NivoVK — "Report a Problem": one text file that the user looks over and attaches to a GitHub issue themselves.
// Copyright 2026 Sercan Firat, Nivogli · SPDX-License-Identifier: Apache-2.0
//
// Included by nivovk_launcher.m. Nothing in here uses the network.

// --- What Wine and the games print ---
// Each start from the Launcher keeps its output in logs/, for the report. A small helper (`nivovk __keep-log <file>`)
// reads it, because it has to go on after the Launcher is closed. It keeps the first 256 KB and the last 0.5 to 1 MB.

static BOOL nivoKeepLogs;   // the Launcher's window only: in Terminal the output stays there

static NSString *nivoLogsDir(void) { return [nivoSupportDir() stringByAppendingPathComponent:@"logs"]; }

// The logs, newest first. <file>.0 and <file>.1 are the end of <file>, so they count for its age.
static NSArray<NSString *> *nivoLogs(void) {
  NSFileManager *fm = NSFileManager.defaultManager;
  NSMutableDictionary<NSString *, NSDate *> *when = [NSMutableDictionary dictionary];
  for (NSString *n in [fm contentsOfDirectoryAtPath:nivoLogsDir() error:nil]) {
    NSRange r = [n rangeOfString:@".txt"];
    NSString *p = [nivoLogsDir() stringByAppendingPathComponent:n];
    NSDate *d = [fm attributesOfItemAtPath:p error:nil][NSFileModificationDate];
    if (r.location == NSNotFound || !d) continue;
    NSString *base = [nivoLogsDir() stringByAppendingPathComponent:[n substringToIndex:NSMaxRange(r)]];
    if (!when[base] || [d compare:when[base]] == NSOrderedDescending) when[base] = d;
  }
  return [when keysSortedByValueUsingComparator:^(NSDate *a, NSDate *b) { return [b compare:a]; }];
}

// --- Freezes ---
// The driver writes this line when a game has not shown a new frame for MESA_KK_FREEZE_LOG seconds. The helper then has
// macOS record for a few seconds what the game's threads are doing, in <file>.freeze1 and 2. The last two stay: a long
// loading screen also stops the picture, and the freeze that made someone send a report comes last.

static const char *const kFreezeLine = "kk-watch: pid ";
enum { kFreezes = 2, kFreezeTries = 20 };

static NSString *nivoFreezeFile(NSString *log, int n) { return [log stringByAppendingFormat:@".freeze%d", n]; }

// What a tool prints, at most 4000 characters. Only for tools that end by themselves.
static NSString *nivoToolText(NSString *tool, NSArray<NSString *> *args) {
  NSTask *t = [[NSTask alloc] init];
  NSPipe *p = [NSPipe pipe];
  t.executableURL = [NSURL fileURLWithPath:tool];
  t.arguments = args;
  t.standardInput = t.standardError = NSFileHandle.fileHandleWithNullDevice;
  t.standardOutput = p;
  if (![t launchAndReturnError:nil]) return @"";
  NSString *s = [[NSString alloc] initWithData:[p.fileHandleForReading readDataToEndOfFile] encoding:NSUTF8StringEncoding] ?: @"";
  [t waitUntilExit];
  s = [s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  return s.length > 4000 ? [s substringToIndex:4000] : s;
}

static dispatch_queue_t nivoFreezeQueue(void) {
  static dispatch_queue_t q;
  if (!q) q = dispatch_queue_create("nivovk.freeze", DISPATCH_QUEUE_SERIAL);
  return q;
}

// Stores that sit still in the background are not frozen games.
static BOOL nivoIsStoreProgram(NSString *name) {
  for (NSString *n in @[@"steam.exe", @"steamwebhelper.exe", @"battle.net.exe", @"epicgameslauncher.exe", @"epicwebhelper.exe", @"galaxyclient.exe", @"galaxyclient helper.exe"])
    if ([name.lowercaseString hasSuffix:n]) return YES;
  return NO;
}

// On nivoFreezeQueue: how busy the game and the Mac are, then the threads
static void nivoRecordFreeze(NSString *log, int pid, NSString *line) {
  static int count;
  NSString *id_ = @(pid).stringValue, *name = nivoToolText(@"/bin/ps", @[@"-o", @"comm=", @"-p", id_]);
  if (count >= kFreezeTries || !name.length || nivoIsStoreProgram(name)) return;
  NSString *file = nivoFreezeFile(log, count++ % kFreezes + 1), *tmp = [log stringByAppendingString:@".freeze-new"];
  NSFileManager *fm = NSFileManager.defaultManager;
  NSMutableString *s = [NSMutableString stringWithFormat:@"%@\n%@\nProgram: %@\n", NSDate.date, line, name];
  [s appendFormat:@"CPU %%, memory in KB, state, running for: %@\n", nivoToolText(@"/bin/ps", @[@"-o", @"pcpu=,rss=,state=,etime=", @"-p", id_])];
  NSString *gpu = nivoToolText(@"/bin/sh", @[@"-c", @"/usr/sbin/ioreg -r -d1 -w0 -c IOAccelerator | /usr/bin/grep -oE '\"(Device|Renderer|Tiler) Utilization %\"=[0-9]+'"]);
  [s appendFormat:@"Graphics chip: %@\n", [gpu stringByReplacingOccurrencesOfString:@"\n" withString:@", "]];
  [s appendFormat:@"%@\n%@\n", nivoToolText(@"/bin/sh", @[@"-c", @"/usr/bin/memory_pressure | /usr/bin/tail -1"]), nivoToolText(@"/usr/sbin/sysctl", @[@"vm.swapusage"])];
  [s writeToFile:file atomically:YES encoding:NSUTF8StringEncoding error:nil];   // stays if the game is closed now
  nivoToolText(@"/usr/bin/sample", @[id_, @"3", @"-mayDie", @"-file", tmp]);
  NSString *threads = [NSString stringWithContentsOfFile:tmp encoding:NSUTF8StringEncoding error:nil];
  [s appendFormat:@"\n%@", threads ?: @"macOS could not record the threads.\n"];
  [s writeToFile:file atomically:YES encoding:NSUTF8StringEncoding error:nil];
  [fm removeItemAtPath:tmp error:nil];
}

static void nivoLookForFreeze(NSString *log, const char *text, size_t n) {
  static char seen[128]; static size_t kept;   // `seen`: the end of the text before, as a line can come in two parts
  static char all[sizeof seen + 65536];
  if (n > sizeof all - sizeof seen) return;
  memcpy(all, seen, kept); memcpy(all + kept, text, n);
  size_t len = kept + n, from = 0;
  for (char *hit; (hit = memmem(all + from, len - from, kFreezeLine, strlen(kFreezeLine))); ) {
    char *end = memchr(hit, '\n', (size_t)(all + len - hit));
    if (!end) break;
    from = (size_t)(end - all) + 1;
    int pid = atoi(hit + strlen(kFreezeLine));
    NSString *line = [[NSString alloc] initWithBytes:hit length:MIN((size_t)(end - hit), 200u) encoding:NSISOLatin1StringEncoding];
    if (pid > 1) dispatch_async(nivoFreezeQueue(), ^{ @autoreleasepool { nivoRecordFreeze(log, pid, line); } });
  }
  kept = MIN(len - from, sizeof seen);
  memmove(seen, all + len - kept, kept);
}

// Without the long list of libraries at the end
static NSString *nivoFreezeText(NSString *path) {
  NSString *s = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
  NSRange r = [s rangeOfString:@"\nBinary Images:"];
  if (r.location != NSNotFound) s = [s substringToIndex:r.location];
  return s.length > 1500000 ? [s substringToIndex:[s rangeOfComposedCharacterSequenceAtIndex:1500000].location] : s;
}

static int nivoKeepLog(NSString *path) {
  signal(SIGHUP, SIG_IGN); signal(SIGINT, SIG_IGN);
  const size_t headMax = 256 << 10, tailMax = 512 << 10;
  NSString *t0 = [path stringByAppendingString:@".0"], *t1 = [path stringByAppendingString:@".1"];
  FILE *f = fopen(path.fileSystemRepresentation, "a");
  size_t size = 0; BOOL head = YES;
  static char buf[65536]; ssize_t n;
  while ((n = read(STDIN_FILENO, buf, sizeof buf)) > 0 || (n < 0 && errno == EINTR)) {   // keeps reading when the disk is full
    if (n < 0) continue;
    if (f) { fwrite(buf, 1, (size_t)n, f); fflush(f); }
    @autoreleasepool { nivoLookForFreeze(path, buf, (size_t)n); }
    if ((size += (size_t)n) < (head ? headMax : tailMax)) continue;
    if (f) fclose(f);
    if (!head) rename(t1.fileSystemRepresentation, t0.fileSystemRepresentation);
    f = fopen(t1.fileSystemRepresentation, "w");
    head = NO; size = 0;
  }
  if (f) fclose(f);
  dispatch_sync(nivoFreezeQueue(), ^{});   // a recording that has begun is finished first
  return 0;
}

// Sends what `t` prints to a new log. Call the block that comes back once `t` is started.
static void (^nivoLogTask(NSTask *t, NSString *what))(void) {
  void (^nothing)(void) = ^{};
  NSString *me = NSBundle.mainBundle.executablePath;
  if (!nivoKeepLogs || !me) return nothing;
  NSFileManager *fm = NSFileManager.defaultManager;
  [fm createDirectoryAtPath:nivoLogsDir() withIntermediateDirectories:YES attributes:nil error:nil];
  NSArray<NSString *> *old = nivoLogs();
  for (NSUInteger i = 11; i < old.count; i++)
    for (NSString *end in @[@"", @".0", @".1", @".freeze1", @".freeze2", @".freeze-new"]) [fm removeItemAtPath:[old[i] stringByAppendingString:end] error:nil];
  static int count;
  NSDateFormatter *df = [[NSDateFormatter alloc] init];
  df.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
  df.dateFormat = @"yyyyMMdd-HHmmss";
  NSString *path = [nivoLogsDir() stringByAppendingPathComponent:
    [NSString stringWithFormat:@"%@-%d-%d.txt", [df stringFromDate:NSDate.date], (int)getpid(), ++count]];
  if (![[NSString stringWithFormat:@"%@, NivoVK %@\n", what, kNivoVKVersion] writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil]) return nothing;
  NSPipe *p = [NSPipe pipe];
  NSTask *k = [[NSTask alloc] init];
  k.executableURL = [NSURL fileURLWithPath:me];
  k.arguments = @[@"__keep-log", path];
  k.standardInput = p;
  k.standardOutput = k.standardError = NSFileHandle.fileHandleWithNullDevice;
  if (![k launchAndReturnError:nil]) return nothing;
  t.standardOutput = t.standardError = p.fileHandleForWriting;
  return ^{ [p.fileHandleForWriting closeAndReturnError:nil]; };   // so that the helper ends when Wine does
}

// --- Taking personal things out ---

static void nivoReplace(NSMutableString *s, NSString *re, NSString *with) {
  NSRegularExpression *r = [NSRegularExpression regularExpressionWithPattern:re options:NSRegularExpressionCaseInsensitive error:nil];
  [r replaceMatchesInString:s options:0 range:NSMakeRange(0, s.length) withTemplate:with];
}

// Names that could be part of an ordinary word are only replaced as whole words.
static void nivoHideName(NSMutableString *s, NSString *name, NSString *with) {
  if (name.length < 3) return;
  nivoReplace(s, [NSString stringWithFormat:@"(?<![\\p{L}\\p{N}])%@(?![\\p{L}\\p{N}])", [NSRegularExpression escapedPatternForString:name]], with);
}

static NSString *nivoRedact(NSString *text) {
  NSMutableString *s = [text mutableCopy];
  // Sign-in details that stores and games put in command lines and web addresses
  nivoReplace(s, @"(https?://[^\\s?#\"']+)[?#][^\\s\"']+", @"$1?<removed>");
  nivoReplace(s, @"(https?://)[^\\s/@\"']+@", @"$1<removed>@");
  nivoReplace(s, @"\\b(bearer|basic)\\s+[a-z0-9._~+/=-]{8,}", @"$1 <removed>");
  nivoReplace(s, @"([a-z0-9_.-]*(?:passw(?:or)?d|token|secret|auth|ticket|session|cookie|credential|api_?key|user_?name|user_?id|login|account|e-?mail)[a-z0-9_.-]*[\"']?\\s*[=:]\\s*)(\"[^\"\\r\\n]*\"|'[^'\\r\\n]*'|[^\\s,;\"']+)", @"$1<removed>");
  nivoReplace(s, @"[a-z0-9._%+-]+@[a-z0-9-]+(?:\\.[a-z0-9-]+)*\\.[a-z]{2,}", @"<e-mail>");
  nivoReplace(s, @"\\b7656119\\d{10}\\b", @"<Steam ID>");
  nivoReplace(s, @"\\[U:1:\\d+\\]", @"<Steam ID>");
  nivoReplace(s, @"(?<![a-z0-9])[a-z0-9_-]{16,}\\.[a-z0-9_-]{16,}\\.[a-z0-9_-]{16,}", @"<removed>");
  nivoReplace(s, @"(?<![a-z0-9])[0-9a-f]{32,}(?![a-z0-9])", @"<removed>");
  nivoReplace(s, @"\\b(?:[0-9a-f]{2}[:-]){5}[0-9a-f]{2}\\b", @"<MAC address>");
  nivoReplace(s, @"(?<![\\d.])(?:(?:25[0-5]|2[0-4]\\d|1?\\d?\\d)\\.){3}(?:25[0-5]|2[0-4]\\d|1?\\d?\\d)(?![\\d.])", @"<IP address>");
  // This Mac and its user
  [s replaceOccurrencesOfString:NSHomeDirectory() withString:@"~" options:NSCaseInsensitiveSearch range:NSMakeRange(0, s.length)];
  nivoReplace(s, @"([\\\\/]users[\\\\/]+)(?!shared\\b|public\\b)[^\\\\/\\r\\n\"':*?<>|]+", @"$1<user>");
  nivoReplace(s, @"/Volumes/[^/\\r\\n\"':]+", @"/Volumes/<disk>");
  nivoHideName(s, NSFullUserName(), @"<user>");
  for (NSString *part in [NSFullUserName() componentsSeparatedByString:@" "]) nivoHideName(s, part, @"<user>");
  nivoHideName(s, NSUserName(), @"<user>");
  char host[256] = {0};
  if (gethostname(host, sizeof host - 1) == 0) {
    nivoHideName(s, @(host), @"<this Mac>");
    NSString *one = [@(host) componentsSeparatedByString:@"."].firstObject;
    if (![@[@"mac", @"localhost"] containsObject:one.lowercaseString]) nivoHideName(s, one, @"<this Mac>");
  }
  return s;
}

// --- The report ---

static NSString *nivoSysctl(const char *name) {
  char b[256] = {0}; size_t n = sizeof b - 1;
  return sysctlbyname(name, b, &n, NULL, 0) == 0 && b[0] ? @(b) : @"unknown";
}

static NSString *nivoMacText(void) {
  return [NSString stringWithFormat:@"%@, %llu GB (%@)", nivoSysctl("machdep.cpu.brand_string"),
          NSProcessInfo.processInfo.physicalMemory >> 30, nivoSysctl("hw.model")];
}
static NSString *nivoMacOSText(void) {
  NSOperatingSystemVersion v = NSProcessInfo.processInfo.operatingSystemVersion;
  return [NSString stringWithFormat:@"macOS %ld.%ld%@ (%@)", (long)v.majorVersion, (long)v.minorVersion,
          v.patchVersion ? [NSString stringWithFormat:@".%ld", (long)v.patchVersion] : @"", nivoSysctl("kern.osversion")];
}
static NSString *nivoWineText(void) {
  NSString *src = [NSString stringWithContentsOfFile:[nivoInstalledWineDir() stringByAppendingPathComponent:@"NIVOVK-SOURCE.txt"] encoding:NSUTF8StringEncoding error:nil];
  NSString *tag = [src componentsSeparatedByString:@"\n"].firstObject;
  return tag.length ? tag : nivoFindWine() ? @"another Wine" : @"no Wine";
}

static NSString *nivoStoreText(NSDictionary *game) {
  NSString *ident = game[@"appid"];
  if (nivoIsStoreApp(game)) return @"store app";
  if ([ident hasPrefix:@"epic-"]) return @"Epic";
  if ([ident hasPrefix:@"bnet-"]) return @"Battle.net";
  if ([ident hasPrefix:@"gog-"]) return @"GOG";
  return nivoIsLocalId(ident) ? @"added by hand" : [@"Steam " stringByAppendingString:ident ?: @""];
}

// The same message with other numbers in it has the same shape.
static NSString *nivoLineShape(NSString *l) {
  static NSRegularExpression *re;
  if (!re) re = [NSRegularExpression regularExpressionWithPattern:@"\\b0x[0-9a-f]+\\b|(?<==)[0-9a-f]+\\b|\\b[0-9a-f]*[0-9][0-9a-f]*\\b" options:NSRegularExpressionCaseInsensitive error:nil];
  return [re stringByReplacingMatchesInString:l options:0 range:NSMakeRange(0, l.length) withTemplate:@"#"];
}

// Lines that tell what started and what went wrong
static BOOL nivoTellingLine(NSString *l) {
  static NSRegularExpression *re;
  if (!re) re = [NSRegularExpression regularExpressionWithPattern:
    @"\\berr(?:or)?\\b|\\bseh:|exception|crash|unhandled|fatal|assert|abort|\\bfail|VK_ERROR|vkCreateDevice|device lost|kk-watch|not supported|exit code|^compatdb: \\S|^\\[(?:nivo|kk)|^MESA"
    options:NSRegularExpressionCaseInsensitive error:nil];
  return [re firstMatchInString:l options:0 range:NSMakeRange(0, l.length)] != nil;
}

// What the driver says about a freeze or a GPU error. These lines differ only in their numbers, so none is a repeat.
static BOOL nivoDriverVerdict(NSString *l) {
  return [l containsString:@"kk-watch: "] || [l containsString:@"GPU error "] || [l rangeOfString:@"device lost" options:NSCaseInsensitiveSearch].location != NSNotFound;
}

// The first and the last lines of a text, and between them those that tell something. Long lines are cut and repeated
// ones counted. In the end part a message counts three times at most, except in the last 100 lines, so that one
// message that comes all the time does not push the others out.
static NSString *nivoTrimLog(NSString *text, NSUInteger first, NSUInteger last) {
  NSMutableArray<NSString *> *lines = [NSMutableArray array];
  __block NSString *prev = nil; __block NSUInteger same = 0;
  void (^flush)(void) = ^{ if (same) [lines addObject:[NSString stringWithFormat:@"  (the line above %lu more times)", (unsigned long)same]]; same = 0; };
  [text enumerateLinesUsingBlock:^(NSString *l, BOOL *stop) {
    (void)stop;
    if (l.length > 400) l = [[l substringToIndex:[l rangeOfComposedCharacterSequenceAtIndex:400].location] stringByAppendingString:@"…"];
    if ([l isEqualToString:prev]) { same++; return; }
    flush(); [lines addObject:l]; prev = l;
  }];
  flush();
  if (lines.count <= first + last) return [lines componentsJoinedByString:@"\n"];

  NSMutableIndexSet *keep = [NSMutableIndexSet indexSetWithIndexesInRange:NSMakeRange(0, first)];
  NSCountedSet<NSString *> *seen = [NSCountedSet set];
  NSUInteger i = lines.count, kept = 0;
  while (i > first && kept < last) {
    i--;
    NSString *shape = nivoDriverVerdict(lines[i]) ? lines[i] : nivoLineShape(lines[i]);
    if (lines.count - i > 100 && [seen countForObject:shape] >= 3) continue;
    [seen addObject:shape]; [keep addIndex:i]; kept++;
  }
  NSMutableArray<NSNumber *> *telling = [NSMutableArray array];
  [seen removeAllObjects];
  for (NSUInteger j = first; j < i; j++) {
    if (!nivoTellingLine(lines[j])) continue;
    NSString *shape = nivoDriverVerdict(lines[j]) ? lines[j] : nivoLineShape(lines[j]);
    if ([seen countForObject:shape] >= 3) continue;
    [seen addObject:shape]; [telling addObject:@(j)];
  }
  if (telling.count > 200) [telling removeObjectsInRange:NSMakeRange(100, telling.count - 200)];
  for (NSNumber *n in telling) [keep addIndex:n.unsignedIntegerValue];

  NSMutableArray<NSString *> *out = [NSMutableArray array];
  __block NSUInteger next = 0;
  [keep enumerateIndexesUsingBlock:^(NSUInteger k, BOOL *stop) {
    (void)stop;
    if (k > next) [out addObject:[NSString stringWithFormat:@"… %lu lines left out …", (unsigned long)(k - next)]];
    [out addObject:lines[k]]; next = k + 1;
  }];
  return [out componentsJoinedByString:@"\n"];
}

static NSString *nivoReadLog(NSString *path) {
  NSMutableData *d = [NSMutableData data];
  for (NSString *end in @[@"", @".0", @".1"]) [d appendData:[NSData dataWithContentsOfFile:[path stringByAppendingString:end]] ?: NSData.data];
  return [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] ?: [[NSString alloc] initWithData:d encoding:NSISOLatin1StringEncoding] ?: @"";
}

static id nivoKind(id x, Class c) { return [x isKindOfClass:c] ? x : nil; }

// macOS calls every Windows program "wine", so the report says what was started last before it.
static NSString *nivoStartedBefore(NSString *launch) {
  NSDateFormatter *df = [[NSDateFormatter alloc] init];
  df.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
  df.dateFormat = @"yyyy-MM-dd HH:mm:ss.SSSS Z";
  NSDate *t = launch ? [df dateFromString:launch] : nil;
  df.dateFormat = @"yyyyMMdd-HHmmss";
  NSString *best = nil; NSDate *when = nil;
  for (NSString *p in t ? nivoLogs() : @[]) {
    NSString *n = p.lastPathComponent;
    NSDate *d = n.length > 15 ? [df dateFromString:[n substringToIndex:15]] : nil;
    if (d && [d compare:[t dateByAddingTimeInterval:1]] == NSOrderedAscending && (!when || [d compare:when] == NSOrderedDescending)) { best = p; when = d; }
  }
  NSString *what = best ? [nivoReadLog(best) componentsSeparatedByString:@"\n"].firstObject : nil;
  return what.length ? [NSString stringWithFormat:@"%@ (log %@)", what, best.lastPathComponent] : nil;
}

// What matters of a macOS crash report; the whole file also has identifiers of this Mac.
static NSString *nivoCrashText(NSString *path) {
  NSString *all = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
  NSRange nl = [all rangeOfString:@"\n"];
  if (!all || nl.location == NSNotFound) return nil;
  NSDictionary *d = nivoKind([NSJSONSerialization JSONObjectWithData:[[all substringFromIndex:NSMaxRange(nl)] dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil], NSDictionary.class);
  NSString *proc = nivoKind(d[@"procPath"], NSString.class);
  if (![proc.lowercaseString containsString:@"nivovk"]) return nil;
  NSMutableString *s = [NSMutableString stringWithFormat:@"%@ at %@\n", d[@"procName"], d[@"captureTime"]];
  NSString *launch = nivoKind(d[@"procLaunch"], NSString.class), *before = nivoStartedBefore(launch);
  if (launch) [s appendFormat:@"Running since %@\n", launch];
  if (before) [s appendFormat:@"Last start before it: %@\n", before];
  NSDictionary *ex = nivoKind(d[@"exception"], NSDictionary.class), *te = nivoKind(d[@"termination"], NSDictionary.class), *asi = nivoKind(d[@"asi"], NSDictionary.class);
  [s appendFormat:@"%@ %@ %@\n", ex[@"type"] ?: @"", ex[@"signal"] ?: @"", ex[@"subtype"] ?: ex[@"codes"] ?: @""];
  if (te) [s appendFormat:@"%@ %@ %@\n", te[@"namespace"] ?: @"", te[@"code"] ?: @"", te[@"indicator"] ?: @""];
  for (NSString *k in asi) if (nivoKind(asi[k], NSArray.class)) [s appendFormat:@"%@: %@\n", k, [asi[k] componentsJoinedByString:@" "]];
  NSArray *threads = nivoKind(d[@"threads"], NSArray.class), *images = nivoKind(d[@"usedImages"], NSArray.class);
  NSUInteger t = [nivoKind(d[@"faultingThread"], NSNumber.class) unsignedIntegerValue], n = 0;
  NSDictionary *th = t < threads.count ? nivoKind(threads[t], NSDictionary.class) : nil;
  for (NSDictionary *f in nivoKind(th[@"frames"], NSArray.class)) {
    if (!nivoKind(f, NSDictionary.class) || n == 25) break;
    NSUInteger i = [nivoKind(f[@"imageIndex"], NSNumber.class) unsignedIntegerValue];
    NSDictionary *im = i < images.count ? nivoKind(images[i], NSDictionary.class) : nil;
    [s appendFormat:@"  %2lu %@ %@ + %@\n", (unsigned long)n++, im[@"name"] ?: @"?", f[@"symbol"] ?: @"?", f[@"symbolLocation"] ?: f[@"imageOffset"] ?: @"?"];
  }
  return s;
}

static NSArray<NSString *> *nivoCrashes(void) {
  NSFileManager *fm = NSFileManager.defaultManager;
  NSString *dir = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Logs/DiagnosticReports"];
  NSMutableArray<NSArray *> *recent = [NSMutableArray array];
  for (NSString *n in [fm contentsOfDirectoryAtPath:dir error:nil]) {
    NSString *p = [dir stringByAppendingPathComponent:n];
    NSDate *d = [n.pathExtension isEqual:@"ips"] ? [fm attributesOfItemAtPath:p error:nil][NSFileModificationDate] : nil;
    if (d && -d.timeIntervalSinceNow < 3 * 86400) [recent addObject:@[d, p]];
  }
  [recent sortUsingComparator:^(NSArray *a, NSArray *b) { return [b[0] compare:a[0]]; }];
  NSMutableArray<NSString *> *out = [NSMutableArray array];
  for (NSArray *r in recent) {
    NSString *s = out.count < 3 ? nivoCrashText(r[1]) : nil;
    if (s) [out addObject:s];
  }
  return out;
}

// `game` nil = about NivoVK itself; `messages`: what the Launcher showed.
static NSString *nivoReportText(NSDictionary *game, NSDictionary *cfg, NSArray<NSString *> *messages) {
  NSMutableString *s = [NSMutableString string];
  void (^part)(NSString *, NSString *) = ^(NSString *title, NSString *text) {
    if (text.length) [s appendFormat:@"\n== %@ ==\n%@\n", title, [text stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet]];
  };
  char *buf = NULL; size_t len = 0;
  FILE *o = open_memstream(&buf, &len);
  if (o) { nivoPrintDoctor(o, NO); fclose(o); }
  NSString *doctor = buf ? [[NSString alloc] initWithBytes:buf length:len encoding:NSUTF8StringEncoding] : nil;
  free(buf);

  part(@"System", [NSString stringWithFormat:@"%@\n%@\n%@", nivoMacText(), nivoMacOSText(), doctor ?: @""]);
  if (game) {
    NSMutableString *g = [NSMutableString stringWithFormat:@"%@ (%@)\n", game[@"name"], nivoStoreText(game)];
    NSDictionary *p = nivoKind(nivoKind(cfg[@"games"], NSDictionary.class)[game[@"appid"]], NSDictionary.class);
    for (NSString *k in [p.allKeys sortedArrayUsingSelector:@selector(compare:)]) [g appendFormat:@"  %@ = %@\n", k, p[k]];
    part(@"Game", g);
    part(@"Control panel", [NSString stringWithContentsOfFile:[nivoSupportDir() stringByAppendingPathComponent:
      [NSString stringWithFormat:@"presets/%@.txt", game[@"appid"]]] encoding:NSUTF8StringEncoding error:nil]);
    if (!nivoIsLocalId(game[@"appid"])) {
      NSMutableArray *mine = [NSMutableArray array];
      NSString *key = [NSString stringWithFormat:@"AppID %@ ", game[@"appid"]];
      for (NSString *l in [nivoReadLog(nivoSteamProcessLog()) componentsSeparatedByString:@"\n"]) if ([l containsString:key]) [mine addObject:l];
      part(@"Steam about this game", nivoTrimLog([mine componentsJoinedByString:@"\n"], 0, 20));
    }
  }
  part(@"Messages", [messages componentsJoinedByString:@"\n"]);
  for (NSString *c in nivoCrashes()) part(@"Crash", c);
  NSArray<NSString *> *logs = nivoLogs();
  logs = [logs subarrayWithRange:NSMakeRange(0, MIN(logs.count, 3u))];
  for (NSString *l in logs) part([@"Log " stringByAppendingString:l.lastPathComponent], nivoTrimLog(nivoReadLog(l), 150, 500));
  // The newest two, also when the game was started a few times since
  NSMutableArray<NSString *> *freezes = [NSMutableArray array];
  NSFileManager *fm = NSFileManager.defaultManager;
  for (NSString *l in nivoLogs()) for (int i = 1; i <= kFreezes; i++)
    if ([fm fileExistsAtPath:nivoFreezeFile(l, i)]) [freezes addObject:nivoFreezeFile(l, i)];
  NSDate *(^when)(NSString *) = ^(NSString *f) { return [fm attributesOfItemAtPath:f error:nil][NSFileModificationDate] ?: NSDate.distantPast; };
  [freezes sortUsingComparator:^(NSString *a, NSString *b) { return [when(b) compare:when(a)]; }];
  for (NSUInteger i = 0; i < MIN(freezes.count, 2u); i++) {
    NSString *l = [freezes[i] substringToIndex:freezes[i].length - @".freeze1".length];
    if (![logs containsObject:l]) {
      part([@"Log " stringByAppendingString:l.lastPathComponent], nivoTrimLog(nivoReadLog(l), 150, 500));
      logs = [logs arrayByAddingObject:l];
    }
    part([@"What the game did while it was frozen, " stringByAppendingString:freezes[i].lastPathComponent], nivoFreezeText(freezes[i]));
  }
  return [@"NivoVK problem report\nNames, folders, addresses and sign-in details were taken out automatically. Please look it over before you share it.\n"
          stringByAppendingString:nivoRedact(s)];
}

static NSString *const kSupportEmail = @"nivogli.nivovk@gmail.com";

static NSURL *nivoReportURL(NSDictionary *game, NSString *file) {
  NSMutableString *b = [NSMutableString stringWithFormat:
    @"**What went wrong?**\n\n\n**What did you do just before? Does it happen every time?**\n\n\n**Report file**\nDrag “%@” from Finder into this box.\n\n---\n", file];
  if (game) [b appendFormat:@"Game: %@ (%@)\n", game[@"name"], nivoStoreText(game)];
  [b appendFormat:@"NivoVK %@, %@\n%@, %@\n", kNivoVKVersion, nivoWineText(), nivoMacOSText(), nivoMacText()];
  NSURLComponents *u = [NSURLComponents componentsWithString:@"https://github.com/nivogli/nivovk/issues/new"];
  u.queryItems = @[[NSURLQueryItem queryItemWithName:@"title" value:game ? [game[@"name"] stringByAppendingString:@": "] : @""],
                   [NSURLQueryItem queryItemWithName:@"body" value:nivoRedact(b)]];
  u.percentEncodedQuery = [u.percentEncodedQuery stringByReplacingOccurrencesOfString:@"+" withString:@"%2B"];
  return u.URL;
}

static NSURL *nivoReportMailURL(NSDictionary *game, NSString *file) {
  NSMutableString *b = [NSMutableString stringWithFormat:
    @"What went wrong?\n\n\nWhat did you do just before? Does it happen every time?\n\n\nReport file: please attach “%@” from Finder.\n\n---\n", file];
  if (game) [b appendFormat:@"Game: %@ (%@)\n", game[@"name"], nivoStoreText(game)];
  [b appendFormat:@"NivoVK %@, %@\n%@, %@\n", kNivoVKVersion, nivoWineText(), nivoMacOSText(), nivoMacText()];
  NSURLComponents *u = [[NSURLComponents alloc] init];
  u.scheme = @"mailto";
  u.path = kSupportEmail;
  NSString *subj = game ? [NSString stringWithFormat:@"NivoVK Problem: %@", game[@"name"]] : @"NivoVK Problem Report";
  u.queryItems = @[[NSURLQueryItem queryItemWithName:@"subject" value:subj],
                   [NSURLQueryItem queryItemWithName:@"body" value:nivoRedact(b)]];
  u.percentEncodedQuery = [u.percentEncodedQuery stringByReplacingOccurrencesOfString:@"+" withString:@"%2B"];
  return u.URL;
}
