// Checks the guard of the window tests. Only creates files in a temporary folder; opens nothing.
// Copyright 2026 Sercan Firat, Nivogli · SPDX-License-Identifier: Apache-2.0
#include "test_home.h"

static int fails;
#define OK(c) do { if (!(c)) { fails++; fprintf(stderr, "FAIL %d: %s\n", __LINE__, #c); } } while (0)

int main(void) {
  @autoreleasepool {
    char t[] = "/tmp/nivovk-home-test.XXXXXX";
    if (!mkdtemp(t)) return 2;
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *top = @(t), *real = [top stringByAppendingPathComponent:@"Support/NivoVK"], *copy = [top stringByAppendingPathComponent:@"copy"];
    void (^dir)(NSString *) = ^(NSString *p) { [fm createDirectoryAtPath:p withIntermediateDirectories:YES attributes:nil error:nil]; };
    void (^mark)(NSString *) = ^(NSString *p) { [fm createFileAtPath:[p stringByAppendingPathComponent:TEST_HOME_MARK] contents:NSData.data attributes:nil]; };
    dir([real stringByAppendingPathComponent:@"prefix/drive_c"]); dir([copy stringByAppendingPathComponent:@"prefix"]);

    OK(testHomeProblem(nil, real) && testHomeProblem(@"", real) && testHomeProblem(@"copy", real));
    OK(testHomeProblem([top stringByAppendingPathComponent:@"missing"], real));
    OK([testHomeProblem(copy, real) containsString:TEST_HOME_MARK]);
    mark(copy); OK(!testHomeProblem(copy, real));
    OK(!testHomeProblem(copy, [top stringByAppendingPathComponent:@"not installed"]));

    // The real folder is refused even with the marker, under any name
    mark(real); mark(top); mark([real stringByAppendingPathComponent:@"prefix"]);
    NSString *link = [top stringByAppendingPathComponent:@"link"];
    [fm createSymbolicLinkAtPath:link withDestinationPath:real error:nil];
    for (NSString *p in @[real, [real stringByAppendingString:@"/"], [real stringByAppendingPathComponent:@"prefix"], [copy stringByAppendingString:@"/../Support/NivoVK"], link, top])
      if (![testHomeProblem(p, real) containsString:@"real NivoVK folder"]) { fails++; fprintf(stderr, "FAIL allowed: %s\n", p.UTF8String); }

    // Links in the copy: to the real folder no, elsewhere yes (Wine's z: leads to /)
    [fm createSymbolicLinkAtPath:[copy stringByAppendingPathComponent:@"prefix/z:"] withDestinationPath:@"/" error:nil];
    [fm createSymbolicLinkAtPath:[copy stringByAppendingPathComponent:@"prefix/broken"] withDestinationPath:@"/nowhere/x" error:nil];
    OK(!testHomeProblem(copy, real));
    [fm createSymbolicLinkAtPath:[copy stringByAppendingPathComponent:@"prefix/drive_c"] withDestinationPath:[real stringByAppendingPathComponent:@"prefix/drive_c"] error:nil];
    OK([testHomeProblem(copy, real) containsString:@"a link in it"]);

    // This Mac's own folder. The check only reads.
    if ([fm fileExistsAtPath:testRealHome()]) OK(testHomeProblem(testRealHome(), testRealHome()));
    [fm removeItemAtPath:top error:nil];
    fprintf(stderr, "home_test: %d failed\n", fails);
  }
  return fails != 0;
}
