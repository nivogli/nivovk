// The stutter line: make stutter-test
#import <Foundation/Foundation.h>
static NSString *nivoSupportDir(void) { return NSTemporaryDirectory(); }
#include "../src/stutter.h"
static int failed;
#define CHECK(x) do { if (!(x)) { failed++; printf("FAILED line %d: %s\n", __LINE__, #x); } } while (0)
static NSString *text(const char *json) { return nivoStutterText(nivoSlowFrames([NSData dataWithBytes:json length:strlen(json)])); }
int main(void) { @autoreleasepool {
  (void)nivoSlowFramesPath();
#define J(slow, sh, w, m, h, u) "{\"version\":1,\"frames\":9000,\"slow\":" #slow ",\"slow_ms\":9,\"shaders\":" #sh ",\"window\":" #w ",\"memory\":" #m ",\"heat\":" #h ",\"unknown\":" #u "}"
  CHECK(!text(J(4,4,0,0,0,0)));
  CHECK([text(J(12,7,0,0,0,5)) hasPrefix:@"12 short stutters last time. Most came while shaders"]);
  CHECK([text(J(12,6,0,0,0,6)) hasSuffix:@"no clear cause."]);
  CHECK([text(J(12,0,0,0,12,0)) containsString:@"hot"]);
  CHECK([text(J(12,1,0,9,2,0)) containsString:@"memory"]);
  CHECK(!text("") && !text("[]") && !text("{\"version\":2}") && !text("{\"version\":1,\"slow\":\"9\"}") && !text(J(-9,0,0,0,0,0)));
  printf("stutter_test: %d failed\n", failed);
  return failed != 0;
} }
