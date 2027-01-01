<p align="center">
  <img src="assets/nivovk-banner.png" alt="NivoVK — Windows games on Mac · Vulkan and DirectX" width="100%">
</p>

# NivoVK — Windows Games on Apple Silicon (Vulkan, DirectX 12 and 11)

<p align="center"><a href="https://ko-fi.com/nivogli"><img src="https://img.shields.io/badge/Support%20NivoVK-Ko--fi-FF5E5B?logo=ko-fi&logoColor=white" alt="Support NivoVK on Ko-fi"></a></p>

**NivoVK** is an open-source launcher and live control panel for playing Windows games on Apple Silicon Macs, from Steam, Epic Games, GOG and Battle.net or from their own `.exe`. It started with Vulkan games and now runs **DirectX 12 and 11** games too:

| The game uses | It runs through | Choose under **Graphics** |
|---|---|---|
| **Vulkan** | KosmicKrisp, with NivoVK's own improvements | `Vulkan / DX 11 & 12` (default) |
| **DirectX 12** | Apple's D3DMetal 4, or vkd3d-proton on KosmicKrisp | `D3DMetal 4 (DX12)` or `Vulkan / DX 11 & 12` |
| **DirectX 11** | DXMT, or Apple's D3DMetal 4 | `Vulkan / DX 11 & 12` or `D3DMetal 4 (DX12)` |

On top of these come upscaling (**MetalFX** or **FSR 4**), frame generation (**NivoFG 2×/3×/4×**, **MetalFX 2×** or **MAKO FG**), **Open NivoANE v1.0** and a cap on real FPS. The [compatibility matrix](#feature-compatibility-matrix) shows what works with which. Windows itself comes from **Mach9 Wine**, with **FEX** or Apple's **CrossArchitecture** for the processor. D3DMetal 4 and CrossArchitecture (both from Apple's **Game Porting Toolkit 4**), FSR 4 and MAKO FG are optional 1-click downloads.

> **Status: `v0.5.7`**
> **What’s new in `v0.5.7`:**
>
> **Fixed**
> - **Battle.net:** it could stop with “A required DLL could not be found” after it had repaired its own folder. This affects every version since 0.5.0. The update also repairs folders that are already broken, so Battle.net doesn't have to be installed again.
> - **Before / after slider** in the Control Panel: it did nothing until now. It shows the picture without Open NivoANE and the picture settings on the left, and with them on the right.
> - **Problem reports** from 0.5.6.1 left out NivoVK's version.
>
> **Picture and frame generation**
> - **Open NivoANE** needs less memory and less time on the graphics chip: 1.28 instead of 1.51 ms per frame in a test on an M5 Pro, for games on D3DMetal at 3024×1964 in HDR.
> - **Frame generation after a stutter:** a frame that took longer than 100 ms is shown at once, without a generated frame before it.
> - **10-bit SDR:** NivoFG and MAKO FG work in games that use such a picture.
>
> **Steam**
> - **The Steam overlay is now off** unless it's turned on for a game, which saves memory. This and starting Steam in the background are under **Steam Optimizations**, at the bottom of a game's options.
> - **Share Steam's browser files** *(experimental, off by default, macOS 27)* in **Settings → General**: in a test, Steam used 1.7 GB instead of 3.0 GB while playing.
>
> **Launcher**
> - **DLL overrides** for each game, and **companion apps:** a Windows program can be started next to a running game.
> - **Choose location…** *(experimental)* puts a new Windows folder on an external APFS drive. It hasn't been tested with a real external drive yet.
> - **Report a Problem** asks what happened and saves a ZIP with the whole logs. Names, folders and sign-in details are removed.
> - **Heat and Low Power Mode:** the Control Panel says when the Mac is hot or in Low Power Mode, because both can slow a game down.
>
> **Driver**
> - **After this update, games on the Vulkan driver compile their shaders once more.** Later updates keep them, as long as the shader compiler hasn't changed.
> - **Driver version:** `0.5.6` is in the list if a game runs worse with the new driver.
> - **Known problem:** some DirectX 12 games look washed out with HDR on `Vulkan / DX 11 & 12`, for example The Last Caretaker. This was already so in 0.5.6. Use `D3DMetal 4 (DX12)` there, or turn HDR off in the game.
>
> This was only tested on an M5 Pro.
>
> **What’s new in `v0.5.6.1`:**
>
> - **Removed the built-in list of game rules.** It came from [Mast](https://github.com/metalsharp/mast)'s `games.conf` (AGPL-3.0) and was included unintentionally. This was noticed only after v0.5.6 was live, and the list was removed right away. Sorry to the Mast developers.
> - **Direct launch (skip launcher)** stays, but is now off by default: you choose the game's `.exe` yourself.
> - The graphics driver is the same as in `v0.5.6`, so games don't compile their shaders again.
>
> **What’s new in `v0.5.6`:**
>
> **Vulkan & DirectX 12 (KosmicKrisp driver)**
> - **DirectX 12 / Shader Model 6.6 on Vulkan:** Full SM 6.6 and `VK_EXT_device_generated_commands` support, fixing DirectX 12 games that require feature level 12_0 on `Vulkan / DX 11 & 12` (such as Path of Exile 2 DX12 and Gears 5).
> - **DOOM: The Dark Ages freeze fix on M3 (Apple9):** Auto-activates `KK_WORKAROUND_25` on M3-family Macs and fixes Metal 4 `ResourceAlias` barriers in NivoANE and the Metal hook.
> - **Anti-Lag, ICB reuse & stutter diagnostics:** `VK_AMD_anti_lag` (Reflex layer support), ICB reuse, and slow-frame tracking for post-session stutter summaries.
> - **Driver version:** `0.5.5` is in the list if a game runs worse with the new driver. **After this update, games on this driver compile their shaders once more.**
>
> **Memory Guard & Non-DLSS Upscaling (Vulkan and D3DMetal)**
> - **Memory Guard:** Optional on/off toggle (**Off by default** on all Macs). When turned on, trims idle caches and lowers the reported VRAM budget under macOS memory pressure, shows a live Control Panel warning, and lets you choose a VRAM limit (`No cap (trim only)`, `Auto`, or `6–16 GB`).
> - **Spatial scaling (MetalFX Spatial & CAS):** Clean upscaling for games without DLSS or XeSS, plus a `libxess.dll` stand-in.
>
> **Launcher, Settings & Diagnostics**
> - **Bottles, Controller mode, Live on-screen translation, Watch & Logs tab, Storage manager, External Steam Libraries, Gears 5 Xbox sign-in fix (`advapi32.dll`), and reorganized UI.**
>
> **What’s new in `v0.5.5`** (a bug fix release)**:**
>
> **Vulkan** (the KosmicKrisp driver: Vulkan games, and DirectX 12 games on `Vulkan / DX 11 & 12`)
> - **DirectX 12:** with 0.5.4 no DirectX 12 game started on this route. Games that are content with feature level 11 can start again. `D3DMetal 4 (DX12)` is still the better choice for most DirectX 12 games.
> - **“Out of memory” although memory is free:** some games ask for more GPU timers than Metal offers, and the driver gave up. It now only takes a timer when the game uses it.
> - **More correct drawing:** objects the game checks for visibility are counted right when a render pass is interrupted, and work that waits longer than four seconds for a signal no longer runs too early.
> - **Problem reports** now say why the graphics chip was lost.
> - **DOOM: The Dark Ages can still freeze on M3.** [The cause has been found](https://github.com/nivogli/nivovk/issues/6), and a fix is coming soon.
> - **Driver version:** `0.5.4` is in the list if a game runs worse with the new driver. **After this update, games on this driver compile their shaders once more.**
>
> **D3DMetal**
> - **HDR switch:** greyed out, because it never did anything with D3DMetal. Turn HDR on or off in the game’s own settings.
>
> **Vulkan and D3DMetal**
> - **Switching from FSR 4 to MetalFX** in the Control Panel no longer crashes the game on M5 Macs.
> - **Control Panel on your phone:** fixes a possible crash when a phone connects.
>
> This was only tested on an M5 Pro.
>
> **What’s new in `v0.5.4`:**
> - **Detroit: Become Human *(experimental)*:** now starts on the Vulkan driver with the original game files, and ran smoothly on an M5 Pro. **It needs a lot of memory:** 13–15 GB while playing, so 16 GB Macs will probably struggle. The first start compiles shaders for a few minutes. Once you're in the menu, quit and start the game again: that saves about 1.4 GB. Leave Open NivoANE off, it makes the white menus too bright. Only the first chapters have been played, so [reports from other Macs](https://github.com/nivogli/nivovk/issues) are welcome.
> - **Enshrouded:** about 1% more FPS on an M5 Pro, and up to 0.4 GB less memory. **After this update every game compiles its shaders once more.**
> - **When a game freezes:** wait about 20 seconds before you close it. NivoVK then records what the game, the graphics chip and the memory were doing, and *Report a Problem* includes it. This works for games started from the NivoVK app that use its Vulkan driver, not with D3DMetal. Please send a report if DOOM: The Dark Ages or another game freezes for you.
> - **Better problem reports:** they now contain the logs of the game you report, errors of the graphics chip, a note when graphics memory runs out, and what macOS recorded about both. More private details are removed, such as passwords in start options.
> - **Driver version:** `0.5.2` is in the list if a game runs worse with the new driver.
>
> **What’s new in `v0.5.2`:**
> - **DOOM: The Dark Ages on M3 and M4:** 0.5.1 crashed at the start with a BugSplat window, because the driver refused a feature that the game always asks for. The fix was only tested on an M5 Pro set up to behave like an M3, so [reports from real M3 and M4 Macs](https://github.com/nivogli/nivovk/issues/5) are welcome.
> - **Enshrouded:** about 2.6% more FPS on an M5 Pro. The driver leaves out work in shaders that can't change the picture. **After this update every game compiles its shaders once more.**
> - **Report a Problem:** the report keeps errors, crashes and refused driver features from the whole log, not only its beginning and end.
> - **Driver version:** `0.5.1` is in the list if a game runs worse with the new driver. Drivers in folders named `test-…` in NivoVK's `drivers` folder show up there too.
>
> **What’s new in `v0.5.1`:**
> - **DOOM: The Dark Ages *(experimental)*:** starts on the Vulkan driver, with ray tracing. Known problems: the picture is black with TAA, so keep *Upscaler* on DLSS. Rarely, the game starts with a black screen: quit it and start it again. Use FEX, not CrossArch: with CrossArch its text flickers. Leave path tracing off.
> - **NivoFG 3x and 4x:** two or three generated frames for each real one, on Vulkan and on DirectX 12. A 40 FPS cap suits 3x and a 30 FPS cap 4x on a 120 Hz screen. There are also no more lines trailing behind a character when the camera turns.
> - **Vulkan driver:** now built directly on Mesa's main version. Enshrouded ran about 8% faster than with 0.5.0 on an M5 Pro. Games with many indirect draws need less memory.
> - **Shaders are kept between starts:** every game has its own shader cache. In Path of Exile 2 (Vulkan), shaders compiled for 3 minutes at the first start and not at all at the next ones. **After this update every game compiles its shaders once more.** *Settings → Shader cache* shows the old shared cache and can delete it.
> - **Open NivoANE:** no more pale outlines beside the character and branches when the camera turns.
> - **Control Panel on your phone:** scan a QR code and change the settings from the sofa, over your home network. It keeps working when you close the panel on the Mac, and ends when you quit the game.
> - **Driver choice:** go back to an older NivoVK driver if a game runs worse with the new one.
> - **Tested by NivoVK:** games tested for NivoVK show their settings, and one click applies them.
> - **MAKO FG 1.34** *(optional download)* with a half-resolution choice that costs less.
> - **Ray tracing switch per game:** off by default, except in DOOM: The Dark Ages. For the Vulkan driver only.
> - **Path of Exile 2:** HDR on Vulkan has the right brightness. DirectX 12 with D3DMetal 4 is still the faster choice: 58 FPS in town against 46 on Vulkan, on an M5 Pro.
> - **Control Panel stays out of the way:** it no longer takes the keyboard from the game, and a full-screen game keeps its size after being minimized.
>
> <details><summary>Older release notes (v0.3.0 – v0.5.0)</summary>
>
> **What’s new in `v0.5.0`:**
> - **Smart suggestions & better defaults:** Pre-launch & post-launch smart suggestions (detecting DX12/Vulkan/DLSS and dual-API games like PoE2), clear *"why a feature didn't run"* notes, automatic **CrossArch** (when GPTK 4 is installed) and **Fast (AIR)** Vulkan shader compiler defaults, **Community Ratings (`Rate…`)**, and **Report a Problem** (via GitHub or email).
> - **More stores & non-Steam games *(early support)*:** 1-click **Get Epic Games…**, **Get GOG Galaxy…**, and **Get Battle.net…**, plus **Add Game…** / **Run Installer…** for standalone `.exe` / `.msi` games and automatic **Wine Mono (.NET)** setup.
> - **Real FPS Cap (live in Control Panel):** `Off / 30 / 40 / 45 / 60 / 90 / 120` caps *real* rendered frames before frame generation on both Vulkan (KosmicKrisp) and DirectX (D3DMetal 4 / DXMT) — e.g., `60` with 2× frame gen locks cleanly to 120 FPS on 120 Hz ProMotion screens with lower heat and fan noise.
> - **FSR 4 (OmniScale 5.1.3, 4 models):** Live model switching in the Control Panel (`Lite, Reduced Grid`, `Lite`, `Full, Reduced Grid`, `Full`) plus clean exit without macOS crash reports.
> - **Automatic game detection & per-game launch/settings:** Steam, Epic, GOG, and Battle.net games appear automatically in the sidebar with their own per-game graphics, Retina, upscaling, and Control Panel presets.
> - **Open NivoANE on DX11 games:** Works on DirectX 11 games (D3DMetal / DXMT) via NivoVK's Metal 4 bridge queue, in addition to DX12 and Vulkan.
> - **1-click Apple Game Porting Toolkit 4 (D3DMetal 4 & CrossArch):** Download directly from **Settings → Add-ons** (after accepting Apple's licence) or still import your own DMG.
> - **Epic & Battle.net reliability fixes (macOS 27):** Patched `wineserver` + `ncrypt.dll` so Epic stays signed in and installs games, Epic Online Services (`II-E1007`) and overlay crash fixes, and automatic Battle.net Update Agent permission repair (`BLZBNTBNA00000005`) + cold-launch game start.
>
> **What’s new in `v0.4.6`:**
> - **Clearer Launcher toolbar:** **Control Panel** is now a labelled button instead of a slider icon, and a new **Settings** (gear) button opens Steam, add-on and update settings, the same window as ⌘,.
> - **Support NivoVK:** a ♥ button in the toolbar and a **Support ☕** link at the bottom of the game list open NivoVK's [Ko-fi page](https://ko-fi.com/nivogli).
> - The driver and runtime are the same as in `v0.4.5`.
>
> **What’s new in `v0.4.5`:**
> - **NivoFG 2×, NivoVK's own frame generation:** a new **Frame gen** choice in the control panel. It uses the game's depth and motion to place each generated frame, and costs about 1.5 ms of GPU time per generated frame at 3024×1964 on an M5 Pro, much less than the other frame generators. It works in Vulkan games on KosmicKrisp and in DX12 games on D3DMetal 4 when the game's DLSS is on. It's open source (Apache-2.0) like the rest of NivoVK. Tested in Path of Exile 2 (Vulkan and DX12) and Enshrouded. In games where it can't tell the HUD apart from the scene, it finds the parts of the screen that stay still and keeps them in place, so the HUD doesn't smear.
> - **Open NivoANE in Path of Exile 2 on Vulkan:** it was skipped on every frame there, because the game's image uses a packed HDR format. It now runs.
> - **Steam's black window (issue #2):** before each Steam start the Launcher turns Steam's GPU web-view setting back on if it was turned off, and ignores `-cef-disable-gpu` in a game's launch options. **Settings → Steam → Reinstall…** (or `nivovk reinstall-steam`) puts a fresh Steam in place and keeps your installed games, their settings and saves, and your library folders.
> - **Force Quit:** the Launcher's Stop button is now called **Force Quit** and says that unsaved game progress is lost.
> - **ANR 2×** is no longer in the panel's frame gen list. ANR is Apex Compute's add-on and has no open-source licence.
>
> **What’s new in `v0.4.1`:**
> - **Enshrouded starts again:** it crashed a second or two after launch when DLSS was on. NivoVK told the game that NVIDIA Reflex 2 was available, but didn't list the display modes the game then asked for.
> - **Fewer repeated shader compiles:** all games share the driver's shader cache, and its limit is now 4 GB instead of 1 GB, so they no longer push out each other's shaders as quickly. To use another limit, set `MESA_SHADER_CACHE_MAX_SIZE` yourself.
>
> **What’s new in `v0.4.0`:**
> - **New Launcher and control panel:** the Launcher now has a game sidebar with Steam artwork, grouped options with short descriptions, light and dark appearance, and a **Settings** window for add-ons and updates. The panel shows which game it controls and hides options that don't apply.
> - **FSR 4 without Xcode:** **Settings → Add-ons** now installs the prebuilt `crossover-v4.8.3` package from [omniscale](https://github.com/mfxswitch/omniscale), a fork of fsr4-native-macos, with shaders for M1–M4 and M5. Xcode, Python and the Metal Toolchain are no longer needed. If you have an older install, the Launcher shows `FSR 4 update available in Settings`; click **Update…** there.
> - **Mach9 `v0.8.0` (Wine 12.0-rc2 ARM64EC)** on macOS 27+. macOS 26 stays on `v0.4.0`. The Launcher offers the update.
> - **Experimental `NIR→AIR` shader compiler (per game, off by default):** KosmicKrisp writes Apple's AIR format directly instead of Metal source text. It works in Vulkan games that run on KosmicKrisp and helps when new shaders compile, such as the first launch or a new area: shaders compiled about 40% faster in tests. It doesn't raise FPS. Shaders it can't handle use the normal path.
> - **Shaders are kept between launches:** the driver now saves compiled shaders on disk, so they don't have to be translated again at the next start.
> - **Open NivoANE uses less GPU time:** about 16% less for the same picture (2.09 → 1.75 ms per frame at 3024×1964 on an M5 Pro).
> - **Path of Exile 2 (Vulkan):** fixes the drop to 2-3 fps while the game window is in front. Short freezes can still happen while new shaders compile.
> - **Driver fixes:** shader results with 8 and 16-bit shifts and NaNs, and graphics shaders that could be mixed up in the pipeline cache.
> - **Open NivoANE on D3DMetal 4 without MAKO FG:** runs directly on the game's image when macOS allows it, and no longer reuses or frees memory the GPU is still working on. Tested in Path of Exile 2 (DX12, SDR); HDR is not tested yet.
>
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
> - **Streamline DLSS support:** Apache-2.0 `nvapi64.dll` and Vulkan `VK_NV_low_latency`/`VK_NV_low_latency2` stubs for Streamline DLSS games (verified in Path of Exile 2).
>

</details>

> **Updating from an older version:** Run `brew update && brew upgrade nivovk` (or click **Check Updates → Update** in the Launcher). Your Wine prefix, Steam games, saves, settings, FSR 4, MAKO FG, and LUTs in `~/Library/Application Support/NivoVK/` stay untouched.

> **Why Homebrew (no `.app` bundle)?**
> Unsigned macOS `.app` downloads trigger Gatekeeper warnings and ask users to run `xattr -cr`. NivoVK is designed to ship as a readable Homebrew formula with pinned SHA-256 checksums, zero `sudo`, zero quarantine workarounds, and zero proprietary DLLs.

---

## Requirements
- **Mac:** Apple Silicon (M3 / M4 / M5 recommended)
- **OS:** macOS 26.4 or newer (Metal 4); macOS 27 recommended
- **Package manager:** [Homebrew](https://brew.sh)
- **Build tools:** Apple's Command Line Tools for your macOS version (Homebrew builds NivoVK from source). Install with `xcode-select --install`; Xcode also works.

---

## Quick Start

### Option A — Standard Homebrew Install
*(Don’t have Homebrew yet? Install it first from [brew.sh](https://brew.sh).)*
```bash
brew tap nivogli/tap
brew trust --formula nivogli/tap/nivovk   # Homebrew 7+: allow this one formula from the tap
brew install nivovk
nivovk
```
Click **Set Up NivoVK** in the window: it downloads Wine, then opens Steam's installer. From then on, open "NivoVK" from Spotlight. Games you already have in CrossOver can be copied over with **Add… → Import from CrossOver…** at the bottom left. (`nivovk setup` still does the Wine step in Terminal.)

If `brew install` says your Command Line Tools are outdated, update them in System Settings → General → Software Update (or remove and reinstall them with `xcode-select --install`), then run `brew install nivovk` again.

### Option B — Verify Security First with AI
Not sure whether to trust a new open-source tool? Copy and paste this prompt into Claude, ChatGPT, or Gemini to audit NivoVK before installing:

```text
Please perform a read-only security audit of the open-source macOS project https://github.com/nivogli/nivovk and its Homebrew tap https://github.com/nivogli/homebrew-tap (Formula/nivovk.rb).

Check specifically for:
1. Network activity: Does the code make any outbound network calls other than official Homebrew/GitHub releases, NivoVK's public list of game ratings on GitHub Pages, and Valve's official SteamSetup.exe CDN? Any telemetry, analytics, or upload of user files?
2. Permissions & system changes: Does it request sudo, modify system directories, bypass macOS Gatekeeper (xattr/spctl), or write outside ~/Library/Application Support/NivoVK, Homebrew's prefix, and the optional local Spotlight wrapper ~/Applications/NivoVK.app?
3. Supply chain & checksums: Are all downloaded resources (source tarball, Open NivoANE v1.0 weights, upstream Mach9/FEX) pinned with SHA-256 hashes?
4. Proprietary files: Are any Apple, AMD, NVIDIA, or CrossOver binaries bundled, or are FSR 4 and Apple's Game Porting Toolkit only downloaded on the user's click (from the OmniScale release and from NivoVK's GitHub page, after Apple's licence is shown), each checked against a pinned SHA-256?
5. Give a clear Safe / Caution / Unsafe summary in plain English.
```

### Option C — Install & Set Up with AI (Claude Code / Antigravity / Codex)
Copy and paste this prompt into your terminal coding agent:

```text
Help me install and verify NivoVK on my Apple Silicon Mac:
1. Check if Homebrew is installed (`command -v brew`); if not, tell me how to install it from https://brew.sh and wait before continuing.
2. Run `brew tap nivogli/tap`, then `brew trust --formula nivogli/tap/nivovk` (Homebrew 7+; skip it if brew says the command does not exist), then `brew install nivovk`. If brew says the Command Line Tools are missing or outdated, tell me how to update them and wait.
3. Run `nivovk setup` and `nivovk doctor` and show me the output.
4. Confirm macOS 26.4+ (Metal 4), the KosmicKrisp Vulkan driver, Mach9 Wine, and Open NivoANE v1.0 are all detected cleanly. For DirectX 12 games, tell me about the optional Game Porting Toolkit 4 under Settings → Add-ons.
5. Once verified, launch the NivoVK Launcher (`nivovk`) so I can open Steam and install my games.
Do not use sudo and do not modify any existing CrossOver bottles or Steam installs.
```

---

## What’s Included

### 1. Launcher (`nivovk`)
<p align="center">
  <img src="assets/screenshots/launcher.png" alt="NivoVK Launcher" width="62%">
  <img src="assets/screenshots/settings.png" alt="NivoVK Settings" width="36%">
</p>

Native macOS app that follows your light or dark appearance, plus a CLI (`nivovk setup | doctor | steam | play <id> | add-game <exe> [name] | check-update | get-fsr4 | get-mako | remove-mako | get-mono | get-gptk4 | import-gptk4 <dmg> | reinstall-steam | panel | dlss <on|off> | report [id]`):
- **Isolated Steam Prefix:** Creates a clean Wine prefix at `~/Library/Application Support/NivoVK/prefix/` (never touches CrossOver bottles or existing Steam installs).
- **Auto-Detected Game Library:** Scans `steamapps/appmanifest_*.acf` and `libraryfolders.vdf` (automatically finds games on external SSDs too).
- **How games run:** each game shows how it runs for other people, for example "Runs well · 12 ratings · 4 on M5", with a link to them all. **Rate…** adds yours: it opens a pre-filled GitHub form — or an email draft to `nivogli.nivovk@gmail.com` if you don't have a GitHub account — with your Mac's chip and memory, the versions and the game's settings, and you check and submit it yourself. NivoVK sends nothing automatically. It downloads the whole list once a day (off with **Settings → Check for updates daily**), so nobody learns which games you have. After you have played a game for ten minutes, its page asks once how it ran.
- **Report a Problem:** **Help → Report a Problem…** (also in a game's right-click menu, and next to the message when a game doesn't start) saves one text file and opens a new GitHub issue — or an email draft to `nivogli.nivovk@gmail.com` if you check **Send by email instead (no GitHub account)** — to attach it to. The file has your Mac's model, macOS and NivoVK versions, the game's settings, recent crashes, and the start, the end and the errors of the last logs. Names, folders, e-mail and IP addresses, and sign-in details are taken out, but look it over first. NivoVK sends nothing itself. In Terminal: `nivovk report [id]`. The logs stay on your Mac, in NivoVK's `logs` folder.
- **Games without Steam *(early support)*:** **Add… → Add Game…** puts any Windows game in the list: choose its `.exe` and it gets the same options and control panel as a Steam game. If the game comes as an installer (`.exe` or `.msi`), choose that instead: NivoVK runs it and then suggests the program to add. Games from GOG's offline installers appear by themselves, with their name and icon. Removing a game from the list never deletes its files.
- **Epic Games, GOG Galaxy & Battle.net *(early support)*:** the sidebar is grouped by store. Installed Epic, GOG, and Battle.net games appear automatically with the same per-game options as Steam games. **Play** starts them through their store launcher (restarting it first if open with different NivoVK settings). To install a store, choose **Add… → Get Epic Games…**, **Get GOG Galaxy…**, or **Get Battle.net…**: NivoVK downloads the store's newest installer with live MB progress and opens it. Store pages also include **Reinstall…** and **Uninstall…** (with an optional checkbox to keep or delete installed games) and remind you to launch games from NivoVK's sidebar so per-game graphics and Retina settings apply. The first time you use Epic or **Run Installer…**, NivoVK downloads Wine Mono (.NET, ~170 MB, SHA-256 verified); you can also get it anytime in **Settings → Add-ons** (`nivovk get-mono`).
- **Fixes for Epic and Battle.net** *(macOS 27)*: NivoVK fixes what keeps them from working in Wine: Epic stays signed in, installs Epic Online Services cleanly without overlay crashes, and can install games; Battle.net opens, auto-repairs Update Agent permissions (`BLZBNTBNA00000005`), detects installed games automatically, and launches them even on cold start. On macOS 26, which uses an older Wine, Epic does not have these fixes yet.
- **Store apps stay light:** Steam, Epic, GOG Galaxy and Battle.net run without Retina, the performance overlay, frame generation, Real FPS cap, and NivoANE. Games get these when you start them from their own entry in NivoVK's sidebar.
- **Less memory for Steam:** the Steam overlay is off unless it's turned on for a game, and **Play** can start Steam in the background (both under **Steam Optimizations**, at the bottom of a game's options). **Settings → General → Share Steam's browser files** *(experimental, off by default, macOS 27)* lets Steam's processes share their large files: in a test, Steam used 1.7 GB instead of 3.0 GB while playing.
- **Smart suggestions & status:** Before first launch, NivoVK scans the game's folder to hint at DX12, Vulkan, or DLSS (preferring D3DMetal 4 on dual-API DX12+Vulkan games like Path of Exile 2). After you play, the game page shows the detected graphics API/driver and any feature that didn't run, with one-click **Apply** suggestions.
- **Tested by NivoVK:** games tested for NivoVK say so next to their ratings, and one click applies the settings that were used. Nothing changes without **Apply**.
- **Display (per game):** `Full Retina resolution`, `HDR` (for the Vulkan driver; with D3DMetal the game’s own setting decides), and the `Performance overlay` (`Off` | `FPS` | `Full`; `Shift+F9` toggles it in the game).
- **Performance (per game):**
  - **DLSS upscaling** *(on by default)*: answers the game's DLSS with MetalFX or FSR 4, through the GPU ID spoof and an NGX/NVAPI stand-in, or Apple's `D3DM_ENABLE_METALFX=1` under D3DMetal 4. Turn it **off** in games with kernel or online anti-cheat.
  - **MAKO frame generation** *(on by default when the add-on is installed)*: out-of-process MAKO FG for SDR and HDR10 games.
  - **Ray tracing** *(off by default, on for DOOM: The Dark Ages; `Vulkan / DX 11 & 12` only)*: lets the game use ray tracing. Games that require it won't start without it.
- **Compatibility (per game):**
  - **Graphics:** `Vulkan / DX 11 & 12` (default: NivoVK KosmicKrisp + vkd3d-proton + DXMT) | `D3DMetal 4 (DX12)` *(with Game Porting Toolkit 4)* | `Legacy (WineD3D)` | `Fallback (Stock Vulkan)`
  - **Shader compiler:** `Fast (AIR)` (default) | `Standard (MSL)` *(fallback; only applies to `Vulkan / DX 11 & 12` — disabled for D3DMetal, Legacy, and Fallback)*
  - **Processor translation:** `CrossArch` *(default when Game Porting Toolkit 4 is installed)* | `FEX` *(automatic fallback)*
  - **Driver version:** `Newest` (default) | `0.5.1` | `0.5.0`. If a game got worse after an update, it can use the Vulkan driver of an older NivoVK, downloaded when you choose it (3 MB). *(only applies to `Vulkan / DX 11 & 12`)*
  - **Direct launch (skip launcher)** *(off by default, Steam games)*: starts an `.exe` you choose in the game's folder, without the game's launcher. Open Steam first if the game needs it. Some games go back to their launcher anyway, and online play may not work.
  - **Launch arguments** *(or `Set in Epic` / `Set in Battle.net` for store-launched games)*
- **Settings (`⌘,`):** the FSR 4, MAKO FG and Game Porting Toolkit 4 add-ons, the daily update check, and **Steam → Reinstall…** for a Steam that stays black or won't start. While an add-on is missing or older than the version this NivoVK uses, the Launcher offers it when it opens; **Don't show this again** turns that off until a newer version of an add-on you have comes out.

### 2. Live Control Panel (`nivovk-panel`)
<p align="center"><img src="assets/screenshots/panel.png" alt="NivoVK control panel with NivoFG 2× and NivoANE" width="320"></p>

Small floating window that stays above the game, shows which game it controls, and hides options that don't apply. Double-click a slider to reset it.
- **Upscaler:** `MetalFX` | `FSR 4`, with a choice of four FSR 4 models
- **Frame gen:** `Off` | `MetalFX 2×` | **`MAKO`** | **`NivoFG`** with `Frames` `2×`/`3×`/`4×` *(on a 120 Hz screen 3× needs 40 real FPS or less and 4× needs 30 or less, otherwise it runs 2×)* *(NivoVK's own; Vulkan games, and DX12 games on D3DMetal 4 with DLSS on)* *(MAKO with `Frames` `2×`/`4×`, `Resolution` `Full`/`Half`, `Motion detail` `50%`/`80%`/`100%` and `Mode` `Quality`/`Balanced`/`Performance`/`Extra Performance`; default `2× · 100% · Quality`)*
- **Real FPS cap:** `Off` | `30` | `40` | `45` | `60` | `90` | `120` — caps *real* rendered frames per second before frame generation (so `60` with 2× frame gen locks cleanly to 120 displayed FPS on a 120 Hz ProMotion screen)
- **Open NivoANE v1.0:** on/off + `Strength`, `Tone`, `Shading` (GI and AO), `Highlights` (specular). It runs **100% on the idle Apple Neural Engine** at near-zero GPU cost ([read how it works & how to build on it →](docs/OPEN_NIVOANE_ARCHITECTURE.md))
- **Picture:** `Saturation`, `Contrast`, `Detail`
- **LUTs (`.cube`):** picker, `LUT strength` and a button that opens `~/Library/Application Support/NivoVK/luts/`

## Feature Compatibility Matrix

*(In NivoVK, **MetalFX FG** and **MetalFX Frame Interpolation** are the same Apple `MTLFXFrameInterpolator` path, shown as **MetalFX 2×** in the Control Panel.)*

| Feature | Vulkan (`Vulkan / DX 11 & 12`) | DX12 (`Vulkan / DX 11 & 12`) | DX12 (`D3DMetal 4 (DX12)`) | DX11 (`DXMT` / `D3DMetal 4`) | `Legacy (WineD3D)` / `Fallback (Stock Vulkan)` | DLSS Requirement | Add-on Needed |
|---|---|---|---|---|---|---|---|
| **Open NivoANE v1.0** | Yes | Yes | Yes | Yes | No | Not needed (works on or off) | Built-in |
| **MAKO FG (2× / 4×)** | Yes | Yes | Yes | Yes | No | Not needed (works on or off) | MAKO FG + Launcher toggle ON |
| **Real FPS Cap** | Yes | Yes | Yes | Yes | No | Not needed (works on or off) | Built-in |
| **Fast (AIR) Shaders** | Yes *(default)* | Yes *(default)* | No *(Vulkan only)* | No *(Vulkan only)* | No | Not needed | Built-in |
| **MetalFX Upscaling** | Yes | No *(planned)* | Yes | No | No | **DLSS upscaling ON + in-game DLSS ON** | Built-in |
| **FSR 4 (5.1.3, 4 models)** | Yes | No *(planned)* | Yes | No | No | **DLSS upscaling ON + in-game DLSS ON** | FSR 4 |
| **MetalFX 2× (Frame Interp)** | Yes | No *(planned)* | No *(use NivoFG or MAKO)* | No | No | **DLSS upscaling ON + in-game DLSS ON** | Built-in |
| **NivoFG (2× / 3× / 4×)** | Yes | No *(planned)* | Yes *(needs Launcher MAKO toggle ON)* | No | No | **DLSS upscaling ON + in-game DLSS ON** | Built-in *(GPTK 4 for D3DMetal)* |

- **DX12 games with DLSS:** use **`D3DMetal 4 (DX12)`**. On `Vulkan / DX 11 & 12`, the DLSS stand-in only answers Vulkan games, so a DX12 game doesn't offer DLSS there.
- **No DLSS in the game?** **Open NivoANE**, **MAKO FG**, and **Real FPS Cap** still work.
- **`Legacy (WineD3D)`** or **`Fallback (Stock Vulkan)`** disables NivoVK's live panel controls.

## How the DLSS option works
With **DLSS upscaling** turned on, the game's DLSS calls are answered by NivoVK's own open-source NGX stand-in (`dlss/ngxcore/ngxcore.c`), which hands the frame to MetalFX or FSR 4. No NVIDIA software is used or shipped.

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
| | HDR | On (needs `HDR` on in the Launcher) |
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

## Optional: Apple Game Porting Toolkit 4 (D3DMetal 4 & CrossArchitecture)
1. Open **Settings → Add-ons** in the Launcher and get **Game Porting Toolkit 4** (or run `nivovk get-gptk4`). NivoVK shows Apple's licence first and downloads only if you agree to it.
2. The download (28 MB, 4.0 beta 4) is a file of its own on NivoVK's GitHub page, not part of the NivoVK package: the toolkit's `/redist` folder with Apple's licence and acknowledgements, unchanged. NivoVK checks its SHA-256 and installs it in `~/Library/Application Support/NivoVK/gptk4/`.
3. If you prefer Apple's own download, or want another version: get the disk image from [Apple Developer Downloads](https://developer.apple.com/download/all/?q=Game%20Porting%20Toolkit) with a free Apple Account, then choose **Use a File…** in the same place (or run `nivovk import-gptk4 <dmg>`).
4. **`D3DMetal 4 (DX12)`** unlocks in the per-game **Graphics** menu — ideal for heavy DX12 / UE5 games (scoped strictly to the launched game via Mach9 `compatdb`, so Steam stays on DXMT). With **DLSS upscaling** on, DLSS goes to Apple's MetalFX (`D3DM_ENABLE_METALFX=1`); Open NivoANE, FSR 4, NivoFG 2×, Real FPS Cap, and MAKO FG work here too, through NivoVK's own Metal 4 interposer.
5. **`CrossArch`** unlocks in the per-game **Processor translation** menu (`CrossArch` | `FEX`) and becomes the automatic default — Apple's native ARM64EC x86-64 translator, usable with both KosmicKrisp Vulkan and D3DMetal 4 games.

> **Licence note (Game Porting Toolkit):** it is Apple's software, not covered by NivoVK's Apache-2.0 licence. Apple's licence allows using it only for developing, testing or evaluating games, and passing it on only non-commercially. NivoVK is free, and support on Ko-fi doesn't buy the toolkit or anything else.

## Optional: MAKO FG by Eugenio Segala (1-click download)
Open **Settings → Add-ons** in the Launcher and get **MAKO FG** (or run `nivovk get-mako`).
1. NivoVK downloads the unmodified Apple Silicon MAKO FG runtime (MAKO FG 1.34, 1.7 MB) directly from Eugenio Segala's pinned Hugging Face commit (`6de4b10a`, `MAKO-FG-macos-arm64.zip`).
2. Both the archive SHA-256 (`000ca4eb…ffb021`) and the extracted `mako-fg-host` binary SHA-256 (`b25e2ba2…82881b`) are verified before installation into `~/Library/Application Support/NivoVK/mako-fg/MAKOFGHost.xpc` (keeping all notices intact).
3. Turn on **MAKO frame generation** for a game in the Launcher before clicking **Play**, then choose **`MAKO`** in `nivovk-panel` ( requires VSync **Off** / `IMMEDIATE` or `MAILBOX` present mode).
4. Run `nivovk remove-mako` anytime to unload the Mach service LaunchAgent and remove the downloaded runtime.

> **Licence note (MAKO FG):** NivoVK stays Apache-2.0 and does not bundle MAKO FG, its weights, or its shaders. The optional MAKO FG download is **not** covered by Apache-2.0: the model weights and shaders are licensed under [CC BY-NC 4.0](https://creativecommons.org/licenses/by-nc/4.0/) and the runtime is governed by the [MAKO FG non-commercial-only terms](https://huggingface.co/eugeniosegala/MAKO-FG#licence-and-terms), unmodified.

## Optional: FSR 4 (1-click download)
Open **Settings → Add-ons** in the Launcher and get **FSR 4** (or run `nivovk get-fsr4`). When NivoVK moves to a newer release, the same place shows **Update…**.
1. NivoVK downloads `OmniScale-v5.1.3.zip` (38 MB) from the GitHub release of [OmniScale](https://github.com/mfxswitch/omniscale/releases/tag/v5.1.3).
2. The file is installed only if it matches the SHA-256 pinned in NivoVK (`949eadca…a4d98a`). Only the four FSR 4 models, their weights and their licence notices are kept, in `~/Library/Application Support/NivoVK/fsr4/`. The OmniScale app itself isn't installed.
3. **FSR 4** then appears as an upscaler in `nivovk-panel` on the next game launch, with a choice of model. You can switch while the game runs; the first time you pick a model, the game can pause for a few seconds.

| Model | AMD version | GPU time per frame, 1080p → 4K, M5 Pro |
|---|---|---|
| Lite, Reduced Grid | 4.1.2 | 2.7 ms |
| **Lite** (default) | 4.1.2 | 3.1 ms |
| Full, Reduced Grid | 4.1.1 | 3.8 ms |
| Full | 4.1.1 | 5.1 ms |

Reduced Grid models can't do every size (8K, for example); NivoVK uses Lite there.

> **Licence note (FSR 4):** NivoVK does not bundle or host FSR 4. The download comes straight from OmniScale's release on your click. The models are AMD's, under the MIT licence; the notices are installed with them, in the `Notices` folder.


> **Why no BYO DLSS 5 DLL?** Heavy Tensor-Core neural-rendering models have a huge GPU performance cost on Apple Silicon, and distilling them to smaller models loses quality while still taxing the GPU. That’s why NivoVK uses **Open NivoANE v1.0** — built from scratch for the idle Apple Neural Engine at near-zero GPU cost ([details →](docs/OPEN_NIVOANE_ARCHITECTURE.md)).

---

## Tested Games

| Game | API | Status | Notes |
|---|---|---|---|
| **Enshrouded** | Vulkan | Verified | Full KosmicKrisp + MetalFX / FSR 4 + MAKO FG 2×/4× or NivoFG 2× + Open NivoANE v1.0 (FEX & CrossArch) |
| **Path of Exile 2** | Vulkan & DX12 | Verified | Vulkan: DLSS (Streamline) → MetalFX + HDR + MAKO FG or NivoFG 2× + Open NivoANE. DX12: D3DMetal 4 + CrossArch (GPTK 4) + NivoFG 2× (with DLSS on). DX12 is faster |
| **DOOM: The Dark Ages** *(Battle.net)* | Vulkan | Experimental | Upscaler on DLSS (black with TAA), ray tracing on, path tracing off, FEX (its text flickers with CrossArch) |
| **Windrose** | DX12 | Verified | DX12: D3DMetal 4 + CrossArch (GPTK 4) + MAKO FG + Open NivoANE + FSR 4 |
| **Hearthstone** *(Battle.net)* | DX11 | Verified | Battle.net auto-detection & launch + D3DMetal 4 + CrossArch + Open NivoANE |

*Tested another game on NivoVK? Open an issue or discussion to add it to the table.*

---

## Troubleshooting & Uninstall
- **First launch & shader caching:** The first time you load into a game (or enter a new zone), its shaders are compiled for Metal, on Vulkan and on DirectX. Depending on the game, this first load can take **1–5 minutes** with high CPU usage — this is normal. Every game keeps its compiled shaders, so later launches load much faster.
- **Steam window stays black or Steam won't start:** NivoVK turns Steam's GPU web views back on before each start. If it still happens, use **Settings → Steam → Reinstall…**; your games, their settings and saves stay.
- **Health check:** Run `nivovk doctor` to inspect macOS version, Apple GPU model, KosmicKrisp ICD, Mach9 Wine, Open NivoANE v1.0, the DLSS stand-in, and detected Steam games.
- **Toggle Metal HUD in-game:** Press `Shift+F9` (when **Performance overlay** is `FPS` or `Full` in the Launcher).
- **User data location:** Everything lives in `~/Library/Application Support/NivoVK/` (`prefix/`, `config.json`, `ctrl.txt`, `luts/`, `fsr4/`).
- **Safe uninstall (keeps your Steam saves & games):**
  ```bash
  brew uninstall nivovk
  ```
  Your `~/Library/Application Support/NivoVK/prefix/` folder is never deleted by Homebrew.

---

## Credits & Licenses
- **NivoVK Launcher, Panel, NivoFG 2×, Open NivoANE runtime and DLSS stand-in** (`nvngx.dll`, Vulkan layer, `ngxtrust.exe`): Apache-2.0 (`Copyright 2026 Sercan Firat, Nivogli`). The stand-in is NivoVK's own code; no NVIDIA code or SDK file is included.
- **Open NivoANE v1.0 model:** CC0 1.0 (full text in `share/nivovk/models/open-nivoane-v1/LICENSE-CC0.txt`). A neural model trained exclusively on synthetic Blender 5.3 EEVEE Next + Cycles scenes built from CC0 Poly Haven PBR assets (zero game frames or proprietary assets).
- **`.cube` LUTs:** CC0 1.0, generated by `scripts/gen_luts.py`.
- **KosmicKrisp:** built from Mesa (upstream `main` plus open merge requests and NivoVK patches). The ray tracing support is based on the work of **Jarrett Johnson** ([Mesa !43303](https://gitlab.freedesktop.org/mesa/mesa/-/merge_requests/43303), patches 0001 to 0011), with NivoVK's changes on top. **Alexander Theißen** ([athei](https://github.com/athei)) wrote or ported patches 0044 to 0047, 0160 to 0162 and 0165. Several patches are based on the **[Hadron project](https://github.com/Broyojo/hadron)** by David Andrews, including transform feedback, sparse resources, 64-bit atomics and device-generated commands. The list is in [`mesa-patches/README.md`](mesa-patches/README.md). The patches and the base commit are in [`mesa-patches/`](mesa-patches/). Mostly MIT; the licence texts ship in `share/nivovk/runtime/licenses/`.
- **Mach9 Wine & FEX:** Mach9 is made by **Alexander Theißen** ([athei/mach9](https://github.com/athei/mach9)). Not shipped by NivoVK. `nivovk setup` downloads Mach9's own release, pinned by SHA-256, and corrects one instruction in its `ntdll.so` on your Mac, plus one table when Battle.net is installed (`nivoFixWineNtdll` in `src/nivovk_launcher.m`). Wine's server, `ncrypt.dll`, `advapi32.dll` and, for one experimental switch, `ntdll.so` are replaced with ones that NivoVK builds from the same Wine commit: the source changes are in [`wine-patches/`](wine-patches/), and these files are LGPL-2.1-or-later like Wine. Wine is LGPL-2.1-or-later and FEX is MIT; the other parts bundled in Mach9's release carry their own licences (see Mach9's repository).
- **Mast by MetalSharp:** the idea of sharing Steam's browser files between its processes comes from [Mast](https://github.com/metalsharp/mast). NivoVK's implementation (`wine-patches/0004`, `src/shared_images.h`) is its own, written from Wine's code.
- **FSR 4:** not shipped by NivoVK; downloaded on request from OmniScale (see "FSR 4" above).
- **MAKO FG by Eugenio Segala:** not shipped by NivoVK; downloaded unmodified on request from [eugeniosegala/MAKO-FG](https://huggingface.co/eugeniosegala/MAKO-FG) under [CC BY-NC 4.0](https://creativecommons.org/licenses/by-nc/4.0/) and MAKO FG's non-commercial runtime terms (not covered by Apache-2.0). NivoVK's own XPC client protocol declarations are published with Eugenio Segala's permission.
- **Apple Game Porting Toolkit 4 (`D3DMetal.framework`, `CrossArchitecture.framework` and their Wine files):** not in the NivoVK package; an optional download of Apple's unchanged files, under Apple's Game Porting Toolkit licence (non-commercial distribution only; see above).
- **Zero proprietary binaries:** No Apple, AMD, NVIDIA, or CrossOver files are included in the package.

---

## Support
If NivoVK helps you game on Apple Silicon, you can support development on **[Ko-fi](https://ko-fi.com/nivogli)** ☕
