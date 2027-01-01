// What a problem report keeps of a long log and of a crash. Makes its own empty folder and never uses yours.
// Copyright 2026 Sercan Firat, Nivogli · SPDX-License-Identifier: Apache-2.0
// build: see `make report-test`. With a log file as argument it prints what a report would keep of it.
#define main nivovk_main
#include "../src/nivovk_launcher.m"
#undef main

static int fails;
#define OK(c) do { if (!(c)) { fails++; fprintf(stderr, "FAIL %d: %s\n", __LINE__, #c); } } while (0)

static NSUInteger count(NSString *s, NSString *what) { return [s componentsSeparatedByString:what].count - 1; }

int main(int argc, char **argv) {
  @autoreleasepool {
    if (argc > 1) { puts(nivoTrimLog([NSString stringWithContentsOfFile:@(argv[1]) encoding:NSISOLatin1StringEncoding error:nil] ?: @"", 150, 500).UTF8String); return 0; }
    OK([nivoTrimLog(@"a\nb\nb\nb\nc\nd\ne\nf", 2, 2) isEqual:@"a\nb\n… 3 lines left out …\ne\nf"]);
    OK([nivoTrimLog(@"a\nb", 1, 1) isEqual:@"a\nb"] && [nivoTrimLog(@"", 1, 1) isEqual:@""]);
    // DOOM on M3 (issue 5): the reason is in the middle, and one message fills the end
    NSMutableString *t = [NSMutableString string];
    for (int i = 0; i < 2000; i++) [t appendFormat:@"%04x:fixme:one:thing%c%c stub\n", i, 'a' + i % 26, 'a' + i / 26 % 26];
    [t appendString:@"compatdb: DOOMTheDarkAges.exe [x86_64]\nMESA: warning: vkCreateDevice: X.samplerFilterMinmax not supported\n"];
    for (int i = 0; i < 50; i++) [t appendFormat:@"%04x:err:again: 0x%x\n", i, i * 77];
    for (int i = 0; i < 1000; i++) [t appendFormat:@"other %c%c%c\n", 'a' + i % 26, 'a' + i / 26 % 26, 'a' + i / 676];
    [t appendString:@"last words\n"];
    for (int i = 0; i < 3000; i++) [t appendFormat:@"%04x:fixme:appbar:handle hwnd=%x\n", i, i * 3];
    NSString *r = nivoTrimLog(t, 150, 500);
    OK(count(r, @"samplerFilterMinmax") == 1 && count(r, @"DOOMTheDarkAges.exe") == 1 && count(r, @"err:again") == 3);
    OK(count(r, @"last words") == 1 && count(r, @"fixme:appbar") == 100 && [r hasSuffix:@"hwnd=2325"]);
    OK(count(r, @"\n") < 900);
    // What the driver says about each queue and each freeze stays, although only the numbers differ
    [t setString:@""];
    for (int i = 0; i < 300; i++) [t appendFormat:@"start %d\n", i];
    for (int i = 0; i < 8; i++) [t appendFormat:@"MESA: warning: kk-watch: queue %d: 1 commits not finished\n", i];
    [t appendString:@"MESA: error: GPU error X after 1.0 ms: y\n"];
    for (int i = 0; i < 2000; i++) [t appendFormat:@"other %c%c%c\n", 'g' + i % 20, 'g' + i / 20 % 20, 'g' + i / 400];
    r = nivoTrimLog(t, 150, 500);
    OK(count(r, @"kk-watch: queue") == 8 && count(r, @"GPU error X") == 1);
    // Never more than 200 telling lines, the first and the last ones
    [t setString:@""];
    for (int i = 0; i < 676; i++) [t appendFormat:@"err:x%c%c\n", 'g' + i % 20, 'g' + i / 20 % 20];
    r = nivoTrimLog(t, 10, 10);
    OK(count(r, @"err:") <= 220);
    // Sign-in details with a space, IPv6 and IPv4 go; times, Wine's prefixes, versions and C++ names stay
    r = nivoRedact(@"-password hunter2 -user bob -windowed\n--token \"a b\" -session -novid\n2a02:908:1a2b:3c4d:5e6f:7081:92a3:b4c5 fe80::1 10.1.2.3\n12:34:56 0024:err:x std::vector::size version 1.0.1.2 v2.0.3.4\n");
    OK(!count(r, @"hunter2") && !count(r, @"bob") && !count(r, @"a b") && count(r, @"-windowed") == 1 && count(r, @"-novid") == 1);
    OK(!count(r, @"2a02") && !count(r, @"fe80") && !count(r, @"10.1.2.3") && count(r, @"<IP address>") == 3);
    OK(count(r, @"12:34:56 0024:err:x std::vector::size version 1.0.1.2 v2.0.3.4") == 1);
    OK([nivoRedact(@"NivoVK 0.5.6.1 on 10.1.2.3") isEqual:@"NivoVK 0.5.6.1 on <IP address>"]);
    // The network log: only known functions, and nothing of headers, data, queries and names
    if (getenv("NETLOG_SAMPLE")) for (NSString *l in [[NSString stringWithContentsOfFile:@(getenv("NETLOG_SAMPLE")) encoding:NSISOLatin1StringEncoding error:nil] componentsSeparatedByString:@"\n"]) {
      NSString *k = nivoNetLine(l.UTF8String, strlen(l.UTF8String));
      if (k) puts(k.UTF8String);
    }
    NSString *(^net)(const char *) = ^(const char *l) { return nivoNetLine(l, strlen(l)); };
    r = net("1.0:0020:0024:trace:winhttp:WinHttpOpenRequest 0002, L\"GET\", L\"/users/xuid(2533274800000001)/abc?token=SECRET\", (null)");
    OK(count(r, @"/users/<id>/abc?<removed>") == 1 && !count(r, @"25332") && !count(r, @"SECRET"));
    r = net("1.0:0020:0024:trace:winhttp:WinHttpOpenRequest 0002, L\"POST\", L\"/titles/abc/sessions/0a1b2c3d-0a1b-0a1b-0a1b-0a1b2c3d4e5f/x\", (null)");
    OK(count(r, @"/titles/abc/sessions/<id>/x") == 1);
    OK([net("1.0:0020:0024:trace:winhttp:WinHttpSendRequest 0003, L\"Authorization: XBL3.0 x=SECRET;SECRET\\r\\nX: SECRET\", 4294967295, 1, 10, 10, 0") hasSuffix:@"WinHttpSendRequest 0003"]);
    OK(!net("1.0:0020:0024:trace:winhttp:process_header L\"Authorization\": L\"SECRET\" 0xa0000000") && !net("1.0:0020:0024:trace:winhttp:send_request full request: \"GET SECRET\""));
    OK(!net("1.0:0020:0024:trace:winhttp:read_reply raw headers: L\"HTTP/1.1 200 OK\\r\\nSet-Cookie: SECRET\"") && !net("0024:fixme:x:y z"));
    OK(count(net("1.0:0020:0024:trace:winhttp:read_reply version [\"HTTP/1.1\"] status code [L\"404\"] status text [\"Not Found\"]"), @"404") == 1);
    OK(count(net("1.0:0020:0024:trace:winhttp:WinHttpConnect 0001, L\"title.mgt.xboxlive.com\", 443, 0"), @"title.mgt.xboxlive.com") == 1);
    OK(nivoPlainLine(@"1.0:0020:0024:fixme:x:y z") && nivoPlainLine(@"0024:err:x:y z") && nivoPlainLine(@"compatdb: Gears5.exe") && !nivoPlainLine(@"x=SECRET;SECRET\\r\\nX-Test: SECRET"));
    OK([nivoNetDebug(@[@"a.exe", @"b,c.exe"], nil) isEqual:@"a.exe:+timestamp,a.exe:+pid,a.exe:+winhttp,a.exe:+winsock"] && nivoIsManagedEnvKey(@"WINEDEBUG"));
    // One wrong byte changes its own line only
    OK([nivoDecode([NSData dataWithBytes:"Jos\xc3\xa9\n\xff\nJos\xc3\xa9" length:13]) isEqual:@"José\nÿ\nJosé"]);
    OK(nivoToolText(@"/bin/echo", @[@"x"]).length == 1);
    // Which game a log is about
    NSSet *doom = [NSSet setWithObject:@"doomthedarkages.exe"];
    OK(nivoLogIsAbout(@"DOOM, NivoVK 1\nGame id: 77\n", @"77", nil) && nivoLogIsAbout(@"Steam, NivoVK 1\ncompatdb: DOOMTheDarkAges.exe [x]", @"77", doom));
    OK(!nivoLogIsAbout(@"Steam, game 777, NivoVK 1\nGame id: 777\ncompatdb: other.exe", @"77", doom));
    OK(nivoIsOurs(@"DOOMTheDarkAge", doom) && nivoIsOurs(@"wine64", doom) && !nivoIsOurs(@"Safari", doom) && !nivoIsOurs(nil, doom));
    // A crash of "wine" names what was started before it
    NSString *home = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"nivovk-report-test-%d", getpid()]];
    setenv("NIVOVK_HOME", home.fileSystemRepresentation, 1);
    OK([nivoLogsDir() hasPrefix:home]);
    if ([nivoLogsDir() hasPrefix:home]) {
      [NSFileManager.defaultManager createDirectoryAtPath:nivoLogsDir() withIntermediateDirectories:YES attributes:nil error:nil];
      NSDateFormatter *df = [[NSDateFormatter alloc] init]; df.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
      NSArray *what = @[@"Steam", @"Epic, game 7", @"GOG"];
      for (int i = 0; i < 3; i++) {
        df.dateFormat = @"yyyyMMdd-HHmmss";
        NSString *n = [[df stringFromDate:[NSDate dateWithTimeIntervalSince1970:1780000000 + i * 600]] stringByAppendingString:@"-1-1.txt"];
        [[what[i] stringByAppendingString:@"\nmore\n"] writeToFile:[nivoLogsDir() stringByAppendingPathComponent:n] atomically:YES encoding:NSUTF8StringEncoding error:nil];
      }
      df.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0]; df.dateFormat = @"yyyy-MM-dd HH:mm:ss.SSSS Z";
      NSString *(^at)(int) = ^(int s) { return nivoStartedBefore([df stringFromDate:[NSDate dateWithTimeIntervalSince1970:1780000000 + s]]); };
      OK([at(900) hasPrefix:@"Epic, game 7 (log "] && [at(5000) hasPrefix:@"GOG"] && !at(-60) && !nivoStartedBefore(@"x") && !nivoStartedBefore(nil));
      // The driver's line about a freeze, also in two parts, makes macOS record that process; the last two stay
      NSString *log = nivoLogs().firstObject;
      NSFileManager *fm = NSFileManager.defaultManager;
      nivoLookForFreeze(log, "kk-watch: queue 0: 1 commits\nabc", 32);
      NSMutableArray<NSTask *> *games = [NSMutableArray array];
      for (size_t cut = 1; cut < 100; cut += 32) {
        [games addObject:[NSTask launchedTaskWithExecutableURL:[NSURL fileURLWithPath:@"/bin/sleep"] arguments:@[@"60"] error:nil terminationHandler:nil]];
        const char *c = [NSString stringWithFormat:@"MESA: warning: kk-watch: pid %d: no new frame for 15 s after frame 7\n", games.lastObject.processIdentifier].UTF8String;
        const size_t part = MIN(cut, strlen(c));
        nivoLookForFreeze(log, c, part); nivoLookForFreeze(log, c + part, strlen(c) - part);
      }
      dispatch_sync(nivoFreezeQueue(), ^{});
      NSString *rep = nivoReportText(nil, @{}, @[], @"It froze in /Users/somebody/Games");
      OK(count(rep, @"== What happened ==") == 1 && count(rep, @"It froze in") == 1 && !count(rep, @"somebody"));
      for (NSTask *g in games) [g terminate];
      OK(count(rep, @"== What the game did while it was frozen") == 2 && count(rep, @"Call graph:") == 2 && count(rep, @"nanosleep") > 0 && !count(rep, @"Binary Images:"));
      OK(![fm fileExistsAtPath:[log stringByAppendingString:@".freeze3"]] && nivoLogs().count == 3);
      OK(count(rep, @"Graphics chip: \"") == 2 && count(rep, @"CPU %, memory in KB") == 2 && count(rep, @"sleep\n") >= 2);
      OK(count(rep, ([NSString stringWithFormat:@"kk-watch: pid %d:", games.lastObject.processIdentifier])) == 1);   // the last one is there
      OK(nivoIsStoreProgram(@"C:\\Steam\\steamwebhelper.exe") && !nivoIsStoreProgram(@"D:\\Games\\DOOMTheDarkAges.exe"));
      // Also after five more starts
      for (int i = 0; i < 5; i++) [@"Steam\n" writeToFile:[nivoLogsDir() stringByAppendingPathComponent:[NSString stringWithFormat:@"20300101-00000%d-1-1.txt", i]] atomically:YES encoding:NSUTF8StringEncoding error:nil];
      rep = nivoReportText(nil, @{}, @[], nil);
      OK(!count(rep, @"== What happened =="));
      OK(count(rep, @"== What the game did while it was frozen") == 2 && count(rep, ([@"== Log " stringByAppendingString:log.lastPathComponent])) == 1);
      // The ZIP: the report and the whole logs, cleaned as well
      NSMutableString *big = [NSMutableString string];
      for (int i = 0; i < 3000; i++) [big appendFormat:@"line %d\n", i];
      [big appendString:@"-password hunter2\n"];
      [big writeToFile:[nivoLogsDir() stringByAppendingPathComponent:@"20310101-000000-1-1.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
      NSString *zip = [home stringByAppendingPathComponent:@"r.zip"], *un = [home stringByAppendingPathComponent:@"un"];
      NSError *ze = nil;
      OK(nivoSaveReport(nil, @{}, @[], @"Crash", [NSURL fileURLWithPath:zip], &ze) && !ze);
      OK(nivoRunTask(@"/usr/bin/ditto", @[@"-x", @"-k", zip, un], nil, nil) == 0);
      NSString *in = [un stringByAppendingPathComponent:@"NivoVK report"];
      OK(count([NSString stringWithContentsOfFile:[in stringByAppendingPathComponent:@"report.txt"] encoding:NSUTF8StringEncoding error:nil], @"== What happened ==\nCrash") == 1);
      NSString *whole = [NSString stringWithContentsOfFile:[in stringByAppendingPathComponent:@"logs/20310101-000000-1-1.txt"] encoding:NSUTF8StringEncoding error:nil];
      OK(count(whole, @"line 1500\n") == 1 && !count(whole, @"hunter2"));
      OK([fm contentsOfDirectoryAtPath:[in stringByAppendingPathComponent:@"logs"] error:nil].count == 3);
      OK(!nivoSaveReport(nil, @{}, @[], nil, [NSURL fileURLWithPath:@"/nonexistent/r.zip"], &ze) && ze);
      OK([nivoReportURL(nil, @"r.zip", @"It froze") .absoluteString containsString:@"It%20froze"] && nivoHappened([@"" stringByPaddingToLength:9000 withString:@"x" startingAtIndex:0]).length == 1501);
      [NSFileManager.defaultManager removeItemAtPath:home error:nil];
    }
    puts(fails ? "report test FAILED" : "report test OK");
  }
  return fails != 0;
}
