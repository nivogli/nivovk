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
      NSString *rep = nivoReportText(nil, @{}, @[]);
      for (NSTask *g in games) [g terminate];
      OK(count(rep, @"== What the game did while it was frozen") == 2 && count(rep, @"Call graph:") == 2 && count(rep, @"nanosleep") > 0 && !count(rep, @"Binary Images:"));
      OK(![fm fileExistsAtPath:[log stringByAppendingString:@".freeze3"]] && nivoLogs().count == 3);
      OK(count(rep, @"Graphics chip: \"") == 2 && count(rep, @"CPU %, memory in KB") == 2 && count(rep, @"sleep\n") >= 2);
      OK(count(rep, ([NSString stringWithFormat:@"kk-watch: pid %d:", games.lastObject.processIdentifier])) == 1);   // the last one is there
      OK(nivoIsStoreProgram(@"C:\\Steam\\steamwebhelper.exe") && !nivoIsStoreProgram(@"D:\\Games\\DOOMTheDarkAges.exe"));
      // Also after five more starts
      for (int i = 0; i < 5; i++) [@"Steam\n" writeToFile:[nivoLogsDir() stringByAppendingPathComponent:[NSString stringWithFormat:@"20300101-00000%d-1-1.txt", i]] atomically:YES encoding:NSUTF8StringEncoding error:nil];
      rep = nivoReportText(nil, @{}, @[]);
      OK(count(rep, @"== What the game did while it was frozen") == 2 && count(rep, ([@"== Log " stringByAppendingString:log.lastPathComponent])) == 1);
      [NSFileManager.defaultManager removeItemAtPath:home error:nil];
    }
    puts(fails ? "report test FAILED" : "report test OK");
  }
  return fails != 0;
}
