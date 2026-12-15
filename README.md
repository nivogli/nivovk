<p align="center">
  <img src="assets/nivovk-banner.png" alt="NivoVK — Vulkan on Apple Silicon · Open NivoANE" width="100%">
</p>

# NivoVK — Vulkan Gaming on Apple Silicon (Metal 4)

**NivoVK** is an open-source, Homebrew-distributed launcher and live control panel for running Windows **Vulkan and DX12/DX11** games on Apple Silicon Macs using **KosmicKrisp**, **Mach9 Wine** (**FEX** or optional Apple **CrossArchitecture**), **MetalFX**, **Open NivoANE v1.0**, optional **D3DMetal 4** (via Apple's newest **GPTK 4** BYO DMG), and optional **FSR 4.1.2**, **ANR 2×**, and **MAKO FG** (1-click downloads).

> **Status: `v0.3.2`**
> **What’s new in `v0.3.2`:**
> - **Full NivoVK stack on D3DMetal 4 (DX12/DX11) & DXMT (DX10/11):** Standalone Apache-2.0 Metal 4 interposer (`libnivovk_d3dm_mako.dylib`) adds **MAKO FG 2×/4×** (offscreen proxy drawable ring), **Open NivoANE v1.0 + Color/Clarity/LUTs** (SDR + HDR10 PQ + scRGB FP16), and **FSR 4.1.2** (via `MTL4FXTemporalScaler` hook) on top of Apple's D3DMetal 4 + MetalFX DLSS translation — verified live together in Path of Exile 2 DX12.
> - **D3DMetal 4 NVIDIA DLSS & Reflex unlocking:** Automatically configures `D3DM_MTL4=1`, `D3DM_ENABLE_METALFX=1`, and Apple's `nvngx.dll` + `nvapi64.dll` in the prefix when launching with **D3DMetal 4 + DLSS Hook**, and cleans them up when switching back to Vulkan/DXMT.
> - **Per-game panel presets & Fullscreen HUD overlay:** `nivovk-panel` now saves and restores per-game presets (`presets/<appid>.txt`) automatically and uses `NSWindowStyleMaskNonactivatingPanel` so clicking sliders over a Fullscreen game never switches back to the Desktop.
> - **One-click `Quit Wine` button + updater/stability fixes:** Cleanly shut down Wine/Steam from the launcher, `NONINTERACTIVE=1` for Homebrew 7 GUI updates, automatic Steam shutdown before Wine updates, fresh-prefix controller fix, and thread-safe gated logging in `nvapi64.dll`.
>
> **What’s new in `v0.3.1`:**
> - **Bluetooth Xbox / PlayStation controller fix:** Automatically sets `winebus` `DisableHidraw=1` + `Enable SDL=1` once per prefix so Wine uses its clean SDL GameController → XInput mapping instead of raw macOS IOHID (fixes inverted left-stick Y-axis and shifted RB/LB on Bluetooth Xbox Series X and similar controllers).
>
> **What’s new in `v0.3.0`:**
> - **KosmicKrisp rebased onto `athei/mesa@macos-patched`:** Adds sparse resource support (`sparseBinding`, unlocking DX12 Feature Level `12_0` via `vkd3d-proton`) alongside all NivoVK performance patches, Open NivoANE v1.0, FSR 4.1.2, and MAKO FG.
> - **Mach9 `v0.7.0` (Wine 12.0-rc1 ARM64EC):** Automatically selected on macOS 27+ (macOS 26 stays on `v0.4.0`).
> - **Optional BYO Apple GPTK 4 DMG importer (`GPTK 4…` / `nivovk import-gptk4 <dmg>`):** Import your own Apple-downloaded Game Porting Toolkit 4.0 beta 4+ DMG locally (zero Apple binaries shipped) to unlock **D3DMetal 4** (per-game DX12/DX11 backend, scoped cleanly so Steam stays on DXMT) and Apple's **CrossArchitecture** ARM64EC CPU translator (`FEX` | `CrossArch`).
> - **Per-Game Backend & CPU selectors + `ⓘ` info:** Choose `Auto`, `D3DMetal 4 (GPTK 4)`, `Mach9 Stock KK`, or `WineD3D` and `FEX` or `CrossArch` per game, with live backend awareness in `nivovk-panel`.
> - **Built-in Update Checker:** Optional 24-hour auto-check plus a single **Check Updates / Update / Update Wine** button (`nivovk check-update`).
> - **Streamline DLSS support:** Clean-room Apache-2.0 `nvapi64.dll` and Vulkan `VK_NV_low_latency`/`VK_NV_low_latency2` stubs for Streamline DLSS games (verified in Path of Exile 2).
>
> **Updating from `v0.2.0`:** Run `brew update && brew upgrade nivovk` (or click **Check Updates → Update** in the Launcher). Your Wine prefix, Steam games, saves, settings, FSR 4, MAKO FG, and LUTs in `~/Library/Application Support/NivoVK/` stay untouched.

> **Why Homebrew (no `.app` bundle)?**
> Unsigned macOS `.app` downloads trigger Gatekeeper warnings and ask users to run `xattr -cr`. NivoVK is designed to ship as a readable Homebrew formula with pinned SHA-256 checksums, zero `sudo`, zero quarantine workarounds, and zero proprietary DLLs.

---

## Requirements
- **Mac:** Apple Silicon (M3 / M4 / M5 recommended)
- **OS:** macOS 26+ (Metal 4)
- **Package manager:** [Homebrew](https://brew.sh)
- **Build tools:** Apple's Command Line Tools for your macOS version (Homebrew builds NivoVK from source). Install with `xcode-select --install`; Xcode also works.
- **Optional, for FSR 4:** Xcode with its Metal Toolchain (see below)

---

## Quick Start

### Option A — Standard Homebrew Install
*(Don’t have Homebrew yet? Install it first from [brew.sh](https://brew.sh).)*
```bash
brew tap nivogli/tap
brew trust --formula nivogli/tap/nivovk   # Homebrew 7+: allow this one formula from the tap
brew install nivovk
nivovk setup
nivovk          # Run from any Terminal folder, or open "NivoVK" from Spotlight / ~/Applications
```
If `brew install` says your Command Line Tools are outdated, update them in System Settings → General → Software Update (or remove and reinstall them with `xcode-select --install`), then run `brew install nivovk` again.

### Option B — Verify Security First with AI
Not sure whether to trust a new open-source tool? Copy and paste this prompt into Claude, ChatGPT, or Gemini to audit NivoVK before installing:

```text
Please perform a read-only security audit of the open-source macOS project https://github.com/nivogli/nivovk and its Homebrew tap https://github.com/nivogli/homebrew-tap (Formula/nivovk.rb).

Check specifically for:
1. Network activity: Does the code make any outbound network calls other than official Homebrew/GitHub releases and Valve's official SteamSetup.exe CDN? Any telemetry, analytics, or upload of user files?
2. Permissions & system changes: Does it request sudo, modify system directories, bypass macOS Gatekeeper (xattr/spctl), or write outside ~/Library/Application Support/NivoVK, Homebrew's prefix, and the optional local Spotlight wrapper ~/Applications/NivoVK.app?
3. Supply chain & checksums: Are all downloaded resources (source tarball, Open NivoANE v1.0 weights, upstream Mach9/FEX) pinned with SHA-256 hashes?
4. Proprietary files: Are any AMD, NVIDIA, or CrossOver binaries bundled, or is FSR 4.1.2 only downloaded on the user's click from the fsr4-native-macos release, checked against a pinned SHA-256?
5. Give a clear Safe / Caution / Unsafe summary in plain English.
```

### Option C — Install & Set Up with AI (Claude Code / Antigravity / Codex)
Copy and paste this prompt into your terminal coding agent:

```text
Help me install and verify NivoVK on my Apple Silicon Mac:
1. Check if Homebrew is installed (`command -v brew`); if not, tell me how to install it from https://brew.sh and wait before continuing.
2. Run `brew tap nivogli/tap`, then `brew trust --formula nivogli/tap/nivovk` (Homebrew 7+; skip it if brew says the command does not exist), then `brew install nivovk`. If brew says the Command Line Tools are missing or outdated, tell me how to update them and wait.
3. Run `nivovk setup` and `nivovk doctor` and show me the output.
4. Confirm macOS 26+ (Metal 4), KosmicKrisp ICD, Mach9 Wine, and Open NivoANE v1.0 are all detected cleanly.
5. Once verified, launch the NivoVK Launcher (`nivovk`) so I can open Steam and install my games.
Do not use sudo and do not modify any existing CrossOver bottles or Steam installs.
```

---

## What’s Included

### 1. Launcher (`nivovk`)
Lightweight native macOS dark window + CLI (`nivovk setup | doctor | steam | play <appid> | check-update | get-fsr4 | import-fsr4 <dll> | get-mako | remove-mako | import-gptk4 <dmg> | panel | dlss <on|off>`):
- **Isolated Steam Prefix:** Creates a clean Wine prefix at `~/Library/Application Support/NivoVK/prefix/` (never touches CrossOver bottles or existing Steam installs).
- **Auto-Detected Game Library:** Scans `steamapps/appmanifest_*.acf` and `libraryfolders.vdf` (automatically finds games on external SSDs too).
- **Per-Game Launch Options:**
  - **Graphics Backend (`ⓘ`):** `Auto` (NivoVK KosmicKrisp + vkd3d-proton + DXMT) | `D3DMetal 4 (GPTK 4)` *(after BYO DMG import)* | `Mach9 Stock KK` | `WineD3D`
  - **CPU Translator (`ⓘ`):** `FEX` (default) | `CrossArch` *(Apple CrossArchitecture.framework, after BYO GPTK 4 DMG import)*
  - **Metal HUD:** `Off` | `Slim FPS` | `Full` *(toggle in-game anytime with `Shift+F9`)*
  - **Retina Mode:** `On` | `Off`
  - **HDR Linear (FP16):** `On` | `Off`
  - **DLSS → MetalFX / FSR 4 / ANR Hook:** `Off` (default) | `On` *(opt-in: enables NVIDIA GPU ID spoofing + clean-room NGX/NVAPI stand-in for DLSS Vulkan games, or Apple `D3DM_ENABLE_METALFX=1` under D3DMetal 4; leave **Off** on games with kernel/online anti-cheat)*
  - **MAKO FG (Universal):** `Off` (default) | `On` *(opt-in: enables out-of-process MAKO FG at WSI present time for SDR & HDR10 Vulkan games)*
  - **Extra Launch Args**
- **Built-in Update Checker:** Optional 24-hour auto-check + 1-click **Update / Update Wine** button.

### 2. Live Control Panel (`nivovk-panel`)
Slim floating dark HUD with zero preset bloat or debug clutter:
- **Upscaler:** `MetalFX` | `FSR 4.1.2`
- **Frame Gen:** `Off` | `MFX 2×` | `ANR 2×` | **`MAKO FG`** *(plus live `MAKO Factor` `2×`/`4×`, `MAKO Flow` `0.5`/`0.8`/`1.0`, `MAKO Period` `Qual`/`Bal`/`Perf`/`Extra`; default `2× · 1.0 · Qual`)*
- **Open NivoANE v1.0:** `Off` | `On` + `Strength`, `Tone`, `GI / AO`, `Specular` — runs **100% on the idle Apple Neural Engine** at near-zero GPU cost ([read how it works & how to build on it →](docs/OPEN_NIVOANE_ARCHITECTURE.md))
- **Color & Clarity:** `Saturation`, `Contrast`, `Detail` (+ `Reset`)
- **LUTs (`.cube`):** Dropdown picker + `LUT Strength` + `Open Folder` (`~/Library/Application Support/NivoVK/luts/`)

---

## How the DLSS option works
With **DLSS → MetalFX / FSR 4 / ANR Hook** set to `On`, the game's DLSS calls are answered by NivoVK's own open-source NGX stand-in (`dlss/ngxcore/ngxcore.c`), which hands the frame to MetalFX, FSR 4 or ANR. No NVIDIA software is used or shipped.

The game only loads a stand-in that carries a trusted code signature, so on the first DLSS launch NivoVK:
1. Creates a **signing certificate on your Mac** (`~/Library/Application Support/NivoVK/dlss/sign/`). The root key is deleted right after use, and nothing is downloaded or uploaded.
2. Signs the stand-in with it (`osslsigncode`, installed by Homebrew) and places it at `C:\ngxcore\nvngx.dll` in the NivoVK prefix.
3. Trusts that certificate **only inside the NivoVK prefix**. macOS, your keychain and other Wine bottles are not touched.
4. Sets the prefix registry value the game uses to find the stand-in (`nvlddmkm\NGXCore\NGXPath`).

Turning the option `Off` for a game, or running `nivovk dlss off`, removes all of this from the prefix again. `nivovk dlss on` sets it up without starting a game, and `nivovk doctor` shows the current state.

## Recommended in-game settings: Enshrouded
Tested on an M5 Pro MacBook Pro with NivoVK's DLSS option `On` and Open NivoANE `On`: with these settings the game reaches about 50 fps. Everything not listed here is at the game's default.

| Group | Setting | Value |
|---|---|---|
| Display | Window mode | Fullscreen |
| | VSync | **Off** |
| | Triple buffering | **Off** |
| | HDR | On (needs HDR Linear `On` in the Launcher) |
| | FPS cap | None |
| Upscaling | Anti-aliasing / upscaler | **DLSS** (→ MetalFX / FSR 4 via NivoVK) |
| | DLSS mode | Quality |
| | Automatic render scale | **Off** |
| | Render scale | 50% |
| Quality (Custom) | Shadows | Medium |
| | Contact shadows | Disabled |
| | Dynamic GI | Performance |
| | Reflections | High |
| | Water | High |
| | Fog | Medium |
| | SSAO | Medium |
| | Distant objects | High |
| | Deco objects | High |
| | Detail scattering | High |
| | Voxel mesh quality | High |
| | Tessellation | High |
| | Point light shadows | Low |
| | Texture anisotropy | High |
| | Models | Balanced |
| Post | Sharpness | 0 |
| | Bloom strength | 0 |

VSync and automatic render scale matter most: with VSync on, frame rates that miss the display rate fall to half of it (for example a 30 fps lock), and automatic render scale hides how much headroom you really have.

## Optional: Apple GPTK 4 (BYO DMG — D3DMetal 4 & CrossArchitecture)
1. Go to [Apple Developer Downloads (Game Porting Toolkit)](https://developer.apple.com/download/all/?q=Game%20Porting%20Toolkit) and sign in with a free Apple ID / Apple Developer account.
2. Download **Game Porting Toolkit 4.0 beta 4** (or newer `.dmg`), then click **GPTK 4…** in the Launcher (or run `nivovk import-gptk4 ~/Downloads/Game_Porting_Toolkit_4.0_beta_4.dmg`).
3. NivoVK mounts your local DMG read-only, extracts the ARM64EC **D3DMetal 4** and **CrossArchitecture** libraries into `~/Library/Application Support/NivoVK/gptk4/`, and unmounts the DMG. Zero Apple binaries are shipped or downloaded by NivoVK.
4. **D3DMetal 4 (GPTK 4)** unlocks in the per-game **Backend** dropdown — ideal for heavy DX12 / UE5 games (scoped strictly to the launched game via Mach9 `compatdb`, so Steam stays on DXMT). Note: KosmicKrisp hooks (Open NivoANE, FSR 4, MAKO FG) apply to Vulkan rendering; DX12 under D3DMetal 4 uses Apple's native MetalFX (`D3DM_ENABLE_METALFX=1` when DLSS Hook is On).
5. **CrossArch** unlocks in the per-game **CPU** selector (`FEX` | `CrossArch`) — Apple's native ARM64EC x86-64 translator, usable with both KosmicKrisp Vulkan and D3DMetal 4 games.

## Optional: MAKO FG by Eugenio Segala (1-click download)
Click **Get MAKO…** in the Launcher (or run `nivovk get-mako`).
1. NivoVK downloads the unmodified Apple Silicon MAKO FG runtime (~1.9 MB) directly from Eugenio Segala's pinned Hugging Face commit (`54e08490`, `MAKO-FG-macos-arm64.zip`).
2. Both the archive SHA-256 (`c6eafb46…83db5e`) and the extracted `mako-fg-host` binary SHA-256 (`394b03da…52389c`) are verified before installation into `~/Library/Application Support/NivoVK/mako-fg/MAKOFGHost.xpc` (keeping all notices intact).
3. Toggle **MAKO FG (Universal) → On** for a game in the Launcher before clicking **Play**, then choose **`MAKO FG`** in `nivovk-panel` (live `2×`/`4×`, `Flow`, `Period`; requires VSync **Off** / `IMMEDIATE` or `MAILBOX` present mode).
4. Run `nivovk remove-mako` anytime to unload the Mach service LaunchAgent and remove the downloaded runtime.

> **Licence note (MAKO FG):** NivoVK stays Apache-2.0 and does not bundle MAKO FG, its weights, or its shaders. The optional MAKO FG download is **not** covered by Apache-2.0: the model weights and shaders are licensed under [CC BY-NC 4.0](https://creativecommons.org/licenses/by-nc/4.0/) and the runtime is governed by the [MAKO FG non-commercial-only terms](https://huggingface.co/eugeniosegala/MAKO-FG#licence-and-terms), unmodified.

## Optional: FSR 4.1.2 (1-click download)
Click **Get FSR 4…** in the Launcher (or run `nivovk get-fsr4`).
1. NivoVK downloads the FSR 4.1.2 runtime and model from the GitHub release of [fsr4-native-macos](https://github.com/UzenUPoZiTiV4ik/fsr4-native-macos) (release `crossover-v4.2`, `fsr4-mac-v4.2-crossover.zip`, 29 MB).
2. The file is installed only if it matches the SHA-256 pinned in NivoVK (`95e2acae…dc54c0`). It is unpacked into `~/Library/Application Support/NivoVK/fsr4/`; nothing else on the Mac is changed.
3. **FSR 4.1.2** then appears as an upscaler in `nivovk-panel` on the next game launch. Its kernels are built on first use (a short stall), which needs **Xcode** on your Mac:
   - Install Xcode from the App Store, open it once, then run `xcodebuild -downloadComponent MetalToolchain`.
   - Xcode includes Python 3, which FSR 4 also uses. Apple's Command Line Tools alone are not enough: they have no Metal compiler.

   The Launcher tells you after the download if either is missing, and `nivovk doctor` warns too. Until both are there, games use MetalFX.

Where the data comes from: fsr4-native-macos is MIT-licensed code. The FSR 4.1.2 model data in its release is AMD's, shipped by that project; NivoVK does not host or re-distribute it, the download comes straight from that project's release on your click. **ANR 2×** frame generation is not part of that release: it needs AMD's ANR add-on, which you supply yourself (see the fsr4-native-macos README). MetalFX 2× frame generation works without it.

**Already have AMD's `amdvkffx64.dll`?** In the **Get FSR 4…** dialog choose **Use My Own DLL…** (or run `nivovk import-fsr4 /path/to/amdvkffx64.dll`). NivoVK checks the file and unpacks the model locally.

> **Why no BYO DLSS 5 DLL?** Heavy Tensor-Core neural-rendering models have a huge GPU performance cost on Apple Silicon, and distilling them to smaller models loses quality while still taxing the GPU. That’s why NivoVK uses **Open NivoANE v1.0** — built from scratch for the idle Apple Neural Engine at near-zero GPU cost ([details →](docs/OPEN_NIVOANE_ARCHITECTURE.md)).

---

## Tested Games

| Game | API | Status | Notes |
|---|---|---|---|
| **Enshrouded** | Vulkan | Verified | Full KosmicKrisp + MetalFX / FSR 4.1.2 + ANR 2× / MAKO FG 2×/4× + Open NivoANE v1.0 (FEX & CrossArch) |
| **Path of Exile 2** | Vulkan & DX12 | Verified | Vulkan: DLSS (Streamline) → MetalFX + HDR + MAKO FG. DX12: D3DMetal 4 + CrossArch (BYO GPTK 4) | 
| **Windrose** | DX12 | Verified | DX12: D3DMetal 4 + CrossArch (BYO GPTK 4) + MAKO FG + Open NivoANE + FSR 4.1.2 |

*Tested another Vulkan game on NivoVK? Open an issue or discussion to add it to the table.*

---

## Troubleshooting & Uninstall
- **First launch & shader caching:** The first time you load into a game (or enter a new zone), KosmicKrisp compiles and caches Vulkan → Metal shaders on the fly. Depending on the game, this first load can take **1–5 minutes** with high CPU usage — this is normal. Subsequent launches and zones load much faster from the local shader cache.
- **Health check:** Run `nivovk doctor` to inspect macOS version, Apple GPU model, KosmicKrisp ICD, Mach9 Wine, Open NivoANE v1.0, the DLSS stand-in, and detected Steam games.
- **Toggle Metal HUD in-game:** Press `Shift+F9` (when Metal HUD is set to `Slim FPS` or `Full` in the Launcher).
- **User data location:** Everything lives in `~/Library/Application Support/NivoVK/` (`prefix/`, `config.json`, `ctrl.txt`, `luts/`, `fsr4/`).
- **Safe uninstall (keeps your Steam saves & games):**
  ```bash
  brew uninstall nivovk
  ```
  Your `~/Library/Application Support/NivoVK/prefix/` folder is never deleted by Homebrew.

---

## Credits, Licenses & Clean-Room Provenance
- **NivoVK Launcher, Panel, Open NivoANE runtime and DLSS stand-in** (`nvngx.dll`, Vulkan layer, `ngxtrust.exe`): Apache-2.0 (`Copyright 2026 Sercan Firat, Nivogli`). The stand-in is NivoVK's own code; no NVIDIA code or SDK file is included.
- **Open NivoANE v1.0 model:** CC0 1.0 (full text in `share/nivovk/models/open-nivoane-v1/LICENSE-CC0.txt`). A 100% clean-room neural model trained exclusively on synthetic Blender 5.3 EEVEE Next + Cycles scenes built from CC0 Poly Haven PBR assets (zero game frames or proprietary assets).
- **`.cube` LUTs:** CC0 1.0, generated by `scripts/gen_luts.py`.
- **KosmicKrisp:** built from Mesa (upstream `main` plus open merge requests and NivoVK patches). The patches and the base commit are in [`mesa-patches/`](mesa-patches/). Mostly MIT; the licence texts ship in `share/nivovk/runtime/licenses/`.
- **Mach9 Wine & FEX:** not shipped by NivoVK. `nivovk setup` downloads Mach9's own release, pinned by SHA-256. Wine is LGPL-2.1-or-later and FEX is MIT; the other parts bundled in Mach9's release carry their own licences (see Mach9's repository).
- **FSR 4.1.2:** not shipped by NivoVK; downloaded on request from fsr4-native-macos (see "FSR 4.1.2" above).
- **MAKO FG by Eugenio Segala:** not shipped by NivoVK; downloaded unmodified on request from [eugeniosegala/MAKO-FG](https://huggingface.co/eugeniosegala/MAKO-FG) under [CC BY-NC 4.0](https://creativecommons.org/licenses/by-nc/4.0/) and MAKO FG's non-commercial runtime terms (not covered by Apache-2.0). NivoVK's own XPC client protocol declarations are published with Eugenio Segala's permission.
- **Apple GPTK 4 (`D3DMetal.framework` & `CrossArchitecture.framework`):** not shipped or downloaded by NivoVK; strictly user-supplied local DMG import (`nivovk import-gptk4`) under Apple's Game Porting Toolkit licence.
- **Zero proprietary binaries:** No Apple, AMD, NVIDIA, or CrossOver files are included.

---

## Support
If NivoVK helps you game on Apple Silicon, you can support development on **[Ko-fi](https://ko-fi.com/nivogli)** ☕
