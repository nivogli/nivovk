# KosmicKrisp patches for NivoVK

These 43 patches are the source of the KosmicKrisp Vulkan driver that ships in the NivoVK
runtime (`share/nivovk/runtime/kk/lib/libvulkan_kosmickrisp.dylib`). They go on top of
`athei/mesa` (`macos-patched`), which adds D3D12/`vkd3d-proton` support (sparse resources,
64-bit atomics, custom border colors, device-generated commands, transform feedback) and
macOS 27 fixes on top of upstream Mesa:

| | |
|---|---|
| Mesa base commit | `9931d345cf3` (`athei/mesa@macos-patched`) |
| Build recipe | `bin/build-mesa.sh` from [Mach9](https://github.com/allquixotic/mach9), tag `arm64-11.20-4` |
| NivoVK runtime | 0.4.0 (`runtime/kk/BUILD-INFO.txt` names the commit and driver SHA-256) |

`BUILD-INFO.txt` in runtime 0.4.0 names our local commit `d13024c774d`. Applying these 43 patches
to the base commit gives exactly that commit's code.

## Apply

```sh
git clone https://github.com/athei/mesa.git
cd mesa
git checkout 9931d345cf3
git am /path/to/nivovk/mesa-patches/*.patch
```

Then build with Mach9's `bin/build-mesa.sh` at tag `arm64-11.20-4`, with `MESA_SRC` set to this
checkout.

## What they change

- **0001-0008: driver fixes and speed-ups.** Shader lowering, opt-in HDR10 as FP16, multisample
  images, an opt-in MetalFX temporal upscaling command, null descriptors, and a workaround for a
  32-bit shift miscompile.
- **0009: test helper.** A frame logger (off unless `KK_FRAMELOG_DIR` is set) and a separate
  pipeline-cache identity.
- **0010-0017, 0021, 0033: Open NivoANE hook.** Loads the NivoANE runtime with `dlopen` and runs it
  after or before MetalFX, or at present time for any game (`MESA_KK_NR`, `MESA_KK_NR_GENERIC`).
- **0018-0020: FSR 4 and frame generation.** The FSR 4.1.2 bridge (`MESA_KK_FSR4`), late drawable
  acquire (`MESA_KK_LATE_DRAWABLE`), and MetalFX/ANR 2x frame generation.
- **0022, 0030, 0031: optional MAKO FG present hook.** A client for the unmodified external
  `MAKOFGHost.xpc` (`MESA_KK_MAKO_FG=1`, off by default), with HDR10 and sRGB handling.
- **0023, 0024: small fixes** after moving to the current base.
- **0025-0029: Alexander Theißen's changes from `athei/mesa`.** Less memory for shader text, and
  fixes for timing and for waiting on semaphores and timelines.
- **0032: background compile of compute shaders** (`MESA_KK_DEFERRED_CS=1`; NivoVK sets it for
  Enshrouded only).
- **0034-0039: NIR to AIR shader compiler** (`MESA_KK_AIR=1`, off by default). Writes Apple's AIR
  format directly instead of Metal source text. 0039 takes back the change made in 0038.
- **0040-0042: disk cache for compiled shaders,** with a complete cache key.
- **0043: shader correctness.** 8 and 16-bit shift counts, and NaNs in selects and bounded loads.

## Licence

MIT, like the KosmicKrisp code they change. Each patch keeps its author. New files carry
`Copyright 2026 Sercan Firat, Nivogli`.
