#!/bin/bash
# Copyright 2026 Sercan Firat, Nivogli
# SPDX-License-Identifier: Apache-2.0
#
# Packs the part of Apple's Game Porting Toolkit 4 that NivoVK offers as an add-on: the whole /redist folder with Apple's
# licence and acknowledgements, all unchanged. Apple's licence (EA18380, 2A and 2C) allows passing these on, only
# non-commercially and with the notices. So this stays a file of its own, apart from the NivoVK package and from Ko-fi.
#
#   scripts/package_gptk.sh Game_Porting_Toolkit_4.0_beta_4.dmg
#
# It writes dist/nivovk-gptk-<version>.tar.xz and prints the values for kGptk4Version and kGptk4Sha in nivovk_launcher.m.
# Upload the file to a release of its own, tagged gptk-<version> and not marked as the latest one
# (gh release create ... --latest=false).
set -euo pipefail
dmg=${1:?usage: package_gptk.sh <Game Porting Toolkit .dmg>}
here=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
cleanup() {
  for m in "$tmp/inner" "$tmp/outer"; do if mount | grep -qF " on $(cd "$m" 2>/dev/null && pwd -P) ("; then hdiutil detach -quiet "$m"; fi; done
  rmdir "$tmp/inner" "$tmp/outer" && rm -rf "$tmp"
}
trap cleanup EXIT
mkdir "$tmp/outer" "$tmp/inner" "$tmp/pack"
hdiutil attach -quiet -readonly -nobrowse -mountpoint "$tmp/outer" "$dmg" </dev/null
src=$tmp/outer
if [ ! -d "$src/redist" ]; then
  hdiutil attach -quiet -readonly -nobrowse -mountpoint "$tmp/inner" "$tmp/outer"/Evaluation*.dmg </dev/null
  src=$tmp/inner
fi
# The launcher shows this copy before the download, so it has to be the same text.
cmp "$src/License.rtf" "$here/gptk/License.rtf" || { echo "Apple changed the licence: read it, then update gptk/License.rtf" >&2; exit 1; }
for f in redist License.rtf Acknowledgements.rtf; do ditto --noextattr --noacl "$src/$f" "$tmp/pack/$f"; done
diff -r --no-dereference "$src/redist" "$tmp/pack/redist"
for f in D3DMetal CrossArchitecture; do codesign --verify --strict "$tmp/pack/redist/lib/external/$f.framework"; done
version=$(plutil -extract CFBundleShortVersionString raw "$tmp/pack/redist/lib/external/D3DMetal.framework/Resources/Info.plist")
out=$here/dist/nivovk-gptk-$version.tar.xz
mkdir -p "$here/dist"
# ditto dates links today; give them the framework's date, so that the same image always makes the same file
find "$tmp/pack" -type l -exec touch -h -r "$tmp/pack/redist/lib/external/D3DMetal.framework/Versions/A/D3DMetal" {} +
(cd "$tmp/pack" && find . ! -type d | LC_ALL=C sort | COPYFILE_DISABLE=1 tar --no-xattrs --no-mac-metadata --uid 0 --gid 0 --uname '' --gname '' \
  --options 'xz:compression-level=9' -cJf "$out" -T -)
echo "$out"
echo "kGptk4Version = $version"
echo "kGptk4Sha     = $(shasum -a 256 "$out" | cut -d' ' -f1)"
