// Keeps the window tests out of the real NivoVK folder: they write and delete games, stores, add-ons and settings.
// Copyright 2026 Sercan Firat, Nivogli · SPDX-License-Identifier: Apache-2.0
#import <Foundation/Foundation.h>
#include <pwd.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <unistd.h>

#define TEST_HOME_MARK @".nivovk-test-home"

static NSString *testRealHome(void) {   // not from $HOME, which a caller can change
  struct passwd *pw = getpwuid(getuid());
  return [pw ? @(pw->pw_dir) : NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/NivoVK"];
}

// Whether path is dir or below it, also through links or another spelling
static BOOL testInside(NSString *path, NSString *dir) {
  struct stat d, s;
  char *r = realpath(path.fileSystemRepresentation, NULL);
  if (!r) return NO;
  NSString *p = @(r); free(r);
  if (stat(dir.fileSystemRepresentation, &d)) return NO;
  for (;; p = p.stringByDeletingLastPathComponent) {
    if (!stat(p.fileSystemRepresentation, &s) && s.st_dev == d.st_dev && s.st_ino == d.st_ino) return YES;
    if (p.length <= 1) return NO;
  }
}

// Why the tests must not run in home, or nil
static NSString *testHomeProblem(NSString *home, NSString *real) {
  BOOL isDir = NO;
  NSFileManager *fm = NSFileManager.defaultManager;
  if (!home.length) return @"no folder given";
  if (!home.isAbsolutePath) return @"the folder needs a full path";
  if (![fm fileExistsAtPath:home isDirectory:&isDir] || !isDir) return @"the folder does not exist";
  if (testInside(home, real) || testInside(real, home)) return @"this is the real NivoVK folder, or a folder in or around it";
  if (![fm fileExistsAtPath:[home stringByAppendingPathComponent:TEST_HOME_MARK]])
    return [NSString stringWithFormat:@"it has no %@ file. Create one only in a copy that may be changed and deleted", TEST_HOME_MARK];
  char *r = realpath(home.fileSystemRepresentation, NULL);
  if (!r) return @"the folder cannot be read";
  NSString *root = @(r); free(r);
  __block NSString *bad = nil;
  NSDirectoryEnumerator *e = [fm enumeratorAtURL:[NSURL fileURLWithPath:root] includingPropertiesForKeys:@[NSURLIsSymbolicLinkKey] options:0
                                    errorHandler:^BOOL(NSURL *u, NSError *err) { (void)err; bad = [@"cannot check " stringByAppendingString:u.path]; return NO; }];
  for (NSURL *u in e) {
    NSNumber *link = nil;
    [u getResourceValue:&link forKey:NSURLIsSymbolicLinkKey error:nil];
    if (link.boolValue && testInside(u.path, real)) return [@"a link in it leads to the real NivoVK folder: " stringByAppendingString:u.path];
  }
  return bad;
}

// Call first in main. Also drops variables that would lead the tests to files elsewhere.
__attribute__((unused)) static void testRequireHome(void) {
  const char *h = getenv("NIVOVK_HOME");
  NSString *why = testHomeProblem(h ? @(h) : nil, testRealHome());
  if (why) {
    fprintf(stderr, "REFUSED: NIVOVK_HOME=%s: %s\n", h ?: "", why.UTF8String);
    exit(2);
  }
  unsetenv("MESA_KK_NR_CTRL");
  unsetenv("NIVOVK_LUTS_DIR");
}
