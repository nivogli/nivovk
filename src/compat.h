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
  if ([[p[@"shader_compiler"] description].lowercaseString isEqual:@"air"]) [a addObject:@"AIR compiler"];
  if ([[p[@"cpu_emu"] description].lowercaseString isEqual:@"crossarch"]) [a addObject:@"CrossArch"];
  [a addObject:!p[@"retina"] || [p[@"retina"] boolValue] ? @"Retina on" : @"Retina off"];
  NSMutableDictionary *c = [NSMutableDictionary dictionary];
  for (NSString *l in [ctrl componentsSeparatedByString:@"\n"]) {
    NSRange eq = [l rangeOfString:@"="];
    if (eq.location != NSNotFound) c[[l substringToIndex:eq.location]] = [l substringFromIndex:eq.location + 1];
  }
  BOOL on = ![c[@"mode"] isEqual:@"off"];
  if ([p[@"dlss_hook"] boolValue]) [a addObject:@"DLSS on"];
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
