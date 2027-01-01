// Heat and Low Power Mode, for the panel and the page of a game. macOS only says how hot the Mac is, not how much slower it runs,
// so no text here claims lost FPS. "Fair" is normal while playing and is not shown.
// Copyright 2026 Sercan Firat, Nivogli · SPDX-License-Identifier: Apache-2.0
static BOOL nivoIsHot(NSProcessInfoThermalState heat) { return heat >= NSProcessInfoThermalStateSerious; }

// While a game runs, nil when there is nothing to say.
static __unused NSString *nivoHeatText(NSProcessInfoThermalState heat, BOOL lowPower, BOOL capped) {
  if (nivoIsHot(heat))
    return [@"Your Mac is hot and may slow down. " stringByAppendingString:capped ? @"Lower resolution or graphics settings help."
                                                                                  : @"A Real FPS cap keeps it cooler."];
  return lowPower ? @"Low Power Mode is on. Games may run slower." : nil;
}

// About the last session: seconds the Mac was hot and in Low Power Mode. Short moments are not worth a line.
enum { kNivoHeatMinSeconds = 30 };
static __unused NSString *nivoHeatLastText(NSDictionary *run) {
  NSInteger (^secs)(NSString *) = ^NSInteger(NSString *k) { return [run[k] isKindOfClass:NSNumber.class] ? [run[k] integerValue] : 0; };
  if (secs(@"hot_s") >= kNivoHeatMinSeconds) return @"Your Mac got hot last time. An FPS cap in the panel keeps it cooler.";
  return secs(@"low_power_s") >= kNivoHeatMinSeconds ? @"Low Power Mode was on last time. Games may run slower with it." : nil;
}
