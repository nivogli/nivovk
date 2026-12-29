// The panel's options on a phone: a small web page from this Mac, only in the home network and only while it is switched on.
// The page can read the options and set one of them, nothing else.
// Copyright 2026 Sercan Firat, Nivogli · SPDX-License-Identifier: Apache-2.0
#import <CoreImage/CoreImage.h>
#import <Network/Network.h>
#import <Security/Security.h>
#include <arpa/inet.h>
#include <ifaddrs.h>
#include <net/if.h>

static NSString *const kPhonePage =
@"<!doctype html><html lang=en><meta charset=utf-8><meta name=viewport content='width=device-width,initial-scale=1'><title>NivoVK</title><style>"
@":root{color-scheme:dark}*{box-sizing:border-box}body{margin:0 auto;max-width:520px;padding:20px 16px 48px;background:#121214;color:#f2f2f4;font:16px -apple-system,system-ui,sans-serif}"
@"h1{font-size:22px;margin:0 0 4px}h2{font-size:17px;margin:28px 0 4px}p{margin:4px 0;color:#ffb454;font-size:14px}"
@".r{display:flex;align-items:center;gap:12px;min-height:48px}.r>label{flex:0 0 108px;color:#c4c4cc}.r>:nth-child(2){flex:1;min-width:0}"
@"select,button{height:40px;border:0;border-radius:10px;background:#2a2a2f;color:inherit;font:inherit;padding:0 12px;width:100%}"
@".s{display:flex;gap:4px;background:#2a2a2f;border-radius:10px;padding:3px}.s button{height:34px;border-radius:8px;background:none;padding:0 4px}.s button[aria-pressed=true]{background:#5b6cff}"
@":disabled{opacity:.4}input[type=range]{width:100%;height:32px;accent-color:#5b6cff}input[type=checkbox]{flex:0 0 26px!important;height:26px;margin-left:auto;accent-color:#5b6cff}"
@"output{flex:0 0 40px;text-align:right;font-variant-numeric:tabular-nums;color:#c4c4cc}</style>"
@"<h1 id=g>NivoVK</h1><p id=n role=status>Connecting…</p><main id=m></main><script>"
@"const K=location.hash.slice(1),M=document.getElementById('m'),G=document.getElementById('g'),N=document.getElementById('n');"
@"let last='',held=0,busy=0,first=1,next=null;"
@"const el=(t,p)=>Object.assign(document.createElement(t),p||{});"
@"async function call(path,body){const c=new AbortController(),t=setTimeout(()=>c.abort(),4000);try{const r=await fetch(path,{method:body?'POST':'GET',headers:{'X-Nivo-Key':K},body:body&&JSON.stringify(body),cache:'no-store',signal:c.signal});"
@"if(r.status==403)throw 'This code is no longer valid. Scan the new one on the Mac.';return await r.text()}catch(e){throw typeof e=='string'?e:'Not connected. Is the phone button on the Mac still on?'}finally{clearTimeout(t)}}"
@"async function send(b){next=b;if(busy)return;busy=1;try{while(next){const x=next;next=null;show(await call('/set',x))}}catch(e){N.textContent=e;last=''}busy=0}"
@"function show(t){if(t==last||held||next)return;last=t;const s=JSON.parse(t);G.textContent=s.game;N.textContent=s.note;const f=document.createDocumentFragment();"
@"for(const o of s.rows){if(o.type=='head'){f.append(el('h2',{textContent:o.label}));continue}"
@"const d=el('div',{className:'r'}),id='c-'+o.k;d.append(el('label',{textContent:o.label,htmlFor:id}));"
@"if(o.type=='seg'){const g=el('div',{className:'s',id});g.setAttribute('role','group');g.setAttribute('aria-label',o.label);o.opts.forEach((t,i)=>{const b=el('button',{textContent:t,disabled:!o.on[i],onclick:()=>send({k:o.k,v:i,t})});b.setAttribute('aria-pressed',i==o.v);g.append(b)});d.append(g)}"
@"else if(o.type=='list'){const e=el('select',{id});o.opts.forEach((t,i)=>e.append(el('option',{textContent:t,value:i,disabled:!o.on[i],selected:i==o.v})));e.onfocus=()=>held=1;e.onblur=()=>held=0;e.onchange=()=>{held=0;send({k:o.k,v:+e.value,t:o.opts[e.value]});e.blur()};d.append(e)}"
@"else if(o.type=='switch')d.append(el('input',{type:'checkbox',id,checked:!!o.v,onchange:e=>send({k:o.k,v:e.target.checked?1:0})}));"
@"else{const v=el('output',{textContent:o.v.toFixed(2)}),e=el('input',{type:'range',id,min:o.min,max:o.max,step:.01,value:o.v});"
@"e.oninput=()=>{v.textContent=(+e.value).toFixed(2);send({k:o.k,v:+e.value})};e.onpointerdown=()=>held=1;e.onpointerup=e.onpointercancel=()=>held=0;d.append(e,v)}"
@"f.append(d)}M.replaceChildren(f)}"
@"async function poll(){if((first||!document.hidden)&&!busy&&!held)try{first=0;show(await call('/state'))}catch(e){N.textContent=e;last=''}setTimeout(poll,1000)}poll()</script></html>";

@interface NivoPhone : NSObject
@property (copy) NSDictionary *(^state)(void);
@property (copy) BOOL (^set)(NSString *key, double value, NSString *title);
@property (copy) void (^changed)(void);             // address is there, or it stopped
@property (copy) void (^connected)(void);           // the first phone since the start
@property (readonly) NSString *address;             // what the QR code holds; nil while off
- (BOOL)startOn:(NSString *)ip;                     // nil: the home network
- (void)stop;
- (BOOL)networkIsGone;
@end

// The Mac's address in the home network and its netmask, nil without one. VPNs and Internet Sharing don't count.
static NSString *nivoHomeAddress(in_addr_t *outMask) {
  struct ifaddrs *list = NULL;
  NSString *found = nil;
  if (getifaddrs(&list) != 0) return nil;
  for (struct ifaddrs *i = list; i && !found; i = i->ifa_next) {
    if (!i->ifa_addr || i->ifa_addr->sa_family != AF_INET || !i->ifa_netmask || strncmp(i->ifa_name, "en", 2) != 0) continue;
    if ((i->ifa_flags & (IFF_UP | IFF_RUNNING | IFF_LOOPBACK | IFF_POINTOPOINT)) != (IFF_UP | IFF_RUNNING)) continue;
    struct in_addr a = ((struct sockaddr_in *)i->ifa_addr)->sin_addr;
    uint32_t h = ntohl(a.s_addr);
    if ((h >> 24) != 10 && (h >> 20) != 0xAC1 && (h >> 16) != 0xC0A8) continue;
    char s[INET_ADDRSTRLEN];
    if (!inet_ntop(AF_INET, &a, s, sizeof s)) continue;
    found = @(s);
    if (outMask) *outMask = ((struct sockaddr_in *)i->ifa_netmask)->sin_addr.s_addr;
  }
  freeifaddrs(list);
  return found;
}

static NSImage *nivoQrImage(NSString *text, CGFloat side) {
  CIFilter *f = [CIFilter filterWithName:@"CIQRCodeGenerator"];
  [f setValue:[text dataUsingEncoding:NSUTF8StringEncoding] forKey:@"inputMessage"];
  [f setValue:@"M" forKey:@"inputCorrectionLevel"];
  CIImage *q = f.outputImage;
  if (!q) return nil;
  CGFloat n = q.extent.size.width, scale = MAX(1, floor(side * 2 / (n + 6)));   // whole pixels, with a white edge
  NSCIImageRep *rep = [NSCIImageRep imageRepWithCIImage:[q imageByApplyingTransform:CGAffineTransformMakeScale(scale, scale)]];
  CGFloat w = n * scale / 2;
  return [NSImage imageWithSize:NSMakeSize(side, side) flipped:NO drawingHandler:^BOOL(NSRect r) {
    [NSColor.whiteColor setFill];
    NSRectFill(r);
    NSGraphicsContext.currentContext.imageInterpolation = NSImageInterpolationNone;
    return [rep drawInRect:NSMakeRect((side - w) / 2, (side - w) / 2, w, w)];
  }];
}

@implementation NivoPhone {
  nw_listener_t listener;
  NSMutableSet *open;
  NSString *key, *host, *ip;
  in_addr_t mask;
  BOOL home, seen;
}

- (NSString *)address { return host ? [NSString stringWithFormat:@"http://%@/#%@", host, key] : nil; }

// Everything runs on the main queue: a phone sends a few small requests a second.
- (BOOL)startOn:(NSString *)fixed {
  [self stop];
  mask = htonl(0xFF000000);
  home = !fixed;
  ip = fixed ?: nivoHomeAddress(&mask);
  uint8_t r[16];
  if (!ip || SecRandomCopyBytes(kSecRandomDefault, sizeof r, r) != errSecSuccess) return NO;
  NSMutableString *k = [NSMutableString string];
  for (size_t i = 0; i < sizeof r; i++) [k appendFormat:@"%02x", r[i]];
  key = k;
  seen = NO;
  open = [NSMutableSet set];
  nw_parameters_t p = nw_parameters_create_secure_tcp(NW_PARAMETERS_DISABLE_PROTOCOL, NW_PARAMETERS_DEFAULT_CONFIGURATION);
  nw_parameters_set_local_endpoint(p, nw_endpoint_create_host(ip.UTF8String, "0"));   // this address only, any free port
  nw_listener_t l = listener = nw_listener_create(p);
  if (!l) return NO;
  __weak NivoPhone *me = self;
  nw_listener_set_queue(l, dispatch_get_main_queue());
  nw_listener_set_new_connection_handler(l, ^(nw_connection_t c) { [me accept:c]; });
  nw_listener_set_state_changed_handler(l, ^(nw_listener_state_t s, nw_error_t e) {
    (void)e;
    NivoPhone *o = me;
    if (!o || o->listener != l) return;
    if (s == nw_listener_state_ready) {
      o->host = [NSString stringWithFormat:@"%@:%u", o->ip, nw_listener_get_port(l)];
      if (o.changed) o.changed();
    } else if (s == nw_listener_state_failed) [o stop];
  });
  nw_listener_start(l);
  return YES;
}

- (void)stop {
  if (!listener) return;
  nw_listener_cancel(listener);
  listener = nil;
  for (nw_connection_t c in open) nw_connection_cancel(c);
  [open removeAllObjects];
  key = host = nil;
  if (self.changed) self.changed();
}

- (BOOL)networkIsGone { return listener && home && ![nivoHomeAddress(NULL) isEqual:ip]; }

- (void)close:(nw_connection_t)c { nw_connection_cancel(c); [open removeObject:c]; }

- (void)accept:(nw_connection_t)c {
  nw_connection_set_queue(c, dispatch_get_main_queue());
  nw_endpoint_t ep = nw_connection_copy_endpoint(c);  // owns the address below
  const struct sockaddr *a = nw_endpoint_get_address(ep);
  struct in_addr mine;
  inet_pton(AF_INET, ip.UTF8String, &mine);
  if (!listener || open.count >= 16 || !a || a->sa_family != AF_INET ||
      ((((const struct sockaddr_in *)a)->sin_addr.s_addr ^ mine.s_addr) & mask)) { nw_connection_cancel(c); return; }
  [open addObject:c];
  __weak NivoPhone *me = self;
  nw_connection_set_state_changed_handler(c, ^(nw_connection_state_t s, nw_error_t e) {
    (void)e;
    if (s == nw_connection_state_failed) [me close:c];
  });
  nw_connection_start(c);
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [me close:c]; });
  [self read:c into:[NSMutableData data]];
}

- (void)read:(nw_connection_t)c into:(NSMutableData *)buf {
  __weak NivoPhone *me = self;
  nw_connection_receive(c, 1, 4096, ^(dispatch_data_t d, nw_content_context_t ctx, bool done, nw_error_t e) {
    (void)ctx;
    NivoPhone *o = me;
    if (!o || ![o->open containsObject:c]) return;
    if (d) [buf appendData:(NSData *)d];
    if (buf.length > 4096) { [o reply:400 type:nil body:nil to:c]; return; }
    NSRange end = [buf rangeOfData:[NSData dataWithBytes:"\r\n\r\n" length:4] options:0 range:NSMakeRange(0, buf.length)];
    if (end.location != NSNotFound) {
      NSString *head = [[NSString alloc] initWithData:[buf subdataWithRange:NSMakeRange(0, end.location)] encoding:NSISOLatin1StringEncoding];
      NSMutableDictionary *h = [NSMutableDictionary dictionary];
      NSArray<NSString *> *lines = [head componentsSeparatedByString:@"\r\n"];
      for (NSString *l in lines) {
        NSRange q = [l rangeOfString:@":"];
        if (l != lines[0] && q.location != NSNotFound)
          h[[l substringToIndex:q.location].lowercaseString] = [[l substringFromIndex:q.location + 1] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
      }
      NSInteger want = [h[@"content-length"] integerValue];
      if (want < 0 || want > 1024) { [o reply:400 type:nil body:nil to:c]; return; }
      if (buf.length - NSMaxRange(end) >= (NSUInteger)want) {
        [o answer:lines[0] headers:h body:[buf subdataWithRange:NSMakeRange(NSMaxRange(end), (NSUInteger)want)] to:c];
        return;
      }
    }
    if (done || e) [o close:c]; else [o read:c into:buf];
  });
}

- (void)answer:(NSString *)line headers:(NSDictionary *)h body:(NSData *)body to:(nw_connection_t)c {
  if (![h[@"host"] isEqual:host]) { [self reply:403 type:nil body:nil to:c]; return; }   // a foreign name that points here
  if ([line hasPrefix:@"GET / "]) {
    [self reply:200 type:@"text/html; charset=utf-8" body:[kPhonePage dataUsingEncoding:NSUTF8StringEncoding] to:c];
    return;
  }
  const char *a = [h[@"x-nivo-key"] UTF8String] ?: "", *b = key.UTF8String;
  if (strlen(a) != strlen(b) || timingsafe_bcmp(a, b, strlen(b)) != 0) { [self reply:403 type:nil body:nil to:c]; return; }
  if (!seen) { seen = YES; if (self.connected) self.connected(); }
  if ([line hasPrefix:@"POST /set "]) {
    NSDictionary *o = [NSJSONSerialization JSONObjectWithData:body options:0 error:nil];
    BOOL ok = [o isKindOfClass:NSDictionary.class] && [o[@"k"] isKindOfClass:NSString.class] && [o[@"v"] isKindOfClass:NSNumber.class] &&
              isfinite([o[@"v"] doubleValue]) && (!o[@"t"] || [o[@"t"] isKindOfClass:NSString.class]);
    if (!ok) { [self reply:400 type:nil body:nil to:c]; return; }
    self.set(o[@"k"], [o[@"v"] doubleValue], o[@"t"]);   // a refused choice shows in the state that follows
  } else if (![line hasPrefix:@"GET /state "]) { [self reply:404 type:nil body:nil to:c]; return; }
  [self reply:200 type:@"application/json" body:[NSJSONSerialization dataWithJSONObject:self.state() options:NSJSONWritingSortedKeys error:nil] to:c];
}

- (void)reply:(int)code type:(NSString *)type body:(NSData *)body to:(nw_connection_t)c {
  NSString *head = [NSString stringWithFormat:@"HTTP/1.1 %d %@\r\nContent-Type: %@\r\nContent-Length: %lu\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\n"
    @"Referrer-Policy: no-referrer\r\nContent-Security-Policy: default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'\r\nConnection: close\r\n\r\n",
    code, code == 200 ? @"OK" : @"Error", type ?: @"text/plain", (unsigned long)body.length];
  NSMutableData *out = [[head dataUsingEncoding:NSASCIIStringEncoding] mutableCopy];
  if (body) [out appendData:body];
  dispatch_data_t d = dispatch_data_create(out.bytes, out.length, nil, DISPATCH_DATA_DESTRUCTOR_DEFAULT);
  __weak NivoPhone *me = self;
  nw_connection_send(c, d, NW_CONNECTION_FINAL_MESSAGE_CONTEXT, true, ^(nw_error_t e) { (void)e; [me close:c]; });
}
@end
