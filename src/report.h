// NivoVK — "Report a Problem": one text file that the user looks over and attaches to a GitHub issue themselves.
// Copyright 2026 Sercan Firat, Nivogli · SPDX-License-Identifier: Apache-2.0
//
// Included by nivovk_launcher.m. Nothing in here uses the network.
#include <arpa/inet.h>
#import <IOKit/IOKitLib.h>

// --- What Wine and the games print ---
// Each start from the Launcher keeps its output in logs/, for the report. A small helper (`nivovk __keep-log <file>`)
// reads it, because it has to go on after the Launcher is closed. It keeps the first 256 KB and the last 0.5 to 1 MB.

static NSString *const kLogGame = @"Game id: ", *const kLogTime = @"-- ";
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
enum { kFreezes = 2, kFreezeTries = 200 };

static NSString *nivoFreezeFile(NSString *log, int n) { return [log stringByAppendingFormat:@".freeze%d", n]; }

// What a tool prints, at most 4000 characters. A tool that takes longer than 30 seconds is stopped.
static NSString *nivoToolText(NSString *tool, NSArray<NSString *> *args) {
  NSTask *t = [[NSTask alloc] init];
  NSPipe *p = [NSPipe pipe];
  t.executableURL = [NSURL fileURLWithPath:tool];
  t.arguments = args;
  t.standardInput = t.standardError = NSFileHandle.fileHandleWithNullDevice;
  t.standardOutput = p;
  if (![t launchAndReturnError:nil]) return @"";
  dispatch_source_t late = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
  dispatch_source_set_timer(late, dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC), DISPATCH_TIME_FOREVER, NSEC_PER_SEC);
  dispatch_source_set_event_handler(late, ^{ if (t.running) kill(t.processIdentifier, SIGKILL); });
  dispatch_resume(late);
  NSString *s = [[NSString alloc] initWithData:[p.fileHandleForReading readDataToEndOfFile] encoding:NSUTF8StringEncoding] ?: @"";
  [t waitUntilExit];
  dispatch_source_cancel(late);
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
  // Stays if the helper is stopped now
  [[s stringByAppendingString:@"\nThe recording of the threads was not finished when this was read.\n"] writeToFile:file atomically:YES encoding:NSUTF8StringEncoding error:nil];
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

// The variables that NivoVK sets for a game, see nivoIsManagedEnvKey
static BOOL nivoIsManagedEnvKey(NSString *k);

// What really runs, for the start of its log: the choices after missing add-ons, the driver and the variables
static NSString *nivoStartText(NSString *what, NSString *ident, NSDictionary *profile, NSDictionary<NSString *, NSString *> *env) {
  NSMutableString *s = [NSMutableString stringWithFormat:@"%@, NivoVK %@\nStarted %@\n", what, kNivoVKVersion, NSDate.date];
  if ([env[@"NIVOVK_WATCHED"] isEqualToString:@"1"]) [s appendString:@"Watched: yes\n"];
  if (ident.length) [s appendFormat:@"%@%@\n", kLogGame, ident];
  if (profile.count) {
    NSMutableArray *a = [NSMutableArray array];
    for (NSString *k in [profile.allKeys sortedArrayUsingSelector:@selector(compare:)]) [a addObject:[NSString stringWithFormat:@"%@=%@", k, profile[k]]];
    [s appendFormat:@"Settings used: %@\n", [a componentsJoinedByString:@" "]];
  }
  NSString *icd = env[@"VK_DRIVER_FILES"];
  if (icd) {
    NSString *kk = icd;
    for (int i = 0; i < 4; i++) kk = kk.stringByDeletingLastPathComponent;   // share/vulkan/icd.d/<file>
    NSString *info = [NSString stringWithContentsOfFile:[kk stringByAppendingPathComponent:@"BUILD-INFO.txt"] encoding:NSUTF8StringEncoding error:nil];
    [s appendFormat:@"Driver: %@, %@\n", icd, info ? [[[info componentsSeparatedByString:@"\n"] subarrayWithRange:NSMakeRange(0, MIN(3u, [info componentsSeparatedByString:@"\n"].count))] componentsJoinedByString:@", "] : @"no BUILD-INFO"];
  }
  NSMutableArray *v = [NSMutableArray array];
  for (NSString *k in [env.allKeys sortedArrayUsingSelector:@selector(compare:)])
    if (nivoIsManagedEnvKey(k)) [v addObject:[NSString stringWithFormat:@"  %@=%@", k, env[k]]];
  if (v.count) [s appendFormat:@"Variables:\n%@\n", [v componentsJoinedByString:@"\n"]];
  return s;
}

static const char *const kNetLog = "NIVOVK_NETLOG";   // set for the log helper when a game's "Network log" is on

// Sends what `t` prints to a new log. Call the block that comes back once `t` is started.
static void (^nivoLogTask(NSTask *t, NSString *what, NSString *ident, NSDictionary *profile))(void) {
  void (^nothing)(void) = ^{};
  NSDictionary *full = t.environment;
  if (full[@(kNetLog)]) {   // until the helper runs: Wine's network lines may only go through it
    NSMutableDictionary *env = [full mutableCopy];
    [env removeObjectForKey:@"WINEDEBUG"]; [env removeObjectForKey:@(kNetLog)];
    t.environment = env;
  }
  NSString *me = NSBundle.mainBundle.executablePath;
  if (!nivoKeepLogs || !me) return nothing;
  NSFileManager *fm = NSFileManager.defaultManager;
  [fm createDirectoryAtPath:nivoLogsDir() withIntermediateDirectories:YES attributes:nil error:nil];
  NSArray<NSString *> *old = nivoLogs();
  for (NSUInteger i = 11; i < old.count; i++)
    for (NSString *end in @[@"", @".0", @".1", @".freeze1", @".freeze2", @".freeze-new", @".mid", @".net"]) [fm removeItemAtPath:[old[i] stringByAppendingString:end] error:nil];
  static int count;
  NSDateFormatter *df = [[NSDateFormatter alloc] init];
  df.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
  df.dateFormat = @"yyyyMMdd-HHmmss";
  NSString *path = [nivoLogsDir() stringByAppendingPathComponent:
    [NSString stringWithFormat:@"%@-%d-%d.txt", [df stringFromDate:NSDate.date], (int)getpid(), ++count]];
  if (![nivoStartText(what, ident, profile, full) writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil]) return nothing;
  NSPipe *p = [NSPipe pipe];
  NSTask *k = [[NSTask alloc] init];
  k.executableURL = [NSURL fileURLWithPath:me];
  k.arguments = @[@"__keep-log", path];
  if (full[@(kNetLog)]) {
    NSMutableDictionary *env = [NSProcessInfo.processInfo.environment mutableCopy];
    env[@(kNetLog)] = @"1";
    k.environment = env;
  }
  k.standardInput = p;
  k.standardOutput = k.standardError = NSFileHandle.fileHandleWithNullDevice;
  if (![k launchAndReturnError:nil]) return nothing;
  t.environment = full;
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

// Four or more groups, and only what the system reads as an address: times and Wine's prefixes have colons too
static void nivoHideIPv6(NSMutableString *s) {
  NSRegularExpression *r = [NSRegularExpression regularExpressionWithPattern:@"(?<![\\w:.])[0-9a-f]{0,4}(?::[0-9a-f]{0,4}){2,7}(?![\\w:])" options:NSRegularExpressionCaseInsensitive error:nil];
  for (NSTextCheckingResult *m in [r matchesInString:s options:0 range:NSMakeRange(0, s.length)].reverseObjectEnumerator) {
    struct in6_addr a;
    NSString *t = [s substringWithRange:m.range];
    if (t.length > 3 && inet_pton(AF_INET6, t.UTF8String, &a) == 1) [s replaceCharactersInRange:m.range withString:@"<IP address>"];
  }
}

static NSString *nivoRedact(NSString *text) {
  NSMutableString *s = [text mutableCopy];
  // Sign-in details that stores and games put in command lines and web addresses
  nivoReplace(s, @"(https?://[^\\s?#\"']+)[?#][^\\s\"']+", @"$1?<removed>");
  nivoReplace(s, @"(https?://)[^\\s/@\"']+@", @"$1<removed>@");
  nivoReplace(s, @"\\b(bearer|basic)\\s+[a-z0-9._~+/=-]{8,}", @"$1 <removed>");
  nivoReplace(s, @"([a-z0-9_.-]*(?:passw(?:or)?d|token|secret|auth|ticket|session|cookie|credential|api_?key|user_?name|user_?id|login|account|e-?mail)[a-z0-9_.-]*[\"']?\\s*[=:]\\s*)(\"[^\"\\r\\n]*\"|'[^'\\r\\n]*'|[^\\s,;\"']+)", @"$1<removed>");
  nivoReplace(s, @"((?<![a-z0-9])[-+/]{1,2}(?:passw(?:or)?d|pass|pwd|token|secret|auth|ticket|session|key|user(?:_?name)?|login|account|e-?mail)[ \\t]+)(\"[^\"\\r\\n]*\"|'[^'\\r\\n]*'|(?![-+/])[^\\s,;\"']+)", @"$1<removed>");
  nivoReplace(s, @"[a-z0-9._%+-]+@[a-z0-9-]+(?:\\.[a-z0-9-]+)*\\.[a-z]{2,}", @"<e-mail>");
  nivoReplace(s, @"\\b7656119\\d{10}\\b", @"<Steam ID>");
  nivoReplace(s, @"\\[U:1:\\d+\\]", @"<Steam ID>");
  nivoReplace(s, @"(?<![a-z0-9])[a-z0-9_-]{16,}\\.[a-z0-9_-]{16,}\\.[a-z0-9_-]{16,}", @"<removed>");
  nivoReplace(s, @"(?<![a-z0-9])[0-9a-f]{32,}(?![a-z0-9])", @"<removed>");
  nivoReplace(s, @"\\b(?:[0-9a-f]{2}[:-]){5}[0-9a-f]{2}\\b", @"<MAC address>");
  nivoHideIPv6(s);
  nivoReplace(s, @"(?<![\\d.])(?<!version )(?<!NivoVK )(?<!version=)(?<!version: )(?<![a-z]v)(?<!\\bv)(?:(?:25[0-5]|2[0-4]\\d|1?\\d?\\d)\\.){3}(?:25[0-5]|2[0-4]\\d|1?\\d?\\d)(?![\\d.])", @"<IP address>");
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
    @"\\berr(?:or)?\\b|\\bseh:|exception|crash|unhandled|fatal|assert|abort|\\bfail|VK_ERROR|vkCreateDevice|device lost|kk-watch|\\[kk-mem\\]|\\[nivovk-mem\\]|not supported|exit code|^compatdb: \\S|^\\[(?:nivo|kk)|^MESA"
    options:NSRegularExpressionCaseInsensitive error:nil];
  return [re firstMatchInString:l options:0 range:NSMakeRange(0, l.length)] != nil;
}

// What the driver says about a freeze, a GPU error, or memory pressure. These lines differ only in their numbers, so none is a repeat.
static BOOL nivoDriverVerdict(NSString *l) {
  return [l containsString:@"kk-watch: "] || [l containsString:@"GPU error "] || [l containsString:@"[kk-mem] "] || [l containsString:@"[nivovk-mem] "] ||
         [l rangeOfString:@"device lost" options:NSCaseInsensitiveSearch].location != NSNotFound;
}

static BOOL nivoIsTimeLine(NSString *l) { return [l hasPrefix:kLogTime]; }

// The first and the last lines of a text, and between them those that tell something. Long lines are cut and repeated
// ones counted. In the end part a message counts three times at most, except in the last 100 lines, so that one
// message that comes all the time does not push the others out.
static NSString *nivoTrimLog(NSString *text, NSUInteger first, NSUInteger last) {
  NSMutableArray<NSString *> *lines = [NSMutableArray array];
  __block NSString *prev = nil; __block NSUInteger same = 0;
  void (^flush)(void) = ^{ if (same) [lines addObject:[NSString stringWithFormat:@"  (the line above %lu more times)", (unsigned long)same]]; same = 0; };
  [text enumerateLinesUsingBlock:^(NSString *l, BOOL *stop) {
    (void)stop;
    if (l.length > 400 && (l = nivoRedact(l)).length > 400) l = [[l substringToIndex:[l rangeOfComposedCharacterSequenceAtIndex:400].location] stringByAppendingString:@"…"];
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
    if (nivoIsTimeLine(lines[i])) { [keep addIndex:i]; continue; }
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
  for (NSNumber *n in telling) {
    NSUInteger at = n.unsignedIntegerValue;
    [keep addIndex:at];
    while (at > first && !nivoIsTimeLine(lines[at])) at--;   // when it was
    [keep addIndex:at];
  }

  NSMutableArray<NSString *> *out = [NSMutableArray array];
  __block NSUInteger next = 0;
  [keep enumerateIndexesUsingBlock:^(NSUInteger k, BOOL *stop) {
    (void)stop;
    if (k > next) [out addObject:[NSString stringWithFormat:@"… %lu lines left out …", (unsigned long)(k - next)]];
    [out addObject:lines[k]]; next = k + 1;
  }];
  return [out componentsJoinedByString:@"\n"];
}

// Line by line, so that one wrong byte does not turn every name in the file into other letters
static NSString *nivoDecode(NSData *d) {
  NSString *s = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
  if (s) return s;
  NSMutableString *m = [NSMutableString string];
  const char *p = d.bytes, *end = p + d.length;
  while (p < end) {
    const char *nl = memchr(p, '\n', (size_t)(end - p));
    size_t n = nl ? (size_t)(nl - p) + 1 : (size_t)(end - p);
    [m appendString:[[NSString alloc] initWithBytes:p length:n encoding:NSUTF8StringEncoding] ?: [[NSString alloc] initWithBytes:p length:n encoding:NSISOLatin1StringEncoding] ?: @"\n"];
    p += n;
  }
  return m;
}

static NSString *nivoReadLog(NSString *path) {
  NSMutableData *d = [NSMutableData data];
  for (NSString *end in @[@"", @".mid", @".0", @".1"]) [d appendData:[NSData dataWithContentsOfFile:[path stringByAppendingString:end]] ?: NSData.data];
  return nivoDecode(d);
}

// What tells something in a part of the log that is thrown away now, for <file>.mid
static NSString *nivoTellingPart(NSString *text, NSCountedSet<NSString *> *seen) {
  NSMutableString *out = [NSMutableString string];
  __block NSString *time = nil;
  [text enumerateLinesUsingBlock:^(NSString *l, BOOL *stop) {
    (void)stop;
    if (nivoIsTimeLine(l)) { time = l; return; }
    if (!nivoTellingLine(l)) return;
    NSString *shape = nivoDriverVerdict(l) ? l : nivoLineShape(l);
    if ([seen countForObject:shape] >= 3 || seen.count > 5000) return;
    [seen addObject:shape];
    if (time) { [out appendFormat:@"%@\n", time]; time = nil; }
    if (l.length > 400 && (l = nivoRedact(l)).length > 400) l = [l substringToIndex:[l rangeOfComposedCharacterSequenceAtIndex:400].location];
    [out appendFormat:@"%@\n", l];
  }];
  return out;
}

// --- The network log (a game's "Network log" switch) ---
// Wine writes whole requests with their sign-in data. Only lines of these functions are kept, and of those only the
// parts that nivoNetLine lets through; the rest never reaches the disk.

static const char *const kNetFunctions[] = {
  "WinHttpConnect", "WinHttpOpenRequest", "WinHttpSendRequest", "WinHttpReceiveResponse", "WinHttpCloseHandle", "WinHttpSetTimeouts",
  "WinHttpSetOption", "WinHttpWebSocketCompleteUpgrade", "WinHttpWebSocketClose", "WinHttpWebSocketShutdown", "read_reply", "open_connection",
  "resolve_hostname", "netconn_create", "netconn_secure_connect", "netconn_verify_cert", "netconn_recv", "netconn_send", "handle_authorization", "send_callback",
  "getaddrinfo", "GetAddrInfoW", "GetAddrInfoExW", "connect", "WSAConnect", "WS2_ConnectEx",
};

// The name after "winhttp:" or "winsock:", NULL when the line is about something else
static const char *nivoNetCall(const char *line, size_t n) {
  const char *h = memmem(line, n, "winhttp:", 8) ?: memmem(line, n, "winsock:", 8);
  return h ? h + 8 : NULL;
}

// What the network log keeps of a line, nil = nothing
static NSString *nivoNetLine(const char *line, size_t n) {
  const char *call = nivoNetCall(line, n), *end = line + n;
  if (!call) return nil;
  size_t len = 0;
  while (call + len < end && (isalnum((unsigned char)call[len]) || call[len] == '_')) len++;
  BOOL known = NO;
  for (size_t i = 0; i < sizeof kNetFunctions / sizeof *kNetFunctions && !known; i++)
    known = strlen(kNetFunctions[i]) == len && !strncmp(call, kNetFunctions[i], len);
  if (!known) return nil;
  NSString *l = [[NSString alloc] initWithBytes:line length:n encoding:NSUTF8StringEncoding] ?: [[NSString alloc] initWithBytes:line length:n encoding:NSISOLatin1StringEncoding];
  NSString *f = [[NSString alloc] initWithBytes:call length:len encoding:NSASCIIStringEncoding];
  if ([l containsString:@"raw headers"] || [l containsString:@" bytes"]) return nil;
  NSMutableString *s = [l mutableCopy];
  if ([f isEqualToString:@"WinHttpSendRequest"] || [f isEqualToString:@"handle_authorization"] || [f hasPrefix:@"WinHttpWebSocket"]) {   // headers and data follow
    NSRange r = [s rangeOfString:@"," options:0 range:NSMakeRange(0, s.length)];
    if (r.location != NSNotFound) [s deleteCharactersInRange:NSMakeRange(r.location, s.length - r.location)];
    nivoReplace(s, @"L?\".*$", @"<removed>");
  }
  // Addresses can name the player
  nivoReplace(s, @"\\?[^\"]*", @"?<removed>");
  nivoReplace(s, @"\\([^)\"]*\\)(?=[^\"]*\")", @"(<id>)");
  nivoReplace(s, @"(/(?:users?|players?|profiles?|gamertags?|accounts?|people)/)[^/\"]+", @"$1<id>");
  nivoReplace(s, @"(?<=[/\"])[a-z0-9_%~+=-]{24,}(?=[/\".])", @"<id>");
  nivoReplace(s, @"(\"[^\"]*?)[0-9]{6,}", @"$1<id>");
  if (s.length > 300) [s deleteCharactersInRange:NSMakeRange(300, s.length - 300)];
  return nivoRedact(s);
}

// A part of a line can come alone when many programs write at once, so with the network log only what looks like a
// whole line of something else goes to the normal log.
static BOOL nivoPlainLine(NSString *l) {
  static NSRegularExpression *re;
  if (!re) re = [NSRegularExpression regularExpressionWithPattern:
    @"^(?:(?:\\d+\\.\\d+:)?[0-9a-f]{4}:(?:[0-9a-f]{4}:)?(?:trace|warn|err|fixme):|compatdb:|\\[(?:nivo|kk)|MESA|kk-|msync:|D3DM|-- |Unhandled|wine:)" options:0 error:nil];
  return [re firstMatchInString:l options:0 range:NSMakeRange(0, l.length)] != nil;
}

// Wine's own choice for the game's programs only, so that Steam and the stores are not written down
static NSString *nivoNetDebug(NSArray<NSString *> *programs, NSString *before) {
  NSMutableArray *a = [NSMutableArray array];
  if (before.length) [a addObject:before];
  for (NSString *p in programs) {
    if ([p rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@",:"]].location != NSNotFound || a.count > 160) continue;
    for (NSString *c in @[@"+timestamp", @"+pid", @"+winhttp", @"+winsock"]) [a addObject:[NSString stringWithFormat:@"%@:%@", p, c]];
  }
  return [a componentsJoinedByString:@","];
}

static NSString *nivoTimeLine(NSString *what) {
  time_t t = time(NULL); struct tm m; char b[16];
  strftime(b, sizeof b, "%H:%M:%S", localtime_r(&t, &m));
  return [NSString stringWithFormat:@"%@%s%@ --\n", kLogTime, b, what];
}

static char *nivoLastByte(char *b, int c, size_t n) {
  while (n--) if (b[n] == c) return b + n;
  return NULL;
}

// Reads Wine's lines, puts the network ones into <file>.net and passes on the rest
static ssize_t nivoNetFilter(NSString *path, char *out, size_t max) {
  static char in[131072]; static size_t have;
  static FILE *net; static size_t size; static time_t last;
  const size_t most = 3 << 20;
  for (;;) {
    char *nl = nivoLastByte(in, '\n', have);
    if (!nl && have > sizeof in / 2) { have = 0; continue; }   // no line is this long
    if (nl) {
      size_t whole = (size_t)(nl - in) + 1, n = 0;
      @autoreleasepool {
        for (char *p = in, *e; p < in + whole; p = e + 1) {
          e = memchr(p, '\n', (size_t)(in + whole - p));
          size_t k = (size_t)(e - p);
          if (k && p[k - 1] == '\r') k--;
          if (nivoNetCall(p, k)) {
            NSString *l = size < most ? nivoNetLine(p, k) : nil;
            if (!l) continue;
            if (!net && !(net = fopen([path stringByAppendingString:@".net"].fileSystemRepresentation, "a"))) { size = most; continue; }
            if (time(NULL) - last >= 10) { last = time(NULL); fputs(nivoTimeLine(@"").UTF8String, net); }
            fprintf(net, "%s\n", l.UTF8String); size += l.length + 1;
            if (size >= most) fputs("-- the network log is full --\n", net);
            fflush(net);
            continue;
          }
          NSString *l = [[NSString alloc] initWithBytes:p length:k encoding:NSUTF8StringEncoding] ?: [[NSString alloc] initWithBytes:p length:k encoding:NSISOLatin1StringEncoding];
          if (!nivoPlainLine(l)) continue;
          const char *c = nivoRedact(l).UTF8String; size_t cn = strlen(c);
          if (n + cn + 1 > max && n) { whole = (size_t)(p - in); break; }   // the rest comes next time
          if (cn + 1 > max) continue;
          memcpy(out + n, c, cn); out[n + cn] = '\n'; n += cn + 1;
        }
      }
      memmove(in, in + whole, have - whole); have -= whole;
      if (n) return (ssize_t)n;
    }
    ssize_t r = read(STDIN_FILENO, in + have, MIN(sizeof in - have, 65536u));
    if (r < 0 && errno == EINTR) continue;
    if (r <= 0) { if (net) fclose(net); net = NULL; return r; }
    have += (size_t)r;
  }
}

static int nivoKeepLog(NSString *path) {
  signal(SIGHUP, SIG_IGN); signal(SIGINT, SIG_IGN);
  const size_t headMax = 256 << 10, tailMax = 512 << 10;
  NSString *t0 = [path stringByAppendingString:@".0"], *t1 = [path stringByAppendingString:@".1"], *mid = [path stringByAppendingString:@".mid"];
  NSCountedSet<NSString *> *seen = [NSCountedSet set];
  size_t midSize = 0; time_t lastTime = 0; BOOL lineStart = YES;
  FILE *f = fopen(path.fileSystemRepresentation, "a");
  size_t size = 0; BOOL head = YES;
  static char buf[65536]; ssize_t n;
  const BOOL netLog = getenv(kNetLog) != NULL;
  while ((n = netLog ? nivoNetFilter(path, buf, sizeof buf) : read(STDIN_FILENO, buf, sizeof buf)) > 0 || (n < 0 && errno == EINTR)) {   // keeps reading when the disk is full
    if (n < 0) continue;
    if (f && lineStart && time(NULL) - lastTime >= 30) { lastTime = time(NULL); @autoreleasepool { fputs(nivoTimeLine(@"").UTF8String, f); } }
    if (f) { fwrite(buf, 1, (size_t)n, f); fflush(f); }
    lineStart = buf[n - 1] == '\n';
    @autoreleasepool { nivoLookForFreeze(path, buf, (size_t)n); }
    if ((size += (size_t)n) < (head ? headMax : tailMax)) continue;
    if (f) fclose(f);
    @autoreleasepool {
      NSData *gone = head || midSize > 256 << 10 ? nil : [NSData dataWithContentsOfFile:t0];
      NSString *part = gone ? nivoTellingPart(nivoDecode(gone), seen) : nil;
      FILE *m = gone ? fopen(mid.fileSystemRepresentation, "a") : NULL;
      if (m) {
        if (!midSize) fputs("-- a part was left out here, except for these lines --\n", m);
        fputs(part.UTF8String, m); fclose(m);
        midSize += part.length + 1;
      }
    }
    if (!head) rename(t1.fileSystemRepresentation, t0.fileSystemRepresentation);
    f = fopen(t1.fileSystemRepresentation, "w");
    head = NO; size = 0;
  }
  if (f) { fputs(lineStart ? "" : "\n", f); fputs(nivoTimeLine(@" ended").UTF8String, f); fclose(f); }
  dispatch_sync(nivoFreezeQueue(), ^{});   // a recording that has begun is finished first
  return 0;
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

// --- Which logs belong to a game ---

// The names of the game's programs, lower case. Not deeper than Unreal keeps them, and never a long search.
static NSSet<NSString *> *nivoGamePrograms(NSDictionary *game) {
  NSMutableSet *names = [NSMutableSet set];
  if ([game[@"exe"] length]) [names addObject:[game[@"exe"] lastPathComponent].lowercaseString];
  NSDirectoryEnumerator *e = [game[@"dir"] length] ? [NSFileManager.defaultManager enumeratorAtPath:game[@"dir"]] : nil;
  int looked = 0;
  for (NSString *p in e) {
    if (++looked > 20000) break;
    if (e.level >= 5) [e skipDescendants];
    if ([p.pathExtension.lowercaseString isEqual:@"exe"]) [names addObject:p.lastPathComponent.lowercaseString];
  }
  // Helpers that many games bring along
  for (NSString *n in names.allObjects)
    for (NSString *w in @[@"unins", @"setup", @"redist", @"crash", @"dxwebsetup"]) if ([n containsString:w] || [n hasPrefix:@"steam"]) [names removeObject:n];   // but not PathOfExileSteam.exe
  return names;
}

// Started for this game, or a program of it ran in there: a running Steam prints for all games it starts
static BOOL nivoLogIsAbout(NSString *text, NSString *ident, NSSet<NSString *> *programs) {
  if ([text rangeOfString:[NSString stringWithFormat:@"\n%@%@\n", kLogGame, ident]].location != NSNotFound) return YES;
  if ([text hasPrefix:[NSString stringWithFormat:@"Steam, game %@,", ident]]) return YES;   // before 0.5.4
  NSString *low = text.lowercaseString;
  for (NSString *n in programs) if ([low containsString:[@"compatdb: " stringByAppendingString:n]]) return YES;
  return NO;
}

// --- What macOS itself reports ---

static BOOL nivoIsOurs(NSString *process, NSSet<NSString *> *programs) {
  NSString *n = process.lowercaseString;
  if ([n hasPrefix:@"wine"] || [n hasPrefix:@"nivovk"] || [n hasSuffix:@".exe"]) return YES;
  for (NSString *p in programs) if (n.length >= 6 && [p hasPrefix:n]) return YES;   // macOS cuts long names
  return NO;
}

// Safe single-file summary of a macOS gpuEvent or JetsamEvent .ips report (never leaks unrelated apps or UUIDs).
static NSString *nivoSingleSystemReportText(NSString *path, NSSet<NSString *> *programs) {
  NSDictionary *at = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil];
  if (!at || at.fileSize >= (8 << 20)) return @"This macOS report is too large to preview in-app.";
  NSString *all = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
  NSRange nl = [all rangeOfString:@"\n"];
  if (!all || nl.location == NSNotFound) return @"Could not read this macOS report.";
  NSDictionary *d = nivoKind([NSJSONSerialization JSONObjectWithData:[[all substringFromIndex:NSMaxRange(nl)] dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil], NSDictionary.class);
  if (!d) return @"Could not parse this macOS report.";
  NSString *base = path.lastPathComponent;
  if ([base hasPrefix:@"gpuEvent"]) {
    NSString *who = nivoKind(d[@"process_name"], NSString.class) ?: @"unknown";
    NSString *shownWho = nivoIsOurs(who, programs) ? who : @"another process (hidden)";
    NSDictionary *a = nivoKind(d[@"analysis"], NSDictionary.class);
    return [NSString stringWithFormat:@"macOS GPU Reset Report (%@)\nProcess: %@\nReason: %@ (%@)\nSignature: %@\n",
            base, shownWho, a[@"restart_reason_desc"] ?: @"?", a[@"restart_reason"] ?: @"?", a[@"signature"] ?: @"?"];
  }
  double page = [nivoKind(nivoKind(d[@"memoryStatus"], NSDictionary.class)[@"pageSize"], NSNumber.class) doubleValue] ?: 16384;
  NSMutableArray *ours = [NSMutableArray array];
  NSMutableOrderedSet *reasons = [NSMutableOrderedSet orderedSet];
  for (NSDictionary *q in nivoKind(d[@"processes"], NSArray.class)) {
    NSString *who = nivoKind(nivoKind(q, NSDictionary.class)[@"name"], NSString.class);
    double mb = [nivoKind(nivoKind(q, NSDictionary.class)[@"rpages"], NSNumber.class) doubleValue] * page / 1048576;
    NSString *why = nivoKind(nivoKind(q, NSDictionary.class)[@"reason"], NSString.class);
    if (why) [reasons addObject:why];
    if (nivoIsOurs(who, programs) && (why || mb > 500)) {
      [ours addObject:[NSString stringWithFormat:@"  %@ — %.0f MB%@", who, mb, why ? [@" (closed: " stringByAppendingFormat:@"%@)", why] : @""]];
    }
  }
  return [NSString stringWithFormat:@"macOS Memory Event (%@)\nReasons: %@\nNivoVK/Wine processes:\n%@\n",
          base, reasons.count ? [reasons.array componentsJoinedByString:@", "] : @"none",
          ours.count ? [ours componentsJoinedByString:@"\n"] : @"  (none above 500 MB)"];
}

// Resets of the graphics chip and programs that were closed because memory ran out, of the last three days. Only this
// Mac's administrators can read them.
static NSString *nivoSystemReports(NSSet<NSString *> *programs) {
  NSString *dir = @"/Library/Logs/DiagnosticReports";
  NSFileManager *fm = NSFileManager.defaultManager;
  NSArray *names = [fm contentsOfDirectoryAtPath:dir error:nil];
  if (!names) return @"macOS does not let this user read its reports.";
  NSMutableArray<NSArray *> *recent = [NSMutableArray array];
  for (NSString *n in names) {
    if (![n hasSuffix:@".ips"] || !([n hasPrefix:@"gpuEvent"] || [n hasPrefix:@"JetsamEvent"])) continue;
    NSString *p = [dir stringByAppendingPathComponent:n];
    NSDictionary *at = [fm attributesOfItemAtPath:p error:nil];
    NSDate *d = at[NSFileModificationDate];
    if (d && -d.timeIntervalSinceNow < 3 * 86400 && at.fileSize < 8 << 20) [recent addObject:@[d, p]];
  }
  [recent sortUsingComparator:^(NSArray *a, NSArray *b) { return [b[0] compare:a[0]]; }];
  NSMutableArray<NSString *> *out = [NSMutableArray array];
  int looked = 0;
  for (NSArray *r in recent) {
    if (out.count >= 6 || ++looked > 60) break;
    NSString *all = [NSString stringWithContentsOfFile:r[1] encoding:NSUTF8StringEncoding error:nil];
    NSRange nl = [all rangeOfString:@"\n"];
    if (!all || nl.location == NSNotFound) continue;
    NSDictionary *d = nivoKind([NSJSONSerialization JSONObjectWithData:[[all substringFromIndex:NSMaxRange(nl)] dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil], NSDictionary.class);
    if ([[r[1] lastPathComponent] hasPrefix:@"gpuEvent"]) {
      NSString *who = nivoKind(d[@"process_name"], NSString.class);
      NSDictionary *a = nivoKind(d[@"analysis"], NSDictionary.class);
      if (nivoIsOurs(who, programs)) [out addObject:[NSString stringWithFormat:@"%@: the graphics chip was reset while %@ used it: %@ (reason %@, signature %@)", r[0], who, a[@"restart_reason_desc"] ?: @"?", a[@"restart_reason"] ?: @"?", a[@"signature"] ?: @"?"]];
      continue;
    }
    double page = [nivoKind(nivoKind(d[@"memoryStatus"], NSDictionary.class)[@"pageSize"], NSNumber.class) doubleValue] ?: 16384;
    NSMutableArray *ours = [NSMutableArray array];
    NSMutableOrderedSet *reasons = [NSMutableOrderedSet orderedSet];   // also of other programs, but not their names
    for (NSDictionary *q in nivoKind(d[@"processes"], NSArray.class)) {
      NSString *who = nivoKind(nivoKind(q, NSDictionary.class)[@"name"], NSString.class);
      double mb = [nivoKind(nivoKind(q, NSDictionary.class)[@"rpages"], NSNumber.class) doubleValue] * page / 1048576;
      NSString *why = nivoKind(nivoKind(q, NSDictionary.class)[@"reason"], NSString.class);
      if (why) [reasons addObject:why];
      if (nivoIsOurs(who, programs) && (why || mb > 500)) [ours addObject:[NSString stringWithFormat:@"%@ %.0f MB%@", who, mb, why ? [@", closed: " stringByAppendingString:why] : @""]];
    }
    if (ours.count) [out addObject:[NSString stringWithFormat:@"%@: macOS closed programs because of memory (%@). Running for NivoVK: %@", r[0], [reasons.array componentsJoinedByString:@", "], [ours componentsJoinedByString:@"; "]]];
  }
  return out.count ? [out componentsJoinedByString:@"\n"] : @"No reset of the graphics chip and no lack of memory reported in the last three days.";
}

// Disk, displays, controllers and power
static NSString *nivoHardwareText(void) {
  NSMutableString *s = [NSMutableString string];
  NSNumber *freeBytes = [[NSURL fileURLWithPath:nivoSupportDir()] resourceValuesForKeys:@[NSURLVolumeAvailableCapacityForImportantUsageKey] error:nil][NSURLVolumeAvailableCapacityForImportantUsageKey];
  if (freeBytes) [s appendFormat:@"Free disk space: %lld GB\n", freeBytes.longLongValue / 1000000000];
  CGDirectDisplayID ids[8]; uint32_t n = 0;
  if (CGGetActiveDisplayList(8, ids, &n) == kCGErrorSuccess) for (uint32_t i = 0; i < n; i++) {
    CGDisplayModeRef m = CGDisplayCopyDisplayMode(ids[i]);
    if (!m) continue;
    [s appendFormat:@"Display: %zux%zu points, %zux%zu pixels, %.0f Hz%@%@\n", CGDisplayModeGetWidth(m), CGDisplayModeGetHeight(m), CGDisplayModeGetPixelWidth(m),
      CGDisplayModeGetPixelHeight(m), CGDisplayModeGetRefreshRate(m), CGDisplayIsBuiltin(ids[i]) ? @", built in" : @"", CGDisplayIsMain(ids[i]) ? @", main" : @""];
    CGDisplayModeRelease(m);
  }
  io_iterator_t it = 0;
  NSMutableOrderedSet *pads = [NSMutableOrderedSet orderedSet];
  if (IOServiceGetMatchingServices(MACH_PORT_NULL, IOServiceMatching("IOHIDDevice"), &it) == KERN_SUCCESS) {
    for (io_service_t d; (d = IOIteratorNext(it)); IOObjectRelease(d)) {
      id (^prop)(NSString *, Class) = ^(NSString *k, Class c) { return nivoKind(CFBridgingRelease(IORegistryEntryCreateCFProperty(d, (__bridge CFStringRef)k, kCFAllocatorDefault, 0)), c); };
      int use = [prop(@"PrimaryUsage", NSNumber.class) intValue];
      if ([prop(@"PrimaryUsagePage", NSNumber.class) intValue] != 1 || (use != 4 && use != 5)) continue;   // joystick, gamepad
      [pads addObject:[NSString stringWithFormat:@"%@ (%@, %04x:%04x)", prop(@"Product", NSString.class) ?: @"unnamed", prop(@"Transport", NSString.class) ?: @"?",
        [prop(@"VendorID", NSNumber.class) intValue], [prop(@"ProductID", NSNumber.class) intValue]]];
    }
    IOObjectRelease(it);
  }
  [s appendFormat:@"Controllers: %@\n", pads.count ? [pads.array componentsJoinedByString:@", "] : @"none"];
  NSProcessInfo *pi = NSProcessInfo.processInfo;
  [s appendFormat:@"Low Power Mode: %@, heat: %@\n", pi.lowPowerModeEnabled ? @"on" : @"off", @[@"normal", @"warm", @"hot, slowed down", @"critical"][MIN(3u, (NSUInteger)pi.thermalState)]];
  [s appendFormat:@"%@", nivoToolText(@"/usr/sbin/sysctl", @[@"vm.swapusage"])];
  return s;
}

// The newest three logs of the game. `others`: it has none, so they are the newest ones of any game.
static NSArray<NSString *> *nivoReportLogs(NSDictionary *game, NSSet<NSString *> *programs, BOOL *others) {
  NSArray<NSString *> *logs = nivoLogs();
  if (game && !nivoIsStoreApp(game)) {
    NSMutableArray *mine = [NSMutableArray array];
    for (NSString *l in logs) if (mine.count < 3 && nivoLogIsAbout(nivoReadLog(l), game[@"appid"], programs)) [mine addObject:l];
    if (mine.count) logs = mine;
    else if (others) *others = YES;
  }
  return [logs subarrayWithRange:NSMakeRange(0, MIN(logs.count, 3u))];
}

// `game` nil = about NivoVK itself; `messages`: what the Launcher showed; `happened`: in the user's words.
static NSString *nivoReportText(NSDictionary *game, NSDictionary *cfg, NSArray<NSString *> *messages, NSString *happened) {
  NSMutableString *s = [NSMutableString string];
  void (^part)(NSString *, NSString *) = ^(NSString *title, NSString *text) {
    if (text.length) [s appendFormat:@"\n== %@ ==\n%@\n", title, [text stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet]];
  };
  char *buf = NULL; size_t len = 0;
  FILE *o = open_memstream(&buf, &len);
  if (o) { nivoPrintDoctor(o, NO); fclose(o); }
  NSString *doctor = buf ? [[NSString alloc] initWithBytes:buf length:len encoding:NSUTF8StringEncoding] : nil;
  free(buf);

  part(@"What happened", happened);
  part(@"System", [NSString stringWithFormat:@"%@\n%@\n%@", nivoMacText(), nivoMacOSText(), doctor ?: @""]);
  part(@"This Mac right now", nivoHardwareText());
  NSSet<NSString *> *programs = nivoGamePrograms(game);
  if (game) {
    NSMutableString *g = [NSMutableString stringWithFormat:@"%@ (%@)\n", game[@"name"], nivoStoreText(game)];
    NSDictionary *p = nivoKind(nivoKind(cfg[@"games"], NSDictionary.class)[game[@"appid"]], NSDictionary.class);
    for (NSString *k in [p.allKeys sortedArrayUsingSelector:@selector(compare:)]) [g appendFormat:@"  %@ = %@\n", k, p[k]];
    NSDictionary *run = nivoKind(nivoKind(cfg[@"last_run"], NSDictionary.class)[game[@"appid"]], NSDictionary.class);
    NSMutableArray *seen = [NSMutableArray array];
    for (NSString *k in [run.allKeys sortedArrayUsingSelector:@selector(compare:)]) [seen addObject:[NSString stringWithFormat:@"%@=%@", k, run[k]]];
    if (seen.count) [g appendFormat:@"Last time it ran: %@\n", [seen componentsJoinedByString:@" "]];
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
  part(@"macOS about the graphics chip and memory", nivoSystemReports(programs));
  BOOL others = NO;
  NSArray<NSString *> *logs = nivoReportLogs(game, programs, &others);
  if (others) part(@"Logs", @"There is no log of this game, so these are the newest ones.");
  if (!game || nivoIsStoreApp(game)) {   // a black Steam window
    NSString *steam = nivoSteamProcessLog().stringByDeletingLastPathComponent;
    part(@"Steam's windows", nivoTrimLog(nivoReadLog([steam stringByAppendingPathComponent:@"cef_log.txt"]), 0, 40));
    part(@"Steam's windows and the graphics chip", nivoTrimLog(nivoReadLog([steam stringByAppendingPathComponent:@"webhelper_gpu.txt"]), 40, 0));
  }
  for (NSString *l in logs) {
    part([@"Log " stringByAppendingString:l.lastPathComponent], nivoTrimLog(nivoReadLog(l), 150, 500));
    part([@"Network log " stringByAppendingString:l.lastPathComponent], nivoRedact(nivoReadLog([l stringByAppendingString:@".net"])));
  }
  // The newest two of this game, also when it was started a few times since
  NSMutableArray<NSString *> *freezes = [NSMutableArray array];
  NSFileManager *fm = NSFileManager.defaultManager;
  for (NSString *l in nivoLogs()) for (int i = 1; i <= kFreezes; i++)
    if ([fm fileExistsAtPath:nivoFreezeFile(l, i)]) [freezes addObject:nivoFreezeFile(l, i)];
  if (programs.count) [freezes filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSString *f, NSDictionary *b) {
    (void)b;
    for (NSString *l in nivoFreezeText(f).lowercaseString ? [nivoFreezeText(f).lowercaseString componentsSeparatedByString:@"\n"] : @[])
      if ([l hasPrefix:@"program: "]) { for (NSString *n in programs) if ([l hasSuffix:n]) return YES; return NO; }
    return YES;
  }]];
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

// A ZIP with report.txt and the whole logs, which the report only has parts of. All of it goes through nivoRedact.
static BOOL nivoSaveReport(NSDictionary *game, NSDictionary *cfg, NSArray<NSString *> *messages, NSString *happened, NSURL *to, NSError **e) {
  NSFileManager *fm = NSFileManager.defaultManager;
  NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:[@"nivovk-report-" stringByAppendingString:NSUUID.UUID.UUIDString]];
  NSString *dir = [tmp stringByAppendingPathComponent:@"NivoVK report"], *logDir = [dir stringByAppendingPathComponent:@"logs"];
  NSString *zip = [tmp stringByAppendingPathComponent:@"report.zip"];
  BOOL ok = [fm createDirectoryAtPath:logDir withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions: @0700} error:e] &&
            [nivoReportText(game, cfg, messages, happened) writeToFile:[dir stringByAppendingPathComponent:@"report.txt"] atomically:YES encoding:NSUTF8StringEncoding error:e];
  if (ok) for (NSString *l in nivoReportLogs(game, nivoGamePrograms(game), NULL)) {
    ok = [nivoRedact(nivoReadLog(l)) writeToFile:[logDir stringByAppendingPathComponent:l.lastPathComponent] atomically:YES encoding:NSUTF8StringEncoding error:e];
    if (!ok) break;
  }
  if (ok && nivoRunTask(@"/usr/bin/ditto", @[@"-c", @"-k", @"--norsrc", @"--keepParent", dir, zip], nil, nil) != 0) {
    ok = NO;
    if (e) *e = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileWriteUnknownError userInfo:@{NSLocalizedDescriptionKey: @"The ZIP file could not be made."}];
  }
  if (ok) {
    NSData *d = [NSData dataWithContentsOfFile:zip options:NSDataReadingMappedIfSafe error:e];
    ok = d && [d writeToURL:to options:NSDataWritingAtomic error:e];
  }
  [fm removeItemAtPath:tmp error:nil];
  return ok;
}

// The user's words for the web page or the mail. A link has little room; the report has all of it.
static NSString *nivoHappened(NSString *happened) {
  NSString *t = [happened stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: @"";
  return t.length > 1500 ? [[t substringToIndex:[t rangeOfComposedCharacterSequenceAtIndex:1500].location] stringByAppendingString:@"…"] : t;
}

static NSString *const kSupportEmail = @"nivogli.nivovk@gmail.com";

static NSURL *nivoReportURL(NSDictionary *game, NSString *file, NSString *happened) {
  NSMutableString *b = [NSMutableString stringWithFormat:
    @"**What happened? What did you do just before?**\n%@\n\n**Does it happen every time?**\n\n\n**Report file**\nDrag “%@” from Finder into this box.\n\n---\n", nivoHappened(happened), file];
  if (game) [b appendFormat:@"Game: %@ (%@)\n", game[@"name"], nivoStoreText(game)];
  [b appendFormat:@"NivoVK %@, %@\n%@, %@\n", kNivoVKVersion, nivoWineText(), nivoMacOSText(), nivoMacText()];
  NSURLComponents *u = [NSURLComponents componentsWithString:@"https://github.com/nivogli/nivovk/issues/new"];
  u.queryItems = @[[NSURLQueryItem queryItemWithName:@"title" value:game ? [game[@"name"] stringByAppendingString:@": "] : @""],
                   [NSURLQueryItem queryItemWithName:@"body" value:nivoRedact(b)]];
  u.percentEncodedQuery = [u.percentEncodedQuery stringByReplacingOccurrencesOfString:@"+" withString:@"%2B"];
  return u.URL;
}

static NSURL *nivoReportMailURL(NSDictionary *game, NSString *file, NSString *happened) {
  NSMutableString *b = [NSMutableString stringWithFormat:
    @"What happened? What did you do just before?\n%@\n\nDoes it happen every time?\n\n\nReport file: please attach “%@” from Finder.\n\n---\n", nivoHappened(happened), file];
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
