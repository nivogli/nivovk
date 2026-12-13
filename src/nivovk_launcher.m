// NivoVK — Vulkan on Mac CLI + Lightweight Native Cocoa Launcher
// Copyright 2026 Sercan Firat (Nivogli) · SPDX-License-Identifier: Apache-2.0
//
// CLI:
//   nivovk                     Open native Launcher window
//   nivovk doctor              Check macOS / Metal 4 / KK / Mach9 / Open NivoANE v1.0 / FSR 4.1.2
//   nivovk setup               Initialize ~/Library/Application Support/NivoVK directories
//   nivovk steam               Launch Steam in the NivoVK Mach9 prefix
//   nivovk play <appid>        Launch a detected Steam Vulkan game + nivovk-panel
//   nivovk get-fsr4            Download the FSR 4.1.2 runtime + model (fsr4-native-macos release, pinned SHA-256)
//   nivovk import-fsr4 <dll>   Validate & unpack user's own amdvkffx64.dll (FSR 4.1.2)
//   nivovk panel               Open nivovk-panel standalone
//   nivovk dlss <on|off>       Install / remove the DLSS NGX stand-in in the prefix (done on play too)

#import <Cocoa/Cocoa.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <CommonCrypto/CommonDigest.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <libproc.h>
#include <unistd.h>

static NSString *const kNivoVKVersion = @"0.3.2";

// --- Paths & Config Helpers ---

static NSString *nivoSupportDir(void) {
  const char *env = getenv("NIVOVK_HOME");
  if (env && env[0]) return @(env);
  return [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/NivoVK"];
}

static NSString *nivoConfigPath(void) {
  return [nivoSupportDir() stringByAppendingPathComponent:@"config.json"];
}

static NSString *nivoCtrlPath(void) {
  const char *env = getenv("MESA_KK_NR_CTRL");
  if (env && env[0]) return @(env);
  return [nivoSupportDir() stringByAppendingPathComponent:@"ctrl.txt"];
}

static NSString *nivoFsr4Dir(void) {
  return [nivoSupportDir() stringByAppendingPathComponent:@"fsr4"];
}

// FSR 4.1.2 runtime + model from the fsr4-native-macos release (MIT code; AMD model data as that
// project ships it). Downloaded on the user's click from the project's own GitHub release, never
// re-hosted by NivoVK, and accepted only if it matches this pinned SHA-256.
static NSString *const kFsr4ReleaseTag = @"crossover-v4.2";
static NSString *const kFsr4ReleaseUrl =
  @"https://github.com/UzenUPoZiTiV4ik/fsr4-native-macos/releases/download/crossover-v4.2/fsr4-mac-v4.2-crossover.zip";
static NSString *const kFsr4ReleaseSha = @"95e2acaed1a6f7dd1faa2ccd1c063dddf54ccb05d44c8c06256dfd9544dc54c0";
static NSString *const kFsr4ReleaseDir = @"fsr4-mac-v4.2-crossover";

// Optional MAKO FG by Eugenio Segala (macOS Apple Silicon runtime, V1.30). Downloaded on the
// user's click directly from Eugenio's pinned Hugging Face commit under the MAKO FG
// non-commercial terms (not covered by Apache-2.0), never bundled by NivoVK, and accepted
// only if both the archive SHA-256 and host binary SHA-256 match these pins.
static NSString *const kMakoReleaseCommit = @"54e08490e19b3dab3eb3391f7d28617a0b01d300";
static NSString *const kMakoReleaseUrl =
  @"https://huggingface.co/eugeniosegala/MAKO-FG/resolve/54e08490e19b3dab3eb3391f7d28617a0b01d300/runtime/macos-arm64/MAKO-FG-macos-arm64.zip";
static NSString *const kMakoReleaseSha = @"c6eafb466badf1b88a58bd0409460853175972bb5ac2e40f9f8f6092f883db5e";
static NSString *const kMakoHostBinSha = @"394b03da9383c7d4143d6cbb33b90e3ac0271a0ee90778fb6d3746e92652389c";
static NSString *const kMakoServiceName = @"io.nivovk.mako-fg";

static NSString *nivoMakoDir(void) {
  return [nivoSupportDir() stringByAppendingPathComponent:@"mako-fg"];
}

static NSString *nivoMakoXpcPath(void) {
  return [nivoMakoDir() stringByAppendingPathComponent:@"MAKOFGHost.xpc"];
}

static NSString *nivoSha256File(NSString *path);

static NSString *nivoMakoHostPath(void) {
  NSString *p = [nivoMakoXpcPath() stringByAppendingPathComponent:@"Contents/MacOS/mako-fg-host"];
  if (![[NSFileManager defaultManager] isExecutableFileAtPath:p])
    return nil;
  NSString *sha = nivoSha256File(p);
  if (![sha isEqualToString:kMakoHostBinSha])
    return nil;
  return p;
}

static NSString *nivoMakoPlistPath(void) {
  return [nivoMakoDir() stringByAppendingPathComponent:@"io.nivovk.mako-fg.plist"];
}

static NSString *nivoGptk4Dir(void) {
  return [nivoSupportDir() stringByAppendingPathComponent:@"gptk4"];
}

static BOOL nivoHasGptk4CrossArch(void) {
  NSFileManager *fm = [NSFileManager defaultManager];
  NSString *d = nivoGptk4Dir();
  return [fm fileExistsAtPath:[d stringByAppendingPathComponent:@"external/CrossArchitecture.framework/CrossArchitecture"]] &&
         [fm fileExistsAtPath:[d stringByAppendingPathComponent:@"crossarch/libcrossarchitecture.dll"]] &&
         [fm fileExistsAtPath:[d stringByAppendingPathComponent:@"crossarch/libcrossarchitecture.so"]];
}

static BOOL nivoHasGptk4D3DMetal(void) {
  NSFileManager *fm = [NSFileManager defaultManager];
  NSString *d = nivoGptk4Dir();
  return [fm fileExistsAtPath:[d stringByAppendingPathComponent:@"external/D3DMetal.framework/D3DMetal"]] &&
         [fm fileExistsAtPath:[d stringByAppendingPathComponent:@"external/libd3dshared.dylib"]] &&
         [fm fileExistsAtPath:[d stringByAppendingPathComponent:@"d3dmetal/aarch64-windows/d3d12.dll"]];
}

static NSString *nivoFsr4DownloadedRoot(void) {
  return [[nivoSupportDir() stringByAppendingPathComponent:@"fsr4"] stringByAppendingPathComponent:kFsr4ReleaseDir];
}

static NSString *nivoFsr4MetaPath(void) {
  return [nivoFsr4Dir() stringByAppendingPathComponent:@"fsr4_meta.json"];
}

static NSString *nivoLutsDir(void) {
  return [nivoSupportDir() stringByAppendingPathComponent:@"luts"];
}

static NSString *nivoPrefixDir(void) {
  const char *env = getenv("NIVOVK_PREFIX");
  if (env && env[0]) return @(env);
  return [nivoSupportDir() stringByAppendingPathComponent:@"prefix"];
}

// Installed data: <prefix>/share/nivovk next to <prefix>/bin/nivovk (Homebrew or `make install`).
static NSString *nivoShareDir(void) {
  NSString *exe = [[[NSBundle mainBundle] executablePath] stringByResolvingSymlinksInPath];
  NSString *share = [[[exe stringByDeletingLastPathComponent] stringByDeletingLastPathComponent]
                     stringByAppendingPathComponent:@"share/nivovk"];
  return [[NSFileManager defaultManager] fileExistsAtPath:share] ? share : nil;
}

// The NivoVK runtime tarball: kk/ (Vulkan driver) and nr/ (Open NivoANE runtime).
static NSString *nivoRuntimeDir(void) {
  const char *env = getenv("NIVOVK_RUNTIME");
  if (env && env[0]) return @(env);
  NSString *share = nivoShareDir();
  NSString *p = share ? [share stringByAppendingPathComponent:@"runtime"] : nil;
  return (p && [[NSFileManager defaultManager] fileExistsAtPath:p]) ? p : nil;
}

static NSString *nivoFindTool(NSString *name) {
  // Check next to our own binary first, then PATH
  NSString *selfDir = [[[NSBundle mainBundle] executablePath] stringByDeletingLastPathComponent];
  NSString *sibling = [selfDir stringByAppendingPathComponent:name];
  if ([[NSFileManager defaultManager] isExecutableFileAtPath:sibling]) return sibling;
  NSArray<NSString *> *dirs = @[@"/opt/homebrew/bin", @"/usr/local/bin"];
  for (NSString *d in dirs) {
    NSString *p = [d stringByAppendingPathComponent:name];
    if ([[NSFileManager defaultManager] isExecutableFileAtPath:p]) return p;
  }
  return nil;
}

static NSString *nivoFindMach9KKIcd(void) {
  NSString *p = [[nivoSupportDir() stringByAppendingPathComponent:@"runtime/wine"]
                 stringByAppendingPathComponent:@"share/vulkan/icd.d/kosmickrisp_mesa_icd.aarch64.json"];
  return [[NSFileManager defaultManager] fileExistsAtPath:p] ? p : nil;
}

static NSString *nivoFindKKIcd(void) {
  const char *env = getenv("NIVOVK_KK_ICD");
  if (env && env[0] && [[NSFileManager defaultManager] fileExistsAtPath:@(env)]) return @(env);
  NSString *rt = nivoRuntimeDir();
  NSArray<NSString *> *cands = @[
    rt ? [rt stringByAppendingPathComponent:@"kk/share/vulkan/icd.d/kosmickrisp_mesa_icd.aarch64.json"] : @"",
  ];
  for (NSString *p in cands) {
    if ([[NSFileManager defaultManager] fileExistsAtPath:p]) return p;
  }
  return nil;
}

static NSString *nivoFindWine(void) {
  const char *env = getenv("NIVOVK_WINE");
  if (env && env[0] && [[NSFileManager defaultManager] isExecutableFileAtPath:@(env)]) return @(env);
  NSArray<NSString *> *cands = @[
    [nivoSupportDir() stringByAppendingPathComponent:@"runtime/wine/bin/wine"],
  ];
  for (NSString *p in cands) {
    if ([[NSFileManager defaultManager] isExecutableFileAtPath:p]) return p;
  }
  return nil;
}

static NSString *nivoFindModelDir(void) {
  const char *env = getenv("NIVOVK_MODEL_DIR");
  if (env && env[0] && [[NSFileManager defaultManager] fileExistsAtPath:@(env)]) return @(env);
  NSString *share = nivoShareDir();
  NSArray<NSString *> *cands = @[
    share ? [share stringByAppendingPathComponent:@"models/open-nivoane-v1"] : @"",
    [nivoSupportDir() stringByAppendingPathComponent:@"models/open-nivoane-v1"],
  ];
  for (NSString *p in cands) {
    if ([[NSFileManager defaultManager] fileExistsAtPath:p]) return p;
  }
  return nil;
}

static NSString *nivoFindNrLib(void) {
  const char *env = getenv("MESA_KK_NR_LIB");
  if (env && env[0] && [[NSFileManager defaultManager] fileExistsAtPath:@(env)]) return @(env);
  NSString *rt = nivoRuntimeDir();
  NSArray<NSString *> *cands = @[
    rt ? [rt stringByAppendingPathComponent:@"nr/lib/libnrmetal.dylib"] : @"",
  ];
  for (NSString *p in cands) {
    if ([[NSFileManager defaultManager] fileExistsAtPath:p]) return p;
  }
  return nil;
}

static NSString *nivoFindNvLayerDir(void) {
  const char *env = getenv("NIVOVK_NVLAYER_DIR");
  if (env && env[0] && [[NSFileManager defaultManager] fileExistsAtPath:@(env)]) return @(env);
  NSString *exeDir = [[NSBundle mainBundle].executablePath stringByDeletingLastPathComponent];
  NSString *repoDir = [exeDir stringByDeletingLastPathComponent];
  NSString *share = nivoShareDir();
  NSArray<NSString *> *cands = @[
    share ? [share stringByAppendingPathComponent:@"dlss/nvlayer"] : @"",
    [repoDir stringByAppendingPathComponent:@"dlss/nvlayer"],
    [nivoSupportDir() stringByAppendingPathComponent:@"dlss/nvlayer"],
  ];
  for (NSString *p in cands) {
    if ([[NSFileManager defaultManager] fileExistsAtPath:[p stringByAppendingPathComponent:@"VkLayer_enshrouded_nvidia_id.json"]])
      return p;
  }
  return nil;
}

static NSString *nivoFindNvapiDll(void) {
  NSString *exeDir = [[NSBundle mainBundle].executablePath stringByDeletingLastPathComponent];
  NSString *repoDir = [exeDir stringByDeletingLastPathComponent];
  NSString *share = nivoShareDir();
  NSArray<NSString *> *cands = @[
    share ? [share stringByAppendingPathComponent:@"dlss/nvapi/nvapi64.dll"] : @"",
    [repoDir stringByAppendingPathComponent:@"dlss/nvapi/nvapi64.dll"],
    [nivoSupportDir() stringByAppendingPathComponent:@"dlss/nvapi/nvapi64.dll"],
  ];
  for (NSString *p in cands) {
    if ([[NSFileManager defaultManager] fileExistsAtPath:p]) return p;
  }
  return nil;
}

static NSString *nivoFindNgxDll(void) {
  const char *env = getenv("NIVOVK_NGX_DLL");
  if (env && env[0] && [[NSFileManager defaultManager] fileExistsAtPath:@(env)]) return @(env);
  NSString *exeDir = [[NSBundle mainBundle].executablePath stringByDeletingLastPathComponent];
  NSString *repoDir = [exeDir stringByDeletingLastPathComponent];
  NSString *share = nivoShareDir();
  NSArray<NSString *> *cands = @[
    share ? [share stringByAppendingPathComponent:@"dlss/ngxcore/_nvngx.dll"] : @"",
    [repoDir stringByAppendingPathComponent:@"dlss/ngxcore/_nvngx.dll"],
    [nivoSupportDir() stringByAppendingPathComponent:@"dlss/ngxcore/_nvngx.dll"],
  ];
  for (NSString *p in cands) {
    if ([[NSFileManager defaultManager] fileExistsAtPath:p]) return p;
  }
  return nil;
}

// --- DLSS stand-in: NGX core install ---
//
// The game's NGX loader finds its core through
// HKLM\System\CurrentControlSet\Services\nvlddmkm\NGXCore "NGXPath" (dxmt deletes the older
// SOFTWARE\NVIDIA Corporation\Global\NGXCore "FullPath" value), and only loads an Authenticode-signed
// nvngx.dll that chains to a trusted root. The signer name does not matter for nvngx.dll.
// So, per Mac: make a local CA + code-signing certificate (keys never leave this Mac; the CA key is
// deleted once the signer is issued), sign the shipped stand-in, trust the CA only in the NivoVK
// prefix, and point NGXPath at C:\ngxcore. Nothing NVIDIA-named is created or shipped.

static NSString *nivoSha256File(NSString *path);

static int nivoRunTask(NSString *exe, NSArray<NSString *> *args, NSDictionary *env, NSString *cwd) {
  NSTask *t = [[NSTask alloc] init];
  t.executableURL = [NSURL fileURLWithPath:exe];
  t.arguments = args;
  if (env) t.environment = env;
  if (cwd) t.currentDirectoryURL = [NSURL fileURLWithPath:cwd];
  // Output is not used: discard it, so a chatty child (wine) can never block on a full pipe.
  t.standardOutput = [NSFileHandle fileHandleWithNullDevice];
  t.standardError = [NSFileHandle fileHandleWithNullDevice];
  if (![t launchAndReturnError:nil]) return -1;
  [t waitUntilExit];
  return t.terminationStatus;
}

static int nivoRunWine(NSString *wine, NSArray<NSString *> *args) {
  NSMutableDictionary *env = [NSProcessInfo.processInfo.environment mutableCopy];
  env[@"WINEPREFIX"] = nivoPrefixDir();
  env[@"WINEDEBUG"] = @"-all";
  return nivoRunTask(wine, args, env, nil);
}

static NSString *nivoNgxSignDir(void) {
  return [nivoSupportDir() stringByAppendingPathComponent:@"dlss/sign"];
}

static NSString *nivoFindNgxTrustExe(void) {
  NSString *dll = nivoFindNgxDll();
  NSString *p = [[dll stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"ngxtrust.exe"];
  return (dll && [[NSFileManager defaultManager] fileExistsAtPath:p]) ? p : nil;
}

// Local CA + code-signing certificate, made once per Mac with the system's /usr/bin/openssl.
static BOOL nivoEnsureNgxSigner(NSString * __autoreleasing *err) {
  NSFileManager *fm = [NSFileManager defaultManager];
  NSString *dir = nivoNgxSignDir();
  NSString *crt = [dir stringByAppendingPathComponent:@"signer.crt"];
  NSString *key = [dir stringByAppendingPathComponent:@"signer.key"];
  NSString *der = [dir stringByAppendingPathComponent:@"ca.der"];
  if ([fm fileExistsAtPath:crt] && [fm fileExistsAtPath:key] && [fm fileExistsAtPath:der]) return YES;

  NSString *ossl = @"/usr/bin/openssl";
  NSString *tmp = [dir stringByAppendingPathComponent:@"new"];
  [fm removeItemAtPath:tmp error:nil];
  if (![fm createDirectoryAtPath:tmp withIntermediateDirectories:YES
                      attributes:@{NSFilePosixPermissions: @0700} error:nil]) {
    if (err) *err = @"cannot create the signing folder";
    return NO;
  }
  [fm setAttributes:@{NSFilePosixPermissions: @0700} ofItemAtPath:dir error:nil];

  NSString *caCnf =
    @"[req]\ndistinguished_name=dn\nprompt=no\nx509_extensions=v3_ca\n"
    @"[dn]\nCN=NivoVK Local NGX Root\nO=NivoVK (this Mac only)\n"
    @"[v3_ca]\nbasicConstraints=critical,CA:TRUE\nkeyUsage=critical,keyCertSign,cRLSign\n"
    @"subjectKeyIdentifier=hash\n";
  NSString *sgCnf =
    @"[req]\ndistinguished_name=dn\nprompt=no\n"
    @"[dn]\nCN=NivoVK Local NGX Signer\nO=NivoVK (this Mac only)\n"
    @"[v3]\nkeyUsage=digitalSignature\nextendedKeyUsage=codeSigning\n"
    @"basicConstraints=critical,CA:FALSE\nauthorityKeyIdentifier=keyid\n";
  [caCnf writeToFile:[tmp stringByAppendingPathComponent:@"ca.cnf"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
  [sgCnf writeToFile:[tmp stringByAppendingPathComponent:@"signer.cnf"] atomically:YES encoding:NSUTF8StringEncoding error:nil];

  uint64_t serial = ((uint64_t)arc4random() << 31) | arc4random();
  NSArray<NSArray<NSString *> *> *steps = @[
    @[@"req", @"-x509", @"-new", @"-nodes", @"-newkey", @"rsa:3072", @"-sha256", @"-days", @"3650",
      @"-config", @"ca.cnf", @"-keyout", @"ca.key", @"-out", @"ca.crt"],
    @[@"req", @"-new", @"-nodes", @"-newkey", @"rsa:3072", @"-sha256",
      @"-config", @"signer.cnf", @"-keyout", @"signer.key", @"-out", @"signer.csr"],
    @[@"x509", @"-req", @"-sha256", @"-days", @"3650", @"-in", @"signer.csr", @"-CA", @"ca.crt",
      @"-CAkey", @"ca.key", @"-set_serial", [NSString stringWithFormat:@"%llu", (unsigned long long)serial],
      @"-extfile", @"signer.cnf", @"-extensions", @"v3", @"-out", @"signer.crt"],
    @[@"x509", @"-in", @"ca.crt", @"-outform", @"DER", @"-out", @"ca.der"],
  ];
  NSMutableDictionary *env = [NSProcessInfo.processInfo.environment mutableCopy];
  [env removeObjectForKey:@"OPENSSL_CONF"];
  for (NSArray *a in steps) {
    if (nivoRunTask(ossl, a, env, tmp) != 0) {
      [fm removeItemAtPath:tmp error:nil];
      if (err) *err = [NSString stringWithFormat:@"openssl %@ failed", a[0]];
      return NO;
    }
  }
  // The CA key is only needed to issue the signer: delete it so nothing else can ever be issued.
  for (NSString *f in @[@"ca.key", @"signer.csr", @"ca.cnf", @"signer.cnf"])
    [fm removeItemAtPath:[tmp stringByAppendingPathComponent:f] error:nil];
  [fm setAttributes:@{NSFilePosixPermissions: @0600}
       ofItemAtPath:[tmp stringByAppendingPathComponent:@"signer.key"] error:nil];
  for (NSString *f in @[@"ca.crt", @"ca.der", @"signer.crt", @"signer.key"]) {
    NSString *d = [dir stringByAppendingPathComponent:f];
    [fm removeItemAtPath:d error:nil];
    if (![fm moveItemAtPath:[tmp stringByAppendingPathComponent:f] toPath:d error:nil]) {
      if (err) *err = @"cannot store the signing certificate";
      return NO;
    }
  }
  [fm removeItemAtPath:tmp error:nil];
  return YES;
}

// Signed copy of the stand-in, re-made whenever the shipped DLL changes.
static NSString *nivoSignedNgxDll(NSString *src, NSString * __autoreleasing *err) {
  NSFileManager *fm = [NSFileManager defaultManager];
  NSString *dir = nivoNgxSignDir();
  NSString *out = [dir stringByAppendingPathComponent:@"nvngx.signed.dll"];
  NSString *stampPath = [dir stringByAppendingPathComponent:@"nvngx.signed.src-sha256"];
  NSString *srcSha = nivoSha256File(src);
  NSString *stamp = [NSString stringWithContentsOfFile:stampPath encoding:NSUTF8StringEncoding error:nil];
  if (srcSha && [stamp isEqualToString:srcSha] && [fm fileExistsAtPath:out]) return out;

  NSString *osc = nivoFindTool(@"osslsigncode");
  if (!osc) {
    if (err) *err = @"osslsigncode not found (brew install osslsigncode)";
    return nil;
  }
  NSString *tmp = [out stringByAppendingString:@".tmp"];
  [fm removeItemAtPath:tmp error:nil];
  int rc = nivoRunTask(osc, @[@"sign",
                              @"-certs", [dir stringByAppendingPathComponent:@"signer.crt"],
                              @"-key", [dir stringByAppendingPathComponent:@"signer.key"],
                              @"-h", @"sha256", @"-n", @"NivoVK NGX stand-in",
                              @"-in", src, @"-out", tmp], nil, nil);
  if (rc != 0 || ![fm fileExistsAtPath:tmp]) {
    [fm removeItemAtPath:tmp error:nil];
    if (err) *err = @"osslsigncode could not sign the NGX stand-in";
    return nil;
  }
  [fm removeItemAtPath:out error:nil];
  if (![fm moveItemAtPath:tmp toPath:out error:nil]) {
    if (err) *err = @"cannot store the signed NGX stand-in";
    return nil;
  }
  [srcSha writeToFile:stampPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
  return out;
}

static BOOL nivoCopyIfDifferent(NSString *src, NSString *dst) {
  NSFileManager *fm = [NSFileManager defaultManager];
  NSString *a = nivoSha256File(src), *b = nivoSha256File(dst);
  if (a && [a isEqualToString:b]) return YES;
  NSString *tmp = [dst stringByAppendingString:@".tmp"];
  [fm removeItemAtPath:tmp error:nil];
  if (![fm copyItemAtPath:src toPath:tmp error:nil]) return NO;
  [fm removeItemAtPath:dst error:nil];
  return [fm moveItemAtPath:tmp toPath:dst error:nil];
}

static NSString *nivoNgxStampPath(void) {
  return [nivoPrefixDir() stringByAppendingPathComponent:@"drive_c/ngxcore/.nivovk-ngx"];
}

static void nivoSyncNgxInPrefix(NSString *wine, BOOL enable) {
  NSFileManager *fm = [NSFileManager defaultManager];
  NSString *driveC = [nivoPrefixDir() stringByAppendingPathComponent:@"drive_c"];
  if (!wine || ![fm fileExistsAtPath:driveC]) return;
  NSString *src = nivoFindNgxDll();

  // Older NivoVK builds copied the unsigned stand-in into system32, where NGX never looks.
  NSString *srcSha = src ? nivoSha256File(src) : nil;
  for (NSString *n in @[@"_nvngx.dll", @"nvngx.dll"]) {
    NSString *p = [driveC stringByAppendingPathComponent:[@"windows/system32/" stringByAppendingString:n]];
    if (srcSha && [srcSha isEqualToString:nivoSha256File(p)]) [fm removeItemAtPath:p error:nil];
  }

  NSString *ngxDir = [driveC stringByAppendingPathComponent:@"ngxcore"];
  NSString *dll = [ngxDir stringByAppendingPathComponent:@"nvngx.dll"];
  NSString *caInPrefix = [ngxDir stringByAppendingPathComponent:@"nivovk-local-ca.der"];
  NSString *stampPath = nivoNgxStampPath();
  NSString *stamp = [NSString stringWithContentsOfFile:stampPath encoding:NSUTF8StringEncoding error:nil];
  NSString *trustExe = nivoFindNgxTrustExe();
  NSString *const regKey = @"HKLM\\System\\CurrentControlSet\\Services\\nvlddmkm\\NGXCore";

  NSString *nvapiSrc = nivoFindNvapiDll();
  NSString *nvapiDst = [driveC stringByAppendingPathComponent:@"windows/system32/nvapi64.dll"];

  if (!enable) {
    if (nvapiSrc && [nivoSha256File(nvapiSrc) isEqualToString:nivoSha256File(nvapiDst)])
      [fm removeItemAtPath:nvapiDst error:nil];
    if (!stamp) return;  // never installed (or already removed): no wine calls
    if (trustExe && [fm fileExistsAtPath:caInPrefix])
      nivoRunWine(wine, @[trustExe, @"remove", @"C:\\ngxcore\\nivovk-local-ca.der"]);
    nivoRunWine(wine, @[@"reg", @"delete", regKey, @"/v", @"NGXPath", @"/f", @"/reg:64"]);
    for (NSString *p in @[dll, caInPrefix, stampPath]) [fm removeItemAtPath:p error:nil];
    return;
  }

  NSString *err = nil;
  if (!src || !trustExe) {
    fprintf(stderr, "nivovk: DLSS: NGX stand-in files missing; reinstall nivovk\n");
    return;
  }
  NSString *signedDll = nivoEnsureNgxSigner(&err) ? nivoSignedNgxDll(src, &err) : nil;
  if (!signedDll) {
    fprintf(stderr, "nivovk: DLSS: %s\n", (err ?: @"signing failed").UTF8String);
    return;
  }
  NSString *caDer = [nivoNgxSignDir() stringByAppendingPathComponent:@"ca.der"];
  [fm createDirectoryAtPath:ngxDir withIntermediateDirectories:YES attributes:nil error:nil];
  // The local CA was re-made (signing folder deleted): untrust the old one before replacing it.
  NSString *oldCaSha = nivoSha256File(caInPrefix);
  if (stamp && oldCaSha && ![oldCaSha isEqualToString:nivoSha256File(caDer)])
    nivoRunWine(wine, @[trustExe, @"remove", @"C:\\ngxcore\\nivovk-local-ca.der"]);
  if (!nivoCopyIfDifferent(signedDll, dll) || !nivoCopyIfDifferent(caDer, caInPrefix)) {
    fprintf(stderr, "nivovk: DLSS: cannot write to %s\n", ngxDir.UTF8String);
    return;
  }
  if ([fm fileExistsAtPath:[ngxDir stringByAppendingPathComponent:@"_nvngx.dll"]])
    fprintf(stderr, "nivovk: DLSS: C:\\ngxcore\\_nvngx.dll exists and is loaded before nvngx.dll; "
                    "remove it if DLSS does not appear\n");

  if (nvapiSrc) nivoCopyIfDifferent(nvapiSrc, nvapiDst);

  NSString *want = [NSString stringWithFormat:@"ca=%@\ndll=%@\n", nivoSha256File(caDer), nivoSha256File(dll)];
  if ([stamp isEqualToString:want]) return;  // already trusted + registered: no wine calls
  int trc = nivoRunWine(wine, @[trustExe, @"add", @"C:\\ngxcore\\nivovk-local-ca.der", @"C:\\ngxcore\\nvngx.dll"]);
  int rrc = nivoRunWine(wine, @[@"reg", @"add", regKey, @"/v", @"NGXPath", @"/t", @"REG_SZ",
                                @"/d", @"C:\\ngxcore", @"/f", @"/reg:64"]);
  if (trc == 0 && rrc == 0)
    [want writeToFile:stampPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
  else
    fprintf(stderr, "nivovk: DLSS: prefix setup failed (trust %d, registry %d)\n", trc, rrc);
}

static NSString *nivoFindFsr4Root(void) {
  const char *env = getenv("FSR4_ROOT");
  if (env && env[0] && [[NSFileManager defaultManager] fileExistsAtPath:@(env)]) return @(env);
  NSArray<NSString *> *cands = @[
    nivoFsr4DownloadedRoot(),
  ];
  for (NSString *p in cands) {
    if ([[NSFileManager defaultManager] fileExistsAtPath:p]) return p;
  }
  return nil;
}

static NSString *nivoFindFsr4Importer(void) {
  NSString *root = nivoFindFsr4Root();
  NSString *p = root ? [root stringByAppendingPathComponent:@"tools/fsr412/import_model.py"] : nil;
  return (p && [[NSFileManager defaultManager] fileExistsAtPath:p]) ? p : nil;
}

static NSString *nivoFindAsset(NSString *name) {
  NSString *selfDir = [[[NSBundle mainBundle] executablePath] stringByDeletingLastPathComponent];
  NSArray<NSString *> *cands = @[
    [[selfDir stringByDeletingLastPathComponent] stringByAppendingPathComponent:[@"assets/" stringByAppendingString:name]],
    nivoShareDir() ? [nivoShareDir() stringByAppendingPathComponent:[@"assets/" stringByAppendingString:name]] : @"",
  ];
  for (NSString *p in cands) {
    if ([[NSFileManager defaultManager] fileExistsAtPath:p]) return p;
  }
  return nil;
}

static BOOL nivoSteamInstalled(void) {
  NSString *steamExe = [nivoPrefixDir() stringByAppendingPathComponent:@"drive_c/Program Files (x86)/Steam/steam.exe"];
  return [[NSFileManager defaultManager] fileExistsAtPath:steamExe];
}

static void nivoCreateSpotlightShortcut(void) {
  NSString *selfBin = [[[NSBundle mainBundle] executablePath] stringByResolvingSymlinksInPath];
  if (!selfBin.length) return;

  NSString *appDir = [NSHomeDirectory() stringByAppendingPathComponent:@"Applications/NivoVK.app"];
  NSString *macDir = [appDir stringByAppendingPathComponent:@"Contents/MacOS"];
  NSString *resDir = [appDir stringByAppendingPathComponent:@"Contents/Resources"];
  NSFileManager *fm = [NSFileManager defaultManager];
  [fm createDirectoryAtPath:macDir withIntermediateDirectories:YES attributes:nil error:nil];
  [fm createDirectoryAtPath:resDir withIntermediateDirectories:YES attributes:nil error:nil];

  NSString *icnsSrc = nivoFindAsset(@"NivoVK.icns");
  if (icnsSrc) {
    NSString *icnsDst = [resDir stringByAppendingPathComponent:@"NivoVK.icns"];
    [fm removeItemAtPath:icnsDst error:nil];
    [fm copyItemAtPath:icnsSrc toPath:icnsDst error:nil];
  }

  NSString *plist =
    @"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
    @"<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n"
    @"<plist version=\"1.0\"><dict>\n"
    @"  <key>CFBundleName</key><string>NivoVK</string>\n"
    @"  <key>CFBundleDisplayName</key><string>NivoVK</string>\n"
    @"  <key>CFBundleIdentifier</key><string>com.nivogli.nivovk.launcher</string>\n"
    @"  <key>CFBundleVersion</key><string>0.3.0</string>\n"
    @"  <key>CFBundleExecutable</key><string>nivovk-launch</string>\n"
    @"  <key>CFBundleIconFile</key><string>NivoVK</string>\n"
    @"  <key>CFBundlePackageType</key><string>APPL</string>\n"
    @"  <key>NSHighResolutionCapable</key><true/>\n"
    @"</dict></plist>\n";
  [plist writeToFile:[appDir stringByAppendingPathComponent:@"Contents/Info.plist"]
          atomically:YES encoding:NSUTF8StringEncoding error:nil];

  NSString *execPath = [macDir stringByAppendingPathComponent:@"nivovk-launch"];
  NSString *script = [NSString stringWithFormat:
    @"#!/bin/zsh\n"
    @"export PATH=\"/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin\"\n"
    @"exec \"%@\" ui\n", selfBin];
  [script writeToFile:execPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
  chmod(execPath.UTF8String, 0755);
  printf("Spotlight / Dock shortcut created at: %s\n", appDir.UTF8String);
}

static void nivoInstallDefaultLuts(void) {
  NSString *selfDir = [[[NSBundle mainBundle] executablePath] stringByDeletingLastPathComponent];
  NSArray<NSString *> *srcDirs = @[
    [[selfDir stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"luts"],
    nivoShareDir() ? [nivoShareDir() stringByAppendingPathComponent:@"luts"] : @"",
  ];
  NSFileManager *fm = [NSFileManager defaultManager];
  NSString *dstDir = nivoLutsDir();
  for (NSString *sd in srcDirs) {
    NSArray<NSString *> *files = [fm contentsOfDirectoryAtPath:sd error:nil];
    if (!files.count) continue;
    for (NSString *f in files) {
      if (![[f.pathExtension lowercaseString] isEqualToString:@"cube"]) continue;
      NSString *dst = [dstDir stringByAppendingPathComponent:f];
      if (![fm fileExistsAtPath:dst]) {
        [fm copyItemAtPath:[sd stringByAppendingPathComponent:f] toPath:dst error:nil];
      }
    }
    break;
  }
}

static void nivoEnsureDirs(void) {
  NSFileManager *fm = [NSFileManager defaultManager];
  for (NSString *d in @[nivoSupportDir(), nivoFsr4Dir(), nivoLutsDir(), nivoPrefixDir()]) {
    [fm createDirectoryAtPath:d withIntermediateDirectories:YES attributes:nil error:nil];
  }
  nivoInstallDefaultLuts();
}

static NSMutableDictionary *nivoLoadConfig(void) {
  NSData *d = [NSData dataWithContentsOfFile:nivoConfigPath()];
  if (d) {
    id obj = [NSJSONSerialization JSONObjectWithData:d options:NSJSONReadingMutableContainers error:nil];
    if ([obj isKindOfClass:[NSMutableDictionary class]]) return obj;
  }
  return [@{@"games": [NSMutableDictionary dictionary]} mutableCopy];
}

static void nivoSaveConfig(NSDictionary *cfg) {
  nivoEnsureDirs();
  NSData *d = [NSJSONSerialization dataWithJSONObject:cfg options:NSJSONWritingPrettyPrinted error:nil];
  if (!d) return;
  NSString *tmp = [nivoConfigPath() stringByAppendingString:@".tmp"];
  if ([d writeToFile:tmp atomically:NO]) {
    rename(tmp.UTF8String, nivoConfigPath().UTF8String);
  }
}

static NSMutableDictionary *nivoGameProfile(NSMutableDictionary *cfg, NSString *appid) {
  NSMutableDictionary *games = cfg[@"games"];
  if (![games isKindOfClass:[NSMutableDictionary class]]) {
    games = [NSMutableDictionary dictionary];
    cfg[@"games"] = games;
  }
  NSMutableDictionary *p = games[appid];
  if (![p isKindOfClass:[NSMutableDictionary class]]) {
    p = [@{
      @"hud": @"slim",       // off | slim | full
      @"retina": @YES,
      @"hdr_linear": @YES,
      @"dlss_hook": @NO,     // opt-in: NVIDIA spoof + NGX stub (avoid on anti-cheat games)
      @"gfx_backend": @"auto", // auto | d3dmetal | mach9_kk | wined3d
      @"cpu_emu": @"fex",      // fex | crossarch
      @"extra_args": @""
    } mutableCopy];
    games[appid] = p;
  }
  return p;
}

// --- PE Version & SHA-256 Inspection for amdvkffx64.dll ---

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

// --- Mach9 Wine ---
// `nivovk setup` downloads Mach9's own Wine build once from the project's GitHub release into
// <support>/runtime/wine (never re-hosted by NivoVK) and accepts it only if it matches the
// pinned SHA-256.
// - macOS 27+: Mach9 0.7.0 = athei/wine@arm64-patched af7a71d3524 (wine-12.0-rc1-76), newer FEX/DXMT/vkd3d-proton.
// - macOS 26:  Mach9 0.4.0 = athei/wine@arm64-patched 501796b0ed1 (wine-11.21-54).
static NSString *const kWine26Tag = @"mach9-v0.4.0";
static NSString *const kWine26Url =
  @"https://github.com/athei/mach9/releases/download/v0.4.0/wine-v0.4.0-macos-arm64.tar.xz";
static NSString *const kWine26Sha = @"3b81aac9b93d5652872673b400769ec525f3bc2f1f7e2ec82c9f851d0a0db05d";

static NSString *const kWine27Tag = @"mach9-v0.7.0";
static NSString *const kWine27Url =
  @"https://github.com/athei/mach9/releases/download/v0.7.0/wine-v0.7.0-macos-arm64.tar.xz";
static NSString *const kWine27Sha = @"b161147e6e01605fc6245657f7b8875d249e3a03c0676191186a72c6a51a5fe9";

static BOOL nivoUseMacOS27Wine(void) {
  return [NSProcessInfo processInfo].operatingSystemVersion.majorVersion >= 27;
}

static NSString *nivoWineTag(void) { return nivoUseMacOS27Wine() ? kWine27Tag : kWine26Tag; }
static NSString *nivoWineUrl(void) { return nivoUseMacOS27Wine() ? kWine27Url : kWine26Url; }
static NSString *nivoWineSha(void) { return nivoUseMacOS27Wine() ? kWine27Sha : kWine26Sha; }

static NSString *nivoInstalledWineDir(void) {
  return [nivoSupportDir() stringByAppendingPathComponent:@"runtime/wine"];
}

// Download, check and unpack Mach9 Wine into <support>/runtime/wine. NIVOVK_WINE_TARBALL
// (a local copy of the same file) skips the download; the SHA-256 check still applies.
static BOOL nivoDownloadWine(NSString * __autoreleasing *outMsg) {
  nivoEnsureDirs();
  NSFileManager *fm = [NSFileManager defaultManager];
  NSString *rt = [nivoSupportDir() stringByAppendingPathComponent:@"runtime"];
  [fm createDirectoryAtPath:rt withIntermediateDirectories:YES attributes:nil error:nil];
  NSString *part = [rt stringByAppendingPathComponent:@"wine.tar.xz.part"];
  NSString *stage = [rt stringByAppendingPathComponent:@"wine-staging"];
  [fm removeItemAtPath:part error:nil];
  [fm removeItemAtPath:stage error:nil];

  NSString *wineTag = nivoWineTag();
  NSString *wineUrl = nivoWineUrl();
  NSString *wineSha = nivoWineSha();

  const char *local = getenv("NIVOVK_WINE_TARBALL");
  NSString *tarball = part;
  if (local && local[0]) {
    tarball = @(local);
  } else {
    int rc = nivoRunTask(@"/usr/bin/curl", @[@"-fsSL", @"--proto", @"=https", @"--proto-redir", @"=https",
                                             @"--retry", @"2", @"-o", part, wineUrl], nil, nil);
    if (rc != 0) {
      [fm removeItemAtPath:part error:nil];
      if (outMsg) *outMsg = [NSString stringWithFormat:@"Wine download failed (curl %d). Check the internet connection.", rc];
      return NO;
    }
  }
  NSString *sha = nivoSha256File(tarball);
  if (![sha isEqualToString:wineSha]) {
    [fm removeItemAtPath:part error:nil];
    if (outMsg) *outMsg = [NSString stringWithFormat:@"Wine archive does not match the pinned SHA-256 (got %@). Nothing installed.", sha ?: @"none"];
    return NO;
  }
  [fm createDirectoryAtPath:stage withIntermediateDirectories:YES attributes:nil error:nil];
  // bsdtar refuses absolute paths, ".." and writing through symlinks unless told otherwise.
  int rc = nivoRunTask(@"/usr/bin/tar", @[@"-xJf", tarball, @"-C", stage], nil, nil);
  [fm removeItemAtPath:part error:nil];
  NSString *top = [stage stringByAppendingPathComponent:@"wine"];
  if (rc != 0 || ![fm isExecutableFileAtPath:[top stringByAppendingPathComponent:@"bin/wine"]]) {
    [fm removeItemAtPath:stage error:nil];
    if (outMsg) *outMsg = @"The Wine archive did not unpack as expected. Nothing installed.";
    return NO;
  }
  NSString *dest = nivoInstalledWineDir();
  [fm removeItemAtPath:dest error:nil];
  NSError *err = nil;
  BOOL ok = [fm moveItemAtPath:top toPath:dest error:&err];
  [fm removeItemAtPath:stage error:nil];
  if (!ok) {
    if (outMsg) *outMsg = [NSString stringWithFormat:@"Could not install Wine: %@", err.localizedDescription];
    return NO;
  }
  [[NSString stringWithFormat:@"%@\n%@\n%@\n", wineTag, wineUrl, wineSha]
    writeToFile:[dest stringByAppendingPathComponent:@"NIVOVK-SOURCE.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
  if (outMsg) *outMsg = [NSString stringWithFormat:@"Mach9 Wine %@ installed ✓", wineTag];
  return YES;
}

// YES when <support>/runtime/wine holds the pinned build for this macOS version.
static BOOL nivoInstalledWineIsCurrent(void) {
  NSString *dir = nivoInstalledWineDir();
  if (![[NSFileManager defaultManager] isExecutableFileAtPath:[dir stringByAppendingPathComponent:@"bin/wine"]]) return NO;
  NSString *r = [NSString stringWithContentsOfFile:[dir stringByAppendingPathComponent:@"NIVOVK-SOURCE.txt"]
                                          encoding:NSUTF8StringEncoding error:nil];
  return [r containsString:nivoWineSha()];
}

static BOOL nivoCheckPEDll(NSString *path, NSString * __autoreleasing *outVersion) {
  NSData *data = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:nil];
  if (!data || data.length < 256) return NO;
  const uint8_t *b = (const uint8_t *)data.bytes;
  if (b[0] != 'M' || b[1] != 'Z') return NO;
  uint32_t peOff = 0;
  memcpy(&peOff, b + 0x3C, sizeof(peOff));
  if ((uint64_t)peOff + 4ULL > (uint64_t)data.length) return NO;
  if (memcmp(b + peOff, "PE\0\0", 4) != 0) return NO;

  // Scan for VS_FIXEDFILEINFO magic 0xFEEF04BD (little-endian: BD 04 EF FE)
  NSString *ver = @"unknown";
  const uint8_t sig[4] = {0xBD, 0x04, 0xEF, 0xFE};
  const size_t len = data.length;
  for (size_t i = 0; i + 52 <= len; i += 4) {
    if (b[i] == sig[0] && b[i+1] == sig[1] && b[i+2] == sig[2] && b[i+3] == sig[3]) {
      uint32_t ms = 0, ls = 0;
      memcpy(&ms, b + i + 8, 4);
      memcpy(&ls, b + i + 12, 4);
      ver = [NSString stringWithFormat:@"%u.%u.%u.%u",
             (ms >> 16) & 0xFFFF, ms & 0xFFFF, (ls >> 16) & 0xFFFF, ls & 0xFFFF];
      break;
    }
  }
  if (outVersion) *outVersion = ver;
  return YES;
}

static NSDictionary *nivoLoadFsr4Meta(void) {
  NSData *d = [NSData dataWithContentsOfFile:nivoFsr4MetaPath()];
  if (!d) return nil;
  id obj = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
  return [obj isKindOfClass:[NSDictionary class]] ? obj : nil;
}

static BOOL nivoImportFsr4Dll(NSString *dllPath, NSString * __autoreleasing *outMsg) {
  nivoEnsureDirs();
  NSString *ver = nil;
  if (!nivoCheckPEDll(dllPath, &ver)) {
    if (outMsg) *outMsg = @"Not a valid Windows PE DLL (expected amdvkffx64.dll from FSR 4.1.2).";
    return NO;
  }
  NSString *sha = nivoSha256File(dllPath);
  if (!sha) {
    if (outMsg) *outMsg = @"Failed to hash DLL.";
    return NO;
  }

  NSString *importer = nivoFindFsr4Importer();
  if (!importer) {
    if (outMsg) *outMsg = @"FSR 4.1.2 open importer (tools/fsr412/import_model.py) not found.";
    return NO;
  }

  NSTask *t = [[NSTask alloc] init];
  t.executableURL = [NSURL fileURLWithPath:@"/usr/bin/env"];
  t.arguments = @[@"python3", importer, @"--dll", dllPath, @"--with-shaders"];
  t.currentDirectoryURL = [NSURL fileURLWithPath:[[importer stringByDeletingLastPathComponent] stringByDeletingLastPathComponent]];
  NSPipe *pipe = [NSPipe pipe];
  t.standardOutput = pipe;
  t.standardError = pipe;
  NSError *err = nil;
  if (![t launchAndReturnError:&err]) {
    if (outMsg) *outMsg = [NSString stringWithFormat:@"Failed to run importer: %@", err.localizedDescription];
    return NO;
  }
  [t waitUntilExit];
  NSData *outData = [[pipe fileHandleForReading] readDataToEndOfFile];
  NSString *outStr = [[NSString alloc] initWithData:outData encoding:NSUTF8StringEncoding] ?: @"";
  if (t.terminationStatus != 0) {
    if (outMsg) *outMsg = [NSString stringWithFormat:@"Importer exited %d:\n%@", t.terminationStatus, outStr];
    return NO;
  }

  NSDictionary *meta = @{
    @"dll_name": dllPath.lastPathComponent,
    @"dll_version": ver ?: @"unknown",
    @"sha256": sha,
    @"imported_at": @((long long)[[NSDate date] timeIntervalSince1970]),
    @"target_spec": @"FSR 4.1.2 (dll-2026-10-07+)"
  };
  NSData *md = [NSJSONSerialization dataWithJSONObject:meta options:NSJSONWritingPrettyPrinted error:nil];
  [md writeToFile:nivoFsr4MetaPath() atomically:YES];
  if (outMsg) {
    *outMsg = [NSString stringWithFormat:@"Imported %@ (v%@, sha256 %@…)",
               dllPath.lastPathComponent, ver, [sha substringToIndex:12]];
  }
  return YES;
}

// Download the pinned fsr4-native-macos release into <support>/fsr4/<release dir>.
// Steps: curl (https only) -> SHA-256 check -> ditto extract into a staging dir -> sanity checks
// (expected top folder, model receipt, no symlinks) -> swap into place -> write fsr4_meta.json.
// --- FSR 4 runtime library, built on this Mac from the downloaded fsr4-native-macos sources ---
// NivoVK does not ship a binary of that project: Get FSR 4… compiles the same sources that the
// project's CrossOver hook uses (minus the MetalFX hook itself) into an arm64 library the KK
// driver loads. Needs Xcode, which FSR 4 needs anyway for its kernels.

static NSString *nivoFsr4LibPath(void) {
  return [[nivoSupportDir() stringByAppendingPathComponent:@"fsr4/lib"] stringByAppendingPathComponent:@"libfsr4_kk.dylib"];
}

static NSString *nivoFindFsr4Lib(void) {
  const char *env = getenv("MESA_KK_FSR4_LIB");
  if (env && env[0] && [[NSFileManager defaultManager] fileExistsAtPath:@(env)]) return @(env);
  NSArray<NSString *> *cands = @[
    nivoFsr4LibPath(),
  ];
  for (NSString *p in cands) {
    if ([[NSFileManager defaultManager] fileExistsAtPath:p]) return p;
  }
  return nil;
}

static BOOL nivoBuildFsr4Lib(NSString *root, NSString * __autoreleasing *outMsg) {
  NSFileManager *fm = [NSFileManager defaultManager];
  NSString *libDir = [nivoFsr4LibPath() stringByDeletingLastPathComponent];
  NSString *objDir = [libDir stringByAppendingPathComponent:@"obj"];
  NSString *log = [libDir stringByAppendingPathComponent:@"build.log"];
  [fm removeItemAtPath:objDir error:nil];
  [fm createDirectoryAtPath:objDir withIntermediateDirectories:YES attributes:nil error:nil];
  [fm createFileAtPath:log contents:nil attributes:nil];
  NSFileHandle *logH = [NSFileHandle fileHandleForWritingAtPath:log];

  NSTask *sdkTask = [[NSTask alloc] init];
  NSPipe *pipe = [NSPipe pipe];
  sdkTask.executableURL = [NSURL fileURLWithPath:@"/usr/bin/xcrun"];
  sdkTask.arguments = @[@"--show-sdk-path"];
  sdkTask.standardOutput = pipe;
  sdkTask.standardError = [NSFileHandle fileHandleWithNullDevice];
  NSString *sdk = nil;
  if ([sdkTask launchAndReturnError:nil]) {
    NSData *d = [pipe.fileHandleForReading readDataToEndOfFile];
    [sdkTask waitUntilExit];
    if (sdkTask.terminationStatus == 0)
      sdk = [[[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding]
             stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
  }
  if (!sdk.length) {
    [logH closeFile];
    if (outMsg) *outMsg = @"FSR 4 library not built: Xcode is not installed";
    return NO;
  }

  NSString *src = [root stringByAppendingPathComponent:@"src"];
  NSMutableArray<NSString *> *common = [@[@"-O2", @"-fobjc-arc", @"-arch", @"arm64",
                                          @"-mmacosx-version-min=26.0", @"-isysroot", sdk] mutableCopy];
  for (NSString *d in @[@"", @"common", @"live", @"fsr402", @"fsr41x", @"anr", @"netal"]) {
    [common addObject:@"-I"];
    [common addObject:d.length ? [src stringByAppendingPathComponent:d] : src];
  }
  NSArray<NSString *> *sources = @[@"src/live/fsr4_live.mm", @"src/fsr41x/fsr411_live.mm", @"src/fsr41x/fsr412_live.mm",
                                   @"src/live/fsr4_panel.mm", @"src/netal/netal_live.mm", @"src/anr/anr_live.mm",
                                   @"src/anr/anr_runtime.mm", @"hook/anr_metalfx.mm"];
  NSMutableArray<NSTask *> *tasks = [NSMutableArray array];
  NSMutableArray<NSString *> *objects = [NSMutableArray array];
  for (NSString *rel in sources) {
    NSString *obj = [objDir stringByAppendingPathComponent:
                     [[rel lastPathComponent] stringByReplacingOccurrencesOfString:@".mm" withString:@".o"]];
    NSTask *t = [[NSTask alloc] init];
    t.executableURL = [NSURL fileURLWithPath:@"/usr/bin/xcrun"];
    t.arguments = [[@[@"clang++", @"-c", @"-std=c++17"] arrayByAddingObjectsFromArray:common]
                   arrayByAddingObjectsFromArray:@[[root stringByAppendingPathComponent:rel], @"-o", obj]];
    t.standardOutput = logH;
    t.standardError = logH;
    if (![t launchAndReturnError:nil]) { [logH closeFile]; if (outMsg) *outMsg = @"FSR 4 library not built: cannot run clang++"; return NO; }
    [tasks addObject:t];
    [objects addObject:obj];
  }
  BOOL ok = YES;
  for (NSTask *t in tasks) { [t waitUntilExit]; ok = ok && t.terminationStatus == 0; }
  NSString *tmp = [nivoFsr4LibPath() stringByAppendingString:@".new"];
  if (ok) {
    NSMutableArray *link = [[@[@"clang++", @"-dynamiclib"] arrayByAddingObjectsFromArray:common] mutableCopy];
    [link addObjectsFromArray:objects];
    [link addObjectsFromArray:@[@"-framework", @"Foundation", @"-framework", @"Metal", @"-framework", @"IOSurface",
                                @"-framework", @"QuartzCore",
                                @"-Wl,-U,_fsr411_encode_live_frame", @"-Wl,-U,_fsr411_invalidate_owner",
                                @"-Wl,-U,_fsr411_release_owner", @"-Wl,-U,_fsr412_encode_live_frame",
                                @"-Wl,-U,_fsr412_invalidate_owner", @"-Wl,-U,_fsr412_release_owner",
                                @"-install_name", @"@rpath/libfsr4_kk.dylib", @"-o", tmp]];
    NSTask *t = [[NSTask alloc] init];
    t.executableURL = [NSURL fileURLWithPath:@"/usr/bin/xcrun"];
    t.arguments = link;
    t.standardOutput = logH;
    t.standardError = logH;
    ok = [t launchAndReturnError:nil];
    if (ok) { [t waitUntilExit]; ok = t.terminationStatus == 0; }
  }
  [logH closeFile];
  if (ok) ok = nivoRunTask(@"/usr/bin/codesign", @[@"-f", @"-s", @"-", tmp], nil, nil) == 0;
  if (ok) {
    [fm removeItemAtPath:nivoFsr4LibPath() error:nil];
    ok = [fm moveItemAtPath:tmp toPath:nivoFsr4LibPath() error:nil];
  }
  [fm removeItemAtPath:tmp error:nil];
  [fm removeItemAtPath:objDir error:nil];
  if (outMsg) *outMsg = ok ? nil : [NSString stringWithFormat:@"FSR 4 library build failed (see %@)", log];
  return ok;
}

static BOOL nivoDownloadFsr4(NSString * __autoreleasing *outMsg) {
  nivoEnsureDirs();
  NSFileManager *fm = [NSFileManager defaultManager];
  NSString *dir = nivoFsr4Dir();
  NSString *zip = [dir stringByAppendingPathComponent:@"download.zip.part"];
  NSString *stage = [dir stringByAppendingPathComponent:@"staging"];
  NSString *dest = nivoFsr4DownloadedRoot();
  [fm removeItemAtPath:zip error:nil];
  [fm removeItemAtPath:stage error:nil];

  int rc = nivoRunTask(@"/usr/bin/curl", @[@"-fsSL", @"--proto", @"=https", @"--proto-redir", @"=https",
                                           @"--retry", @"2", @"-o", zip, kFsr4ReleaseUrl], nil, nil);
  if (rc != 0) {
    [fm removeItemAtPath:zip error:nil];
    if (outMsg) *outMsg = [NSString stringWithFormat:@"Download failed (curl %d). Check the internet connection.", rc];
    return NO;
  }
  NSString *sha = nivoSha256File(zip);
  if (![sha isEqualToString:kFsr4ReleaseSha]) {
    [fm removeItemAtPath:zip error:nil];
    if (outMsg) *outMsg = [NSString stringWithFormat:@"Downloaded file does not match the pinned SHA-256 (got %@). Nothing installed.", sha ?: @"none"];
    return NO;
  }
  rc = nivoRunTask(@"/usr/bin/ditto", @[@"-x", @"-k", zip, stage], nil, nil);
  [fm removeItemAtPath:zip error:nil];
  NSString *top = [stage stringByAppendingPathComponent:kFsr4ReleaseDir];
  NSString *receipt = [top stringByAppendingPathComponent:@"build/fsr412_model/import.json"];
  BOOL ok = (rc == 0) && [fm fileExistsAtPath:receipt];
  if (ok) {
    // The archive is pinned by hash, but stay strict anyway: regular files and folders only.
    NSDirectoryEnumerator *en = [fm enumeratorAtPath:stage];
    for (NSString *rel in en) {
      if ([en.fileAttributes[NSFileType] isEqualToString:NSFileTypeSymbolicLink]) { ok = NO; break; }
      (void)rel;
    }
  }
  if (!ok) {
    [fm removeItemAtPath:stage error:nil];
    if (outMsg) *outMsg = @"The downloaded archive is not the expected FSR 4 package. Nothing installed.";
    return NO;
  }
  [fm removeItemAtPath:dest error:nil];
  NSError *err = nil;
  if (![fm moveItemAtPath:top toPath:dest error:&err]) {
    [fm removeItemAtPath:stage error:nil];
    if (outMsg) *outMsg = [NSString stringWithFormat:@"Could not install: %@", err.localizedDescription];
    return NO;
  }
  [fm removeItemAtPath:stage error:nil];

  NSDictionary *meta = @{
    @"source": @"download",
    @"dll_name": @"fsr4-native-macos",
    @"dll_version": @"4.1.2",
    @"release": kFsr4ReleaseTag,
    @"url": kFsr4ReleaseUrl,
    @"sha256": kFsr4ReleaseSha,
    @"root": dest,
    @"imported_at": @((long long)[[NSDate date] timeIntervalSince1970]),
    @"target_spec": @"FSR 4.1.2 INT8 Lite"
  };
  NSData *md = [NSJSONSerialization dataWithJSONObject:meta options:NSJSONWritingPrettyPrinted error:nil];
  [md writeToFile:nivoFsr4MetaPath() atomically:YES];
  NSString *buildMsg = nil;
  BOOL built = nivoBuildFsr4Lib(dest, &buildMsg);
  if (outMsg) *outMsg = built
    ? [NSString stringWithFormat:@"FSR 4.1.2 installed from fsr4-native-macos %@ ✓", kFsr4ReleaseTag]
    : [NSString stringWithFormat:@"FSR 4.1.2 downloaded; %@. It is built on the next game launch.", buildMsg];
  return YES;
}

static BOOL nivoDownloadMako(NSString * __autoreleasing *outMsg) {
  nivoEnsureDirs();
  NSFileManager *fm = [NSFileManager defaultManager];
  NSString *dir = nivoMakoDir();
  [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
  NSString *tag = [NSString stringWithFormat:@"%d", (int)getpid()];
  NSString *zip = [dir stringByAppendingPathComponent:[NSString stringWithFormat:@"download-%@.zip.part", tag]];
  NSString *stage = [dir stringByAppendingPathComponent:[NSString stringWithFormat:@"staging-%@", tag]];
  NSString *dest = nivoMakoXpcPath();
  NSString *bak = [dir stringByAppendingPathComponent:[NSString stringWithFormat:@"MAKOFGHost.xpc.old-%@", tag]];
  [fm removeItemAtPath:zip error:nil];
  [fm removeItemAtPath:stage error:nil];

  int rc = nivoRunTask(@"/usr/bin/curl", @[@"-fsSL", @"--proto", @"=https", @"--proto-redir", @"=https",
                                           @"--connect-timeout", @"15", @"--max-time", @"120",
                                           @"--max-filesize", @"20971520", @"--retry", @"2",
                                           @"-o", zip, kMakoReleaseUrl], nil, nil);
  if (rc != 0) {
    [fm removeItemAtPath:zip error:nil];
    if (outMsg) *outMsg = [NSString stringWithFormat:@"MAKO FG download failed (curl %d).", rc];
    return NO;
  }
  NSString *sha = nivoSha256File(zip);
  if (![sha isEqualToString:kMakoReleaseSha]) {
    [fm removeItemAtPath:zip error:nil];
    if (outMsg) *outMsg = [NSString stringWithFormat:@"MAKO FG SHA-256 mismatch (got %@). Nothing installed.", sha ?: @"none"];
    return NO;
  }
  rc = nivoRunTask(@"/usr/bin/ditto", @[@"-x", @"-k", zip, stage], nil, nil);
  [fm removeItemAtPath:zip error:nil];
  NSString *xpcSrc = [stage stringByAppendingPathComponent:@"MAKOFGSample.app/Contents/XPCServices/MAKOFGHost.xpc"];
  NSString *binSrc = [xpcSrc stringByAppendingPathComponent:@"Contents/MacOS/mako-fg-host"];
  BOOL ok = (rc == 0) && [fm isExecutableFileAtPath:binSrc] &&
            [[nivoSha256File(binSrc) lowercaseString] isEqualToString:kMakoHostBinSha];
  if (ok) {
    NSDirectoryEnumerator *en = [fm enumeratorAtPath:xpcSrc];
    for (NSString *rel in en) {
      if ([en.fileAttributes[NSFileType] isEqualToString:NSFileTypeSymbolicLink]) { ok = NO; break; }
      (void)rel;
    }
  }
  if (!ok) {
    [fm removeItemAtPath:stage error:nil];
    if (outMsg) *outMsg = @"Downloaded archive is not the expected MAKO FG macOS package.";
    return NO;
  }

  /* Stop any running LaunchAgent before swapping the bundle atomically. */
  NSString *domain = [NSString stringWithFormat:@"gui/%u", (unsigned)getuid()];
  nivoRunTask(@"/bin/launchctl", @[@"bootout", [NSString stringWithFormat:@"%@/%@", domain, kMakoServiceName]], nil, nil);

  BOOL hadOld = [fm fileExistsAtPath:dest];
  if (hadOld) [fm moveItemAtPath:dest toPath:bak error:nil];
  NSError *err = nil;
  if (![fm moveItemAtPath:xpcSrc toPath:dest error:&err]) {
    if (hadOld) [fm moveItemAtPath:bak toPath:dest error:nil];
    [fm removeItemAtPath:stage error:nil];
    if (outMsg) *outMsg = [NSString stringWithFormat:@"Could not install MAKO FG: %@", err.localizedDescription];
    return NO;
  }
  if (hadOld) [fm removeItemAtPath:bak error:nil];
  [fm removeItemAtPath:stage error:nil];
  if (outMsg) *outMsg = [NSString stringWithFormat:@"MAKO FG by Eugenio Segala installed (commit %.8s) ✓", kMakoReleaseCommit.UTF8String];
  return YES;
}

static BOOL nivoEnsureMakoAgent(NSString *hostPath) {
  if (!hostPath.length) return NO;
  if (![[nivoSha256File(hostPath) lowercaseString] isEqualToString:kMakoHostBinSha])
    return NO;
  NSString *dir = nivoMakoDir();
  [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
  NSString *plist = nivoMakoPlistPath();
  NSDictionary *dict = @{
    @"Label": kMakoServiceName,
    @"ProgramArguments": @[hostPath, @"--mach-service", kMakoServiceName],
    @"MachServices": @{kMakoServiceName: @YES},
    @"StandardOutPath": [dir stringByAppendingPathComponent:@"mako-host-stdout.log"],
    @"StandardErrorPath": [dir stringByAppendingPathComponent:@"mako-host-stderr.log"],
  };
  NSData *xml = [NSPropertyListSerialization dataWithPropertyList:dict format:NSPropertyListXMLFormat_v1_0 options:0 error:nil];
  if (!xml) return NO;
  NSData *prev = [NSData dataWithContentsOfFile:plist];
  BOOL changed = (!prev || ![prev isEqualToData:xml]);
  if (changed && ![xml writeToFile:plist atomically:YES]) return NO;

  NSString *domain = [NSString stringWithFormat:@"gui/%u", (unsigned)getuid()];
  NSString *target = [NSString stringWithFormat:@"%@/%@", domain, kMakoServiceName];
  if (changed) {
    nivoRunTask(@"/bin/launchctl", @[@"bootout", target], nil, nil);
    return nivoRunTask(@"/bin/launchctl", @[@"bootstrap", domain, plist], nil, nil) == 0;
  }
  if (nivoRunTask(@"/bin/launchctl", @[@"print", target], nil, nil) == 0)
    return YES;
  return nivoRunTask(@"/bin/launchctl", @[@"bootstrap", domain, plist], nil, nil) == 0;
}

static BOOL nivoRemoveMako(NSString * __autoreleasing *outMsg) {
  NSString *domain = [NSString stringWithFormat:@"gui/%u", (unsigned)getuid()];
  NSString *target = [NSString stringWithFormat:@"%@/%@", domain, kMakoServiceName];
  nivoRunTask(@"/bin/launchctl", @[@"bootout", target], nil, nil);
  NSError *err = nil;
  NSString *dir = nivoMakoDir();
  if ([[NSFileManager defaultManager] fileExistsAtPath:dir]) {
    if (![[NSFileManager defaultManager] removeItemAtPath:dir error:&err]) {
      if (outMsg) *outMsg = [NSString stringWithFormat:@"Could not remove MAKO FG: %@", err.localizedDescription];
      return NO;
    }
  }
  if (outMsg) *outMsg = @"MAKO FG removed and LaunchAgent unloaded.";
  return YES;
}

// --- Optional BYO Apple GPTK 4 DMG Importer (CrossArchitecture + ARM64EC D3DMetal 4) ---
// Zero Apple binaries are shipped or downloaded by NivoVK: the user supplies their own
// Apple-downloaded Game Porting Toolkit 4 DMG, which is mounted read-only and extracted locally.
static BOOL nivoImportGptk4Dmg(NSString *dmgPath, NSString * __autoreleasing *outMsg) {
  nivoEnsureDirs();
  NSFileManager *fm = [NSFileManager defaultManager];
  if (![fm fileExistsAtPath:dmgPath]) {
    if (outMsg) *outMsg = @"Selected DMG file does not exist.";
    return NO;
  }
  NSString *tag = [NSString stringWithFormat:@"%d", (int)getpid()];
  NSString *mnt1 = [NSString stringWithFormat:@"/tmp/nivovk-gptk4-%@", tag];
  NSString *mnt2 = [NSString stringWithFormat:@"/tmp/nivovk-gptk4-eval-%@", tag];
  BOOL mounted1 = NO, mounted2 = NO;
  [fm removeItemAtPath:mnt1 error:nil];
  [fm removeItemAtPath:mnt2 error:nil];

  int rc = nivoRunTask(@"/usr/bin/hdiutil", @[@"attach", @"-readonly", @"-nobrowse", @"-mountpoint", mnt1, dmgPath], nil, nil);
  if (rc != 0) {
    if (outMsg) *outMsg = @"Could not mount DMG (expected Apple Game Porting Toolkit 4 DMG).";
    return NO;
  }
  mounted1 = YES;

  NSString *evalRoot = mnt1;
  if (![fm fileExistsAtPath:[evalRoot stringByAppendingPathComponent:@"redist/lib/external"]]) {
    // Outer GPTK 4 DMG wraps an inner "Evaluation environment for Windows games*.dmg"
    NSArray<NSString *> *items = [fm contentsOfDirectoryAtPath:mnt1 error:nil];
    NSString *innerDmg = nil;
    for (NSString *it in items) {
      if ([[it.pathExtension lowercaseString] isEqualToString:@"dmg"] &&
          [[it lowercaseString] containsString:@"evaluation"]) {
        innerDmg = [mnt1 stringByAppendingPathComponent:it];
        break;
      }
    }
    if (innerDmg) {
      if (nivoRunTask(@"/usr/bin/hdiutil", @[@"attach", @"-readonly", @"-nobrowse", @"-mountpoint", mnt2, innerDmg], nil, nil) == 0) {
        mounted2 = YES;
        evalRoot = mnt2;
      }
    }
  }

  NSString *extSrc = [evalRoot stringByAppendingPathComponent:@"redist/lib/external"];
  NSString *winSrc = [evalRoot stringByAppendingPathComponent:@"redist/lib/wine/aarch64-windows"];
  NSString *unxSrc = [evalRoot stringByAppendingPathComponent:@"redist/lib/wine/aarch64-unix"];
  BOOL hasCA = [fm fileExistsAtPath:[extSrc stringByAppendingPathComponent:@"CrossArchitecture.framework/CrossArchitecture"]] &&
               [fm fileExistsAtPath:[winSrc stringByAppendingPathComponent:@"libcrossarchitecture.dll"]] &&
               [fm fileExistsAtPath:[unxSrc stringByAppendingPathComponent:@"libcrossarchitecture.so"]];
  BOOL hasDM = [fm fileExistsAtPath:[extSrc stringByAppendingPathComponent:@"D3DMetal.framework/D3DMetal"]] &&
               [fm fileExistsAtPath:[extSrc stringByAppendingPathComponent:@"libd3dshared.dylib"]] &&
               [fm fileExistsAtPath:[winSrc stringByAppendingPathComponent:@"d3d12.dll"]];

  BOOL ok = NO;
  if (!hasCA && !hasDM) {
    if (outMsg) *outMsg = @"No ARM64EC CrossArchitecture or D3DMetal 4 libraries found in this DMG (requires GPTK 4.0 beta 4+).";
  } else {
    NSString *stage = [nivoSupportDir() stringByAppendingPathComponent:[NSString stringWithFormat:@"gptk4-stage-%@", tag]];
    [fm removeItemAtPath:stage error:nil];
    NSString *extDst = [stage stringByAppendingPathComponent:@"external"];
    NSString *caDst = [stage stringByAppendingPathComponent:@"crossarch"];
    NSString *dmWin = [stage stringByAppendingPathComponent:@"d3dmetal/aarch64-windows"];
    NSString *dmUnx = [stage stringByAppendingPathComponent:@"d3dmetal/aarch64-unix"];
    [fm createDirectoryAtPath:extDst withIntermediateDirectories:YES attributes:nil error:nil];
    [fm createDirectoryAtPath:caDst withIntermediateDirectories:YES attributes:nil error:nil];
    [fm createDirectoryAtPath:dmWin withIntermediateDirectories:YES attributes:nil error:nil];
    [fm createDirectoryAtPath:dmUnx withIntermediateDirectories:YES attributes:nil error:nil];

    ok = (nivoRunTask(@"/usr/bin/ditto", @[extSrc, extDst], nil, nil) == 0);
    if (ok && hasCA) {
      ok = [fm copyItemAtPath:[winSrc stringByAppendingPathComponent:@"libcrossarchitecture.dll"]
                       toPath:[caDst stringByAppendingPathComponent:@"libcrossarchitecture.dll"] error:nil] &&
           [fm copyItemAtPath:[unxSrc stringByAppendingPathComponent:@"libcrossarchitecture.so"]
                       toPath:[caDst stringByAppendingPathComponent:@"libcrossarchitecture.so"] error:nil];
    }
    if (ok && hasDM) {
      for (NSString *dll in @[@"d3d10.dll", @"d3d11.dll", @"d3d12.dll", @"d3d12core.dll", @"dxgi.dll",
                              @"nvapi64.dll", @"nvngx-on-metalfx.dll"]) {
        NSString *s = [winSrc stringByAppendingPathComponent:dll];
        if ([fm fileExistsAtPath:s])
          [fm copyItemAtPath:s toPath:[dmWin stringByAppendingPathComponent:dll] error:nil];
      }
      for (NSString *mod in @[@"d3d10", @"d3d11", @"d3d12", @"d3d12core", @"dxgi", @"nvapi64", @"nvngx-on-metalfx"]) {
        NSString *lnk = [dmUnx stringByAppendingPathComponent:[mod stringByAppendingString:@".so"]];
        [fm createSymbolicLinkAtPath:lnk withDestinationPath:@"../../external/libd3dshared.dylib" error:nil];
      }
    }
    if (ok) {
      NSDictionary *meta = @{
        @"source_dmg": dmgPath.lastPathComponent,
        @"has_crossarch": @(hasCA),
        @"has_d3dmetal": @(hasDM),
        @"imported_at": @((long long)[[NSDate date] timeIntervalSince1970]),
      };
      NSData *md = [NSJSONSerialization dataWithJSONObject:meta options:NSJSONWritingPrettyPrinted error:nil];
      [md writeToFile:[stage stringByAppendingPathComponent:@"gptk4_meta.json"] atomically:YES];
      NSString *dest = nivoGptk4Dir();
      [fm removeItemAtPath:dest error:nil];
      ok = [fm moveItemAtPath:stage toPath:dest error:nil];
    }
    [fm removeItemAtPath:stage error:nil];
    if (outMsg) {
      *outMsg = ok
        ? [NSString stringWithFormat:@"Imported GPTK 4 (%@%@) ✓",
           hasCA ? @"CrossArchitecture" : @"",
           (hasCA && hasDM) ? @" + D3DMetal 4" : (hasDM ? @"D3DMetal 4" : @"")]
        : @"Failed to extract GPTK 4 libraries.";
    }
  }

  if (mounted2) nivoRunTask(@"/usr/bin/hdiutil", @[@"detach", mnt2], nil, nil);
  if (mounted1) nivoRunTask(@"/usr/bin/hdiutil", @[@"detach", mnt1], nil, nil);
  return ok;
}

static void nivoSyncCpuEmuInPrefix(NSString *wine, BOOL useCrossArch) {
  NSFileManager *fm = [NSFileManager defaultManager];
  NSString *wineDir = nivoInstalledWineDir();
  if (!wine || ![fm fileExistsAtPath:[nivoPrefixDir() stringByAppendingPathComponent:@"system.reg"]]) return;

  BOOL caAvail = nivoHasGptk4CrossArch();
  BOOL wantCA = useCrossArch && caAvail;
  if (wantCA) {
    NSString *extDir = [wineDir stringByAppendingPathComponent:@"lib/external"];
    [fm createDirectoryAtPath:extDir withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *fwDst = [extDir stringByAppendingPathComponent:@"CrossArchitecture.framework"];
    NSString *fwSrc = [nivoGptk4Dir() stringByAppendingPathComponent:@"external/CrossArchitecture.framework"];
    if (![fm fileExistsAtPath:fwDst]) [fm createSymbolicLinkAtPath:fwDst withDestinationPath:fwSrc error:nil];

    NSString *dllDst = [wineDir stringByAppendingPathComponent:@"lib/wine/aarch64-windows/libcrossarchitecture.dll"];
    NSString *dllSrc = [nivoGptk4Dir() stringByAppendingPathComponent:@"crossarch/libcrossarchitecture.dll"];
    if (![fm fileExistsAtPath:dllDst]) [fm createSymbolicLinkAtPath:dllDst withDestinationPath:dllSrc error:nil];

    // Copy libcrossarchitecture.so as a real file (not a symlink) so dyld resolves its
    // @loader_path/../../external rpath against wine/lib/external/CrossArchitecture.framework.
    NSString *soDst = [wineDir stringByAppendingPathComponent:@"lib/wine/aarch64-unix/libcrossarchitecture.so"];
    NSString *soSrc = [nivoGptk4Dir() stringByAppendingPathComponent:@"crossarch/libcrossarchitecture.so"];
    NSDictionary *soAttr = [fm attributesOfItemAtPath:soDst error:nil];
    if (!soAttr || [soAttr[NSFileType] isEqualToString:NSFileTypeSymbolicLink]) {
      [fm removeItemAtPath:soDst error:nil];
      [fm copyItemAtPath:soSrc toPath:soDst error:nil];
    }

    // Existing prefixes don't auto-populate newly added DLLs into system32 without wineboot -u.
    NSString *sys32Dll = [nivoPrefixDir() stringByAppendingPathComponent:@"drive_c/windows/system32/libcrossarchitecture.dll"];
    if (![fm fileExistsAtPath:sys32Dll]) [fm copyItemAtPath:dllSrc toPath:sys32Dll error:nil];
  }

  NSString *wantDll = wantCA ? @"libcrossarchitecture.dll" : @"libarm64ecfex.dll";
  NSString *stampPath = [nivoPrefixDir() stringByAppendingPathComponent:@".nivovk-cpu-emu"];
  NSString *prev = [NSString stringWithContentsOfFile:stampPath encoding:NSUTF8StringEncoding error:nil];
  if ([prev isEqualToString:wantDll]) return;
  if (nivoRunWine(wine, @[@"reg", @"add", @"HKLM\\Software\\Microsoft\\Wow64\\amd64",
                          @"/ve", @"/t", @"REG_SZ", @"/d", wantDll, @"/f"]) == 0) {
    [wantDll writeToFile:stampPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
  }
}

// On macOS, Wine's winebus drops clean SDL controllers in favour of raw macOS IOHID hidraw
// ("ignoring non-hidraw device"), which inverts the left stick Y-axis and shifts RB/LB on
// Bluetooth Xbox Series X / PlayStation controllers. Disabling hidraw once per prefix keeps
// Wine on the properly mapped SDL GameController -> XInput path.
static void nivoSyncControllerFixInPrefix(NSString *wine) {
  NSFileManager *fm = [NSFileManager defaultManager];
  if (!wine || ![fm fileExistsAtPath:[nivoPrefixDir() stringByAppendingPathComponent:@"system.reg"]]) return;
  NSString *stampPath = [nivoPrefixDir() stringByAppendingPathComponent:@".nivovk-hidraw-fix"];
  if ([fm fileExistsAtPath:stampPath]) return;
  int r1 = nivoRunWine(wine, @[@"reg", @"add", @"HKLM\\System\\CurrentControlSet\\Services\\winebus",
                               @"/v", @"DisableHidraw", @"/t", @"REG_DWORD", @"/d", @"1", @"/f"]);
  int r2 = nivoRunWine(wine, @[@"reg", @"add", @"HKLM\\System\\CurrentControlSet\\Services\\winebus",
                               @"/v", @"Enable SDL", @"/t", @"REG_DWORD", @"/d", @"1", @"/f"]);
  if (r1 == 0 && r2 == 0) {
    [@"1" writeToFile:stampPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
  }
}

static NSString *nivoFindD3dmMakoLib(void) {
  NSString *selfDir = [[[[NSBundle mainBundle] executablePath] stringByResolvingSymlinksInPath] stringByDeletingLastPathComponent];
  NSFileManager *fm = [NSFileManager defaultManager];
  for (NSString *p in @[
    [[selfDir stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"share/nivovk/lib/libnivovk_d3dm_mako.dylib"],
    [[selfDir stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"lib/libnivovk_d3dm_mako.dylib"],
    [selfDir stringByAppendingPathComponent:@"libnivovk_d3dm_mako.dylib"],
  ]) {
    if ([fm fileExistsAtPath:p]) return p;
  }
  return nil;
}

// Replace the plain dxgi.so symlink inside gptk4/d3dmetal/aarch64-unix/ with a tiny local
// re-exporting wrapper so D3DMetal 4 games can opt-in load libnivovk_d3dm_mako.dylib
// when MESA_KK_MAKO_FG=1 (zero Apple binaries modified or shipped; works across GPTK updates).
static void nivoEnsureD3dmDxgiWrapper(void) {
  NSFileManager *fm = [NSFileManager defaultManager];
  NSString *gptk4 = nivoGptk4Dir();
  NSString *shared = [gptk4 stringByAppendingPathComponent:@"external/libd3dshared.dylib"];
  NSString *dxgiSo = [gptk4 stringByAppendingPathComponent:@"d3dmetal/aarch64-unix/dxgi.so"];
  NSString *stamp = [gptk4 stringByAppendingPathComponent:@"d3dmetal/aarch64-unix/.dxgi-wrap-v3"];
  if (![fm fileExistsAtPath:shared]) return;

  // Expose Apple's nvngx-on-metalfx.dll as builtin nvngx.dll / _nvngx.dll inside d3dmetal/ so
  // D3DM_ENABLE_METALFX=1 unlocks NVIDIA DLSS -> MetalFX (and our FSR 4 hook) in DX12 games.
  NSString *nvngxSrc = [gptk4 stringByAppendingPathComponent:@"d3dmetal/aarch64-windows/nvngx-on-metalfx.dll"];
  if ([fm fileExistsAtPath:nvngxSrc]) {
    for (NSString *n in @[@"nvngx.dll", @"_nvngx.dll"]) {
      NSString *dst = [gptk4 stringByAppendingPathComponent:[@"d3dmetal/aarch64-windows/" stringByAppendingString:n]];
      if (![fm fileExistsAtPath:dst])
        [fm createSymbolicLinkAtPath:dst withDestinationPath:@"nvngx-on-metalfx.dll" error:nil];
    }
    for (NSString *n in @[@"nvngx.so", @"_nvngx.so"]) {
      NSString *dst = [gptk4 stringByAppendingPathComponent:[@"d3dmetal/aarch64-unix/" stringByAppendingString:n]];
      if (![fm fileExistsAtPath:dst])
        [fm createSymbolicLinkAtPath:dst withDestinationPath:@"../../external/libd3dshared.dylib" error:nil];
    }
  }
  NSDictionary *attr = [fm attributesOfItemAtPath:dxgiSo error:nil];
  if (attr && ![attr[NSFileType] isEqualToString:NSFileTypeSymbolicLink] && [fm fileExistsAtPath:stamp]) return;

  NSString *srcPath = [gptk4 stringByAppendingPathComponent:
    [NSString stringWithFormat:@"d3dmetal/aarch64-unix/.dxgi-wrap-%d.c", (int)getpid()]];
  NSString *tmpSo = [dxgiSo stringByAppendingString:@".new"];
  NSString *src =
    @"#include <dlfcn.h>\n#include <stdlib.h>\n#include <string.h>\n"
     "__attribute__((constructor)) static void nivovk_d3dm_wrap_ctor(void) {\n"
     "  const char *m = getenv(\"MESA_KK_MAKO_FG\");\n"
     "  const char *n = getenv(\"MESA_KK_NR_GENERIC\");\n"
     "  const char *f = getenv(\"MESA_KK_FSR4\");\n"
     "  const char *p = getenv(\"NIVOVK_D3DM_MAKO_LIB\");\n"
     "  if (((m && atoi(m) != 0) || (n && atoi(n) != 0) || (f && f[0] && strcmp(f, \"0\") != 0)) && p && p[0])\n"
     "    dlopen(p, RTLD_NOW | RTLD_GLOBAL);\n"
     "}\n";
  if (![src writeToFile:srcPath atomically:YES encoding:NSUTF8StringEncoding error:nil]) return;
  int rc = nivoRunTask(@"/usr/bin/clang", @[
    @"-arch", @"arm64", @"-dynamiclib", @"-O2",
    [NSString stringWithFormat:@"-Wl,-reexport_library,%@", shared],
    @"-Wl,-rpath,@loader_path/../../external",
    @"-install_name", @"@rpath/dxgi.so",
    @"-o", tmpSo, srcPath
  ], nil, nil);
  [fm removeItemAtPath:srcPath error:nil];
  if (rc == 0 && nivoRunTask(@"/usr/bin/codesign", @[@"-f", @"-s", @"-", tmpSo], nil, nil) == 0) {
    [fm removeItemAtPath:dxgiSo error:nil];
    if ([fm moveItemAtPath:tmpSo toPath:dxgiSo error:nil]) {
      [@"2" writeToFile:stamp atomically:YES encoding:NSUTF8StringEncoding error:nil];
    }
  } else {
    [fm removeItemAtPath:tmpSo error:nil];
  }
}

// Replace Mach9 DXMT's winemetal.so symlink with a tiny local re-exporting wrapper so
// DX10/11 (DXMT) games can also use libnivovk_d3dm_mako.dylib for MAKO FG / Open NivoANE.
// Guarded by SteamAppId (skips Steam/steamwebhelper) and NIVOVK_DXMT_HOOK (skips Vulkan/KK).
static void nivoEnsureDxmtWrapper(void) {
  NSString *wineDir = nivoInstalledWineDir();
  if (!wineDir) return;
  NSFileManager *fm = [NSFileManager defaultManager];
  NSString *origLib = [wineDir stringByAppendingPathComponent:@"lib/wine/aarch64-unix/winemetal.so"];
  NSString *dxmtDir = [wineDir stringByAppendingPathComponent:@"lib/wine/dxgi/dxmt/aarch64-unix"];
  NSString *wrapSo = [dxmtDir stringByAppendingPathComponent:@"winemetal.so"];
  NSString *stamp = [dxmtDir stringByAppendingPathComponent:@".winemetal-wrap-v1"];
  if (![fm fileExistsAtPath:origLib]) return;
  NSDictionary *attr = [fm attributesOfItemAtPath:wrapSo error:nil];
  if (attr && ![attr[NSFileType] isEqualToString:NSFileTypeSymbolicLink] && [fm fileExistsAtPath:stamp]) return;

  NSString *srcPath = [dxmtDir stringByAppendingPathComponent:
    [NSString stringWithFormat:@".winemetal-wrap-%d.c", (int)getpid()]];
  NSString *tmpSo = [wrapSo stringByAppendingString:@".new"];
  NSString *src =
    @"#include <dlfcn.h>\n#include <stdlib.h>\n"
     "__attribute__((constructor)) static void nivovk_dxmt_wrap_ctor(void) {\n"
     "  const char *app = getenv(\"SteamAppId\");\n"
     "  if (!app || !app[0]) return;\n"
     "  const char *m = getenv(\"MESA_KK_MAKO_FG\");\n"
     "  const char *n = getenv(\"MESA_KK_NR_GENERIC\");\n"
     "  const char *p = getenv(\"NIVOVK_D3DM_MAKO_LIB\");\n"
     "  if (((m && atoi(m) != 0) || (n && atoi(n) != 0)) && p && p[0]) {\n"
     "    setenv(\"NIVOVK_DXMT_HOOK\", \"1\", 1);\n"
     "    dlopen(p, RTLD_NOW | RTLD_GLOBAL);\n"
     "  }\n"
     "}\n";
  if (![src writeToFile:srcPath atomically:YES encoding:NSUTF8StringEncoding error:nil]) return;
  int rc = nivoRunTask(@"/usr/bin/clang", @[
    @"-arch", @"arm64", @"-dynamiclib", @"-O2",
    [NSString stringWithFormat:@"-Wl,-reexport_library,%@", origLib],
    @"-Wl,-rpath,@loader_path/../../../aarch64-unix",
    @"-install_name", @"@rpath/winemetal.so",
    @"-o", tmpSo, srcPath
  ], nil, nil);
  [fm removeItemAtPath:srcPath error:nil];
  if (rc == 0 && nivoRunTask(@"/usr/bin/codesign", @[@"-f", @"-s", @"-", tmpSo], nil, nil) == 0) {
    [fm removeItemAtPath:wrapSo error:nil];
    if ([fm moveItemAtPath:tmpSo toPath:wrapSo error:nil]) {
      [@"1" writeToFile:stamp atomically:YES encoding:NSUTF8StringEncoding error:nil];
    }
  } else {
    [fm removeItemAtPath:tmpSo error:nil];
  }
}

static void nivoSwitchGamePreset(NSString *appid) {
  if (!appid.length) return;
  NSFileManager *fm = [NSFileManager defaultManager];
  NSString *presetsDir = [nivoSupportDir() stringByAppendingPathComponent:@"presets"];
  [fm createDirectoryAtPath:presetsDir withIntermediateDirectories:YES attributes:nil error:nil];
  NSString *activePath = [nivoSupportDir() stringByAppendingPathComponent:@"active_appid"];
  NSString *ctrlPath = nivoCtrlPath();

  NSString *prevApp = [[NSString stringWithContentsOfFile:activePath encoding:NSUTF8StringEncoding error:nil]
                        stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
  if (prevApp.length > 0 && ![prevApp isEqualToString:appid] && [fm fileExistsAtPath:ctrlPath]) {
    NSString *prevDst = [presetsDir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.txt", prevApp]];
    NSData *cur = [NSData dataWithContentsOfFile:ctrlPath];
    if (cur.length > 0) [cur writeToFile:prevDst atomically:YES];
  }

  NSString *nextSrc = [presetsDir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.txt", appid]];
  if ([fm fileExistsAtPath:nextSrc]) {
    NSData *saved = [NSData dataWithContentsOfFile:nextSrc];
    if (saved.length > 0) [saved writeToFile:ctrlPath atomically:YES];
  }
  [appid writeToFile:activePath atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

static pid_t nivoFindSteam(NSDictionary * __autoreleasing *outEnv);
static BOOL nivoShutdownSteam(NSString *wine);

static BOOL nivoQuitWine(NSString * __autoreleasing *outMsg) {
  NSString *wine = nivoFindWine();
  if (!wine) {
    if (outMsg) *outMsg = @"Mach9 Wine not installed.";
    return NO;
  }
  if (nivoFindSteam(NULL) != 0) {
    nivoShutdownSteam(wine);
  }
  NSString *ws = [[wine stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"wineserver"];
  NSMutableDictionary *env = [NSProcessInfo.processInfo.environment mutableCopy];
  env[@"WINEPREFIX"] = nivoPrefixDir();
  nivoRunTask(ws, @[@"-k"], env, nil);
  if (outMsg) *outMsg = @"Steam & Wine stopped cleanly ✓";
  return YES;
}

// Mach9's compatdb supports two dxgi trees: `dxmt` (used by Steam/steamwebhelper and Auto)
// and `wined3d`. Swapping the `wined3d` slot to our imported gptk4/d3dmetal directory lets
// `exe=steam:<appid>;dxgi=wined3d` give ONLY the launched game Apple's D3DMetal 4 while
// keeping Steam.exe and steamwebhelper.exe on Mach9's built-in DXMT.
static void nivoSyncD3dMetalSlot(BOOL useD3dMetal) {
  NSString *wineDir = nivoInstalledWineDir();
  if (!wineDir) return;
  NSFileManager *fm = [NSFileManager defaultManager];
  NSString *dxgiDir = [wineDir stringByAppendingPathComponent:@"lib/wine/dxgi"];
  NSString *slot = [dxgiDir stringByAppendingPathComponent:@"wined3d"];
  NSString *orig = [dxgiDir stringByAppendingPathComponent:@"wined3d.orig"];
  NSDictionary *attr = [fm attributesOfItemAtPath:slot error:nil];
  if (attr && ![attr[NSFileType] isEqualToString:NSFileTypeSymbolicLink] && ![fm fileExistsAtPath:orig]) {
    [fm moveItemAtPath:slot toPath:orig error:nil];
  }
  if (![fm fileExistsAtPath:orig]) return;
  if (useD3dMetal && nivoHasGptk4D3DMetal()) nivoEnsureD3dmDxgiWrapper();
  NSString *target = (useD3dMetal && nivoHasGptk4D3DMetal())
    ? [nivoGptk4Dir() stringByAppendingPathComponent:@"d3dmetal"]
    : orig;
  [fm removeItemAtPath:slot error:nil];
  [fm createSymbolicLinkAtPath:slot withDestinationPath:target error:nil];
}

static BOOL nivoHasMetalToolchain(void) {
  return nivoRunTask(@"/usr/bin/xcrun", @[@"metal", @"--version"], nil, nil) == 0;
}

// The FSR 4 runtime runs `python3` from the game's PATH (/opt/homebrew/bin:/usr/local/bin:/usr/bin).
// /usr/bin/python3 is only a stub that pops up an installer until Apple's developer tools are
// present, so it counts only when xcode-select has a developer directory (and is never run otherwise).
static BOOL nivoHasPython3(void) {
  for (NSString *py in @[@"/opt/homebrew/bin/python3", @"/usr/local/bin/python3", @"/usr/bin/python3"]) {
    if (![[NSFileManager defaultManager] isExecutableFileAtPath:py]) continue;
    if ([py isEqualToString:@"/usr/bin/python3"] &&
        nivoRunTask(@"/usr/bin/xcode-select", @[@"-p"], nil, nil) != 0) return NO;
    return nivoRunTask(py, @[@"-c", @"import sys; sys.exit(sys.version_info < (3, 9))"], nil, nil) == 0;
  }
  return NO;
}

// What FSR 4 still needs on this Mac, as one line per missing tool with how to install it; nil if nothing.
static NSString *nivoFsr4MissingTools(void) {
  NSMutableArray<NSString *> *miss = [NSMutableArray array];
  if (!nivoHasPython3())
    [miss addObject:@"Python 3 missing: it comes with Xcode (or install it from python.org)"];
  if (!nivoHasMetalToolchain())
    [miss addObject:@"Metal Toolchain missing: install Xcode from the App Store, then run xcodebuild -downloadComponent MetalToolchain"];
  return miss.count ? [miss componentsJoinedByString:@"\n"] : nil;
}

// --- Steam Library Scanner (libraryfolders.vdf + appmanifest_*.acf) ---

static NSString *nivoWinePathToPosix(NSString *winPath, NSString *prefix) {
  NSString *p = [winPath stringByReplacingOccurrencesOfString:@"\\\\" withString:@"/"];
  p = [p stringByReplacingOccurrencesOfString:@"\\" withString:@"/"];
  if (p.length >= 2 && [p characterAtIndex:1] == ':') {
    NSString *drive = [[p substringToIndex:1] lowercaseString];
    NSString *rest = [p substringFromIndex:2];
    while ([rest hasPrefix:@"/"]) rest = [rest substringFromIndex:1];
    NSString *dosLink = [prefix stringByAppendingPathComponent:
                         [NSString stringWithFormat:@"dosdevices/%@:", drive]];
    NSString *resolved = [dosLink stringByResolvingSymlinksInPath];
    if (resolved.length > 0 && ![resolved isEqualToString:dosLink]) {
      return [resolved stringByAppendingPathComponent:rest];
    }
    if ([drive isEqualToString:@"z"]) {
      return [@"/" stringByAppendingString:rest];
    } else if ([drive isEqualToString:@"c"]) {
      return [[prefix stringByAppendingPathComponent:@"drive_c"] stringByAppendingPathComponent:rest];
    }
  }
  return p;
}

static NSArray<NSDictionary *> *nivoScanSteamGames(void) {
  NSMutableArray<NSDictionary *> *games = [NSMutableArray array];
  NSString *prefix = nivoPrefixDir();
  NSMutableArray<NSString *> *steamDirs = [NSMutableArray array];
  NSString *primary = [prefix stringByAppendingPathComponent:@"drive_c/Program Files (x86)/Steam/steamapps"];
  [steamDirs addObject:primary];

  // Parse libraryfolders.vdf to discover secondary & external-SSD Steam libraries
  NSString *vdfPath = [primary stringByAppendingPathComponent:@"libraryfolders.vdf"];
  NSString *vdf = [NSString stringWithContentsOfFile:vdfPath encoding:NSUTF8StringEncoding error:nil];
  if (vdf) {
    for (NSString *line in [vdf componentsSeparatedByString:@"\n"]) {
      NSString *tr = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
      if ([tr hasPrefix:@"\"path\""]) {
        NSArray *parts = [tr componentsSeparatedByString:@"\""];
        if (parts.count >= 4) {
          NSString *posix = nivoWinePathToPosix(parts[3], prefix);
          NSString *sa = [posix stringByAppendingPathComponent:@"steamapps"];
          if (![steamDirs containsObject:sa]) [steamDirs addObject:sa];
        }
      }
    }
  }

  NSMutableSet<NSString *> *seen = [NSMutableSet set];
  NSFileManager *fm = [NSFileManager defaultManager];
  for (NSString *dir in steamDirs) {
    NSArray<NSString *> *files = [fm contentsOfDirectoryAtPath:dir error:nil];
    for (NSString *f in files) {
      if (![f hasPrefix:@"appmanifest_"] || ![f hasSuffix:@".acf"]) continue;
      NSString *txt = [NSString stringWithContentsOfFile:[dir stringByAppendingPathComponent:f]
                                                encoding:NSUTF8StringEncoding error:nil];
      if (!txt) continue;
      NSString *appid = nil, *name = nil, *installdir = nil;
      for (NSString *line in [txt componentsSeparatedByString:@"\n"]) {
        NSString *tr = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if ([tr hasPrefix:@"\"appid\""]) {
          NSArray *parts = [tr componentsSeparatedByString:@"\""];
          if (parts.count >= 4) appid = parts[3];
        } else if ([tr hasPrefix:@"\"name\""]) {
          NSArray *parts = [tr componentsSeparatedByString:@"\""];
          if (parts.count >= 4) name = parts[3];
        } else if ([tr hasPrefix:@"\"installdir\""]) {
          NSArray *parts = [tr componentsSeparatedByString:@"\""];
          if (parts.count >= 4) installdir = parts[3];
        }
      }
      if (appid && name && ![seen containsObject:appid]) {
        // Skip Steamworks Common Redistributables
        if ([appid isEqualToString:@"228980"]) continue;
        [seen addObject:appid];
        [games addObject:@{@"appid": appid, @"name": name, @"installdir": installdir ?: @""}];
      }
    }
  }
  [games sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
    return [a[@"name"] localizedCaseInsensitiveCompare:b[@"name"]];
  }];
  return games;
}

// --- Read-Only CrossOver Steam Game Scanner + APFS Clone Importer ---

static NSArray<NSDictionary *> *nivoScanCrossOverGames(void) {
  NSMutableArray<NSDictionary *> *found = [NSMutableArray array];
  NSString *bottlesRoot = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/CrossOver/Bottles"];
  NSFileManager *fm = [NSFileManager defaultManager];
  NSArray<NSString *> *bottles = [fm contentsOfDirectoryAtPath:bottlesRoot error:nil];

  // Existing appids already in NivoVK
  NSMutableSet<NSString *> *existing = [NSMutableSet set];
  for (NSDictionary *g in nivoScanSteamGames()) [existing addObject:g[@"appid"]];

  for (NSString *b in bottles) {
    NSString *sa = [[bottlesRoot stringByAppendingPathComponent:b]
                     stringByAppendingPathComponent:@"drive_c/Program Files (x86)/Steam/steamapps"];
    NSArray<NSString *> *files = [fm contentsOfDirectoryAtPath:sa error:nil];
    for (NSString *f in files) {
      if (![f hasPrefix:@"appmanifest_"] || ![f hasSuffix:@".acf"]) continue;
      NSString *acfPath = [sa stringByAppendingPathComponent:f];
      NSString *txt = [NSString stringWithContentsOfFile:acfPath encoding:NSUTF8StringEncoding error:nil];
      if (!txt) continue;
      NSString *appid = nil, *name = nil, *installdir = nil;
      for (NSString *line in [txt componentsSeparatedByString:@"\n"]) {
        NSString *tr = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        NSArray *parts = [tr componentsSeparatedByString:@"\""];
        if (parts.count < 4) continue;
        if ([tr hasPrefix:@"\"appid\""]) appid = parts[3];
        else if ([tr hasPrefix:@"\"name\""]) name = parts[3];
        else if ([tr hasPrefix:@"\"installdir\""]) installdir = parts[3];
      }
      if (!appid || !name || !installdir) continue;
      if ([appid isEqualToString:@"228980"] || [existing containsObject:appid]) continue;
      // Reject path traversal in untrusted .acf installdir
      if ([installdir containsString:@"/"] || [installdir containsString:@"\\"] ||
          [installdir isEqualToString:@".."] || [installdir isEqualToString:@"."] ||
          [installdir containsString:@".."]) continue;
      NSString *gameDir = [[sa stringByAppendingPathComponent:@"common"] stringByAppendingPathComponent:installdir];
      NSDictionary *attrs = [fm attributesOfItemAtPath:gameDir error:nil];
      if (!attrs || [attrs[NSFileType] isEqualToString:NSFileTypeSymbolicLink]) continue;
      [found addObject:@{
        @"appid": appid,
        @"name": name,
        @"installdir": installdir,
        @"bottle": b,
        @"acf_path": acfPath,
        @"game_dir": gameDir
      }];
    }
  }
  [found sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
    return [a[@"name"] localizedCaseInsensitiveCompare:b[@"name"]];
  }];
  return found;
}

static int nivoClonePathAPFS(NSString *src, NSString *dst) {
  // Returns: 2 = APFS 0-byte clone, 1 = cross-volume copy, 0 = failed
  NSTask *t = [[NSTask alloc] init];
  t.executableURL = [NSURL fileURLWithPath:@"/bin/cp"];
  t.arguments = @[@"-c", @"-R", src, dst];
  t.standardError = [NSPipe pipe];
  if ([t launchAndReturnError:nil]) {
    [t waitUntilExit];
    if (t.terminationStatus == 0) return 2;
  }
  // Remove any partial destination before cross-volume fallback
  [[NSFileManager defaultManager] removeItemAtPath:dst error:nil];
  NSTask *t2 = [[NSTask alloc] init];
  t2.executableURL = [NSURL fileURLWithPath:@"/bin/cp"];
  t2.arguments = @[@"-R", src, dst];
  if ([t2 launchAndReturnError:nil]) {
    [t2 waitUntilExit];
    return t2.terminationStatus == 0 ? 1 : 0;
  }
  return 0;
}

static BOOL nivoImportGameFromCrossOver(NSDictionary *g, NSString * __autoreleasing *outMsg) {
  nivoEnsureDirs();
  NSString *dstSa = [nivoPrefixDir() stringByAppendingPathComponent:@"drive_c/Program Files (x86)/Steam/steamapps"];
  NSString *dstCommon = [dstSa stringByAppendingPathComponent:@"common"];
  NSFileManager *fm = [NSFileManager defaultManager];
  [fm createDirectoryAtPath:dstCommon withIntermediateDirectories:YES attributes:nil error:nil];

  NSString *dstGame = [dstCommon stringByAppendingPathComponent:g[@"installdir"]];
  NSString *dstAcf = [dstSa stringByAppendingPathComponent:[g[@"acf_path"] lastPathComponent]];
  if ([fm fileExistsAtPath:dstGame]) {
    if (outMsg) *outMsg = [NSString stringWithFormat:@"%@ already exists in NivoVK.", g[@"name"]];
    return YES;
  }
  int rc = nivoClonePathAPFS(g[@"game_dir"], dstGame);
  if (rc == 0) {
    if (outMsg) *outMsg = [NSString stringWithFormat:@"Failed to import %@.", g[@"name"]];
    return NO;
  }
  if (nivoClonePathAPFS(g[@"acf_path"], dstAcf) == 0) {
    if (outMsg) *outMsg = @"Imported game folder, but failed to copy appmanifest.";
    return NO;
  }
  if (outMsg) {
    *outMsg = [NSString stringWithFormat:@"%@ %@ (%@). Restart Steam if running.",
               rc == 2 ? @"APFS-cloned" : @"Copied", g[@"name"],
               rc == 2 ? @"0 extra disk space" : @"cross-volume copy"];
  }
  return YES;
}

// --- Launch Steam / Game / Panel ---

static BOOL nivoLaunchPanel(void) {
  // Single-instance check: don't spawn duplicate panels
  NSTask *chk = [[NSTask alloc] init];
  chk.executableURL = [NSURL fileURLWithPath:@"/usr/bin/pgrep"];
  chk.arguments = @[@"-x", @"nivovk-panel"];
  chk.standardOutput = [NSPipe pipe];
  chk.standardError = [NSPipe pipe];
  if ([chk launchAndReturnError:nil]) {
    [chk waitUntilExit];
    if (chk.terminationStatus == 0) return YES;
  }
  NSString *panelBin = nivoFindTool(@"nivovk-panel");
  if (!panelBin) return NO;
  NSTask *t = [[NSTask alloc] init];
  t.executableURL = [NSURL fileURLWithPath:panelBin];
  NSMutableDictionary *env = [NSProcessInfo.processInfo.environment mutableCopy];
  env[@"NIVOVK_HOME"] = nivoSupportDir();
  env[@"MESA_KK_NR_CTRL"] = nivoCtrlPath();
  env[@"NIVOVK_LUTS_DIR"] = nivoLutsDir();
  NSString *makoHost = nivoMakoHostPath();
  if (makoHost) env[@"NIVOVK_MAKO_HOST"] = makoHost;
  t.environment = env;
  return [t launchAndReturnError:nil];
}

static void nivoSetRetinaMode(NSString *wine, BOOL enabled) {
  NSTask *t = [[NSTask alloc] init];
  t.executableURL = [NSURL fileURLWithPath:wine];
  t.arguments = @[@"reg", @"add", @"HKCU\\Software\\Wine\\Mac Driver",
                  @"/v", @"RetinaMode", @"/t", @"REG_SZ", @"/d", enabled ? @"y" : @"n",
                  @"/f", @"/reg:64"];
  NSMutableDictionary *env = [NSProcessInfo.processInfo.environment mutableCopy];
  env[@"WINEPREFIX"] = nivoPrefixDir();
  t.environment = env;
  t.standardOutput = [NSPipe pipe];
  t.standardError = [NSPipe pipe];
  if ([t launchAndReturnError:nil]) [t waitUntilExit];
}

static void nivoInitPrefixIfNeeded(NSString *wine) {
  NSString *sysReg = [nivoPrefixDir() stringByAppendingPathComponent:@"system.reg"];
  if ([[NSFileManager defaultManager] fileExistsAtPath:sysReg]) return;
  NSTask *boot = [[NSTask alloc] init];
  boot.executableURL = [NSURL fileURLWithPath:wine];
  boot.arguments = @[@"wineboot", @"--init"];
  NSMutableDictionary *env = [NSProcessInfo.processInfo.environment mutableCopy];
  env[@"WINEPREFIX"] = nivoPrefixDir();
  env[@"WINEDEBUG"] = @"-all";
  boot.environment = env;
  boot.standardOutput = [NSPipe pipe];
  boot.standardError = [NSPipe pipe];
  if ([boot launchAndReturnError:nil]) [boot waitUntilExit];
}

static BOOL nivoInstallSteamInPrefix(NSString * __autoreleasing *outErr) {
  nivoEnsureDirs();
  NSString *wine = nivoFindWine();
  if (!wine) {
    if (outErr) *outErr = @"Mach9 Wine not found.";
    return NO;
  }
  nivoInitPrefixIfNeeded(wine);
  nivoSyncControllerFixInPrefix(wine);
  NSString *installer = [nivoSupportDir() stringByAppendingPathComponent:@"SteamSetup.exe"];
  NSString *part = [installer stringByAppendingString:@".part"];
  if (![[NSFileManager defaultManager] fileExistsAtPath:installer] || !nivoCheckPEDll(installer, NULL)) {
    [[NSFileManager defaultManager] removeItemAtPath:part error:nil];
    NSTask *dl = [[NSTask alloc] init];
    dl.executableURL = [NSURL fileURLWithPath:@"/usr/bin/curl"];
    dl.arguments = @[@"-fsSL", @"-o", part,
                     @"https://cdn.fastly.steamstatic.com/client/installer/SteamSetup.exe"];
    NSError *err = nil;
    if (![dl launchAndReturnError:&err]) {
      if (outErr) *outErr = err.localizedDescription;
      return NO;
    }
    [dl waitUntilExit];
    if (dl.terminationStatus != 0 || !nivoCheckPEDll(part, NULL)) {
      [[NSFileManager defaultManager] removeItemAtPath:part error:nil];
      if (outErr) *outErr = @"Failed to download valid SteamSetup.exe from Valve CDN.";
      return NO;
    }
    rename(part.UTF8String, installer.UTF8String);
  }
  nivoSetRetinaMode(wine, YES);
  NSTask *t = [[NSTask alloc] init];
  t.executableURL = [NSURL fileURLWithPath:wine];
  t.arguments = @[installer];
  NSMutableDictionary *env = [NSProcessInfo.processInfo.environment mutableCopy];
  env[@"WINEPREFIX"] = nivoPrefixDir();
  t.environment = env;
  NSError *err = nil;
  if (![t launchAndReturnError:&err]) {
    if (outErr) *outErr = err.localizedDescription;
    return NO;
  }
  return YES;
}

// --- Steam process tracking ---
// Wine processes keep the Windows program path in argv[1] and the environment they were started
// with, so the process table says which Steam (and which game) runs in the NivoVK prefix and with
// which settings. Only this user's processes are readable, which is all we need.

// argv[1] and the environment of one of this user's processes; NO if unreadable.
static BOOL nivoProcInfo(pid_t pid, NSString * __autoreleasing *outExe, NSDictionary<NSString *, NSString *> * __autoreleasing *outEnv) {
  int mib[3] = {CTL_KERN, KERN_ARGMAX, 0};
  int argmax = 0;
  size_t sz = sizeof(argmax);
  if (sysctl(mib, 2, &argmax, &sz, NULL, 0) != 0 || argmax <= 0) return NO;
  char *buf = malloc((size_t)argmax);
  if (!buf) return NO;
  int mib2[3] = {CTL_KERN, KERN_PROCARGS2, pid};
  sz = (size_t)argmax;
  if (sysctl(mib2, 3, buf, &sz, NULL, 0) != 0 || sz < sizeof(int)) { free(buf); return NO; }
  // Layout: argc, exec path, NUL padding, argv strings, env strings. Wine shifts its argv in place
  // without the kernel's argc changing, so argc cannot be trusted: scan every string instead. The
  // Windows program is the first "X:\..." string; every KEY=VALUE string is environment.
  char *p = buf + sizeof(int), *end = buf + sz;
  // Only Wine processes count (bin/wine, wine.app/…/wine, wine-preloader): `nivovk __watch-launch`
  // carries the same Steam path and WINEPREFIX but is not Steam.
  size_t plen = strnlen(p, (size_t)(end - p));
  const char *base = p;
  for (size_t j = 0; j < plen; j++) if (p[j] == '/') base = p + j + 1;
  if (strncmp(base, "wine", 4) != 0) { free(buf); return NO; }
  p += plen;                                     // executable path
  NSString *exe = nil;
  NSMutableDictionary *env = [NSMutableDictionary dictionary];
  while (p < end) {
    size_t len = strnlen(p, (size_t)(end - p));
    if (len > 0) {
      NSString *str = [[NSString alloc] initWithBytes:p length:len encoding:NSUTF8StringEncoding];
      if (!exe && len > 3 && isalpha((unsigned char)p[0]) && p[1] == ':' && p[2] == '\\') {
        exe = str;
      } else if (str && (isupper((unsigned char)p[0]) || p[0] == '_')) {
        NSRange eq = [str rangeOfString:@"="];
        if (eq.location != NSNotFound) {
          NSString *k = [str substringToIndex:eq.location];
          if ([k rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:
                 @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_"] invertedSet]].location == NSNotFound
              && !env[k])
            env[k] = [str substringFromIndex:eq.location + 1];
        }
      }
    }
    p += len + 1;
  }
  free(buf);
  if (outExe) *outExe = exe;
  if (outEnv) *outEnv = env;
  return YES;
}

typedef BOOL (^NivoProcMatch)(NSString *exe);

// First process in the NivoVK prefix whose Windows program path matches; its environment in outEnv.
static pid_t nivoFindPrefixProc(NivoProcMatch match, NSDictionary * __autoreleasing *outEnv) {
  int n = proc_listallpids(NULL, 0);
  if (n <= 0) return 0;
  pid_t *pids = calloc((size_t)n + 64, sizeof(pid_t));
  if (!pids) return 0;
  n = proc_listallpids(pids, (int)(((size_t)n + 64) * sizeof(pid_t)));
  NSString *prefix = [nivoPrefixDir() stringByStandardizingPath];
  uid_t me = getuid();
  pid_t found = 0;
  for (int i = 0; i < n && !found; i++) {
    struct proc_bsdshortinfo bi;
    if (proc_pidinfo(pids[i], PROC_PIDT_SHORTBSDINFO, 0, &bi, sizeof(bi)) != sizeof(bi) || bi.pbsi_uid != me) continue;
    NSString *exe = nil;
    NSDictionary *env = nil;
    if (!nivoProcInfo(pids[i], &exe, &env) || !exe) continue;
    NSString *wp = env[@"WINEPREFIX"];
    if (!wp || ![[wp stringByStandardizingPath] isEqualToString:prefix]) continue;
    if (match(exe)) { found = pids[i]; if (outEnv) *outEnv = env; }
  }
  free(pids);
  return found;
}

static pid_t nivoFindSteam(NSDictionary * __autoreleasing *outEnv) {
  return nivoFindPrefixProc(^BOOL(NSString *exe) {
    return [exe.lowercaseString hasSuffix:@"\\steam\\steam.exe"];
  }, outEnv);
}

// Any game started from a Steam library in the prefix (installdir "" = any game).
static pid_t nivoFindGame(NSString *installdir) {
  NSString *want = installdir.length
    ? [[NSString stringWithFormat:@"\\steamapps\\common\\%@\\", installdir] lowercaseString]
    : @"\\steamapps\\common\\";
  return nivoFindPrefixProc(^BOOL(NSString *exe) {
    return [exe.lowercaseString rangeOfString:want].location != NSNotFound;
  }, nil);
}

// The variables NivoVK sets for a game. A running Steam passes its own copy of these to every game it
// starts, so they must match what this launch wants.
static BOOL nivoIsManagedEnvKey(NSString *k) {
  for (NSString *pre in @[@"MESA_KK_", @"FSR4_", @"NVLAYER_", @"NGXSTUB_", @"MTL_HUD_", @"NIVOVK_"])
    if ([k hasPrefix:pre]) return YES;
  return [@[@"VK_DRIVER_FILES", @"VK_LAYER_PATH", @"VK_INSTANCE_LAYERS", @"WINE_COMPATDB",
            @"DXMT_CONFIG", @"WINEDLLOVERRIDES", @"WINEDLLPATH", @"D3DM_MTL4", @"D3DM_ENABLE_METALFX",
            @"NIVOVK_D3DM_MAKO_LIB"] containsObject:k];
}

static NSArray<NSString *> *nivoManagedEnvDiff(NSDictionary *running, NSDictionary *wanted) {
  NSMutableSet<NSString *> *keys = [NSMutableSet set];
  for (NSString *k in running) if (nivoIsManagedEnvKey(k)) [keys addObject:k];
  for (NSString *k in wanted) if (nivoIsManagedEnvKey(k)) [keys addObject:k];
  NSMutableArray *diff = [NSMutableArray array];
  for (NSString *k in keys) {
    NSString *a = running[k], *b = wanted[k];
    if (!(a == b || [a isEqualToString:b])) [diff addObject:k];
  }
  return [diff sortedArrayUsingSelector:@selector(compare:)];
}

// Ask Steam in the prefix to exit and wait for it (up to 60 s).
static BOOL nivoShutdownSteam(NSString *wine) {
  NSMutableDictionary *env = [NSProcessInfo.processInfo.environment mutableCopy];
  env[@"WINEPREFIX"] = nivoPrefixDir();
  env[@"WINEDEBUG"] = @"-all";
  nivoRunTask(wine, @[@"C:\\Program Files (x86)\\Steam\\steam.exe", @"-shutdown"], env, nil);
  for (int i = 0; i < 60; i++) {
    if (!nivoFindSteam(nil)) return YES;
    sleep(1);
  }
  return NO;
}

static NSString *nivoInstallDirFor(NSString *appid);

static BOOL nivoLaunchSteamOrGame(NSString *appid, NSDictionary *profile, NSString * __autoreleasing *outErr) {
  NSString *wine = nivoFindWine();
  NSString *icd = nivoFindKKIcd();
  if (!wine) {
    if (outErr) *outErr = @"Mach9 Wine not found. Run `nivovk setup` first.";
    return NO;
  }
  if (!icd) {
    if (outErr) *outErr = @"KosmicKrisp ICD not found. Reinstall nivovk via Homebrew.";
    return NO;
  }

  NSString *steamExe = [nivoPrefixDir() stringByAppendingPathComponent:@"drive_c/Program Files (x86)/Steam/steam.exe"];
  if (![[NSFileManager defaultManager] fileExistsAtPath:steamExe]) {
    if (appid.length > 0) {
      if (outErr) *outErr = @"Steam is not installed yet — click Install Steam first.";
      return NO;
    }
    return nivoInstallSteamInPrefix(outErr);
  }

  BOOL retina = (profile[@"retina"] == nil) ? YES : [profile[@"retina"] boolValue];
  nivoSetRetinaMode(wine, retina);
  BOOL useCrossArch = [[profile[@"cpu_emu"] ?: @"fex" lowercaseString] isEqualToString:@"crossarch"];
  nivoSyncCpuEmuInPrefix(wine, useCrossArch);
  nivoSyncControllerFixInPrefix(wine);

  NSString *gfx = profile[@"gfx_backend"] ?: @"auto";
  NSString *activeIcd = icd;
  if ([gfx isEqualToString:@"mach9_kk"]) {
    NSString *mach9Icd = nivoFindMach9KKIcd();
    if (mach9Icd) activeIcd = mach9Icd;
  }

  NSMutableDictionary *env = [NSProcessInfo.processInfo.environment mutableCopy];
  env[@"WINEPREFIX"] = nivoPrefixDir();
  env[@"VK_DRIVER_FILES"] = activeIcd;
  [env removeObjectForKey:@"WINE_COMPATDB"];
  [env removeObjectForKey:@"WINEDLLPATH"];
  [env removeObjectForKey:@"D3DM_MTL4"];
  [env removeObjectForKey:@"D3DM_ENABLE_METALFX"];
  BOOL wantD3dMetal = ([gfx isEqualToString:@"d3dmetal"] && nivoHasGptk4D3DMetal() && appid.length > 0);
  nivoSyncD3dMetalSlot(wantD3dMetal);
  if ([gfx isEqualToString:@"auto"] && appid.length > 0) nivoEnsureDxmtWrapper();
  if ([gfx isEqualToString:@"wined3d"] && appid.length > 0) {
    env[@"WINE_COMPATDB"] = [NSString stringWithFormat:@"exe=steam:%@;dxgi=wined3d;d3d9=wined3d", appid];
  } else if (wantD3dMetal) {
    BOOL wantMfx = [profile[@"dlss_hook"] boolValue];
    // D3DMetal.framework is a native macOS framework that reads D3DM_* via Unix getenv(),
    // whereas WINE_COMPATDB's env= only writes to the Windows PEB environment block.
    // Setting D3DM_* in Unix env is safe for Steam/steamwebhelper because they stay on DXMT.
    env[@"D3DM_MTL4"] = @"1";
    if (wantMfx) env[@"D3DM_ENABLE_METALFX"] = @"1";
    env[@"WINE_COMPATDB"] = wantMfx
      ? [NSString stringWithFormat:@"exe=steam:%@;dxgi=wined3d;dll_overrides=nvapi64,nvngx,_nvngx=b", appid]
      : [NSString stringWithFormat:@"exe=steam:%@;dxgi=wined3d;dll_overrides=nvapi64=b", appid];
  }
  env[@"NIVOVK_HOME"] = nivoSupportDir();
  env[@"NIVOVK_LUTS_DIR"] = nivoLutsDir();
  env[@"MESA_KK_NR_CTRL"] = nivoCtrlPath();
  env[@"MESA_KK_FSR4_CTRL"] = nivoCtrlPath();
  env[@"MESA_KK_ANR_CTRL"] = nivoCtrlPath();
  NSString *nrLib = nivoFindNrLib();
  if (nrLib) env[@"MESA_KK_NR_LIB"] = nrLib;
  if (nivoRuntimeDir())
    env[@"NIVOVK_NR_RUNTIME"] = [nivoRuntimeDir() stringByAppendingPathComponent:@"nr"];
  NSString *modelDir = nivoFindModelDir();
  if (modelDir) env[@"MESA_KK_NR_DIR"] = modelDir;
  if (nrLib && modelDir) {
    env[@"MESA_KK_NR_GENERIC"] = @"1";
    env[@"MESA_KK_NR_PAPER_X100"] = @"100";
    NSString *d3dmHook = nivoFindD3dmMakoLib();
    if (d3dmHook) env[@"NIVOVK_D3DM_MAKO_LIB"] = d3dmHook;
  }
  NSString *fsrLib = nivoFindFsr4Lib();
  if (!fsrLib && [nivoLoadFsr4Meta()[@"source"] isEqualToString:@"download"] &&
      [[NSFileManager defaultManager] fileExistsAtPath:nivoFsr4DownloadedRoot()]) {
    NSString *bmsg = nil;
    if (nivoBuildFsr4Lib(nivoFsr4DownloadedRoot(), &bmsg)) fsrLib = nivoFsr4LibPath();
    else fprintf(stderr, "nivovk: %s\n", bmsg.UTF8String);
  }
  if (fsrLib) env[@"MESA_KK_FSR4_LIB"] = fsrLib;

  NSString *hud = profile[@"hud"] ?: @"slim";
  if ([hud isEqualToString:@"slim"]) {
    env[@"MTL_HUD_ENABLED"] = @"1";
    env[@"MTL_HUD_ELEMENTS"] = @"fps";
  } else if ([hud isEqualToString:@"full"]) {
    env[@"MTL_HUD_ENABLED"] = @"1";
  }
  if ([profile[@"hdr_linear"] boolValue]) env[@"MESA_KK_HDR_LINEAR"] = @"1";
  NSString *makoHost = nivoMakoHostPath();
  BOOL makoActive = NO;
  if ([profile[@"mako_fg"] boolValue] && makoHost) {
    if (nivoEnsureMakoAgent(makoHost)) {
      env[@"MESA_KK_MAKO_FG"] = @"1";
      env[@"MESA_KK_MAKO_SERVICE"] = kMakoServiceName;
      if (getenv("NIVOVK_DEBUG")) env[@"MESA_KK_MAKO_LOG"] = @"1";
      env[@"NIVOVK_MAKO_HOST"] = makoHost;
      NSString *d3dmMako = nivoFindD3dmMakoLib();
      if (d3dmMako) env[@"NIVOVK_D3DM_MAKO_LIB"] = d3dmMako;
      makoActive = YES;
    }
  }
  BOOL dlssOn = [profile[@"dlss_hook"] boolValue];
  // Apple D3DMetal's Read Me + DXGIAdapter::nvngxDLLLocation() require BOTH nvngx.dll
  // (renamed from nvngx-on-metalfx.dll) and Apple's nvapi64.dll in drive_c/windows/system32/
  // before switching from AMD Compatibility Mode to NVIDIA and enabling DLSS -> MetalFX.
  // Remove Apple's copies first when switching away so nivoSyncNgxInPrefix can install ours cleanly.
  NSFileManager *d3dmFm = [NSFileManager defaultManager];
  NSString *d3dmWinDir = [nivoGptk4Dir() stringByAppendingPathComponent:@"d3dmetal/aarch64-windows"];
  NSString *sys32Dir = [nivoPrefixDir() stringByAppendingPathComponent:@"drive_c/windows/system32"];
  NSDictionary<NSString *, NSString *> *d3dmNgxFiles = @{
    @"nvngx.dll": [d3dmWinDir stringByAppendingPathComponent:@"nvngx-on-metalfx.dll"],
    @"nvapi64.dll": [d3dmWinDir stringByAppendingPathComponent:@"nvapi64.dll"],
  };
  if (!(wantD3dMetal && dlssOn)) {
    for (NSString *dstName in d3dmNgxFiles) {
      NSString *src = d3dmNgxFiles[dstName];
      NSString *dst = [sys32Dir stringByAppendingPathComponent:dstName];
      NSString *srcSha = [d3dmFm fileExistsAtPath:src] ? nivoSha256File(src) : nil;
      if (srcSha && [srcSha isEqualToString:nivoSha256File(dst)]) {
        [d3dmFm removeItemAtPath:dst error:nil];
      }
    }
  }
  nivoSyncNgxInPrefix(wine, dlssOn && !wantD3dMetal);
  if (wantD3dMetal && dlssOn) {
    for (NSString *dstName in d3dmNgxFiles) {
      NSString *src = d3dmNgxFiles[dstName];
      NSString *dst = [sys32Dir stringByAppendingPathComponent:dstName];
      NSString *srcSha = [d3dmFm fileExistsAtPath:src] ? nivoSha256File(src) : nil;
      if (srcSha && ![srcSha isEqualToString:nivoSha256File(dst)]) {
        [d3dmFm removeItemAtPath:dst error:nil];
        [d3dmFm copyItemAtPath:src toPath:dst error:nil];
      }
    }
  }
  if (dlssOn) {
    env[@"MESA_KK_MFX"] = @"1";
    if (!makoActive) {
      env[@"MESA_KK_MFX_INTERP"] = @"1";
      env[@"MESA_KK_LATE_DRAWABLE"] = @"1";
      env[@"MESA_KK_INTERP_HOLD"] = @"1";
    }
    env[@"MESA_KK_NR"] = @"1";
    env[@"MESA_KK_NR_DS"] = @"1";
    env[@"MESA_KK_NR_PRE_MFX"] = @"0";
    env[@"MESA_KK_NR_PAPER_X100"] = @"100";

    NSString *nvLayer = nivoFindNvLayerDir();
    if (nvLayer && ![gfx isEqualToString:@"d3dmetal"]) {
      env[@"VK_LAYER_PATH"] = nvLayer;
      env[@"VK_INSTANCE_LAYERS"] = @"VK_LAYER_ENSHROUDED_nvidia_id";
      env[@"NVLAYER_NVX"] = @"1";
      env[@"NVLAYER_LUID"] = @"3f4:0";
      env[@"NGXSTUB_MFX"] = @"1";
      env[@"NGXSTUB_RATIO"] = @"0";
      env[@"DXMT_CONFIG"] = @"dxgi.customVendorId=10de;dxgi.customDeviceId=2704;dxgi.customDeviceDesc=NVIDIA GeForce RTX 4080";
      env[@"WINEDLLOVERRIDES"] = @"nvapi64=n";
    }

    NSString *fsrRoot = nivoFindFsr4Root();
    if (fsrRoot && (nivoLoadFsr4Meta() != nil || getenv("FSR4_ROOT") != nil)) {
      env[@"MESA_KK_FSR4"] = @"1";
      env[@"MESA_KK_ANR"] = @"1";
      env[@"FSR4_ROOT"] = fsrRoot;
      env[@"FSR4_VERSION"] = @"4.1.2";
      env[@"FSR4_PROFILE"] = @"int8-lite";
      env[@"FSR4_COMPILE"] = @"1";
      env[@"FSR4_RCAS"] = @"0";
      NSString *anrRt = [fsrRoot stringByAppendingPathComponent:@"build/anr_runtime_v20"];
      if ([[NSFileManager defaultManager] fileExistsAtPath:anrRt]) {
        env[@"FSR4_ANR_RUNTIME"] = anrRt;
      }
    }
  }

  NSMutableArray<NSString *> *args = [NSMutableArray arrayWithObject:@"C:\\Program Files (x86)\\Steam\\steam.exe"];
  if (appid.length > 0) {
    [args addObject:@"-applaunch"];
    [args addObject:appid];
    NSString *extra = [profile[@"extra_args"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (extra.length > 0) {
      for (NSString *tok in [extra componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceCharacterSet]]) {
        if (tok.length > 0) [args addObject:tok];
      }
    }
  }

  // A Steam that is already running hands every game its own environment, not ours. Restart it when
  // its NivoVK settings differ from this launch's (never while a game from the prefix is running).
  NSDictionary *runningEnv = nil;
  BOOL steamRunning = nivoFindSteam(&runningEnv) != 0;
  if (steamRunning) {
    NSArray *diff = nivoManagedEnvDiff(runningEnv, env);
    if (diff.count) {
      if (nivoFindGame(@"")) {
        if (outErr) *outErr = @"A game is still running with other NivoVK settings. Quit it first, then press Play again.";
        return NO;
      }
      fprintf(stderr, "nivovk: restarting Steam to apply this game's settings (%s)\n",
              [[diff componentsJoinedByString:@", "] UTF8String]);
      if (!nivoShutdownSteam(wine)) {
        if (outErr) *outErr = @"Steam did not close. Quit Steam (Steam ▸ Exit), then press Play again.";
        return NO;
      }
      steamRunning = NO;
    }
  }
  if (appid.length > 0) {
    nivoSwitchGamePreset(appid);
    NSString *bePath = [nivoSupportDir() stringByAppendingPathComponent:@"active_backend"];
    [gfx writeToFile:bePath atomically:YES encoding:NSUTF8StringEncoding error:nil];
    nivoLaunchPanel();
  }

  NSTask *t = [[NSTask alloc] init];
  t.executableURL = [NSURL fileURLWithPath:wine];
  t.arguments = args;
  t.environment = env;
  NSError *err = nil;
  if (![t launchAndReturnError:&err]) {
    if (outErr) *outErr = err.localizedDescription;
    return NO;
  }

  // A cold Steam may drop -applaunch while it is still signing in. A small detached helper
  // re-sends it until the game appears (see `nivovk __watch-launch`).
  NSString *installdir = nivoInstallDirFor(appid);
  NSString *selfExe = [[NSBundle mainBundle] executablePath];
  if (appid.length > 0 && !steamRunning && installdir.length && selfExe) {
    NSTask *w = [[NSTask alloc] init];
    w.executableURL = [NSURL fileURLWithPath:selfExe];
    w.arguments = [@[@"__watch-launch", installdir, wine] arrayByAddingObjectsFromArray:args];
    w.environment = env;
    w.standardInput = [NSFileHandle fileHandleWithNullDevice];
    w.standardOutput = [NSFileHandle fileHandleWithNullDevice];
    w.standardError = [NSFileHandle fileHandleWithNullDevice];
    [w launchAndReturnError:nil];
  }
  return YES;
}

static NSString *nivoInstallDirFor(NSString *appid) {
  if (!appid.length) return nil;
  for (NSDictionary *g in nivoScanSteamGames())
    if ([g[@"appid"] isEqualToString:appid]) return g[@"installdir"];
  return nil;
}

// `nivovk __watch-launch <installdir> <wine> <steam.exe args…>`: until the game is running, re-send the
// launch to Steam at 30, 60 and 90 s; stop at once if the game appears or Steam goes away.
static int nivoWatchLaunch(int argc, const char *argv[]) {
  if (argc < 5) return 2;
  NSString *installdir = @(argv[2]);
  NSString *wine = @(argv[3]);
  NSMutableArray *args = [NSMutableArray array];
  for (int i = 4; i < argc; i++) [args addObject:@(argv[i])];
  NSDictionary *env = NSProcessInfo.processInfo.environment;
  int noSteam = 0;
  for (int sec = 1; sec <= 120; sec++) {
    sleep(1);
    if (nivoFindGame(installdir)) return 0;
    if (!nivoFindSteam(nil)) { if (++noSteam >= 15) return 1; continue; }
    noSteam = 0;
    if (sec == 30 || sec == 60 || sec == 90) nivoRunTask(wine, args, env, nil);
  }
  return 1;
}

// --- CLI Doctor ---

static int nivoRunDoctor(void) {
  NSOperatingSystemVersion v = [NSProcessInfo processInfo].operatingSystemVersion;
  char hw[128] = {0}; size_t sz = sizeof(hw);
  sysctlbyname("hw.model", hw, &sz, NULL, 0);

  printf("NivoVK %s — System Doctor\n", kNivoVKVersion.UTF8String);
  printf("  macOS:          %ld.%ld.%ld %s\n", (long)v.majorVersion, (long)v.minorVersion, (long)v.patchVersion,
         v.majorVersion >= 26 ? "(Metal 4 OK)" : "(WARNING: macOS 26+ recommended)");
  printf("  Hardware:       %s\n", hw[0] ? hw : "unknown");
  NSString *icd = nivoFindKKIcd();
  printf("  KosmicKrisp:    %s\n", icd ? icd.UTF8String : "MISSING");
  NSString *wine = nivoFindWine();
  if (wine) {
    NSString *srcTxt = [NSString stringWithContentsOfFile:[nivoInstalledWineDir() stringByAppendingPathComponent:@"NIVOVK-SOURCE.txt"]
                                                 encoding:NSUTF8StringEncoding error:nil];
    NSString *installedTag = srcTxt ? [[srcTxt componentsSeparatedByString:@"\n"] firstObject] : @"custom";
    printf("  Mach9 Wine:     %s (%s%s)\n", wine.UTF8String, installedTag.UTF8String,
           nivoInstalledWineIsCurrent() ? " ✓" :
           [NSString stringWithFormat:@" — update available: %@, run `nivovk setup`", nivoWineTag()].UTF8String);
  } else {
    printf("  Mach9 Wine:     NOT INSTALLED (run `nivovk setup` for %s)\n", nivoWineTag().UTF8String);
  }
  NSString *model = nivoFindModelDir();
  printf("  Open NivoANE:   %s\n", model ? model.UTF8String : "MISSING");
  NSDictionary *fsr = nivoLoadFsr4Meta();
  if (fsr) {
    if ([fsr[@"source"] isEqualToString:@"download"])
      printf("  FSR 4.1.2:      DOWNLOADED (fsr4-native-macos %s), library %s\n", [fsr[@"release"] UTF8String],
             nivoFindFsr4Lib() ? nivoFindFsr4Lib().UTF8String : "NOT BUILT (needs Xcode)");
    else
      printf("  FSR 4.1.2:      IMPORTED (%s v%s)\n",
             [fsr[@"dll_name"] UTF8String], [fsr[@"dll_version"] UTF8String]);
    NSString *missing = nivoFsr4MissingTools();
    for (NSString *line in [missing componentsSeparatedByString:@"\n"])
      printf("                  WARNING: %s\n", line.UTF8String);
  } else {
    printf("  FSR 4.1.2:      not installed (optional — run `nivovk get-fsr4`)\n");
  }
  NSString *makoHost = nivoMakoHostPath();
  if (makoHost) {
    printf("  MAKO FG:        installed (MAKO FG by Eugenio Segala, SHA-256 verified) — %s\n", makoHost.UTF8String);
  } else {
    printf("  MAKO FG:        not installed (optional — run `nivovk get-mako`)\n");
  }
  BOOL hasCA = nivoHasGptk4CrossArch(), hasDM = nivoHasGptk4D3DMetal();
  if (hasCA || hasDM) {
    printf("  GPTK 4 (BYO):   imported (%s%s)\n",
           hasCA ? "CrossArchitecture" : "",
           (hasCA && hasDM) ? " + D3DMetal 4" : (hasDM ? "D3DMetal 4" : ""));
  } else {
    printf("  GPTK 4 (BYO):   not imported (optional — run `nivovk import-gptk4 <dmg>`)\n");
  }
  NSString *osc = nivoFindTool(@"osslsigncode");
  BOOL ngxReady = [[NSFileManager defaultManager] fileExistsAtPath:nivoNgxStampPath()];
  printf("  DLSS stand-in:  %s%s\n", ngxReady ? "installed in prefix (locally signed, NGXPath set)" : "not installed (set on first DLSS-enabled launch)",
         osc ? "" : " — osslsigncode MISSING (brew install osslsigncode)");
  NSArray *games = nivoScanSteamGames();
  printf("  Steam games:    %lu detected\n", (unsigned long)games.count);
  for (NSDictionary *g in games) {
    printf("    - [%s] %s\n", [g[@"appid"] UTF8String], [g[@"name"] UTF8String]);
  }
  return (icd && model) ? 0 : 1;
}

// --- Update Check & 1-Click Homebrew Upgrade ---
// Read-only GitHub Releases API check (zero telemetry, no user data). Respects auto_check_updates
// in config.json (throttled to once per 24h on launch; manual Check Updates always runs live).
static NSString *const kUpdateApiUrl = @"https://api.github.com/repos/nivogli/nivovk/releases/latest";
static NSString *const kUpdateReleasesUrl = @"https://github.com/nivogli/nivovk/releases";

static NSComparisonResult nivoCompareSemver(NSString *a, NSString *b) {
  NSString *sa = [a hasPrefix:@"v"] || [a hasPrefix:@"V"] ? [a substringFromIndex:1] : a;
  NSString *sb = [b hasPrefix:@"v"] || [b hasPrefix:@"V"] ? [b substringFromIndex:1] : b;
  NSArray<NSString *> *pa = [sa componentsSeparatedByString:@"."];
  NSArray<NSString *> *pb = [sb componentsSeparatedByString:@"."];
  NSUInteger n = MAX(pa.count, pb.count);
  for (NSUInteger i = 0; i < n; i++) {
    NSInteger va = (i < pa.count) ? pa[i].integerValue : 0;
    NSInteger vb = (i < pb.count) ? pb[i].integerValue : 0;
    if (va < vb) return NSOrderedAscending;
    if (va > vb) return NSOrderedDescending;
  }
  return NSOrderedSame;
}

static BOOL nivoFetchLatestRelease(NSString * __autoreleasing *outTag,
                                   NSString * __autoreleasing *outUrl,
                                   NSString * __autoreleasing *outErr) {
  NSTask *t = [[NSTask alloc] init];
  t.executableURL = [NSURL fileURLWithPath:@"/usr/bin/curl"];
  t.arguments = @[@"-fsSL", @"--proto", @"=https", @"--proto-redir", @"=https",
                  @"--connect-timeout", @"8", @"--max-time", @"15",
                  @"-H", @"Accept: application/vnd.github+json",
                  @"-H", @"User-Agent: NivoVK",
                  kUpdateApiUrl];
  NSPipe *outP = [NSPipe pipe];
  t.standardOutput = outP;
  t.standardError = [NSFileHandle fileHandleWithNullDevice];
  if (![t launchAndReturnError:nil]) {
    if (outErr) *outErr = @"Could not run curl.";
    return NO;
  }
  NSData *data = [outP.fileHandleForReading readDataToEndOfFile];
  [t waitUntilExit];
  if (t.terminationStatus != 0 || data.length == 0) {
    if (outErr) *outErr = @"Could not reach GitHub Releases.";
    return NO;
  }
  id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
  if (![obj isKindOfClass:[NSDictionary class]]) {
    if (outErr) *outErr = @"Unexpected response from GitHub.";
    return NO;
  }
  NSString *tag = [obj[@"tag_name"] isKindOfClass:[NSString class]] ? obj[@"tag_name"] : nil;
  NSString *url = [obj[@"html_url"] isKindOfClass:[NSString class]] ? obj[@"html_url"] : kUpdateReleasesUrl;
  if (![url hasPrefix:@"https://github.com/nivogli/nivovk/"]) url = kUpdateReleasesUrl;
  if (!tag.length) {
    if (outErr) *outErr = @"No release tag found.";
    return NO;
  }
  if (outTag) *outTag = tag;
  if (outUrl) *outUrl = url;
  return YES;
}

static NSString *nivoFindBrew(void) {
  for (NSString *p in @[@"/opt/homebrew/bin/brew", @"/usr/local/bin/brew"]) {
    if ([[NSFileManager defaultManager] isExecutableFileAtPath:p]) return p;
  }
  return nil;
}

static BOOL nivoRunUpdateNow(BOOL appUpdate, BOOL wineUpdate, NSString * __autoreleasing *outMsg) {
  if (nivoFindGame(@"") != 0) {
    if (outMsg) *outMsg = @"A game is currently running. Quit it first, then update.";
    return NO;
  }
  if (wineUpdate && nivoFindSteam(NULL) != 0) {
    NSString *wine = nivoFindWine();
    if (!wine || !nivoShutdownSteam(wine)) {
      if (outMsg) *outMsg = @"Steam is still running. Quit Steam (Steam ▸ Exit), then update Wine.";
      return NO;
    }
  }
  if (appUpdate) {
    NSString *brew = nivoFindBrew();
    if (!brew) {
      if (outMsg) *outMsg = @"Homebrew not found. Update from GitHub Releases or install via Homebrew.";
      return NO;
    }
    NSMutableDictionary *env = [NSProcessInfo.processInfo.environment mutableCopy];
    env[@"HOMEBREW_NO_AUTO_UPDATE"] = @"1";
    env[@"NONINTERACTIVE"] = @"1";
    if (nivoRunTask(brew, @[@"update"], env, nil) != 0) {
      if (outMsg) *outMsg = @"`brew update` failed. Try running `brew update && brew upgrade nivovk` in Terminal.";
      return NO;
    }
    if (nivoRunTask(brew, @[@"upgrade", @"nivovk"], env, nil) != 0) {
      if (outMsg) *outMsg = @"`brew upgrade nivovk` failed. Try running it in Terminal to see details.";
      return NO;
    }
    // Run the newly installed nivovk's setup in case Mach9 Wine also bumped.
    NSString *newBin = nivoFindTool(@"nivovk");
    if (newBin) nivoRunTask(newBin, @[@"setup"], nil, nil);
    if (outMsg) *outMsg = @"NivoVK updated via Homebrew ✓ — relaunch NivoVK to use the new version.";
    return YES;
  }
  if (wineUpdate) {
    return nivoDownloadWine(outMsg);
  }
  if (outMsg) *outMsg = @"Already up to date.";
  return YES;
}

// --- Lightweight Native Cocoa Launcher Window ---

@interface NivoLauncherApp : NSObject <NSApplicationDelegate, NSTableViewDataSource, NSTableViewDelegate> {
  NSWindow *win;
  NSTableView *tblGames;
  NSArray<NSDictionary *> *games;
  NSMutableDictionary *cfg;
  NSSegmentedControl *segHud, *segRetina, *segHdr, *segDlss, *segMako, *segCpu;
  NSPopUpButton *popGfx;
  NSTextField *tfArgs, *lbFsrStatus, *lbFooter;
  NSButton *btnPlay, *btnSteam, *btnUpdate, *chkAutoUpdate;
  NSString *availReleaseTag, *availReleaseUrl;
  BOOL checkingUpdates;
}
@end

@implementation NivoLauncherApp

- (NSTextField *)label:(NSString *)txt frame:(NSRect)f size:(CGFloat)sz bold:(BOOL)b {
  NSTextField *t = [[NSTextField alloc] initWithFrame:f];
  t.stringValue = txt; t.editable = NO; t.selectable = NO; t.bezeled = NO; t.drawsBackground = NO;
  t.font = b ? [NSFont boldSystemFontOfSize:sz] : [NSFont systemFontOfSize:sz];
  t.textColor = b ? [NSColor colorWithWhite:0.93 alpha:1.0] : [NSColor colorWithWhite:0.75 alpha:1.0];
  return t;
}

- (void)refreshFsrBadge {
  NSDictionary *meta = nivoLoadFsr4Meta();
  BOOL hasMako = (nivoMakoHostPath() != nil);
  BOOL hasGptk = (nivoHasGptk4CrossArch() || nivoHasGptk4D3DMetal());
  NSString *fsrStr = meta
    ? ([meta[@"source"] isEqualToString:@"download"]
         ? @"FSR 4.1.2 ✓"
         : [NSString stringWithFormat:@"FSR 4.1.2 (v%@) ✓", meta[@"dll_version"]])
    : @"FSR 4: Off";
  NSString *makoStr = hasMako ? @"MAKO FG ✓" : @"MAKO FG: Off";
  NSString *gptkStr = hasGptk ? @"GPTK 4 ✓" : @"GPTK 4: Not imported";
  lbFsrStatus.stringValue = [NSString stringWithFormat:@"%@  ·  %@  ·  %@", fsrStr, makoStr, gptkStr];
  lbFsrStatus.textColor = (meta || hasMako || hasGptk)
    ? [NSColor colorWithRed:0.35 green:0.88 blue:0.50 alpha:1.0]
    : [NSColor colorWithWhite:0.62 alpha:1.0];
  if (segMako) segMako.enabled = hasMako;
  if (segCpu) [segCpu setEnabled:nivoHasGptk4CrossArch() forSegment:1];
  if (popGfx && popGfx.numberOfItems > 1) {
    [popGfx itemAtIndex:1].enabled = nivoHasGptk4D3DMetal();
  }
}

- (void)refreshGames {
  btnSteam.title = nivoSteamInstalled() ? @"Launch Steam" : @"Install Steam";
  games = nivoScanSteamGames();
  [tblGames reloadData];
  if (games.count > 0 && tblGames.selectedRow < 0) {
    [tblGames selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
  }
  if (games.count == 0) {
    lbFooter.stringValue = @"No Steam games installed in NivoVK prefix yet — click Launch Steam to install games.";
  }
  [self loadSelectedGameProfile];
}

- (NSString *)selectedAppId {
  NSInteger r = tblGames.selectedRow;
  if (r < 0 || r >= (NSInteger)games.count) return nil;
  return games[r][@"appid"];
}

- (void)loadSelectedGameProfile {
  NSString *appid = [self selectedAppId];
  btnPlay.enabled = (appid != nil);
  if (!appid) return;
  NSMutableDictionary *p = nivoGameProfile(cfg, appid);
  NSString *hud = p[@"hud"] ?: @"slim";
  segHud.selectedSegment = [hud isEqualToString:@"off"] ? 0 : ([hud isEqualToString:@"full"] ? 2 : 1);
  segRetina.selectedSegment = [p[@"retina"] boolValue] ? 1 : 0;
  segHdr.selectedSegment = [p[@"hdr_linear"] boolValue] ? 1 : 0;
  segDlss.selectedSegment = [p[@"dlss_hook"] boolValue] ? 1 : 0;
  segMako.selectedSegment = ([p[@"mako_fg"] boolValue] && nivoMakoHostPath() != nil) ? 1 : 0;
  NSString *gfx = p[@"gfx_backend"] ?: @"auto";
  NSInteger gfxIdx = 0;
  if ([gfx isEqualToString:@"d3dmetal"] && nivoHasGptk4D3DMetal()) gfxIdx = 1;
  else if ([gfx isEqualToString:@"mach9_kk"]) gfxIdx = 2;
  else if ([gfx isEqualToString:@"wined3d"]) gfxIdx = 3;
  [popGfx selectItemAtIndex:gfxIdx];
  BOOL wantCA = [[p[@"cpu_emu"] ?: @"fex" lowercaseString] isEqualToString:@"crossarch"] && nivoHasGptk4CrossArch();
  segCpu.selectedSegment = wantCA ? 1 : 0;
  tfArgs.stringValue = p[@"extra_args"] ?: @"";
  [self syncGfxBackendUiState];
}

- (void)syncGfxBackendUiState {
  NSInteger gfxIdx = popGfx.indexOfSelectedItem;
  BOOL isStockKK = (gfxIdx == 2);
  BOOL isD3dMetal = (gfxIdx == 1);
  // D3DMetal 4 and WineD3D only override DirectX; Vulkan games (and dual-API games in Vulkan mode)
  // still run through NivoVK KosmicKrisp, so keep KK toggles enabled except on Mach9 Stock KK.
  segHdr.enabled = !isStockKK;
  segHdr.toolTip = isStockKK
    ? @"Requires NivoVK KosmicKrisp (not Mach9 Stock KK)"
    : (isD3dMetal ? @"Linear HDR10 swapchain path (applies when game renders with Vulkan)"
                  : @"Linear HDR10 swapchain path in NivoVK KosmicKrisp");
  segMako.enabled = !isStockKK && (nivoMakoHostPath() != nil);
  segMako.toolTip = isStockKK
    ? @"MAKO FG requires NivoVK KosmicKrisp or D3DMetal 4 (not Mach9 Stock KK)"
    : (isD3dMetal ? @"MAKO FG 2×/4× frame generation (works on both D3DMetal 4 DX12/DX11 and Vulkan)"
                  : @"MAKO FG frame generation hook in NivoVK KosmicKrisp");
  segDlss.enabled = !isStockKK;
  segDlss.toolTip = isD3dMetal
    ? @"Enables Apple D3DMetal 4 MetalFX for DX12 (D3DM_ENABLE_METALFX=1) and MetalFX/FSR4 for Vulkan"
    : (!isStockKK ? @"Routes DLSS calls to MetalFX / FSR 4.1.2 in NivoVK KosmicKrisp"
                  : @"Not supported on Mach9 Stock KK");
}

- (void)onOptionChanged:(id)sender {
  (void)sender;
  NSString *appid = [self selectedAppId];
  if (!appid) return;
  NSMutableDictionary *p = nivoGameProfile(cfg, appid);
  p[@"hud"] = segHud.selectedSegment == 0 ? @"off" : (segHud.selectedSegment == 2 ? @"full" : @"slim");
  p[@"retina"] = @(segRetina.selectedSegment == 1);
  p[@"hdr_linear"] = @(segHdr.selectedSegment == 1);
  p[@"dlss_hook"] = @(segDlss.selectedSegment == 1);
  p[@"mako_fg"] = @(segMako.selectedSegment == 1);
  NSInteger gfxIdx = popGfx.indexOfSelectedItem;
  p[@"gfx_backend"] = gfxIdx == 1 ? @"d3dmetal" : (gfxIdx == 2 ? @"mach9_kk" : (gfxIdx == 3 ? @"wined3d" : @"auto"));
  p[@"cpu_emu"] = segCpu.selectedSegment == 1 ? @"crossarch" : @"fex";
  p[@"extra_args"] = tfArgs.stringValue ?: @"";
  nivoSaveConfig(cfg);
  [self syncGfxBackendUiState];
}

- (void)onLaunchSteam:(id)sender {
  (void)sender;
  NSString *err = nil;
  if (!nivoLaunchSteamOrGame(nil, @{@"hud": @"off"}, &err)) {
    lbFooter.stringValue = err ?: @"Failed to launch Steam.";
  } else {
    lbFooter.stringValue = @"Launching Steam in NivoVK prefix…";
  }
}

- (void)onOpenPanel:(id)sender {
  (void)sender;
  if (!nivoLaunchPanel()) {
    lbFooter.stringValue = @"nivovk-panel binary not found.";
  }
}

- (void)onQuitWine:(id)sender {
  (void)sender;
  lbFooter.stringValue = @"Stopping Steam & Wine…";
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSString *msg = nil;
    nivoQuitWine(&msg);
    dispatch_async(dispatch_get_main_queue(), ^{
      self->lbFooter.stringValue = msg ?: @"Stopped.";
    });
  });
}

- (void)onGetMako:(id)sender {
  (void)sender;
  NSAlert *al = [[NSAlert alloc] init];
  al.messageText = @"Download MAKO FG (by Eugenio Segala)";
  al.informativeText = @"Downloads the unmodified Apple Silicon MAKO FG runtime (~1.9 MB) directly from Eugenio Segala's pinned Hugging Face commit (verified by SHA-256).\n\nNot covered by NivoVK's Apache-2.0 licence: weights/shaders are CC BY-NC 4.0 (creativecommons.org/licenses/by-nc/4.0) and the runtime is non-commercial use only (huggingface.co/eugeniosegala/MAKO-FG#licence-and-terms).";
  [al addButtonWithTitle:@"Download"];
  [al addButtonWithTitle:@"Cancel"];
  if ([al runModal] != NSAlertFirstButtonReturn) return;

  lbFooter.stringValue = @"Downloading MAKO FG runtime…";
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSString *msg = nil;
    BOOL ok = nivoDownloadMako(&msg);
    dispatch_async(dispatch_get_main_queue(), ^{
      self->lbFooter.stringValue = msg ?: (ok ? @"MAKO FG installed." : @"MAKO FG download failed.");
      [self refreshFsrBadge];
      [self loadSelectedGameProfile];
    });
  });
}

- (void)onGfxInfo:(id)sender {
  (void)sender;
  NSAlert *al = [[NSAlert alloc] init];
  al.messageText = @"Graphics Backend Options";
  al.informativeText =
    @"Applied per game at launch (restart the game to switch):\n\n"
    @"• Auto (Recommended): Uses NivoVK KosmicKrisp (with D3D12, Open NivoANE & MAKO FG) for Vulkan and DX12 (via vkd3d-proton), DXMT for DX10/11, and mtld3d for DX9.\n\n"
    @"• D3DMetal 4 (GPTK 4): Uses Apple's ARM64EC D3DMetal 4 (Metal 4) for DX12/DX11 games (requires importing your own Apple GPTK 4 DMG via GPTK 4…). Great for heavy UE5 DX12 games.\n\n"
    @"• Mach9 Stock KK: Uses Mach9's bundled KosmicKrisp driver without NivoVK's custom patches (Open NivoANE & MAKO FG off). Useful for troubleshooting or A/B checks.\n\n"
    @"• WineD3D (Compat): Routes DirectX through WineD3D instead of DXMT/mtld3d. Useful fallback for older DX9/10/11 games with rendering glitches.\n\n"
    @"Tip: To switch between Vulkan and DirectX 12 inside a game (such as Path of Exile 2), change the renderer in the game's own Graphics settings or config file.";
  [al addButtonWithTitle:@"OK"];
  [al runModal];
}

- (void)onCpuInfo:(id)sender {
  (void)sender;
  NSAlert *al = [[NSAlert alloc] init];
  al.messageText = @"CPU Translator (ARM64EC)";
  al.informativeText =
    @"Selects the x86-64 → ARM64 CPU translator used inside Mach9 ARM64EC Wine:\n\n"
    @"• FEX (Default): Open-source x86-64 JIT bundled with Mach9 Wine.\n\n"
    @"• CrossArch (BYO GPTK 4): Apple's CrossArchitecture.framework from your own Game Porting Toolkit 4.0 beta 4+ DMG (click GPTK 4… to import). Zero Apple binaries are shipped by NivoVK.";
  [al addButtonWithTitle:@"OK"];
  [al runModal];
}

- (void)onImportGptk4:(id)sender {
  (void)sender;
  NSOpenPanel *op = [NSOpenPanel openPanel];
  op.title = @"Import Apple Game Porting Toolkit 4 DMG";
  op.message = @"Select your legally obtained Game_Porting_Toolkit_4.0_beta_4.dmg (or Evaluation Environment DMG). CrossArchitecture & ARM64EC D3DMetal 4 are extracted locally and never uploaded.";
  op.canChooseFiles = YES;
  op.canChooseDirectories = NO;
  op.allowsMultipleSelection = NO;
  if ([op runModal] == NSModalResponseOK && op.URL) {
    NSString *path = op.URL.path;
    lbFooter.stringValue = @"Importing GPTK 4 libraries from DMG…";
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
      NSString *msg = nil;
      BOOL ok = nivoImportGptk4Dmg(path, &msg);
      dispatch_async(dispatch_get_main_queue(), ^{
        [self refreshFsrBadge];
        [self loadSelectedGameProfile];
        self->lbFooter.stringValue = msg ?: (ok ? @"Imported GPTK 4 ✓" : @"GPTK 4 import failed.");
      });
    });
  }
}

- (void)refreshUpdateButton {
  BOOL hasApp = (availReleaseTag.length > 0 && nivoCompareSemver(availReleaseTag, kNivoVKVersion) == NSOrderedDescending);
  BOOL hasWine = (nivoFindWine() != nil && !nivoInstalledWineIsCurrent());
  if (hasApp) {
    btnUpdate.title = [NSString stringWithFormat:@"Update %@", availReleaseTag];
    btnUpdate.contentTintColor = [NSColor colorWithRed:0.35 green:0.88 blue:0.50 alpha:1.0];
  } else if (hasWine) {
    btnUpdate.title = @"Update Wine";
    btnUpdate.contentTintColor = [NSColor colorWithRed:0.45 green:0.80 blue:0.90 alpha:1.0];
  } else {
    btnUpdate.title = @"Check Updates";
    btnUpdate.contentTintColor = nil;
  }
}

- (void)onToggleAutoUpdate:(id)sender {
  (void)sender;
  cfg[@"auto_check_updates"] = @(chkAutoUpdate.state == NSControlStateValueOn);
  nivoSaveConfig(cfg);
}

- (void)showUpdateDialog {
  BOOL hasApp = (availReleaseTag.length > 0 && nivoCompareSemver(availReleaseTag, kNivoVKVersion) == NSOrderedDescending);
  BOOL hasWine = (nivoFindWine() != nil && !nivoInstalledWineIsCurrent());
  NSAlert *al = [[NSAlert alloc] init];
  if (hasApp) {
    al.messageText = [NSString stringWithFormat:@"NivoVK %@ is available", availReleaseTag];
    al.informativeText = [NSString stringWithFormat:
      @"You are running NivoVK %@.\n\n"
       "Click Update Now to run `brew update && brew upgrade nivovk` (and update Mach9 Wine if needed). "
       "Your Wine prefix, Steam games, saves, settings, FSR 4, MAKO FG and LUTs stay untouched.",
      kNivoVKVersion];
  } else if (hasWine) {
    al.messageText = [NSString stringWithFormat:@"Mach9 Wine %@ is available", nivoWineTag()];
    al.informativeText = [NSString stringWithFormat:
      @"Your macOS version supports Mach9 Wine %@ (newer Wine, FEX, DXMT & vkd3d-proton).\n\n"
       "Click Update Now to download and verify it (SHA-256 pinned). Your prefix and games stay untouched.",
      nivoWineTag()];
  } else {
    return;
  }
  [al addButtonWithTitle:@"Update Now"];
  [al addButtonWithTitle:@"Release Notes"];
  [al addButtonWithTitle:@"Later"];
  NSModalResponse r = [al runModal];
  if (r == NSAlertSecondButtonReturn) {
    NSString *u = availReleaseUrl ?: kUpdateReleasesUrl;
    [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:u]];
    return;
  }
  if (r != NSAlertFirstButtonReturn) return;

  btnUpdate.enabled = NO;
  lbFooter.stringValue = hasApp ? @"Updating NivoVK via Homebrew…" : [NSString stringWithFormat:@"Downloading Mach9 Wine %@…", nivoWineTag()];
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSString *msg = nil;
    BOOL ok = nivoRunUpdateNow(hasApp, hasWine, &msg);
    dispatch_async(dispatch_get_main_queue(), ^{
      self->btnUpdate.enabled = YES;
      self->lbFooter.stringValue = msg ?: (ok ? @"Update complete ✓" : @"Update failed.");
      if (ok && !hasApp) {
        [self refreshUpdateButton];
      }
      if (ok && hasApp) {
        NSAlert *done = [[NSAlert alloc] init];
        done.messageText = @"Update Complete";
        done.informativeText = msg ?: @"NivoVK was updated via Homebrew. Quit and reopen NivoVK to run the new version.";
        [done addButtonWithTitle:@"OK"];
        [done runModal];
      }
    });
  });
}

- (void)runUpdateCheckInteractive:(BOOL)interactive {
  if (checkingUpdates) return;
  checkingUpdates = YES;
  if (interactive) lbFooter.stringValue = @"Checking GitHub Releases for updates…";
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
    NSString *tag = nil, *url = nil, *err = nil;
    BOOL ok = nivoFetchLatestRelease(&tag, &url, &err);
    dispatch_async(dispatch_get_main_queue(), ^{
      self->checkingUpdates = NO;
      if (ok) {
        self->cfg[@"last_update_check"] = @([[NSDate date] timeIntervalSince1970]);
        nivoSaveConfig(self->cfg);
        self->availReleaseTag = tag;
        self->availReleaseUrl = url;
        [self refreshUpdateButton];
        BOOL newer = (nivoCompareSemver(tag, kNivoVKVersion) == NSOrderedDescending);
        BOOL hasWine = (nivoFindWine() != nil && !nivoInstalledWineIsCurrent());
        if (newer) {
          self->lbFooter.stringValue = [NSString stringWithFormat:@"Update available: %@ (current %@) — click Update.", tag, kNivoVKVersion];
          if (interactive) [self showUpdateDialog];
        } else if (hasWine) {
          self->lbFooter.stringValue = [NSString stringWithFormat:@"Mach9 Wine %@ available — click Update Wine.", nivoWineTag()];
          if (interactive) [self showUpdateDialog];
        } else if (interactive) {
          self->lbFooter.stringValue = [NSString stringWithFormat:@"NivoVK %@ is up to date ✓", kNivoVKVersion];
        }
      } else if (interactive) {
        self->lbFooter.stringValue = err ?: @"Update check failed.";
      }
    });
  });
}

- (void)onCheckUpdates:(id)sender {
  (void)sender;
  BOOL hasApp = (availReleaseTag.length > 0 && nivoCompareSemver(availReleaseTag, kNivoVKVersion) == NSOrderedDescending);
  BOOL hasWine = (nivoFindWine() != nil && !nivoInstalledWineIsCurrent());
  if (hasApp || hasWine) {
    [self showUpdateDialog];
  } else {
    [self runUpdateCheckInteractive:YES];
  }
}

- (void)onOpenSupport:(id)sender {
  (void)sender;
  [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:@"https://ko-fi.com/nivogli"]];
}

- (void)onPlayGame:(id)sender {
  (void)sender;
  NSString *appid = [self selectedAppId];
  if (!appid) return;
  [self onOptionChanged:nil];
  NSDictionary *p = nivoGameProfile(cfg, appid);
  NSString *err = nil;
  if (!nivoLaunchSteamOrGame(appid, p, &err)) {
    lbFooter.stringValue = err ?: @"Launch failed.";
  } else {
    lbFooter.stringValue = [NSString stringWithFormat:@"Launching appid %@ + nivovk-panel…", appid];
  }
}

- (void)onImportGame:(id)sender {
  (void)sender;
  NSArray<NSDictionary *> *cands = nivoScanCrossOverGames();
  if (cands.count == 0) {
    lbFooter.stringValue = @"No new Steam games found in CrossOver bottles.";
    return;
  }
  NSAlert *al = [[NSAlert alloc] init];
  al.messageText = @"Import Game from CrossOver (APFS Clone)";
  al.informativeText = @"Instant copy-on-write clone: takes <1s, uses 0 extra disk space, and never modifies your CrossOver bottle.";
  [al addButtonWithTitle:@"Import"];
  [al addButtonWithTitle:@"Cancel"];

  NSPopUpButton *pop = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0, 0, 320, 26) pullsDown:NO];
  for (NSDictionary *g in cands) {
    [pop addItemWithTitle:[NSString stringWithFormat:@"%@  [%@]", g[@"name"], g[@"bottle"]]];
  }
  al.accessoryView = pop;

  if ([al runModal] == NSAlertFirstButtonReturn) {
    NSInteger idx = pop.indexOfSelectedItem;
    if (idx >= 0 && idx < (NSInteger)cands.count) {
      NSDictionary *chosen = cands[idx];
      lbFooter.stringValue = [NSString stringWithFormat:@"Cloning %@…", chosen[@"name"]];
      dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *msg = nil;
        nivoImportGameFromCrossOver(chosen, &msg);
        dispatch_async(dispatch_get_main_queue(), ^{
          [self refreshGames];
          self->lbFooter.stringValue = msg ?: @"Done.";
        });
      });
    }
  }
}

- (void)onGetFsr4:(id)sender {
  (void)sender;
  NSAlert *a = [[NSAlert alloc] init];
  a.messageText = @"Get FSR 4.1.2";
  a.informativeText = [NSString stringWithFormat:
    @"NivoVK downloads the FSR 4.1.2 runtime and model from the fsr4-native-macos project's GitHub release "
     "(%@, 29 MB) and checks it against a pinned SHA-256 before installing it in "
     "~/Library/Application Support/NivoVK/fsr4.\n\nThe model data is AMD's, as that project ships it; "
     "NivoVK does not host it.\n\nFSR 4 builds its kernels on first use, which needs Python 3 "
     "and Xcode with its Metal Toolchain: install Xcode from the App Store, then run "
     "xcodebuild -downloadComponent MetalToolchain. Xcode includes Python 3.",
     kFsr4ReleaseTag];
  [a addButtonWithTitle:@"Download"];
  [a addButtonWithTitle:@"Cancel"];
  [a addButtonWithTitle:@"Use My Own DLL…"];
  NSModalResponse r = [a runModal];
  if (r == NSAlertThirdButtonReturn) { [self onImportFsr4:sender]; return; }
  if (r != NSAlertFirstButtonReturn) return;
  lbFooter.stringValue = @"Downloading FSR 4.1.2 (29 MB)…";
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSString *msg = nil;
    BOOL ok = nivoDownloadFsr4(&msg);
    NSString *missing = ok ? nivoFsr4MissingTools() : nil;
    dispatch_async(dispatch_get_main_queue(), ^{
      [self refreshFsrBadge];
      self->lbFooter.stringValue = msg ?: (ok ? @"FSR 4.1.2 installed ✓" : @"Download failed.");
      if (missing) {
        NSAlert *m = [[NSAlert alloc] init];
        m.messageText = @"FSR 4 needs a few tools before it can run";
        m.informativeText = [missing stringByAppendingString:
          @"\n\nInstall them, then start the game again. Until then the game uses MetalFX."];
        [m addButtonWithTitle:@"OK"];
        [m runModal];
      }
    });
  });
}

- (void)onImportFsr4:(id)sender {
  (void)sender;
  NSOpenPanel *op = [NSOpenPanel openPanel];
  op.title = @"Import AMD FSR 4.1.2 DLL (amdvkffx64.dll)";
  op.message = @"Select your legally obtained amdvkffx64.dll (FSR 4.1.2, dll-2026-10-07 or newer). Weights are extracted locally and never uploaded.";
  op.canChooseFiles = YES;
  op.canChooseDirectories = NO;
  op.allowsMultipleSelection = NO;
  if ([op runModal] == NSModalResponseOK && op.URL) {
    NSString *path = op.URL.path;
    lbFooter.stringValue = @"Unpacking FSR 4.1.2 weights & shaders locally…";
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
      NSString *msg = nil;
      BOOL ok = nivoImportFsr4Dll(path, &msg);
      dispatch_async(dispatch_get_main_queue(), ^{
        [self refreshFsrBadge];
        self->lbFooter.stringValue = msg ?: (ok ? @"Imported FSR 4.1.2 ✓" : @"Import failed.");
      });
    });
  }
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tv { (void)tv; return (NSInteger)games.count; }

- (NSView *)tableView:(NSTableView *)tv viewForTableColumn:(NSTableColumn *)col row:(NSInteger)row {
  (void)col;
  NSTextField *cell = [tv makeViewWithIdentifier:@"GCell" owner:self];
  if (!cell) {
    cell = [self label:@"" frame:NSMakeRect(0, 0, 260, 20) size:12 bold:NO];
    cell.identifier = @"GCell";
  }
  NSDictionary *g = games[row];
  cell.stringValue = [NSString stringWithFormat:@"%@  (%@)", g[@"name"], g[@"appid"]];
  return cell;
}

- (void)tableViewSelectionDidChange:(NSNotification *)n {
  (void)n;
  [self loadSelectedGameProfile];
}

- (void)applicationDidFinishLaunching:(NSNotification *)n {
  (void)n;
  nivoEnsureDirs();
  cfg = nivoLoadConfig();

  win = [[NSWindow alloc] initWithContentRect:NSMakeRect(220, 220, 560, 546)
                                    styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable)
                                      backing:NSBackingStoreBuffered defer:NO];
  win.title = [NSString stringWithFormat:@"NivoVK %@ — Vulkan on Mac", kNivoVKVersion];
  win.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
  win.backgroundColor = [NSColor colorWithRed:0.11 green:0.11 blue:0.13 alpha:1.0];

  NSString *iconPath = nivoFindAsset(@"nivovk-icon.png");
  NSImage *appIcon = iconPath ? [[NSImage alloc] initWithContentsOfFile:iconPath] : nil;
  if (appIcon) [NSApp setApplicationIconImage:appIcon];

  NSView *v = win.contentView;

  // Brand Header with NivoVK Icon
  if (appIcon) {
    NSImageView *iv = [[NSImageView alloc] initWithFrame:NSMakeRect(16, 500, 34, 34)];
    iv.image = appIcon;
    iv.imageScaling = NSImageScaleProportionallyUpOrDown;
    iv.wantsLayer = YES;
    iv.layer.cornerRadius = 7.0;
    iv.layer.masksToBounds = YES;
    [v addSubview:iv];
  }
  [v addSubview:[self label:@"NivoVK" frame:NSMakeRect(appIcon ? 58 : 16, 514, 120, 20) size:16 bold:YES]];
  NSTextField *sub = [self label:@"Vulkan & DX12 on Apple Silicon · Open NivoANE v1.0"
                           frame:NSMakeRect(appIcon ? 58 : 16, 499, 295, 14) size:10 bold:NO];
  sub.textColor = [NSColor colorWithRed:0.45 green:0.80 blue:0.90 alpha:1.0];
  [v addSubview:sub];

  // Update controls in header (top-right)
  chkAutoUpdate = [NSButton checkboxWithTitle:@"Auto-check" target:self action:@selector(onToggleAutoUpdate:)];
  chkAutoUpdate.frame = NSMakeRect(356, 508, 88, 18);
  chkAutoUpdate.controlSize = NSControlSizeSmall;
  chkAutoUpdate.font = [NSFont systemFontOfSize:10];
  BOOL autoChk = (cfg[@"auto_check_updates"] == nil) ? YES : [cfg[@"auto_check_updates"] boolValue];
  chkAutoUpdate.state = autoChk ? NSControlStateValueOn : NSControlStateValueOff;
  chkAutoUpdate.toolTip = @"Automatically check GitHub Releases for NivoVK updates once per day (read-only, zero telemetry).";
  [v addSubview:chkAutoUpdate];

  btnUpdate = [[NSButton alloc] initWithFrame:NSMakeRect(446, 506, 98, 22)];
  btnUpdate.title = @"Check Updates";
  btnUpdate.bezelStyle = NSBezelStyleRounded;
  btnUpdate.controlSize = NSControlSizeSmall;
  btnUpdate.font = [NSFont systemFontOfSize:10];
  btnUpdate.toolTip = @"Check for NivoVK and Mach9 Wine updates";
  btnUpdate.target = self;
  btnUpdate.action = @selector(onCheckUpdates:);
  [v addSubview:btnUpdate];
  [self refreshUpdateButton];

  // Top action bar
  btnSteam = [[NSButton alloc] initWithFrame:NSMakeRect(16, 462, 96, 28)];
  btnSteam.title = nivoSteamInstalled() ? @"Launch Steam" : @"Install Steam";
  btnSteam.bezelStyle = NSBezelStyleRounded;
  btnSteam.target = self; btnSteam.action = @selector(onLaunchSteam:);
  [v addSubview:btnSteam];

  NSButton *btnPanel = [[NSButton alloc] initWithFrame:NSMakeRect(116, 462, 58, 28)];
  btnPanel.title = @"Panel"; btnPanel.bezelStyle = NSBezelStyleRounded;
  btnPanel.target = self; btnPanel.action = @selector(onOpenPanel:);
  [v addSubview:btnPanel];

  NSButton *btnImpGame = [[NSButton alloc] initWithFrame:NSMakeRect(178, 462, 72, 28)];
  btnImpGame.title = @"Import…"; btnImpGame.bezelStyle = NSBezelStyleRounded;
  btnImpGame.target = self; btnImpGame.action = @selector(onImportGame:);
  [v addSubview:btnImpGame];

  NSButton *btnFsr = [[NSButton alloc] initWithFrame:NSMakeRect(254, 462, 82, 28)];
  btnFsr.title = @"FSR 4…"; btnFsr.bezelStyle = NSBezelStyleRounded;
  btnFsr.target = self; btnFsr.action = @selector(onGetFsr4:);
  [v addSubview:btnFsr];

  NSButton *btnMako = [[NSButton alloc] initWithFrame:NSMakeRect(340, 462, 82, 28)];
  btnMako.title = @"MAKO…"; btnMako.bezelStyle = NSBezelStyleRounded;
  btnMako.toolTip = @"Download MAKO FG by Eugenio Segala (optional macOS runtime)";
  btnMako.target = self; btnMako.action = @selector(onGetMako:);
  [v addSubview:btnMako];

  NSButton *btnGptk = [[NSButton alloc] initWithFrame:NSMakeRect(426, 462, 78, 28)];
  btnGptk.title = @"GPTK 4…"; btnGptk.bezelStyle = NSBezelStyleRounded;
  btnGptk.toolTip = @"Import your own Apple GPTK 4.0 beta 4+ DMG for CrossArchitecture & ARM64EC D3DMetal 4";
  btnGptk.target = self; btnGptk.action = @selector(onImportGptk4:);
  [v addSubview:btnGptk];

  NSButton *btnRef = [[NSButton alloc] initWithFrame:NSMakeRect(508, 462, 36, 28)];
  btnRef.title = @"↻"; btnRef.toolTip = @"Refresh Steam Games"; btnRef.bezelStyle = NSBezelStyleRounded;
  btnRef.target = self; btnRef.action = @selector(refreshGames);
  [v addSubview:btnRef];

  lbFsrStatus = [self label:@"" frame:NSMakeRect(18, 438, 524, 16) size:11 bold:NO];
  [v addSubview:lbFsrStatus];
  [self refreshFsrBadge];

  // Left: Steam Games list
  [v addSubview:[self label:@"Installed Steam Games" frame:NSMakeRect(16, 410, 240, 16) size:11 bold:YES]];
  NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(16, 76, 256, 328)];
  scroll.hasVerticalScroller = YES;
  scroll.borderType = NSBezelBorder;
  tblGames = [[NSTableView alloc] initWithFrame:scroll.bounds];
  NSTableColumn *col = [[NSTableColumn alloc] initWithIdentifier:@"name"];
  col.width = 240;
  [tblGames addTableColumn:col];
  tblGames.headerView = nil;
  tblGames.rowHeight = 24;
  tblGames.dataSource = self;
  tblGames.delegate = self;
  scroll.documentView = tblGames;
  [v addSubview:scroll];

  btnPlay = [[NSButton alloc] initWithFrame:NSMakeRect(16, 38, 178, 30)];
  btnPlay.title = @"▶  Play Game"; btnPlay.bezelStyle = NSBezelStyleRounded;
  btnPlay.keyEquivalent = @"\r";
  btnPlay.target = self; btnPlay.action = @selector(onPlayGame:);
  [v addSubview:btnPlay];

  NSButton *btnQuitWine = [[NSButton alloc] initWithFrame:NSMakeRect(198, 38, 74, 30)];
  btnQuitWine.title = @"Quit Wine"; btnQuitWine.bezelStyle = NSBezelStyleRounded;
  btnQuitWine.controlSize = NSControlSizeSmall;
  btnQuitWine.toolTip = @"Cleanly stop Steam and all Wine processes in the NivoVK prefix";
  btnQuitWine.target = self; btnQuitWine.action = @selector(onQuitWine:);
  [v addSubview:btnQuitWine];

  // Right: Per-game launch options
  CGFloat rx = 290;
  [v addSubview:[self label:@"Launch Options (Selected Game)" frame:NSMakeRect(rx, 410, 254, 16) size:11 bold:YES]];

  [v addSubview:[self label:@"Metal HUD  (Shift+F9 toggles in-game)" frame:NSMakeRect(rx, 380, 254, 16) size:11 bold:NO]];
  segHud = [NSSegmentedControl segmentedControlWithLabels:@[@"Off", @"Slim FPS", @"Full"]
                                             trackingMode:NSSegmentSwitchTrackingSelectOne
                                                   target:self action:@selector(onOptionChanged:)];
  segHud.frame = NSMakeRect(rx, 354, 254, 22); segHud.controlSize = NSControlSizeSmall;
  [v addSubview:segHud];

  [v addSubview:[self label:@"Retina Mode" frame:NSMakeRect(rx, 324, 120, 16) size:11 bold:NO]];
  segRetina = [NSSegmentedControl segmentedControlWithLabels:@[@"Off", @"On"]
                                                trackingMode:NSSegmentSwitchTrackingSelectOne
                                                      target:self action:@selector(onOptionChanged:)];
  segRetina.frame = NSMakeRect(rx + 130, 321, 124, 22); segRetina.controlSize = NSControlSizeSmall;
  [v addSubview:segRetina];

  [v addSubview:[self label:@"HDR Linear (FP16)" frame:NSMakeRect(rx, 290, 125, 16) size:11 bold:NO]];
  segHdr = [NSSegmentedControl segmentedControlWithLabels:@[@"Off", @"On"]
                                             trackingMode:NSSegmentSwitchTrackingSelectOne
                                                   target:self action:@selector(onOptionChanged:)];
  segHdr.frame = NSMakeRect(rx + 130, 287, 124, 22); segHdr.controlSize = NSControlSizeSmall;
  [v addSubview:segHdr];

  [v addSubview:[self label:@"DLSS → MetalFX/FSR4" frame:NSMakeRect(rx, 256, 130, 16) size:11 bold:NO]];
  segDlss = [NSSegmentedControl segmentedControlWithLabels:@[@"Off", @"On"]
                                              trackingMode:NSSegmentSwitchTrackingSelectOne
                                                    target:self action:@selector(onOptionChanged:)];
  segDlss.frame = NSMakeRect(rx + 130, 253, 124, 22); segDlss.controlSize = NSControlSizeSmall;
  [v addSubview:segDlss];

  [v addSubview:[self label:@"MAKO FG (Universal)" frame:NSMakeRect(rx, 224, 130, 16) size:11 bold:NO]];
  segMako = [NSSegmentedControl segmentedControlWithLabels:@[@"Off", @"On"]
                                              trackingMode:NSSegmentSwitchTrackingSelectOne
                                                    target:self action:@selector(onOptionChanged:)];
  segMako.frame = NSMakeRect(rx + 130, 221, 124, 22); segMako.controlSize = NSControlSizeSmall;
  segMako.enabled = (nivoMakoHostPath() != nil);
  segMako.toolTip = @"MAKO FG by Eugenio Segala (WSI present-time 2×/4× frame gen). Click MAKO… to install.";
  [v addSubview:segMako];

  NSString *gfxTip =
    @"Graphics Backend (per-game, applied on launch):\n\n"
    @"• Auto (Recommended): NivoVK KosmicKrisp (with D3D12, Open NivoANE & MAKO FG) for Vulkan & DX12 (via vkd3d-proton), DXMT for DX10/11, mtld3d for DX9.\n\n"
    @"• D3DMetal 4 (GPTK 4): Apple's ARM64EC D3DMetal 4 (Metal 4) for DX12/DX11 games (BYO — import your own GPTK 4 DMG via GPTK 4…).\n\n"
    @"• Mach9 Stock KK: Mach9's bundled KosmicKrisp without NivoVK's custom patches (Open NivoANE & MAKO FG off). Useful for troubleshooting.\n\n"
    @"• WineD3D (Compat): Routes DirectX through WineD3D instead of DXMT/mtld3d for older DX9/10/11 games with glitches.";
  [v addSubview:[self label:@"Graphics Backend" frame:NSMakeRect(rx, 190, 98, 16) size:11 bold:NO]];
  NSButton *btnGfxInfo = [[NSButton alloc] initWithFrame:NSMakeRect(rx + 98, 189, 18, 18)];
  btnGfxInfo.title = @"ⓘ";
  btnGfxInfo.bordered = NO;
  btnGfxInfo.font = [NSFont systemFontOfSize:12];
  btnGfxInfo.contentTintColor = [NSColor colorWithRed:0.45 green:0.80 blue:0.90 alpha:1.0];
  btnGfxInfo.toolTip = gfxTip;
  btnGfxInfo.target = self;
  btnGfxInfo.action = @selector(onGfxInfo:);
  [v addSubview:btnGfxInfo];

  popGfx = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(rx + 120, 186, 134, 22) pullsDown:NO];
  popGfx.controlSize = NSControlSizeSmall;
  popGfx.font = [NSFont systemFontOfSize:11];
  popGfx.autoenablesItems = NO;
  [popGfx addItemsWithTitles:@[@"Auto (Recommended)", @"D3DMetal 4 (GPTK 4)", @"Mach9 Stock KK", @"WineD3D (Compat)"]];
  [popGfx itemAtIndex:1].enabled = nivoHasGptk4D3DMetal();
  popGfx.toolTip = gfxTip;
  popGfx.target = self;
  popGfx.action = @selector(onOptionChanged:);
  [v addSubview:popGfx];

  NSString *cpuTip =
    @"CPU Translator (x86-64 → ARM64EC inside Mach9 Wine):\n\n"
    @"• FEX (Default): Open-source x86-64 JIT bundled with Mach9.\n\n"
    @"• CrossArch (BYO GPTK 4): Apple's CrossArchitecture.framework from your own GPTK 4.0 beta 4+ DMG (click GPTK 4… to import).";
  [v addSubview:[self label:@"CPU Translator" frame:NSMakeRect(rx, 158, 88, 16) size:11 bold:NO]];
  NSButton *btnCpuInfo = [[NSButton alloc] initWithFrame:NSMakeRect(rx + 88, 157, 18, 18)];
  btnCpuInfo.title = @"ⓘ";
  btnCpuInfo.bordered = NO;
  btnCpuInfo.font = [NSFont systemFontOfSize:12];
  btnCpuInfo.contentTintColor = [NSColor colorWithRed:0.45 green:0.80 blue:0.90 alpha:1.0];
  btnCpuInfo.toolTip = cpuTip;
  btnCpuInfo.target = self;
  btnCpuInfo.action = @selector(onCpuInfo:);
  [v addSubview:btnCpuInfo];

  segCpu = [NSSegmentedControl segmentedControlWithLabels:@[@"FEX", @"CrossArch"]
                                             trackingMode:NSSegmentSwitchTrackingSelectOne
                                                   target:self action:@selector(onOptionChanged:)];
  segCpu.frame = NSMakeRect(rx + 130, 155, 124, 22); segCpu.controlSize = NSControlSizeSmall;
  [segCpu setEnabled:nivoHasGptk4CrossArch() forSegment:1];
  segCpu.toolTip = cpuTip;
  [v addSubview:segCpu];

  [v addSubview:[self label:@"Extra Launch Args" frame:NSMakeRect(rx, 128, 150, 16) size:11 bold:NO]];
  tfArgs = [[NSTextField alloc] initWithFrame:NSMakeRect(rx, 102, 254, 22)];
  tfArgs.placeholderString = @"e.g. -vulkan";
  tfArgs.font = [NSFont systemFontOfSize:11];
  tfArgs.target = self; tfArgs.action = @selector(onOptionChanged:);
  [v addSubview:tfArgs];

  NSTextField *note = [self label:@"Model: Open NivoANE v1.0 (CC0 1.0)\nDriver: KosmicKrisp · MAKO FG by Eugenio Segala"
                            frame:NSMakeRect(rx, 58, 254, 34) size:10 bold:NO];
  note.textColor = [NSColor colorWithWhite:0.55 alpha:1.0];
  [v addSubview:note];

  // Footer
  lbFooter = [self label:@"Ready." frame:NSMakeRect(16, 12, 396, 16) size:11 bold:NO];
  lbFooter.textColor = [NSColor colorWithWhite:0.65 alpha:1.0];
  [v addSubview:lbFooter];

  NSButton *btnSupport = [[NSButton alloc] initWithFrame:NSMakeRect(420, 9, 124, 20)];
  btnSupport.title = @"☕ Support (Ko-fi)"; btnSupport.bezelStyle = NSBezelStyleRounded; btnSupport.controlSize = NSControlSizeMini;
  btnSupport.target = self; btnSupport.action = @selector(onOpenSupport:);
  [v addSubview:btnSupport];

  [self refreshGames];
  if (nivoFindWine() != nil && !nivoInstalledWineIsCurrent()) {
    lbFooter.stringValue = [NSString stringWithFormat:@"Mach9 Wine %@ available — click Update Wine.", nivoWineTag()];
  }
  double lastChk = [cfg[@"last_update_check"] doubleValue];
  double now = [[NSDate date] timeIntervalSince1970];
  if (autoChk && (now - lastChk >= 86400.0)) {
    [self runUpdateCheckInteractive:NO];
  }
  [win makeKeyAndOrderFront:nil];
  [NSApp activateIgnoringOtherApps:YES];
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)app {
  (void)app;
  return YES;
}

@end

int main(int argc, const char *argv[]) {
  @autoreleasepool {
    if (argc >= 2) {
      NSString *cmd = @(argv[1]);
      if ([cmd isEqualToString:@"doctor"]) {
        return nivoRunDoctor();
      } else if ([cmd isEqualToString:@"__steam-state"]) {
        NSDictionary *e = nil;
        pid_t sp = nivoFindSteam(&e);
        printf("prefix %s\nsteam %d\ngame %d\n", nivoPrefixDir().UTF8String, sp, nivoFindGame(@""));
        for (NSString *k in [e.allKeys sortedArrayUsingSelector:@selector(compare:)])
          if (nivoIsManagedEnvKey(k)) printf("  %s=%s\n", k.UTF8String, [e[k] UTF8String]);
        return 0;
      } else if ([cmd isEqualToString:@"__watch-launch"]) {
        return nivoWatchLaunch(argc, argv);
      } else if ([cmd isEqualToString:@"setup"]) {
        nivoEnsureDirs();
        if (!nivoInstalledWineIsCurrent()) {
          printf("Downloading Mach9 Wine %s (about 130 MB)…\n", nivoWineTag().UTF8String);
          fflush(stdout);
          NSString *msg = nil;
          BOOL ok = nivoDownloadWine(&msg);
          printf("%s\n", msg.UTF8String);
          if (!ok) return 1;
        }
        nivoCreateSpotlightShortcut();
        printf("NivoVK directories initialized at: %s\n", nivoSupportDir().UTF8String);
        return nivoRunDoctor();
      } else if ([cmd isEqualToString:@"steam"]) {
        NSString *err = nil;
        if (!nivoLaunchSteamOrGame(nil, @{@"hud": @"off"}, &err)) {
          fprintf(stderr, "nivovk steam: %s\n", err ? err.UTF8String : "failed");
          return 1;
        }
        return 0;
      } else if ([cmd isEqualToString:@"play"] && argc >= 3) {
        NSString *appid = @(argv[2]);
        NSMutableDictionary *cfg = nivoLoadConfig();
        NSDictionary *p = nivoGameProfile(cfg, appid);
        NSString *err = nil;
        if (!nivoLaunchSteamOrGame(appid, p, &err)) {
          fprintf(stderr, "nivovk play: %s\n", err ? err.UTF8String : "failed");
          return 1;
        }
        return 0;
      } else if ([cmd isEqualToString:@"build-fsr4"]) {
        if (![[NSFileManager defaultManager] fileExistsAtPath:nivoFsr4DownloadedRoot()]) {
          fprintf(stderr, "nivovk build-fsr4: FSR 4 is not downloaded yet (run `nivovk get-fsr4`)\n");
          return 1;
        }
        NSString *msg = nil;
        BOOL ok = nivoBuildFsr4Lib(nivoFsr4DownloadedRoot(), &msg);
        printf("%s\n", ok ? nivoFsr4LibPath().UTF8String : msg.UTF8String);
        return ok ? 0 : 1;
      } else if ([cmd isEqualToString:@"get-fsr4"]) {
        printf("Downloading FSR 4.1.2 from fsr4-native-macos %s…\n", kFsr4ReleaseTag.UTF8String);
        NSString *msg = nil;
        BOOL ok = nivoDownloadFsr4(&msg);
        printf("%s\n", msg ? msg.UTF8String : (ok ? "OK" : "FAILED"));
        NSString *missing = ok ? nivoFsr4MissingTools() : nil;
        if (missing) printf("Before FSR 4 can run:\n%s\n", missing.UTF8String);
        return ok ? 0 : 1;
      } else if ([cmd isEqualToString:@"get-mako"]) {
        printf("Downloading MAKO FG by Eugenio Segala (commit %.8s)…\n", kMakoReleaseCommit.UTF8String);
        NSString *msg = nil;
        BOOL ok = nivoDownloadMako(&msg);
        printf("%s\n", msg ? msg.UTF8String : (ok ? "OK" : "FAILED"));
        return ok ? 0 : 1;
      } else if ([cmd isEqualToString:@"remove-mako"]) {
        NSString *msg = nil;
        BOOL ok = nivoRemoveMako(&msg);
        printf("%s\n", msg ? msg.UTF8String : (ok ? "OK" : "FAILED"));
        return ok ? 0 : 1;
      } else if ([cmd isEqualToString:@"import-fsr4"] && argc >= 3) {
        NSString *msg = nil;
        BOOL ok = nivoImportFsr4Dll(@(argv[2]), &msg);
        printf("%s\n", msg ? msg.UTF8String : (ok ? "OK" : "FAILED"));
        return ok ? 0 : 1;
      } else if ([cmd isEqualToString:@"import-gptk4"] && argc >= 3) {
        NSString *msg = nil;
        BOOL ok = nivoImportGptk4Dmg(@(argv[2]), &msg);
        printf("%s\n", msg ? msg.UTF8String : (ok ? "OK" : "FAILED"));
        return ok ? 0 : 1;
      } else if ([cmd isEqualToString:@"panel"]) {
        return nivoLaunchPanel() ? 0 : 1;
      } else if ([cmd isEqualToString:@"dlss"] && argc >= 3 &&
                 (!strcmp(argv[2], "on") || !strcmp(argv[2], "off"))) {
        BOOL on = !strcmp(argv[2], "on");
        NSString *wine = nivoFindWine();
        if (!wine) { fprintf(stderr, "nivovk dlss: Mach9 Wine not found. Run `nivovk setup` first.\n"); return 1; }
        nivoSyncNgxInPrefix(wine, on);
        BOOL ready = [[NSFileManager defaultManager] fileExistsAtPath:nivoNgxStampPath()];
        printf("DLSS NGX stand-in: %s\n", ready ? "installed" : "not installed");
        return (ready == on) ? 0 : 1;
      } else if ([cmd isEqualToString:@"check-update"]) {
        NSString *tag = nil, *url = nil, *err = nil;
        if (!nivoFetchLatestRelease(&tag, &url, &err)) {
          fprintf(stderr, "nivovk check-update: %s\n", (err ?: @"failed").UTF8String);
          return 1;
        }
        if (nivoCompareSemver(tag, kNivoVKVersion) == NSOrderedDescending) {
          printf("Update available: %s (installed: %s)\n%s\nRun `brew update && brew upgrade nivovk`\n",
                 tag.UTF8String, kNivoVKVersion.UTF8String, url.UTF8String);
        } else {
          printf("NivoVK %s is up to date (latest: %s)\n", kNivoVKVersion.UTF8String, tag.UTF8String);
        }
        if (nivoFindWine() != nil && !nivoInstalledWineIsCurrent()) {
          printf("Mach9 Wine update available: %s — run `nivovk setup`\n", nivoWineTag().UTF8String);
        }
        return 0;
      } else if ([cmd isEqualToString:@"--version"] || [cmd isEqualToString:@"-v"]) {
        printf("nivovk %s\n", kNivoVKVersion.UTF8String);
        return 0;
      } else if (![cmd isEqualToString:@"ui"]) {
        fprintf(stderr,
                "Usage: nivovk [ui | setup | doctor | check-update | steam | play <appid> | get-fsr4 | build-fsr4 | import-fsr4 <amdvkffx64.dll> | get-mako | remove-mako | panel | dlss <on|off> | --version]\n");
        return 1;
      }
    }

    NSApplication *app = [NSApplication sharedApplication];
    [app setActivationPolicy:NSApplicationActivationPolicyRegular];
    NivoLauncherApp *del = [[NivoLauncherApp alloc] init];
    app.delegate = del;
    [app run];
  }
  return 0;
}
