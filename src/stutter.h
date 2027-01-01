// What slowed single frames down in the last session. The Vulkan driver counts them (mtl_slow_frames.m,
// MESA_KK_SLOW_FRAMES) and writes a small JSON file every 30 seconds; DirectX 12 games have none.

static NSString *nivoSlowFramesPath(void) { return [nivoSupportDir() stringByAppendingPathComponent:@"slow_frames.json"]; }

// The counts, or nil if the file is not one of ours.
static NSDictionary *nivoSlowFrames(NSData *d) {
  if (!d.length || d.length > 4096) return nil;
  NSDictionary *j = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
  if (![j isKindOfClass:NSDictionary.class] || ![j[@"version"] isEqual:@1]) return nil;
  NSMutableDictionary *m = [NSMutableDictionary dictionary];
  for (NSString *k in @[@"frames", @"slow", @"shaders", @"window", @"memory", @"heat", @"unknown"]) {
    if (![j[k] isKindOfClass:NSNumber.class] || [j[k] longLongValue] < 0) return nil;
    m[k] = j[k];
  }
  return m;
}

// One line, or nil when the game ran smoothly. Names a cause only if it explains more than half.
// What came with more than half of the slow frames: a key of `s`, or nil.
static NSString *nivoStutterCause(NSDictionary *s) {
  if (![s isKindOfClass:NSDictionary.class]) return nil;
  for (NSString *k in @[@"shaders", @"window", @"memory", @"heat"]) if ([s[k] longLongValue] * 2 > [s[@"slow"] longLongValue]) return k;
  return nil;
}

static NSString *nivoStutterText(NSDictionary *s) {
  if (![s isKindOfClass:NSDictionary.class]) return nil;
  long long slow = [s[@"slow"] longLongValue];
  if (slow < 5) return nil;
  NSDictionary *why = @{
    @"shaders": @"Most came while shaders were compiling, which gets better the more you play.",
    @"window": @"Most came when the game changed its window or resolution.",
    @"memory": @"Most came while graphics memory was almost full. Lower textures or close other apps.",
    @"heat": @"Most came while the Mac was hot. An FPS cap in the panel helps.",
  };
  NSString *cause = nivoStutterCause(s);
  return [NSString stringWithFormat:@"%lld short stutters last time. %@", slow, cause ? why[cause] : @"NivoVK found no clear cause."];
}
