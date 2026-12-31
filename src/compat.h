// Copyright 2026 Sercan Firat, Nivogli. Apache-2.0.
// How games run: the public list people add to on GitHub (compat/ in this repo makes it). NivoVK downloads the whole
// list once a day, so nobody learns which games are installed, and opens a filled-in form. It sends nothing itself.

static NSString *const kCompatListUrl = @"https://nivogli.github.io/nivovk-compat/games.json";
static NSString *const kCompatPageUrl = @"https://nivogli.github.io/nivovk-compat/";
static NSString *const kCompatFormUrl = @"https://github.com/nivogli/nivovk-compat/issues/new";

static NSString *nivoCompatFile(void) { return [nivoSupportDir() stringByAppendingPathComponent:@"compat.json"]; }
static NSArray<NSString *> *nivoRatings(void) { return @[@"Runs well", @"Playable with problems", @"Starts but not playable", @"Doesn't start"]; }
static NSString *nivoRatingText(id code) {
  NSUInteger i = [code isKindOfClass:NSString.class] ? [@[@"good", @"ok", @"bad", @"none"] indexOfObject:code] : NSNotFound;
  return i == NSNotFound ? nil : nivoRatings()[i];
}

// The same game from different stores: letters and digits only, as key() in compat/build.py.
static NSString *nivoCompatKey(NSString *name) {
  NSMutableCharacterSet *keep = [NSCharacterSet.alphanumericCharacterSet mutableCopy];
  [keep formIntersectionWithCharacterSet:NSCharacterSet.nonBaseCharacterSet.invertedSet];
  return [[(name ?: @"").decomposedStringWithCompatibilityMapping.lowercaseString componentsSeparatedByCharactersInSet:keep.invertedSet] componentsJoinedByString:@""];
}

static NSString *nivoCompatId(NSDictionary *game) {
  NSString *a = game[@"appid"];
  for (NSString *s in @[@"epic", @"gog", @"bnet"])
    if ([a hasPrefix:[s stringByAppendingString:@"-"]]) return [NSString stringWithFormat:@"%@:%@", s, [a substringFromIndex:s.length + 1]];
  return !a.length || nivoIsLocalId(a) ? @"" : [@"steam:" stringByAppendingString:a];
}

static NSString *nivoChipFamily(NSString *brand) {   // "Apple M5 Pro" -> "M5"
  NSRange r = [brand rangeOfString:@"\\bM[0-9]{1,2}\\b" options:NSRegularExpressionSearch];
  return r.location == NSNotFound ? nil : [brand substringWithRange:r];
}

// What is in the list counts only if it looks as expected: it comes from the network.
static NSArray<NSDictionary *> *nivoCompatGames(NSData *d) {
  id o = d.length && d.length < 8u << 20 ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
  if (![o isKindOfClass:NSDictionary.class] || ![o[@"version"] isEqual:@1] || ![o[@"games"] isKindOfClass:NSArray.class]) return nil;
  NSMutableArray *out = [NSMutableArray array];
  for (id g in o[@"games"])
    if ([g isKindOfClass:NSDictionary.class] && [g[@"key"] isKindOfClass:NSString.class] && [g[@"ids"] isKindOfClass:NSArray.class] &&
        [g[@"reports"] isKindOfClass:NSNumber.class] && nivoRatingText(g[@"verdict"]) && [g[@"chips"] isKindOfClass:NSDictionary.class]) [out addObject:g];
  return out;
}

static NSDictionary *nivoCompatFor(NSDictionary *game, NSArray<NSDictionary *> *list) {
  NSString *ident = nivoCompatId(game), *key = nivoCompatKey(game[@"name"]);
  if (ident.length) for (NSDictionary *g in list) if ([g[@"ids"] containsObject:ident]) return g;
  if (key.length) for (NSDictionary *g in list) if ([g[@"key"] isEqual:key]) return g;
  return nil;
}

// "Runs well · 12 reports · 4 on M5"; when this chip does better or worse, that is said too.
static NSString *nivoCompatText(NSDictionary *entry, NSString *family) {
  if (!entry) return @"No ratings yet";
  long n = [entry[@"reports"] longValue];
  NSString *s = [NSString stringWithFormat:@"%@ · %ld rating%s", nivoRatingText(entry[@"verdict"]), n, n == 1 ? "" : "s"];
  NSDictionary *c = family ? entry[@"chips"][family] : nil;
  if (![c isKindOfClass:NSDictionary.class] || ![c[@"reports"] isKindOfClass:NSNumber.class]) return s;
  s = [s stringByAppendingFormat:@" · %ld on %@", [c[@"reports"] longValue], family];
  NSString *own = nivoRatingText(c[@"verdict"]);
  return own && ![c[@"verdict"] isEqual:entry[@"verdict"]] ? [s stringByAppendingFormat:@": %@", own] : s;
}

// ---- Tested by NivoVK: compat/known.json, which comes with the list ----

// What an entry may set, in the order of the game's page: key, what it is called, value -> text, value when nothing is saved
static NSArray<NSArray *> *nivoKnownOptions(void) {
  NSDictionary *sw = @{@YES: @"on", @NO: @"off"};
  return @[
    @[@"retina", @"Full Retina resolution", sw, @YES],
    @[@"dlss_hook", @"Upscaler hook (DLSS / XeSS)", sw, @NO],
    @[@"mako_fg", @"MAKO frame generation", sw, @NO],
    @[@"ray_tracing", @"Ray tracing", sw, @NO],
    @[@"gfx_backend", @"Graphics", @{@"auto": @"Vulkan / DX 11 & 12", @"d3dmetal": @"D3DMetal 4 (DX12)", @"wined3d": @"Legacy (WineD3D)", @"mach9_kk": @"Fallback (Stock Vulkan)"}, @"auto"],
    @[@"metal3", @"Metal 3 for D3DMetal", sw, @NO],
    @[@"shader_compiler", @"Shader compiler", @{@"air": @"Fast (AIR)", @"msl": @"Standard (MSL)"}, @"air"],
    @[@"cpu_emu", @"Processor translation", @{@"crossarch": @"CrossArch", @"fex": @"FEX"}, @"crossarch"],
    @[@"mem_guard", @"Memory Guard", @{@"off": @"Off", @"trim": @"On (trim only)", @"auto": @"Auto", @"6gb": @"6 GB", @"8gb": @"8 GB", @"10gb": @"10 GB", @"12gb": @"12 GB", @"16gb": @"16 GB"}, @"off"],
    @[@"spatial_upscale", @"Spatial scaling", @{@"off": @"Off", @"metalfx": @"MetalFX Spatial", @"cas": @"Sharp (CAS)"}, @"off"],
  ];
}

static BOOL nivoKnownSetOK(id set) {
  if (![set isKindOfClass:NSDictionary.class]) return NO;
  NSMutableDictionary *rest = [set mutableCopy];
  for (NSArray *o in nivoKnownOptions()) {
    id v = rest[o[0]];
    if (!v) continue;
    if ([o[3] isKindOfClass:NSNumber.class] ? CFGetTypeID((__bridge CFTypeRef)v) != CFBooleanGetTypeID()
                                            : ![v isKindOfClass:NSString.class] || !o[2][v]) return NO;
    [rest removeObjectForKey:o[0]];
  }
  id args = rest[@"args"];
  if (args) {
    if (![args isKindOfClass:NSArray.class] || ![args count] || [args count] > 4) return NO;
    NSPredicate *ok = [NSPredicate predicateWithFormat:@"SELF MATCHES %@", @"[-+][A-Za-z0-9_.=:-]{1,64}"];
    for (id a in args) if (![a isKindOfClass:NSString.class] || ![ok evaluateWithObject:a]) return NO;
    [rest removeObjectForKey:@"args"];
  }
  return !rest.count;
}

// The entries that count for this NivoVK and macOS. One with a setting that is unknown here keeps only its rating and
// note: half of the settings could be worse than none.
static NSArray<NSDictionary *> *nivoKnownGames(NSData *d, NSString *version, NSInteger macos) {
  id o = d.length && d.length < 8u << 20 ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
  if (![o isKindOfClass:NSDictionary.class] || ![o[@"version"] isEqual:@1] || ![o[@"known"] isKindOfClass:NSArray.class]) return nil;
  NSMutableArray *out = [NSMutableArray array];
  for (id g in o[@"known"]) {
    if (![g isKindOfClass:NSDictionary.class] || ![g[@"key"] isKindOfClass:NSString.class] || ![g[@"key"] length] || ![g[@"ids"] isKindOfClass:NSArray.class] ||
        ![g[@"rev"] isKindOfClass:NSNumber.class] || !nivoRatingText(g[@"verdict"]) || ![g[@"tested"] isKindOfClass:NSDictionary.class]) continue;
    BOOL ok = YES;
    for (NSString *k in @[@"nivovk", @"chip", @"macos", @"date"]) ok = ok && [g[@"tested"][k] isKindOfClass:NSString.class];
    if (g[@"note"] && (![g[@"note"] isKindOfClass:NSString.class] || [g[@"note"] length] > 200)) ok = NO;
    if (g[@"min_nivovk"] && (![g[@"min_nivovk"] isKindOfClass:NSString.class] || nivoCompareSemver(g[@"min_nivovk"], version) == NSOrderedDescending)) ok = NO;
    if (g[@"macos"] && (![g[@"macos"] isKindOfClass:NSArray.class] || ![g[@"macos"] containsObject:@(macos)])) ok = NO;
    if (!ok) continue;
    NSMutableDictionary *e = [g mutableCopy];
    if (e[@"set"] && !nivoKnownSetOK(e[@"set"])) [e removeObjectForKey:@"set"];
    [out addObject:e];
  }
  return out;
}

static NSString *nivoKnownText(NSDictionary *k) { return [@"Tested by NivoVK: " stringByAppendingString:nivoRatingText(k[@"verdict"])]; }
static NSString *nivoKnownTested(NSDictionary *k) {
  NSDictionary *t = k[@"tested"];
  return [NSString stringWithFormat:@"NivoVK %@, %@, macOS %@, %@", t[@"nivovk"], t[@"chip"], t[@"macos"], t[@"date"]];
}

static NSArray<NSString *> *nivoKnownNewArgs(NSDictionary *set, NSDictionary *profile) {
  NSArray *have = nivoSplitArgs([profile[@"extra_args"] isKindOfClass:NSString.class] ? profile[@"extra_args"] : @"");
  NSMutableArray *add = [NSMutableArray array];
  for (NSString *a in set[@"args"]) if (![have containsObject:a]) [add addObject:a];
  return add;
}

// Epic and Battle.net start their games themselves, with the arguments set there.
static void nivoKnownApply(NSMutableDictionary *profile, NSDictionary *set, BOOL storeManaged) {
  for (NSArray *o in nivoKnownOptions()) if (set[o[0]]) profile[o[0]] = set[o[0]];
  NSArray *add = storeManaged ? @[] : nivoKnownNewArgs(set, profile);
  if (!add.count) return;
  NSString *old = [profile[@"extra_args"] isKindOfClass:NSString.class] ? profile[@"extra_args"] : @"";
  profile[@"extra_args"] = [(old.length ? [old stringByAppendingString:@" "] : @"") stringByAppendingString:[add componentsJoinedByString:@" "]];
}

// The suggestion card for a tested game, or nil when there is nothing to say.
static NSDictionary *nivoKnownTip(NSDictionary *k, NSDictionary *game, NSDictionary *profile, BOOL hasD3DMetal, BOOL hasCrossArch, BOOL hasMakoFG) {
  if (!k) return nil;
  NSDictionary *set = k[@"set"];
  NSString *ident = [NSString stringWithFormat:@"known:%@:%@", k[@"key"], k[@"rev"]];
  NSString *note = [k[@"note"] length] ? [@" " stringByAppendingString:k[@"note"]] : @"";
  BOOL gptk = ([set[@"gfx_backend"] isEqual:@"d3dmetal"] && !hasD3DMetal) || ([set[@"cpu_emu"] isEqual:@"crossarch"] && !hasCrossArch);
  BOOL mako = [set[@"mako_fg"] boolValue] && !hasMakoFG;
  if (gptk || mako)   // its own ID: turned down or not, the settings are offered once the add-on is there
    return @{@"id": [ident stringByAppendingString:@":addon"], @"action": @"settings", @"apply": @"Open Settings",
             @"text": [NSString stringWithFormat:@"The tested settings for this game need %@. Add it in Settings.%@",
                       gptk && mako ? @"the Game Porting Toolkit and MAKO FG" : gptk ? @"the Game Porting Toolkit" : @"MAKO FG", note]};
  NSMutableArray<NSString *> *diff = [NSMutableArray array];
  for (NSArray *o in nivoKnownOptions()) {
    id want = set[o[0]], have = profile[o[0]] ?: o[3];
    if (want && ![want isEqual:have]) [diff addObject:[NSString stringWithFormat:@"%@: %@", o[1], o[2][want]]];
  }
  BOOL storeManaged = game[@"epic"] || game[@"bnet"];
  NSArray *args = nivoKnownNewArgs(set, storeManaged ? nil : profile);
  NSString *argText = args.count ? [NSString stringWithFormat:@"launch argument%@ %@", args.count == 1 ? @"" : @"s", [args componentsJoinedByString:@" "]] : nil;
  if (argText && !storeManaged) [diff addObject:argText];
  NSString *there = argText && storeManaged ? [NSString stringWithFormat:@" Set the %@ in %@.", argText, game[@"bnet"] ? @"Battle.net" : @"Epic"] : @"";
  if (diff.count)
    return @{@"id": ident, @"action": @"known", @"value": set, @"apply": @"Apply",
             @"text": [NSString stringWithFormat:@"Tested settings for this game: %@ (takes effect next launch).%@%@", [diff componentsJoinedByString:@", "], there, note]};
  if (there.length)
    return @{@"id": ident, @"action": @"none", @"text": [NSString stringWithFormat:@"Tested for this game:%@%@", there, note]};
  if (note.length && ![k[@"verdict"] isEqual:@"good"])
    return @{@"id": ident, @"action": @"none", @"text": [NSString stringWithFormat:@"%@.%@", nivoKnownText(k), note]};
  return nil;
}

// Whether a general suggestion would go against a tested setting. Also when the card was turned down: the two would
// otherwise take turns.
static BOOL nivoKnownOverrides(NSDictionary *k, NSDictionary *tip) {
  NSDictionary *set = k[@"set"];
  NSString *t = tip[@"id"], *act = tip[@"action"];
  if (set[@"gfx_backend"] && [@[@"vk_auto", @"dx12_d3dmetal", @"pre_vk_auto", @"pre_dx12_d3dmetal"] containsObject:t]) return YES;
  if (set[@"retina"] && [act isEqual:@"retina_off"]) return YES;
  if (set[@"dlss_hook"] && [act isEqual:@"dlss_on"]) return YES;
  return set[@"mako_fg"] && [act isEqual:@"mako_on"];
}

static NSURL *nivoCompatPage(NSDictionary *entry) {
  NSString *k = [entry[@"key"] stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.alphanumericCharacterSet];
  return [NSURL URLWithString:k.length ? [NSString stringWithFormat:@"%@#%@", kCompatPageUrl, k] : kCompatPageUrl];
}

// e.g. "DirectX 11 · DXMT". Only states what was actually observed in the last run.
static NSString *nivoApiRouteText(NSDictionary *lastRun) {
  if (![lastRun isKindOfClass:NSDictionary.class]) return @"";
  NSDictionary *apis = @{@"dx12": @"DirectX 12", @"dx11": @"DirectX 11", @"dx9": @"DirectX 9", @"vulkan": @"Vulkan"};
  NSDictionary *routes = @{@"kosmickrisp": @"KosmicKrisp", @"dxmt": @"DXMT", @"d3dmetal": @"D3DMetal", @"wined3d": @"WineD3D"};
  NSString *api = apis[lastRun[@"api"] ?: @""];
  NSString *route = routes[lastRun[@"route"] ?: @""];
  if (api && route) return [NSString stringWithFormat:@"%@ · %@", api, route];
  if (!api && [lastRun[@"route"] isEqualToString:@"kosmickrisp"]) return @"Vulkan · KosmicKrisp";
  return api ?: route ?: @"";
}

// What changes speed or whether a game starts. No launch arguments: people may have put anything there.
static NSString *nivoCompatSettings(NSDictionary *p, NSString *ctrl) {
  NSMutableArray *a = [NSMutableArray array];
  NSDictionary *gfx = @{@"d3dmetal": @"D3DMetal", @"wined3d": @"WineD3D", @"mach9_kk": @"KosmicKrisp"};
  [a addObject:[@"Graphics: " stringByAppendingString:gfx[p[@"gfx_backend"] ?: @""] ?: @"Automatic"]];
  if ([p[@"gfx_backend"] isEqual:@"d3dmetal"] && [p[@"metal3"] boolValue]) [a addObject:@"Metal 3"];
  if ([[p[@"shader_compiler"] description].lowercaseString isEqual:@"air"]) [a addObject:@"AIR compiler"];
  if ([[p[@"cpu_emu"] description].lowercaseString isEqual:@"crossarch"]) [a addObject:@"CrossArch"];
  [a addObject:!p[@"retina"] || [p[@"retina"] boolValue] ? @"Retina on" : @"Retina off"];
  NSMutableDictionary *c = [NSMutableDictionary dictionary];
  for (NSString *l in [ctrl componentsSeparatedByString:@"\n"]) {
    NSRange eq = [l rangeOfString:@"="];
    if (eq.location != NSNotFound) c[[l substringToIndex:eq.location]] = [l substringFromIndex:eq.location + 1];
  }
  BOOL on = ![c[@"mode"] isEqual:@"off"];
  if ([p[@"gfx_backend"] ?: @"auto" isEqual:@"auto"] && [p[@"ray_tracing"] boolValue]) [a addObject:@"Ray tracing on"];
  if ([p[@"gfx_backend"] ?: @"auto" isEqual:@"auto"] && [p[@"driver"] isKindOfClass:NSString.class] && [p[@"driver"] length])
    [a addObject:[@"Driver " stringByAppendingString:p[@"driver"]]];
  if ([p[@"dlss_hook"] boolValue]) [a addObject:@"DLSS on"];
  NSString *mg = [(p[@"mem_guard"] ?: @"off") description].lowercaseString;
  if (![p[@"gfx_backend"] ?: @"auto" isEqual:@"mach9_kk"] && ![mg isEqual:@"off"])
    [a addObject:[@"Memory Guard: " stringByAppendingString:mg]];
  if ([p[@"mako_fg"] boolValue]) [a addObject:@"MAKO frame generation"];
  else if (on && c[@"fg"] && ![c[@"fg"] isEqual:@"off"]) [a addObject:@"Frame generation"];
  return [a componentsJoinedByString:@", "];
}

static NSArray<NSString *> *nivoCompatFields(NSDictionary *game, NSDictionary *profile, NSString *rating, NSString *fps) {
  NSOperatingSystemVersion v = NSProcessInfo.processInfo.operatingSystemVersion;
  // The panel's settings are the last started game's; those of the others are put away (nivoSwitchGamePreset)
  NSString *home = nivoSupportDir(), *act = [NSString stringWithContentsOfFile:[home stringByAppendingPathComponent:@"active_appid"] encoding:NSUTF8StringEncoding error:nil];
  BOOL active = [[act stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] isEqual:game[@"appid"]];
  NSString *ctrl = [NSString stringWithContentsOfFile:active ? nivoCtrlPath() : [home stringByAppendingFormat:@"/presets/%@.txt", game[@"appid"]]
                                             encoding:NSUTF8StringEncoding error:nil];
  NSString *settings = nivoCompatSettings(profile, ctrl);
  id rawRuns = nivoLoadConfig()[@"last_run"];
  NSDictionary *allRuns = [rawRuns isKindOfClass:NSDictionary.class] ? rawRuns : nil;
  NSString *apiRoute = nivoApiRouteText(allRuns[game[@"appid"]]);
  if (apiRoute.length) settings = [NSString stringWithFormat:@"%@, %@", settings, apiRoute];
  return @[@"game", game[@"name"] ?: @"", @"ids", nivoCompatId(game), @"rating", rating ?: @"",
           @"chip", nivoSysctl("machdep.cpu.brand_string"),
           @"memory", [NSString stringWithFormat:@"%llu GB", NSProcessInfo.processInfo.physicalMemory >> 30],
           @"macos", [NSString stringWithFormat:@"%ld.%ld%@", (long)v.majorVersion, (long)v.minorVersion, v.patchVersion ? [NSString stringWithFormat:@".%ld", (long)v.patchVersion] : @""],
           @"nivovk", kNivoVKVersion, @"wine", nivoWineText(), @"settings", settings, @"fps", fps ?: @""];
}

static NSURL *nivoCompatFormURL(NSDictionary *game, NSDictionary *profile, NSString *rating, NSString *fps) {
  NSArray *base = @[@"template", @"report.yml", @"title", [@"Report: " stringByAppendingString:game[@"name"] ?: @""]];
  NSArray *f = [base arrayByAddingObjectsFromArray:nivoCompatFields(game, profile, rating, fps)];
  NSMutableArray *q = [NSMutableArray array];
  for (NSUInteger i = 0; i + 1 < f.count; i += 2) if ([f[i + 1] length]) [q addObject:[NSURLQueryItem queryItemWithName:f[i] value:f[i + 1]]];
  NSURLComponents *u = [NSURLComponents componentsWithString:kCompatFormUrl];
  u.queryItems = q;
  u.percentEncodedQuery = [u.percentEncodedQuery stringByReplacingOccurrencesOfString:@"+" withString:@"%2B"];
  return u.URL;
}

static NSURL *nivoCompatMailURL(NSDictionary *game, NSDictionary *profile, NSString *rating, NSString *fps) {
  NSArray *f = nivoCompatFields(game, profile, rating, fps);
  NSMutableString *b = [NSMutableString stringWithString:@"Game rating for NivoVK:\n\n"];
  for (NSUInteger i = 0; i + 1 < f.count; i += 2)
    if ([f[i + 1] length]) [b appendFormat:@"%@: %@\n", f[i], f[i + 1]];
  [b appendString:@"\nNotes (optional):\n"];
  NSURLComponents *u = [[NSURLComponents alloc] init];
  u.scheme = @"mailto";
  u.path = kSupportEmail;
  u.queryItems = @[[NSURLQueryItem queryItemWithName:@"subject" value:[NSString stringWithFormat:@"NivoVK Rating: %@", game[@"name"] ?: @""]],
                   [NSURLQueryItem queryItemWithName:@"body" value:b]];
  u.percentEncodedQuery = [u.percentEncodedQuery stringByReplacingOccurrencesOfString:@"+" withString:@"%2B"];
  return u.URL;
}

// Fetch at most once a day, even if the last attempt failed (e.g. offline or not published yet).
static BOOL nivoShouldFetchCompat(NSDictionary *cfg, BOOL fileExists, double now) {
  if (cfg[@"auto_check_updates"] != nil && ![cfg[@"auto_check_updates"] boolValue]) return NO;
  double last = [cfg[@"last_compat_check"] doubleValue];
  if (last > 0 && now - last < 86400.0) return NO;
  return !fileExists || now - last >= 86400.0;
}

// Keeps the old list when the new one can't be had or makes no sense.
static BOOL nivoFetchCompat(void) {
  NSTask *t = [[NSTask alloc] init];
  t.executableURL = [NSURL fileURLWithPath:@"/usr/bin/curl"];
  t.arguments = @[@"-fsSL", @"--proto", @"=https", @"--proto-redir", @"=https", @"--connect-timeout", @"8", @"--max-time", @"20",
                  @"--max-filesize", @"8000000", @"-H", @"User-Agent: NivoVK", kCompatListUrl];
  NSPipe *p = [NSPipe pipe];
  t.standardOutput = p;
  t.standardError = NSFileHandle.fileHandleWithNullDevice;
  if (![t launchAndReturnError:nil]) return NO;
  NSData *d = [p.fileHandleForReading readDataToEndOfFile];
  [t waitUntilExit];
  return t.terminationStatus == 0 && nivoCompatGames(d) && [d writeToFile:nivoCompatFile() atomically:YES];
}
