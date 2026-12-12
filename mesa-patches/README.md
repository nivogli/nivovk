# KosmicKrisp patches for NivoVK

These 24 patches are the source of the KosmicKrisp Vulkan driver that ships in the NivoVK
runtime (`share/nivovk/runtime/kk/lib/libvulkan_kosmickrisp.dylib`). They go on top of
`athei/mesa` (`macos-patched`), which adds D3D12/`vkd3d-proton` support (sparse resources,
64-bit atomics, custom border colors, device-generated commands, transform feedback) and
macOS 27 fixes on top of upstream Mesa:

| | |
|---|---|
| Mesa base commit | `9931d345cf3` (`athei/mesa@macos-patched`) |
| Build recipe | `bin/build-mesa.sh` from [Mach9](https://github.com/allquixotic/mach9), tag `arm64-11.20-4` |
| NivoVK runtime | 0.3.0 (`runtime/kk/BUILD-INFO.txt` names the commit and driver SHA-256) |

`BUILD-INFO.txt` in runtime 0.3.0 names our local commit `521dfb99b9c`. Applying these 24 patches
to the base commit gives that commit's code.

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

- **0001–0011: driver fixes and speed-ups.** Shader lowering, indirect count draws through an
  ICB, timestamp resolve batching, multisample images, null descriptors, a 32-bit shift
  miscompile workaround, opt-in HDR10 as FP16, and an opt-in MetalFX temporal upscaling command.
- **0012–0013: test helpers.** A frame logger (off unless `KK_FRAMELOG_DIR` is set), a separate
  pipeline-cache identity, and exact workgroup sizes for indirect tessellation.
- **0014–0021, 0027: Open NivoANE hook.** Loads the NivoANE runtime with `dlopen` and runs it
  after or before MetalFX, or at present time for any game (`MESA_KK_NR`, `MESA_KK_NR_GENERIC`).
- **0022–0024: FSR 4 and frame generation.** The FSR 4.1.2 bridge (`MESA_KK_FSR4`), late
  drawable acquire (`MESA_KK_LATE_DRAWABLE`), and MetalFX/ANR 2× frame generation.
- **0025–0026: timestamp query pools.** 0025 is Alexander Theißen's change from his open Mesa
  merge request; 0026 sub-allocates pools from shared Metal counter heaps on top of it.
- **0028: optional MAKO FG WSI present hook.** Out-of-process Mach service XPC client
  (`MESA_KK_MAKO_FG=1`, default off) connecting to an unmodified external `MAKOFGHost.xpc`
  runtime, with async open, live `ctrl.txt` polling, 2×/4× VSync-margin pacing,
  `framebufferOnly`-safe render-pass presentation (incl. ST.2084 PQ→linear), fresh surfaces
  after timeout, and `fg_engine=mako` gating.

## Licence

MIT, like the KosmicKrisp code they change. Each patch keeps its author. New files carry
`Copyright 2026 Sercan Firat, Nivogli`.
