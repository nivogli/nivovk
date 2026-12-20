/*
 * NivoVK: the part of Linux's inotify that Wine's server uses, for macOS
 * Copyright 2026 Sercan Firat, Nivogli · SPDX-License-Identifier: Apache-2.0
 */
#ifndef NIVO_SYS_INOTIFY_H
#define NIVO_SYS_INOTIFY_H

#include <stdint.h>
#include <sys/types.h>

struct inotify_event {
  int wd;
  uint32_t mask, cookie, len;
  char name[];
};

#define IN_MODIFY 0x002
#define IN_ATTRIB 0x004
#define IN_MOVED_FROM 0x040
#define IN_MOVED_TO 0x080
#define IN_CREATE 0x100
#define IN_DELETE 0x200
#define IN_DELETE_SELF 0x400
#define IN_ISDIR 0x40000000

int inotify_init(void);
int inotify_add_watch(int fd, const char *path, uint32_t mask);
int inotify_rm_watch(int fd, int wd);
ssize_t nivo_inotify_read(int fd, void *buf, size_t size);

// Wine's change.c reads nothing but the inotify descriptor, and a kqueue can't be read with read().
#define read nivo_inotify_read

#endif
