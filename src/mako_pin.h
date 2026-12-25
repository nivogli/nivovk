// The MAKO FG helper NivoVK runs, by the SHA-256 of its program. Launcher and panel check the same one.
// Copyright 2026 Sercan Firat (Nivogli) · SPDX-License-Identifier: Apache-2.0
#pragma once
#include <CommonCrypto/CommonDigest.h>

static NSString *const kMakoHostBinSha = @"b25e2ba2b6194b81ae4c4470500b3c89f023609aa76952efcc615237bd82881b";

static NSString *nivoSha256File(NSString *path) {
  NSData *data = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:nil];
  if (!data) return nil;
  unsigned char digest[CC_SHA256_DIGEST_LENGTH];
  CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
  NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
  for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) {
    [hex appendFormat:@"%02x", digest[i]];
  }
  return hex;
}

// macOS starts MAKO's helper when a game first uses it, and then leaves it running. End it once no game needs it; the next
// game gets a new one.
static NSString *const kMakoServiceName = @"io.nivovk.mako-fg";
static inline void nivoEndMakoHelper(void) {
  NSTask *t = [[NSTask alloc] init];
  t.executableURL = [NSURL fileURLWithPath:@"/bin/launchctl"];
  t.arguments = @[@"kill", @"SIGTERM", [NSString stringWithFormat:@"gui/%u/%@", (unsigned)getuid(), kMakoServiceName]];
  t.standardOutput = t.standardError = NSFileHandle.fileHandleWithNullDevice;
  [t launchAndReturnError:nil];
}
