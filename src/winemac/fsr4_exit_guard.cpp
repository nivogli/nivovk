/*
 * NivoVK: no crash report when a game with FSR 4 quits
 * Copyright 2026 Sercan Firat (Nivogli) · SPDX-License-Identifier: Apache-2.0
 *
 * The FSR 4 library that NivoVK 0.4.6 and earlier installed (omniscale 4.8) rereads its settings twice a second on its
 * own queues, and never stops doing so. When a game quits, the library's lock is destroyed first; a reread after that
 * throws "mutex lock failed", which ends the process with SIGABRT and a macOS crash report, although the game had already
 * finished. The library is a prebuilt download, so the fix is here: that one exception on those queues puts the thread to
 * sleep, and the process goes on quitting. A lock only fails like this once it is destroyed. Every other uncaught
 * exception ends the process as before. The models installed since then have no such queues.
 */

#include <cstdlib>
#include <cstring>
#include <cxxabi.h>
#include <dispatch/dispatch.h>
#include <exception>
#include <system_error>
#include <typeinfo>
#include <unistd.h>

static std::terminate_handler g_previous;

static void onTerminate() {
  const char *queue = dispatch_queue_get_label(DISPATCH_CURRENT_QUEUE_LABEL);
  const std::type_info *type = abi::__cxa_current_exception_type();
  if (queue && !strncmp(queue, "org.fsr4mac.", 12) && type && *type == typeid(std::system_error)) {
    bool lockGone = false;
    try { throw; } catch (const std::system_error &e) { lockGone = e.code().value() == EINVAL; } catch (...) {}
    if (lockGone) for (;;) pause();
  }
  if (g_previous) g_previous();
  abort();
}

__attribute__((constructor)) static void nivovk_fsr4_exit_guard_init() { g_previous = std::set_terminate(onTerminate); }
