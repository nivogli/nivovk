#!/bin/bash
# build_wine_ntdll.sh — build Wine's ntdll.so with wine-patches/0004, for "Share Steam's browser files".
# Copyright 2027 Sercan Firat, Nivogli. Apache-2.0.
#
#   scripts/build_wine_ntdll.sh <wine-checkout> <llvm-mingw-dir> [out-dir]
#
# The arguments are those of build_wine_parts.sh. This one needs Wine's own configure, and so bison 3 and flex as well.
# Output: <out-dir>/<Mach9 tag>/ntdll.so; <out-dir> is build/wine unless given. Takes a few minutes.
set -euo pipefail

USAGE="usage: build_wine_ntdll.sh <wine-checkout> <llvm-mingw-dir> [out-dir]"
WINE="$(cd "${1:?$USAGE}" && pwd)"
MINGW="$(cd "${2:?$USAGE}" && pwd)/bin"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
TAG=mach9-v0.8.0
COMMIT=ba2c1c0c41e
VERSION="wine-12.0-rc2-99-gba2c1c0c41e"   # git describe of the commit, as in Mach9's file
OUT="${3:-$HERE/build/wine}/$TAG"
export MACOSX_DEPLOYMENT_TARGET=27.0   # like Mach9 0.8.0
export PATH="$PATH:$MINGW"
BISON="$(brew --prefix bison 2>/dev/null)/bin/bison"
[ -x "$BISON" ] || BISON=bison

W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/src" "$W/build" "$OUT"
git -C "$WINE" archive "$COMMIT" | tar -x -C "$W/src"
patch -s -d "$W/src" -p1 < "$HERE"/wine-patches/0004-*.patch

cd "$W/build"
# ntdll.so itself uses none of the libraries that are left out here.
NO=(); for l in alsa capi cups dbus ffmpeg fontconfig freetype gettext gnutls gphoto gssapi gstreamer hwloc inotify krb5 \
  netapi opencl opengl oss pcap pulse sane sdl udev usb v4l2 va vulkan wayland x; do NO+=("--without-$l"); done
"$W/src/configure" -q --enable-archs=arm64ec,aarch64,i386 --with-mingw=clang --host=aarch64-apple-darwin --disable-tests \
  "${NO[@]}" CC="clang -arch arm64" BISON="$BISON"
mkdir -p dlls/ntdll/unix
echo "const char wine_build[] = \"$VERSION\";" > dlls/ntdll/unix/version.c
make -s -j"$(sysctl -n hw.ncpu)" -o dlls/ntdll/unix/version.c dlls/ntdll/ntdll.so
strings -a dlls/ntdll/ntdll.so | grep -q "^$VERSION$"
install -m 755 dlls/ntdll/ntdll.so "$OUT/ntdll.so"
shasum -a 256 "$OUT/ntdll.so"
