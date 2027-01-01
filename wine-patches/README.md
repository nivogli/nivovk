# Wine patches for NivoVK

NivoVK downloads Mach9's Wine as it is and replaces some files in its own copy: Wine's server, `ncrypt.dll`,
`advapi32.dll` and, for one experimental switch, `ntdll.so`. These patches are their source, together with `src/wineserver/` and `src/ncrypt/`:

| | |
|---|---|
| Wine base commit | `ba2c1c0c41e` (`athei/wine@arm64-patched`, the source of Mach9 0.8.0) |
| Shipped as | `share/nivovk/runtime/wine/mach9-v0.8.0/` |

## Build

```sh
git clone https://github.com/athei/wine.git
scripts/build_wine_parts.sh wine <llvm-mingw folder>
scripts/build_wine_dlls.sh wine <llvm-mingw folder>   # for 0003 and 0004; also needs bison 3 and flex
```

The server and the rest of Wine must come from the same commit, so NivoVK only uses these files with the Mach9 release
their folder is named after. With any other Wine, such as Mach9 0.4.0 on macOS 26, Mach9's own files stay.

## What they change

- **0001: a folder keeps its access list on macOS.** The server stores it in an extended attribute
  (`user.nivovk.dacl`). Epic checks that the folder it makes for a game has the access list it asked for, and otherwise
  stops with error DP-07. Entries that came from the parent folder are stored too: Battle.net lets its files inherit
  their rights, and without those entries the files end up with no access. `tests/folder_rights.c` checks both.
- **Folder changes on macOS** (`src/wineserver/inotify.c`, no patch needed): the server learns about changes in a folder
  from Linux's inotify. This stands in for it, with kqueue. Epic waits for such a change and otherwise stops with error
  DP-06.
- **0002: `ncrypt.dll` stores named keys.** They go into the user's `AppData`, encrypted with Wine's `CryptProtectData`.
  Epic keeps its sign-in with one; without it you have to sign in at every start.
- **0003: `advapi32.dll` finds saved sign-ins.** `CredEnumerateW` with a name filter failed when the Mac's keychain had no
  matching entry, although Wine had already found the program's own. Gears 5 repeated its Xbox sign-in without end.
- **0004: `ntdll.so` shares large DLLs between processes** *(experimental, off by default)*. Wine can't map a DLL whose
  sections are not page-aligned in the file, so each of Steam's six web processes reads 200 MB and more into memory of
  its own. With this, they share one file in `runtime/images`. Only used with **Settings → General → Share Steam's
  browser files**, and then from a second copy of Wine (`src/shared_images.h`).

One more fix, for Battle.net, needs no extra file: see `nivoFixWineNtdll` in `src/nivovk_launcher.m`.

## Licence

LGPL-2.1-or-later, like Wine (`COPYING.LIB`). NivoVK's own files in `src/` are Apache-2.0. New files carry
`Copyright 2026 Sercan Firat, Nivogli`.
