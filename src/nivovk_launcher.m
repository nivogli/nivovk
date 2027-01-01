// NivoVK — Vulkan on Mac CLI + Lightweight Native Cocoa Launcher
// Copyright 2026 Sercan Firat (Nivogli) · SPDX-License-Identifier: Apache-2.0
//
// CLI:
//   nivovk                     Open native Launcher window
//   nivovk doctor              Check macOS / Metal 4 / KK / Mach9 / Open NivoANE v1.0 / FSR 4
//   nivovk setup               Initialize ~/Library/Application Support/NivoVK directories
//   nivovk steam               Launch Steam in the NivoVK Mach9 prefix
//   nivovk add-game <exe> [name]  Add a game that does not use Steam
//   nivovk play <id>           Launch a game from the list + nivovk-panel
//   nivovk get-fsr4            Download the FSR 4 models (OmniScale release, pinned SHA-256)
//   nivovk report [id]         Print a problem report (about a game) to attach to a GitHub issue
//   nivovk panel               Open nivovk-panel standalone
//   nivovk dlss <on|off>       Install / remove the DLSS NGX stand-in in the prefix (done on play too)

#import <Cocoa/Cocoa.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <CommonCrypto/CommonDigest.h>
#include <dlfcn.h>
#include <objc/message.h>
#include "mako_pin.h"
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <libproc.h>
#include <unistd.h>

#include "store_apps.h"
#include "libraries.h"
#include "steam_options.h"
#include "watch.h"
#include "game_compat.h"
#include "pe_check.h"
#include "storage.h"

static NSString *const kNivoVKVersion = @"0.5.6.1";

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

// FSR 4 models (4.1.1 Full and 4.1.2 Lite, each also with a reduced grid) from the mfxswitch/omniscale release. Downloaded
// on the user's click from the project's own GitHub release, never re-hosted by NivoVK, and accepted only if the file
// matches this pinned SHA-256. libnivovk_fsr4.dylib (src/fsr4/fsr4_connector.m) runs them.
static NSString *const kFsr4ReleaseTag = @"v5.1.3";
static NSString *const kFsr4ReleaseUrl =
  @"https://github.com/mfxswitch/omniscale/releases/download/v5.1.3/OmniScale-v5.1.3.zip";
static NSString *const kFsr4ReleaseSha = @"949eadca3c07e7bc91ca85c28186781626ef7dee24d74d34bde4cd5982a4d98a";
static NSString *const kFsr4ReleaseDir = @"fsr4-mac-v5.1.3";
// What earlier NivoVK versions installed. These keep working, with fsr4/lib/libfsr4_kk.dylib, until the user updates.
static NSString *const kFsr4PrebuiltReleaseDir = @"fsr4-mac-v4.8.3";
static NSString *const kFsr4LegacyReleaseDir = @"fsr4-mac-v4.2-crossover";

// Optional MAKO FG by Eugenio Segala (macOS Apple Silicon runtime, V1.34). Downloaded on the
// user's click directly from Eugenio's pinned Hugging Face commit under the MAKO FG
// non-commercial terms (not covered by Apache-2.0), never bundled by NivoVK, and accepted
// only if both the archive SHA-256 and host binary SHA-256 match these pins.
static NSString *const kMakoReleaseCommit = @"6de4b10a2d43ed7fd05b57137fb0456187038fc3";
static NSString *const kMakoReleaseUrl =
  @"https://huggingface.co/eugeniosegala/MAKO-FG/resolve/6de4b10a2d43ed7fd05b57137fb0456187038fc3/runtime/macos-arm64/MAKO-FG-macos-arm64.zip";
static NSString *const kMakoReleaseSha = @"000ca4eba08624b3a2c6635ca7aefded9e2769367e9b4118d113891610ffb021";
static NSString *const kMakoVersion = @"1.34";

static NSString *nivoMakoDir(void) {
  return [nivoSupportDir() stringByAppendingPathComponent:@"mako-fg"];
}

static NSString *nivoMakoXpcPath(void) {
  return [nivoMakoDir() stringByAppendingPathComponent:@"MAKOFGHost.xpc"];
}

static NSString *nivoMakoHostPath(void) {
  NSString *p = [nivoMakoXpcPath() stringByAppendingPathComponent:@"Contents/MacOS/mako-fg-host"];
  if (![[NSFileManager defaultManager] isExecutableFileAtPath:p])
    return nil;
  NSString *sha = nivoSha256File(p);
  if (![sha isEqualToString:kMakoHostBinSha])
    return nil;
  return p;
}

// A MAKO FG host that is not the pinned one: an older version, or a damaged copy. NivoVK does not run it.
static BOOL nivoMakoUpdateAvailable(void) {
  NSString *p = [nivoMakoXpcPath() stringByAppendingPathComponent:@"Contents/MacOS/mako-fg-host"];
  return [[NSFileManager defaultManager] fileExistsAtPath:p] && !nivoMakoHostPath();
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

// The newest toolkit NivoVK was tested with, as D3DMetal.framework spells it, and the file NivoVK offers of it.
// scripts/package_gptk.sh makes that file and prints both values.
static NSString *const kGptk4Version = @"4.0b4";
static NSString *const kGptk4Sha = @"2d63bac30061282ad99f8a8a66990a00324e3d088a74e0f6d0a45ec1a402b140";
static NSString *const kGptk4Url = @"https://github.com/nivogli/nivovk/releases/download/gptk-4.0b4/nivovk-gptk-4.0b4.tar.xz";

static NSString *nivoGptk4Version(void) {
  NSString *p = [nivoGptk4Dir() stringByAppendingPathComponent:@"external/D3DMetal.framework/Resources/Info.plist"];
  id v = [NSDictionary dictionaryWithContentsOfFile:p][@"CFBundleShortVersionString"];
  return [v isKindOfClass:[NSString class]] ? v : nil;
}

// "4.0b2" < "4.0b4" < "4.0" < "4.0.1". Anything spelled differently counts as not older.
static BOOL nivoGptk4IsOlder(NSString *have, NSString *want) {
  NSString *form = @"^[0-9]+(\\.[0-9]+)*(b[0-9]+)?$";
  for (NSString *v in @[have ?: @"", want ?: @""])
    if ([v rangeOfString:form options:NSRegularExpressionSearch].location == NSNotFound) return NO;
  NSArray<NSString *> *h = [have componentsSeparatedByString:@"b"], *w = [want componentsSeparatedByString:@"b"];
  NSComparisonResult r = [h[0] compare:w[0] options:NSNumericSearch];
  if (r != NSOrderedSame) return r == NSOrderedAscending;
  if (h.count == 1) return NO;             // a final version is never older than its betas
  return w.count == 1 || h[1].integerValue < w[1].integerValue;
}

static BOOL nivoGptk4UpdateAvailable(void) {
  return nivoGptk4IsOlder(nivoGptk4Version(), kGptk4Version);
}

static NSString *nivoGptk4VersionName(NSString *v) {
  return [v stringByReplacingOccurrencesOfString:@"b" withString:@" beta "];
}

static BOOL nivoHasGptk4D3DMetal(void) {
  NSFileManager *fm = [NSFileManager defaultManager];
  NSString *d = nivoGptk4Dir();
  return [fm fileExistsAtPath:[d stringByAppendingPathComponent:@"external/D3DMetal.framework/D3DMetal"]] &&
         [fm fileExistsAtPath:[d stringByAppendingPathComponent:@"external/libd3dshared.dylib"]] &&
         [fm fileExistsAtPath:[d stringByAppendingPathComponent:@"d3dmetal/aarch64-windows/d3d12.dll"]];
}

static NSString *nivoFsr4DownloadedRoot(void) {
  return [nivoFsr4Dir() stringByAppendingPathComponent:kFsr4ReleaseDir];
}

static NSString *nivoFsr4PrebuiltRoot(void) {
  return [nivoFsr4Dir() stringByAppendingPathComponent:kFsr4PrebuiltReleaseDir];
}

static NSString *nivoFsr4LegacyRoot(void) {
  return [nivoFsr4Dir() stringByAppendingPathComponent:kFsr4LegacyReleaseDir];
}

// The four models of OmniScale 5, which libnivovk_fsr4.dylib runs.
static BOOL nivoFsr4IsModelRoot(NSString *root) {
  return root.length && [[NSFileManager defaultManager] fileExistsAtPath:
    [root stringByAppendingPathComponent:@"lite.mfxplugin/Contents/Info.plist"]];
}

// The 4.8 package, with its own library.
static BOOL nivoFsr4IsPrebuiltRoot(NSString *root) {
  return root.length && [[NSFileManager defaultManager] fileExistsAtPath:
    [root stringByAppendingPathComponent:@"build/fsr412_native_2160/fsr411_native_weights.bin"]];
}

static NSString *nivoFsr4MetaPath(void) {
  return [nivoFsr4Dir() stringByAppendingPathComponent:@"fsr4_meta.json"];
}

static NSString *nivoLutsDir(void) {
  return [nivoSupportDir() stringByAppendingPathComponent:@"luts"];
}

typedef BOOL (^NivoProcMatch)(NSString *exe);
static pid_t nivoFindWineProc(NSString *prefix, NivoProcMatch match, NSDictionary * __autoreleasing *outEnv);
static NSString *nivoAddCustomGame(NSMutableDictionary *cfg, NSString *name, NSString *exe);
static NSMutableDictionary *nivoGameProfile(NSMutableDictionary *cfg, NSString *appid);
static NSMutableDictionary *nivoLoadConfig(void);
static NSString *nivoFindWine(void);
static int nivoRunTask(NSString *exe, NSArray<NSString *> *args, NSDictionary *env, NSString *cwd);
static NSString *nivoPrefixDir(void);
#include "bottles.h"
#include "stutter.h"
#include "thermal.h"

static NSString *nivoPrefixDir(void) {
  NSString *override = nivoPrefixEnvOverride();
  if (override) return override;
  return nivoBottleDir(nivoActiveBottle()) ?: nivoMainBottleDir();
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

static void nivoStartWineServer(NSString *wine);
static void nivoAddStoreRules(NSMutableDictionary *env);

static int nivoRunWine(NSString *wine, NSArray<NSString *> *args) {
  nivoStartWineServer(wine);
  NSMutableDictionary *env = [NSProcessInfo.processInfo.environment mutableCopy];
  env[@"WINEPREFIX"] = nivoPrefixDir();
  env[@"WINEDEBUG"] = @"-all";
  nivoAddStoreRules(env);   // ensure services.exe (booted by the first Wine process) inherits mscoree=b for rundll32.exe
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
    nivoFsr4PrebuiltRoot(),
    nivoFsr4LegacyRoot(),
  ];
  for (NSString *p in cands) {
    if ([[NSFileManager defaultManager] fileExistsAtPath:p]) return p;
  }
  return nil;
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

static NSString *nivoShortcutApp(void) { return [NSHomeDirectory() stringByAppendingPathComponent:@"Applications/NivoVK.app"]; }

// Homebrew deletes <prefix>/Cellar/nivovk/<version> at the next upgrade; <prefix>/bin/nivovk stays.
static NSString *nivoStableBinary(NSString *bin) {
  NSRange r = [bin rangeOfString:@"/Cellar/nivovk/"];
  if (r.location == NSNotFound) return bin;
  NSString *link = [[bin substringToIndex:r.location] stringByAppendingString:@"/bin/nivovk"];
  return [NSFileManager.defaultManager isExecutableFileAtPath:link] ? link : bin;
}

// The program a shortcut script starts, or nil.
static NSString *nivoShortcutTarget(NSString *script) {
  NSRange a = [script rangeOfString:@"exec \""];
  NSRange b = [script rangeOfString:@"\" ui"];
  if (a.location == NSNotFound || b.location == NSNotFound || b.location <= NSMaxRange(a)) return nil;
  return [script substringWithRange:NSMakeRange(NSMaxRange(a), b.location - NSMaxRange(a))];
}

static void nivoCreateSpotlightShortcutAt(NSString *appDir) {
  NSString *selfBin = nivoStableBinary([[[NSBundle mainBundle] executablePath] stringByResolvingSymlinksInPath]);
  if (!selfBin.length) return;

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

  NSString *plist = [NSString stringWithFormat:
    @"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
    @"<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n"
    @"<plist version=\"1.0\"><dict>\n"
    @"  <key>CFBundleName</key><string>NivoVK</string>\n"
    @"  <key>CFBundleDisplayName</key><string>NivoVK</string>\n"
    @"  <key>CFBundleIdentifier</key><string>com.nivogli.nivovk.launcher</string>\n"
    @"  <key>CFBundleVersion</key><string>%@</string>\n"
    @"  <key>CFBundleExecutable</key><string>nivovk-launch</string>\n"
    @"  <key>CFBundleIconFile</key><string>NivoVK</string>\n"
    @"  <key>CFBundlePackageType</key><string>APPL</string>\n"
    @"  <key>NSHighResolutionCapable</key><true/>\n"
    @"</dict></plist>\n", kNivoVKVersion];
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

static void nivoCreateSpotlightShortcut(void) { nivoCreateSpotlightShortcutAt(nivoShortcutApp()); }

// Shortcuts made before 0.5 start a version that Homebrew has removed since: point them here again.
static void nivoRepairSpotlightShortcutAt(NSString *appDir) {
  NSString *script = [NSString stringWithContentsOfFile:[appDir stringByAppendingPathComponent:@"Contents/MacOS/nivovk-launch"]
                                               encoding:NSUTF8StringEncoding error:nil];
  NSString *target = nivoShortcutTarget(script ?: @"");
  if (target && ![NSFileManager.defaultManager isExecutableFileAtPath:target]) nivoCreateSpotlightShortcutAt(appDir);
}

static void nivoRepairSpotlightShortcut(void) { nivoRepairSpotlightShortcutAt(nivoShortcutApp()); }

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
  for (NSString *d in @[nivoSupportDir(), nivoFsr4Dir(), nivoLutsDir()]) {
    [fm createDirectoryAtPath:d withIntermediateDirectories:YES attributes:nil error:nil];
  }
  if (nivoPrefixAvailable(nil)) {
    [fm createDirectoryAtPath:nivoPrefixDir() withIntermediateDirectories:YES attributes:nil error:nil];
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

static NSDictionary *nivoLocalGame(NSString *appid);
static BOOL nivoIsStoreApp(NSDictionary *game);

// Ray tracing is slow on most Macs, and games may turn it on by themselves, so only DOOM: The Dark Ages gets it unasked:
// it does not start without. bnet-aris is its Battle.net id, 3017860 its Steam id.
static BOOL nivoNeedsRayTracing(NSString *appid) { return [@[@"bnet-aris", @"3017860"] containsObject:appid ?: @""]; }

static NSMutableDictionary *nivoGameProfile(NSMutableDictionary *cfg, NSString *appid) {
  NSMutableDictionary *games = cfg[@"games"];
  if (![games isKindOfClass:[NSMutableDictionary class]]) {
    games = [NSMutableDictionary dictionary];
    cfg[@"games"] = games;
  }
  NSMutableDictionary *p = games[appid];
  if (![p isKindOfClass:[NSMutableDictionary class]]) {
    BOOL isStore = nivoIsStoreApp(nivoLocalGame(appid));
    p = [@{
      @"hud": @"slim",       // off | slim | full
      @"retina": @(!isStore),
      @"hdr_linear": @YES,
      @"dlss_hook": @(!isStore), // NVIDIA spoof + NGX stand-in (turn off on anti-cheat games)
      @"mako_fg": @(!isStore),   // active automatically when MAKO FG add-on is installed
      @"ray_tracing": @(nivoNeedsRayTracing(appid)),   // NO hides it from the game (gfx_backend auto only)
      @"gfx_backend": @"auto", // auto | d3dmetal | mach9_kk | wined3d
      @"net_log": @NO,            // YES: writes the web addresses a game asks and the answers into its log, without sign-in data
      @"metal3": @NO,             // YES: D3DMetal draws with Metal 3 instead of Metal 4 (gfx_backend d3dmetal only)
      @"shader_compiler": @"air", // air | msl
      @"cpu_emu": @"crossarch",   // crossarch | fex (falls back to fex if GPTK 4 not installed)
      @"mem_guard": @"off",       // off | trim | auto | 6gb | 8gb | 10gb | 12gb | 16gb
      @"spatial_upscale": @"off", // off | metalfx | cas
      @"extra_args": @"",
      @"dll_overrides": @""
    } mutableCopy];
    games[appid] = p;
  }
  if (!p[@"ray_tracing"]) p[@"ray_tracing"] = @(nivoNeedsRayTracing(appid));   // saved before 0.5.1
  return p;
}

// --- PE & SHA-256 checks ---

// --- Mach9 Wine ---
// `nivovk setup` downloads Mach9's own Wine build once from the project's GitHub release into
// <support>/runtime/wine (never re-hosted by NivoVK) and accepts it only if it matches the
// pinned SHA-256.
// - macOS 27+: Mach9 0.8.0 = athei/wine@arm64-patched ba2c1c0c41e (wine-12.0-rc2-99), newer FEX/DXMT/vkd3d-proton, notarized wine.app.
// - macOS 26:  Mach9 0.4.0 = athei/wine@arm64-patched 501796b0ed1 (wine-11.21-54).
static NSString *const kWine26Tag = @"mach9-v0.4.0";
static NSString *const kWine26Url =
  @"https://github.com/athei/mach9/releases/download/v0.4.0/wine-v0.4.0-macos-arm64.tar.xz";
static NSString *const kWine26Sha = @"3b81aac9b93d5652872673b400769ec525f3bc2f1f7e2ec82c9f851d0a0db05d";

static NSString *const kWine27Tag = @"mach9-v0.8.0";
static NSString *const kWine27Url =
  @"https://github.com/athei/mach9/releases/download/v0.8.0/wine-v0.8.0-macos-arm64.tar.xz";
static NSString *const kWine27Sha = @"59ad449a083849a3e08cd6211b73f41812b4a6764be35bd067bdaab1c39b440c";

// Metal 4, which the driver is built on, came with macOS 26.
static BOOL nivoMacOSHasMetal4(void) {
  return NSProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26;
}

static BOOL nivoUseMacOS27Wine(void) {
  return [NSProcessInfo processInfo].operatingSystemVersion.majorVersion >= 27;
}

static int nivoWineMegabytes(void) { return nivoUseMacOS27Wine() ? 115 : 132; }   // size of the download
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

// YES when FSR 4 is installed, but not from the release this NivoVK version pins.
static BOOL nivoFsr4UpdateAvailable(NSDictionary *meta) {
  return meta && ![meta[@"release"] isEqual:kFsr4ReleaseTag];
}

// --- FSR 4 library of installs from NivoVK 0.4.6 and earlier ---
// The 4.8 package came with it. For 4.2 it is built on this Mac from the downloaded sources, which needs Xcode.

static NSString *nivoFsr4LibPath(void) {
  return [[nivoSupportDir() stringByAppendingPathComponent:@"fsr4/lib"] stringByAppendingPathComponent:@"libfsr4_kk.dylib"];
}

static NSString *nivoFindOwnLib(NSString *name);

static NSString *nivoFindFsr4Lib(void) {
  NSFileManager *fm = [NSFileManager defaultManager];
  const char *env = getenv("MESA_KK_FSR4_LIB");
  if (env && env[0] && [fm fileExistsAtPath:@(env)]) return @(env);
  if (nivoFsr4IsModelRoot(nivoFindFsr4Root())) return nivoFindOwnLib(@"libnivovk_fsr4.dylib");
  return [fm fileExistsAtPath:nivoFsr4LibPath()] ? nivoFsr4LibPath() : nil;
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

// Download the pinned OmniScale release and keep only its FSR 4 models, their weights and the licence notices:
// curl (https only) -> SHA-256 check -> extract into a staging folder -> check -> swap into place -> fsr4_meta.json.
#include "drivers.h"

static BOOL nivoDownloadFsr4(NSString * __autoreleasing *outMsg) {
  nivoEnsureDirs();
  NSFileManager *fm = [NSFileManager defaultManager];
  NSString *zip = [nivoFsr4Dir() stringByAppendingPathComponent:@"download.zip.part"];
  NSString *stage = [nivoFsr4Dir() stringByAppendingPathComponent:@"staging"];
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

  // Where each part is in the archive, and what it is called here. Models are stored there under their hash.
  NSString *res = [stage stringByAppendingPathComponent:@"OmniScale.app/Contents/Resources"];
  NSString *fresh = [stage stringByAppendingPathComponent:@"fsr4"];
  NSDictionary<NSString *, NSString *> *parts = @{
    @"lite.mfxplugin": @"MFXSwitch/Upscalers/758050d8a6f87e791aa6378ccaad7d6400b6efaf818616e827598bf1893e0fea.mfxplugin",
    @"lite-rg.mfxplugin": @"MFXSwitch/Upscalers/eed30961c06a98aeb6d94aeabc590b58ac04fcf7d2db0a0cb836544902b816e6.mfxplugin",
    @"full.mfxplugin": @"MFXSwitch/Upscalers/3ae78fe3482485a9a47308a7fb235354429507054b6e87c742ac4c7c308c3de7.mfxplugin",
    @"full-rg.mfxplugin": @"MFXSwitch/Upscalers/a009440a243120ae2feff229c4c8ba38beb3fb2777aee7cbe19c995f2b95c92c.mfxplugin",
    @"weights/initializers.bin": @"SharedWeights/initializers.bin",
    @"weights/initializers-ultraperformance.bin": @"SharedWeights/initializers-ultraperformance.bin",
    @"weights/initializers-lite.bin": @"SharedWeights/initializers-lite.bin",
    @"weights/initializers-lite-ultraperformance.bin": @"SharedWeights/initializers-lite-ultraperformance.bin",
    @"Notices": @"MFXSwitch/Notices",
  };
  NSError *err = nil;
  BOOL ok = rc == 0 && [fm createDirectoryAtPath:[fresh stringByAppendingPathComponent:@"weights"] withIntermediateDirectories:YES
                                      attributes:nil error:&err];
  for (NSString *name in parts)
    ok = ok && [fm moveItemAtPath:[res stringByAppendingPathComponent:parts[name]] toPath:[fresh stringByAppendingPathComponent:name] error:&err];
  NSDirectoryEnumerator *en = [fm enumeratorAtPath:fresh];
  while (ok && [en nextObject])
    if ([en.fileAttributes[NSFileType] isEqualToString:NSFileTypeSymbolicLink]) ok = NO;
  if (!ok || !nivoFsr4IsModelRoot(fresh)) {
    [fm removeItemAtPath:stage error:nil];
    if (outMsg) *outMsg = @"The downloaded archive is not the expected FSR 4 package. Nothing installed.";
    return NO;
  }

  // Swap it in; put the old folder back if that fails.
  NSString *oldDest = [dest stringByAppendingString:@".old"];
  BOOL hadOld = [fm fileExistsAtPath:dest];
  if (hadOld) [fm removeItemAtPath:oldDest error:nil];
  BOOL swapped = !hadOld || [fm moveItemAtPath:dest toPath:oldDest error:&err];
  if (swapped) {
    swapped = [fm moveItemAtPath:fresh toPath:dest error:&err];
    if (!swapped && hadOld) [fm moveItemAtPath:oldDest toPath:dest error:nil];
  }
  [fm removeItemAtPath:stage error:nil];
  if (!swapped) {
    if (outMsg) *outMsg = [NSString stringWithFormat:@"Could not install: %@", err.localizedDescription];
    return NO;
  }
  [fm removeItemAtPath:oldDest error:nil];

  NSDictionary *meta = @{
    @"source": @"download",
    @"dll_name": @"omniscale",
    @"dll_version": @"4.1.2",
    @"release": kFsr4ReleaseTag,
    @"url": kFsr4ReleaseUrl,
    @"sha256": kFsr4ReleaseSha,
    @"root": dest,
    @"prebuilt": @YES,
    @"imported_at": @((long long)[[NSDate date] timeIntervalSince1970]),
    @"target_spec": @"FSR 4.1.1 INT8 (Full) and 4.1.2 INT8 Lite, with and without reduced grid"
  };
  NSData *md = [NSJSONSerialization dataWithJSONObject:meta options:NSJSONWritingPrettyPrinted error:nil];
  if (![md writeToFile:nivoFsr4MetaPath() options:NSDataWritingAtomic error:&err]) {
    if (outMsg) *outMsg = [NSString stringWithFormat:@"Could not finish the install: %@", err.localizedDescription];
    return NO;
  }

  // Earlier downloads are no longer used (about 80 MB each). One with an ANR runtime that the user built stays.
  BOOL kept = NO;
  for (NSString *d in @[kFsr4PrebuiltReleaseDir, @"fsr4-mac-v4.8", kFsr4LegacyReleaseDir]) {
    NSString *old = [nivoFsr4Dir() stringByAppendingPathComponent:d];
    if ([fm fileExistsAtPath:[old stringByAppendingPathComponent:@"build/anr_runtime_v20"]]) kept = YES;
    else [fm removeItemAtPath:old error:nil];
  }
  if (!kept) [fm removeItemAtPath:nivoFsr4LibPath().stringByDeletingLastPathComponent error:nil];
  if (outMsg) *outMsg = [NSString stringWithFormat:@"FSR 4 installed from OmniScale %@ ✓", kFsr4ReleaseTag];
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

// --- Apple's Game Porting Toolkit 4 (CrossArchitecture + ARM64EC D3DMetal 4), optional ---
// Two ways to get it: the download, which is Apple's /redist folder unchanged (scripts/package_gptk.sh) and installs only
// after the user agreed to Apple's licence, or the disk image the user got from Apple.

// `root` holds redist/ and, next to it, Apple's licence files.
static BOOL nivoInstallGptk4From(NSString *root, NSString *source, NSString * __autoreleasing *outMsg) {
  NSFileManager *fm = [NSFileManager defaultManager];
  NSString *extSrc = [root stringByAppendingPathComponent:@"redist/lib/external"];
  NSString *winSrc = [root stringByAppendingPathComponent:@"redist/lib/wine/aarch64-windows"];
  NSString *unxSrc = [root stringByAppendingPathComponent:@"redist/lib/wine/aarch64-unix"];
  BOOL hasCA = [fm fileExistsAtPath:[extSrc stringByAppendingPathComponent:@"CrossArchitecture.framework/CrossArchitecture"]] &&
               [fm fileExistsAtPath:[winSrc stringByAppendingPathComponent:@"libcrossarchitecture.dll"]] &&
               [fm fileExistsAtPath:[unxSrc stringByAppendingPathComponent:@"libcrossarchitecture.so"]];
  BOOL hasDM = [fm fileExistsAtPath:[extSrc stringByAppendingPathComponent:@"D3DMetal.framework/D3DMetal"]] &&
               [fm fileExistsAtPath:[extSrc stringByAppendingPathComponent:@"libd3dshared.dylib"]] &&
               [fm fileExistsAtPath:[winSrc stringByAppendingPathComponent:@"d3d12.dll"]];
  if (!hasCA && !hasDM) {
    if (outMsg) *outMsg = @"No ARM64EC CrossArchitecture or D3DMetal 4 libraries found (requires Game Porting Toolkit 4.0 beta 4 or later).";
    return NO;
  }

  NSString *stage = [nivoSupportDir() stringByAppendingPathComponent:[NSString stringWithFormat:@"gptk4-stage-%d", (int)getpid()]];
  [fm removeItemAtPath:stage error:nil];
  NSString *extDst = [stage stringByAppendingPathComponent:@"external"];
  NSString *caDst = [stage stringByAppendingPathComponent:@"crossarch"];
  NSString *dmWin = [stage stringByAppendingPathComponent:@"d3dmetal/aarch64-windows"];
  NSString *dmUnx = [stage stringByAppendingPathComponent:@"d3dmetal/aarch64-unix"];
  for (NSString *d in @[extDst, caDst, dmWin, dmUnx])
    [fm createDirectoryAtPath:d withIntermediateDirectories:YES attributes:nil error:nil];

  NSError *err = nil;
  BOOL ok = (nivoRunTask(@"/usr/bin/ditto", @[extSrc, extDst], nil, nil) == 0);
  for (NSString *f in @[@"License.rtf", @"Acknowledgements.rtf"]) {   // Apple's notices stay with its files
    NSString *from = [root stringByAppendingPathComponent:f];
    if (ok && [fm fileExistsAtPath:from]) ok = [fm copyItemAtPath:from toPath:[stage stringByAppendingPathComponent:f] error:&err];
  }
  if (ok && hasCA) {
    ok = [fm copyItemAtPath:[winSrc stringByAppendingPathComponent:@"libcrossarchitecture.dll"]
                     toPath:[caDst stringByAppendingPathComponent:@"libcrossarchitecture.dll"] error:&err] &&
         [fm copyItemAtPath:[unxSrc stringByAppendingPathComponent:@"libcrossarchitecture.so"]
                     toPath:[caDst stringByAppendingPathComponent:@"libcrossarchitecture.so"] error:&err];
  }
  if (ok && hasDM) {
    for (NSString *mod in @[@"d3d10", @"d3d11", @"d3d12", @"d3d12core", @"dxgi", @"nvapi64", @"nvngx-on-metalfx"]) {
      NSString *dll = [mod stringByAppendingPathExtension:@"dll"], *from = [winSrc stringByAppendingPathComponent:dll];
      if (ok && [fm fileExistsAtPath:from]) ok = [fm copyItemAtPath:from toPath:[dmWin stringByAppendingPathComponent:dll] error:&err];
      if (ok) ok = [fm createSymbolicLinkAtPath:[dmUnx stringByAppendingPathComponent:[mod stringByAppendingPathExtension:@"so"]]
                            withDestinationPath:@"../../external/libd3dshared.dylib" error:&err];
    }
  }
  if (ok) {
    NSDictionary *meta = @{
      @"source": source,
      @"has_crossarch": @(hasCA),
      @"has_d3dmetal": @(hasDM),
      @"imported_at": @((long long)[[NSDate date] timeIntervalSince1970]),
    };
    NSData *md = [NSJSONSerialization dataWithJSONObject:meta options:NSJSONWritingPrettyPrinted error:nil];
    ok = [md writeToFile:[stage stringByAppendingPathComponent:@"gptk4_meta.json"] options:NSDataWritingAtomic error:&err];
  }
  // Swap it in; put the old folder back if that fails.
  NSString *dest = nivoGptk4Dir(), *old = [dest stringByAppendingString:@".old"];
  BOOL hadOld = ok && [fm fileExistsAtPath:dest];
  if (hadOld) [fm removeItemAtPath:old error:nil];
  if (hadOld) ok = [fm moveItemAtPath:dest toPath:old error:&err];
  if (ok && ![fm moveItemAtPath:stage toPath:dest error:&err]) {
    ok = NO;
    if (hadOld) [fm moveItemAtPath:old toPath:dest error:nil];
  }
  if (ok && hadOld) [fm removeItemAtPath:old error:nil];
  [fm removeItemAtPath:stage error:nil];
  if (outMsg) *outMsg = ok
    ? [NSString stringWithFormat:@"Installed Game Porting Toolkit %@ (%@%@%@) ✓", nivoGptk4VersionName(nivoGptk4Version()) ?: @"4",
       hasCA ? @"CrossArchitecture" : @"", hasCA && hasDM ? @" + " : @"", hasDM ? @"D3DMetal 4" : @""]
    : [NSString stringWithFormat:@"The toolkit's files could not be copied. %@", err.localizedDescription ?: @""];
  return ok;
}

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
  BOOL mounted2 = NO;
  [fm removeItemAtPath:mnt1 error:nil];
  [fm removeItemAtPath:mnt2 error:nil];

  int rc = nivoRunTask(@"/usr/bin/hdiutil", @[@"attach", @"-readonly", @"-nobrowse", @"-mountpoint", mnt1, dmgPath], nil, nil);
  if (rc != 0) {
    if (outMsg) *outMsg = @"Could not mount DMG (expected Apple Game Porting Toolkit 4 DMG).";
    return NO;
  }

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
  BOOL ok = nivoInstallGptk4From(evalRoot, dmgPath.lastPathComponent, outMsg);
  if (mounted2) nivoRunTask(@"/usr/bin/hdiutil", @[@"detach", mnt2], nil, nil);
  nivoRunTask(@"/usr/bin/hdiutil", @[@"detach", mnt1], nil, nil);
  return ok;
}

// Apple's licence, to show before the download. package_gptk.sh checks that it is the one for these files.
static NSString *nivoFindOwnLib(NSString *name);
static NSString *nivoGptk4LicencePath(void) { return nivoFindOwnLib(@"../gptk/License.rtf"); }

// Only call this after the user agreed to Apple's licence. `localFile` nil = download; otherwise a copy of the same file.
static BOOL nivoDownloadGptk4(NSString *localFile, NSString * __autoreleasing *outMsg) {
  nivoEnsureDirs();
  NSFileManager *fm = [NSFileManager defaultManager];
  NSString *work = [nivoSupportDir() stringByAppendingPathComponent:[NSString stringWithFormat:@"gptk4-download-%d", (int)getpid()]];
  NSString *file = [work stringByAppendingPathComponent:@"gptk.tar.xz"], *root = [work stringByAppendingPathComponent:@"files"];
  NSError *err = nil;
  [fm removeItemAtPath:work error:nil];
  BOOL ok = [fm createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:&err];
  if (!ok && outMsg) *outMsg = err.localizedDescription;
  if (ok && localFile) {
    ok = [fm copyItemAtPath:localFile toPath:file error:&err];
    if (!ok && outMsg) *outMsg = err.localizedDescription;
  } else if (ok) {
    int rc = nivoRunTask(@"/usr/bin/curl", @[@"-fsSL", @"--proto", @"=https", @"--proto-redir", @"=https",
                                             @"--connect-timeout", @"15", @"--retry", @"2", @"-o", file, kGptk4Url], nil, nil);
    ok = rc == 0;
    if (!ok && outMsg) *outMsg = [NSString stringWithFormat:@"Download failed (curl %d). Check the internet connection.", rc];
  }
  if (ok) {
    NSString *sha = nivoSha256File(file);
    ok = [sha isEqualToString:kGptk4Sha];
    if (!ok && outMsg) *outMsg = [NSString stringWithFormat:@"The file does not match the pinned SHA-256 (got %@). Nothing installed.", sha ?: @"none"];
  }
  if (ok) {
    ok = nivoRunTask(@"/usr/bin/tar", @[@"-xJf", file, @"-C", root], nil, nil) == 0;
    if (!ok && outMsg) *outMsg = @"The downloaded file could not be unpacked. Nothing installed.";
  }
  if (ok) ok = nivoInstallGptk4From(root, kGptk4Url.lastPathComponent, outMsg);
  [fm removeItemAtPath:work error:nil];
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
    if (!soAttr || [soAttr[NSFileType] isEqualToString:NSFileTypeSymbolicLink] || ![fm contentsEqualAtPath:soDst andPath:soSrc]) {
      [fm removeItemAtPath:soDst error:nil];
      [fm copyItemAtPath:soSrc toPath:soDst error:nil];
    }

    // Existing prefixes don't auto-populate newly added DLLs into system32 without wineboot -u.
    NSString *sys32Dll = [nivoPrefixDir() stringByAppendingPathComponent:@"drive_c/windows/system32/libcrossarchitecture.dll"];
    if (![fm contentsEqualAtPath:sys32Dll andPath:dllSrc]) {
      [fm removeItemAtPath:sys32Dll error:nil];
      [fm copyItemAtPath:dllSrc toPath:sys32Dll error:nil];
    }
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

static NSString *nivoFindOwnLib(NSString *name) {
  NSString *selfDir = [[[[NSBundle mainBundle] executablePath] stringByResolvingSymlinksInPath] stringByDeletingLastPathComponent];
  NSFileManager *fm = [NSFileManager defaultManager];
  for (NSString *dir in @[
    [[selfDir stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"share/nivovk/lib"],
    [[selfDir stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"lib"],
    selfDir,
  ]) {
    NSString *p = [dir stringByAppendingPathComponent:name];
    if ([fm fileExistsAtPath:p]) return p;
  }
  return nil;
}

static NSString *nivoFindD3dmMakoLib(void) { return nivoFindOwnLib(@"libnivovk_d3dm_mako.dylib"); }

static NSArray<NSDictionary *> *nivoScanSteamGames(void);
static NSArray<NSDictionary *> *nivoScanLocalGames(void);
static NSString *nivoPosixToWinePath(NSString *path);

// Make macOS show games by name instead of "Mach9": put libnivovk_winemac.dylib in front of winemac.so in our
// copy of Wine, with the original kept as winemac-mach9.so, and write down the names it looks up by game folder. A new Wine download
// replaces the whole folder, so this runs at every launch. src/winemac/game_name.m has the details.
static void nivoSyncGameNames(void) {
  NSFileManager *fm = [NSFileManager defaultManager];
  NSMutableDictionary *names = [NSMutableDictionary dictionary];
  for (NSDictionary *g in nivoScanSteamGames())
    if ([g[@"installdir"] length]) names[[g[@"installdir"] lowercaseString]] = g[@"name"];
  for (NSDictionary *g in nivoScanLocalGames())   // these by their whole Windows folder
    names[[nivoPosixToWinePath(g[@"dir"]) stringByAppendingString:@"\\"].lowercaseString] = g[@"name"];

  NSString *unixDir = [nivoInstalledWineDir() stringByAppendingPathComponent:@"lib/wine/aarch64-unix"];
  NSString *lib = [unixDir stringByAppendingPathComponent:@"winemac.so"];
  NSString *orig = [unixDir stringByAppendingPathComponent:@"winemac-mach9.so"];
  [names writeToFile:[unixDir stringByAppendingPathComponent:@"nivovk-game-names.plist"] atomically:YES];
  NSString *src = nivoFindOwnLib(@"libnivovk_winemac.dylib");
  NSData *ours = src ? [NSData dataWithContentsOfFile:src] : nil;
  NSData *now = [NSData dataWithContentsOfFile:lib];
  if (!ours || !now || [now isEqualToData:ours]) return;

  NSData *marker = [@"nivovk-winemac-game-name" dataUsingEncoding:NSUTF8StringEncoding];
  if ([now rangeOfData:marker options:0 range:NSMakeRange(0, now.length)].location == NSNotFound) {
    // Wine's own file: keep it before anything replaces it.
    if (![now writeToFile:orig atomically:YES] || ![[NSData dataWithContentsOfFile:orig] isEqualToData:now]) return;
  } else if (![fm fileExistsAtPath:orig]) {
    return;
  }
  // Replaced in one step: programs that are already running keep the file they opened.
  if ([ours writeToFile:lib options:NSDataWritingAtomic error:nil])
    [fm setAttributes:@{NSFilePosixPermissions: @0755} ofItemAtPath:lib error:nil];
}

// Replace the plain dxgi.so symlink inside gptk4/d3dmetal/aarch64-unix/ with a tiny local
// re-exporting wrapper so D3DMetal 4 games can opt-in load libnivovk_d3dm_mako.dylib
// when MESA_KK_MAKO_FG=1 (zero Apple binaries modified or shipped; works across GPTK updates).
static void nivoEnsureD3dmDxgiWrapper(void) {
  NSFileManager *fm = [NSFileManager defaultManager];
  NSString *gptk4 = nivoGptk4Dir();
  NSString *shared = [gptk4 stringByAppendingPathComponent:@"external/libd3dshared.dylib"];
  NSString *dxgiSo = [gptk4 stringByAppendingPathComponent:@"d3dmetal/aarch64-unix/dxgi.so"];
  NSString *stamp = [gptk4 stringByAppendingPathComponent:@"d3dmetal/aarch64-unix/.dxgi-wrap-v4"];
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
     "  const char *v = getenv(\"NIVOVK_VRAM_BUDGET_MB\");\n"
     "  const char *s = getenv(\"MESA_KK_SPATIAL_UPSCALE\");\n"
     "  const char *c = getenv(\"MESA_KK_NR_CTRL\");\n"
     "  const char *p = getenv(\"NIVOVK_D3DM_MAKO_LIB\");\n"
     "  if (((m && atoi(m) != 0) || (n && atoi(n) != 0) || (f && f[0] && strcmp(f, \"0\") != 0) || (v && atoi(v) > 0) || (s && s[0] && strcmp(s, \"0\") != 0) || (c && c[0])) && p && p[0])\n"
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

// Let DX10/11 (DXMT) games use libnivovk_d3dm_mako.dylib for MAKO FG / Open NivoANE too: put libnivovk_winemetal.dylib
// in place of the winemetal.so link in DXMT's folder. Wine's own winemetal.so is not touched. A new Wine download
// replaces the whole folder, so this runs at every launch. src/dxmt/winemetal_hook.c has the details.
static void nivoEnsureDxmtWrapper(void) {
  NSFileManager *fm = [NSFileManager defaultManager];
  NSString *wineLib = [nivoInstalledWineDir() stringByAppendingPathComponent:@"lib/wine"];
  NSString *lib = [wineLib stringByAppendingPathComponent:@"dxgi/dxmt/aarch64-unix/winemetal.so"];
  NSString *src = nivoFindOwnLib(@"libnivovk_winemetal.dylib");
  NSData *ours = src ? [NSData dataWithContentsOfFile:src] : nil;
  if (!ours || ![fm fileExistsAtPath:[wineLib stringByAppendingPathComponent:@"aarch64-unix/winemetal.so"]] ||
      ![fm attributesOfItemAtPath:lib error:nil] || [[NSData dataWithContentsOfFile:lib] isEqualToData:ours]) return;
  // Written beside it and renamed: writing to the link itself would overwrite Wine's file.
  NSString *tmp = [lib stringByAppendingFormat:@".new-%d", (int)getpid()];
  if (![ours writeToFile:tmp atomically:NO] ||
      ![fm setAttributes:@{NSFilePosixPermissions: @0755} ofItemAtPath:tmp error:nil] ||
      rename(tmp.fileSystemRepresentation, lib.fileSystemRepresentation) != 0)
    [fm removeItemAtPath:tmp error:nil];
}

// Replaces a file in our copy of Wine. It is written beside the old one and renamed, so a running Wine keeps the file
// it started with.
static BOOL nivoReplaceWineFile(NSString *path, NSData *d, BOOL sign) {
  NSString *tmp = [path stringByAppendingFormat:@".new-%d", (int)getpid()];
  if ([d writeToFile:tmp atomically:NO] &&
      [[NSFileManager defaultManager] setAttributes:@{NSFilePosixPermissions: @0755} ofItemAtPath:tmp error:nil] &&
      (!sign || nivoRunTask(@"/usr/bin/codesign", @[@"-f", @"-s", @"-", tmp], nil, nil) == 0) &&
      rename(tmp.fileSystemRepresentation, path.fileSystemRepresentation) == 0) return YES;
  [[NSFileManager defaultManager] removeItemAtPath:tmp error:nil];
  return NO;
}

// Changes 4 bytes of d, `at` bytes into `code`. A file that doesn't have exactly this code once is left alone.
static BOOL nivoPatchCode(NSMutableData *d, const void *code, size_t len, size_t at, const void *with) {
  NSData *find = [NSData dataWithBytes:code length:len];
  NSRange r = [d rangeOfData:find options:0 range:NSMakeRange(0, d.length)];
  if (r.location == NSNotFound ||
      [d rangeOfData:find options:0 range:NSMakeRange(NSMaxRange(r), d.length - NSMaxRange(r))].location != NSNotFound) return NO;
  [d replaceBytesInRange:NSMakeRange(r.location + at, 4) withBytes:with];
  return YES;
}

static BOOL nivoInstallingBattleNet;   // its installer starts it when done

static BOOL nivoHasBattleNet(void) {
  return nivoInstallingBattleNet || [[NSFileManager defaultManager] fileExistsAtPath:[nivoPrefixDir() stringByAppendingPathComponent:@"drive_c/Program Files (x86)/Battle.net"]];
}

// Battle.net sets Windows ACLs on its own folders. NivoVK's Wine up to 0.5.6.1 could turn them into POSIX mode 0000, and
// then Battle.net can't read its files ("Update Agent went to sleep", "A required DLL could not be found").
// Restore owner rwX before launch.
static void nivoFixBattleNetPerms(void) {
  for (NSString *sub in @[@"drive_c/ProgramData/Battle.net/Agent", @"drive_c/Program Files (x86)/Battle.net"]) {
    NSString *dir = [nivoPrefixDir() stringByAppendingPathComponent:sub];
    if ([[NSFileManager defaultManager] fileExistsAtPath:dir])
      nivoRunTask(@"/bin/chmod", @[@"-R", @"u+rwX", dir], nil, nil);
  }
}

// Corrects two things in Wine's ntdll.so. A new Wine download replaces the file, so this runs at every start.
// - Wine on ARM loses the floating-point mode (FPCR: rounding, flush to zero) each time Windows calls back into a program:
//   it packs that register and the status bits (FPSR) into one value, but puts FPSR over FPCR. A status bit can then make
//   tiny numbers read as zero; in 1000xRESIST that left every menu button 0 wide, so none could be clicked. One
//   instruction is wrong: bfi x1, x2, #0, #32 -> #32, #32.
// - Battle.net checks the memory of Windows' own files, which it has changed, and closes unless that reads as plain
//   writable (PAGE_READWRITE), as it does on Windows. Wine always says PAGE_WRITECOPY, because its table of names has that
//   for the four kinds of changed memory. Only when Battle.net is there, since every program sees the new answer.
static BOOL nivoFixNtdllCode(NSMutableData *d) {
  static const uint32_t bad[] = {0xd53b4401, 0xd53b4422, 0xb3407c41};   // mrs x1, fpcr; mrs x2, fpsr; bfi x1, x2, #0, #32
  static const uint32_t good = 0xb3607c41;
  static const uint8_t names[] = {1, 2, 4, 4, 0x10, 0x20, 0x40, 0x40, 8, 8, 8, 8, 0x80, 0x80, 0x80, 0x80};   // VIRTUAL_Win32Flags
  static const uint8_t readWrite[] = {4, 4, 4, 4};
  BOOL changed = nivoPatchCode(d, bad, sizeof bad, 8, &good);
  if (nivoHasBattleNet() && nivoPatchCode(d, names, sizeof names, 8, readWrite)) changed = YES;
  return changed;
}

static void nivoFixWineNtdll(void) {
  NSString *lib = [nivoInstalledWineDir() stringByAppendingPathComponent:@"lib/wine/aarch64-unix/ntdll.so"];
  NSMutableData *d = [NSMutableData dataWithContentsOfFile:lib];
  if (d && nivoFixNtdllCode(d)) nivoReplaceWineFile(lib, d, YES);
}

// Corrects one thing in Wine's Mac driver. When a minimized window comes back, macdrv_ShowWindow gives it the size that it
// has on the Mac. In a full-screen game with a lower resolution that is wrong: Wine only pretends to change the display
// mode, so 2294x1490 fills a window of 3024x1964. The game then gets a window that is larger than its screen, and flickers
// or shows only a part of the picture. Without the check for WINDOW_DID_UNMINIMIZE, the window gets the size that it had
// before, as in Windows.
static void nivoFixWineMacDriver(void) {
  // ldr w8, [x8, #8]; cmp w8, #WINDOW_FRAME_CHANGED; ccmp w8, #WINDOW_DID_UNMINIMIZE, #4, ne; b.ne done
  static const uint32_t bad[] = {0xb9400908, 0x71004d1f, 0x7a501904, 0x54000641};
  static const uint32_t nop = 0xd503201f;
  NSString *unixDir = [nivoInstalledWineDir() stringByAppendingPathComponent:@"lib/wine/aarch64-unix"];
  for (NSString *name in @[@"winemac.so", @"winemac-mach9.so"]) {   // the second is Wine's own after nivoSyncGameNames
    NSString *lib = [unixDir stringByAppendingPathComponent:name];
    NSMutableData *d = [NSMutableData dataWithContentsOfFile:lib];
    if (d && nivoPatchCode(d, bad, sizeof bad, 8, &nop)) nivoReplaceWineFile(lib, d, YES);
  }
}

// Stops winegstreamer's video decoder from handing a D3D11 device manager to its sample allocator
// (MFT_MESSAGE_SET_D3D_MANAGER -> SetDirectXManager(NULL) while still setting MFT_OUTPUT_STREAM_PROVIDES_SAMPLES).
// Neither DXMT nor D3DMetal supports DXGI_FORMAT_NV12 (103) D3D11 textures, which makes UE5 ElectraPlayer fail
// ProcessOutput with E_INVALIDARG / MF_E_UNEXPECTED (black menu background and cutscenes). With a NULL manager,
// mfplat's sample allocator uses MFCreate2DMediaBuffer (system-memory IMF2DBuffer), which ElectraPlayer locks and
// uploads as standard R8/R8G8 textures on all backends.
static void nivoFixWineGstreamer(void) {
  // ARM64:   ldr x0, [x19, #0xd0]; mov x1, x20; ldr x8, [x0]; ldr x8, [x8, #0x18]
  static const uint32_t arm64[] = {0xf9406a60, 0xaa1403e1, 0xf9400008, 0xf9400d08};
  // ARM64EC: ldr x8, [x21, #0xa0]; blr x8; mov x1, x20; blr x11
  static const uint32_t arm64ec[] = {0xf94052a8, 0xd63f0100, 0xaa1403e1, 0xd63f0160};
  static const uint32_t movNull = 0xaa1f03e1;   // mov x1, xzr
  NSString *dll = [nivoInstalledWineDir() stringByAppendingPathComponent:@"lib/wine/aarch64-windows/winegstreamer.dll"];
  NSMutableData *d = [NSMutableData dataWithContentsOfFile:dll];
  if (!d) return;
  BOOL changed = nivoPatchCode(d, arm64, sizeof arm64, 4, &movNull);
  if (nivoPatchCode(d, arm64ec, sizeof arm64ec, 8, &movNull)) changed = YES;
  if (changed) nivoReplaceWineFile(dll, d, NO);
}

// A part of Wine that NivoVK builds itself (wine-patches/ says which and why), or nil when there is none for the
// installed Wine: they only fit the Mach9 release that their folder is named after.
static NSString *nivoFindWinePart(NSString *name) {
  NSString *src = [NSString stringWithContentsOfFile:[nivoInstalledWineDir() stringByAppendingPathComponent:@"NIVOVK-SOURCE.txt"]
                                            encoding:NSUTF8StringEncoding error:nil];
  NSString *tag = [src componentsSeparatedByString:@"\n"].firstObject;
  if (!tag.length) return nil;
  NSString *own = [[[NSBundle mainBundle] executablePath] stringByResolvingSymlinksInPath].stringByDeletingLastPathComponent;
  for (NSString *dir in @[own, nivoRuntimeDir() ?: own]) {   // build/ while developing
    NSString *p = [NSString pathWithComponents:@[dir, @"wine", tag, name]];
    if ([[NSFileManager defaultManager] fileExistsAtPath:p]) return p;
  }
  return nil;
}

#include "shared_images.h"

// Wine's ncrypt.dll doesn't store named keys, and the Epic Games Launcher keeps its sign-in with one. On a Mac, its
// advapi32.dll never finds a saved credential by name, so games can't find the sign-in they stored.
static void nivoSyncNcrypt(void) {
  static NSString *const parts[][2] = {{@"ncrypt.dll", @"aarch64-windows/ncrypt.dll"},
                                       {@"advapi32.dll", @"aarch64-windows/advapi32.dll"},
                                       {@"advapi32-i386.dll", @"i386-windows/advapi32.dll"}};
  for (size_t i = 0; i < sizeof parts / sizeof *parts; i++) {
    NSString *src = nivoFindWinePart(parts[i][0]);
    NSString *dst = [[nivoInstalledWineDir() stringByAppendingPathComponent:@"lib/wine"] stringByAppendingPathComponent:parts[i][1]];
    NSData *ours = src ? [NSData dataWithContentsOfFile:src] : nil, *now = [NSData dataWithContentsOfFile:dst];
    if (ours && now && ![ours isEqualToData:now]) nivoReplaceWineFile(dst, ours, NO);
  }
}

// Start NivoVK's own wineserver, or else a copy of Mach9's, with libnivovk_loopback.dylib in it (src/wineserver/loopback.c
// says why), just before Wine is started: Wine joins a server that is already running, and always prefers its own file when it
// has to start one. Mach9's file is signed so that it loads no other library, and it is left as it is. Does nothing
// when a server already runs for this prefix; if anything fails, Wine starts Mach9's server as before.
static void nivoStartWineServer(NSString *wine) {
  if (![wine hasPrefix:[nivoInstalledWineDir() stringByAppendingString:@"/"]]) return;
  nivoFixWineNtdll();
  nivoFixWineMacDriver();
  nivoFixWineGstreamer();
  nivoSyncNcrypt();
  NSString *lib = nivoFindOwnLib(@"libnivovk_loopback.dylib");
  if (!lib) return;
  NSFileManager *fm = [NSFileManager defaultManager];
  NSString *bin = wine.stringByDeletingLastPathComponent;   // it looks for ../share/wine from its own folder
  NSString *orig = nivoFindWinePart(@"wineserver") ?: [bin stringByAppendingPathComponent:@"wineserver"];
  NSString *ours = [bin stringByAppendingPathComponent:@"nivovk-wineserver"];
  NSDate *date = [fm attributesOfItemAtPath:orig error:nil][NSFileModificationDate];
  if (!date) return;
  // The copy carries the date of the file it was made from.
  if (![[fm attributesOfItemAtPath:ours error:nil][NSFileModificationDate] isEqualToDate:date]) {
    NSString *tmp = [ours stringByAppendingFormat:@".new-%d", (int)getpid()];
    [fm removeItemAtPath:tmp error:nil];
    if (![fm copyItemAtPath:orig toPath:tmp error:nil] ||
        nivoRunTask(@"/usr/bin/codesign", @[@"-f", @"-s", @"-", tmp], nil, nil) != 0 ||
        ![fm setAttributes:@{NSFileModificationDate: date} ofItemAtPath:tmp error:nil] ||
        rename(tmp.fileSystemRepresentation, ours.fileSystemRepresentation) != 0) {
      [fm removeItemAtPath:tmp error:nil];
      return;
    }
  }
  NSMutableDictionary *env = [NSProcessInfo.processInfo.environment mutableCopy];
  env[@"WINEPREFIX"] = nivoPrefixDir();
  env[@"DYLD_INSERT_LIBRARIES"] = lib;
  nivoAddStoreRules(env);
  nivoRunTask(ours, @[], env, nil);   // goes to the background by itself
}

// --- Wine Mono ---
// Some installers and launchers need .NET, and Wine has none of its own. Epic for example installs no game without its
// Online Services, whose installer needs it. The Wine project's Wine Mono is downloaded from them when Epic or Run
// Installer is first used, or from Settings, and only accepted if it matches the pinned SHA-256.
static const struct { const char *arch, *sha; } kMono[] = {
  {"x86",   "df2dfc1665c2511882e7cabd56eafd0c0a3d94e5a7e86f969277f6c189d418d3"},
  {"arm64", "b0c47d374efaf22cbff76cb10488ac2d1627b067e085aef7acec573884120e0f"},
};
static NSString *const kMonoVersion = @"11.3.0";

static _Atomic BOOL nivoGettingMono;   // for the window
static NSString *nivoMonoProblem;   // Epic and installers open without Mono, so this stops neither: the window shows it after that

static BOOL nivoHasMono(void) {
  return [[NSFileManager defaultManager] fileExistsAtPath:[nivoPrefixDir() stringByAppendingPathComponent:@"drive_c/windows/mono/mono-2.0"]];
}

// NIVOVK_MONO_DIR (a folder with the same files) skips the download; the SHA-256 check still applies.
static BOOL nivoEnsureMono(NSString *wine, NSString * __autoreleasing *outErr) {
  static NSLock *one;   // Settings and a start can ask at the same time: the second then finds it installed
  static dispatch_once_t once;
  dispatch_once(&once, ^{ one = [[NSLock alloc] init]; });
  [one lock];
  if (nivoHasMono()) { [one unlock]; return YES; }
  NSFileManager *fm = [NSFileManager defaultManager];
  const char *local = getenv("NIVOVK_MONO_DIR");
  NSString *tmp = [nivoSupportDir() stringByAppendingPathComponent:[NSString stringWithFormat:@"runtime/mono-%d", (int)getpid()]];
  NSMutableArray<NSString *> *files = [NSMutableArray array];
  NSString *err = nil;
  atomic_store(&nivoGettingMono, YES);
  fprintf(stderr, "nivovk: getting Wine Mono, the .NET that some installers and launchers need (about 170 MB)\n");
  [fm createDirectoryAtPath:tmp withIntermediateDirectories:YES attributes:nil error:nil];
  for (size_t i = 0; i < sizeof(kMono) / sizeof(*kMono) && !err; i++) {
    NSString *name = [NSString stringWithFormat:@"wine-mono-%@-%s.msi", kMonoVersion, kMono[i].arch];
    NSString *file = [(local && local[0] ? @(local) : tmp) stringByAppendingPathComponent:name];
    int rc = local && local[0] ? 0 :
      nivoRunTask(@"/usr/bin/curl", @[@"-fsSL", @"--proto", @"=https", @"--proto-redir", @"=https", @"--retry", @"2", @"-o", file,
                                      [NSString stringWithFormat:@"https://dl.winehq.org/wine/wine-mono/%@/%@", kMonoVersion, name]], nil, nil);
    if (rc != 0) {
      fprintf(stderr, "nivovk: Wine Mono download failed (curl %d)\n", rc);
      err = @"Wine Mono (.NET) could not be downloaded. Check your internet connection, then try again.";
    }
    else if (![nivoSha256File(file) isEqualToString:@(kMono[i].sha)]) err = @"The downloaded Wine Mono does not match the pinned SHA-256. Nothing was installed.";
    else [files addObject:file];
  }
  for (NSUInteger i = 0; i < files.count && !err; i++) {
    if (nivoRunWine(wine, @[@"msiexec", @"/i", nivoPosixToWinePath(files[i]), @"/qn"]) == 0) continue;
    err = @"Wine Mono could not be installed. Quit the programs that are open, then try again.";
    while (i-- > 0) nivoRunWine(wine, @[@"msiexec", @"/x", nivoPosixToWinePath(files[i]), @"/qn"]);   // half of it would pass for installed
    break;
  }
  [fm removeItemAtPath:tmp error:nil];
  if (!err && !nivoHasMono()) err = @"Wine Mono could not be installed.";
  atomic_store(&nivoGettingMono, NO);
  [one unlock];
  if (err && outErr) *outErr = err;
  return !err;
}

static void nivoInitPrefixIfNeeded(NSString *wine);

// From Settings or the command line, so Wine may never have run yet.
static BOOL nivoGetMono(NSString * __autoreleasing *outErr) {
  NSString *wine = nivoFindWine();
  if (!wine) {
    if (outErr) *outErr = @"NivoVK needs Wine for this. Set up Steam or run `nivovk setup` first.";
    return NO;
  }
  nivoEnsureDirs();
  nivoInitPrefixIfNeeded(wine);
  return nivoEnsureMono(wine, outErr);
}

static void nivoAddCompatRule(NSMutableDictionary *env, NSString *rule) {   // one rule per line
  NSString *old = env[@"WINE_COMPATDB"];
  env[@"WINE_COMPATDB"] = old.length ? [old stringByAppendingFormat:@"\n%@", rule] : rule;
}

// What the store apps need from Mach9's per-program settings:
// - Mach9 turns .NET off for rundll32.exe, the program that runs the .NET steps of Windows installers. With Wine Mono
//   (Wine's .NET) in the prefix those steps work. Epic won't install any game without its Online Services, whose
//   installer has such steps.
// - GOG Galaxy crashes in Wine's own C++ runtime as it connects to its background service, and stays at "Launching GOG
//   Galaxy…". Microsoft's runtime, which Galaxy's installer puts in the prefix, works.
static NSString *nivoFindXessDir(void) {
  NSString *exeDir = [[NSBundle mainBundle].executablePath stringByDeletingLastPathComponent];
  NSString *repoDir = [exeDir stringByDeletingLastPathComponent];
  NSString *share = nivoShareDir();
  NSArray<NSString *> *cands = @[
    share ? [share stringByAppendingPathComponent:@"dlss/xess"] : @"",
    [repoDir stringByAppendingPathComponent:@"dlss/xess"],
    [nivoSupportDir() stringByAppendingPathComponent:@"dlss/xess"],
  ];
  for (NSString *d in cands) {
    if (d.length && [[NSFileManager defaultManager] fileExistsAtPath:[d stringByAppendingPathComponent:@"libxess.dll"]])
      return d;
  }
  return nil;
}

static void nivoAddStoreRules(NSMutableDictionary *env) {
  if (nivoHasMono())
    nivoAddCompatRule(env, @"exe=rundll32.exe;dll_overrides=mscoree=b");
  nivoAddCompatRule(env, @"exe=GalaxyClient.exe;dll_overrides=vcruntime140,vcruntime140_1,msvcp140,msvcp140_1,msvcp140_2,"
                         @"msvcp140_atomic_wait,concrt140=n,b");
}

// Epic's in-game overlay, which comes with Epic Online Services, hooks Direct3D by writing x86 code over it. Mach9's
// d3d11 is ARM code, so the first call after that crashes the program (EXCEPTION_ILLEGAL_INSTRUCTION). Block it even
// before the EOS folder exists, because Epic installs EOS and restarts itself in the same session.
static void nivoBlockEpicOverlay(NSMutableDictionary *env) {
  env[@"WINEDLLOVERRIDES"] = nivoMergeDllOverrides(env[@"WINEDLLOVERRIDES"], @"EOSOVH-Win64-Shipping,EOSOVH-Win32-Shipping=");
}

// Ubisoft Connect's in-game overlay injects into child games on launch, which breaks VMProtect/DRM-protected titles.
static void nivoDisableUbisoftOverlay(void) {
  NSString *user = NSUserName() ?: @"crossover";
  NSString *rel = [NSString stringWithFormat:@"drive_c/users/%@/AppData/Local/Ubisoft Game Launcher/settings.yaml", user];
  NSString *path = [nivoPrefixDir() stringByAppendingPathComponent:rel];
  NSString *txt = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
  if (!txt.length) return;
  NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"(overlay:\\r?\\n  enabled: )true" options:0 error:nil];
  NSString *out = [re stringByReplacingMatchesInString:txt options:0 range:NSMakeRange(0, txt.length) withTemplate:@"$1false"];
  if (![out isEqualToString:txt])
    [out writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

static NSString *const kDefaultCtrlPreset =
  @"mode=on\nmodel=open-ane6\nupscaler=metalfx\nfsr_model=lite\nspatial_upscale=off\nspatial_sharpness=0.50\nfg_engine=metalfx\nfg=off\n"
  @"mako_factor=2\nmako_flow=1.00\nmako_period=1\nmako_res=full\nfps_cap=0\nfg_slow=100\nplacement=post\n"
  @"strength=1.00\nvx_tone=1.00\nvx_gi=1.00\nvx_spec=1.00\n"
  @"sat=1.00\ncontrast=1.00\ndetail=1.00\nlut=off\nlut_str=0.00\n";

static void nivoSyncCtrlSpatial(NSString *spatialMode) {
  NSString *ctrlPath = nivoCtrlPath();
  NSString *txt = [NSString stringWithContentsOfFile:ctrlPath encoding:NSUTF8StringEncoding error:nil];
  if (!txt.length) return;
  NSString *want = ([spatialMode isEqualToString:@"metalfx"] || [spatialMode isEqualToString:@"cas"]) ? spatialMode : @"off";
  NSMutableArray<NSString *> *out = [NSMutableArray array];
  BOOL found = NO;
  for (NSString *line in [txt componentsSeparatedByString:@"\n"]) {
    if ([line hasPrefix:@"spatial_upscale="]) {
      [out addObject:[@"spatial_upscale=" stringByAppendingString:want]];
      found = YES;
    } else if (line.length > 0) {
      [out addObject:line];
    }
  }
  if (!found) [out addObject:[@"spatial_upscale=" stringByAppendingString:want]];
  NSString *joined = [[out componentsJoinedByString:@"\n"] stringByAppendingString:@"\n"];
  [joined writeToFile:ctrlPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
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
  } else if (![prevApp isEqualToString:appid]) {
    // A brand-new game starts from clean defaults instead of inheriting the previous game's panel settings.
    [kDefaultCtrlPreset writeToFile:ctrlPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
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
  if (useD3dMetal && nivoHasGptk4D3DMetal()) {
    nivoEnsureD3dmDxgiWrapper();
    // D3DMetal is 64-bit only; point i386-windows at Mach9's DXMT so 32-bit child launchers
    // (Ubisoft Connect, EA, Rockstar…) don't fall back to raw WineD3D when inheriting SteamAppId.
    NSString *dxmt32 = [dxgiDir stringByAppendingPathComponent:@"dxmt/i386-windows"];
    NSString *d3dm32 = [nivoGptk4Dir() stringByAppendingPathComponent:@"d3dmetal/i386-windows"];
    if ([fm fileExistsAtPath:dxmt32]) {
      [fm removeItemAtPath:d3dm32 error:nil];
      [fm createSymbolicLinkAtPath:d3dm32 withDestinationPath:dxmt32 error:nil];
    }
  }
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
  NSString *root = nivoFindFsr4Root();   // only the 4.2 sources need tools
  if ((nivoFsr4IsModelRoot(root) || nivoFsr4IsPrebuiltRoot(root)) && nivoFindFsr4Lib()) return nil;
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

  // Include any user-added external Steam libraries that are currently mounted.
  for (NSString *extraRoot in nivoExtraSteamLibraries(nivoLoadConfig())) {
    if (!nivoSteamLibraryIsMounted(extraRoot)) continue;
    NSString *sa = [extraRoot stringByAppendingPathComponent:@"steamapps"];
    if (![steamDirs containsObject:sa]) [steamDirs addObject:sa];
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
        BOOL safeDir = installdir.length > 0 && ![installdir containsString:@"/"] && ![installdir containsString:@"\\"] &&
                       ![installdir isEqualToString:@".."] && ![installdir isEqualToString:@"."] && ![installdir containsString:@".."];
        NSString *gdir = safeDir ? [[dir stringByAppendingPathComponent:@"common"] stringByAppendingPathComponent:installdir] : @"";
        [games addObject:@{@"appid": appid, @"name": name, @"installdir": installdir ?: @"", @"dir": gdir}];
      }
    }
  }
  [games sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
    return [a[@"name"] localizedCaseInsensitiveCompare:b[@"name"]];
  }];
  return games;
}

// --- Games without Steam: added by hand (config "custom_games") or installed by a GOG installer ---
// A game is @{appid, name, installdir: @"", exe, dir, workdir, args, icon}; exe, dir and workdir are Mac paths.
// The appid is "local-<uuid>", "gog-<id>" or "epic-<name>", so profiles and presets work as for Steam games. Epic and
// GOG Galaxy themselves are "store-epic" and "store-gog". A game that Epic has to start has Epic's link in `epic`.

static BOOL nivoIsLocalId(NSString *appid) {
  for (NSString *pre in @[@"local-", @"gog-", @"epic-", @"bnet-", @"store-"]) if ([appid hasPrefix:pre]) return YES;
  return NO;
}

static BOOL nivoIsStoreApp(NSDictionary *game) { return [game[@"exe"] length] && nivo_is_store_app([game[@"exe"] UTF8String]); }

// The heading it belongs under in the list.
static NSString *nivoGroupFor(NSDictionary *g) {
  if (!g[@"exe"]) return @"Steam";
  NSString *exe = [[g[@"exe"] lastPathComponent] lowercaseString];
  if ([g[@"appid"] hasPrefix:@"epic-"] || [exe isEqualToString:@"epicgameslauncher.exe"]) return @"Epic";
  if ([g[@"appid"] hasPrefix:@"gog-"] || [exe isEqualToString:@"galaxyclient.exe"]) return @"GOG";
  if ([g[@"appid"] isEqualToString:@"store-battlenet"] || [g[@"appid"] hasPrefix:@"bnet-"] || [exe hasPrefix:@"battle.net"]) return @"Battle.net";
  return @"Other";
}

// The path as Windows programs see it: C: inside the prefix, Z: for the rest of the Mac.
static NSString *nivoPosixToWinePath(NSString *path) {
  NSString *p = path.stringByResolvingSymlinksInPath;
  NSString *c = [nivoPrefixDir() stringByAppendingPathComponent:@"drive_c"].stringByResolvingSymlinksInPath;
  BOOL inC = [p isEqualToString:c] || [p hasPrefix:[c stringByAppendingString:@"/"]];
  NSString *rest = inC ? [p substringFromIndex:c.length] : p;
  if (!rest.length) rest = @"/";
  return [(inC ? @"C:" : @"Z:") stringByAppendingString:[rest stringByReplacingOccurrencesOfString:@"/" withString:@"\\"]];
}

// The other way round, or nil. Programs write both kinds of slashes.
static NSString *nivoWineToPosixPath(NSString *path) {
  NSString *p = [path stringByReplacingOccurrencesOfString:@"\\" withString:@"/"];
  if (p.length < 3 || [p characterAtIndex:1] != ':' || [p characterAtIndex:2] != '/' || [p.pathComponents containsObject:@".."]) return nil;
  NSString *drive = [p substringToIndex:2].lowercaseString;
  NSString *root = [drive isEqualToString:@"c:"] ? [nivoPrefixDir() stringByAppendingPathComponent:@"drive_c"]
    : [[nivoPrefixDir() stringByAppendingPathComponent:@"dosdevices"] stringByAppendingPathComponent:drive].stringByResolvingSymlinksInPath;
  return [root stringByAppendingPathComponent:[p substringFromIndex:3]];
}

// Splits arguments at spaces, keeping "quoted parts" together.
static NSArray<NSString *> *nivoSplitArgs(NSString *line) {
  NSMutableArray<NSString *> *out = [NSMutableArray array];
  NSMutableString *cur = [NSMutableString string];
  BOOL quoted = NO, any = NO;
  for (NSUInteger i = 0; i < line.length; i++) {
    unichar ch = [line characterAtIndex:i];
    if (ch == '"') { quoted = !quoted; any = YES; continue; }
    if (!quoted && [NSCharacterSet.whitespaceAndNewlineCharacterSet characterIsMember:ch]) {
      if (any) { [out addObject:cur.copy]; [cur setString:@""]; any = NO; }
      continue;
    }
    [cur appendFormat:@"%C", ch];
    any = YES;
  }
  if (any) [out addObject:cur.copy];
  return out;
}

// `rel` (a Windows path) inside `dir`, or nil if it leads out of it.
static NSString *nivoPathInside(NSString *dir, NSString *rel) {
  if (![rel isKindOfClass:NSString.class] || !rel.length) return nil;
  NSString *p = [rel stringByReplacingOccurrencesOfString:@"\\" withString:@"/"];
  if ([p hasPrefix:@"/"] || [p containsString:@":"] || [p.pathComponents containsObject:@".."]) return nil;
  return [dir stringByAppendingPathComponent:p];
}

// GOG's installers leave goggame-<id>.info (JSON) in the game's folder. Extras have one too, with the id of
// their game in rootGameId.
static NSDictionary *nivoReadGogGame(NSString *dir) {
  NSFileManager *fm = NSFileManager.defaultManager;
  for (NSString *f in [[fm contentsOfDirectoryAtPath:dir error:nil] sortedArrayUsingSelector:@selector(compare:)]) {
    if (![f hasPrefix:@"goggame-"] || ![f hasSuffix:@".info"]) continue;
    NSData *d = [NSData dataWithContentsOfFile:[dir stringByAppendingPathComponent:f]];
    NSDictionary *j = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
    if (![j isKindOfClass:NSDictionary.class]) continue;
    NSString *gid = [j[@"gameId"] description], *root = [j[@"rootGameId"] description];
    if (!gid.length || (root.length && ![root isEqualToString:gid])) continue;
    if ([gid rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet].location != NSNotFound) continue;
    for (NSDictionary *t in [j[@"playTasks"] isKindOfClass:NSArray.class] ? j[@"playTasks"] : @[]) {
      if (![t isKindOfClass:NSDictionary.class] || ![t[@"isPrimary"] respondsToSelector:@selector(boolValue)] || ![t[@"isPrimary"] boolValue]) continue;
      NSString *exe = nivoPathInside(dir, t[@"path"]);
      if (![exe.pathExtension.lowercaseString isEqualToString:@"exe"] || ![fm fileExistsAtPath:exe]) continue;
      NSString *work = nivoPathInside(dir, t[@"workingDir"]);
      NSString *ico = [dir stringByAppendingPathComponent:[NSString stringWithFormat:@"goggame-%@.ico", gid]];
      return @{
        @"appid": [@"gog-" stringByAppendingString:gid],
        @"name": [j[@"name"] isKindOfClass:NSString.class] && [j[@"name"] length] ? j[@"name"] : dir.lastPathComponent,
        @"installdir": @"", @"exe": exe, @"dir": dir,
        @"workdir": work ?: exe.stringByDeletingLastPathComponent,
        @"args": [t[@"arguments"] isKindOfClass:NSString.class] ? t[@"arguments"] : @"",
        @"icon": [fm fileExistsAtPath:ico] ? ico : @"",
      };
    }
  }
  return nil;
}

static NSString *nivoFindInDriveC(NSArray<NSString *> *paths) {
  for (NSString *p in paths) {
    NSString *full = [[nivoPrefixDir() stringByAppendingPathComponent:@"drive_c"] stringByAppendingPathComponent:p];
    if ([NSFileManager.defaultManager fileExistsAtPath:full]) return full;
  }
  return nil;
}

static NSString *nivoEpicExe(void) {
  NSString *rel = @"Epic Games/Launcher/Portal/Binaries/Win64/EpicGamesLauncher.exe";
  return nivoFindInDriveC(@[[@"Program Files/" stringByAppendingString:rel], [@"Program Files (x86)/" stringByAppendingString:rel]]);
}

static NSString *nivoBattleNetExe(void) {
  return nivoFindInDriveC(@[@"Program Files (x86)/Battle.net/Battle.net.exe",
                            @"Program Files (x86)/Battle.net/Battle.net Launcher.exe",
                            @"Program Files/Battle.net/Battle.net.exe",
                            @"Program Files/Battle.net/Battle.net Launcher.exe"]);
}

// Minimal protobuf wire-format helpers for Battle.net's Agent/product.db.
static BOOL nivoPbVarint(const uint8_t *b, size_t len, size_t *pos, uint64_t *out) {
  uint64_t v = 0; int shift = 0;
  while (*pos < len && shift < 64) {
    uint8_t c = b[(*pos)++];
    v |= (uint64_t)(c & 0x7f) << shift;
    if (!(c & 0x80)) { *out = v; return YES; }
    shift += 7;
  }
  return NO;
}

static BOOL nivoPbNext(const uint8_t *b, size_t len, size_t *pos, uint32_t *field, uint32_t *wt, uint64_t *varint, const uint8_t **sub, size_t *subLen) {
  if (*pos >= len) return NO;
  uint64_t tag = 0;
  if (!nivoPbVarint(b, len, pos, &tag)) return NO;
  *field = (uint32_t)(tag >> 3);
  *wt = (uint32_t)(tag & 7);
  *varint = 0; *sub = NULL; *subLen = 0;
  if (*wt == 0) return nivoPbVarint(b, len, pos, varint);
  if (*wt == 1) { if (*pos + 8 > len) return NO; *pos += 8; return YES; }
  if (*wt == 5) { if (*pos + 4 > len) return NO; *pos += 4; return YES; }
  if (*wt == 2) {
    uint64_t n = 0;
    if (!nivoPbVarint(b, len, pos, &n) || n > len - *pos) return NO;
    *sub = b + *pos; *subLen = (size_t)n; *pos += (size_t)n;
    return YES;
  }
  return NO;
}

static NSString *nivoFindMainExeInDir(NSString *dir) {
  NSFileManager *fm = NSFileManager.defaultManager;
  NSArray<NSString *> *subDirs = @[@"", @"_retail_", @"_classic_", @"_classic_era_", @"Binaries/Win64"];
  for (NSString *sub in subDirs) {
    NSString *d = sub.length ? [dir stringByAppendingPathComponent:sub] : dir;
    for (NSString *f in [[fm contentsOfDirectoryAtPath:d error:nil] sortedArrayUsingSelector:@selector(compare:)]) {
      NSString *lo = f.lowercaseString;
      if (![lo hasSuffix:@".exe"]) continue;
      if ([lo containsString:@"unins"] || [lo containsString:@"crash"] || [lo containsString:@"error"] ||
          [lo containsString:@"launcher"] || [lo containsString:@"redist"] || [lo containsString:@"setup"] ||
          [lo containsString:@"helper"] || [lo containsString:@"updater"] || [lo containsString:@"browser"]) continue;
      return [d stringByAppendingPathComponent:f];
    }
  }
  return nil;
}

// Battle.net tracks installed games in ProgramData/Battle.net/Agent/product.db (protobuf).
static NSArray<NSDictionary *> *nivoScanBattleNetGames(void) {
  NSMutableArray<NSDictionary *> *games = [NSMutableArray array];
  NSString *dbPath = [nivoPrefixDir() stringByAppendingPathComponent:@"drive_c/ProgramData/Battle.net/Agent/product.db"];
  NSData *data = [NSData dataWithContentsOfFile:dbPath];
  NSString *bnetExe = nivoBattleNetExe();
  if (!data.length || !bnetExe) return games;
  NSDictionary<NSString *, NSArray<NSString *> *> *known = @{
    @"hs_beta": @[@"WTCG", @"Hearthstone"],
    @"fenris": @[@"Fenris", @"Diablo IV"],
    @"wow": @[@"WoW", @"World of Warcraft"],
    @"wow_classic": @[@"WoWC", @"World of Warcraft Classic"],
    @"wow_classic_era": @[@"WoWCE", @"World of Warcraft Classic Era"],
    @"osi": @[@"OSI", @"Diablo II: Resurrected"],
    @"d3": @[@"D3", @"Diablo III"],
    @"anbs": @[@"ANBS", @"Diablo Immortal"],
    @"pro": @[@"Pro", @"Overwatch 2"],
    @"s2": @[@"S2", @"StarCraft II"],
    @"s1": @[@"S1", @"StarCraft"],
    @"w3": @[@"W3", @"Warcraft III: Reforged"],
    @"hero": @[@"Hero", @"Heroes of the Storm"],
    @"wlby": @[@"WLBY", @"Crash Bandicoot 4"],
    @"rtro": @[@"RTRO", @"Blizzard Arcade Collection"],
    @"gryphon": @[@"GRYPHON", @"Warcraft Rumble"],
  };
  NSMutableCharacterSet *plain = [NSMutableCharacterSet characterSetWithCharactersInString:@"-_."];
  [plain addCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"];
  NSFileManager *fm = NSFileManager.defaultManager;
  const uint8_t *buf = data.bytes;
  size_t len = data.length, pos = 0;
  uint32_t f, wt; uint64_t vi; const uint8_t *sub; size_t sl;
  while (nivoPbNext(buf, len, &pos, &f, &wt, &vi, &sub, &sl)) {
    if (f != 1 || wt != 2) continue;   // repeated ProductInstall
    NSString *uid = @"", *code = @"", *winPath = @"";
    BOOL installed = NO, playable = NO;
    size_t p1 = 0;
    uint32_t f1, wt1; uint64_t v1; const uint8_t *s1; size_t sl1;
    while (nivoPbNext(sub, sl, &p1, &f1, &wt1, &v1, &s1, &sl1)) {
      if (f1 == 1 && wt1 == 2) uid = [[NSString alloc] initWithBytes:s1 length:sl1 encoding:NSUTF8StringEncoding] ?: @"";
      else if (f1 == 2 && wt1 == 2) code = [[NSString alloc] initWithBytes:s1 length:sl1 encoding:NSUTF8StringEncoding] ?: @"";
      else if (f1 == 3 && wt1 == 2) {   // UserSettings
        size_t p2 = 0; uint32_t f2, wt2; uint64_t v2; const uint8_t *s2; size_t sl2;
        while (nivoPbNext(s1, sl1, &p2, &f2, &wt2, &v2, &s2, &sl2))
          if (f2 == 1 && wt2 == 2) winPath = [[NSString alloc] initWithBytes:s2 length:sl2 encoding:NSUTF8StringEncoding] ?: @"";
      } else if (f1 == 4 && wt1 == 2) {   // CachedProductState
        size_t p2 = 0; uint32_t f2, wt2; uint64_t v2; const uint8_t *s2; size_t sl2;
        while (nivoPbNext(s1, sl1, &p2, &f2, &wt2, &v2, &s2, &sl2)) {
          if (f2 == 1 && wt2 == 2) {   // BaseProductState
            size_t p3 = 0; uint32_t f3, wt3; uint64_t v3; const uint8_t *s3; size_t sl3;
            while (nivoPbNext(s2, sl2, &p3, &f3, &wt3, &v3, &s3, &sl3)) {
              if (f3 == 1 && wt3 == 0 && v3) installed = YES;
              if (f3 == 2 && wt3 == 0 && v3) playable = YES;
            }
          }
        }
      }
    }
    NSString *uidLo = uid.lowercaseString;
    if (!uid.length || [uid rangeOfCharacterFromSet:plain.invertedSet].location != NSNotFound) continue;
    if ([uidLo isEqualToString:@"agent"] || [uidLo isEqualToString:@"battle.net"] || [code.lowercaseString isEqualToString:@"bna"]) continue;
    if (!winPath.length) continue;
    NSString *where = nivoWineToPosixPath(winPath);
    BOOL isDir = NO;
    if (!where || ![fm fileExistsAtPath:where isDirectory:&isDir] || !isDir) continue;
    NSString *mainExe = nivoFindMainExeInDir(where);
    if (!installed && !playable && !mainExe) continue;   // skip unstarted/empty entries
    NSArray<NSString *> *info = known[uidLo];
    NSString *launchCode = info ? info[0] : (code.length ? code.uppercaseString : uid.uppercaseString);
    NSString *name = info ? info[1] : where.lastPathComponent;
    [games addObject:@{
      @"appid": [@"bnet-" stringByAppendingString:uid],
      @"name": name.length ? name : uid,
      @"installdir": @"",
      @"exe": mainExe ?: bnetExe,
      @"dir": where,
      @"workdir": where,
      @"args": @"",
      @"icon": @"",
      @"bnet": launchCode,
    }];
  }
  return games;
}

// Epic keeps one JSON file for each installed game. Extras have their own, with the name of their game.
static NSArray<NSDictionary *> *nivoScanEpicGames(void) {
  NSMutableArray<NSDictionary *> *games = [NSMutableArray array];
  NSFileManager *fm = NSFileManager.defaultManager;
  NSString *dir = [nivoPrefixDir() stringByAppendingPathComponent:@"drive_c/ProgramData/Epic/EpicGamesLauncher/Data/Manifests"];
  NSMutableCharacterSet *plain = [NSMutableCharacterSet characterSetWithCharactersInString:@"-_."];   // the id names files too
  [plain addCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"];
  for (NSString *f in [[fm contentsOfDirectoryAtPath:dir error:nil] sortedArrayUsingSelector:@selector(compare:)]) {
    if (![f.pathExtension isEqualToString:@"item"]) continue;
    NSData *d = [NSData dataWithContentsOfFile:[dir stringByAppendingPathComponent:f]];
    NSDictionary *j = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
    if (![j isKindOfClass:NSDictionary.class]) continue;
    NSString *(^text)(NSString *) = ^NSString *(NSString *k) { return [j[k] isKindOfClass:NSString.class] ? j[k] : @""; };
    NSString *app = text(@"AppName"), *main = text(@"MainGameAppName"), *name = text(@"DisplayName");
    NSString *ns = text(@"CatalogNamespace"), *item = text(@"CatalogItemId");
    if (!app.length || [app rangeOfCharacterFromSet:plain.invertedSet].location != NSNotFound || (main.length && ![main isEqualToString:app])) continue;
    if ([j[@"bIsIncompleteInstall"] respondsToSelector:@selector(boolValue)] && [j[@"bIsIncompleteInstall"] boolValue]) continue;
    if ([j[@"AppCategories"] isKindOfClass:NSArray.class] && ![j[@"AppCategories"] containsObject:@"games"]) continue;
    NSString *where = nivoWineToPosixPath(text(@"InstallLocation")), *exe = where ? nivoPathInside(where, text(@"LaunchExecutable")) : nil;
    if (!exe || ![fm fileExistsAtPath:exe]) continue;
    NSMutableArray *parts = [NSMutableArray array];
    for (NSString *x in @[ns, item, app])
      if (x.length) [parts addObject:[x stringByAddingPercentEncodingWithAllowedCharacters:plain]];
    [games addObject:@{
      @"appid": [@"epic-" stringByAppendingString:app], @"name": name.length ? name : where.lastPathComponent,
      @"installdir": @"", @"exe": exe, @"dir": where, @"workdir": where, @"args": @"", @"icon": @"",
      @"epic": [NSString stringWithFormat:@"com.epicgames.launcher://apps/%@?action=launch&silent=true", [parts componentsJoinedByString:@"%3A"]],
    }];
  }
  return games;
}

static NSArray<NSDictionary *> *nivoScanLocalGames(void) {
  NSMutableArray<NSDictionary *> *games = [NSMutableArray array];
  NSMutableSet<NSString *> *exes = [NSMutableSet set], *ids = [NSMutableSet set];
  NSFileManager *fm = NSFileManager.defaultManager;
  id custom = nivoLoadConfig()[@"custom_games"];
  for (NSDictionary *g in [custom isKindOfClass:NSArray.class] ? custom : @[]) {
    if (![g isKindOfClass:NSDictionary.class]) continue;
    NSString *appid = g[@"appid"], *name = g[@"name"], *exe = g[@"exe"];
    if (![appid isKindOfClass:NSString.class] || ![name isKindOfClass:NSString.class] || ![exe isKindOfClass:NSString.class]) continue;
    if (!nivoIsLocalId(appid) || !name.length || !exe.length || [ids containsObject:appid]) continue;
    NSString *in = nivoBottleOfFile(exe);
    if (in && ![in isEqual:nivoActiveBottle()]) continue;   // comes back with its bottle
    [ids addObject:appid];
    [exes addObject:exe.lowercaseString];
    NSString *dir = exe.stringByDeletingLastPathComponent;
    [games addObject:@{@"appid": appid, @"name": name, @"installdir": @"", @"exe": exe, @"dir": dir,
                       @"workdir": dir, @"args": @"", @"icon": @""}];
  }
  NSString *c = [nivoPrefixDir() stringByAppendingPathComponent:@"drive_c"];
  for (NSString *lib in @[@"GOG Games", @"Program Files (x86)/GOG Galaxy/Games", @"Program Files/GOG Galaxy/Games"]) {
    NSString *root = [c stringByAppendingPathComponent:lib];
    for (NSString *d in [fm contentsOfDirectoryAtPath:root error:nil]) {
      NSDictionary *g = nivoReadGogGame([root stringByAppendingPathComponent:d]);
      if (!g || [ids containsObject:g[@"appid"]] || [exes containsObject:[g[@"exe"] lowercaseString]]) continue;
      [ids addObject:g[@"appid"]];
      [games addObject:g];
    }
  }
  NSString *epic = nivoEpicExe(), *galaxy = nivoFindInDriveC(@[@"Program Files (x86)/GOG Galaxy/GalaxyClient.exe", @"Program Files/GOG Galaxy/GalaxyClient.exe"]);
  NSString *bnet = nivoBattleNetExe();
  if (epic && ![exes containsObject:epic.lowercaseString])
    [games addObject:@{@"appid": @"store-epic", @"name": @"Epic Games", @"installdir": @"", @"exe": epic, @"icon": @"", @"args": @"",
                       @"dir": epic.stringByDeletingLastPathComponent, @"workdir": epic.stringByDeletingLastPathComponent}];
  if (galaxy && ![exes containsObject:galaxy.lowercaseString])
    [games addObject:@{@"appid": @"store-gog", @"name": @"GOG Galaxy", @"installdir": @"", @"exe": galaxy, @"icon": @"", @"args": @"",
                       @"dir": galaxy.stringByDeletingLastPathComponent, @"workdir": galaxy.stringByDeletingLastPathComponent}];
  if (bnet && ![exes containsObject:bnet.lowercaseString])
    [games addObject:@{@"appid": @"store-battlenet", @"name": @"Battle.net", @"installdir": @"", @"exe": bnet, @"icon": @"", @"args": @"",
                       @"dir": bnet.stringByDeletingLastPathComponent, @"workdir": bnet.stringByDeletingLastPathComponent}];
  for (NSDictionary *g in epic ? nivoScanEpicGames() : @[])
    if (![ids containsObject:g[@"appid"]] && ![exes containsObject:[g[@"exe"] lowercaseString]]) { [ids addObject:g[@"appid"]]; [games addObject:g]; }
  for (NSDictionary *g in bnet ? nivoScanBattleNetGames() : @[])
    if (![ids containsObject:g[@"appid"]] && ![exes containsObject:[g[@"exe"] lowercaseString]]) { [ids addObject:g[@"appid"]]; [games addObject:g]; }
  return games;
}

static NSDictionary *nivoLocalGame(NSString *appid) {
  if (!nivoIsLocalId(appid)) return nil;
  for (NSDictionary *g in nivoScanLocalGames()) if ([g[@"appid"] isEqualToString:appid]) return g;
  return nil;
}

static NSArray<NSDictionary *> *nivoScanGames(void) {
  return [[nivoScanSteamGames() arrayByAddingObjectsFromArray:nivoScanLocalGames()]
    sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {   // by store, the store app itself first
      NSArray *order = @[@"Steam", @"Epic", @"GOG", @"Battle.net", @"Other"];
      NSUInteger ga = [order indexOfObject:nivoGroupFor(a)], gb = [order indexOfObject:nivoGroupFor(b)];
      if (ga != gb) return ga < gb ? NSOrderedAscending : NSOrderedDescending;
      BOOL sa = nivoIsStoreApp(a), sb = nivoIsStoreApp(b);
      if (sa != sb) return sa ? NSOrderedAscending : NSOrderedDescending;
      return [a[@"name"] localizedCaseInsensitiveCompare:b[@"name"]];
    }];
}

// Why this program cannot be added as a game, or nil.
static NSString *nivoWhyNotAddable(NSString *exe) {
  if (![exe.pathExtension.lowercaseString isEqualToString:@"exe"] || !nivoCheckPEDll(exe, NULL))
    return @"This is not a Windows program. Choose the game's .exe file.";
  NSString *steam = [nivoPrefixDir() stringByAppendingPathComponent:@"drive_c/Program Files (x86)/Steam/"].stringByResolvingSymlinksInPath;
  if ([exe.stringByResolvingSymlinksInPath.lowercaseString hasPrefix:[steam.lowercaseString stringByAppendingString:@"/"]])
    return @"This belongs to Steam. Steam games appear in the list by themselves.";
  // Any program in a game's folder counts as the game, so Wine's own folders cannot be one.
  NSString *dir = nivoPosixToWinePath(exe.stringByDeletingLastPathComponent).lowercaseString;
  if (dir.length <= 3 || [dir isEqualToString:@"c:\\windows"] || [dir hasPrefix:@"c:\\windows\\"])
    return @"Put the game in a folder of its own first.";
  return nil;
}

// Why this program should move to a folder of its own first, or nil. Every program in a game's folder counts as
// that game, and in these folders that can be any download. The player may still add it.
static NSString *nivoLooseFolderWarning(NSString *exe) {
  NSString *dir = exe.stringByDeletingLastPathComponent.stringByResolvingSymlinksInPath.lowercaseString;
  NSString *home = NSHomeDirectory().stringByResolvingSymlinksInPath;
  for (NSString *name in @[@"Downloads", @"Desktop", @"Documents", @"Applications", @""]) {
    if (![dir isEqualToString:[home stringByAppendingPathComponent:name].stringByStandardizingPath.lowercaseString]) continue;
    return [NSString stringWithFormat:@"It is directly in your %@ folder, so NivoVK would take every other Windows program there for this game too. "
                                       "Better: move it to a folder of its own first. If it is an installer, use Run Installer… instead.", name.length ? name : @"home"];
  }
  return nil;
}

// The id of the game in the list that starts this program, or nil.
static NSString *nivoGameIdForExe(NSString *exe) {
  for (NSDictionary *g in nivoScanLocalGames())
    if ([[g[@"exe"] stringByResolvingSymlinksInPath].lowercaseString isEqualToString:exe.stringByResolvingSymlinksInPath.lowercaseString]) return g[@"appid"];
  return nil;
}

static NSString *nivoNameForExe(NSString *exe) {
  NSDictionary *gog = nivoReadGogGame(exe.stringByDeletingLastPathComponent);
  return gog ? gog[@"name"] : exe.lastPathComponent.stringByDeletingPathExtension;
}

static BOOL nivoIsMsi(NSString *path) {
  if (![path.pathExtension.lowercaseString isEqualToString:@"msi"]) return NO;
  NSData *d = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:nil];
  return d.length > 512 && memcmp(d.bytes, "\xD0\xCF\x11\xE0\xA1\xB1\x1A\xE1", 8) == 0;
}

// Whether a file looks like an installer: an .msi, a name that says so, or the mark of a common installer maker.
// Only a guess, so the player is always asked.
static BOOL nivoLooksLikeInstaller(NSString *path) {
  if (nivoIsMsi(path)) return YES;
  if (!nivoCheckPEDll(path, NULL)) return NO;
  NSString *name = path.lastPathComponent.lowercaseString;
  if ([name hasPrefix:@"unins"]) return NO;
  if ([name hasPrefix:@"setup"] || [name containsString:@"install"] || [name hasSuffix:@"setup.exe"]) return YES;
  NSData *d = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:nil];
  NSRange head = NSMakeRange(0, MIN(d.length, (NSUInteger)4 << 20));   // the marks are in the program, before the packed files
  for (NSString *mark in @[@"Inno Setup", @"NullsoftInst", @".wixburn", @"InstallShield"])
    for (NSNumber *enc in @[@(NSASCIIStringEncoding), @(NSUTF16LittleEndianStringEncoding)])
      if ([d rangeOfData:[mark dataUsingEncoding:enc.unsignedIntegerValue] options:0 range:head].location != NSNotFound) return YES;
  return NO;
}

// The program a Windows shortcut (.lnk) starts, as a path on this Mac, or nil.
static NSString *nivoLnkTarget(NSString *lnk) {
  NSData *d = [NSData dataWithContentsOfFile:lnk];
  const uint8_t *b = d.bytes;
  size_t n = d.length, at = 0x4C;
  if (n < at + 2 || n > 1 << 20 || b[0] != 0x4C || !(b[0x14] & 2)) return nil;   // 2 = has the target's path
  if (b[0x14] & 1) at += 2 + (size_t)(b[at] | b[at + 1] << 8);
  if (at + 0x1C > n) return nil;
  uint32_t flags, off;
  memcpy(&flags, b + at + 8, 4);
  memcpy(&off, b + at + 16, 4);
  if (!(flags & 1) || off >= n - at) return nil;
  const char *path = (const char *)b + at + off;
  size_t len = strnlen(path, n - at - off);
  NSString *win = [[NSString alloc] initWithBytes:path length:len encoding:NSWindowsCP1252StringEncoding];
  return win ? nivoWineToPosixPath(win) : nil;
}

// The programs that shortcuts made since `start` open: {name, exe}, desktop shortcuts first.
static NSArray<NSDictionary *> *nivoNewShortcuts(NSDate *start) {
  NSFileManager *fm = NSFileManager.defaultManager;
  NSString *c = [nivoPrefixDir() stringByAppendingPathComponent:@"drive_c"], *users = [c stringByAppendingPathComponent:@"users"];
  NSMutableArray<NSString *> *dirs = [NSMutableArray array];
  NSArray<NSString *> *names = [fm contentsOfDirectoryAtPath:users error:nil];
  for (NSString *u in names) [dirs addObject:[NSString stringWithFormat:@"%@/%@/Desktop", users, u]];
  for (NSString *u in names) [dirs addObject:[NSString stringWithFormat:@"%@/%@/AppData/Roaming/Microsoft/Windows/Start Menu", users, u]];
  [dirs addObject:[c stringByAppendingPathComponent:@"ProgramData/Microsoft/Windows/Start Menu"]];
  NSMutableArray<NSDictionary *> *out = [NSMutableArray array];
  NSMutableSet *seen = [NSMutableSet set];
  for (NSString *dir in dirs) {
    // A desktop folder can lead to the Mac's own: only files that are really in the Windows folder count.
    if ([[fm attributesOfItemAtPath:dir error:nil].fileType isEqual:NSFileTypeSymbolicLink]) continue;
    for (NSString *sub in [[fm subpathsAtPath:dir] sortedArrayUsingSelector:@selector(localizedStandardCompare:)]) {
      if (![sub.pathExtension.lowercaseString isEqualToString:@"lnk"]) continue;
      NSString *lnk = [dir stringByAppendingPathComponent:sub], *name = sub.lastPathComponent.stringByDeletingPathExtension.precomposedStringWithCanonicalMapping;
      if ([[fm attributesOfItemAtPath:lnk error:nil].fileModificationDate compare:start] != NSOrderedDescending) continue;
      NSString *exe = nivoLnkTarget(lnk);
      if (!exe || [seen containsObject:exe.lowercaseString] || [name.lowercaseString containsString:@"uninstall"]) continue;
      if ([exe.lastPathComponent.lowercaseString hasPrefix:@"unins"] || nivoWhyNotAddable(exe)) continue;
      [seen addObject:exe.lowercaseString];
      [out addObject:@{@"name": name, @"exe": exe}];
    }
  }
  return out;
}

// Adds to cfg (the caller saves it) and returns the new game's id.
static NSString *nivoAddCustomGame(NSMutableDictionary *cfg, NSString *name, NSString *exe) {
  NSString *appid = [@"local-" stringByAppendingString:NSUUID.UUID.UUIDString.lowercaseString];
  NSMutableArray *list = [cfg[@"custom_games"] isKindOfClass:NSArray.class] ? [cfg[@"custom_games"] mutableCopy] : [NSMutableArray array];
  [list addObject:@{@"appid": appid, @"name": name, @"exe": exe}];
  cfg[@"custom_games"] = list;
  return appid;
}

static BOOL nivoIsCustomGame(NSDictionary *cfg, NSString *appid) {
  if (![cfg[@"custom_games"] isKindOfClass:NSArray.class] || !appid) return NO;
  for (NSDictionary *g in cfg[@"custom_games"])
    if ([g isKindOfClass:NSDictionary.class] && [g[@"appid"] isEqual:appid]) return YES;
  return NO;
}

// Forgets a game added by hand, with its options and panel preset. The game's own files are never touched.
static void nivoRemoveCustomGame(NSMutableDictionary *cfg, NSString *appid) {
  if (!nivoIsCustomGame(cfg, appid)) return;
  NSMutableArray *list = [NSMutableArray array];
  for (NSDictionary *g in cfg[@"custom_games"])
    if (![g isKindOfClass:NSDictionary.class] || ![g[@"appid"] isEqual:appid]) [list addObject:g];
  cfg[@"custom_games"] = list;
  if ([cfg[@"games"] isKindOfClass:NSMutableDictionary.class]) [cfg[@"games"] removeObjectForKey:appid];
  if (nivoIsLocalId(appid) && ![appid containsString:@"/"])
    [NSFileManager.defaultManager removeItemAtPath:[nivoSupportDir() stringByAppendingPathComponent:
      [NSString stringWithFormat:@"presets/%@.txt", appid]] error:nil];
}

// --- Read-Only CrossOver Steam Game Scanner + APFS Clone Importer ---

static NSString *nivoCrossOverBottles(void) {
  return [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/CrossOver/Bottles"];
}

static NSArray<NSDictionary *> *nivoScanCrossOverGames(void) {
  NSMutableArray<NSDictionary *> *found = [NSMutableArray array];
  NSString *bottlesRoot = nivoCrossOverBottles();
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
  t.standardError = [NSFileHandle fileHandleWithNullDevice];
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
  if (!nivoPrefixAvailable(outMsg)) return NO;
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
  // Copy under another name first: an import that was cut off must not look like an installed game.
  NSString *part = [dstCommon stringByAppendingPathComponent:[@".nivovk-import-" stringByAppendingString:g[@"installdir"]]];
  [fm removeItemAtPath:part error:nil];
  int rc = nivoClonePathAPFS(g[@"game_dir"], part);
  if (rc == 0 || ![fm moveItemAtPath:part toPath:dstGame error:nil]) {
    [fm removeItemAtPath:part error:nil];
    if (outMsg) *outMsg = [NSString stringWithFormat:@"Failed to import %@.", g[@"name"]];
    return NO;
  }
  if (nivoClonePathAPFS(g[@"acf_path"], dstAcf) == 0) {
    [fm removeItemAtPath:dstGame error:nil];   // our own new copy; without the manifest Steam does not list it
    if (outMsg) *outMsg = [NSString stringWithFormat:@"Steam's information file for %@ could not be copied.", g[@"name"]];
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

// This user's running panel, 0 without one. After macOS's window server has restarted, an old panel still runs but can't
// show a window any more: such a panel is ended here and doesn't count.
static pid_t nivoRunningPanel(void) {
  static pid_t pids[8192];
  int n = proc_listallpids(pids, sizeof pids);
  BOOL desktop = [NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.apple.dock"].count > 0;
  pid_t found = 0;
  for (int i = 0; i < n; i++) {
    struct proc_bsdinfo b;
    if (proc_pidinfo(pids[i], PROC_PIDTBSDINFO, 0, &b, sizeof b) != sizeof b || b.pbi_uid != getuid() || strcmp(b.pbi_name, "nivovk-panel")) continue;
    BOOL starting = time(NULL) - (time_t)b.pbi_start_tvsec < 10;
    if (!desktop || starting || [NSRunningApplication runningApplicationWithProcessIdentifier:pids[i]]) found = pids[i];
    else kill(pids[i], SIGTERM);
  }
  return found;
}

// One panel at a time. show: bring the window of a running one back; a game that starts leaves it as it is.
static BOOL nivoLaunchPanel(BOOL show) {
  if (nivoRunningPanel()) {
    if (show) [NSDistributedNotificationCenter.defaultCenter postNotificationName:@"NivoVKPanelShow" object:nil userInfo:nil deliverImmediately:YES];
    return YES;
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

static BOOL nivoStopPrefix(NSString *wine);
static NSString *nivoWhyStillOpen(void);
static pid_t nivoFindPrefixProc(BOOL (^match)(NSString *exe), NSDictionary * __autoreleasing *outEnv);

// Every bottle has its own registry, so its own note too. The first one's stays where 0.5.0 looks for it.
static NSString *nivoRetinaStamp(void) {
  return [nivoActiveBottle() isEqual:kMainBottle] ? [nivoSupportDir() stringByAppendingPathComponent:@"active_retina"]
                                                  : [nivoPrefixDir() stringByAppendingPathComponent:@".nivovk-retina"];
}

// Wine reads the screen's size once, when its first program starts, and all programs share it. With another setting
// than that one a game would fill a quarter of the screen, so everything in the prefix has to end first.
static BOOL nivoRetinaNeedsRestart(BOOL enabled) {
  NSString *now = [NSString stringWithContentsOfFile:nivoRetinaStamp() encoding:NSUTF8StringEncoding error:nil];
  return ![now isEqualToString:enabled ? @"y" : @"n"] && nivoFindPrefixProc(^BOOL(NSString *exe) { (void)exe; return YES; }, nil) != 0;
}

// The caller makes sure that no game is running. NO: something did not close.
static BOOL nivoSetRetinaMode(NSString *wine, BOOL enabled) {
  if (nivoRetinaNeedsRestart(enabled) && !nivoStopPrefix(wine)) return NO;
  NSString *v = enabled ? @"y" : @"n";
  BOOL known = [[NSString stringWithContentsOfFile:nivoRetinaStamp() encoding:NSUTF8StringEncoding error:nil] isEqualToString:v];
  nivoRunWine(wine, @[@"reg", @"add", @"HKCU\\Software\\Wine\\Mac Driver", @"/v", @"RetinaMode", @"/t", @"REG_SZ", @"/d", v, @"/f", @"/reg:64"]);
  if (known) return YES;
  nivoStopPrefix(wine);   // `reg` itself started Wine with the old setting
  [v writeToFile:nivoRetinaStamp() atomically:YES encoding:NSUTF8StringEncoding error:nil];
  return YES;
}

#include "controller.h"

static void nivoInitPrefixIfNeeded(NSString *wine) {
  if (!nivoPrefixAvailable(nil)) return;
  NSString *sysReg = [nivoPrefixDir() stringByAppendingPathComponent:@"system.reg"];
  if ([[NSFileManager defaultManager] fileExistsAtPath:sysReg]) return;
  if ([wine hasPrefix:[nivoInstalledWineDir() stringByAppendingString:@"/"]]) {
    nivoFixWineNtdll();
    nivoSyncNcrypt();   // wineboot copies it into the new folder
  }
  // No server yet: if it makes the folder first, Wine does not set up its services.
  NSTask *boot = [[NSTask alloc] init];
  boot.executableURL = [NSURL fileURLWithPath:wine];
  boot.arguments = @[@"wineboot", @"--init"];
  NSMutableDictionary *env = [NSProcessInfo.processInfo.environment mutableCopy];
  env[@"WINEPREFIX"] = nivoPrefixDir();
  env[@"WINEDEBUG"] = @"-all";
  boot.environment = env;
  boot.standardOutput = [NSFileHandle fileHandleWithNullDevice];
  boot.standardError = [NSFileHandle fileHandleWithNullDevice];
  if ([boot launchAndReturnError:nil]) [boot waitUntilExit];
  nivoStopPrefix(wine);   // wineboot started Wine's own server
  nivoStartWineServer(wine);
}

static NSString *nivoEnsureSteamSetup(NSString * __autoreleasing *outErr);

static BOOL nivoInstallSteamInPrefix(NSString * __autoreleasing *outErr) {
  if (!nivoPrefixAvailable(outErr)) return NO;
  nivoEnsureDirs();
  NSString *wine = nivoFindWine();
  if (!wine) {
    if (outErr) *outErr = @"Mach9 Wine not found.";
    return NO;
  }
  nivoInitPrefixIfNeeded(wine);
  nivoSyncControllerModeInPrefix(wine, nivoControllerMode(nivoLoadConfig()), NULL);
  NSString *installer = nivoEnsureSteamSetup(outErr);
  if (!installer) return NO;
  nivoSetRetinaMode(wine, NO);   // readable text
  nivoStartWineServer(wine);
  NSTask *t = [[NSTask alloc] init];
  t.executableURL = [NSURL fileURLWithPath:wine];
  t.arguments = @[nivoPosixToWinePath(installer)];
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

// Valve's SteamSetup.exe, downloaded once into NivoVK's folder and checked to be a Windows program.
static NSString *nivoEnsureSteamSetup(NSString * __autoreleasing *outErr) {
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
      return nil;
    }
    [dl waitUntilExit];
    if (dl.terminationStatus != 0 || !nivoCheckPEDll(part, NULL)) {
      [[NSFileManager defaultManager] removeItemAtPath:part error:nil];
      if (outErr) *outErr = @"Failed to download valid SteamSetup.exe from Valve CDN.";
      return nil;
    }
    rename(part.UTF8String, installer.UTF8String);
  }
  return installer;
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
  NSString *exe = nil, *bare = nil;
  NSMutableDictionary *env = [NSMutableDictionary dictionary];
  while (p < end) {
    size_t len = strnlen(p, (size_t)(end - p));
    if (len > 0) {
      NSString *str = [[NSString alloc] initWithBytes:p length:len encoding:NSUTF8StringEncoding];
      if (!exe && len > 3 && isalpha((unsigned char)p[0]) && p[1] == ':' && (p[2] == '\\' || p[2] == '/')) {
        exe = [str stringByReplacingOccurrencesOfString:@"/" withString:@"\\"];   // Epic starts games with C:/…
      } else if (!bare && str.length > 4 && [str.lowercaseString hasSuffix:@".exe"] && [str rangeOfString:@"="].location == NSNotFound) {
        bare = str;   // started by its Mac path, or by its name from its own folder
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
  if (outExe) *outExe = exe ?: [bare hasPrefix:@"/"] ? nivoPosixToWinePath(bare) : bare;
  if (outEnv) *outEnv = env;
  return YES;
}


// First process in the NivoVK prefix whose Windows program path matches; its environment in outEnv.
static pid_t nivoFindWineProc(NSString *prefix, NivoProcMatch match, NSDictionary * __autoreleasing *outEnv) {
  int n = proc_listallpids(NULL, 0);
  if (n <= 0) return 0;
  pid_t *pids = calloc((size_t)n + 64, sizeof(pid_t));
  if (!pids) return 0;
  n = proc_listallpids(pids, (int)(((size_t)n + 64) * sizeof(pid_t)));
  uid_t me = getuid();
  pid_t found = 0;
  for (int i = 0; i < n && !found; i++) {
    struct proc_bsdshortinfo bi;
    if (proc_pidinfo(pids[i], PROC_PIDT_SHORTBSDINFO, 0, &bi, sizeof(bi)) != sizeof(bi) || bi.pbsi_uid != me) continue;
    NSString *exe = nil;
    NSDictionary *env = nil;
    if (!nivoProcInfo(pids[i], &exe, &env) || !exe) continue;
    NSString *wp = env[@"WINEPREFIX"];
    if (!wp || (prefix && ![[wp stringByStandardizingPath] isEqualToString:prefix])) continue;
    if (match(exe)) { found = pids[i]; if (outEnv) *outEnv = env; }
  }
  free(pids);
  return found;
}

static pid_t nivoFindPrefixProc(NivoProcMatch match, NSDictionary * __autoreleasing *outEnv) {
  return nivoFindWineProc([nivoPrefixDir() stringByStandardizingPath], match, outEnv);
}

// ---- Metal's compiled shaders ---------------------------------------------------------------
// Every game has its own folder (src/winemac/game_name.m). Before 0.5.1 all of them shared the one macOS keeps for the
// Wine loader, which a separate copy of Mach9 uses too.

static NSString *nivoUserCacheDir(void) {
  char base[PATH_MAX];
  size_t n = confstr(_CS_DARWIN_USER_CACHE_DIR, base, sizeof(base));
  return n && n <= sizeof(base) ? @(base) : nil;
}

static NSString *nivoShaderCacheDir(void) { return [nivoUserCacheDir() stringByAppendingPathComponent:@"io.nivovk.shaders"]; }
static NSString *nivoOldShaderCacheDir(void) { return [nivoUserCacheDir() stringByAppendingPathComponent:@"app.mach9.loader/com.apple.metal"]; }

// What a folder takes on the disk. Links are not followed.
static unsigned long long nivoDiskUse(NSString *dir) {
  if (!dir) return 0;
  unsigned long long sum = 0;
  for (NSURL *u in [NSFileManager.defaultManager enumeratorAtURL:[NSURL fileURLWithPath:dir]
                                      includingPropertiesForKeys:@[NSURLTotalFileAllocatedSizeKey] options:0 errorHandler:nil]) {
    NSNumber *size = nil;
    if ([u getResourceValue:&size forKey:NSURLTotalFileAllocatedSizeKey error:nil]) sum += size.unsignedLongLongValue;
  }
  return sum;
}

// Deletes the old shared folder, unless a Windows program (NivoVK's or another Mach9's) may have it open.
__attribute__((unused)) static BOOL nivoDeleteOldShaderCache(NSString *dir, NSString * __autoreleasing *outMsg) {
  if (nivoFindWineProc(nil, ^BOOL(NSString *exe) { (void)exe; return YES; }, nil)) {
    if (outMsg) *outMsg = @"A Windows program is still running. Quit your game, Steam and the other store apps first.";
    return NO;
  }
  NSError *err = nil;
  NSString *type = [NSFileManager.defaultManager attributesOfItemAtPath:dir ?: @"" error:nil][NSFileType];
  if (!type) return YES;
  if (![type isEqualToString:NSFileTypeDirectory]) {
    if (outMsg) *outMsg = @"The cache is not a normal folder, so NivoVK left it alone.";
    return NO;
  }
  if ([NSFileManager.defaultManager removeItemAtPath:dir error:&err]) return YES;
  if (outMsg) *outMsg = err.localizedDescription;
  return NO;
}

static pid_t nivoFindSteam(NSDictionary * __autoreleasing *outEnv) {
  return nivoFindPrefixProc(^BOOL(NSString *exe) {
    return [exe.lowercaseString hasSuffix:@"\\steam\\steam.exe"];
  }, outEnv);
}

// An open store app other than Steam.
static pid_t nivoFindStoreApp(void) {
  return nivoFindPrefixProc(^BOOL(NSString *exe) { return nivo_is_store_app(exe.UTF8String); }, nil);
}

// Exact executable match for a custom local .exe (used for companion apps that may live inside
// another running game's directory, where nivoFindLocalGame's folder-prefix match would collide).
static pid_t nivoFindLocalExeExact(NSString *exePath) {
  if (![exePath isKindOfClass:NSString.class] || !exePath.length) return 0;
  NSString *wantWin = nivoPosixToWinePath(exePath).lowercaseString.precomposedStringWithCanonicalMapping;
  if (!wantWin.length) return 0;
  return nivoFindPrefixProc(^BOOL(NSString *exe) {
    NSString *e = exe.lowercaseString.precomposedStringWithCanonicalMapping;
    return [e isEqualToString:wantWin];
  }, nil);
}

// Only user-added custom .exe entries (local-*, never GOG/store/Epic/Battle.net) may launch
// as companion apps alongside an already-running game.
static BOOL nivoCanLaunchAsCompanion(NSString *appid, NSDictionary *local) {
  return [appid hasPrefix:@"local-"] && local &&
         [local[@"exe"] isKindOfClass:NSString.class] && [local[@"exe"] length] &&
         !nivoIsStoreApp(local) && !local[@"epic"] && !local[@"bnet"];
}

// A game without Steam: any program in its folder, so a game that its own launcher starts counts too.
// nil = any of them. An open store app is no game, but what it has started from its games folder is.
static pid_t nivoFindLocalGame(NSDictionary *game) {
  NSMutableArray<NSString *> *dirs = [NSMutableArray array];
  if (!game)
    for (NSString *d in @[@"gog galaxy\\games\\", @"ubisoft\\ubisoft game launcher\\games\\", @"ea games\\"])
      for (NSString *p in @[@"c:\\program files\\", @"c:\\program files (x86)\\"]) [dirs addObject:[p stringByAppendingString:d]];
  for (NSDictionary *g in game ? @[game] : nivoScanLocalGames())
    if (game || !nivoIsStoreApp(g)) [dirs addObject:[nivoPosixToWinePath(g[@"dir"]) stringByAppendingString:@"\\"].lowercaseString.precomposedStringWithCanonicalMapping];
  if (!dirs.count) return 0;
  return nivoFindPrefixProc(^BOOL(NSString *exe) {
    NSString *e = exe.lowercaseString.precomposedStringWithCanonicalMapping;
    for (NSString *d in dirs) if ([e hasPrefix:d]) return YES;
    return NO;
  }, nil);
}

// Any game started from a Steam library in the prefix (installdir "" = any game, also those without Steam).
static pid_t nivoFindGame(NSString *installdir) {
  pid_t local = installdir.length ? 0 : nivoFindLocalGame(nil);
  if (local) return local;
  NSString *want = installdir.length
    ? [[NSString stringWithFormat:@"\\steamapps\\common\\%@\\", installdir] lowercaseString]
    : @"\\steamapps\\common\\";
  return nivoFindPrefixProc(^BOOL(NSString *exe) {
    return [exe.lowercaseString rangeOfString:want].location != NSNotFound;
  }, nil);
}

// Steam's own record of the game processes it starts and sees end. NivoVK only reads it.
static NSString *nivoSteamProcessLog(void) {
  return [nivoPrefixDir() stringByAppendingPathComponent:@"drive_c/Program Files (x86)/Steam/logs/gameprocess_log.txt"];
}

static unsigned long long nivoFileSize(NSString *path) {
  return [[NSFileManager.defaultManager attributesOfItemAtPath:path error:nil] fileSize];
}

// YES when the log, read from `from`, shows that the game started and that all its processes ended again.
static BOOL nivoGameEndedInLog(NSString *path, unsigned long long from, NSString *appid) {
  NSFileHandle *f = [NSFileHandle fileHandleForReadingAtPath:path];
  if (!f || !appid.length) return NO;
  if (from > nivoFileSize(path)) from = 0;   // Steam started a new file
  NSData *d = [f seekToOffset:from error:nil] ? [f readDataToEndOfFileAndReturnError:nil] : nil;
  [f closeAndReturnError:nil];
  NSString *txt = d ? [[NSString alloc] initWithData:d encoding:NSISOLatin1StringEncoding] : nil;
  NSString *add = [NSString stringWithFormat:@"AppID %@ adding PID ", appid];
  NSString *end = [NSString stringWithFormat:@"AppID %@ no longer tracking PID ", appid];
  NSMutableSet<NSNumber *> *alive = [NSMutableSet set];
  BOOL seen = NO;
  for (NSString *line in [txt componentsSeparatedByString:@"\n"]) {
    NSRange a = [line rangeOfString:add], e = [line rangeOfString:end];
    if (a.location != NSNotFound) { seen = YES; [alive addObject:@([line substringFromIndex:NSMaxRange(a)].intValue)]; }
    else if (e.location != NSNotFound) [alive removeObject:@([line substringFromIndex:NSMaxRange(e)].intValue)];
  }
  return seen && !alive.count;
}

// The variables NivoVK sets for a game. A running Steam passes its own copy of these to every game it
// starts, so they must match what this launch wants.
static BOOL nivoIsManagedEnvKey(NSString *k) {
  for (NSString *pre in @[@"MESA_KK_", @"FSR4_", @"NVLAYER_", @"NGXSTUB_", @"MTL_HUD_", @"NIVOVK_"])
    if ([k hasPrefix:pre]) return YES;
  return [@[@"VK_DRIVER_FILES", @"VK_LAYER_PATH", @"VK_INSTANCE_LAYERS", @"WINE_COMPATDB",
            @"DXMT_CONFIG", @"WINEDLLOVERRIDES", @"WINEDLLPATH", @"D3DM_MTL4", @"D3DM_ENABLE_METALFX",
            @"NIVOVK_D3DM_MAKO_LIB", @"MESA_SHADER_CACHE_MAX_SIZE", @"WINEDEBUG",
            @"VK_LOADER_DEBUG", @"DXVK_LOG_LEVEL", @"VKD3D_DEBUG",
            @"DXVK_FRAME_RATE", @"VKD3D_FRAME_RATE", @"WINE_CPU_TOPOLOGY", @"WINE_VIRTUAL_DESKTOP"] containsObject:k];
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

// Whether a Windows program is part of Wine, Steam or a store app, or only works in the background. Anything else can be
// a game, also one that NivoVK doesn't list (Battle.net and Rockstar games).
static BOOL nivoIsHelperProgram(NSString *exe) {
  NSString *e = exe.lowercaseString;
  if ([e hasPrefix:@"c:\\windows\\"] || [e hasPrefix:@"c:\\programdata\\"] || nivo_is_store_app(e.UTF8String)) return YES;
  for (NSString *d in @[@"\\steamapps\\common\\", @"\\gog galaxy\\games\\", @"\\ubisoft game launcher\\games\\"])
    if ([e containsString:d]) return NO;
  for (NSString *d in @[@"\\appdata\\", @"\\common files\\", @"\\microsoft gameinput\\", @"\\microsoft\\edge", @"\\easyanticheat", @"\\steam\\", @"\\epic games\\launcher\\",
                         @"\\epic games\\epic online services\\", @"\\gog galaxy\\", @"\\gog.com\\", @"\\battle.net\\", @"\\electronic arts\\",
                         @"\\ubisoft game launcher\\", @"\\rockstar games\\launcher\\", @"\\rockstar games\\social club\\"])
    if ([e containsString:d]) return YES;
  // A bare name says nothing about the folder: Wine's own programs are in system32
  if (![e containsString:@"\\"]) return [NSFileManager.defaultManager fileExistsAtPath:[nivoPrefixDir() stringByAppendingFormat:@"/drive_c/windows/system32/%@", e]];
  return NO;
}

// The name of a program that may be a game, or nil when none is running.
static NSString *nivoOpenProgram(void) {
  __block NSString *name = nil;
  nivoFindPrefixProc(^BOOL(NSString *exe) {
    if (nivoIsHelperProgram(exe)) return NO;
    name = [exe componentsSeparatedByString:@"\\"].lastObject;
    return YES;
  }, nil);
  return name;
}

static NSString *nivoStoreEnvFile(void) { return [nivoSupportDir() stringByAppendingPathComponent:@"active_store.plist"]; }

static BOOL nivoInstallerOpen;   // one that this program started: see nivoRunInstaller

// Why nivoStopPrefix returned NO.
static NSString *nivoWhyStillOpen(void) {
  if (nivoInstallerOpen) return @"Finish or close the installer first, then try again.";
  NSString *open = nivoOpenProgram();
  return open ? [NSString stringWithFormat:@"%@ is still running and would be closed. Quit it first, then try again.", open]
              : @"Steam or a store app did not close. Quit it, then try again.";
}

// Ends every program in the prefix: Steam and the store apps are asked first, so they can save. Does nothing while an
// installer or something that may be a game is open.
static BOOL nivoStopPrefix(NSString *wine) {
  if (nivoInstallerOpen || nivoOpenProgram()) return NO;
  if (nivoFindSteam(nil) && !nivoShutdownSteam(wine)) return NO;
  NSMutableDictionary *env = [NSProcessInfo.processInfo.environment mutableCopy];
  env[@"WINEPREFIX"] = nivoPrefixDir();
  env[@"WINEDEBUG"] = @"-all";
  if (nivoFindStoreApp()) {
    NSTask *t = [[NSTask alloc] init];
    t.executableURL = [NSURL fileURLWithPath:wine];
    t.arguments = @[@"wineboot", @"-e"];
    t.environment = env;
    t.standardOutput = t.standardError = [NSFileHandle fileHandleWithNullDevice];
    // GOG Galaxy only hides its window when asked to close, and wineboot would wait for it for minutes.
    if ([t launchAndReturnError:nil]) for (int i = 0; i < 24 && t.running; i++) usleep(500000);
  }
  [NSFileManager.defaultManager removeItemAtPath:nivoStoreEnvFile() error:nil];
  NSString *ws = [wine.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"wineserver"];
  nivoRunTask(ws, @[@"-k"], env, nil);
  // Wait briefly for wineserver (including nivovk-wineserver, which nivoProcInfo does not list)
  // to finish flushing system.reg before the next launch or registry update.
  NSTask *waitWs = [[NSTask alloc] init];
  waitWs.executableURL = [NSURL fileURLWithPath:ws];
  waitWs.arguments = @[@"-w"];
  waitWs.environment = env;
  waitWs.standardOutput = waitWs.standardError = [NSFileHandle fileHandleWithNullDevice];
  if ([waitWs launchAndReturnError:nil]) {
    for (int i = 0; i < 20 && waitWs.running; i++) usleep(250000);
    if (waitWs.running) [waitWs terminate];
  }
  for (int i = 0; i < 40; i++) {
    if (!nivoFindPrefixProc(^BOOL(NSString *exe) { (void)exe; return YES; }, nil)) { usleep(500000); return YES; }
    usleep(500000);
  }
  return NO;
}

// Steam draws its window black under Mach9 when its web views render in software, which is what Steam's
// "Enable GPU accelerated rendering in web views" set to off does (nivovk issue #2). Steam keeps that
// setting as GPUAccelWebViewsV3 in HKCU\Software\Valve\Steam; turn it back on before Steam starts.
static void nivoSteamKeepGpuWebViews(NSString *wine) {
  NSString *s = [NSString stringWithContentsOfFile:[nivoPrefixDir() stringByAppendingPathComponent:@"user.reg"]
                                          encoding:NSUTF8StringEncoding error:nil];
  NSRange h = s ? [s rangeOfString:@"\n[Software\\\\Valve\\\\Steam]"] : NSMakeRange(NSNotFound, 0);
  if (h.location == NSNotFound) return;
  NSUInteger from = NSMaxRange(h);
  NSRange next = [s rangeOfString:@"\n[" options:0 range:NSMakeRange(from, s.length - from)];
  NSUInteger end = next.location == NSNotFound ? s.length : next.location;
  if ([s rangeOfString:@"\"GPUAccelWebViewsV3\"=dword:00000000" options:0 range:NSMakeRange(from, end - from)].location == NSNotFound)
    return;
  fprintf(stderr, "nivovk: turning Steam's GPU accelerated web views back on (Steam's window is black without them)\n");
  NSMutableDictionary *env = [NSProcessInfo.processInfo.environment mutableCopy];
  env[@"WINEPREFIX"] = nivoPrefixDir();
  env[@"WINEDEBUG"] = @"-all";
  nivoRunTask(wine, @[@"reg", @"add", @"HKCU\\Software\\Valve\\Steam", @"/v", @"GPUAccelWebViewsV3",
                      @"/t", @"REG_DWORD", @"/d", @"1", @"/f"], env, nil);
}

// Reinstall the Steam client in the prefix. Kept: installed games (steamapps), each account's game settings,
// launch options and saves (userdata) and the library folder list. Reset: Steam's own settings (config/ and
// HKCU\Software\Valve\Steam), so Steam asks to sign in again. The old client stays in
// "Steam.before-reinstall" until the next reinstall; if the installer fails, everything is put back.
static BOOL nivoReinstallSteam(NSString * __autoreleasing *outErr) {
  if (!nivoPrefixAvailable(outErr)) return NO;
  NSString *wine = nivoFindWine();
  if (!wine) {
    if (outErr) *outErr = @"Mach9 Wine not found. Run `nivovk setup` first.";
    return NO;
  }
  if (nivoFindGame(@"")) {
    if (outErr) *outErr = @"A game is running. Quit it first, then reinstall Steam.";
    return NO;
  }
  if (nivoFindSteam(nil) && !nivoShutdownSteam(wine)) {
    if (outErr) *outErr = @"Steam did not close. Quit Steam (Steam ▸ Exit), then try again.";
    return NO;
  }
  NSString *setup = nivoEnsureSteamSetup(outErr);
  if (!setup) return NO;
  NSFileManager *fm = NSFileManager.defaultManager;
  NSString *steam = [nivoPrefixDir() stringByAppendingPathComponent:@"drive_c/Program Files (x86)/Steam"];
  NSString *old = [steam stringByAppendingString:@".before-reinstall"];
  NSArray<NSString *> *keep = @[@"steamapps", @"userdata", @"config/libraryfolders.vdf"];
  BOOL had = [fm fileExistsAtPath:steam];
  if (had) {
    [fm removeItemAtPath:old error:nil];
    NSError *e = nil;
    if (![fm moveItemAtPath:steam toPath:old error:&e]) {
      if (outErr) *outErr = e.localizedDescription;
      return NO;
    }
    [fm createDirectoryAtPath:[steam stringByAppendingPathComponent:@"config"] withIntermediateDirectories:YES attributes:nil error:nil];
    for (NSString *k in keep)
      if ([fm fileExistsAtPath:[old stringByAppendingPathComponent:k]])
        [fm moveItemAtPath:[old stringByAppendingPathComponent:k] toPath:[steam stringByAppendingPathComponent:k] error:nil];
  }
  NSMutableDictionary *env = [NSProcessInfo.processInfo.environment mutableCopy];
  env[@"WINEPREFIX"] = nivoPrefixDir();
  env[@"WINEDEBUG"] = @"-all";
  nivoRunTask(wine, @[@"reg", @"delete", @"HKCU\\Software\\Valve\\Steam", @"/f"], env, nil);
  nivoSetRetinaMode(wine, NO);
  nivoRunTask(wine, @[setup, @"/S"], env, nil);
  if ([fm fileExistsAtPath:[steam stringByAppendingPathComponent:@"steam.exe"]]) return YES;
  if (had) {
    for (NSString *k in keep)
      if ([fm fileExistsAtPath:[steam stringByAppendingPathComponent:k]])
        [fm moveItemAtPath:[steam stringByAppendingPathComponent:k] toPath:[old stringByAppendingPathComponent:k] error:nil];
    [fm removeItemAtPath:steam error:nil];
    [fm moveItemAtPath:old toPath:steam error:nil];
  }
  if (outErr) *outErr = @"Steam's installer did not finish. Your Steam folder was put back as it was.";
  return NO;
}

static NSString *nivoInstallDirFor(NSString *appid);

// The saved choices as the launch can really carry them out, which is also what the Launcher shows. A choice
// whose add-on is missing stays saved but counts as the default, and Mach9's own driver has none of
// NivoVK's extras.
static NSDictionary *nivoEffectiveProfile(NSDictionary *profile) {
  NSMutableDictionary *p = [profile ?: @{} mutableCopy];
  if ([p[@"gfx_backend"] isEqual:@"d3dmetal"] && !nivoHasGptk4D3DMetal()) p[@"gfx_backend"] = @"auto";
  if ([[p[@"cpu_emu"] ?: @"crossarch" lowercaseString] isEqualToString:@"crossarch"] && !nivoHasGptk4CrossArch()) p[@"cpu_emu"] = @"fex";
  if ([p[@"gfx_backend"] isEqual:@"mach9_kk"] || [p[@"gfx_backend"] isEqual:@"wined3d"]) {
    p[@"hdr_linear"] = p[@"dlss_hook"] = p[@"mako_fg"] = @NO;
    if ([p[@"gfx_backend"] isEqual:@"mach9_kk"]) {
      p[@"shader_compiler"] = @"msl";
      p[@"mem_guard"] = @"off";
      p[@"spatial_upscale"] = @"off";
    }
  }
  return p;
}

static void nivoPrintDoctor(FILE *o, BOOL listGames);
static NSComparisonResult nivoCompareSemver(NSString *a, NSString *b);
#include "report.h"
#include "compat.h"

static uint64_t nivoRecommendedWorkingSetMB(void) {
  static dispatch_once_t once;
  static uint64_t wsMB = 0;
  dispatch_once(&once, ^{
    void *metal = dlopen("/System/Library/Frameworks/Metal.framework/Metal", RTLD_LAZY);
    typedef CFTypeRef (*create_dev_fn)(void);
    create_dev_fn fn = metal ? (create_dev_fn)dlsym(metal, "MTLCreateSystemDefaultDevice") : NULL;
    if (fn) {
      id dev = CFBridgingRelease(fn());
      if (dev) {
        uint64_t bytes = ((uint64_t (*)(id, SEL))objc_msgSend)(dev, @selector(recommendedMaxWorkingSetSize));
        wsMB = bytes >> 20;
      }
    }
    if (wsMB == 0) {
      uint64_t ramMB = NSProcessInfo.processInfo.physicalMemory >> 20;
      wsMB = (ramMB * 67) / 100;
    }
  });
  return wsMB;
}

static uint64_t nivoMemoryGuardBudgetMB(NSDictionary *profile) {
  if ([profile[@"gfx_backend"] isEqual:@"mach9_kk"]) return 0;
  uint64_t ramMB = NSProcessInfo.processInfo.physicalMemory >> 20;
  uint64_t wsMB = nivoRecommendedWorkingSetMB();
  NSString *mode = [(profile[@"mem_guard"] ?: @"off") lowercaseString];
  if ([mode isEqualToString:@"off"] || [mode isEqualToString:@"trim"]) return 0;
  uint64_t capMB = 0;
  if ([mode isEqualToString:@"auto"]) {
    if (ramMB >= 20480) return 0; // Off by default on >=24 GB Macs
    // 85% of Metal's recommended working set keeps 8–16 GB Macs out of swap.
    capMB = (wsMB * 85) / 100;
    if (capMB < 2048) capMB = MIN(wsMB, 2048ULL);
    return capMB;
  }
  if ([mode isEqualToString:@"6gb"]) capMB = 6144;
  else if ([mode isEqualToString:@"8gb"]) capMB = 8192;
  else if ([mode isEqualToString:@"10gb"]) capMB = 10240;
  else if ([mode isEqualToString:@"12gb"]) capMB = 12288;
  else if ([mode isEqualToString:@"16gb"]) capMB = 16384;
  if (capMB > 0 && wsMB > 0 && capMB >= wsMB) capMB = wsMB;
  return capMB;
}

// Sets or clears per-executable Windows version in HKCU\Software\Wine\AppDefaults\<exe>\Version.
// Avoids spawning `wine reg` when the exe already has the default (no custom AppDefaults entry).
static void nivoSyncWinVersionInPrefix(NSString *wine, NSString *exeName, NSString *winVer) {
  NSString *safeExe = nivoSanitizeExeName(exeName);
  if (!wine.length || !safeExe.length) return;
  NSString *userReg = [nivoPrefixDir() stringByAppendingPathComponent:@"user.reg"];
  NSString *section = [NSString stringWithFormat:@"[Software\\\\Wine\\\\AppDefaults\\\\%@]", safeExe];
  NSString *key = [NSString stringWithFormat:@"HKCU\\Software\\Wine\\AppDefaults\\%@", safeExe];
  if (nivoIsValidWinVersion(winVer)) {
    nivoRunWine(wine, @[@"reg", @"add", key, @"/v", @"Version", @"/t", @"REG_SZ", @"/d", winVer, @"/f"]);
  } else {
    NSString *regTxt = [NSString stringWithContentsOfFile:userReg encoding:NSUTF8StringEncoding error:nil];
    if (regTxt && [regTxt rangeOfString:section options:NSCaseInsensitiveSearch].location != NSNotFound) {
      nivoRunWine(wine, @[@"reg", @"delete", key, @"/v", @"Version", @"/f"]);
    }
  }
}

// Minimal, allowlisted companion-app launcher: starts a local .exe inside the already-running
// bottle's wineserver without mutating the prefix (Retina/controller/CPU/system32/DXMT/NGX),
// without restarting Steam, without touching active_name/active_backend/ctrl.txt, and without
// attaching heavy game-only hooks (MAKO FG, FSR 4, Memory Guard, HUD, Watch).
static BOOL nivoLaunchCompanionLocalGame(NSString *appid, NSDictionary *local, NSDictionary *profile,
                                         NSString * __autoreleasing *outErr) {
  NSString *wine = nivoFindWine();
  NSString *icd = nivoFindKKIcd();
  if (!wine) { if (outErr) *outErr = @"Mach9 Wine not found. Run `nivovk setup` first."; return NO; }
  if (!icd) { if (outErr) *outErr = @"KosmicKrisp ICD not found. Reinstall nivovk via Homebrew."; return NO; }
  if (nivoFindLocalExeExact(local[@"exe"]) != 0) {
    if (outErr) *outErr = [NSString stringWithFormat:@"%@ is already running.", local[@"name"] ?: @"This app"];
    return NO;
  }

  profile = nivoEffectiveProfile(profile);
  NSString *gfx = profile[@"gfx_backend"] ?: @"auto";
  NSString *activeIcd = [gfx isEqualToString:@"mach9_kk"] ? nivoFindMach9KKIcd() : icd;
  if (!activeIcd) activeIcd = icd;

  NSMutableDictionary<NSString *, NSString *> *env = [NSMutableDictionary dictionary];
  NSDictionary<NSString *, NSString *> *base = NSProcessInfo.processInfo.environment;
  static NSArray<NSString *> *kCompanionBaseEnvKeys;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    kCompanionBaseEnvKeys = @[@"HOME", @"USER", @"LOGNAME", @"PATH", @"TMPDIR", @"LANG", @"LC_ALL", @"LC_CTYPE", @"SHELL",
                              @"WINEESYNC", @"WINEMSYNC", @"WINEFSYNC"];
  });
  for (NSString *k in kCompanionBaseEnvKeys) {
    if (base[k]) env[k] = base[k];
  }
  env[@"WINEPREFIX"] = nivoPrefixDir();
  env[@"VK_DRIVER_FILES"] = activeIcd;
  env[@"NIVOVK_HOME"] = nivoSupportDir();
  if ([gfx isEqualToString:@"auto"] &&
      [[profile[@"shader_compiler"] ?: @"air" lowercaseString] isEqualToString:@"air"])
    env[@"MESA_KK_AIR"] = @"1";

  NSString *userDlls = nivoSanitizeDllOverrides(profile[@"dll_overrides"]);
  if (userDlls.length) {
    env[@"WINEDLLOVERRIDES"] = nivoMergeDllOverrides(env[@"WINEDLLOVERRIDES"], userDlls);
  }
  nivoBlockEpicOverlay(env);

  NSTask *g = [[NSTask alloc] init];
  g.executableURL = [NSURL fileURLWithPath:wine];
  g.arguments = [[@[nivoPosixToWinePath(local[@"exe"])] arrayByAddingObjectsFromArray:nivoSplitArgs(local[@"args"])]
                 arrayByAddingObjectsFromArray:nivoSplitArgs(profile[@"extra_args"] ?: @"")];
  g.environment = env;
  NSString *workdir = [local[@"workdir"] isKindOfClass:NSString.class] ? local[@"workdir"] : nil;
  if (workdir.length && [[NSFileManager defaultManager] fileExistsAtPath:workdir])
    g.currentDirectoryURL = [NSURL fileURLWithPath:workdir];
  NSError *e = nil;
  void (^started)(void) = nivoLogTask(g, local[@"name"], appid, profile);
  BOOL ok = [g launchAndReturnError:&e];
  started();
  if (!ok && outErr) *outErr = e.localizedDescription;
  return ok;
}

static BOOL nivoLaunchSteamOrGame(NSString *appid, NSDictionary *profile, NSString * __autoreleasing *outErr) {
  if (!nivoPrefixAvailable(outErr)) return NO;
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

  // The checks come first: what follows changes the prefix, which a running game would notice.
  NSDictionary *local = nivoLocalGame(appid);
  if (nivoIsLocalId(appid)) {
    if (!local) {
      if (outErr) *outErr = @"This game is not in NivoVK's list any more.";
      return NO;
    }
    if (![[NSFileManager defaultManager] fileExistsAtPath:local[@"exe"]]) {
      if (outErr) *outErr = [NSString stringWithFormat:@"%@ is missing. If the game is on an external disk, connect it. If you moved the game, add it again.", local[@"exe"]];
      return NO;
    }
  }
  NSDictionary *steamMeta = nil;
  if (!local && appid.length > 0) {
    for (NSDictionary *g in nivoScanSteamGames()) if ([g[@"appid"] isEqualToString:appid]) { steamMeta = g; break; }
  }
  // Direct launch: from here on the Steam game is started like a game without Steam.
  NSString *directRel = steamMeta ? nivoDirectExeChoice(profile) : nil;
  if (directRel) {
    NSString *exe = nivoResolveDirectExe(steamMeta[@"dir"], directRel);
    if (!exe) {
      if (outErr) *outErr = [NSString stringWithFormat:@"%@ is not in the game's folder any more. Choose it again under Direct launch, or turn Direct launch off.", directRel];
      return NO;
    }
    local = @{@"appid": appid, @"name": steamMeta[@"name"] ?: appid, @"exe": exe, @"dir": steamMeta[@"dir"],
              @"workdir": exe.stringByDeletingLastPathComponent, @"args": @""};
  }

  BOOL store = nivoIsStoreApp(local);
  BOOL game = nivoFindGame(@"") != 0;
  if (game && nivoCanLaunchAsCompanion(appid, local)) {
    return nivoLaunchCompanionLocalGame(appid, local, profile, outErr);
  }
  if (game && (local ? !store : appid.length > 0 && nivoFindLocalGame(nil) != 0)) {
    if (outErr) *outErr = @"Another game is still running. Quit it first, then press Play again.";
    return NO;
  }
  NSString *epic = local[@"epic"], *epicExe = epic ? nivoEpicExe() : nil;
  NSString *bnetCode = local[@"bnet"], *bnetExe = bnetCode ? nivoBattleNetExe() : nil;
  if ((epic && !epicExe) || (bnetCode && !bnetExe)) {
    if (outErr) *outErr = epic ? @"Epic Games Launcher is not installed." : @"Battle.net is not installed.";
    return NO;
  }
  if (local) {
    nivoEnsureDirs();
    nivoInitPrefixIfNeeded(wine);
  }

  NSString *steamExe = [nivoPrefixDir() stringByAppendingPathComponent:@"drive_c/Program Files (x86)/Steam/steam.exe"];
  if (!local && ![[NSFileManager defaultManager] fileExistsAtPath:steamExe]) {
    if (appid.length > 0) {
      if (outErr) *outErr = @"Steam is not installed yet — click Install Steam first.";
      return NO;
    }
    return nivoInstallSteamInPrefix(outErr);
  }

  // Peek one-shot "Watch the next game" state (disarmed only after launch succeeds).
  NSDictionary *watchOpts = nivoPeekWatchOptions(nivoSupportDir(), appid.length > 0 && !store);

  profile = nivoEffectiveProfile(profile);
  NSString *gfx = profile[@"gfx_backend"] ?: @"auto";
  NSString *activeIcd = [gfx isEqualToString:@"mach9_kk"] ? nivoFindMach9KKIcd() : icd;
  if (!activeIcd) {
    if (outErr) *outErr = @"The installed Wine has no graphics driver of its own. Choose another Graphics option for this game.";
    return NO;
  }
  NSString *older = nivoChosenDriver(profile);
  if (older && !(activeIcd = nivoOlderDriverIcd(older))) {
    if (outErr) *outErr = [NSString stringWithFormat:@"This game is set to the driver %@, which is not installed. Choose it again under Driver version, or choose Newest.", older];
    return NO;
  }

  // Sync controller mode before Retina so changing controller mode while Retina is unchanged does not
  // cause nivoSetRetinaMode's `reg add` to start Wine only for controller sync to stop it again.
  NSString *wantController = nivoControllerMode(nivoLoadConfig());
  if (!(game && !nivoControllerNeedsRestart(wantController))) {
    if (game) {
      if (outErr) *outErr = @"A game is still running with another controller setting. Quit it first, then try again.";
      return NO;
    }
    if (!nivoSyncControllerModeInPrefix(wine, wantController, outErr)) return NO;
  }

  // Steam and the store apps draw faster without Retina, and their text is too small to read with it.
  BOOL retina = (profile[@"retina"] == nil) ? (appid.length && !store) : [profile[@"retina"] boolValue];
  if (!(game && !nivoRetinaNeedsRestart(retina))) {
    if (game) {
      if (outErr) *outErr = @"A game is still running with another Retina setting. Quit it first, then try again.";
      return NO;
    }
    if (!nivoSetRetinaMode(wine, retina)) {
      if (outErr) *outErr = nivoWhyStillOpen();
      return NO;
    }
  }
  BOOL useCrossArch = [[profile[@"cpu_emu"] ?: @"crossarch" lowercaseString] isEqualToString:@"crossarch"];
  nivoSyncCpuEmuInPrefix(wine, useCrossArch);
  nivoSyncGameNames();
  if (appid.length > 0 && !store && !game) {
    NSString *targetExe = local[@"exe"] ?: (steamMeta ? nivoFindMainExeInDir(steamMeta[@"dir"]) : nil);
    NSString *winVer = [profile[@"win_version"] isKindOfClass:NSString.class] ? profile[@"win_version"] : @"";
    if (targetExe.length) nivoSyncWinVersionInPrefix(wine, targetExe, winVer);
  }
  NSString *why = nil;   // Epic itself works without it, so a failure doesn't stop the start
  if ((epic || (store && [local[@"exe"] isEqual:nivoEpicExe()])) && !nivoEnsureMono(wine, &why)) fprintf(stderr, "nivovk: %s\n", why.UTF8String);
  nivoMonoProblem = why;
  if (bnetCode || [appid isEqualToString:@"store-battlenet"]) nivoFixBattleNetPerms();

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
  // Steam passes its rules on to the game, so they name the game. Without Steam only the game and the
  // programs it starts see them, so they can apply to all of those.
  NSString *who = local ? @"*" : [@"steam:" stringByAppendingString:appid ?: @""];
  if ([gfx isEqualToString:@"wined3d"] && appid.length > 0) {
    env[@"WINE_COMPATDB"] = [NSString stringWithFormat:@"exe=%@;dxgi=wined3d;d3d9=wined3d", who];
  } else if (wantD3dMetal) {
    BOOL wantMfx = [profile[@"dlss_hook"] boolValue];
    // D3DMetal.framework is a native macOS framework that reads D3DM_* via Unix getenv(),
    // whereas WINE_COMPATDB's env= only writes to the Windows PEB environment block.
    // Setting D3DM_* in Unix env is safe for Steam/steamwebhelper because they stay on DXMT.
    env[@"D3DM_MTL4"] = [profile[@"metal3"] boolValue] ? @"0" : @"1";
    if (wantMfx) env[@"D3DM_ENABLE_METALFX"] = @"1";
    env[@"WINE_COMPATDB"] = wantMfx
      ? [NSString stringWithFormat:@"exe=%@;dxgi=wined3d;dll_overrides=nvapi64,nvngx,_nvngx=b", who]
      : [NSString stringWithFormat:@"exe=%@;dxgi=wined3d;dll_overrides=nvapi64=b", who];
  }
  // Keep store & secondary launchers (Ubisoft Connect, EA, Rockstar…) on Mach9's DXMT even when
  // launched by Steam with SteamAppId=<appid> inherited in their environment.
  if (wantD3dMetal || [gfx isEqualToString:@"wined3d"])
    for (size_t i = 0; i < sizeof(kStoreApps) / sizeof(*kStoreApps); i++)
      nivoAddCompatRule(env, [NSString stringWithFormat:@"exe=%s;dxgi=dxmt", kStoreApps[i].exe]);
  // Only with the log helper, which takes the sign-in data out. Without it Wine would print everything.
  BOOL wantNetLog = [profile[@"net_log"] boolValue] || (watchOpts && [watchOpts[kWatchKeyNetLog] boolValue]);
  if (appid.length > 0 && nivoKeepLogs && wantNetLog) {
    NSDictionary *about = local;
    if (!about) for (NSDictionary *g in nivoScanSteamGames()) if ([g[@"appid"] isEqual:appid]) about = g;
    NSArray *programs = nivoGamePrograms(about).allObjects;
    if (programs.count) {
      env[@"WINEDEBUG"] = nivoNetDebug(programs, env[@"WINEDEBUG"]);
      env[@(kNetLog)] = @"1";
    }
  }
  env[@"NIVOVK_HOME"] = nivoSupportDir();
  env[@"NIVOVK_LUTS_DIR"] = nivoLutsDir();
  env[@"MESA_KK_SLOW_FRAMES"] = nivoSlowFramesPath();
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
  }
  NSString *d3dmHook = nivoFindD3dmMakoLib();
  if (d3dmHook) env[@"NIVOVK_D3DM_MAKO_LIB"] = d3dmHook;
  NSString *fsrLib = nivoFindFsr4Lib();
  if (!fsrLib && [nivoLoadFsr4Meta()[@"source"] isEqualToString:@"download"] && [nivoFindFsr4Root() isEqual:nivoFsr4LegacyRoot()]) {
    NSString *bmsg = nil;
    if (nivoBuildFsr4Lib(nivoFsr4LegacyRoot(), &bmsg)) fsrLib = nivoFsr4LibPath();
    else fprintf(stderr, "nivovk: %s\n", bmsg.UTF8String);
  }
  if (fsrLib) env[@"MESA_KK_FSR4_LIB"] = fsrLib;

  NSString *hud = profile[@"hud"] ?: @"slim";
  if (store || epic || bnetCode) {   // only in the games that the store app starts: see src/winemac/game_name.m
    for (NSString *k in @[@"MTL_HUD_ENABLED", @"MTL_HUD_ELEMENTS"]) [env removeObjectForKey:k];
    if (![hud isEqualToString:@"off"]) env[@"NIVOVK_HUD"] = hud;
  } else if ([hud isEqualToString:@"slim"]) {
    env[@"MTL_HUD_ENABLED"] = @"1";
    env[@"MTL_HUD_ELEMENTS"] = @"fps";
  } else if ([hud isEqualToString:@"full"]) {
    env[@"MTL_HUD_ENABLED"] = @"1";
  }

  for (NSString *k in @[@"MESA_KK_MEM_GUARD", @"MESA_KK_VRAM_BUDGET_MB", @"MESA_KK_MEM_STATUS",
                        @"NIVOVK_MEM_GUARD", @"NIVOVK_VRAM_BUDGET_MB", @"NIVOVK_MEM_STATUS"])
    [env removeObjectForKey:k];
  NSString *mgMode = [(profile[@"mem_guard"] ?: @"off") lowercaseString];
  BOOL mgEnabled = ![gfx isEqualToString:@"mach9_kk"] && ![mgMode isEqualToString:@"off"];
  if (!mgEnabled) {
    [env removeObjectForKey:@"MESA_KK_VRAM_REPORT_HEAP"];
    [env removeObjectForKey:@"NIVOVK_VRAM_REPORT_HEAP"];
  } else {
    NSString *memStatusPath = [nivoSupportDir() stringByAppendingPathComponent:@"mem.txt"];
    uint64_t memBudgetMB = nivoMemoryGuardBudgetMB(profile);
    BOOL viaStore = (!local || store || epic || bnetCode);
    if (viaStore) {
      // Defer promotion to game_name.m so Steam / store helpers are never VRAM-capped or clobber mem.txt.
      env[@"NIVOVK_MEM_GUARD"] = @"1";
      if (memBudgetMB > 0) env[@"NIVOVK_VRAM_BUDGET_MB"] = [NSString stringWithFormat:@"%llu", (unsigned long long)memBudgetMB];
      env[@"NIVOVK_MEM_STATUS"] = memStatusPath;
    } else {
      env[@"NIVOVK_MEM_GUARD"] = @"1";
      env[@"MESA_KK_MEM_GUARD"] = @"1";
      if (memBudgetMB > 0) {
        NSString *mbStr = [NSString stringWithFormat:@"%llu", (unsigned long long)memBudgetMB];
        env[@"NIVOVK_VRAM_BUDGET_MB"] = mbStr;
        env[@"MESA_KK_VRAM_BUDGET_MB"] = mbStr;
      }
      env[@"NIVOVK_MEM_STATUS"] = memStatusPath;
      env[@"MESA_KK_MEM_STATUS"] = memStatusPath;
    }
  }
  // Hides ray tracing from the game. Only NivoVK's own Vulkan driver has this switch.
  // Also for Steam and the store apps, whose own windows can start any game. src/winemac/game_name.m gives it back to
  // the games that need it.
  if ([gfx isEqualToString:@"auto"] && ![profile[@"ray_tracing"] boolValue]) env[@"MESA_KK_RT"] = @"0";
  if ([profile[@"hdr_linear"] boolValue]) env[@"MESA_KK_HDR_LINEAR"] = @"1";
  // HDR brightness on Vulkan: the nits shown as normal white. The driver's 200 is right for Enshrouded; Path of
  // Exile 2 then looks about half as bright as on DirectX 12. Setting MESA_KK_EDR_WHITE yourself still wins.
  if (!getenv("MESA_KK_EDR_WHITE") && [appid isEqualToString:@"2694490"]) env[@"MESA_KK_EDR_WHITE"] = @"100";
  // KosmicKrisp's background compute pipeline compiler: Enshrouded only. In Path of Exile 2 it causes
  // 0.5-1 s freezes, and other games are untested. Setting MESA_KK_DEFERRED_CS yourself still wins.
  if (!getenv("MESA_KK_DEFERRED_CS") && [appid isEqualToString:@"1203620"])
    env[@"MESA_KK_DEFERRED_CS"] = @"1";
  if ([gfx isEqualToString:@"auto"] && [[profile[@"shader_compiler"] ?: @"air" lowercaseString] isEqualToString:@"air"]) env[@"MESA_KK_AIR"] = @"1";
  // The driver logs when a game shows no new frame for this many seconds, see "Freezes" in report.h
  if (!getenv("MESA_KK_FREEZE_LOG")) env[@"MESA_KK_FREEZE_LOG"] = @"15";
  // All games share the driver's shader cache, and Mesa's 1 GB default fills up after a few games or driver
  // versions: they then push out each other's shaders. Setting MESA_SHADER_CACHE_MAX_SIZE yourself still wins.
  NSString *spatial = [(profile[@"spatial_upscale"] ?: @"off") lowercaseString];
  BOOL spatialOn = [spatial isEqualToString:@"metalfx"] || [spatial isEqualToString:@"cas"];
  if (spatialOn) {
    env[@"MESA_KK_SPATIAL_UPSCALE"] = spatial;
  } else if (![gfx isEqualToString:@"mach9_kk"]) {
    // Allow live 1:1 CAS toggling in the Control Panel without changing swapchain extents.
    env[@"MESA_KK_SPATIAL_UPSCALE"] = @"ctrl";
  }
  if (!getenv("MESA_SHADER_CACHE_MAX_SIZE")) env[@"MESA_SHADER_CACHE_MAX_SIZE"] = @"4G";
  NSString *makoHost = nivoMakoHostPath();
  BOOL makoActive = NO;
  if ([profile[@"mako_fg"] boolValue] && makoHost) {
    if (nivoEnsureMakoAgent(makoHost)) {
      env[@"MESA_KK_MAKO_FG"] = @"1";
      // NivoFG 2x in KosmicKrisp (panel fg_engine=warp) runs on the same frame generation path.
      if (!getenv("MESA_KK_MFX_FG")) env[@"MESA_KK_MFX_FG"] = @"1";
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
      env[@"WINEDLLOVERRIDES"] = nivoMergeDllOverrides(env[@"WINEDLLOVERRIDES"], @"nvapi64=n");
    }

    NSString *xessDir = nivoFindXessDir();
    if (xessDir) {
      NSString *curPath = env[@"WINEDLLPATH"];
      env[@"WINEDLLPATH"] = curPath.length ? [NSString stringWithFormat:@"%@:%@", xessDir, curPath] : xessDir;
      nivoAddCompatRule(env, [NSString stringWithFormat:@"exe=%@;dll_overrides=libxess=b", who]);
      if (local) {
        for (size_t i = 0; i < sizeof(kStoreApps) / sizeof(*kStoreApps); i++)
          nivoAddCompatRule(env, [NSString stringWithFormat:@"exe=%s;dll_overrides=libxess=n", kStoreApps[i].exe]);
      }
    }

    NSString *fsrRoot = nivoFindFsr4Root();
    if (fsrRoot && (nivoLoadFsr4Meta() != nil || getenv("FSR4_ROOT") != nil)) {
      env[@"MESA_KK_FSR4"] = @"1";
      env[@"FSR4_ROOT"] = fsrRoot;
      if (!nivoFsr4IsModelRoot(fsrRoot)) {   // installed by an earlier NivoVK
        env[@"MESA_KK_ANR"] = @"1";
        env[@"FSR4_VERSION"] = @"4.1.2";
        env[@"FSR4_PROFILE"] = @"int8-lite";
        env[@"FSR4_COMPILE"] = nivoFsr4IsPrebuiltRoot(fsrRoot) ? @"0" : @"1";
        env[@"FSR4_REPLACE"] = @"0";  // let NivoVK's panel control MetalFX <-> FSR 4 toggling
        env[@"FSR4_RCAS"] = @"0";
        NSString *anrRt = [fsrRoot stringByAppendingPathComponent:@"build/anr_runtime_v20"];
        if ([[NSFileManager defaultManager] fileExistsAtPath:anrRt]) env[@"FSR4_ANR_RUNTIME"] = anrRt;
      }
    }
  }

  // Apply user DLL overrides, Compat controls, and Watch options,
  // then always enforce the Epic overlay block last so user overrides cannot re-enable the crash.
  nivoApplyCompatEnv(env, profile);
  nivoBlockEpicOverlay(env);
  if (directRel) env[@"SteamAppId"] = env[@"SteamGameId"] = appid;   // Steam's own names: the game then knows which one it is
  if (watchOpts) {
    nivoApplyWatchEnv(env, watchOpts);
    env[@"NIVOVK_WATCHED"] = @"1";
  }

  nivoDisableUbisoftOverlay();
  nivoWriteActivePrefix();
  if (local) {
    env[@"NIVOVK_GAME"] = @"1";   // see nivoEnsureDxmtWrapper
    nivoAddStoreRules(env);
    BOOL bnetWasRunning = NO;
    if (store || epic || bnetCode) {
      // Like Steam, an open store app hands its own settings to every game it starts.
      NSMutableDictionary *wanted = [NSMutableDictionary dictionary];
      for (NSString *k in env) if (nivoIsManagedEnvKey(k)) wanted[k] = env[k];
      BOOL storeRunning = nivoFindStoreApp() != 0;
      if (storeRunning && ![wanted isEqual:[NSDictionary dictionaryWithContentsOfFile:nivoStoreEnvFile()]]) {
        if (game) {
          if (outErr) *outErr = @"A game is still running with other NivoVK settings. Quit it first, then try again.";
          return NO;
        }
        fprintf(stderr, "nivovk: restarting the store app to apply these settings\n");
        if (!nivoStopPrefix(wine)) {
          if (outErr) *outErr = nivoWhyStillOpen();
          return NO;
        }
        storeRunning = NO;
      }
      bnetWasRunning = storeRunning && bnetCode != nil;
      [wanted writeToFile:nivoStoreEnvFile() atomically:YES];
    }
    [(NSString *)local[@"name"] writeToFile:[nivoSupportDir() stringByAppendingPathComponent:@"active_name"]   // for the panel
                                 atomically:YES encoding:NSUTF8StringEncoding error:nil];
    nivoSwitchGamePreset(appid);
    nivoSyncCtrlSpatial(spatial);
    [gfx writeToFile:[nivoSupportDir() stringByAppendingPathComponent:@"active_backend"]
          atomically:YES encoding:NSUTF8StringEncoding error:nil];
    nivoLaunchPanel(NO);
    nivoStartWineServer(wine);
    NSTask *g = [[NSTask alloc] init];
    g.executableURL = [NSURL fileURLWithPath:wine];
    if (epic) g.arguments = @[nivoPosixToWinePath(epicExe), epic];   // Epic adds the sign-in that its games ask for
    else if (bnetCode && bnetExe) g.arguments = @[nivoPosixToWinePath(bnetExe), [NSString stringWithFormat:@"--exec=launch %@", bnetCode]];
    else {
      NSArray<NSString *> *launchArgs = [[@[nivoPosixToWinePath(local[@"exe"])] arrayByAddingObjectsFromArray:nivoSplitArgs(local[@"args"])]
                    arrayByAddingObjectsFromArray:nivoSplitArgs(profile[@"extra_args"] ?: @"")];
      if ([env[@"NIVOVK_WINDOW_MODE"] isEqualToString:@"windowed"] && [env[@"WINE_VIRTUAL_DESKTOP"] length]) {
        NSString *desk = [NSString stringWithFormat:@"/desktop=NivoVK,%@", env[@"WINE_VIRTUAL_DESKTOP"]];
        launchArgs = [@[@"explorer", desk] arrayByAddingObjectsFromArray:launchArgs];
      }
      g.arguments = launchArgs;
    }
    g.environment = env;
    if (!epic && !bnetCode && [[NSFileManager defaultManager] fileExistsAtPath:local[@"workdir"]])
      g.currentDirectoryURL = [NSURL fileURLWithPath:local[@"workdir"]];
    NSError *e = nil;
    void (^started)(void) = nivoLogTask(g, local[@"name"], appid, profile);
    BOOL ok = [g launchAndReturnError:&e];
    started();
    if (ok) {
      if (watchOpts) nivoDisarmWatch(nivoSupportDir());
    } else if (outErr) {
      *outErr = e.localizedDescription;
    }
    // A cold Battle.net often drops --exec=launch while signing in; re-send it once Battle.net is ready.
    NSString *selfExe = [[NSBundle mainBundle] executablePath];
    if (ok && bnetCode && bnetExe && !bnetWasRunning && [local[@"dir"] length] && selfExe) {
      NSString *winDir = [nivoPosixToWinePath(local[@"dir"]) stringByAppendingString:@"\\"].lowercaseString.precomposedStringWithCanonicalMapping;
      NSTask *w = [[NSTask alloc] init];
      w.executableURL = [NSURL fileURLWithPath:selfExe];
      w.arguments = @[@"__watch-bnet", winDir, wine, nivoPosixToWinePath(bnetExe), [NSString stringWithFormat:@"--exec=launch %@", bnetCode]];
      w.environment = env;
      w.standardInput = [NSFileHandle fileHandleWithNullDevice];
      w.standardOutput = [NSFileHandle fileHandleWithNullDevice];
      w.standardError = [NSFileHandle fileHandleWithNullDevice];
      [w launchAndReturnError:nil];
    }
    return ok;
  }

  NSMutableArray<NSString *> *args = [NSMutableArray arrayWithObject:@"C:\\Program Files (x86)\\Steam\\steam.exe"];
  if (appid.length > 0) {
    [args addObject:@"-applaunch"];
    [args addObject:appid];
    NSString *extra = [profile[@"extra_args"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (extra.length > 0) {
      for (NSString *tok in [extra componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceCharacterSet]]) {
        // These make Steam's web views render in software, which shows as a black window (issue #2).
        if ([tok isEqualToString:@"-cef-disable-gpu"] || [tok isEqualToString:@"-cef-disable-gpu-compositing"]) continue;
        if (tok.length > 0) [args addObject:tok];
      }
    }
  }

  BOOL share = nivoSharesImages(nivoLoadConfig(), wine);
  if (share) env[kImageCacheEnv] = nivoSharedImagesDir();
  else [env removeObjectForKey:kImageCacheEnv];

  // A Steam that is already running hands every game its own environment, not ours. Restart it when
  // its NivoVK settings differ from this launch's (never while a game from the prefix is running).
  NSDictionary *runningEnv = nil;
  BOOL steamRunning = nivoFindSteam(&runningEnv) != 0;
  NSString *steamDir = [nivoPrefixDir() stringByAppendingPathComponent:@"drive_c/Program Files (x86)/Steam"];
  if (steamRunning) {
    NSArray *diff = nivoManagedEnvDiff(runningEnv, env);
    if (nivoSteamOverlayNeedsChange(steamDir, appid, profile)) diff = [diff arrayByAddingObject:@"Steam overlay"];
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
    nivoSyncCtrlSpatial(spatial);
    NSString *bePath = [nivoSupportDir() stringByAppendingPathComponent:@"active_backend"];
    [gfx writeToFile:bePath atomically:YES encoding:NSUTF8StringEncoding error:nil];
    nivoLaunchPanel(NO);
  }

  nivoStartWineServer(wine);
  if (!steamRunning) {
    nivoSteamKeepGpuWebViews(wine);
    if (appid.length > 0) {
      if (!nivoApplySteamOverlay(steamDir, appid, profile)) fprintf(stderr, "nivovk: could not change Steam's overlay setting for this game\n");
      // In front of -applaunch: everything behind the game's id is handed to the game.
      NSString *reg = [NSString stringWithContentsOfFile:[nivoPrefixDir() stringByAppendingPathComponent:@"user.reg"] encoding:NSUTF8StringEncoding error:nil];
      if (nivoStartsSteamInBackground(profile) && nivoSteamSignsInByItself(reg)) [args insertObject:@"-silent" atIndex:1];
    }
    // Register any mounted external Steam libraries in libraryfolders.vdf while Steam is closed.
    NSString *vdf = [nivoPrefixDir() stringByAppendingPathComponent:@"drive_c/Program Files (x86)/Steam/steamapps/libraryfolders.vdf"];
    if ([NSFileManager.defaultManager fileExistsAtPath:vdf]) {
      for (NSString *extraRoot in nivoExtraSteamLibraries(nivoLoadConfig())) {
        if (nivoSteamLibraryIsMounted(extraRoot)) nivoRegisterLibraryInSteamVdf(vdf, extraRoot, nil);
      }
    }
    // Last, so that the copy has everything that was changed in the installed Wine above.
    NSString *shared = share ? nivoPrepareSharedWine() : nil;
    if (shared) wine = shared;
    else if (share) fprintf(stderr, "nivovk: could not prepare the Wine that shares Steam's files, so Steam starts without it\n");
    else nivoRemoveSharedWine();
  }
  NSTask *t = [[NSTask alloc] init];
  t.executableURL = [NSURL fileURLWithPath:wine];
  t.arguments = args;
  t.environment = env;
  NSError *err = nil;
  void (^started)(void) = nivoLogTask(t, appid.length ? [@"Steam, game " stringByAppendingString:appid] : @"Steam", appid, profile);
  BOOL ok = [t launchAndReturnError:&err];
  started();
  if (!ok) {
    if (outErr) *outErr = err.localizedDescription;
    return NO;
  }
  if (watchOpts) nivoDisarmWatch(nivoSupportDir());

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

// --- The stores' own installers ---
// Each store says which version is newest, so nothing here needs an update. Returns the file, or nil. The caller deletes it.
enum { kStoreEpic = 0, kStoreGog = 1, kStoreBattleNet = 2 };
static NSString *nivoStoreDownload;       // "Epic Games" while one is downloading, for the window (guarded by nivoStoreDlLock)
static NSString *nivoStoreDownloadFile;   // file path currently being downloaded (guarded by nivoStoreDlLock)
static _Atomic BOOL nivoStoreDownloadVerifying;

static id nivoStoreDlLock(void) {
  static NSObject *tok;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ tok = [NSObject new]; });
  return tok;
}

static void nivoSetStoreDownload(NSString *name, NSString *file, BOOL verifying) {
  @synchronized(nivoStoreDlLock()) {
    nivoStoreDownload = [name copy];
    nivoStoreDownloadFile = [file copy];
  }
  atomic_store(&nivoStoreDownloadVerifying, verifying);
}

static NSString *nivoStoreDownloadName(void) {
  @synchronized(nivoStoreDlLock()) { return nivoStoreDownload; }
}

static NSString *nivoStoreDownloadFilePath(void) {
  @synchronized(nivoStoreDlLock()) { return nivoStoreDownloadFile; }
}

static int nivoCurlTo(NSString *url, NSString *file) {
  return nivoRunTask(@"/usr/bin/curl", @[@"-fsSL", @"--proto", @"=https", @"--proto-redir", @"=https", @"--retry", @"2", @"-o", file, url], nil, nil);
}

static NSString *nivoGetStoreInstaller(int kind, NSString * __autoreleasing *outErr) {
  BOOL gog = (kind == kStoreGog), bnet = (kind == kStoreBattleNet);
  NSString *name = gog ? @"GOG Galaxy" : bnet ? @"Battle.net" : @"Epic Games", *err = nil, *md5 = nil;
  NSString *url = bnet
    ? @"https://downloader.battle.net/download/getInstaller?os=win&installer=Battle.net-Setup.exe"
    : @"https://launcher-public-service-prod06.ol.epicgames.com/launcher/api/installer/download/EpicGamesLauncherInstaller.msi";
  NSString *dir = [nivoSupportDir() stringByAppendingPathComponent:@"installers"];
  NSString *file = [dir stringByAppendingPathComponent:gog ? @"setup_galaxy.exe" : bnet ? @"Battle.net-Setup.exe" : @"EpicGamesLauncherInstaller.msi"];
  NSFileManager *fm = [NSFileManager defaultManager];
  [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
  [fm removeItemAtPath:file error:nil];
  nivoSetStoreDownload(name, file, NO);
  int rc = 0;
  if (gog) {   // what GOG's small web installer asks too
    NSString *metaFile = [dir stringByAppendingPathComponent:@"gog_meta.json"];
    rc = nivoCurlTo(@"https://remote-config.gog.com/components/webinstaller/clients/46899977096215655?component_version=2.0.0", metaFile);
    NSData *d = rc == 0 ? [NSData dataWithContentsOfFile:metaFile] : nil;
    [fm removeItemAtPath:metaFile error:nil];
    id j = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
    for (NSString *key in @[@"content", @"windows"]) j = [j isKindOfClass:NSDictionary.class] ? j[key] : nil;
    url = [j isKindOfClass:NSDictionary.class] ? j[@"downloadLink"] : nil;
    md5 = [j isKindOfClass:NSDictionary.class] ? j[@"installerMd5"] : nil;
    NSString *host = [url isKindOfClass:NSString.class] ? [NSURL URLWithString:url].host : nil;
    if (rc == 0 && (![host hasSuffix:@".gog.com"] || ![md5 isKindOfClass:NSString.class] || md5.length != 32))
      err = @"GOG did not say where its newest installer is. Download it from gog.com, then choose Run Installer.";
  }
  if (!err && rc == 0) rc = nivoCurlTo(url, file);
  if (!err && rc != 0)
    err = [NSString stringWithFormat:@"%@ could not be downloaded. Check your internet connection, then try again.", name];
  if (!err && gog) {
    atomic_store(&nivoStoreDownloadVerifying, YES);
    NSTask *t = [[NSTask alloc] init];
    NSPipe *out = [NSPipe pipe];
    t.executableURL = [NSURL fileURLWithPath:@"/sbin/md5"];
    t.arguments = @[@"-q", file];
    t.standardOutput = out;
    NSString *got = nil;
    if ([t launchAndReturnError:nil]) {
      got = [[NSString alloc] initWithData:[out.fileHandleForReading readDataToEndOfFile] encoding:NSUTF8StringEncoding];
      [t waitUntilExit];
    }
    if (![[got stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] isEqualToString:md5.lowercaseString])
      err = @"The downloaded GOG Galaxy installer is damaged. Try again.";
  }
  nivoSetStoreDownload(nil, nil, NO);
  if (!err) return file;
  [fm removeItemAtPath:file error:nil];
  if (outErr) *outErr = err;
  return nil;
}

// Finds Windows Installer ProductCode GUIDs registered for "Epic Games Launcher" in system.reg.
static NSArray<NSString *> *nivoFindEpicMsiGuids(void) {
  NSString *regPath = [nivoPrefixDir() stringByAppendingPathComponent:@"system.reg"];
  NSString *txt = [NSString stringWithContentsOfFile:regPath encoding:NSUTF8StringEncoding error:nil];
  if (!txt) txt = [NSString stringWithContentsOfFile:regPath encoding:NSISOLatin1StringEncoding error:nil];
  if (!txt.length) return @[];
  NSMutableOrderedSet<NSString *> *guids = [NSMutableOrderedSet orderedSet];
  NSRegularExpression *reGuid = [NSRegularExpression regularExpressionWithPattern:@"\\{[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}\\}" options:0 error:nil];
  __block NSString *sectionHeader = @"";
  __block BOOL isEpic = NO;
  NSMutableArray<NSString *> *sectionGuids = [NSMutableArray array];
  void (^flushSection)(void) = ^{
    if (isEpic) {
      if (sectionGuids.count) [guids addObjectsFromArray:sectionGuids];
      else {
        NSTextCheckingResult *m = [reGuid firstMatchInString:sectionHeader options:0 range:NSMakeRange(0, sectionHeader.length)];
        if (m) [guids addObject:[sectionHeader substringWithRange:m.range]];
      }
    }
  };
  for (NSString *line in [txt componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
    if ([line hasPrefix:@"["]) {
      flushSection();
      sectionHeader = line;
      isEpic = NO;
      [sectionGuids removeAllObjects];
    } else if ([line rangeOfString:@"\"DisplayName\"=\"Epic Games Launcher\"" options:NSCaseInsensitiveSearch].location != NSNotFound) {
      isEpic = YES;
    } else if ([line rangeOfString:@"\"ModifyPath\"=" options:NSCaseInsensitiveSearch].location != NSNotFound ||
               [line rangeOfString:@"\"UninstallString\"=" options:NSCaseInsensitiveSearch].location != NSNotFound) {
      NSTextCheckingResult *m = [reGuid firstMatchInString:line options:0 range:NSMakeRange(0, line.length)];
      if (m) [sectionGuids addObject:[line substringWithRange:m.range]];
    }
  }
  flushSection();
  return guids.array;
}

// Silently unregisters Epic Games Launcher from Windows Installer so a reinstall does a clean install
// instead of showing the MSI "Repair / Remove" dialog.
static void nivoUninstallEpicMsi(NSString *wine) {
  if (!wine.length) return;
  NSArray<NSString *> *guids = nivoFindEpicMsiGuids();
  if (!guids.count) return;
  nivoStartWineServer(wine);
  NSMutableDictionary *env = [NSProcessInfo.processInfo.environment mutableCopy];
  env[@"WINEPREFIX"] = nivoPrefixDir();
  env[@"WINEDEBUG"] = @"-all";
  for (NSString *guid in guids) {
    NSTask *t = [[NSTask alloc] init];
    t.executableURL = [NSURL fileURLWithPath:wine];
    t.arguments = @[@"msiexec", @"/x", guid, @"/qn"];
    t.environment = env;
    t.standardOutput = [NSFileHandle fileHandleWithNullDevice];
    t.standardError = [NSFileHandle fileHandleWithNullDevice];
    if ([t launchAndReturnError:nil]) {
      NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:60];
      while (t.running && [deadline timeIntervalSinceNow] > 0) usleep(100000);
      if (t.running) [t terminate];
    }
  }
}

// Safely removes a store client (store-epic, store-gog, store-battlenet) inside the prefix.
// Only deletes installed games when deleteGames is YES (and only paths inside drive_c).
static BOOL nivoUninstallStore(NSString *appid, BOOL deleteGames, NSString * __autoreleasing *outErr) {
  if (![appid hasPrefix:@"store-"]) return NO;
  if (!nivoPrefixAvailable(outErr)) return NO;
  NSFileManager *fm = [NSFileManager defaultManager];
  NSString *c = [[nivoPrefixDir() stringByAppendingPathComponent:@"drive_c"] stringByResolvingSymlinksInPath];
  NSString *cPrefix = [c stringByAppendingString:@"/"];
  if ([appid isEqualToString:@"store-epic"]) {
    // Run silent MSI uninstall first so Windows Installer clears its registry entry.
    nivoUninstallEpicMsi(nivoFindWine());
    if (deleteGames) {
      for (NSDictionary *g in nivoScanEpicGames()) {
        NSString *d = [g[@"dir"] stringByResolvingSymlinksInPath];
        if (d.length && [d hasPrefix:cPrefix]) [fm removeItemAtPath:d error:nil];
      }
      [fm removeItemAtPath:[c stringByAppendingPathComponent:@"ProgramData/Epic/EpicGamesLauncher/Data/Manifests"] error:nil];
    }
    for (NSString *rel in @[@"Program Files/Epic Games/Launcher", @"Program Files (x86)/Epic Games/Launcher",
                            @"Program Files (x86)/Epic Games/Epic Online Services",
                            @"users/Public/Desktop/Epic Games Launcher.lnk",
                            @"ProgramData/Microsoft/Windows/Start Menu/Programs/Epic Games Launcher.lnk"])
      [fm removeItemAtPath:[c stringByAppendingPathComponent:rel] error:nil];
    for (NSString *parent in @[@"Program Files/Epic Games", @"Program Files (x86)/Epic Games"]) {
      NSString *p = [c stringByAppendingPathComponent:parent];
      NSArray *rest = [fm contentsOfDirectoryAtPath:p error:nil];
      if (rest && rest.count == 0) [fm removeItemAtPath:p error:nil];
    }
    // Clear any 6-hour EOSH self-heal cooldown so a fresh Epic install installs EOS right away.
    NSString *usersDir = [c stringByAppendingPathComponent:@"users"];
    for (NSString *u in [fm contentsOfDirectoryAtPath:usersDir error:nil]) {
      NSString *ini = [usersDir stringByAppendingPathComponent:[u stringByAppendingString:@"/AppData/Local/EpicGamesLauncher/Saved/Config/WindowsEditor/GameUserSettings.ini"]];
      NSString *txt = [NSString stringWithContentsOfFile:ini encoding:NSUTF8StringEncoding error:nil];
      if (txt && [txt containsString:@"LastEoshAutoRestartAttempt="]) {
        NSMutableArray *kept = [NSMutableArray array];
        for (NSString *l in [txt componentsSeparatedByString:@"\n"])
          if (![l hasPrefix:@"LastEoshAutoRestartAttempt="]) [kept addObject:l];
        [[kept componentsJoinedByString:@"\n"] writeToFile:ini atomically:YES encoding:NSUTF8StringEncoding error:nil];
      }
    }
    return YES;
  }
  if ([appid isEqualToString:@"store-gog"]) {
    for (NSString *rel in @[@"Program Files (x86)/GOG Galaxy", @"Program Files/GOG Galaxy"]) {
      NSString *p = [c stringByAppendingPathComponent:rel];
      if (deleteGames) {
        [fm removeItemAtPath:p error:nil];
      } else {
        for (NSString *item in [fm contentsOfDirectoryAtPath:p error:nil]) {
          if ([item.lowercaseString isEqualToString:@"games"]) continue;   // preserve installed GOG games
          [fm removeItemAtPath:[p stringByAppendingPathComponent:item] error:nil];
        }
      }
    }
    for (NSString *rel in @[@"users/Public/Desktop/GOG GALAXY.lnk",
                            @"ProgramData/Microsoft/Windows/Start Menu/Programs/GOG.com"])
      [fm removeItemAtPath:[c stringByAppendingPathComponent:rel] error:nil];
    if (deleteGames) [fm removeItemAtPath:[c stringByAppendingPathComponent:@"GOG Games"] error:nil];
    return YES;
  }
  if ([appid isEqualToString:@"store-battlenet"]) {
    if (deleteGames) {
      for (NSDictionary *g in nivoScanBattleNetGames()) {
        NSString *d = [g[@"dir"] stringByResolvingSymlinksInPath];
        if (d.length && [d hasPrefix:cPrefix]) [fm removeItemAtPath:d error:nil];
      }
    }
    for (NSString *rel in @[@"Program Files (x86)/Battle.net", @"Program Files/Battle.net",
                            @"users/Public/Desktop/Battle.net.lnk",
                            @"ProgramData/Microsoft/Windows/Start Menu/Programs/Battle.net"])
      [fm removeItemAtPath:[c stringByAppendingPathComponent:rel] error:nil];
    return YES;
  }
  if (outErr) *outErr = @"Unknown store app.";
  return NO;
}

// Runs a Windows installer in the prefix and waits until its window is closed.
static BOOL nivoRunInstaller(NSString *exe, NSString * __autoreleasing *outErr) {
  if (!nivoPrefixAvailable(outErr)) return NO;
  NSString *wine = nivoFindWine();
  if (!wine) {
    if (outErr) *outErr = @"Mach9 Wine not found. Run `nivovk setup` first.";
    return NO;
  }
  BOOL msi = nivoIsMsi(exe);
  if (!msi && !nivoCheckPEDll(exe, NULL)) {
    if (outErr) *outErr = @"This is not a Windows installer. Choose the installer's .exe or .msi file.";
    return NO;
  }
  nivoEnsureDirs();
  nivoInitPrefixIfNeeded(wine);
  NSString *name = exe.lastPathComponent.lowercaseString, *why = nil;
  BOOL isStoreInst = [name containsString:@"epic"] || [name containsString:@"galaxy"] || [name containsString:@"battle.net"];
  if (!nivoFindGame(@"")) {
    if (isStoreInst) nivoQuitWine(NULL);   // drop any idle Retina-ON Wine session so auto-launched store renders cleanly
    if (!nivoFindSteam(nil) && !nivoFindStoreApp()) nivoSetRetinaMode(wine, NO);   // readable text
  }
  if (!nivoFindStoreApp()) [NSFileManager.defaultManager removeItemAtPath:nivoStoreEnvFile() error:nil];   // the installer may start one
  nivoInstallingBattleNet = [name containsString:@"battle.net"];
  if (nivoInstallingBattleNet) nivoFixBattleNetPerms();
  if (msi && [name containsString:@"epic"] && nivoFindEpicMsiGuids().count > 0) {
    nivoUninstallEpicMsi(wine);   // clear existing/stale MSI registration so Epic does a clean install
  }
  if (!nivoEnsureMono(wine, &why)) fprintf(stderr, "nivovk: %s\n", why.UTF8String);   // many installers run without it
  nivoMonoProblem = why;
  nivoStartWineServer(wine);
  NSTask *t = [[NSTask alloc] init];
  t.executableURL = [NSURL fileURLWithPath:wine];
  t.arguments = msi ? @[@"msiexec", @"/i", nivoPosixToWinePath(exe)] : @[nivoPosixToWinePath(exe)];
  t.currentDirectoryURL = [NSURL fileURLWithPath:exe.stringByDeletingLastPathComponent];
  NSMutableDictionary *env = [NSProcessInfo.processInfo.environment mutableCopy];
  env[@"WINEPREFIX"] = nivoPrefixDir();
  nivoAddStoreRules(env);
  nivoBlockEpicOverlay(env);   // a store's installer starts the store when it's done
  t.environment = env;
  NSError *e = nil;
  void (^started)(void) = nivoLogTask(t, [@"Installer " stringByAppendingString:exe.lastPathComponent], nil, nil);
  BOOL ok = [t launchAndReturnError:&e];
  started();
  if (!ok) {
    nivoInstallingBattleNet = NO;
    if (outErr) *outErr = e.localizedDescription;
    return NO;
  }
  nivoInstallerOpen = YES;
  [t waitUntilExit];   // its exit code says little: many installers return one when cancelled
  nivoInstallerOpen = NO;
  nivoInstallingBattleNet = NO;
  return YES;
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

// `nivovk __watch-bnet <winGameDir> <wine> <winBnetExe> <execArg>`: re-send --exec=launch after cold Battle.net signs in.
static int nivoWatchBnetLaunch(int argc, const char *argv[]) {
  if (argc < 6) return 2;
  NSString *winDir = @(argv[2]);
  NSString *wine = @(argv[3]);
  NSArray<NSString *> *args = @[@(argv[4]), @(argv[5])];
  NSDictionary *env = NSProcessInfo.processInfo.environment;
  int noBnet = 0;
  for (int sec = 1; sec <= 90; sec++) {
    sleep(1);
    pid_t gp = nivoFindPrefixProc(^BOOL(NSString *exe) {
      return [exe.lowercaseString.precomposedStringWithCanonicalMapping hasPrefix:winDir];
    }, nil);
    if (gp) return 0;
    if (!nivoFindStoreApp()) { if (++noBnet >= 15) return 1; continue; }
    noBnet = 0;
    if (sec == 12 || sec == 25 || sec == 45) nivoRunTask(wine, args, env, nil);
  }
  return 1;
}

// --- CLI Doctor ---

static void nivoPrintDoctor(FILE *o, BOOL listGames) {
  NSOperatingSystemVersion v = [NSProcessInfo processInfo].operatingSystemVersion;
  char hw[128] = {0}; size_t sz = sizeof(hw);
  sysctlbyname("hw.model", hw, &sz, NULL, 0);

  fprintf(o, "NivoVK %s — System Doctor\n", kNivoVKVersion.UTF8String);
  fprintf(o, "  macOS:          %ld.%ld.%ld %s\n", (long)v.majorVersion, (long)v.minorVersion, (long)v.patchVersion,
         !nivoMacOSHasMetal4() ? "(NOT SUPPORTED: NivoVK needs macOS 26.4 or newer, for Metal 4)" :
         v.majorVersion == 26 && v.minorVersion < 4 ? "(WARNING: the driver is built for macOS 26.4 or newer)" : "(Metal 4 OK)");
  fprintf(o, "  Hardware:       %s\n", hw[0] ? hw : "unknown");
  NSString *icd = nivoFindKKIcd();
  fprintf(o, "  KosmicKrisp:    %s\n", icd ? icd.UTF8String : "MISSING");
  NSString *wine = nivoFindWine();
  if (wine) {
    NSString *srcTxt = [NSString stringWithContentsOfFile:[nivoInstalledWineDir() stringByAppendingPathComponent:@"NIVOVK-SOURCE.txt"]
                                                 encoding:NSUTF8StringEncoding error:nil];
    NSString *installedTag = srcTxt ? [[srcTxt componentsSeparatedByString:@"\n"] firstObject] : @"custom";
    fprintf(o, "  Mach9 Wine:     %s (%s%s)\n", wine.UTF8String, installedTag.UTF8String,
           nivoInstalledWineIsCurrent() ? " ✓" :
           [NSString stringWithFormat:@" — update available: %@, run `nivovk setup`", nivoWineTag()].UTF8String);
  } else {
    fprintf(o, "  Mach9 Wine:     NOT INSTALLED (run `nivovk setup` for %s)\n", nivoWineTag().UTF8String);
  }
  NSString *model = nivoFindModelDir();
  fprintf(o, "  Open NivoANE:   %s\n", model ? model.UTF8String : "MISSING");
  NSDictionary *fsr = nivoLoadFsr4Meta();
  if (fsr) {
    if ([fsr[@"source"] isEqualToString:@"download"])
      fprintf(o, "  FSR 4:          DOWNLOADED (%s), library %s\n", [fsr[@"release"] UTF8String],
             nivoFindFsr4Lib() ? nivoFindFsr4Lib().UTF8String : "MISSING (run `nivovk get-fsr4`)");
    else
      fprintf(o, "  FSR 4:          IMPORTED (%s v%s)\n",
             [fsr[@"dll_name"] UTF8String], [fsr[@"dll_version"] UTF8String]);
    if (nivoFsr4UpdateAvailable(fsr))
      fprintf(o, "                  update available: %s, run `nivovk get-fsr4`\n", kFsr4ReleaseTag.UTF8String);
    if (![fsr[@"prebuilt"] boolValue] && !nivoFsr4IsPrebuiltRoot(nivoFindFsr4Root())) {
      NSString *missing = nivoFsr4MissingTools();
      for (NSString *line in [missing componentsSeparatedByString:@"\n"])
        fprintf(o, "                  WARNING: %s\n", line.UTF8String);
    }
  } else {
    fprintf(o, "  FSR 4:          not installed (optional — run `nivovk get-fsr4`)\n");
  }
  NSString *makoHost = nivoMakoHostPath();
  if (makoHost) {
    fprintf(o, "  MAKO FG:        installed (MAKO FG %s by Eugenio Segala, SHA-256 verified) — %s\n", kMakoVersion.UTF8String, makoHost.UTF8String);
  } else if (nivoMakoUpdateAvailable()) {
    fprintf(o, "  MAKO FG:        OFF, the installed copy is not version %s — run `nivovk get-mako`\n", kMakoVersion.UTF8String);
  } else {
    fprintf(o, "  MAKO FG:        not installed (optional — run `nivovk get-mako`)\n");
  }
  fprintf(o, "  Wine Mono:      %s\n", nivoHasMono() ? "installed" : "not installed (optional, .NET for some installers and games — run `nivovk get-mono`)");
  BOOL hasCA = nivoHasGptk4CrossArch(), hasDM = nivoHasGptk4D3DMetal();
  if (hasCA || hasDM) {
    fprintf(o, "  GPTK 4:         installed, version %s (%s%s)\n",
           nivoGptk4Version() ? nivoGptk4VersionName(nivoGptk4Version()).UTF8String : "unknown",
           hasCA ? "CrossArchitecture" : "",
           (hasCA && hasDM) ? " + D3DMetal 4" : (hasDM ? "D3DMetal 4" : ""));
    if (nivoGptk4UpdateAvailable())
      fprintf(o, "                  update available: %s — run `nivovk get-gptk4`\n",
             nivoGptk4VersionName(kGptk4Version).UTF8String);
  } else {
    fprintf(o, "  GPTK 4:         not installed (optional — run `nivovk get-gptk4`)\n");
  }
  NSString *osc = nivoFindTool(@"osslsigncode");
  BOOL ngxReady = [[NSFileManager defaultManager] fileExistsAtPath:nivoNgxStampPath()];
  fprintf(o, "  DLSS stand-in:  %s%s\n", ngxReady ? "installed in prefix (locally signed, NGXPath set)" : "not installed (set on first DLSS-enabled launch)",
         osc ? "" : " — osslsigncode MISSING (brew install osslsigncode)");
  NSString *wantCtrl = nivoControllerMode(nivoLoadConfig()), *activeCtrl = nivoActiveControllerMode();
  NSString *ctrls = nivoControllersSummary(nivoConnectedControllers(), YES);
  fprintf(o, "  Controller:     %s%s%s\n",
         nivoControllerModeLabel(wantCtrl).UTF8String,
         (activeCtrl && ![activeCtrl isEqualToString:wantCtrl])
             ? [NSString stringWithFormat:@" (prefix active: %@)", nivoControllerModeLabel(activeCtrl)].UTF8String : "",
         ctrls ? [NSString stringWithFormat:@" — %@", ctrls].UTF8String : " — none connected");
  if (!listGames) return;
  NSArray *games = nivoScanGames();
  fprintf(o, "  Games:          %lu detected\n", (unsigned long)games.count);
  for (NSDictionary *g in games) {
    fprintf(o, "    - [%s] %s\n", [g[@"appid"] UTF8String], [g[@"name"] UTF8String]);
  }
}

static int nivoRunDoctor(void) {
  nivoPrintDoctor(stdout, YES);
  return (nivoFindKKIcd() && nivoFindModelDir()) ? 0 : 1;
}

// --- Update Check & 1-Click Homebrew Upgrade ---
// Read-only GitHub Releases API check (zero telemetry, no user data). Respects auto_check_updates
// in config.json (throttled to once per 24h on launch; manual Check Updates always runs live).
static NSString *const kUpdateApiUrl = @"https://api.github.com/repos/nivogli/nivovk/releases/latest";
static NSString *const kMakoLicenceUrl = @"https://huggingface.co/eugeniosegala/MAKO-FG#licence-and-terms";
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
  if (wineUpdate && nivoFindPrefixProc(^BOOL(NSString *exe) { (void)exe; return YES; }, nil)) {   // the new Wine can't join the old one
    NSString *wine = nivoFindWine();
    if (!wine || !nivoStopPrefix(wine)) {
      if (outMsg) *outMsg = nivoWhyStillOpen();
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

// Without TZ, Wine can pick another Windows time zone with the same offset today, and some sign-ins
// are refused over that (Rockstar). Everything started from here inherits it; a TZ already set is kept.
static void nivoSetTimeZone(void) {
  NSString *name = NSTimeZone.systemTimeZone.name;
  if (name.length) setenv("TZ", name.UTF8String, 0);
}

// --- Lightweight Native Cocoa Launcher Window ---

#import "launcher_ui.h"

int main(int argc, const char *argv[]) {
  @autoreleasepool {
    nivoSetTimeZone();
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
      } else if ([cmd isEqualToString:@"__keep-log"] && argc >= 3) {
        return nivoKeepLog(@(argv[2]));
      } else if ([cmd isEqualToString:@"report"]) {
        NSDictionary *game = nil;
        if (argc >= 3) {
          for (NSDictionary *g in nivoScanGames()) if ([g[@"appid"] isEqual:@(argv[2])]) game = g;
          if (!game) { fprintf(stderr, "nivovk report: no game with this id. `nivovk doctor` lists them.\n"); return 1; }
        }
        printf("%s\n", nivoReportText(game, nivoLoadConfig(), @[], nil).UTF8String);
        return 0;
      } else if ([cmd isEqualToString:@"__watch-launch"]) {
        return nivoWatchLaunch(argc, argv);
      } else if ([cmd isEqualToString:@"__watch-bnet"]) {
        return nivoWatchBnetLaunch(argc, argv);
      } else if ([cmd isEqualToString:@"setup"]) {
        nivoEnsureDirs();
        if (!nivoInstalledWineIsCurrent()) {
          printf("Downloading Mach9 Wine %s (about %d MB)…\n", nivoWineTag().UTF8String, nivoWineMegabytes());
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
      } else if ([cmd isEqualToString:@"add-game"] && argc >= 3) {
        NSString *exe = [NSURL fileURLWithPath:@(argv[2])].path.stringByStandardizingPath;
        NSString *why = nivoWhyNotAddable(exe);
        if (why) { fprintf(stderr, "nivovk add-game: %s\n", why.UTF8String); return 1; }
        NSString *loose = nivoLooseFolderWarning(exe);
        if (loose) fprintf(stderr, "nivovk add-game: note: %s\n", loose.UTF8String);
        NSMutableDictionary *cfg = nivoLoadConfig();
        NSString *appid = nivoGameIdForExe(exe) ?: nivoAddCustomGame(cfg, argc >= 4 ? @(argv[3]) : nivoNameForExe(exe), exe);
        nivoSaveConfig(cfg);
        printf("Start it with: nivovk play %s\n", appid.UTF8String);
        return 0;
      } else if ([cmd isEqualToString:@"build-fsr4"]) {
        if (nivoFsr4IsModelRoot(nivoFindFsr4Root()) || nivoFsr4IsPrebuiltRoot(nivoFindFsr4Root())) {
          if (nivoFindFsr4Lib()) {
            printf("Nothing to build: the installed FSR 4 comes with its library.\n");
            return 0;
          }
          fprintf(stderr, "nivovk build-fsr4: the FSR 4 library is missing (run `nivovk get-fsr4` again)\n");
          return 1;
        }
        if (![[NSFileManager defaultManager] fileExistsAtPath:nivoFsr4LegacyRoot()]) {
          fprintf(stderr, "nivovk build-fsr4: FSR 4 is not downloaded yet (run `nivovk get-fsr4`)\n");
          return 1;
        }
        NSString *msg = nil;
        BOOL ok = nivoBuildFsr4Lib(nivoFsr4LegacyRoot(), &msg);
        printf("%s\n", ok ? nivoFsr4LibPath().UTF8String : msg.UTF8String);
        return ok ? 0 : 1;
      } else if ([cmd isEqualToString:@"get-fsr4"]) {
        printf("Downloading FSR 4 from OmniScale %s…\n", kFsr4ReleaseTag.UTF8String);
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
      } else if ([cmd isEqualToString:@"get-mono"]) {
        NSString *msg = nil;
        BOOL ok = nivoGetMono(&msg);
        printf("%s\n", ok ? "Wine Mono is installed." : msg.UTF8String);
        return ok ? 0 : 1;
      } else if ([cmd isEqualToString:@"reinstall-steam"]) {
        printf("Reinstalling Steam (games and their settings are kept)…\n");
        NSString *msg = nil;
        BOOL ok = nivoReinstallSteam(&msg);
        printf("%s\n", msg ? msg.UTF8String : (ok ? "OK" : "FAILED"));
        return ok ? 0 : 1;
      } else if ([cmd isEqualToString:@"remove-mako"]) {
        NSString *msg = nil;
        BOOL ok = nivoRemoveMako(&msg);
        printf("%s\n", msg ? msg.UTF8String : (ok ? "OK" : "FAILED"));
        return ok ? 0 : 1;
      } else if ([cmd isEqualToString:@"get-gptk4"]) {
        // nivovk get-gptk4 [--accept-licence] [a copy of the file, instead of the download]
        BOOL agreed = NO;
        NSString *file = nil;
        for (int i = 2; i < argc; i++) {
          if (!strcmp(argv[i], "--accept-licence")) agreed = YES;
          else file = @(argv[i]);
        }
        NSString *lic = nivoGptk4LicencePath();
        if (!lic) { fprintf(stderr, "nivovk get-gptk4: Apple's licence is missing from this copy of NivoVK.\n"); return 1; }
        if (!agreed) {
          NSTask *lt = [[NSTask alloc] init];
          lt.executableURL = [NSURL fileURLWithPath:@"/usr/bin/textutil"];
          lt.arguments = @[@"-convert", @"txt", @"-stdout", lic];
          if ([lt launchAndReturnError:nil]) [lt waitUntilExit];
          if (!isatty(STDIN_FILENO)) {
            fprintf(stderr, "\nnivovk get-gptk4: to agree to this licence without a terminal, add --accept-licence.\n");
            return 1;
          }
          printf("\nType \"agree\" if you agree to Apple's licence: ");
          fflush(stdout);
          char answer[32] = "";
          if (!fgets(answer, sizeof answer, stdin) || strcasecmp(answer, "agree\n")) { printf("Nothing installed.\n"); return 1; }
        }
        if (!file) printf("Downloading Apple's Game Porting Toolkit %s (28 MB)…\n", nivoGptk4VersionName(kGptk4Version).UTF8String);
        NSString *msg = nil;
        BOOL ok = nivoDownloadGptk4(file, &msg);
        printf("%s\n", msg ? msg.UTF8String : (ok ? "OK" : "FAILED"));
        return ok ? 0 : 1;
      } else if ([cmd isEqualToString:@"import-gptk4"] && argc >= 3) {
        NSString *msg = nil;
        BOOL ok = nivoImportGptk4Dmg(@(argv[2]), &msg);
        printf("%s\n", msg ? msg.UTF8String : (ok ? "OK" : "FAILED"));
        return ok ? 0 : 1;
      } else if ([cmd isEqualToString:@"panel"]) {
        return nivoLaunchPanel(YES) ? 0 : 1;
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
                "Usage: nivovk [ui | setup | doctor | check-update | steam | play <id> | add-game <exe> [name] | get-fsr4 | build-fsr4 | get-mako | remove-mako | get-mono | get-gptk4 | import-gptk4 <dmg> | reinstall-steam | panel | dlss <on|off> | report [id] | --version]\n");
        return 1;
      }
    }

    nivoKeepLogs = YES;
    NSProcessInfo.processInfo.processName = @"NivoVK";  // menu bar name of a program without a bundle
    NSApplication *app = [NSApplication sharedApplication];
    [app setActivationPolicy:NSApplicationActivationPolicyRegular];
    NivoLauncherApp *del = [[NivoLauncherApp alloc] init];
    app.delegate = del;
    [app run];
  }
  return 0;
}
