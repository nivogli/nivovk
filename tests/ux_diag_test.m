// NivoVK — Unit tests for watch.h, game_rules.h, pe_check.h, libraries.h, and storage.h
// Copyright 2026 Sercan Firat (Nivogli) · SPDX-License-Identifier: Apache-2.0

#import <Foundation/Foundation.h>
#include "../src/watch.h"
#include "../src/game_rules.h"
#include "../src/pe_check.h"
#include "../src/libraries.h"
#include "../src/storage.h"

static int gFails = 0;
#define CHECK(cond, msg) do { \
  if (!(cond)) { fprintf(stderr, "FAIL line %d: %s\n", __LINE__, (msg)); gFails++; } \
} while (0)

// Builds a minimal valid PE32+ executable importing d3d12.dll (by name + ordinal),
// vcruntime140.dll, and api-ms-win-crt-runtime-l1-1-0.dll.
static NSData *makeSyntheticPe64(void) {
  const uint32_t fileSize = 0x1000;
  NSMutableData *d = [NSMutableData dataWithLength:fileSize];
  uint8_t *b = (uint8_t *)d.mutableBytes;

  // DOS header
  b[0] = 'M'; b[1] = 'Z';
  *(uint32_t *)(b + 60) = 0x80; // e_lfanew

  // PE signature + COFF header at 0x80
  uint8_t *pe = b + 0x80;
  pe[0] = 'P'; pe[1] = 'E'; pe[2] = 0; pe[3] = 0;
  *(uint16_t *)(pe + 4) = kPeMachineAmd64;
  *(uint16_t *)(pe + 6) = 1;    // 1 section
  *(uint16_t *)(pe + 20) = 240; // SizeOfOptionalHeader

  // Optional header (PE32+) at 0x98
  uint8_t *opt = pe + 24;
  *(uint16_t *)(opt + 0) = kPeOptMagic64;
  *(uint64_t *)(opt + 24) = 0x140000000ULL;
  *(uint32_t *)(opt + 108) = 16; // NumberOfRvaAndSizes
  // Import Directory (index 1) at opt + 112 + 8 = opt + 120
  *(uint32_t *)(opt + 120) = 0x1000; // RVA of import descriptors
  *(uint32_t *)(opt + 124) = 80;     // Size

  // Section header ".rdata" at 0x98 + 240 = 0x188
  uint8_t *sh = opt + 240;
  memcpy(sh, ".rdata", 6);
  *(uint32_t *)(sh + 8)  = 0x800;  // VirtualSize
  *(uint32_t *)(sh + 12) = 0x1000; // VirtualAddress
  *(uint32_t *)(sh + 16) = 0x800;  // SizeOfRawData
  *(uint32_t *)(sh + 20) = 0x400;  // PointerToRawData

  // Section raw data starts at 0x400 (RVA 0x1000).
  // 3 Import Descriptors (60 bytes) + 1 null descriptor (20 bytes) at RVA 0x1000 (off 0x400)
  uint8_t *id0 = b + 0x400;
  uint8_t *id1 = b + 0x400 + 20;
  uint8_t *id2 = b + 0x400 + 40;

  // Strings at RVA 0x1100 (off 0x500)
  strcpy((char *)(b + 0x500), "d3d12.dll");
  strcpy((char *)(b + 0x520), "vcruntime140.dll");
  strcpy((char *)(b + 0x540), "api-ms-win-crt-runtime-l1-1-0.dll");
  // Hint/Name entry at RVA 0x1180 (off 0x580)
  *(uint16_t *)(b + 0x580) = 0;
  strcpy((char *)(b + 0x582), "D3D12CreateDevice");

  // ILT for d3d12.dll at RVA 0x1200 (off 0x600): 1 named + 1 ordinal (#7) + null
  *(uint64_t *)(b + 0x600) = 0x1180ULL;
  *(uint64_t *)(b + 0x608) = (1ULL << 63) | 7ULL;
  *(uint64_t *)(b + 0x610) = 0;

  *(uint32_t *)(id0 + 0)  = 0x1200; // ILT
  *(uint32_t *)(id0 + 12) = 0x1100; // d3d12.dll
  *(uint32_t *)(id1 + 12) = 0x1120; // vcruntime140.dll
  *(uint32_t *)(id2 + 12) = 0x1140; // api-ms-win-crt-runtime-l1-1-0.dll

  return d;
}

static void testWatch(NSString *tmp) {
  NSString *sup = [tmp stringByAppendingPathComponent:@"watch_sup"];
  CHECK(!nivoIsWatchArmed(sup), "watch default disarmed");
  CHECK(nivoPeekWatchOptions(sup, YES) == nil, "peek nil when disarmed");

  CHECK(nivoSaveWatchState(sup, @{
    kWatchKeyArmed: @YES,
    kWatchKeyWineLevel: kWatchLevelAll,
    kWatchKeyGfxDetail: @YES,
    kWatchKeyMetalHud: @YES,
  }), "save watch state");
  CHECK(nivoIsWatchArmed(sup), "watch armed after save");
  CHECK(nivoPeekWatchOptions(sup, NO) == nil, "steam-only launch does not trigger watch");

  NSDictionary *w = nivoPeekWatchOptions(sup, YES);
  CHECK(w != nil && [w[kWatchKeyWineLevel] isEqualToString:kWatchLevelAll], "peek returns armed options");
  CHECK(nivoIsWatchArmed(sup), "peek does not disarm before launch succeeds");

  NSMutableDictionary<NSString *, NSString *> *env = [@{@"WINEDEBUG": @"game.exe:+winhttp", @"MTL_HUD_ELEMENTS": @"fps"} mutableCopy];
  nivoApplyWatchEnv(env, w);
  CHECK([env[@"WINEDEBUG"] isEqualToString:@"+relay,+loaddll,+seh,game.exe:+winhttp"], "watch prepends global WINEDEBUG before per-exe net_log");
  CHECK([env[@"VK_LOADER_DEBUG"] isEqualToString:@"warn,error"], "watch sets VK_LOADER_DEBUG");
  CHECK([env[@"DXVK_LOG_LEVEL"] isEqualToString:@"debug"], "watch sets DXVK_LOG_LEVEL");
  CHECK([env[@"MTL_HUD_ENABLED"] isEqualToString:@"1"] && env[@"MTL_HUD_ELEMENTS"] == nil, "watch enables full Metal HUD");

  CHECK(nivoDisarmWatch(sup), "disarm succeeds");
  CHECK(!nivoIsWatchArmed(sup), "watch disarmed");
  CHECK([nivoLoadWatchState(sup)[kWatchKeyWineLevel] isEqualToString:kWatchLevelAll], "disarm preserves chosen level");

  // Watched log header peek
  NSString *wlog = [tmp stringByAppendingPathComponent:@"watched.txt"];
  [@"Steam, game 123\nStarted today\nWatched: yes\n" writeToFile:wlog atomically:YES encoding:NSUTF8StringEncoding error:nil];
  CHECK(nivoLogFileIsWatched(wlog), "detects Watched: yes in head");
  NSString *nlog = [tmp stringByAppendingPathComponent:@"normal.txt"];
  [@"Steam, game 123\nStarted today\n" writeToFile:nlog atomically:YES encoding:NSUTF8StringEncoding error:nil];
  CHECK(!nivoLogFileIsWatched(nlog), "normal log not marked watched");

  // One-shot next-launch override
  NSMutableDictionary *cfg = [@{kNextOverrideKey: @{@"appid": @"1245620", @"gfx_backend": @"d3dmetal", @"driver": @"0.5.4"}} mutableCopy];
  CHECK(nivoPeekNextLaunchOverride(cfg, @"999999") == nil, "override ignores non-matching appid");
  NSDictionary *ov = nivoPeekNextLaunchOverride(cfg, @"1245620");
  CHECK(ov != nil, "override matches appid");
  NSDictionary *merged = nivoApplyNextLaunchOverride(@{@"gfx_backend": @"auto"}, ov);
  CHECK([merged[@"gfx_backend"] isEqualToString:@"d3dmetal"] && [merged[@"driver"] isEqualToString:@"0.5.4"], "override merges backend and driver");
  nivoClearNextLaunchOverride(cfg);
  CHECK(cfg[kNextOverrideKey] == nil, "override cleared");

  // Failure parser
  NSDictionary *f1 = nivoParseLaunchFailure(@"0024:err:module:import_dll Library vcruntime140.dll (which is needed by L\"Z:\\\\game.exe\") not found\n");
  CHECK([f1[@"kind"] isEqualToString:@"missing_dll"] && [f1[@"summary"] containsString:@"vcruntime140.dll"], "parses missing DLL");
  NSDictionary *f2 = nivoParseLaunchFailure(@"wine: Call from 0x1400 to unimplemented function kernel32.FooBarEx, aborting\n");
  CHECK([f2[@"kind"] isEqualToString:@"missing_export"] && [f2[@"summary"] containsString:@"kernel32.FooBarEx"], "parses missing export");
  NSDictionary *f3 = nivoParseLaunchFailure(@"kk: VK_ERROR_DEVICE_LOST in submit\n");
  CHECK([f3[@"kind"] isEqualToString:@"gpu_reset"], "parses GPU reset");
  NSDictionary *f4 = nivoParseLaunchFailure(@"Unhandled exception: page fault on read access to 0x00000000 in 64-bit code\n");
  CHECK([f4[@"kind"] isEqualToString:@"exception"], "parses unhandled exception");
  NSDictionary *f5 = nivoParseLaunchFailure(@"process exited with status 0xc0000135\n");
  CHECK([f5[@"kind"] isEqualToString:@"missing_dll"], "parses 0xc0000135");
  CHECK(nivoParseLaunchFailure(@"Everything ran fine.\n") == nil, "clean log yields nil");
}

static void testGameRules(NSString *tmp) {
  const NivoGameRule *er = nivoFindGameRule(@"1245620", nil);
  CHECK(er && er->offlineOnly && er->insteadTo && strcmp(er->insteadTo, "Game/eldenring.exe") == 0, "Elden Ring rule");
  const NivoGameRule *fg = nivoFindGameRule(@"1097150", nil);
  CHECK(fg && fg->antiCheatBlocked, "Fall Guys anti-cheat rule");

  // instead target resolution + symlink escape rejection
  NSFileManager *fm = NSFileManager.defaultManager;
  NSString *gdir = [tmp stringByAppendingPathComponent:@"er_game"];
  NSString *sub = [gdir stringByAppendingPathComponent:@"Game"];
  [fm createDirectoryAtPath:sub withIntermediateDirectories:YES attributes:nil error:nil];
  NSString *target = [sub stringByAppendingPathComponent:@"eldenring.exe"];
  [@"MZ" writeToFile:target atomically:YES encoding:NSUTF8StringEncoding error:nil];
  CHECK(nivoResolveInsteadTarget(gdir, er) != nil, "resolves valid instead target");

  NSString *outside = [tmp stringByAppendingPathComponent:@"outside.exe"];
  [@"MZ" writeToFile:outside atomically:YES encoding:NSUTF8StringEncoding error:nil];
  [fm removeItemAtPath:target error:nil];
  [fm createSymbolicLinkAtPath:target withDestinationPath:outside error:nil];
  CHECK(nivoResolveInsteadTarget(gdir, er) == nil, "rejects symlink escaping gameDir");

  // Anti-cheat folder scan
  CHECK(nivoDetectAntiCheat(gdir, @"1245620", nil) == NivoAntiCheatOfflinePossible, "Elden Ring offline-possible AC");
  NSString *eacDir = [tmp stringByAppendingPathComponent:@"eac_game/EasyAntiCheat"];
  [fm createDirectoryAtPath:eacDir withIntermediateDirectories:YES attributes:nil error:nil];
  [@"x" writeToFile:[eacDir stringByAppendingPathComponent:@"EasyAntiCheat_EOS.exe"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
  CHECK(nivoDetectAntiCheat([tmp stringByAppendingPathComponent:@"eac_game"], @"999999", nil) == NivoAntiCheatBlocked, "detects EAC folder");

  // DLL override merge & compat env
  CHECK([nivoMergeDllOverrides(@"nvapi64=n", @"gameoverlayrenderer64=d") isEqualToString:@"nvapi64=n;gameoverlayrenderer64=d"], "merges DLL overrides");
  CHECK([nivoMergeDllOverrides(@"nvapi64=n", @"nvapi64=b") isEqualToString:@"nvapi64=b"], "later override wins");
  CHECK([nivoCpuTopologyString(4) isEqualToString:@"4:0,1,2,3"], "CPU topology 4");
  CHECK(nivoCpuTopologyString(0) == nil && nivoCpuTopologyString(17) == nil, "CPU topology bounds");
  CHECK(nivoIsValidResolution(@"1920x1080") && !nivoIsValidResolution(@"99999x10"), "resolution validation");
  CHECK(nivoSanitizeExeName(@"game.exe") != nil && nivoSanitizeExeName(@"..\\evil.exe") == nil && nivoSanitizeExeName(@"bad\nname.exe") == nil && nivoSanitizeExeName(@"notexe.txt") == nil, "exe name sanitization");

  NSMutableDictionary<NSString *, NSString *> *env = [NSMutableDictionary dictionary];
  const NivoGameRule *gow = nivoFindGameRule(@"2322010", nil);
  nivoApplyCompatAndRuleEnv(env, @{@"fps_limit": @60, @"cpu_cores": @8, @"window_mode": @"windowed", @"resolution": @"1600x900"}, gow);
  CHECK([env[@"DXVK_FRAME_RATE"] isEqualToString:@"60"] && [env[@"VKD3D_FRAME_RATE"] isEqualToString:@"60"], "FPS cap env");
  CHECK([env[@"WINE_CPU_TOPOLOGY"] isEqualToString:@"8:0,1,2,3,4,5,6,7"], "CPU topology env");
  CHECK([env[@"WINE_VIRTUAL_DESKTOP"] isEqualToString:@"1600x900"], "windowed virtual desktop env");
  CHECK([env[@"WINEDLLOVERRIDES"] containsString:@"gameoverlayrenderer64=d"], "rule DLL override applied");

  // Safe INI patch
  NSString *iniDir = [tmp stringByAppendingPathComponent:@"ini_root"];
  [fm createDirectoryAtPath:iniDir withIntermediateDirectories:YES attributes:nil error:nil];
  NSString *ini = [iniDir stringByAppendingPathComponent:@"settings.ini"];
  [@"NVIDIAStreamlineLog=Off\n" writeToFile:ini atomically:YES encoding:NSUTF8StringEncoding error:nil];
  CHECK(!nivoPatchIniFileSafely(ini, [tmp stringByAppendingPathComponent:@"other_root"], @"Off", @"Default"), "refuses INI outside allowedRoot");
  CHECK(nivoPatchIniFileSafely(ini, iniDir, @"NVIDIAStreamlineLog=Off", @"NVIDIAStreamlineLog=Default"), "patches INI inside allowedRoot");
  CHECK([[NSString stringWithContentsOfFile:ini encoding:NSUTF8StringEncoding error:nil] containsString:@"Default"], "INI updated");
}

static void testPeCheck(NSString *tmp) {
  NSFileManager *fm = NSFileManager.defaultManager;
  NSString *gdir = [tmp stringByAppendingPathComponent:@"pe_game"];
  NSString *redist = [gdir stringByAppendingPathComponent:@"_CommonRedist/vcredist"];
  [fm createDirectoryAtPath:redist withIntermediateDirectories:YES attributes:nil error:nil];
  NSString *exe = [gdir stringByAppendingPathComponent:@"test64.exe"];
  [makeSyntheticPe64() writeToFile:exe atomically:YES];
  [@"stub" writeToFile:[redist stringByAppendingPathComponent:@"vc_redist.x64.exe"] atomically:YES encoding:NSUTF8StringEncoding error:nil];

  NSDictionary *res = nivoInspectPE(exe, [tmp stringByAppendingPathComponent:@"empty_prefix"], nil);
  CHECK(res[@"error"] == nil, "synthetic PE64 parses cleanly");
  CHECK([res[@"is64"] boolValue], "detected 64-bit");
  CHECK([res[@"apis"] containsObject:@"DirectX 12"], "detected DirectX 12");
  NSArray *missing = res[@"missing"];
  BOOL foundVc = NO;
  for (NSDictionary *m in missing) {
    if ([m[@"dll"] isEqualToString:@"vcruntime140.dll"] && [m[@"package"] containsString:@"Visual C++ 2015"]) foundVc = YES;
  }
  CHECK(foundVc, "mapped missing vcruntime140.dll to VC++ 2015-2022");
  CHECK([res[@"redistInstallers"] count] == 1, "found _CommonRedist installer");

  // Malformed/truncated file
  NSString *bad = [gdir stringByAppendingPathComponent:@"bad.exe"];
  [@"MZshort" writeToFile:bad atomically:YES encoding:NSUTF8StringEncoding error:nil];
  CHECK(nivoInspectPE(bad, nil, nil)[@"error"] != nil, "rejects truncated PE cleanly");
}

static void testLibraries(NSString *tmp) {
  NSFileManager *fm = NSFileManager.defaultManager;
  NSString *lib = [tmp stringByAppendingPathComponent:@"ExtSteam"];
  NSString *sa = [lib stringByAppendingPathComponent:@"steamapps"];
  [fm createDirectoryAtPath:sa withIntermediateDirectories:YES attributes:nil error:nil];

  CHECK([nivoNormalizeSteamLibraryRoot([sa stringByAppendingString:@"/"]) isEqualToString:lib.stringByStandardizingPath], "normalizes steamapps path");
  NSMutableDictionary *cfg = [NSMutableDictionary dictionary];
  CHECK(nivoAddExtraSteamLibrary(cfg, sa, nil), "adds valid external Steam library");
  CHECK(nivoSteamLibraryIsMounted(lib), "mounted library detected");
  CHECK(!nivoSteamLibraryIsMounted([tmp stringByAppendingPathComponent:@"UnpluggedDrive/Steam"]), "unplugged library marked disconnected");

  // VDF registration
  NSString *vdf = [tmp stringByAppendingPathComponent:@"libraryfolders.vdf"];
  [@"\"libraryfolders\"\n{\n\t\"0\"\n\t{\n\t\t\"path\"\t\t\"C:\\\\Program Files (x86)\\\\Steam\"\n\t}\n}\n"
   writeToFile:vdf atomically:YES encoding:NSUTF8StringEncoding error:nil];
  CHECK(nivoRegisterLibraryInSteamVdf(vdf, lib, nil), "registers library in VDF");
  NSString *vdfAfter = [NSString stringWithContentsOfFile:vdf encoding:NSUTF8StringEncoding error:nil];
  CHECK([vdfAfter containsString:@"\"1\""] && [vdfAfter containsString:@"ExtSteam"], "VDF contains new index 1");
  CHECK([fm fileExistsAtPath:[vdf stringByAppendingString:@".nivovk.bak"]], "VDF backup created");
  CHECK(nivoRegisterLibraryInSteamVdf(vdf, lib, nil), "VDF registration is idempotent");
  CHECK(!nivoRegisterLibraryInSteamVdf(vdf, [tmp stringByAppendingPathComponent:@"Bad\"Quote"], nil), "VDF rejects quotes");
  NSString *lib2 = [tmp stringByAppendingPathComponent:@"ExtSteam2"];
  CHECK(nivoRegisterLibraryInSteamVdf(vdf, lib2, nil), "VDF does not false-match ExtSteam prefix for ExtSteam2");
  CHECK([[NSString stringWithContentsOfFile:vdf encoding:NSUTF8StringEncoding error:nil] containsString:@"ExtSteam2"], "VDF contains ExtSteam2");

  // drive_c scanner + path traversal rejection
  NSString *driveC = [tmp stringByAppendingPathComponent:@"cx_drive_c"];
  NSString *cxSa = [driveC stringByAppendingPathComponent:@"Program Files (x86)/Steam/steamapps"];
  [fm createDirectoryAtPath:[cxSa stringByAppendingPathComponent:@"common/GoodGame"] withIntermediateDirectories:YES attributes:nil error:nil];
  [@"\"AppState\"\n{\n\t\"appid\"\t\"12345\"\n\t\"name\"\t\"Good Game\"\n\t\"installdir\"\t\"GoodGame\"\n}\n"
   writeToFile:[cxSa stringByAppendingPathComponent:@"appmanifest_12345.acf"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
  [@"\"AppState\"\n{\n\t\"appid\"\t\"99999\"\n\t\"name\"\t\"Evil\"\n\t\"installdir\"\t\"../escape\"\n}\n"
   writeToFile:[cxSa stringByAppendingPathComponent:@"appmanifest_99999.acf"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
  NSArray *scanned = nivoScanDriveCSteamGames(driveC, @"CrossOver");
  CHECK(scanned.count == 1 && [scanned[0][@"appid"] isEqualToString:@"12345"], "scans valid game and rejects path traversal");
}

static void testStorage(NSString *tmp) {
  NSFileManager *fm = NSFileManager.defaultManager;
  NSString *cache = [tmp stringByAppendingPathComponent:@"cache_dir"];
  NSString *outside = [tmp stringByAppendingPathComponent:@"outside_secret"];
  [fm createDirectoryAtPath:cache withIntermediateDirectories:YES attributes:nil error:nil];
  [fm createDirectoryAtPath:outside withIntermediateDirectories:YES attributes:nil error:nil];
  NSString *f1 = [cache stringByAppendingPathComponent:@"a.bin"];
  NSString *secret = [outside stringByAppendingPathComponent:@"keep.txt"];
  [[NSMutableData dataWithLength:1024] writeToFile:f1 atomically:YES];
  [[NSMutableData dataWithLength:2048] writeToFile:secret atomically:YES];
  // Symlink inside cache pointing to outside dir
  NSString *link = [cache stringByAppendingPathComponent:@"evil_link"];
  [fm createSymbolicLinkAtPath:link withDestinationPath:outside error:nil];

  CHECK(nivoDirSizeNoSymlinks(cache) == 1024, "sizing counts regular files and skips symlinks");
  NSString *err = nil;
  CHECK(!nivoSafeClearCacheDir(cache, @[cache], YES, &err), "refuses clear while Wine is running");
  CHECK(!nivoSafeClearCacheDir(cache, @[outside], NO, &err), "refuses clear outside allowedRoots");
  CHECK(!nivoSafeClearCacheDir(link, @[cache, outside], NO, &err), "refuses clear on symlink root");
  CHECK(nivoSafeClearCacheDir(cache, @[cache], NO, &err), "clears allowed cache safely");
  CHECK(nivoDirSizeNoSymlinks(cache) == 0, "cache is now empty");
  CHECK([fm fileExistsAtPath:secret], "symlink target outside cache was NOT touched");
}

int main(void) {
  @autoreleasepool {
    NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"nivovk-ux-test-%d", getpid()]];
    [NSFileManager.defaultManager createDirectoryAtPath:tmp withIntermediateDirectories:YES attributes:nil error:nil];
    testWatch(tmp);
    testGameRules(tmp);
    testPeCheck(tmp);
    testLibraries(tmp);
    testStorage(tmp);
    [NSFileManager.defaultManager removeItemAtPath:tmp error:nil];
    if (gFails == 0) {
      printf("ux_diag_test: ALL PASS\n");
      return 0;
    }
    fprintf(stderr, "ux_diag_test: %d FAILED\n", gFails);
    return 1;
  }
}
