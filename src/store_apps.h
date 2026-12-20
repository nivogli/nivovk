/*
 * NivoVK: the programs of the store apps (Epic, GOG, Battle.net, EA, Ubisoft, Rockstar)
 * Copyright 2026 Sercan Firat, Nivogli · SPDX-License-Identifier: Apache-2.0
 *
 * Games inherit the environment of the store app that starts them, so what is meant for games only (MAKO, NivoFG,
 * Open NivoANE, the FPS counter, another DirectX) has to leave these out by name. Steam's are not here: what Steam
 * shows is known without a list.
 */
#pragma once

#include <stdbool.h>
#include <string.h>
#include <strings.h>

// Names that games use too only count in the store's own folder.
static const struct { const char *exe, *folder; } kStoreApps[] = {
  {"EpicGamesLauncher.exe"}, {"EpicWebHelper.exe"}, {"EpicOnlineServicesUserHelper.exe"},
  {"GalaxyClient.exe"}, {"GalaxyClient Helper.exe"}, {"GOG Galaxy Notifications Renderer.exe"},
  {"QtWebEngineProcess.exe", "GOG Galaxy"},
  {"Battle.net.exe"}, {"Battle.net Launcher.exe"}, {"BlizzardBrowser.exe"}, {"Agent.exe", "Battle.net"},
  {"EADesktop.exe"}, {"EALauncher.exe"}, {"EACefSubProcess.exe"},
  {"upc.exe"}, {"UbisoftConnect.exe"}, {"UplayWebCore.exe"}, {"UbisoftGameLauncher.exe"}, {"UbisoftGameLauncher64.exe"},
  {"SocialClubHelper.exe"}, {"Launcher.exe", "Rockstar Games"}, {"LauncherPatcher.exe", "Rockstar Games"},
};

// `line` is a program's path, with or without arguments and quotes.
static inline bool nivo_is_store_app(const char *line) {
  const char *end = line ? strcasestr(line, ".exe") : NULL, *name = end;
  if (!end) return false;
  end += 4;
  while (name > line && name[-1] != '\\' && name[-1] != '/' && name[-1] != '"') name--;
  size_t n = (size_t)(end - name);
  for (size_t i = 0; i < sizeof(kStoreApps) / sizeof(*kStoreApps); i++) {
    if (strlen(kStoreApps[i].exe) != n || strncasecmp(name, kStoreApps[i].exe, n)) continue;
    const char *in = kStoreApps[i].folder ? strcasestr(line, kStoreApps[i].folder) : line;
    if ((in && in <= name) || name == line) return true;   // Rockstar's Launcher.exe has no path
  }
  return false;
}
