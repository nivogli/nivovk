// Controller detection helpers, captions, BT-mismatch tip, registry commands and prefix stamp migration (src/controller.h).
// Runs in a temporary NIVOVK_HOME and never touches your real NivoVK folder or Wine.
// Copyright 2026 Sercan Firat (Nivogli) · SPDX-License-Identifier: Apache-2.0
#define main nivovk_main
#include "../src/nivovk_launcher.m"
#undef main

static int fails;
#define OK(c) do { if (!(c)) { fails++; fprintf(stderr, "FAIL %d: %s\n", __LINE__, #c); } } while (0)

int main(void) {
  @autoreleasepool {
    char h[] = "/tmp/nivovk-controller-test.XXXXXX";
    if (!mkdtemp(h)) return 2;
    setenv("NIVOVK_HOME", h, 1);
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *home = @(h);
    if (![nivoSupportDir() isEqual:home]) return 2;
    [fm createDirectoryAtPath:nivoPrefixDir() withIntermediateDirectories:YES attributes:nil error:nil];

    // Config normalization & labels
    OK([nivoControllerMode(nil) isEqual:kControllerModeCompat]);
    OK([nivoControllerMode(@{}) isEqual:kControllerModeCompat]);
    OK([nivoControllerMode(@{@"controller_mode": @"bogus"}) isEqual:kControllerModeCompat]);
    OK([nivoControllerMode(@{@"controller_mode": @123}) isEqual:kControllerModeCompat]);
    OK([nivoControllerMode(@{@"controller_mode": @"compat"}) isEqual:kControllerModeCompat]);
    OK([nivoControllerMode(@{@"controller_mode": @"ps_usb"}) isEqual:kControllerModePsUsb]);
    OK([nivoControllerModeLabel(kControllerModeCompat) isEqual:@"Compatible (Xbox)"]);
    OK([nivoControllerModeLabel(kControllerModePsUsb) isEqual:@"PlayStation (USB)"]);

    // Controller classification & transports (USB, Bluetooth, Bluetooth Low Energy, DS4 dongle, DualSense, Edge, Xbox, Switch)
    NSDictionary *ds4Bt = nivoClassifyController(0x054C, 0x09CC, @"Wireless Controller", @"Bluetooth");
    OK([ds4Bt[@"kind"] isEqual:@"ds4"] && [ds4Bt[@"name"] isEqual:@"DualShock 4"] && [ds4Bt[@"transport"] isEqual:@"bluetooth"]);
    OK(nivoIsPlayStationController(ds4Bt));

    NSDictionary *ds4Usb = nivoClassifyController(0x054C, 0x05C4, @"Wireless Controller", @"USB");
    OK([ds4Usb[@"kind"] isEqual:@"ds4"] && [ds4Usb[@"name"] isEqual:@"DualShock 4"] && [ds4Usb[@"transport"] isEqual:@"usb"]);

    NSDictionary *ds4Dongle = nivoClassifyController(0x054C, 0x0BA0, @"", @"USB");
    OK([ds4Dongle[@"kind"] isEqual:@"ds4"] && [ds4Dongle[@"name"] containsString:@"Adaptor"] && [ds4Dongle[@"transport"] isEqual:@"usb"]);

    NSDictionary *dsUsb = nivoClassifyController(0x054C, 0x0CE6, @"DualSense Wireless Controller", @"USB");
    OK([dsUsb[@"kind"] isEqual:@"dualsense"] && [dsUsb[@"name"] isEqual:@"DualSense"] && [dsUsb[@"transport"] isEqual:@"usb"]);
    OK(nivoIsPlayStationController(dsUsb));

    NSDictionary *dsEdgeBle = nivoClassifyController(0x054C, 0x0DF2, @"DualSense Edge Wireless Controller", @"Bluetooth Low Energy");
    OK([dsEdgeBle[@"kind"] isEqual:@"dualsense"] && [dsEdgeBle[@"name"] isEqual:@"DualSense Edge"] && [dsEdgeBle[@"transport"] isEqual:@"bluetooth"]);
    OK(nivoIsPlayStationController(dsEdgeBle));

    NSDictionary *xboxBle = nivoClassifyController(0x045E, 0x0B13, @"Xbox Wireless Controller", @"Bluetooth Low Energy");
    OK([xboxBle[@"kind"] isEqual:@"xbox"] && [xboxBle[@"transport"] isEqual:@"bluetooth"] && !nivoIsPlayStationController(xboxBle));

    NSDictionary *swPro = nivoClassifyController(0x057E, 0x2009, @"", @"Bluetooth");
    OK([swPro[@"kind"] isEqual:@"switch"] && [swPro[@"name"] containsString:@"Switch Pro"] && !nivoIsPlayStationController(swPro));

    NSDictionary *joyConL = nivoClassifyController(0x057E, 0x2006, @"", @"Bluetooth");
    NSDictionary *joyConR = nivoClassifyController(0x057E, 0x2007, @"", @"Bluetooth");
    OK([joyConL[@"kind"] isEqual:@"switch"] && [joyConL[@"name"] containsString:@"Joy-Con"]);
    OK([joyConR[@"kind"] isEqual:@"switch"] && [joyConR[@"name"] containsString:@"Joy-Con"]);

    NSDictionary *genericPad = nivoClassifyController(0x2DC8, 0x3106, @"8BitDo Ultimate", @"USB");
    OK([genericPad[@"kind"] isEqual:@"other"] && [genericPad[@"name"] isEqual:@"8BitDo Ultimate"] && [genericPad[@"transport"] isEqual:@"usb"]);

    // Full doctor summary vs compact UI summary
    OK(nivoControllersSummary(@[], NO) == nil);
    OK([nivoControllersSummary(@[ds4Bt], NO) isEqual:@"DualShock 4 (Bluetooth)"]);
    OK([nivoControllersSummary(@[ds4Bt], YES) isEqual:@"DualShock 4 (Bluetooth, 054c:09cc)"]);
    OK([nivoControllersSummary(@[dsUsb, xboxBle], NO) isEqual:@"DualSense (USB), Xbox Wireless Controller (Bluetooth)"]);
    OK(nivoControllersUiSummary(@[]) == nil);
    OK([nivoControllersUiSummary(@[xboxBle]) isEqual:@"Xbox Wireless Controller (Bluetooth)"]);
    OK([nivoControllersUiSummary(@[xboxBle, dsUsb]) isEqual:@"DualSense (USB) + 1 more"]);
    OK([nivoControllersUiSummary(@[xboxBle, ds4Bt, dsUsb]) isEqual:@"DualSense (USB) + 2 more"]);

    // Pending-restart consistency (including active == nil while Wine is running)
    OK(!nivoControllerModePending(kControllerModeCompat, kControllerModeCompat, YES));
    OK(!nivoControllerModePending(kControllerModePsUsb, kControllerModeCompat, NO));
    OK(nivoControllerModePending(kControllerModePsUsb, kControllerModeCompat, YES));
    OK(nivoControllerModePending(kControllerModeCompat, nil, YES));
    OK(!nivoControllerModePending(kControllerModeCompat, nil, NO));

    // Bluetooth mismatch tip for main window Suggestions card
    OK(nivoControllerBtMismatchTip(kControllerModeCompat, @[ds4Bt]) == nil);
    OK(nivoControllerBtMismatchTip(kControllerModePsUsb, @[]) == nil);
    OK(nivoControllerBtMismatchTip(kControllerModePsUsb, @[xboxBle]) == nil);
    OK(nivoControllerBtMismatchTip(kControllerModePsUsb, @[ds4Bt, dsUsb]) == nil);   // USB PS pad present -> no mismatch
    NSDictionary *btTip = nivoControllerBtMismatchTip(kControllerModePsUsb, @[ds4Bt]);
    OK(btTip && [btTip[@"action"] isEqual:@"controller_compat"] && [btTip[@"text"] containsString:@"DualShock 4 is on Bluetooth"]);

    // Captions: concise, plain English, no hidraw/SDL/Wine jargon, accurate pending/game-running notices
    NSString *cNone = nivoControllerCaption(kControllerModeCompat, kControllerModeCompat, NO, nil, @[]);
    OK([cNone containsString:@"Xbox buttons"] && ![cNone containsString:@"\n"] && ![cNone.lowercaseString containsString:@"hidraw"]);

    NSString *cPsBtCompat = nivoControllerCaption(kControllerModeCompat, kControllerModeCompat, NO, nil, @[ds4Bt]);
    OK([cPsBtCompat containsString:@"DualShock 4 (Bluetooth)"] && [cPsBtCompat containsString:@"USB"] && ![cPsBtCompat containsString:@"Detected:"]);

    NSString *cPsUsbCompat = nivoControllerCaption(kControllerModeCompat, kControllerModeCompat, NO, nil, @[ds4Usb]);
    OK([cPsUsbCompat containsString:@"DualShock 4 (USB)"] && [cPsUsbCompat containsString:@"PlayStation (USB)"]);

    NSString *cPsBtWrongMode = nivoControllerCaption(kControllerModePsUsb, kControllerModePsUsb, NO, nil, @[ds4Bt]);
    OK([cPsBtWrongMode containsString:@"DualShock 4 is on Bluetooth"] && [cPsBtWrongMode containsString:@"Compatible (Xbox)"]);

    // Both PS USB and PS BT connected at once: USB pad is present, compact "+ 1 more", no BT-only warning
    NSString *cPsBoth = nivoControllerCaption(kControllerModePsUsb, kControllerModePsUsb, NO, nil, @[ds4Bt, dsUsb]);
    OK([cPsBoth containsString:@"DualSense (USB) + 1 more"] && [cPsBoth containsString:@"Steam Input"] && ![cPsBoth containsString:@"is on Bluetooth"]);

    // Pending notice when Steam is open (no game) vs when a game is running
    NSString *cPendingSteam = nivoControllerCaption(kControllerModePsUsb, kControllerModeCompat, YES, nil, @[ds4Usb]);
    OK([cPendingSteam containsString:@"\nApplies next time you click Play, or close Steam now."]);

    NSString *cPendingGame = nivoControllerCaption(kControllerModePsUsb, kControllerModeCompat, YES, @"DOOM: The Dark Ages", @[ds4Usb]);
    OK([cPendingGame containsString:@"\nQuit DOOM: The Dark Ages to apply this change."]);

    NSString *cNilActiveRunning = nivoControllerCaption(kControllerModeCompat, nil, YES, nil, @[ds4Bt]);
    OK([cNilActiveRunning containsString:@"close Steam now"]);

    NSString *cNotRunning = nivoControllerCaption(kControllerModePsUsb, kControllerModeCompat, NO, nil, @[ds4Usb]);
    OK(![cNotRunning containsString:@"\n"]);

    // Registry command generation
    NSArray<NSArray<NSString *> *> *regCompat = nivoControllerRegCommands(kControllerModeCompat);
    OK(regCompat.count == 2);
    OK([regCompat[0] containsObject:@"DisableHidraw"] && [regCompat[0] containsObject:@"1"]);
    OK([regCompat[1] containsObject:@"Enable SDL"] && [regCompat[1] containsObject:@"1"]);

    NSArray<NSArray<NSString *> *> *regPs = nivoControllerRegCommands(kControllerModePsUsb);
    OK(regPs.count == 3);
    OK([regPs[0] containsObject:@"DisableHidraw"] && [regPs[0] containsObject:@"0"]);
    OK([regPs[1] containsObject:@"Enable SDL"] && [regPs[1] containsObject:@"1"]);
    OK([regPs[2] containsObject:@"HKLM\\System\\CurrentControlSet\\Services\\winebus\\Devices\\045e"] && [regPs[2] containsObject:@"0"]);

    // Missing system.reg is a no-op (returns YES without invoking Wine)
    NSString *err = nil;
    OK(nivoSyncControllerModeInPrefix(@"/usr/bin/false", kControllerModePsUsb, &err) && !err);

    // Invalid stamp content: nil without legacy file, compat with legacy file
    [@"garbage\n" writeToFile:nivoControllerStampPath() atomically:YES encoding:NSUTF8StringEncoding error:nil];
    OK(nivoActiveControllerMode() == nil);
    [@"1" writeToFile:nivoLegacyHidrawStampPath() atomically:YES encoding:NSUTF8StringEncoding error:nil];
    OK([nivoActiveControllerMode() isEqual:kControllerModeCompat]);
    [fm removeItemAtPath:nivoControllerStampPath() error:nil];

    // Legacy stamp migration in prefix dir (without invoking Wine)
    NSString *sysReg = [nivoPrefixDir() stringByAppendingPathComponent:@"system.reg"];
    [@"WINE REGISTRY Version 2\n" writeToFile:sysReg atomically:YES encoding:NSUTF8StringEncoding error:nil];
    OK([nivoActiveControllerMode() isEqual:kControllerModeCompat]);
    OK(nivoSyncControllerModeInPrefix(@"/nonexistent-wine", kControllerModeCompat, &err) && !err);
    OK([fm fileExistsAtPath:nivoControllerStampPath()] && ![fm fileExistsAtPath:nivoLegacyHidrawStampPath()]);
    OK([nivoActiveControllerMode() isEqual:kControllerModeCompat]);

    // Switching mode with a failing Wine binary must fail cleanly with a real error (not nivoWhyStillOpen) and keep stamp
    err = nil;
    OK(!nivoSyncControllerModeInPrefix(@"/usr/bin/false", kControllerModePsUsb, &err));
    OK(err && [err containsString:@"Could not update the controller setting"]);
    OK([nivoActiveControllerMode() isEqual:kControllerModeCompat]);

    // Live IORegistry scan must run synchronously without crashing or opening devices
    NSArray *live = nivoConnectedControllers();
    OK([live isKindOfClass:NSArray.class]);

    [fm removeItemAtPath:home error:nil];
    fprintf(stderr, "controller_test: %d failed\n", fails);
    return fails ? 1 : 0;
  }
}
