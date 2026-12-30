/*
 * NivoVK: load the MAKO / Open NivoANE hook in DirectX 10 and 11 games
 * Copyright 2026 Sercan Firat, Nivogli · SPDX-License-Identifier: Apache-2.0
 *
 * DXMT draws through winemetal.so, which its folder only links to. This library takes the place of that link in
 * NivoVK's copy of Wine and passes everything on to the original, which stays where it is. In a game it also
 * loads libnivovk_d3dm_mako.dylib. Steam's own windows use DXMT too, so they are left out: a Steam game is known
 * by its folder in the Windows command line (getenv doesn't see Steam's SteamAppId), a game without Steam by
 * NIVOVK_GAME, which the launcher sets. The other store apps have it too, for the games they start, so they are
 * left out by name.
 */

#include <dlfcn.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>
#include <sys/sysctl.h>
#include <unistd.h>

#include "../store_apps.h"

// Wine writes the Windows command line over the process's arguments (the one that ps shows). The caller frees it.
static char *command_line(void) {
  int mib[] = {CTL_KERN, KERN_PROCARGS2, getpid()};
  size_t size = 0;
  if (sysctl(mib, 3, NULL, &size, NULL, 0) || size <= sizeof(int)) return NULL;
  char *data = calloc(1, size + 1), *line = NULL;
  if (!data) return NULL;
  if (!sysctl(mib, 3, data, &size, NULL, 0) && size > sizeof(int)) {
    // The argument count, the path of the program file, padding, then the arguments.
    char *p = data + sizeof(int), *end = data + size;
    while (p < end && *p) p++;
    while (p < end && !*p) p++;
    if (p < end) line = strdup(p);
  }
  free(data);
  for (char *c = line; c && *c; c++)
    if (*c == '/') *c = '\\';
  return line;
}

// A Steam game, or a program started without Steam that isn't a store app.
static bool in_game(void) {
  char *line = command_line();
  if (!line) return false;
  const char *game = getenv("NIVOVK_GAME");
  bool yes = strcasestr(line, "\\steamapps\\common\\") || (game && atoi(game) != 0 && !nivo_is_store_app(line));
  free(line);
  return yes;
}

static bool on(const char *name) {
  const char *v = getenv(name);
  return v && atoi(v) != 0;
}

static bool pos_int(const char *name) {
  const char *v = getenv(name);
  return v && atoi(v) > 0;
}

__attribute__((constructor)) static void nivovk_dxmt_hook_init(void) {
  const char *lib = getenv("NIVOVK_D3DM_MAKO_LIB");
  const char *ctrl = getenv("MESA_KK_NR_CTRL");
  if (!lib || !lib[0] || !(on("MESA_KK_MAKO_FG") || on("MESA_KK_NR_GENERIC") || on("MESA_KK_SPATIAL_UPSCALE") || pos_int("NIVOVK_VRAM_BUDGET_MB") || (ctrl && ctrl[0]))) return;
  if (!in_game()) return;
  setenv("NIVOVK_DXMT_HOOK", "1", 1);   // the hook leaves Vulkan games to KosmicKrisp
  dlopen(lib, RTLD_NOW | RTLD_GLOBAL);
}
