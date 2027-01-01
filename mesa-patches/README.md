# KosmicKrisp patches for NivoVK

These 183 patches are the source of the KosmicKrisp Vulkan driver that ships in the NivoVK
runtime (`share/nivovk/runtime/kk/lib/libvulkan_kosmickrisp.dylib`). They go straight on top of
Mesa's `main` branch.

| | |
|---|---|
| Mesa base commit | `f725b21c8d5` ([mesa/mesa](https://gitlab.freedesktop.org/mesa/mesa), `main`) |
| Build recipe | `bin/build-mesa.sh` from [Mach9](https://github.com/allquixotic/mach9), tag `arm64-11.20-4` |
| NivoVK runtime | 0.5.7 (`runtime/kk/BUILD-INFO.txt` names the commit and driver SHA-256) |

Up to 0.5.0 the driver was based on `athei/mesa`. The patches of those versions are in this
folder at their release tags.

## Apply

```sh
git clone https://gitlab.freedesktop.org/mesa/mesa.git
cd mesa
git checkout f725b21c8d5
git am /path/to/nivovk/mesa-patches/*.patch
```

Then build with Mach9's `bin/build-mesa.sh` at tag `arm64-11.20-4`, with `MESA_SRC` set to this
checkout. Applied in order, the patches give exactly the source of the shipped driver (Mesa tree
`e5ff028b3aa8`).

## What they are

- **0001-0011: ray tracing** by Jarrett Johnson, from Mesa merge request !43303, moved to this base.
- **0012-0021: additions to it,** offered to Jarrett: any-hit fixes, several raygen shaders, less
  memory.
- **0022-0043: merge requests to Mesa from NivoVK,** with the same titles as there: draws whose count comes
  from the GPU (!46361), powers (!46402), divisions (!46404), timestamps (!46472), null descriptors
  (!46527), MetalFX upscaling (!46529), a shift workaround (!46565), pipeline state hashing (!47559),
  shift and select fixes (!47560, !47561), the AIR shader compiler (!47564) and tessellation (!47632).
- **0044-0047: Alexander Theißen's changes:** timestamp queries, transform feedback and zeroed scratch
  memory.
- **0048-0053: where this driver differs** from the merge requests.
- **0054-0061: ray tracing in this driver:** cheaper builds and shaders, ray queries through AIR, and
  `MESA_KK_RT=0` to hide ray tracing from a game.
- **0062-0079: commands, queues and memory:** several queues, reused command memory, indirect command
  buffers shared between draws, waits, and workarounds for Metal.
- **0080-0085: shaders and pipelines:** background compiling (`MESA_KK_DEFERRED_CS=1`), a disk cache,
  fewer passes and variants.
- **0086-0092: showing frames:** order of the copy to the screen, resizing, HDR10 as FP16, a late
  drawable (`MESA_KK_LATE_DRAWABLE=1`) and the live FPS cap.
- **0093-0100: picture and frame generation:** the Open NivoANE hook, FSR 4, MetalFX and MAKO FG frame
  generation, and NivoFG 2x, 3x and 4x.
- **0101-0107: idTech games:** line mode, sparse buffers, 64-bit atomics, two settings for DOOM: The
  Dark Ages, and a fence between reads and writes of the same image in a shader.
- **0108, 0109: a frame logger** (off unless `KK_FRAMELOG_DIR` is set) and the name of the build in the
  pipeline cache key.
- **0110-0113: new in 0.5.2:** fewer guards around min and max, a feature DOOM: The Dark Ages needs on
  M1 to M4, the new build name, and the name of a refused feature in the log.
- **0114-0137: new in 0.5.4:** one bounds check per vector load (0115); less memory for shaders and their
  cache (0116-0121, 0123, 0128); cheaper memory maps and cache size queries (0125, 0126); GPU errors and
  freezes in the log (0130, 0131, 0135, 0136). 0133 takes 0114 back. The others are build names.
- **0138-0152: new in 0.5.5, bug fixes:** the reason for a lost device in the log (0138); work that waits
  more than four seconds for a signal (0139-0141); ray tracing instances without geometry (0142); texel
  buffer views at any texel (0143); memory of indirect command buffers (0144, 0145); occlusion counts over
  a restarted render pass (0146); 16-bit denormals (0147); fence stages for MetalFX and FSR 4 (0149); GPU
  timers per command buffer (0151); build names.
- **0153-0177: new in 0.5.6:** the DOOM: The Dark Ages freeze on M3 (0153); Direct3D 12 on Vulkan: sparse
  images, min/max filtering, compute derivatives, denormals, 64-bit atomics and device-generated commands
  (0154-0166); reused indirect command buffers (0167, 0168); memory pressure (0169, 0176); motion vectors at
  output size (0170); spatial upscaling (0171); `VK_AMD_anti_lag` (0172, 0175); frame logging (0173, 0174);
  the build name (0177).
- **0178-0183: new in 0.5.7:** the shader cache stays valid when an update doesn't change the shader compiler
  (0178, 0179, 0181), with `MESA_KK_CACHE_SALT` to keep caches apart for tests (0180); frame generation on
  10-bit SDR pictures (0182); no generated frame after a stutter (0183).

## Work by others

- **Jarrett Johnson:** 0001-0011.
- **Alexander Theißen:** 0044-0047, 0160-0162 and 0165. 0043, 0074 and 0103 are also based on patches of his.
- **[Hadron](https://github.com/Broyojo/hadron) by David Andrews:** the base of 0043-0045, 0074 (noticing
  the lost device), 0103, 0160-0163 and 0165. The sparse image patches 0155-0157 closely follow Hadron's too, which
  their own commit messages don't say.
