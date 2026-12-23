# KosmicKrisp patches for NivoVK

These 144 patches are the source of the KosmicKrisp Vulkan driver that ships in the NivoVK
runtime (`share/nivovk/runtime/kk/lib/libvulkan_kosmickrisp.dylib`). They go on top of
`athei/mesa` (`macos-patched`), which adds D3D12/`vkd3d-proton` support (sparse resources,
64-bit atomics, custom border colors, device-generated commands, transform feedback) and
macOS 27 fixes on top of upstream Mesa:

| | |
|---|---|
| Mesa base commit | `9931d345cf3` (`athei/mesa@macos-patched`) |
| Build recipe | `bin/build-mesa.sh` from [Mach9](https://github.com/allquixotic/mach9), tag `arm64-11.20-4` |
| NivoVK runtime | 0.5.1 (`runtime/kk/BUILD-INFO.txt` names the commit and driver SHA-256) |

`BUILD-INFO.txt` in runtime 0.5.1 names our local commit `4196463559f`. Applying these 144 patches
to the base commit gives exactly that commit's code. Patches 0001-0043 alone give runtime 0.4.0's
driver, 0001-0063 runtime 0.4.5's (`026455047e5`) and 0001-0064 runtime 0.5.0's.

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
- **0044: faster shader compiles.** Skips optimisation passes that have nothing left to do.
- **0045-0050: MetalFX frame generation on the finished image,** on its own GPU queue, with the HUD
  kept out of the generated frames, live diagnostics and a clip recorder for offline tests
  (`MESA_KK_MFX_FG=1`).
- **0051-0062: NivoFG 2x, our own frame generation warp** (`fg_engine=warp` in the panel's
  settings). Uses the game's depth and motion, keeps the HUD out of the generated frame (through the
  game's HUD step, a HUD-free input, or a mask of the screen parts that stay still), and keeps
  8 bytes a pixel. 0054 and 0058 are test switches (`MESA_KK_FG_PROBE`, `MESA_KK_FG_NO_HUD_STEP`).
- **0063: pipeline-cache identity** of the 0.4.5 driver, so it doesn't reuse an older driver's
  cached pipelines.
- **0064: live FPS cap** from the panel (`fps_cap`).
- **0065-0068: shader cache fixes** for background compiles, and depth-stencil states kept per
  device.
- **0069-0084: ray tracing,** from Jarrett Johnson's Mesa merge request !43303 with our changes to fit
  it into this driver: acceleration structures, ray queries and ray tracing pipelines.
- **0085-0099, 0103, 0104, 0109-0111, 0113, 0114, 0123: ray tracing for DOOM: The Dark Ages.** What
  idTech games ask of a driver, more than one queue, correct any-hit results, ray queries through AIR,
  less memory and faster launches. `MESA_KK_RT=0` hides ray tracing from a game (0130).
- **0105, 0107, 0108, 0137, 0138: order of work.** The copy to the screen waits for the rendering,
  passes that share an image keep their order, and a lock for presents from another thread.
- **0112, 0128, 0131-0133: command memory** is reused and given back to macOS.
- **0115: memory lists.** Splits the list of the game's memory, which macOS handled very slowly in
  games that use a lot of it.
- **0116-0118, 0125, 0126: Apple compiler workarounds** and the black ground fix.
- **0106, 0127: fewer empty draws** in games that let the GPU count its draws.
- **0124, 0129: MAKO FG 1.34's half resolution.** **0134:** NivoFG keeps the edges of near objects.
- **0100-0102, 0119-0122, 0135, 0136, 0139-0143: small fixes,** several from Mesa and from
  Alexander Theißen's `athei/mesa`.
- **0144: pipeline-cache identity** of the 0.5.1 driver.

## Licence

MIT, like the KosmicKrisp code they change. Each patch keeps its author. New files carry
`Copyright 2026 Sercan Firat, Nivogli`.
