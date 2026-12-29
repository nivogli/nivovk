# KosmicKrisp patches for NivoVK

These 144 patches are the source of the KosmicKrisp Vulkan driver that ships in the NivoVK
runtime (`share/nivovk/runtime/kk/lib/libvulkan_kosmickrisp.dylib`). They go straight on top of
Mesa's `main` branch.

| | |
|---|---|
| Mesa base commit | `f725b21c8d5` ([mesa/mesa](https://gitlab.freedesktop.org/mesa/mesa), `main`) |
| Build recipe | `bin/build-mesa.sh` from [Mach9](https://github.com/allquixotic/mach9), tag `arm64-11.20-4` |
| NivoVK runtime | 0.5.5 (`runtime/kk/BUILD-INFO.txt` names the commit and driver SHA-256) |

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
checkout. The driver also builds after every single patch.

## What they are

- **0001-0011: ray tracing** by Jarrett Johnson, from Mesa merge request !43303, moved to this base.
- **0012-0021: our additions to it,** offered to Jarrett: any-hit fixes, several raygen shaders, less
  memory.
- **0022-0043: our open Mesa merge requests,** with the same titles as there: draws whose count comes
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
  generation, and our own NivoFG 2x, 3x and 4x.
- **0101-0107: idTech games:** line mode, sparse buffers, 64-bit atomics, two settings for DOOM: The
  Dark Ages, and a fence between reads and writes of the same image in a shader.
- **0108, 0109: a frame logger** (off unless `KK_FRAMELOG_DIR` is set) and the name of the build in the
  pipeline cache key.
- **0110-0113: new in 0.5.2:** fewer guards around min and max, a feature DOOM: The Dark Ages needs on
  M1 to M4, the new build name, and the name of a refused feature in the log.
- **0114-0129: new in 0.5.4:** one bounds check per vector load; less memory for shaders and their
  cache, for games with tens of thousands of pipelines (0115-0121, 0124); cheaper memory maps and
  cache size queries (0122, 0123); GPU errors and freezes in the log (`MESA_KK_FREEZE_LOG=<seconds>`);
  the new build name.
- **0130-0144: new in 0.5.5, bug fixes:** the reason for a lost device in the log (0130); work that waits
  more than four seconds for a signal (0131-0133); ray tracing instances without geometry (0134); texel
  buffer views at any texel, which vkd3d-proton needs (0135); memory of unused indirect command buffers
  (0136, 0137); occlusion counts over a restarted render pass (0138); 16-bit denormals (0139); fence stages
  for MetalFX and FSR 4 (0141); GPU timers per command buffer instead of per query pool (0143); build names.
