// NivoVK — Static PE32/PE32+ import checker ("See what it needs") & _CommonRedist detector
// Copyright 2026 Sercan Firat (Nivogli) · SPDX-License-Identifier: Apache-2.0
//
// Pure read-only bounded pread() parser: never executes the binary, never mmap()s external volumes.

#pragma once
#import <Foundation/Foundation.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/stat.h>

enum {
  kPeDosMagic = 0x5A4D,                // "MZ"
  kPeNtSignature = 0x00004550,         // "PE\0\0"
  kPeOptMagic32 = 0x010B,
  kPeOptMagic64 = 0x020B,
  kPeMachineI386 = 0x014C,
  kPeMachineAmd64 = 0x8664,
  kPeMachineArm64 = 0xAA64,
  kPeDirImport = 1,
  kPeDirDelayImport = 13,
  kPeDirClr = 14,
  kPeMaxSections = 96,
  kPeMaxImportDlls = 512,
  kPeMaxImportSymbols = 4096,
  kPeMaxNameBytes = 256,
  kPeRedistMaxDepth = 3,
  kPeRedistMaxEntries = 512,
};

typedef struct {
  uint32_t virtualSize;
  uint32_t virtualAddress;
  uint32_t rawSize;
  uint32_t rawOffset;
} NivoPeSection;

static BOOL nivoPeReadAt(int fd, uint64_t fileSize, uint64_t off, void *buf, size_t len) {
  if (len == 0) return YES;
  if (off > fileSize || len > fileSize - off) return NO;
  ssize_t got = pread(fd, buf, len, (off_t)off);
  return got == (ssize_t)len;
}

static uint16_t nivoPeU16(const uint8_t *p) { return (uint16_t)p[0] | ((uint16_t)p[1] << 8); }
static uint32_t nivoPeU32(const uint8_t *p) {
  return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}
static uint64_t nivoPeU64(const uint8_t *p) {
  return (uint64_t)nivoPeU32(p) | ((uint64_t)nivoPeU32(p + 4) << 32);
}

// Converts an RVA to a file offset, bounded by MIN(VirtualSize, SizeOfRawData) so BSS is never read.
// Also returns the remaining readable bytes within that section in `outRemain` (if non-NULL).
static BOOL nivoPeRvaToOffset(uint32_t rva, const NivoPeSection *secs, uint16_t nsec, uint64_t *outOff, uint32_t *outRemain) {
  for (uint16_t i = 0; i < nsec; i++) {
    uint32_t span = secs[i].virtualSize < secs[i].rawSize ? secs[i].virtualSize : secs[i].rawSize;
    if (span == 0) span = secs[i].rawSize;
    if (rva >= secs[i].virtualAddress && (rva - secs[i].virtualAddress) < span) {
      uint32_t delta = rva - secs[i].virtualAddress;
      *outOff = (uint64_t)secs[i].rawOffset + (uint64_t)delta;
      if (outRemain) *outRemain = span - delta;
      return YES;
    }
  }
  return NO;
}

static NSString *nivoPeReadCStringAtRva(int fd, uint64_t fileSize, uint32_t rva,
                                         const NivoPeSection *secs, uint16_t nsec) {
  uint64_t off = 0;
  uint32_t remain = 0;
  if (!nivoPeRvaToOffset(rva, secs, nsec, &off, &remain) || off >= fileSize) return nil;
  uint64_t maxAvail = MIN((uint64_t)remain, fileSize - off);
  size_t avail = (size_t)MIN((uint64_t)kPeMaxNameBytes, maxAvail);
  char buf[kPeMaxNameBytes + 1];
  if (!nivoPeReadAt(fd, fileSize, off, buf, avail)) return nil;
  buf[avail] = '\0';
  size_t len = strnlen(buf, avail);
  if (len == 0) return nil;
  return [[NSString alloc] initWithBytes:buf length:len encoding:NSASCIIStringEncoding]
      ?: [[NSString alloc] initWithBytes:buf length:len encoding:NSISOLatin1StringEncoding];
}

// Maps a missing DLL (lowercase) to a human-readable redistributable package name, or nil.
static NSString *nivoRedistPackageForDll(NSString *dllLow, BOOL is64Bit) {
  NSString *arch = is64Bit ? @"x64" : @"x86";
  if ([dllLow hasPrefix:@"vcruntime140"] || [dllLow hasPrefix:@"msvcp140"] ||
      [dllLow hasPrefix:@"concrt140"] || [dllLow hasPrefix:@"mfc140"] || [dllLow hasPrefix:@"vcomp140"]) {
    return [NSString stringWithFormat:@"Microsoft Visual C++ 2015–2022 (%@)", arch];
  }
  if ([dllLow hasPrefix:@"msvcr120"] || [dllLow hasPrefix:@"msvcp120"] || [dllLow hasPrefix:@"vcomp120"]) {
    return [NSString stringWithFormat:@"Microsoft Visual C++ 2013 (%@)", arch];
  }
  if ([dllLow hasPrefix:@"msvcr110"] || [dllLow hasPrefix:@"msvcp110"]) {
    return [NSString stringWithFormat:@"Microsoft Visual C++ 2012 (%@)", arch];
  }
  if ([dllLow hasPrefix:@"msvcr100"] || [dllLow hasPrefix:@"msvcp100"]) {
    return [NSString stringWithFormat:@"Microsoft Visual C++ 2010 (%@)", arch];
  }
  if ([dllLow hasPrefix:@"d3dx9_"] || [dllLow hasPrefix:@"d3dx10_"] || [dllLow hasPrefix:@"d3dx11_"] ||
      [dllLow hasPrefix:@"d3dcompiler_"] || [dllLow isEqualToString:@"xinput1_3.dll"] ||
      [dllLow isEqualToString:@"xaudio2_7.dll"]) {
    return @"DirectX End-User Runtime (June 2010)";
  }
  if ([dllLow hasPrefix:@"mfplat"] || [dllLow hasPrefix:@"mfreadwrite"]) {
    return @"Windows Media Foundation";
  }
  return nil;
}

static BOOL nivoDirContainsFileCI(NSString *dir, NSString *targetLow, NSMutableDictionary<NSString *, NSSet<NSString *> *> *cache) {
  if (!dir.length) return NO;
  NSSet<NSString *> *set = cache[dir];
  if (!set) {
    NSArray<NSString *> *items = [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil] ?: @[];
    NSMutableSet<NSString *> *m = [NSMutableSet setWithCapacity:items.count];
    for (NSString *n in items) [m addObject:n.lowercaseString];
    set = m;
    cache[dir] = set;
  }
  return [set containsObject:targetLow];
}

static NSString *nivoClassifyImportedDll(NSString *dllLow, BOOL is64Bit, NSString *exeDir,
                                         NSString *prefixDir, NSString *wineDir,
                                         NSMutableDictionary<NSString *, NSSet<NSString *> *> *dirCache) {
  if ([dllLow hasPrefix:@"api-ms-win-"] || [dllLow hasPrefix:@"ext-ms-win-"]) return @"api-set";
  if (nivoDirContainsFileCI(exeDir, dllLow, dirCache)) return @"game";
  if (prefixDir.length) {
    NSString *sys = [prefixDir stringByAppendingPathComponent:is64Bit ? @"drive_c/windows/system32" : @"drive_c/windows/syswow64"];
    if (nivoDirContainsFileCI(sys, dllLow, dirCache)) return @"prefix";
  }
  if (wineDir.length) {
    NSString *wineRoot = wineDir.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent; // .../bin/wine -> ...
    NSArray<NSString *> *subdirs = is64Bit
      ? @[@"lib/wine/x86_64-windows", @"lib/wine/aarch64-windows"]
      : @[@"lib/wine/i386-windows"];
    for (NSString *sub in subdirs) {
      if (nivoDirContainsFileCI([wineRoot stringByAppendingPathComponent:sub], dllLow, dirCache)) return @"wine";
    }
  }
  return @"missing";
}

// Searches _CommonRedist / _Redist / Redist beside `exePath` (and its parent dir) for installers.
static NSArray<NSString *> *nivoFindRedistInstallersNear(NSString *exePath) {
  NSMutableArray<NSString *> *found = [NSMutableArray array];
  NSFileManager *fm = NSFileManager.defaultManager;
  NSString *dir = exePath.stringByDeletingLastPathComponent;
  NSArray<NSString *> *roots = @[dir, dir.stringByDeletingLastPathComponent];
  NSArray<NSString *> *names = @[@"_CommonRedist", @"_Redist", @"Redist", @"redist"];

  NSMutableSet<NSString *> *seen = [NSMutableSet set];
  for (NSString *root in roots) {
    for (NSString *sub in names) {
      NSString *cand = [root stringByAppendingPathComponent:sub];
      BOOL isDir = NO;
      if (![fm fileExistsAtPath:cand isDirectory:&isDir] || !isDir) continue;
      NSDirectoryEnumerator *en = [fm enumeratorAtPath:cand];
      int count = 0;
      for (NSString *rel in en) {
        if (++count > kPeRedistMaxEntries) break;
        if (en.level > kPeRedistMaxDepth) { [en skipDescendants]; continue; }
        NSString *ext = rel.pathExtension.lowercaseString;
        if ([ext isEqualToString:@"exe"] || [ext isEqualToString:@"msi"]) {
          NSString *full = [cand stringByAppendingPathComponent:rel];
          if (![seen containsObject:full]) {
            [seen addObject:full];
            [found addObject:full];
          }
        }
      }
    }
  }
  [found sortUsingSelector:@selector(localizedStandardCompare:)];
  return found;
}

// Parses a PE32/PE32+ binary without executing it. Returns @{arch, is64, isDotNet, apis, imports, missing, redistInstallers, reportText} or @{error}.
static NSDictionary *nivoInspectPE(NSString *exePath, NSString *prefixDir, NSString *wineDir) {
  if (!exePath.length) return @{@"error": @"No executable path provided."};
  int fd = open(exePath.fileSystemRepresentation, O_RDONLY | O_NONBLOCK);
  if (fd < 0) return @{@"error": [NSString stringWithFormat:@"Could not open %@.", exePath.lastPathComponent]};

  struct stat st;
  if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size < 64) {
    close(fd);
    return @{@"error": @"Not a valid Windows executable (file too small)."};
  }
  uint64_t fileSize = (uint64_t)st.st_size;

  uint8_t dos[64];
  if (!nivoPeReadAt(fd, fileSize, 0, dos, sizeof(dos)) || nivoPeU16(dos) != kPeDosMagic) {
    close(fd);
    return @{@"error": @"Not a Windows PE executable (missing MZ header)."};
  }
  int32_t eLfanewSigned = (int32_t)nivoPeU32(dos + 60);
  if (eLfanewSigned < 0 || (uint64_t)eLfanewSigned + 24 > fileSize) {
    close(fd);
    return @{@"error": @"Invalid PE header offset."};
  }
  uint64_t peOff = (uint64_t)eLfanewSigned;

  uint8_t coff[24];
  if (!nivoPeReadAt(fd, fileSize, peOff, coff, sizeof(coff)) || nivoPeU32(coff) != kPeNtSignature) {
    close(fd);
    return @{@"error": @"Invalid PE signature."};
  }
  uint16_t machine = nivoPeU16(coff + 4);
  uint16_t nsec = nivoPeU16(coff + 6);
  uint16_t optSize = nivoPeU16(coff + 20);
  if (nsec == 0 || nsec > kPeMaxSections || optSize < 96) {
    close(fd);
    return @{@"error": @"Unsupported or malformed PE section/optional header."};
  }

  uint64_t optOff = peOff + 24;
  uint8_t optHead[240];
  size_t optRead = MIN((size_t)optSize, sizeof(optHead));
  if (!nivoPeReadAt(fd, fileSize, optOff, optHead, optRead)) {
    close(fd);
    return @{@"error": @"Truncated PE optional header."};
  }
  uint16_t optMagic = nivoPeU16(optHead);
  BOOL is64 = (optMagic == kPeOptMagic64);
  if (!is64 && optMagic != kPeOptMagic32) {
    close(fd);
    return @{@"error": @"Unknown PE optional header format."};
  }
  uint64_t imageBase = is64 ? nivoPeU64(optHead + 24) : (uint64_t)nivoPeU32(optHead + 28);
  size_t dirCountOff = is64 ? 108 : 92;
  size_t dirTableOff = is64 ? 112 : 96;
  if (optRead < dirTableOff) {
    close(fd);
    return @{@"error": @"Truncated PE data directory table."};
  }
  uint32_t numDirs = nivoPeU32(optHead + dirCountOff);
  if (numDirs > 16) numDirs = 16;

  uint32_t importRva = 0, delayRva = 0, clrRva = 0;
  if (numDirs > kPeDirImport && optRead >= dirTableOff + (kPeDirImport + 1) * 8)
    importRva = nivoPeU32(optHead + dirTableOff + kPeDirImport * 8);
  if (numDirs > kPeDirDelayImport && optRead >= dirTableOff + (kPeDirDelayImport + 1) * 8)
    delayRva = nivoPeU32(optHead + dirTableOff + kPeDirDelayImport * 8);
  if (numDirs > kPeDirClr && optRead >= dirTableOff + (kPeDirClr + 1) * 8)
    clrRva = nivoPeU32(optHead + dirTableOff + kPeDirClr * 8);

  NivoPeSection secs[kPeMaxSections];
  uint64_t secOff = optOff + optSize;
  for (uint16_t i = 0; i < nsec; i++) {
    uint8_t sh[40];
    if (!nivoPeReadAt(fd, fileSize, secOff + (uint64_t)i * 40, sh, sizeof(sh))) {
      close(fd);
      return @{@"error": @"Truncated PE section table."};
    }
    secs[i].virtualSize = nivoPeU32(sh + 8);
    secs[i].virtualAddress = nivoPeU32(sh + 12);
    secs[i].rawSize = nivoPeU32(sh + 16);
    secs[i].rawOffset = nivoPeU32(sh + 20);
  }

  NSMutableOrderedSet<NSString *> *dllOrder = [NSMutableOrderedSet orderedSet];
  NSMutableSet<NSString *> *delayDlls = [NSMutableSet set];
  NSMutableDictionary<NSString *, NSMutableArray<NSString *> *> *dllSymbols = [NSMutableDictionary dictionary];
  __block NSUInteger totalSymbols = 0;
  const NivoPeSection *secsPtr = secs;

  void (^readThunks)(NSString *, uint32_t) = ^(NSString *dllLow, uint32_t thunkRva) {
    if (!thunkRva) return;
    uint64_t off = 0;
    uint32_t remain = 0;
    if (!nivoPeRvaToOffset(thunkRva, secsPtr, nsec, &off, &remain)) return;
    size_t step = is64 ? 8 : 4;
    NSUInteger maxEntries = MIN((NSUInteger)kPeMaxImportSymbols, (NSUInteger)(remain / step));
    NSMutableArray<NSString *> *syms = dllSymbols[dllLow] ?: [NSMutableArray array];
    dllSymbols[dllLow] = syms;
    for (NSUInteger i = 0; i < maxEntries && totalSymbols < kPeMaxImportSymbols; i++) {
      uint8_t raw[8];
      if (!nivoPeReadAt(fd, fileSize, off + (uint64_t)i * step, raw, step)) break;
      uint64_t val = is64 ? nivoPeU64(raw) : (uint64_t)nivoPeU32(raw);
      if (val == 0) break;
      totalSymbols++;
      BOOL isOrd = is64 ? ((val & (1ULL << 63)) != 0) : ((val & 0x80000000ULL) != 0);
      if (isOrd) {
        [syms addObject:[NSString stringWithFormat:@"#%llu", (unsigned long long)(val & 0xFFFF)]];
      } else {
        if (val > (uint64_t)(UINT32_MAX - 2)) continue;   // reject invalid PE64 high bits or uint32 wrap
        uint32_t nameRva = (uint32_t)val;
        NSString *fn = nivoPeReadCStringAtRva(fd, fileSize, nameRva + 2, secsPtr, nsec); // skip 2-byte Hint
        if (fn.length) [syms addObject:fn];
      }
    }
  };

  // Standard Import Directory (20 bytes per IMAGE_IMPORT_DESCRIPTOR)
  if (importRva) {
    uint64_t off = 0;
    uint32_t remain = 0;
    if (nivoPeRvaToOffset(importRva, secs, nsec, &off, &remain)) {
      NSUInteger maxDescs = MIN((NSUInteger)kPeMaxImportDlls, (NSUInteger)(remain / 20));
      for (NSUInteger i = 0; i < maxDescs; i++) {
        uint8_t desc[20];
        if (!nivoPeReadAt(fd, fileSize, off + (uint64_t)i * 20, desc, sizeof(desc))) break;
        uint32_t ilt = nivoPeU32(desc + 0);
        uint32_t nameRva = nivoPeU32(desc + 12);
        uint32_t iat = nivoPeU32(desc + 16);
        if (ilt == 0 && nameRva == 0 && iat == 0) break;
        NSString *name = nivoPeReadCStringAtRva(fd, fileSize, nameRva, secs, nsec);
        if (!name.length) continue;
        NSString *low = name.lowercaseString;
        [dllOrder addObject:low];
        readThunks(low, ilt ?: iat);
      }
    }
  }

  // Delay-Load Import Directory (32 bytes per ImgDelayDescr)
  if (delayRva) {
    uint64_t off = 0;
    uint32_t remain = 0;
    if (nivoPeRvaToOffset(delayRva, secs, nsec, &off, &remain)) {
      NSUInteger maxDescs = MIN((NSUInteger)kPeMaxImportDlls, (NSUInteger)(remain / 32));
      for (NSUInteger i = 0; i < maxDescs; i++) {
        uint8_t desc[32];
        if (!nivoPeReadAt(fd, fileSize, off + (uint64_t)i * 32, desc, sizeof(desc))) break;
        uint32_t attrs = nivoPeU32(desc + 0);
        uint32_t rawName = nivoPeU32(desc + 4);
        if (rawName == 0) break;
        uint32_t nameRva = rawName;
        // In PE32, (grAttrs & 1) == 0 means fields are VAs rather than RVAs.
        if (!is64 && (attrs & 1) == 0) {
          if ((uint64_t)rawName < imageBase) continue;
          uint64_t diff = (uint64_t)rawName - imageBase;
          if (diff > UINT32_MAX) continue;
          nameRva = (uint32_t)diff;
        }
        NSString *name = nivoPeReadCStringAtRva(fd, fileSize, nameRva, secs, nsec);
        if (!name.length) continue;
        NSString *low = name.lowercaseString;
        [dllOrder addObject:low];
        [delayDlls addObject:low];
      }
    }
  }
  close(fd);

  NSString *arch = (machine == kPeMachineAmd64) ? @"x86-64 (64-bit)"
                 : (machine == kPeMachineI386)  ? @"x86 (32-bit)"
                 : (machine == kPeMachineArm64) ? @"ARM64"
                 : [NSString stringWithFormat:@"Unknown (0x%04x)", machine];

  NSString *exeDir = exePath.stringByDeletingLastPathComponent;
  NSMutableDictionary<NSString *, NSSet<NSString *> *> *dirCache = [NSMutableDictionary dictionary];
  NSMutableArray<NSDictionary *> *imports = [NSMutableArray array];
  NSMutableArray<NSDictionary *> *missing = [NSMutableArray array];
  NSMutableOrderedSet<NSString *> *apis = [NSMutableOrderedSet orderedSet];

  for (NSString *dllLow in dllOrder) {
    NSString *status = nivoClassifyImportedDll(dllLow, is64, exeDir, prefixDir, wineDir, dirCache);
    BOOL delayed = [delayDlls containsObject:dllLow];
    NSString *pkg = [status isEqualToString:@"missing"] ? nivoRedistPackageForDll(dllLow, is64) : nil;
    NSDictionary *entry = @{
      @"dll": dllLow,
      @"status": status,
      @"delayed": @(delayed),
      @"package": pkg ?: @"",
      @"symbol_count": @(dllSymbols[dllLow].count),
    };
    [imports addObject:entry];
    if ([status isEqualToString:@"missing"]) [missing addObject:entry];

    if ([dllLow isEqualToString:@"d3d12.dll"]) [apis addObject:@"DirectX 12"];
    else if ([dllLow isEqualToString:@"d3d11.dll"]) [apis addObject:@"DirectX 11"];
    else if ([dllLow isEqualToString:@"d3d9.dll"] || [dllLow isEqualToString:@"d3d10.dll"]) [apis addObject:@"DirectX 9/10"];
    else if ([dllLow isEqualToString:@"vulkan-1.dll"]) [apis addObject:@"Vulkan"];
    else if ([dllLow isEqualToString:@"opengl32.dll"]) [apis addObject:@"OpenGL"];
    else if ([dllLow containsString:@"easyanticheat"] || [dllLow containsString:@"battleye"]) [apis addObject:@"Anti-Cheat"];
  }
  if (clrRva != 0) [apis addObject:@".NET / Mono"];

  NSArray<NSString *> *installers = nivoFindRedistInstallersNear(exePath);

  // Build readable summary text for UI + Copy
  NSMutableString *rep = [NSMutableString stringWithFormat:@"Executable: %@\nArchitecture: %@\n", exePath.lastPathComponent, arch];
  if (apis.count) [rep appendFormat:@"Detected APIs: %@\n", [apis.array componentsJoinedByString:@", "]];
  [rep appendFormat:@"Imported DLLs: %lu (%lu missing)\n", (unsigned long)imports.count, (unsigned long)missing.count];
  if (missing.count) {
    [rep appendString:@"\nMissing DLLs:\n"];
    for (NSDictionary *m in missing) {
      NSString *pkg = m[@"package"];
      [rep appendFormat:@"  MISSING  %@%@%@\n", m[@"dll"],
        [m[@"delayed"] boolValue] ? @" (delay-load)" : @"",
        pkg.length ? [NSString stringWithFormat:@"  -> %@", pkg] : @""];
    }
  }
  if (installers.count) {
    [rep appendString:@"\nRedistributable installers found beside the game:\n"];
    for (NSString *ins in installers) [rep appendFormat:@"  %@\n", ins.lastPathComponent];
  }
  [rep appendString:@"\nAll imports:\n"];
  for (NSDictionary *im in imports) {
    [rep appendFormat:@"  %-8s %@%@\n", [im[@"status"] UTF8String], im[@"dll"],
      [im[@"delayed"] boolValue] ? @" (delay-load)" : @""];
  }

  return @{
    @"arch": arch,
    @"is64": @(is64),
    @"isDotNet": @(clrRva != 0),
    @"apis": apis.array,
    @"imports": imports,
    @"missing": missing,
    @"redistInstallers": installers,
    @"reportText": rep,
  };
}
