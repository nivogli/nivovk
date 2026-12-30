// NivoVK — Controller detection (read-only IORegistry) and WineBus mode sync.
// Copyright 2026 Sercan Firat (Nivogli) · SPDX-License-Identifier: Apache-2.0
//
// Included by nivovk_launcher.m. Reads HID device properties from IORegistry without opening
// any IOHIDDevice, so macOS never prompts for Input Monitoring permissions and CLI commands
// work synchronously without a CFRunLoop.

#import <IOKit/IOKitLib.h>
#import <IOKit/hid/IOHIDKeys.h>

static NSString *const kControllerModeCompat = @"compat";
static NSString *const kControllerModePsUsb = @"ps_usb";

static NSString *nivoControllerMode(NSDictionary *cfg) {
  id v = [cfg isKindOfClass:NSDictionary.class] ? cfg[@"controller_mode"] : nil;
  if ([v isKindOfClass:NSString.class] && [v isEqualToString:kControllerModePsUsb])
    return kControllerModePsUsb;
  return kControllerModeCompat;
}

static NSString *nivoControllerModeLabel(NSString *mode) {
  return [mode isEqualToString:kControllerModePsUsb]
      ? @"PlayStation (USB)"
      : @"Compatible (Xbox)";
}

static NSString *nivoControllerStampPath(void) {
  return [nivoPrefixDir() stringByAppendingPathComponent:@".nivovk-controller-mode"];
}

static NSString *nivoLegacyHidrawStampPath(void) {
  return [nivoPrefixDir() stringByAppendingPathComponent:@".nivovk-hidraw-fix"];
}

// Active controller mode already written to the prefix, or nil if the prefix has not been configured yet.
static NSString *nivoActiveControllerMode(void) {
  NSString *s = [NSString stringWithContentsOfFile:nivoControllerStampPath() encoding:NSUTF8StringEncoding error:nil];
  s = [s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  if ([s isEqualToString:kControllerModeCompat] || [s isEqualToString:kControllerModePsUsb]) return s;
  if ([NSFileManager.defaultManager fileExistsAtPath:nivoLegacyHidrawStampPath()])
    return kControllerModeCompat;
  return nil;
}

// Single source of truth for whether a running Wine prefix needs a restart to apply wantMode.
static BOOL nivoControllerModePending(NSString *wantMode, NSString *activeMode, BOOL wineRunning) {
  NSString *want = [wantMode isEqualToString:kControllerModePsUsb] ? kControllerModePsUsb : kControllerModeCompat;
  return wineRunning && ![activeMode isEqualToString:want];
}

static NSString *nivoNormalizeControllerTransport(NSString *transport) {
  if (![transport isKindOfClass:NSString.class] || !transport.length) return @"other";
  if ([transport isEqualToString:@kIOHIDTransportUSBValue] || [transport caseInsensitiveCompare:@"USB"] == NSOrderedSame)
    return @"usb";
  if ([transport isEqualToString:@kIOHIDTransportBluetoothValue] ||
      [transport isEqualToString:@kIOHIDTransportBluetoothLowEnergyValue] ||
      [transport.lowercaseString containsString:@"bluetooth"])
    return @"bluetooth";
  return @"other";
}

static NSString *nivoControllerTransportLabel(NSString *transport) {
  if ([transport isEqualToString:@"usb"]) return @"USB";
  if ([transport isEqualToString:@"bluetooth"]) return @"Bluetooth";
  return @"connected";
}

// Pure classification helper (also used directly by unit tests).
static NSDictionary<NSString *, id> *nivoClassifyController(uint32_t vid, uint32_t pid,
                                                            NSString *product, NSString *transport) {
  NSString *tr = nivoNormalizeControllerTransport(transport);
  NSString *kind = @"other";
  NSString *name = [product isKindOfClass:NSString.class]
      ? [product stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]
      : @"";

  if (vid == 0x054C) {
    if (pid == 0x05C4 || pid == 0x09CC) {
      kind = @"ds4";
      name = @"DualShock 4";
    } else if (pid == 0x0BA0) {
      kind = @"ds4";
      name = @"DualShock 4 (USB Wireless Adaptor)";
    } else if (pid == 0x0CE6) {
      kind = @"dualsense";
      name = @"DualSense";
    } else if (pid == 0x0DF2) {
      kind = @"dualsense";
      name = @"DualSense Edge";
    }
  } else if (vid == 0x045E) {
    kind = @"xbox";
    if (!name.length) name = @"Xbox Controller";
  } else if (vid == 0x057E && (pid == 0x2006 || pid == 0x2007 || pid == 0x2009)) {
    kind = @"switch";
    if (!name.length) name = (pid == 0x2009) ? @"Nintendo Switch Pro Controller" : @"Nintendo Joy-Con";
  }

  if (!name.length) name = @"Game Controller";
  return @{
    @"vid": @(vid),
    @"pid": @(pid),
    @"name": name,
    @"kind": kind,
    @"transport": tr,
  };
}

static BOOL nivoIsPlayStationController(NSDictionary *c) {
  NSString *k = c[@"kind"];
  return [k isEqualToString:@"ds4"] || [k isEqualToString:@"dualsense"];
}

static uint32_t nivoIORegUint32(io_registry_entry_t entry, CFStringRef key, BOOL *found) {
  CFTypeRef ref = IORegistryEntryCreateCFProperty(entry, key, kCFAllocatorDefault, 0);
  if (!ref) {
    if (found) *found = NO;
    return 0;
  }
  uint32_t out = 0;
  BOOL ok = NO;
  if (CFGetTypeID(ref) == CFNumberGetTypeID()) {
    int64_t v = 0;
    if (CFNumberGetValue((CFNumberRef)ref, kCFNumberSInt64Type, &v)) {
      out = (uint32_t)v;
      ok = YES;
    }
  }
  CFRelease(ref);
  if (found) *found = ok;
  return out;
}

static NSString *nivoIORegString(io_registry_entry_t entry, CFStringRef key) {
  CFTypeRef ref = IORegistryEntryCreateCFProperty(entry, key, kCFAllocatorDefault, 0);
  if (!ref) return nil;
  NSString *out = nil;
  if (CFGetTypeID(ref) == CFStringGetTypeID())
    out = [(__bridge NSString *)ref copy];
  CFRelease(ref);
  return out;
}

// Synchronous, read-only scan of connected joysticks and gamepads via IORegistry.
static NSArray<NSDictionary<NSString *, id> *> *nivoConnectedControllers(void) {
  CFMutableDictionaryRef matching = IOServiceMatching(kIOHIDDeviceKey);
  if (!matching) return @[];
  io_iterator_t iter = IO_OBJECT_NULL;
  if (IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iter) != KERN_SUCCESS) return @[];

  NSMutableArray<NSDictionary<NSString *, id> *> *list = [NSMutableArray array];
  NSMutableSet<NSString *> *seen = [NSMutableSet set];
  io_service_t svc;
  while ((svc = IOIteratorNext(iter)) != IO_OBJECT_NULL) {
    BOOL hasPage = NO, hasUsage = NO;
    uint32_t page = nivoIORegUint32(svc, CFSTR(kIOHIDPrimaryUsagePageKey), &hasPage);
    uint32_t usage = nivoIORegUint32(svc, CFSTR(kIOHIDPrimaryUsageKey), &hasUsage);
    // Generic Desktop (0x01) Joystick (0x04) or GamePad (0x05) only — matches Wine's bus_iohid.c.
    if (hasPage && hasUsage && page == 0x01 && (usage == 0x04 || usage == 0x05)) {
      uint32_t vid = nivoIORegUint32(svc, CFSTR(kIOHIDVendorIDKey), NULL);
      uint32_t pid = nivoIORegUint32(svc, CFSTR(kIOHIDProductIDKey), NULL);
      if (vid || pid) {
        NSString *product = nivoIORegString(svc, CFSTR(kIOHIDProductKey));
        NSString *transport = nivoIORegString(svc, CFSTR(kIOHIDTransportKey));
        NSString *serial = nivoIORegString(svc, CFSTR(kIOHIDSerialNumberKey));
        BOOL hasLoc = NO;
        uint32_t loc = nivoIORegUint32(svc, CFSTR(kIOHIDLocationIDKey), &hasLoc);
        NSDictionary *info = nivoClassifyController(vid, pid, product, transport);
        NSString *idPart = serial.length ? serial : (hasLoc && loc ? [NSString stringWithFormat:@"loc:%08x", loc] : info[@"name"]);
        NSString *dedup = [NSString stringWithFormat:@"%04x:%04x:%@:%@", vid, pid, info[@"transport"], idPart];
        if (![seen containsObject:dedup]) {
          [seen addObject:dedup];
          [list addObject:info];
        }
      }
    }
    IOObjectRelease(svc);
  }
  IOObjectRelease(iter);
  return list;
}

// Full summary for `nivovk doctor` and problem reports.
static NSString *nivoControllersSummary(NSArray<NSDictionary *> *controllers, BOOL includeIds) {
  if (!controllers.count) return nil;
  NSMutableArray<NSString *> *parts = [NSMutableArray arrayWithCapacity:controllers.count];
  for (NSDictionary *c in controllers) {
    NSString *tr = nivoControllerTransportLabel(c[@"transport"]);
    if (includeIds) {
      [parts addObject:[NSString stringWithFormat:@"%@ (%@, %04x:%04x)",
                        c[@"name"], tr, [c[@"vid"] unsignedIntValue], [c[@"pid"] unsignedIntValue]]];
    } else {
      [parts addObject:[NSString stringWithFormat:@"%@ (%@)", c[@"name"], tr]];
    }
  }
  return [parts componentsJoinedByString:@", "];
}

// Compact single-lead summary for the Settings caption (prioritizes PlayStation pads so multi-pad
// setups stay concise without expanding the Settings window).
static NSString *nivoControllersUiSummary(NSArray<NSDictionary *> *controllers) {
  if (!controllers.count) return nil;
  NSDictionary *lead = controllers.firstObject;
  for (NSDictionary *c in controllers) {
    if (nivoIsPlayStationController(c)) {
      lead = c;
      if ([c[@"transport"] isEqualToString:@"usb"]) break;
    }
  }
  NSString *base = [NSString stringWithFormat:@"%@ (%@)", lead[@"name"], nivoControllerTransportLabel(lead[@"transport"])];
  if (controllers.count > 1)
    return [NSString stringWithFormat:@"%@ + %lu more", base, (unsigned long)(controllers.count - 1)];
  return base;
}

// Suggestion for the main Launcher window when PlayStation (USB) mode is selected but the user
// connected a PlayStation controller over Bluetooth (no USB PlayStation controller attached).
static NSDictionary<NSString *, NSString *> *nivoControllerBtMismatchTip(NSString *wantMode,
                                                                         NSArray<NSDictionary *> *controllers) {
  if (![wantMode isEqualToString:kControllerModePsUsb]) return nil;
  NSString *btName = nil;
  for (NSDictionary *c in controllers) {
    if (!nivoIsPlayStationController(c)) continue;
    if ([c[@"transport"] isEqualToString:@"usb"]) return nil;
    if ([c[@"transport"] isEqualToString:@"bluetooth"] && !btName) btName = c[@"name"];
  }
  if (!btName.length) return nil;
  return @{
    @"id": @"controller_bt_mismatch",
    @"action": @"controller_compat",
    @"apply": @"Switch to Compatible (Xbox)",
    @"text": [NSString stringWithFormat:@"%@ is on Bluetooth. PlayStation (USB) needs a USB cable.", btName],
  };
}

// Pure, concise caption builder for Settings UI (target <= 2 lines in normal state, +1 line when pending).
static NSString *nivoControllerCaption(NSString *wantMode, NSString *activeMode, BOOL wineRunning,
                                       NSString *runningGameName, NSArray<NSDictionary *> *controllers) {
  NSString *want = [wantMode isEqualToString:kControllerModePsUsb] ? kControllerModePsUsb : kControllerModeCompat;
  BOOL pending = nivoControllerModePending(want, activeMode, wineRunning);
  NSDictionary *psUsb = nil, *psBt = nil;
  for (NSDictionary *c in controllers) {
    if (!nivoIsPlayStationController(c)) continue;
    if ([c[@"transport"] isEqualToString:@"usb"] && !psUsb) psUsb = c;
    else if ([c[@"transport"] isEqualToString:@"bluetooth"] && !psBt) psBt = c;
  }

  NSString *lead = nivoControllersUiSummary(controllers);
  NSString *main = nil;
  if ([want isEqualToString:kControllerModePsUsb]) {
    if (psBt && !psUsb) {
      main = [NSString stringWithFormat:@"%@ is on Bluetooth. Plug in a USB cable, or switch to Compatible (Xbox).", psBt[@"name"]];
    } else if (lead.length) {
      main = [NSString stringWithFormat:@"%@. Turn Steam Input off per game if Xbox icons still show.", lead];
    } else {
      main = @"PlayStation icons over USB. Turn Steam Input off per game if Xbox icons still show.";
    }
  } else {
    if (psUsb) {
      main = [NSString stringWithFormat:@"%@. Switch to PlayStation (USB) for PlayStation icons.", lead];
    } else if (psBt) {
      main = [NSString stringWithFormat:@"%@. Shows Xbox buttons; use USB for PlayStation icons.", lead];
    } else if (lead.length) {
      main = [NSString stringWithFormat:@"%@. Works over Bluetooth and USB.", lead];
    } else {
      main = @"Works over Bluetooth and USB. Games show Xbox buttons.";
    }
  }

  if (!pending) return main;
  NSString *note = runningGameName.length
      ? [NSString stringWithFormat:@"Quit %@ to apply this change.", runningGameName]
      : @"Applies next time you click Play, or close Steam now.";
  return [NSString stringWithFormat:@"%@\n%@", main, note];
}

// Registry commands Wine needs for each controller mode (pure helper for unit tests).
static NSArray<NSArray<NSString *> *> *nivoControllerRegCommands(NSString *mode) {
  BOOL psUsb = [mode isEqualToString:kControllerModePsUsb];
  NSMutableArray<NSArray<NSString *> *> *cmds = [NSMutableArray arrayWithObjects:
    @[@"reg", @"add", @"HKLM\\System\\CurrentControlSet\\Services\\winebus",
      @"/v", @"DisableHidraw", @"/t", @"REG_DWORD", @"/d", psUsb ? @"0" : @"1", @"/f"],
    @[@"reg", @"add", @"HKLM\\System\\CurrentControlSet\\Services\\winebus",
      @"/v", @"Enable SDL", @"/t", @"REG_DWORD", @"/d", @"1", @"/f"],
    nil];
  if (psUsb) {
    // Keep Microsoft Xbox controllers on SDL even while hidraw is enabled for USB PlayStation pads.
    [cmds addObject:@[@"reg", @"add", @"HKLM\\System\\CurrentControlSet\\Services\\winebus\\Devices\\045e",
                      @"/v", @"Hidraw", @"/t", @"REG_DWORD", @"/d", @"0", @"/f"]];
  }
  return cmds;
}

static BOOL nivoControllerNeedsRestart(NSString *wantMode) {
  BOOL wineRunning = nivoFindPrefixProc(^BOOL(NSString *exe) { (void)exe; return YES; }, nil) != 0;
  return nivoControllerModePending(wantMode, nivoActiveControllerMode(), wineRunning);
}

// Applies the chosen WineBus controller mode to the prefix when needed.
// The caller makes sure no game is running when a restart is needed; returns NO and fills outErr if the
// prefix could not be stopped or if updating the registry/stamp failed.
static BOOL nivoSyncControllerModeInPrefix(NSString *wine, NSString *wantMode, NSString * __autoreleasing *outErr) {
  NSFileManager *fm = NSFileManager.defaultManager;
  if (!wine || ![fm fileExistsAtPath:[nivoPrefixDir() stringByAppendingPathComponent:@"system.reg"]]) return YES;
  NSString *want = [wantMode isEqualToString:kControllerModePsUsb] ? kControllerModePsUsb : kControllerModeCompat;
  NSString *stampPath = nivoControllerStampPath();
  NSString *active = nivoActiveControllerMode();
  if ([active isEqualToString:want]) {
    // Migrate legacy .nivovk-hidraw-fix stamp without touching Wine.
    if (![fm fileExistsAtPath:stampPath] &&
        [want writeToFile:stampPath atomically:YES encoding:NSUTF8StringEncoding error:nil]) {
      [fm removeItemAtPath:nivoLegacyHidrawStampPath() error:nil];
    }
    return YES;
  }

  if (nivoFindPrefixProc(^BOOL(NSString *exe) { (void)exe; return YES; }, nil) != 0 && !nivoStopPrefix(wine)) {
    if (outErr) *outErr = nivoWhyStillOpen();
    return NO;
  }

  BOOL started = NO;
  for (NSArray<NSString *> *args in nivoControllerRegCommands(want)) {
    int rc = nivoRunWine(wine, args);
    if (rc != 0) {
      if (started) nivoStopPrefix(wine);   // best-effort cleanup if an earlier reg add started Wine
      if (outErr) *outErr = @"Could not update the controller setting in Wine.";
      return NO;
    }
    started = YES;
  }
  // `reg` starts wineserver/winedevice with the old winebus options, so stop the prefix so the next start reads them.
  if (!nivoStopPrefix(wine)) {
    if (outErr) *outErr = nivoWhyStillOpen();
    return NO;
  }
  NSError *writeErr = nil;
  if (![want writeToFile:stampPath atomically:YES encoding:NSUTF8StringEncoding error:&writeErr]) {
    if (outErr) *outErr = writeErr.localizedDescription ?: @"Could not save the controller setting.";
    return NO;
  }
  [fm removeItemAtPath:nivoLegacyHidrawStampPath() error:nil];
  return YES;
}
