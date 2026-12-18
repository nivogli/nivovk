#!/bin/sh
# Copyright 2026 Sercan Firat, Nivogli
# SPDX-License-Identifier: Apache-2.0
# Copies NivoFG's warp from KosmicKrisp (our own MIT files in Mesa) into
# src/fgwarp unchanged, and records the commit: sync_fgwarp.sh <mesa checkout>
set -eu
M=${1:?mesa checkout}
B=$M/src/kosmickrisp/bridge
D=$(cd "$(dirname "$0")/.." && pwd)/src/fgwarp
for f in mtl_fgwarp.m mtl_fgwarp.h mtl_fgwarp_msl.h mtl_metalfx.h mtl_types.h; do
  cp "$B/$f" "$D/$f"
done
git -C "$M" log -1 --format='%H %s' > "$D/KK_COMMIT"
echo "synced from $(cat "$D/KK_COMMIT")"
