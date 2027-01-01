#!/bin/bash
# build_wine_parts.sh — build the parts of Wine that NivoVK replaces: Wine's server and ncrypt.dll (see wine-patches/).
# Copyright 2026 Sercan Firat, Nivogli. Apache-2.0.
#
#   scripts/build_wine_parts.sh <wine-checkout> <llvm-mingw-dir> [out-dir]
#
# <wine-checkout>   a clone of https://github.com/athei/wine that has the commit below (it is only read)
# <llvm-mingw-dir>  llvm-mingw, for the Windows half: https://github.com/mstorsjo/llvm-mingw
# Output: <out-dir>/<Mach9 tag>/{wineserver,ncrypt.dll}; <out-dir> is build/wine unless given.
#
# The server has to be built from the very commit that Mach9's Wine was built from, because the two only talk to each
# other when their versions match. So the folder is named after the Mach9 release, and NivoVK uses it with that one only.
set -euo pipefail

WINE="$(cd "${1:?usage: build_wine_parts.sh <wine-checkout> <llvm-mingw-dir> [out-dir]}" && pwd)"
MINGW="$(cd "${2:?usage: build_wine_parts.sh <wine-checkout> <llvm-mingw-dir> [out-dir]}" && pwd)/bin"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
TAG=mach9-v0.8.0
COMMIT=ba2c1c0c41e
VERSION="Wine 12.0-rc2"
OUT="${3:-$HERE/build/wine}/$TAG"
MIN=26.0

W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
git -C "$WINE" archive "$COMMIT" server include dlls/ncrypt dlls/advapi32 dlls/ntdll/unix |   # all that the patches touch
  tar -x -C "$W"
for p in "$HERE"/wine-patches/*.patch; do patch -s -d "$W" -p1 < "$p"; done
mkdir -p "$OUT" "$W/srv/include" "$W/nc"

# --- wineserver ---
# Wine's configure wants every tool for a whole Wine. The server only needs to know which headers and functions there are.
# sys/inotify.h is NivoVK's: macOS has none.
SRV=(-arch arm64 -mmacosx-version-min=$MIN -O2)
for h in arpa/inet ifaddrs net/if netinet/in netinet/tcp netinet/tcp_fsm pwd sched sys/event sys/filio sys/inotify \
         sys/mount sys/param sys/ptrace sys/queue sys/random sys/resource sys/stat sys/statvfs sys/syscall sys/sysctl \
         sys/ucontext sys/uio sys/un sys/user sys/xattr utime; do
  if printf '#include <%s.h>\n' sys/types sys/socket sys/time "$h" |
     clang -I"$HERE/src/wineserver" -fsyntax-only -xc - 2>/dev/null; then
    echo "#define HAVE_$(echo "$h" | tr 'a-z/' 'A-Z_')_H 1"
  fi
done > "$W/srv/include/config.h"
cat >> "$W/srv/include/config.h" <<CONFIG
#define HAVE_CLOCK_GETTIME 1
#define HAVE_FSTATFS 1
#define HAVE_KQUEUE 1
#define HAVE_STRUCT_SOCKADDR_IN6_SIN6_SCOPE_ID 1
#define HAVE_STRUCT_SOCKADDR_UN_SUN_LEN 1
#define XATTR_ADDITIONAL_OPTIONS 1
#define PACKAGE_STRING "$VERSION"
CONFIG
for f in "$W"/server/*.c; do
  clang "${SRV[@]}" -c -std=gnu11 -w -D__WINESRC__ -DWINE_UNIX_LIB -DBINDIR='"/usr/local/bin"' \
    -DDATADIR='"/usr/local/share"' -I"$W/srv/include" -I"$W/include" -I"$W/server" -I"$HERE/src/wineserver" \
    "$f" -o "$W/srv/$(basename "$f" .c).o"
done
clang "${SRV[@]}" -Wall -Wextra -Werror -c -I"$HERE/src/wineserver" "$HERE/src/wineserver/inotify.c" -o "$W/srv/nivo_inotify.o"
clang "${SRV[@]}" "$W"/srv/*.o -o "$W/wineserver"
strip -x "$W/wineserver" 2>/dev/null   # it says that the signature goes; the next line makes a new one
codesign -f -s - "$W/wineserver"
install -m 755 "$W/wineserver" "$OUT/wineserver"

# --- ncrypt.dll: one file for ARM64 programs and, as ARM64EC, for x64 ones, like Mach9's own ---
cp "$W/include/bcrypt.h" "$W/include/ncrypt.h" "$W/nc/"   # Wine's, which have the structs that main.c uses
# The export list comes from Wine's own. A function that Wine only names stops the program when it is called, as in Wine.
python3 - "$W/dlls/ncrypt/ncrypt.spec" "$W/nc" <<'PY'
import re, sys
exports, stubs = ['LIBRARY ncrypt.dll', 'EXPORTS'], ['#include <windows.h>']
for line in open(sys.argv[1]):
    m = re.fullmatch(r'@ (stub|stdcall) (\w+)(?:\([^)]*\))?(?: (\S+))?', line.split('#')[0].strip())
    if not m:
        assert not line.strip(), line
        continue
    kind, name, target = m.groups()
    if kind == 'stub':
        stubs.append('void nivo_stub_%s(void) { ULONG_PTR a[2] = { (ULONG_PTR)"ncrypt.dll", (ULONG_PTR)"%s" };'
                     ' RaiseException(0x80000100, EXCEPTION_NONCONTINUABLE, 2, a); }' % (name, name))
        target = 'nivo_stub_' + name
    exports.append(name if target in (None, name) else '%s = %s' % (name, target))
open(sys.argv[2] + '/ncrypt.def', 'w').write('\n'.join(exports) + '\n')
open(sys.argv[2] + '/stubs.c', 'w').write('\n'.join(stubs) + '\n')
PY
for a in arm64ec aarch64; do
  "$MINGW/$a-w64-mingw32-clang" -O2 -Wall -c "$W/nc/stubs.c" -o "$W/nc/$a-stubs.o"
  "$MINGW/$a-w64-mingw32-clang" -O2 -Wall -Wno-unknown-pragmas -Wno-macro-redefined -Wno-ignored-attributes \
    -Wno-deprecated-declarations -D_WIN32_WINNT=0x0a00 -I"$HERE/src/ncrypt" -I"$W/nc" \
    -c "$W/dlls/ncrypt/main.c" -o "$W/nc/$a.o"
done
"$MINGW/arm64ec-w64-mingw32-clang" -marm64x -shared "$W"/nc/arm64ec*.o "$W"/nc/aarch64*.o "$W/nc/ncrypt.def" \
  -o "$W/ncrypt.dll" -lbcrypt -lcrypt32 -Wl,--delayload,crypt32.dll -Wl,--no-insert-timestamp -s
# Wine only treats a file as its own when this stands where Windows programs keep their "cannot be run in DOS mode".
python3 - "$W/ncrypt.dll" <<'PY'
import sys
with open(sys.argv[1], 'r+b') as f:
    d = f.read()
    assert int.from_bytes(d[0x3c:0x40], 'little') >= 0x60
    f.seek(0x40); f.write(b'Wine builtin DLL'.ljust(32, b'\0'))
PY
install -m 755 "$W/ncrypt.dll" "$OUT/ncrypt.dll"
shasum -a 256 "$OUT"/*
