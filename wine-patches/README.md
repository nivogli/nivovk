# Wine patches for NivoVK

NivoVK downloads Mach9's Wine as it is and replaces two files in its own copy, Wine's server and `ncrypt.dll`. These
patches are their source, together with `src/wineserver/` and `src/ncrypt/`:

| | |
|---|---|
| Wine base commit | `ba2c1c0c41e` (`athei/wine@arm64-patched`, the source of Mach9 0.8.0) |
| Shipped as | `share/nivovk/runtime/wine/mach9-v0.8.0/` |

## Build

```sh
git clone https://github.com/athei/wine.git
scripts/build_wine_parts.sh wine <llvm-mingw folder>
```

The server and the rest of Wine must come from the same commit, so NivoVK only uses these files with the Mach9 release
their folder is named after. With any other Wine, such as Mach9 0.4.0 on macOS 26, Mach9's own files stay.

## What they change

- **0001: a folder keeps its access list on macOS.** The server stores it in an extended attribute
  (`user.nivovk.dacl`). Epic checks that the folder it makes for a game has the access list it asked for, and otherwise
  stops with error DP-07.
- **Folder changes on macOS** (`src/wineserver/inotify.c`, no patch needed): the server learns about changes in a folder
  from Linux's inotify. This stands in for it, with kqueue. Epic waits for such a change and otherwise stops with error
  DP-06.
- **0002: `ncrypt.dll` stores named keys.** They go into the user's `AppData`, encrypted with Wine's `CryptProtectData`.
  Epic keeps its sign-in with one; without it you have to sign in at every start.

One more fix, for Battle.net, needs no file of ours: see `nivoFixWineNtdll` in `src/nivovk_launcher.m`.

## Licence

LGPL-2.1-or-later, like Wine (`COPYING.LIB`). NivoVK's own files in `src/` are Apache-2.0. New files carry
`Copyright 2026 Sercan Firat, Nivogli`.
