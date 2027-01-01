#!/bin/bash
# build_runtime.sh — package the NivoVK runtime tarball (KosmicKrisp driver + Open NivoANE runtime + our parts of Wine).
# Copyright 2026 Sercan Firat, Nivogli. Apache-2.0.
#
#   scripts/build_runtime.sh <kk-build-dir> <tools-dir> [version]
#
# <kk-build-dir>   a finished KK build, e.g. builds/KK-base6-fsr4 in the KK checkout
# <tools-dir>      source of the NR runtime: nr-metal/lib, nr-open, ane-probe
# build/wine       from scripts/build_wine_parts.sh and scripts/build_wine_ntdll.sh, run first
# MESA_SRC         Mesa checkout the KK build came from, for its licenses/ folder
#                  (default: <tools-dir>/../src/mesa)
# Output: dist/nivovk-runtime-<version>.tar.gz and its SHA-256 (paste it into the formula).
#
# Not shipped here (fetched on the user's Mac instead):
#   - Mach9 Wine: `nivovk setup` downloads the upstream release at a pinned SHA-256.
#   - FSR 4 runtime: Get FSR 4… downloads the models from the OmniScale release.
set -euo pipefail

KK="${1:?usage: build_runtime.sh <kk-build-dir> <tools-dir> [version]}"
TOOLS="${2:?usage: build_runtime.sh <kk-build-dir> <tools-dir> [version]}"
VER="${3:-0.2.0}"
MESA_SRC="${MESA_SRC:-$TOOLS/../src/mesa}"
[ -d "$MESA_SRC/licenses" ] || { echo "no Mesa licences at $MESA_SRC/licenses (set MESA_SRC)" >&2; exit 1; }
HERE="$(cd "$(dirname "$0")/.." && pwd)"
MIN=26.0
SDK="$(xcrun --show-sdk-path)"
SDKV="$(/usr/libexec/PlistBuddy -c "Print :Version" "$SDK/SDKSettings.plist")"
CF=(-O2 -fobjc-arc -arch arm64 -mmacosx-version-min=$MIN -isysroot "$SDK")

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
R="$WORK/nivovk-runtime"
mkdir -p "$R/kk/lib" "$R/kk/share/vulkan/icd.d" "$R/nr/lib" "$R/nr/bin" "$R/licenses"

# --- KosmicKrisp: the Vulkan driver only (the Vulkan loader comes with Mach9 Wine) ---
cp "$KK/lib/libvulkan_kosmickrisp.dylib" "$R/kk/lib/"
cp "$KK/share/vulkan/icd.d/kosmickrisp_mesa_icd.aarch64.json" "$R/kk/share/vulkan/icd.d/"
cp "$KK/build-info.txt" "$R/kk/BUILD-INFO.txt"
otool -L "$R/kk/lib/libvulkan_kosmickrisp.dylib" | tail -n +2 | grep -v -E "^\s*(/System/|/usr/lib/|@loader_path/libvulkan_kosmickrisp)" \
  && { echo "KK driver links a non-system library; not self-contained" >&2; exit 1; } || true

# --- Open NivoANE runtime (all Sercan's own code) ---
clang "${CF[@]}" -dynamiclib -framework Metal -framework Foundation \
  -install_name @rpath/libnrmetal.dylib -o "$R/nr/lib/libnrmetal.dylib" "$TOOLS/nr-metal/lib/nrmetal.m"
clang++ -std=c++17 "${CF[@]}" -dynamiclib -framework Metal -framework Foundation -framework IOSurface \
  -framework CoreFoundation -install_name @rpath/libnrane5.dylib \
  -o "$R/nr/lib/libnrane5.dylib" "$TOOLS/nr-open/open_ane5_runtime.mm"
clang++ -std=c++17 "${CF[@]}" -framework Foundation -framework CoreML -framework IOSurface -framework CoreVideo \
  -o "$R/nr/bin/nr_ane5_daemon" "$TOOLS/ane-probe/nr_ane5_daemon.mm"
xcrun metal -std=metal4.0 -O2 -mmacosx-version-min=$MIN -c "$TOOLS/nr-open/open_ane5.metal" -o "$WORK/open_ane5.air"
xcrun metallib "$WORK/open_ane5.air" -o "$R/nr/lib/open_ane5.metallib"
for f in "$R/nr/lib/"*.dylib "$R/nr/bin/nr_ane5_daemon"; do codesign -f -s - "$f"; done

# --- Our parts of Wine, built with wine-patches/ ---
for f in wineserver ncrypt.dll advapi32.dll advapi32-i386.dll ntdll.so; do
  ls "$HERE"/build/wine/*/$f > /dev/null || { echo "run scripts/build_wine_parts.sh and build_wine_ntdll.sh first" >&2; exit 1; }
done
cp -R "$HERE/build/wine" "$R/wine"

# --- Licences and versions ---
cp "$HERE/LICENSE" "$R/licenses/NivoVK-Apache-2.0.txt"
cp "$HERE/NOTICE" "$R/licenses/NivoVK-NOTICE.txt"
cat > "$R/licenses/KosmicKrisp-Mesa.txt" <<'EOF'
The KosmicKrisp Vulkan driver (kk/lib/libvulkan_kosmickrisp.dylib) is built from Mesa
(https://gitlab.freedesktop.org/mesa/mesa) with NivoVK's patches on top. Most of Mesa,
including its Vulkan driver code, is under the MIT licence; individual source files carry
SPDX identifiers for the licence that applies to them. The licence texts from Mesa's
licenses/ folder are in licenses/mesa/. The exact source commit is in kk/BUILD-INFO.txt.
EOF
cp -R "$MESA_SRC/licenses" "$R/licenses/mesa"
cp "$HERE/wine-patches/COPYING.LIB" "$R/licenses/Wine-LGPL-2.1.txt"
cat > "$R/licenses/Wine.txt" <<'EOF'
wine/<Mach9 release>/wineserver, ntdll.so, ncrypt.dll and advapi32*.dll are built from Wine (https://github.com/athei/wine,
the commit that Mach9's Wine was built from) with NivoVK's changes on top. Wine is Copyright 1993-2026 the Wine project
authors and is free software under the GNU Lesser General Public License, version 2.1 or later; the text is in
Wine-LGPL-2.1.txt. The exact commit, the changes, and the script that builds the Wine parts are in
https://github.com/nivogli/nivovk, in wine-patches/, src/wineserver/, src/ncrypt/ and scripts/build_wine_*.sh.
EOF
{
  echo "nivovk-runtime $VER"
  echo "built: $(date '+%Y-%m-%d %H:%M:%S %z')  macOS SDK $SDKV  min macOS $MIN"
  echo
  echo "[kk]"; cat "$R/kk/BUILD-INFO.txt"
  echo
  echo "[sha256]"
  (cd "$R" && find kk nr wine -type f | sort | xargs shasum -a 256)
} > "$R/VERSIONS.txt"

mkdir -p "$HERE/dist"
OUT="$HERE/dist/nivovk-runtime-$VER.tar.gz"
COPYFILE_DISABLE=1 tar -C "$WORK" --no-xattrs -czf "$OUT" nivovk-runtime
shasum -a 256 "$OUT"
