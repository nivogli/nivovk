/*
 * NivoVK: let Windows programs use any 127.x.x.x address
 * Copyright 2026 Sercan Firat, Nivogli · SPDX-License-Identifier: Apache-2.0
 *
 * On Windows the whole 127.0.0.0/8 block is this computer. macOS only has 127.0.0.1, so a program that listens on
 * another one fails: GOG Galaxy's service wants 127.0.0.238 and quits without it. Wine opens and connects sockets
 * in its server, so this library is loaded into NivoVK's copy of wineserver (see nivoStartWineServer) and uses
 * 127.0.0.1 in place of a 127.x address that this Mac doesn't have.
 */

#include <arpa/inet.h>
#include <errno.h>
#include <netinet/in.h>
#include <stdbool.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

// Someone may have added the address to lo0.
static bool mac_has(struct sockaddr_in a) {
  int s = socket(AF_INET, SOCK_DGRAM, 0);
  if (s < 0) return false;
  a.sin_port = 0;
  int err = errno;
  bool ok = bind(s, (struct sockaddr *)&a, sizeof(a)) == 0;
  close(s);
  errno = err;
  return ok;
}

// The address to use: addr itself, or out with 127.0.0.1 and the same port.
static const struct sockaddr *usable(const struct sockaddr *addr, socklen_t len, struct sockaddr_in *out) {
  if (!addr || len < sizeof(*out) || addr->sa_family != AF_INET) return addr;
  memcpy(out, addr, sizeof(*out));
  in_addr_t ip = ntohl(out->sin_addr.s_addr);
  if (ip >> 24 != 127 || ip == INADDR_LOOPBACK || mac_has(*out)) return addr;
  out->sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  return (struct sockaddr *)out;
}

static int nivo_bind(int s, const struct sockaddr *addr, socklen_t len) {
  struct sockaddr_in a;
  const struct sockaddr *use = usable(addr, len, &a);
  return bind(s, use, use == addr ? len : sizeof(a));
}

static int nivo_connect(int s, const struct sockaddr *addr, socklen_t len) {
  struct sockaddr_in a;
  const struct sockaddr *use = usable(addr, len, &a);
  return connect(s, use, use == addr ? len : sizeof(a));
}

__attribute__((used, section("__DATA,__interpose"))) static const struct { const void *with, *what; } interpose[] = {
  {(const void *)nivo_bind, (const void *)bind},
  {(const void *)nivo_connect, (const void *)connect},
};
