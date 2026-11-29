# Open NivoANE — Real-Time Neural Rendering on the Idle Apple Neural Engine

**License:** Apache-2.0 (code) · CC0 1.0 / Apache-2.0 (weights)

---

## 1. The Idea: Putting the Idle Neural Engine to Work
Every Apple Silicon Mac ships with a dedicated **16-core Apple Neural Engine (ANE)** capable of tens of TOPS of FP16/INT8 compute. While you play a 3D game, the GPU is pegged near 100% — and the **ANE sits completely idle at 0%**.

Traditional post-processing and neural shaders (like ReShade or GPU-side neural filters) compete directly with the game for GPU ALUs and memory bandwidth, costing real FPS.

**Open NivoANE** takes a different approach:
- Run the entire neural network **100% on the ANE** (`ANE = 95 ops, GPU = 0, CPU = 0`, verified via Apple’s `MLComputePlan`).
- Execute inference **asynchronously in parallel** with the game’s GPU frame via a zero-copy `IOSurface` ring buffer.
- Keep the GPU’s job to a tiny, fixed-cost Metal 4 downsample + depth-guided bilateral composite pass.

**Result:** Real-time neural lighting, AO, GI bounce, and material enhancement with **almost zero GPU cost** — the GPU keeps rendering frames while the ANE does the neural heavy lifting in parallel.

### Why Open NivoANE Instead of "Bring Your Own DLSS 5 DLL"?
People often ask why NivoVK supports BYO **FSR 4.1.2** (`amdvkffx64.dll`) for upscaling/FG, but ships **Open NivoANE** instead of a BYO DLSS 5 neural-rendering path:
- **Huge GPU performance impact:** Heavy neural-rendering models designed for NVIDIA Tensor Cores (FP4/FP8) are far too expensive to run natively on Apple Silicon GPUs at playable frame rates.
- **Distillation tradeoff:** Compressing/distilling those models down to fit Apple GPU budgets still carries a noticeable GPU cost while losing much of the original visual quality.
- **Built for Apple Silicon from day one:** Open NivoANE is architected specifically for the **idle Apple Neural Engine** (`0` GPU ops, `~4.2 ms` async) and trained 100% clean-room (Apache-2.0 / CC0) so anyone can inspect, improve, and redistribute it freely.

---

## 2. How the Pipeline Works

```text
Game Frame (HDR Linear + Depth)
        │
        ▼  (Metal 4 GPU — tiny fixed-cost pass)
  16-ch Feature Downsample (320×176 FP16)
   • Log-compressed HDR RGB
   • 16-tap median planar depth + view-space normals (Nx, Ny)
   • Depth spread, sky/fog cues, local luminance stats
        │
        ▼  (Zero-copy IOSurface + Mach IPC — no CPU pixel copy)
  Out-of-Process ANE Daemon (`nr_ane5_daemon`, ~54 KB native arm64)
   • Runs `open_nivoane_v1.mlmodelc` 100% on Apple Neural Engine
   • ~4.2 ms async on M5 Pro ANE (GPU = 0 ops, CPU = 0 ops)
   • Outputs 16-ch PBR guidance fields + 2-ch LUT weights + Glob32 lighting
        │
        ▼  (Zero-copy IOSurface ring)
  Full-Res Metal 4 Compositor (`open_ane5.metallib`)
   • Joint-bilateral depth-guided upsample (crisp foreground edges, zero fog halo)
   • 3D Basis-LUT tone blending + bounded AO / GI / Specular
   • Color & Clarity (Saturation, Contrast, Detail) + optional `.cube` LUT
   • Exact identity at strength = 0 (max diff = 0.00000)
        │
        ▼
  Enhanced Frame → Display
```

### Why an Out-of-Process ANE Daemon?
Windows games run inside Wine + FEX. Loading Apple’s CoreML / Espresso runtime directly inside a Wine process is fragile and adds address-space overhead. Instead, `libnrmetal.dylib` spawns a tiny native arm64 daemon (`nr_ane5_daemon`) and exchanges `IOSurface` handles over Mach ports — **zero CPU memory copies**, clean teardown, and automatic fallback if the daemon isn't running.

### Measured Numbers (`Open NivoANE v1.0`, M5 Pro — M3/M4 not yet benchmarked)
- **CoreML placement (`MLComputePlan`):** `95 / 95` ops on **ANE** (`0` GPU, `0` non-const CPU)
- **ANE inference time:** `4.21 ms` avg (`4.29 ms` max) on M5 Pro — runs asynchronously off the GPU critical path
- **Metal 4 compositor time (GPU):** `~4.06 ms` avg on M5 Pro (16-ch downsample + depth-guided bilateral composite + LUT/grade)
- **Stripe / artifact check (FFT `nyq/mid`):** `0.22` mean / `0.32` max (gate `< 1.20`, completely stripe-free)
- **Numerical safety:** `0` NaNs / Infs across stress tests and 46-frame real-game validation

---

## 3. 100% Clean-Room Synthetic Training
Open NivoANE v1.0 is trained with **zero game frames, zero proprietary datasets, and zero VGG perceptual weights**:
- **1,500 paired scenes** rendered in **Blender 5.3**:
  - **Input:** EEVEE Next (real-time rasterizer — matching the lighting/shadow characteristics of live games)
  - **Target:** Cycles 20-spp denoised with **Intel Open Image Denoise (OIDN, Apache-2.0)** (path-traced ground truth with real bounce GI, contact AO, and PBR material response)
- **Assets:** 100% **CC0 1.0** Poly Haven PBR materials, models, and HDRIs across 15 diverse environments (interiors, forests, ruins, fog, night/emissive, wet stone, foliage, cloth, metals).
- Everything in the training pipeline, weights, and runtime is legally clean to fork, study, retrain, and redistribute.

---

## 4. Open for Community Work — What Else Can the Idle ANE Do?
The zero-copy `IOSurface` + Mach daemon + Metal 4 compositor pipeline is **completely model-agnostic**. Any CoreML `.mlmodelc` that compiles to 100% ANE can plug straight into this architecture at near-zero GPU cost.

Ideas we’d love to see contributors explore:
- **Automatic UI / HUD Masking:** Train a tiny ANE segmentation model to mask out game HUD/text automatically, enabling clean pre-UI-quality enhancement on *any* game without engine-specific hooks.
- **Neural Denoising / Ray Reconstruction:** Offload spatial/temporal denoising for ray-traced reflections, shadows, or GI onto the ANE.
- **Auto-HDR / Semantic Tone Mapping:** Predict scene-adaptive tone curves and highlight reconstruction (SDR → HDR) using ANE sky/light-source understanding.
- **Temporal Disocclusion & Anti-Ghosting Masks:** Predict motion-rejection masks on the ANE to help temporal upscalers and frame generators eliminate trailing artifacts.
- **Real-Time Depth-of-Field / Atmospheric Scattering:** Semantic foreground/background bokeh or volumetric mist guided by ANE depth refinement.
- **Creative / Stylized Looks:** Painterly, film-stock emulation, or cel-shaded neural styles running at full FPS without taxing the GPU.

### How to Contribute
- Swap in your own `.mlmodelc` (verify `100% ANE` with Apple’s `MLComputePlan` so it never falls back to GPU).
- Keep inputs/outputs FP16-safe and stride-aligned to avoid ANE tile artifacts.
- Open an issue or PR on `nivogli/nivovk` to share experiments, benchmarks, or new models!
