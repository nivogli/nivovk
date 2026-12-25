// The phone page (src/phone.h) against the real panel, in a folder of its own and only on this Mac's loopback address.
// Copyright 2026 Sercan Firat, Nivogli · SPDX-License-Identifier: Apache-2.0
#define main nivovk_main
#include "../src/nivovk_panel.m"
#undef main
#import <WebKit/WebKit.h>
static int fails;
#define OK(c) do { if (!(c)) { fails++; fprintf(stderr, "FAIL %d: %s\n", __LINE__, #c); } } while (0)
static void spinFor(double s) { [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:s]]; }

// curl's output, with the status code on the last line
static NSString *curl(NSArray *args) {
  NSTask *t = [[NSTask alloc] init]; NSPipe *p = [NSPipe pipe];
  t.executableURL = [NSURL fileURLWithPath:@"/usr/bin/curl"];
  t.arguments = [@[@"-s", @"-m", @"8", @"-w", @"\n%{http_code}"] arrayByAddingObjectsFromArray:args];
  t.standardOutput = p;
  [t launchAndReturnError:nil];
  while (t.running) spinFor(0.01);
  return [[NSString alloc] initWithData:[p.fileHandleForReading readDataToEndOfFile] encoding:NSUTF8StringEncoding];
}
static BOOL code(NSString *r, int c) { return [r hasSuffix:[NSString stringWithFormat:@"\n%03d", c]]; }

static int ends;
@implementation NivoPanelController (Test)
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)a { (void)a; ends++; return NSTerminateCancel; }
- (NSString *)get:(NSString *)k {
  for (NSString *l in [[NSString stringWithContentsOfFile:ctrlPath encoding:NSUTF8StringEncoding error:nil] componentsSeparatedByString:@"\n"])
    if ([l hasPrefix:[k stringByAppendingString:@"="]]) return [l substringFromIndex:k.length + 1];
  return nil;
}
- (void)test:(NSString *)out {
  CGFloat tall = win.frame.size.height;
  OK(!phone && !popPhone.shown);
  [self onPhone:nil]; [phone stop]; spinFor(0.5);   // sets it up; the test then uses the loopback address
  OK([phone startOn:@"127.0.0.1"]);
  for (int i = 0; i < 100 && !phone.address; i++) spinFor(0.02);
  NSArray *a = [phone.address componentsSeparatedByString:@"/#"];
  OK(a.count == 2 && [a[1] length] == 32 && popPhone.shown && ivPhone.image && win.frame.size.height == tall);
  if (a.count != 2) return;
  if (out) {
    spinFor(0.6); 
    [[NSTask launchedTaskWithLaunchPath:@"/usr/sbin/screencapture" arguments:@[@"-x", @"-o", @"-l", @(popPhone.contentViewController.view.window.windowNumber).stringValue,
      [out stringByAppendingPathComponent:@"phone-code.png"]]] waitUntilExit];
  }
  NSString *base = a[0], *key = [@"X-Nivo-Key: " stringByAppendingString:a[1]], *state = [base stringByAppendingString:@"/state"], *set = [base stringByAppendingString:@"/set"];
  NSString *(^post)(NSString *) = ^(NSString *b) { return curl(@[@"-H", key, @"--data-raw", b, set]); };
  // Who may ask
  NSString *page = curl(@[base]);
  OK(code(page, 200) && [page containsString:@"<main"] && ![page containsString:a[1]]);
  OK(code(curl(@[state]), 403) && code(curl(@[@"-H", @"X-Nivo-Key: 00", state]), 403) && code(curl(@[@"-H", key, @"-H", @"Host: evil.example", state]), 403));
  OK(code(curl(@[@"--data-raw", @"{\"k\":\"sat\",\"v\":1.2}", set]), 403) && [[self get:@"sat"] doubleValue] != 1.2);
  OK(code(curl(@[@"-H", key, [base stringByAppendingString:@"/../etc/passwd"]]), 404));
  // The code goes away once a phone is there, stays away, and comes back with the button
  for (int i = 0; i < 30 && popPhone.shown; i++) spinFor(0.1);
  OK(!popPhone.shown && phone.address);
  [self onPhone:nil]; spinFor(0.4); OK(popPhone.shown);
  curl(@[@"-H", key, state]); spinFor(0.4); OK(popPhone.shown);
  [self onPhone:nil]; for (int i = 0; i < 30 && popPhone.shown; i++) spinFor(0.1);
  OK(!popPhone.shown && phone.address);
  // Reading
  NSString *s = curl(@[@"-H", key, state]);
  NSDictionary *d = [NSJSONSerialization JSONObjectWithData:[[s substringToIndex:s.length - 4] dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
  OK(code(s, 200) && [d[@"rows"] count] > 8);
  // Setting: slider, limits, switch, list, choices that don't exist or aren't available
  OK(code(post(@"{\"k\":\"sat\",\"v\":1.23}"), 200) && [[self get:@"sat"] isEqual:@"1.23"]);
  post(@"{\"k\":\"sat\",\"v\":99}"); OK([[self get:@"sat"] isEqual:@"1.50"]);
  post(@"{\"k\":\"mode\",\"v\":0}"); OK([[self get:@"mode"] isEqual:@"off"]);
  post(@"{\"k\":\"strength\",\"v\":0.5}"); OK([[self get:@"strength"] isEqual:@"1.00"]);   // hidden while NivoANE is off
  post(@"{\"k\":\"mode\",\"v\":1}"); OK([[self get:@"mode"] isEqual:@"on"]);
  post(@"{\"k\":\"fg\",\"v\":3,\"t\":\"NivoFG\"}"); OK([[self get:@"fg_engine"] isEqual:@"warp"] && [[self get:@"fg"] isEqual:@"on"]);
  post(@"{\"k\":\"warp_factor\",\"v\":1,\"t\":\"3×\"}"); OK([[self get:@"warp_factor"] isEqual:@"3"] && !rowWarp.hidden);
  // Fewer frames than chosen: the panel says why, and which cap helps
  NSString *fgt = [ctrlPath.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"fg.txt"], *stt = [ctrlPath.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"status.txt"];
  [@"shown=2 real=63 hz=120\n" writeToFile:fgt atomically:YES encoding:NSUTF8StringEncoding error:nil]; [self loadWhy];
  OK(!rowFgWhy.hidden && [lbFgWhy.stringValue containsString:@"63 real FPS"] && [lbFgWhy.stringValue hasSuffix:@"cap to 40 for 3×."]);
  segWarpFactor.selectedSegment = 2; [self onChanged:segWarpFactor]; [self loadWhy]; OK([lbFgWhy.stringValue hasSuffix:@"cap to 30 for 4×."]);
  segWarpFactor.selectedSegment = 1; [popFpsCap selectItemAtIndex:2]; [self onChanged:popFpsCap]; [self loadWhy]; OK(rowFgWhy.hidden);
  [popFpsCap selectItemAtIndex:0]; [self onChanged:popFpsCap];
  [@"shown=3 real=39 hz=120\n" writeToFile:fgt atomically:YES encoding:NSUTF8StringEncoding error:nil]; [self loadWhy]; OK(rowFgWhy.hidden);
  [@"fg=noupscale\napi=dx12\n" writeToFile:stt atomically:YES encoding:NSUTF8StringEncoding error:nil]; [self loadWhy]; OK([lbFgWhy.stringValue containsString:@"DLSS"]);
  [NSFileManager.defaultManager removeItemAtPath:stt error:nil];
  [@"shown=2 real=63 hz=120\n" writeToFile:fgt atomically:YES encoding:NSUTF8StringEncoding error:nil]; [self loadWhy];
  post(@"{\"k\":\"fg\",\"v\":2,\"t\":\"MAKO (not installed)\"}"); OK([[self get:@"fg_engine"] isEqual:@"warp"]);
  post(@"{\"k\":\"fg\",\"v\":1,\"t\":\"Something else\"}"); OK([[self get:@"fg_engine"] isEqual:@"warp"]);
  for (NSString *bad in @[@"{\"k\":\"fg\",\"v\":-1,\"t\":\"Off\"}", @"{\"k\":\"fg\",\"v\":1e300,\"t\":\"Off\"}", @"{\"k\":\"model\",\"v\":1}", @"{\"k\":\"fps_cap\",\"v\":2.5,\"t\":\"40 FPS\"}"]) OK(code(post(bad), 200));
  OK([[self get:@"fg"] isEqual:@"on"] && [[self get:@"model"] isEqual:@"open-ane6"] && [[self get:@"fps_cap"] isEqual:@"0"]);
  for (NSString *bad in @[@"[]", @"{\"k\":1,\"v\":1}", @"{\"k\":\"sat\"}", @"{\"k\":\"sat\",\"v\":\"1\"}", @"x"]) OK(code(post(bad), 400));
  OK(code(post([@"" stringByPaddingToLength:3000 withString:@"x" startingAtIndex:0]), 400));
  // The page itself, as a phone shows it
  WKWebView *w = [[WKWebView alloc] initWithFrame:NSMakeRect(0, 0, 390, 844)];
  NSWindow *off = [[NSWindow alloc] initWithContentRect:w.frame styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
  off.releasedWhenClosed = NO; off.contentView = w; [off setFrameOrigin:NSMakePoint(-3000, 0)]; [off orderBack:nil];
  [w loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:phone.address]]];
  spinFor(3);
  __block id got = nil;
  [w evaluateJavaScript:@"[document.querySelectorAll('.r').length,document.getElementById('n').textContent,document.documentElement.scrollWidth].join('|')" completionHandler:^(id r, NSError *e) { got = r ?: e; }];
  spinFor(0.5);
  NSArray *g = [[got description] componentsSeparatedByString:@"|"];
  OK(g.count == 3 && [g[0] intValue] > 8 && ![g[1] containsString:@"onnect"] && [g[2] intValue] <= 390);
  if (g.count != 3) fprintf(stderr, "page: %s\n", [got description].UTF8String);
  [w evaluateJavaScript:@"{const e=document.getElementById('c-contrast');e.value=1.4;e.dispatchEvent(new Event('input'))}0" completionHandler:nil];
  [w evaluateJavaScript:@"document.querySelector('#c-upscaler button').click()" completionHandler:nil];
  spinFor(1); OK([[self get:@"contrast"] isEqual:@"1.40"] && [[self get:@"upscaler"] isEqual:@"metalfx"]);
  if (out) {
    for (int i = 0; i < 2; i++) {
      if (i) { [w evaluateJavaScript:@"scrollTo(0,9999)" completionHandler:nil]; spinFor(0.4); }
      [w takeSnapshotWithConfiguration:nil completionHandler:^(NSImage *im, NSError *e) { (void)e;
        [[[NSBitmapImageRep imageRepWithData:im.TIFFRepresentation] representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[out stringByAppendingFormat:@"/phone-%d.png", i] atomically:YES]; }];
      spinFor(0.8);
    }
    NSView *v = win.contentView; NSBitmapImageRep *r = [v bitmapImageRepForCachingDisplayInRect:v.bounds];
    [v cacheDisplayInRect:v.bounds toBitmapImageRep:r];
    [[r representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[out stringByAppendingPathComponent:@"phone-panel.png"] atomically:YES];
  }
  // The code on the panel is the address
  CIImage *q = [CIImage imageWithData:ivPhone.image.TIFFRepresentation];
  NSArray *f = [[CIDetector detectorOfType:CIDetectorTypeQRCode context:nil options:nil] featuresInImage:q];
  OK(f.count == 1 && [[(CIQRCodeFeature *)f[0] messageString] isEqual:phone.address]);
  // The panel's window closed: the phone goes on, and the launcher's button brings the window back
  [win performClose:nil]; spinFor(0.4);
  OK(!win.visible && closed && phone.address && code(post(@"{\"k\":\"sat\",\"v\":1.11}"), 200) && [[self get:@"sat"] isEqual:@"1.11"]);
  [NSDistributedNotificationCenter.defaultCenter postNotificationName:@"NivoVKPanelShow" object:nil userInfo:nil deliverImmediately:YES];
  for (int i = 0; i < 30 && !win.visible; i++) spinFor(0.1);
  OK(win.visible && !closed && phone.address);
  // Off: nobody answers, and the old key doesn't come back
  [self onPhone:nil]; spinFor(0.4); [self onPhoneOff:nil]; for (int i = 0; i < 30 && popPhone.shown; i++) spinFor(0.1);
  OK(!phone.address && !popPhone.shown && code(curl(@[@"-H", key, state]), 0));
  OK([phone startOn:@"127.0.0.1"]); for (int i = 0; i < 100 && !phone.address; i++) spinFor(0.02);
  OK(phone.address && ![phone.address hasSuffix:a[1]]);
  // Closed, then off: nothing needs the panel any more
  ends = 0; [win performClose:nil]; spinFor(0.4); OK(!win.visible && !ends);
  [phone stop]; spinFor(0.4); OK(ends == 1);
  [self showWindow]; [win performClose:nil]; spinFor(0.4); OK(ends == 2);
  // Nothing stays behind: the phone page ends with the last game or store, the panel once the launcher is closed too
  [syncTimer invalidate];
  void (^checks)(int, BOOL, BOOL) = ^(int n, BOOL wine, BOOL launcher) { while (n--) [self session:wine launcher:launcher]; };
  BOOL (^again)(void) = ^BOOL { [self showWindow]; [phone startOn:@"127.0.0.1"]; for (int i = 0; i < 100 && !phone.address; i++) spinFor(0.02); ends = 0; return phone.address != nil; };
  sawWine = sawOwner = NO; noWine = noOwner = 0;
  OK(again()); checks(9, NO, NO); OK(phone.address && !ends);                       // on its own, window open: stays
  checks(1, NO, YES); checks(9, NO, YES); OK(phone.address && !ends);               // only the launcher: stays
  checks(1, YES, YES); checks(2, NO, YES); checks(1, YES, YES); checks(2, NO, YES); OK(phone.address);   // Wine restarts
  checks(1, NO, YES); spinFor(0.3); OK(!phone.address && !ends);                    // game over, launcher open: only the panel
  checks(2, NO, NO); OK(!ends); checks(1, NO, NO); OK(ends == 1);                   // launcher closed too
  OK(again()); checks(1, YES, NO); [win performClose:nil]; checks(9, YES, NO); OK(phone.address && !ends);   // game, window closed
  checks(3, NO, YES); spinFor(0.3); OK(!phone.address && ends);                     // game over: nothing needs it
  OK(again()); sawWine = sawOwner = NO; [win performClose:nil]; checks(3, NO, NO); OK(ends);   // never had a game or the launcher
  [phone stop];
  NSString *home = nivoHomeAddress(NULL);
  if (home) OK([home hasPrefix:@"192.168."] || [home hasPrefix:@"10."] || [home hasPrefix:@"172."]);
}
@end

int main(int argc, const char *argv[]) {
  @autoreleasepool {
    char h[] = "/tmp/nivovk-phone-test.XXXXXX";
    if (!mkdtemp(h)) return 2;
    setenv("NIVOVK_HOME", h, 1); unsetenv("MESA_KK_NR_CTRL"); unsetenv("NIVOVK_LUTS_DIR"); unsetenv("NIVOVK_MAKO_HOST"); unsetenv("FSR4_ROOT");
    NSApplication *app = NSApplication.sharedApplication;
    [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
    NivoPanelController *c = [[NivoPanelController alloc] init];
    app.delegate = c;
    [c applicationDidFinishLaunching:[NSNotification notificationWithName:@"x" object:nil]];
    spinFor(0.5);
    [c test:argc > 1 ? @(argv[1]) : nil];
    [NSFileManager.defaultManager removeItemAtPath:@(h) error:nil];
    fprintf(stderr, "phone_test: %d failed\n", fails);
    return fails ? 1 : 0;
  }
}
